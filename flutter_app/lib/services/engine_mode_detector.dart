import '../models/telemetry_models.dart';

enum EngineModeTransition {
  none,
  enterDriveMode,
  exitDriveMode,
}

/// Deterministic detector that auto-switches the app into the Drive Cockpit
/// when the engine starts (2 consecutive running readings) and returns to the
/// Tesla Home screen when parked & shut off for [shutdownHoldDuration].
class EngineModeDetector {
  final Duration shutdownHoldDuration;
  final int requiredStartSamples;

  bool _inDriveMode = false;
  int _runningHits = 0;
  DateTime? _stoppedSince;

  EngineModeDetector({
    this.shutdownHoldDuration = const Duration(seconds: 10),
    this.requiredStartSamples = 2,
  });

  bool get inDriveMode => _inDriveMode;

  void reset({bool currentlyInDrive = false}) {
    _inDriveMode = currentlyInDrive;
    _runningHits = 0;
    _stoppedSince = null;
  }

  EngineModeTransition evaluate(TelemetrySnapshot snap) {
    final rpm = snap.rpm;
    final vbat = snap.batteryVoltage;
    final isRunning = (rpm != null && rpm > 400.0) ||
        (rpm == null && vbat != null && vbat >= 13.5);
    final isStopped = (rpm != null && rpm < 100.0) ||
        (rpm == null && vbat != null && vbat < 13.0);

    if (!_inDriveMode) {
      if (isRunning) {
        _runningHits += 1;
        if (_runningHits >= requiredStartSamples) {
          _inDriveMode = true;
          _runningHits = 0;
          _stoppedSince = null;
          return EngineModeTransition.enterDriveMode;
        }
      } else {
        _runningHits = 0;
      }
      return EngineModeTransition.none;
    } else {
      if (isStopped) {
        _stoppedSince ??= snap.timestamp;
        if (snap.timestamp.difference(_stoppedSince!) >= shutdownHoldDuration) {
          _inDriveMode = false;
          _stoppedSince = null;
          return EngineModeTransition.exitDriveMode;
        }
      } else if (isRunning) {
        _stoppedSince = null;
      }
      return EngineModeTransition.none;
    }
  }
}
