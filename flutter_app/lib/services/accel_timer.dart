import '../models/telemetry_models.dart';

enum AccelTimerState {
  /// Waiting for the car to come to a complete stop (<= 1 km/h) to arm.
  waitingForStop,

  /// Stopped and armed — timer starts automatically as soon as the car launches.
  armedAtStop,

  /// Actively timing a launch run.
  running,

  /// Target speed reached! Displays final & split times until next stop.
  completed,
}

class AccelRunSnapshot {
  final AccelTimerState state;
  final Duration elapsed;
  final Duration? splitTime; // 0-30 mph or 0-50 km/h
  final Duration? finalTime; // 0-60 mph or 0-100 km/h
  final Duration? bestTime;
  final double currentSpeedKmh;

  const AccelRunSnapshot({
    required this.state,
    required this.elapsed,
    this.splitTime,
    this.finalTime,
    this.bestTime,
    required this.currentSpeedKmh,
  });

  String targetLabel(UnitSystem units) =>
      units == UnitSystem.imperial ? '0–60 MPH' : '0–100 KM/H';

  String splitLabel(UnitSystem units) =>
      units == UnitSystem.imperial ? '0–30' : '0–50';
}

/// Pure-Dart 0–60 mph (96.56 km/h) / 0–100 km/h acceleration timer.
/// Automatically arms at a full stop, starts on launch, records mid-run split,
/// and tracks the session's best run.
class AccelTimer {
  static const double stopThresholdKmh = 1.0;
  static const double launchThresholdKmh = 2.0;

  AccelTimerState _state = AccelTimerState.waitingForStop;
  DateTime? _launchTime;
  Duration _elapsed = Duration.zero;
  Duration? _splitTime;
  Duration? _finalTime;
  Duration? _bestTime;
  double _lastSpeedKmh = 0.0;

  AccelTimerState get state => _state;
  Duration? get bestTime => _bestTime;

  void reset({bool clearBest = false}) {
    _state = AccelTimerState.waitingForStop;
    _launchTime = null;
    _elapsed = Duration.zero;
    _splitTime = null;
    _finalTime = null;
    if (clearBest) _bestTime = null;
  }

  /// Manually arm from a stop (or re-arm for a fresh run).
  void armNow() {
    _state = AccelTimerState.armedAtStop;
    _launchTime = null;
    _elapsed = Duration.zero;
    _splitTime = null;
    _finalTime = null;
  }

  AccelRunSnapshot onSpeedSample({
    required double speedKmh,
    required DateTime timestamp,
    required UnitSystem units,
  }) {
    _lastSpeedKmh = speedKmh;
    final splitTargetKmh = units == UnitSystem.imperial ? 48.28 : 50.0;
    final finalTargetKmh = units == UnitSystem.imperial ? 96.56 : 100.0;

    switch (_state) {
      case AccelTimerState.waitingForStop:
        if (speedKmh <= stopThresholdKmh) {
          _state = AccelTimerState.armedAtStop;
          _elapsed = Duration.zero;
          _splitTime = null;
          _finalTime = null;
        }
        break;

      case AccelTimerState.armedAtStop:
        if (speedKmh >= launchThresholdKmh) {
          _state = AccelTimerState.running;
          _launchTime = timestamp;
          _elapsed = Duration.zero;
          _splitTime = null;
          _finalTime = null;
        }
        break;

      case AccelTimerState.running:
        final started = _launchTime ?? timestamp;
        _elapsed = timestamp.difference(started);
        if (_elapsed.isNegative) _elapsed = Duration.zero;

        // If driver aborted the run and came back to a full stop, re-arm cleanly
        if (speedKmh <= stopThresholdKmh && _elapsed.inMilliseconds > 500) {
          _state = AccelTimerState.armedAtStop;
          _launchTime = null;
          _elapsed = Duration.zero;
          _splitTime = null;
          break;
        }

        if (_splitTime == null && speedKmh >= splitTargetKmh) {
          _splitTime = _elapsed;
        }

        if (speedKmh >= finalTargetKmh) {
          _finalTime = _elapsed;
          if (_bestTime == null || _finalTime! < _bestTime!) {
            _bestTime = _finalTime;
          }
          _state = AccelTimerState.completed;
        }
        break;

      case AccelTimerState.completed:
        // Re-arm automatically next time the car comes to a complete stop
        if (speedKmh <= stopThresholdKmh) {
          _state = AccelTimerState.armedAtStop;
          _launchTime = null;
          _elapsed = Duration.zero;
        }
        break;
    }

    return currentSnapshot;
  }

  AccelRunSnapshot get currentSnapshot => AccelRunSnapshot(
        state: _state,
        elapsed: _elapsed,
        splitTime: _splitTime,
        finalTime: _finalTime,
        bestTime: _bestTime,
        currentSpeedKmh: _lastSpeedKmh,
      );
}
