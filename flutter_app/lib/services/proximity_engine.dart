import '../models/vehicle_profile.dart';
import 'signal_distance.dart';

enum ProximityState {
  /// Proximity monitoring paused or disabled.
  disarmed,

  /// Currently near the car (or just unlocked) — waiting for user to walk away
  /// for `awayCooldownSeconds` before arming for the next walk-up.
  cooldownWaitingAway,

  /// User has been out of range long enough. Watching for approach.
  armedAway,

  /// User entered outer Stage 1 zone (welcome lights fired if enabled) or is
  /// building consecutive doorstep samples.
  approaching,
}

enum ProximityTrigger {
  none,
  stage1WelcomeLights,
  stage2DoorstepUnlock,
  stage2RequestTapConfirmation,
}

class ProximityEvaluation {
  final ProximityState state;
  final ProximityTrigger trigger;
  final double? smoothedRssi;
  final String reason;

  const ProximityEvaluation({
    required this.state,
    required this.trigger,
    this.smoothedRssi,
    required this.reason,
  });
}

/// Safety-first pure-Dart state machine for dark-parking-lot walk-up unlock.
///
/// Design invariants:
/// - NEVER triggers while already near the car (requires full away-cooldown first).
/// - Uses a 3-sample moving average + consecutive hit counter to reject RF reflection spikes.
/// - Supports optional Stage 1 welcome illumination before Stage 2 doorstep unlock.
/// - Deterministic clock injection enables thorough unit testing.
class ProximityEngine {
  /// The most one away sample can add. Time nobody was looking (Bluetooth off,
  /// sampling paused, a clock change) is not proof that the user walked away.
  static const Duration maxAwayStep = Duration(seconds: 10);

  ProximityConfig _config;
  final DateTime Function() _clock;

  ProximityState _state;

  /// Away time seen so far: only what samples actually covered counts.
  Duration _away = Duration.zero;
  DateTime? _lastAwaySample;
  final List<int> _rssiWindow = [];
  int _doorstepHits = 0;
  bool _stage1LightsFiredThisApproach = false;

  ProximityEngine({
    required ProximityConfig config,
    DateTime Function()? clock,
    bool startArmedAway = false,
  })  : _config = config,
        _clock = clock ?? DateTime.now,
        _state = !config.enabled
            ? ProximityState.disarmed
            : (startArmedAway
                ? ProximityState.armedAway
                : ProximityState.cooldownWaitingAway);

  ProximityState get state => _state;
  ProximityConfig get config => _config;

  double? get smoothedRssi {
    if (_rssiWindow.isEmpty) return null;
    final sum = _rssiWindow.reduce((a, b) => a + b);
    return sum / _rssiWindow.length;
  }

  void updateConfig(ProximityConfig newConfig) {
    final wasEnabled = _config.enabled;
    _config = newConfig;
    if (!newConfig.enabled) {
      _state = ProximityState.disarmed;
      _resetApproachCounters();
      _resetAway();
    } else if (!wasEnabled && newConfig.enabled) {
      // Safety: enabling while standing next to the car starts in cooldown
      // so it won't unexpectedly fire until the user walks away (or tests manually).
      _state = ProximityState.cooldownWaitingAway;
      _resetApproachCounters();
      _resetAway();
    }
  }

  /// Manually marks the user as away (useful for controlled driveway testing).
  void forceArmForTesting() {
    if (!_config.enabled) return;
    _state = ProximityState.armedAway;
    _resetApproachCounters();
    _resetAway();
  }

  /// Call this after an unlock completes (or user manually unlocks) to prevent re-triggers.
  void markUnlockedNow() {
    if (!_config.enabled) return;
    _state = ProximityState.cooldownWaitingAway;
    _resetApproachCounters();
    _resetAway();
  }

  Duration get observedAway => _away;

  void _addAwaySample(DateTime now) {
    final last = _lastAwaySample;
    _lastAwaySample = now;
    if (last == null) return;
    final step = now.difference(last);
    if (step.isNegative) return;
    _away += step > maxAwayStep ? maxAwayStep : step;
  }

  void _resetAway() {
    _away = Duration.zero;
    _lastAwaySample = null;
  }

