import '../models/vehicle_profile.dart';

/// Result of feeding one scan sample to [WalkAwayRelockGuard].
enum RelockDecision {
  /// Not watching (no recent unlock), or still close to the car.
  none,

  /// Signal is fading after an unlock — counting confirmations.
  fading,

  /// The user walked away from an unlocked car: send `veh_lock` now.
  relockNow,
}

/// Pure-Dart walk-away relock watcher (deterministic, clock-injected).
///
/// Dark-lot scenario: the car unlocked as she reached the door, but she turned
/// around (forgot something, felt unsafe, went back inside). Without this the
/// car sits unlocked in the lot until the next manual lock.
///
/// Rules:
/// - Watches only after an unlock was actually sent ([armAfterUnlock]) and
///   only for [ProximityConfig.walkAwayRelockWindowSeconds].
/// - Uses the same 3-sample moving average + N consecutive confirmations as
///   the unlock path so one RF dip (body blocking, a passing van) never locks.
/// - Fires at a fade threshold that is still well inside BLE range
///   (default -78 dBm): if we waited for "unseen", the WiCAN would already be
///   unreachable and the lock could not be delivered.
/// - Fires at most once per unlock. Any lock command ([cancel]) stops it.
///
/// Locking is the fail-safe direction: a false relock while she is sitting in
/// the car just locks her in; one next to the door costs a tap on Unlock.
class WalkAwayRelockGuard {
  /// Unseen samples count as this RSSI inside the moving average.
  static const int unseenRssiDbm = -100;

  /// The fade threshold always stays this far below the doorstep threshold,
  /// so standing at the door can never count as walking away.
  static const int minHysteresisDb = 8;

  ProximityConfig _config;
  final DateTime Function() _clock;

  DateTime? _watchUntil;
  final List<int> _window = [];
  int _fadeHits = 0;

  WalkAwayRelockGuard({
    required this._config,
    DateTime Function()? clock,
  }) : _clock = clock ?? DateTime.now;

  bool get isWatching => _watchUntil != null && _clock().isBefore(_watchUntil!);

  /// Effective fade threshold (dBm), clamped below the doorstep threshold.
  int get fadeThresholdDbm {
    final ceiling = _config.unlockRssiDbm - minHysteresisDb;
    return _config.walkAwayLockRssiDbm < ceiling ? _config.walkAwayLockRssiDbm : ceiling;
  }

  void updateConfig(ProximityConfig config) {
    _config = config;
    if (!config.enabled || !config.walkAwayRelock) cancel();
  }

  /// Call after an unlock command succeeded (walk-up, notification, app).
  void armAfterUnlock() {
    if (!_config.enabled || !_config.walkAwayRelock) return;
    _watchUntil = _clock().add(Duration(seconds: _config.walkAwayRelockWindowSeconds));
    _window.clear();
    _fadeHits = 0;
  }

  /// Call after any lock command succeeded, or when the watch should end.
  void cancel() {
    _watchUntil = null;
    _window.clear();
    _fadeHits = 0;
  }

  /// Feed one scan window. `rssi == null` means the WiCAN was not seen.
  RelockDecision onSample({required int? rssi}) {
    if (_watchUntil == null) return RelockDecision.none;
    if (!_clock().isBefore(_watchUntil!)) {
      // She stayed near the car (got in / drove off) for the whole window.
      cancel();
      return RelockDecision.none;
    }

    _window.add(rssi ?? unseenRssiDbm);
    if (_window.length > 3) _window.removeAt(0);
    final avg = _window.reduce((a, b) => a + b) / _window.length;

    if (avg > fadeThresholdDbm) {
      _fadeHits = 0;
      return RelockDecision.none;
    }

    _fadeHits += 1;
    final needed = _config.requiredConfirmSamples < 1 ? 1 : _config.requiredConfirmSamples;
    if (_fadeHits >= needed) {
      cancel(); // one shot per unlock
      return RelockDecision.relockNow;
    }
    return RelockDecision.fading;
  }

  /// Script names that leave the doors unlocked when they succeed.
  static bool isUnlockScript(String scriptName, ProximityConfig config) =>
      scriptName == 'veh_unlock' ||
      scriptName == 'veh_unlock_safe' ||
      scriptName == 'veh_probe_driver_door' ||
      scriptName == config.unlockScriptName;

  static bool isLockScript(String scriptName) => scriptName == 'veh_lock';
}
