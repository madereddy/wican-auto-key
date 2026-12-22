// SPDX-License-Identifier: MPL-2.0
//
// Practice mode: a pretend Corolla to lock, unlock and walk up to before the
// real WiCAN is there. Only the car and the distance are pretend. The command
// path (VehicleCommandRunner), the script gates, the walk-up guard logic
// (MultiVehicleProximityRouter), the answer reading and the history wording
// are the app's real ones, so what she learns here is what the car will do.
//
// It must stay sealed off from the real thing: no Bluetooth, no plugin, no
// StorageService, no ProximityCoordinator. Nothing here may import them
// (test/practice_session_test.dart checks the imports).
import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import '../../models/pack_identity.dart';
import '../../models/vehicle_capabilities.dart';
import '../../models/vehicle_profile.dart';
import '../activity_log.dart';
import '../capability_enforcement.dart';
import '../multi_vehicle_proximity_router.dart';
import '../proximity_engine.dart';
import '../script_run_result.dart';
import '../signal_distance.dart';
import '../trouble_codes.dart';
import '../vehicle_command_runner.dart';
import '../walk_up_explainer.dart';

const String kPracticePack = 'toyota_2015_main_body';
const String _deviceId = 'PRACTICE';

/// The pretend car.
class PracticeCar {
  bool engineOn = false;
  bool locked = true;
  bool trunkOpen = false;
  double get volts => engineOn ? 14.1 : 12.5;
}

/// A WiCAN link to [PracticeCar]: answers like the real scripts do (their
/// wording is recorded in test/fixtures/sim_car_runs.json).
class PracticeLink implements WicanLink {
  final PracticeCar car;

  /// How long connecting / a run takes; zero in tests.
  final Duration pace;
  bool _connected = false;

  PracticeLink(this.car, {this.pace = const Duration(milliseconds: 350)});

  @override
  bool get isConnected => _connected;
  @override
  bool isConnectedTo(String? bleDeviceId) => _connected;

  @override
  Future<void> connect(String bleDeviceId) async {
    await Future<void>.delayed(pace);
    _connected = true;
  }

  @override
  Future<void> disconnect() async => _connected = false;

  @override
  Future<double?> readBatteryVoltage() async => car.volts;

  @override
  Future<LinkResponse> getPage(String path) async => const LinkResponse(404, '{"error":"practice"}');

  @override
  Future<LinkResponse> runScript(String name) async {
    await Future<void>.delayed(pace);
    return LinkResponse(200, jsonEncode({'ok': true, 'name': name, 'output': _run(name)}), pace);
  }

  String _run(String name) {
    if (car.engineOn && (name == 'veh_unlock_safe' || name == 'veh_trunk')) {
      return 'BLOCKED: engine running (RPM=750)';
    }
    switch (name) {
      case 'veh_info':
        return '{"wican_auto_key_pack":"$kPracticePack","contract":1}';
      case 'veh_lock':
        car.locked = true;
        return 'veh_lock: sent';
      case 'veh_unlock':
        car.locked = false;
        return 'veh_unlock: all doors sent';
      case 'veh_unlock_safe':
        car.locked = false;
        return 'veh_unlock_safe: welcome lights + unlock complete';
      case 'veh_trunk':
        car.trunkOpen = true;
        return 'veh_trunk: sent';
      case 'veh_health_check':
        // One made-up code, so there is something to read.
        return 'Stored DTCs (Mode 03) raw: 43 01 04 20\nPending DTCs (Mode 07) raw: 47 00';
      default:
        return '$name: complete';
    }
  }
}

class PracticeSession implements CommandHost {
  static const Duration sampleEvery = Duration(seconds: 2);

  /// Farther than this the pretend WiCAN is out of range.
  static const double rangeFeet = 60;
  static const double farFeet = 90;
  static const double doorFeet = 2;

  final PracticeCar car = PracticeCar();
  final VehicleCapabilities caps;
  final void Function() onChanged;

  late final PracticeLink link;
  late final VehicleCommandRunner runner;
  late final MultiVehicleProximityRouter _router;
  final WalkUpExplainer _explainer = WalkUpExplainer();

  VehicleProfile _vehicle;
  bool _closed = false;

  /// Practice time: it runs only while [tick] is called, 2 s per tick.
  DateTime _now;

  double distanceFeet = doorFeet;
  double? _walkTarget;

  ActivityLog activity = const ActivityLog();
  String guardLine = '';
  String? message;
  bool messageOk = true;
  String? runningActionId;

  /// Bumped when the car's lights should flash on screen.
  int flashes = 0;

  PracticeSession({
    required this.caps,
    required this.onChanged,
    DateTime? now,
    Duration pace = const Duration(milliseconds: 350),
    Future<void> Function(Duration)? sleep,
  })  : _now = now ?? DateTime.now(),
        _vehicle = VehicleProfile(
          id: 'practice',
          name: 'Practice Corolla',
          subtitle: 'Not a real car',
          bodyStyle: VehicleBodyStyle.sedan,
          paintColor: VehiclePaintColor.blueprintBlue,
          trunkLabel: 'Trunk',
          berryPack: kPracticePack,
          bleDeviceId: _deviceId,
          drivewayTestConfirmed: true,
          proximity: const ProximityConfig(enabled: true),
        ) {
    link = PracticeLink(car, pace: pace);
    runner = VehicleCommandRunner(link: link, host: this, sleep: sleep);
    _router = MultiVehicleProximityRouter(clock: () => _now);
    _syncGuard();
  }

