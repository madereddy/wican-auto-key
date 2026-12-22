import 'dart:async';
import 'dart:convert';
import 'dart:math';

import '../models/telemetry_models.dart';
import '../protocol/wican_ble_http.dart';
import 'trip_tracker.dart';

/// Polls WiCAN PRO v6 `GET /api/autopid/data` (and periodically `/api/autopid`
/// + `/api/battery`) over BLE every ~1.2s while the Drive or Sensors tab is open,
/// OR runs a realistic driving simulator so you can preview & test the full
/// cockpit without being connected to the car.
class TelemetryService {
  final TelemetryReader client;
  final TelemetryParser parser = TelemetryParser();
  final TripTracker trip = TripTracker();
  final void Function(String message)? onLog;

  final StreamController<TelemetrySnapshot> _controller =
      StreamController<TelemetrySnapshot>.broadcast();

  Timer? _timer;
  /// The read in progress, if any. Kept after [stop]: the link is only free
  /// once it has really ended.
  Future<void>? _poll;

  /// Goes up with every [stop]: a read started before it may not go on.
  int _generation = 0;
  bool _simulationMode = false;
  bool _simulateOilSensor = false; // Toggled by vehicle.supportsFactoryOilTemp
  int _tick = 0;
  int _consecutiveErrors = 0;
  String? _lastPauseReason;
  double? _lastBatteryV;
  TelemetrySnapshot? _latest;

  TelemetryService({
    required this.client,
    this.onLog,
  });

  Stream<TelemetrySnapshot> get stream => _controller.stream;
  TelemetrySnapshot? get latest => _latest;
  bool get isPolling => _timer != null;
  bool get isSimulating => _simulationMode;

  void startLivePolling({Duration interval = const Duration(milliseconds: 1200)}) {
    stop();
    _simulationMode = false;
    _consecutiveErrors = 0;
    _tick = 0;
    _pollOnce();
    _timer = Timer.periodic(interval, (_) => _pollOnce());
  }

  void startSimulation({
    bool includeOilSensor = false,
    Duration interval = const Duration(milliseconds: 800),
  }) {
    stop();
    _simulationMode = true;
    _simulateOilSensor = includeOilSensor;
    _tick = 0;
    parser.reset();
    trip.reset();
    _emitSimulatedSample();
    _timer = Timer.periodic(interval, (_) => _emitSimulatedSample());
  }

  void stop() {
    _timer?.cancel();
    _timer = null;
    _generation += 1;
  }

  /// Stops live polling and frees the link for a command: waits for the
  /// current read, but at most [wait], then gives up on it. Returns whether
  /// live polling was on.
  Future<bool> pause({Duration wait = const Duration(seconds: 1)}) async {
    final wasPolling = isPolling && !_simulationMode;
    if (wasPolling) stop();
    final poll = _poll;
    if (poll != null) {
      try {
        await poll.timeout(wait);
      } on TimeoutException {
        try {
          await client.abortRequest().timeout(wait);
        } catch (_) {}
      }
    }
    return wasPolling;
  }

  void resetSession() {
    parser.reset();
    trip.reset();
  }

  void dispose() {
    stop();
    _controller.close();
  }

  void _pollOnce() {
    if (_poll != null || !client.isConnected) return;
    _poll = _read(_generation).whenComplete(() => _poll = null);
  }

  Future<void> _read(int generation) async {
    bool stopped() => generation != _generation;
    try {
      // Primary live sensor snapshot endpoint on WiCAN PRO v6
      final dataRes = await client.get('/api/autopid/data');
      if (stopped()) return;
      Map<String, dynamic> flat = {};
      if (dataRes.isOk) {
        final decoded = jsonDecode(dataRes.bodyText);
        if (decoded is Map<String, dynamic>) {
          flat = decoded;
        }
        _consecutiveErrors = 0;
      }

      // Every 5th cycle (~6s), check /api/battery (12V battery) & /api/autopid (pause reason)
      if (_tick % 5 == 0) {
        final vbat = await client.readBatteryVoltage();
        if (stopped()) return;
        if (vbat != null) _lastBatteryV = vbat;

        try {
          final apRes = await client.get('/api/autopid');
          if (apRes.isOk) {
            final apJson = jsonDecode(apRes.bodyText);
            if (apJson is Map<String, dynamic>) {
              final paused = apJson['paused'];
              final reason = apJson['pause_reason'] ?? apJson['reason'] ?? apJson['state'];
              if (paused == true && reason is String) {
                _lastPauseReason = reason;
              } else if (reason is String && reason.toLowerCase().contains('paused')) {
                _lastPauseReason = reason;
              } else {
                _lastPauseReason = null;
              }
            }
          }
        } catch (_) {}
        if (stopped()) return;
      }
      _tick += 1;

      final snap = parser.ingest(
        flat,
        fallbackBatteryVoltage: _lastBatteryV,
        autopidPauseReason: _lastPauseReason,
        isSimulated: false,
      );
      _latest = snap;
      if (snap.sensors.isNotEmpty) {
        trip.record(snap);
      }
      if (!_controller.isClosed) {
        _controller.add(snap);
      }
    } catch (e) {
      if (stopped()) return;
      _consecutiveErrors += 1;
      if (_consecutiveErrors == 1 || _consecutiveErrors % 5 == 0) {
        onLog?.call('Telemetry poll warning: $e');
      }
    }
  }