  void _resetApproachCounters() {
    _rssiWindow.clear();
    _doorstepHits = 0;
    _stage1LightsFiredThisApproach = false;
  }

  /// Feed a scan cycle result. Pass `rssi = null` when the target WiCAN PRO
  /// was NOT seen during the scan window.
  ProximityEvaluation onScanSample({required int? rssi}) {
    if (!_config.enabled) {
      _state = ProximityState.disarmed;
      return const ProximityEvaluation(
        state: ProximityState.disarmed,
        trigger: ProximityTrigger.none,
        reason: 'Proximity auto-unlock disabled',
      );
    }

    final now = _clock();
    final isAwayReading = rssi == null || rssi <= _config.awayRssiDbm;

    // 1. Waiting for user to leave the car before arming
    if (_state == ProximityState.cooldownWaitingAway) {
      _resetApproachCounters();
      if (isAwayReading) {
        _addAwaySample(now);
        final awaySecs = _away.inSeconds;
        if (awaySecs >= _config.awayCooldownSeconds) {
          _state = ProximityState.armedAway;
          return ProximityEvaluation(
            state: _state,
            trigger: ProximityTrigger.none,
            reason: 'Away for ${awaySecs}s — armed for next approach',
          );
        }
        final remaining = _config.awayCooldownSeconds - awaySecs;
        return ProximityEvaluation(
          state: _state,
          trigger: ProximityTrigger.none,
          reason: 'Arming in ${remaining}s away',
        );
      } else {
        // Still near the car — reset away timer
        _resetAway();
        return ProximityEvaluation(
          state: _state,
          trigger: ProximityTrigger.none,
          smoothedRssi: rssi.toDouble(),
          reason: 'Near the car. Walk-up gets ready once you have been away',
        );
      }
    }

    // 2. Armed or Approaching — check if user walked back away
    if (isAwayReading) {
      _resetApproachCounters();
      _state = ProximityState.armedAway;
      return const ProximityEvaluation(
        state: ProximityState.armedAway,
        trigger: ProximityTrigger.none,
        reason: 'Armed (waiting for car signal)',
      );
    }

    // Add RSSI sample to short 3-sample rolling window to smooth RF reflections
    _rssiWindow.add(rssi);
    if (_rssiWindow.length > 3) {
      _rssiWindow.removeAt(0);
    }
    final avg = smoothedRssi!;

    // Stage 2 check: Doorstep close-range unlock
    if (avg >= _config.unlockRssiDbm) {
      _state = ProximityState.approaching;
      _doorstepHits += 1;

      if (_doorstepHits >= _config.requiredConfirmSamples) {
        final trigger = _config.requireTapConfirmation
            ? ProximityTrigger.stage2RequestTapConfirmation
            : ProximityTrigger.stage2DoorstepUnlock;
        // Immediately enter cooldown so it cannot fire twice
        markUnlockedNow();
        return ProximityEvaluation(
          state: _state,
          trigger: trigger,
          smoothedRssi: avg,
          reason: 'At the door',
        );
      }

      return ProximityEvaluation(
        state: _state,
        trigger: ProximityTrigger.none,
        smoothedRssi: avg,
        reason:
            'At the door, making sure ($_doorstepHits/${_config.requiredConfirmSamples})',
      );
    } else {
      // Reset consecutive doorstep hits if signal drops back below doorstep
      _doorstepHits = 0;
    }

    // Optional Stage 1 check: Outer approach welcome lights (~10-15 ft)
    if (_config.stage1WelcomeLights &&
        !_stage1LightsFiredThisApproach &&
        avg >= _config.welcomeLightsRssiDbm) {
      _state = ProximityState.approaching;
      _stage1LightsFiredThisApproach = true;
      return ProximityEvaluation(
        state: _state,
        trigger: ProximityTrigger.stage1WelcomeLights,
        smoothedRssi: avg,
        reason: 'Coming closer: welcome lights',
      );
    }

    return ProximityEvaluation(
      state: _state,
      trigger: ProximityTrigger.none,
      smoothedRssi: avg,
      reason: 'Car in range (${approxDistance(avg)}), not at the door yet',
    );
  }
}
