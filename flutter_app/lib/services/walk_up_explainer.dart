// SPDX-License-Identifier: MPL-2.0
//
// Notices the walk-ups that did NOT unlock and says why, for the activity
// history. It only watches what the ProximityEngine already decided: it can
// never trigger, arm or delay anything.
//
// Pure Dart (test/walk_up_explainer_test.dart).
import '../models/vehicle_profile.dart';
import 'activity_log.dart';
import 'proximity_engine.dart';
import 'signal_distance.dart';

class _Watch {
  ProximityState? lastState;

  /// Strongest smoothed signal of the current approach.
  double? best;

  /// Start / length / end of the last "away" stretch while cooling down.
  DateTime? awaySince;
  Duration? lastAway;
  DateTime? cameBackAt;

  DateTime? lastNoteAt;
}

class WalkUpExplainer {
  /// A miss is worth a line only when the signal came this close to the door
  /// threshold (dB); a car that is merely in range all day is not a walk-up.
  static const int nearMissDb = 8;

  /// At most one explanation per car in this time: signal flickers.
  static const Duration minGap = Duration(minutes: 10);

  /// Shorter absences are just the signal dropping out.
  static const Duration minAway = Duration(seconds: 20);
  static const Duration _comeBackWindow = Duration(seconds: 60);

  final Map<String, _Watch> _cars = {};

  /// Feed every evaluation of [vehicle]'s engine, with the raw sample.
  ActivityEntry? onUpdate(VehicleProfile vehicle, ProximityEvaluation e, int? rssi, DateTime now) {
    final w = _cars.putIfAbsent(vehicle.id, _Watch.new);
    final cfg = vehicle.proximity;
    final prev = w.lastState;
    w.lastState = e.state;
    final away = rssi == null || rssi <= cfg.awayRssiDbm;

    if (e.trigger == ProximityTrigger.stage2DoorstepUnlock ||
        e.trigger == ProximityTrigger.stage2RequestTapConfirmation) {
      w
        ..best = null
        ..awaySince = null
        ..lastAway = null;
      return null;
    }

    if (e.state == ProximityState.cooldownWaitingAway) {
      w.best = null;
      if (away) {
        w.awaySince ??= now;
        return null;
      }
      if (w.awaySince != null) {
        w
          ..lastAway = now.difference(w.awaySince!)
          ..cameBackAt = now
          ..awaySince = null;
      }
      final was = w.lastAway;
      if (was == null || rssi < cfg.unlockRssiDbm) return null;
      w.lastAway = null;
      if (was < minAway || now.difference(w.cameBackAt!) > _comeBackWindow) return null;
      return _note(
        w,
        now,
        'You were only away ${was.inSeconds} s. Walk-up needs ${cfg.awayCooldownSeconds} s '
        'away before it is ready again.',
      );
    }

    if (e.state == ProximityState.disarmed) {
      _cars.remove(vehicle.id);
      return null;
    }

    // Armed or approaching.
    if (prev == ProximityState.cooldownWaitingAway) {
      w
        ..awaySince = null
        ..lastAway = null;
      return ActivityEntry(
        at: now,
        kind: ActivityKind.info,
        title: 'Walk-up ready',
        detail: 'You have been away long enough. It will unlock when you are at the door.',
      );
    }
    if (!away) {
      final s = e.smoothedRssi;
      if (s != null && (w.best == null || s > w.best!)) w.best = s;
      return null;
    }
    final best = w.best;
    w.best = null;
    if (best == null || best < cfg.unlockRssiDbm - nearMissDb) return null;
    if (best < cfg.unlockRssiDbm) {
      return _note(
        w,
        now,
        'You came near, but the signal only got to ${approxDistance(best)}. It unlocks at '
        '${approxDistance(cfg.unlockRssiDbm)}. If you were at the door, calibrate the range.',
      );
    }
    return _note(w, now, 'You were at the door only for a moment: the signal did not hold steady long enough.');
  }

  ActivityEntry? _note(_Watch w, DateTime now, String why) {
    final last = w.lastNoteAt;
    if (last != null && now.difference(last) < minGap) return null;
    w.lastNoteAt = now;
    return activityNotSent(
        script: 'veh_unlock_safe', why: why, origin: ActivityOrigin.walkUp, at: now);
  }
}