  bool get walkUpOn => _vehicle.proximity.enabled;
  ProximityState get guardState => _router.stateOf(_vehicle.id) ?? ProximityState.disarmed;
  bool get walking => _walkTarget != null;

  void close() => _closed = true;

  void _syncGuard() {
    _router.sync([effectiveProximityProfile(_vehicle, caps, _vehicle.packIdentity)]);
    if (!walkUpOn) guardLine = 'Walk-up unlock is off';
  }

  void setWalkUp(bool on) {
    _vehicle = _vehicle.copyWith(proximity: _vehicle.proximity.copyWith(enabled: on));
    _syncGuard();
    onChanged();
  }

  void setEngine(bool on) {
    car.engineOn = on;
    onChanged();
  }

  void setDistance(double feet) {
    distanceFeet = feet;
    _walkTarget = null;
    onChanged();
  }

  /// Walks there over the next few ticks.
  void walkTo(double feet) {
    _walkTarget = feet;
    onChanged();
  }

  /// One sampling window of the walk-up guard: 2 s of practice time.
  void tick() {
    if (_closed) return;
    _now = _now.add(sampleEvery);
    final target = _walkTarget;
    if (target != null) {
      final step = (target - distanceFeet).clamp(-7.0, 7.0);
      distanceFeet += step;
      if ((target - distanceFeet).abs() < 0.01) _walkTarget = null;
    }
    if (distanceFeet <= rangeFeet) {
      _router.onAdverts([
        AdvertSample(address: _deviceId, rssi: math.min(-1, approxDbm(distanceFeet)), timestamp: _now),
      ]);
    }
    final result = _router.tick(linkOpen: runner.busy || link.isConnected);
    for (final u in result.updates) {
      guardLine = u.evaluation.reason;
      _add(_explainer.onUpdate(_vehicle, u.evaluation, u.rssi, _now));
    }
    for (final a in result.actions) {
      switch (a.kind) {
        case RouterActionKind.unlock:
          unawaited(_walkUpUnlock());
        case RouterActionKind.relock:
          unawaited(run('veh_lock', 'Walk-away lock', origin: ActivityOrigin.relock));
        case RouterActionKind.welcomeLights:
        case RouterActionKind.requestTapConfirm:
          break; // both off in the practice profile
      }
    }
    onChanged();
  }

  /// Same order as the real guard: 12 V check on the phone, then the script
  /// (which has its own engine check).
  Future<void> _walkUpUnlock() async {
    final battery = await runner.readBattery();
    if (_closed) return;
    if (voltageBlocksRun(battery.volts, _vehicle.proximity.runningVoltageCutoff)) {
      _add(activityNotSent(
        script: 'veh_unlock_safe',
        why: 'The engine was running (${battery.volts!.toStringAsFixed(1)} V).',
        origin: ActivityOrigin.walkUp,
        at: _now,
      ));
      _say('Walk-up did not unlock: the engine is running', false);
      return;
    }
    await run('veh_unlock_safe', 'Walk-up unlock', origin: ActivityOrigin.walkUp);
  }

  Future<void> run(String script, String label, {String? actionId, ActivityOrigin origin = ActivityOrigin.app}) async {
    final out = await runner.run(script, actionId: actionId);
    if (_closed) return;
    final r = out.run;
    if (r == null) {
      if (out.reason.isNotEmpty) _say(out.reason, false);
      return;
    }
    _add(activityForRun(script: script, run: r, origin: origin, at: _now));
    if (r.done) flashes++;
    _say(r.done ? '$label sent' : r.summary(label), r.done);
  }

  /// The pretend health scan (one made-up code).
  Future<HealthScan?> healthScan() async {
    final out = await runner.run('veh_health_check', actionId: 'dtc_scan');
    final r = out.run;
    return r == null || !r.done ? null : parseHealthScan(r.output, at: DateTime.now());
  }

  void _say(String text, bool ok) {
    message = text;
    messageOk = ok;
    onChanged();
  }

  void _add(ActivityEntry? e) {
    if (e != null) activity = activity.add(e, now: _now);
  }

  // -------------------------------------------------------- CommandHost --

  @override
  VehicleProfile get vehicle => _vehicle;
  @override
  VehicleProfile? vehicleById(String id) => id == _vehicle.id ? _vehicle : null;
  @override
  VehicleCapabilities capsFor(VehicleProfile v) => caps;
  @override
  bool get autoDisconnect => true;
  @override
  bool get keepLinkOpen => false;
  @override
  Future<bool> ensurePermissions() async => true;
  @override
  Future<bool> pauseTelemetry() async => false;
  @override
  void resumeTelemetry() {}
  @override
  Future<void> onPackIdentity(String vehicleId, PackIdentity verdict) async {
    _vehicle = _vehicle.copyWith(packIdentity: verdict);
    _syncGuard();
  }

  @override
  void onLockCommanded(String vehicleId, bool locked) => _router.onLockCommanded(vehicleId, locked: locked);

  @override
  void onBusyChanged(bool busy, String? actionId) {
    runningActionId = actionId;
    if (!_closed) onChanged();
  }

  @override
  void log(String line) {}
}