  void _emitSimulatedSample() {
    _tick += 1;
    final t = _tick.toDouble();

    // Smooth city-to-highway 4-cylinder sedan + CVT/AT curve with periodic
    // stop-and-launch cycles so the 0-60 mph timer arms and runs in Demo mode.
    final phase = (sin(t * 0.12) + 1.0) / 2.0;
    final cycle = _tick % 45;
    double speedKmh;
    if (cycle < 4) {
      speedKmh = 0.0; // Full stop (arms 0-60 timer)
    } else if (cycle < 18) {
      // Smooth brisk pull 0 -> ~108 km/h (~67 mph)
      speedKmh = ((cycle - 3) / 14.0) * 108.0;
    } else {
      speedKmh = max(0.0, 48.0 + phase * 62.0 + sin(t * 0.35) * 4.0);
    }
    final rpm = 720.0 + speedKmh * 22.5 + max(0.0, cos(t * 0.25)) * 680.0;
    final warmFactor = min(1.0, t / 25.0);
    final coolantC = 64.0 + warmFactor * 26.5 + sin(t * 0.08) * 1.4; // warms up ~147°F -> ~195°F
    final cvtC = 38.0 + warmFactor * 44.0 + sin(t * 0.06) * 1.2;     // starts in service window -> ~180°F
    final oilC = 66.0 + warmFactor * 33.0 + sin(t * 0.07) * 1.5;
    final loadPct = (22.0 + phase * 42.0 + sin(t * 0.3) * 8.0).clamp(12.0, 88.0);
    final throttlePct = (14.0 + phase * 28.0 + sin(t * 0.3) * 5.0).clamp(10.0, 75.0);
    final maf = (2.4 + (rpm / 1000.0) * (loadPct / 18.0)).clamp(2.0, 48.0);
    final iatC = 28.0 + sin(t * 0.05) * 2.5;
    final stft = sin(t * 0.22) * 2.8;
    final ltft = 1.6 + sin(t * 0.04) * 0.6;
    final timing = (12.0 + (rpm / 220.0) - (loadPct / 8.0)).clamp(4.0, 38.0);
    final mapKpa = (30.0 + loadPct * 0.68).clamp(26.0, 99.0);
    final vbat = 14.15 + sin(t * 0.15) * 0.08;

    final data = <String, dynamic>{
      'RPM': double.parse(rpm.toStringAsFixed(0)),
      'Speed': double.parse(speedKmh.toStringAsFixed(1)),
      'CoolantTemp': double.parse(coolantC.toStringAsFixed(1)),
      if (_simulateOilSensor) 'OilTemp': double.parse(oilC.toStringAsFixed(1)),
      'CVT_Fluid_Temp': double.parse(cvtC.toStringAsFixed(1)),
      'IntakeAirTemp': double.parse(iatC.toStringAsFixed(1)),
      'EngineLoad': double.parse(loadPct.toStringAsFixed(1)),
      'ThrottlePos': double.parse(throttlePct.toStringAsFixed(1)),
      'MAF': double.parse(maf.toStringAsFixed(1)),
      'STFT_B1': double.parse(stft.toStringAsFixed(1)),
      'LTFT_B1': double.parse(ltft.toStringAsFixed(1)),
      'FuelLevel': 74.0,
      'TimingAdvance': double.parse(timing.toStringAsFixed(1)),
      'MAP': double.parse(mapKpa.toStringAsFixed(1)),
      'vbatt': double.parse(vbat.toStringAsFixed(2)),
    };

    final snap = parser.ingest(
      data,
      isSimulated: true,
      timestamp: DateTime.now(),
    );
    _latest = snap;
    trip.record(snap);
    if (!_controller.isClosed) {
      _controller.add(snap);
    }
  }
}
