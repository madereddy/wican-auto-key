import 'dart:convert';

import '../models/vehicle_profile.dart';
import 'held_link_tracker.dart';
import 'proximity_engine.dart';
import 'walk_away_relock.dart';

/// One advertisement from the shared FFF0-filtered scan, decoupled from
/// `flutter_blue_plus` so routing can be unit tested.
class AdvertSample {
  /// Remote id (MAC on Android).
  final String address;

  /// Advertised name (`WiC_<device id>` on WiCAN PRO), if any.
  final String? advName;
  final int rssi;
  final DateTime timestamp;

  const AdvertSample({
    required this.address,
    this.advName,
    required this.rssi,
    required this.timestamp,
  });
}

enum RouterActionKind { welcomeLights, unlock, requestTapConfirm, relock }

/// Something the foreground service should do for one car after a tick.
class RouterAction {
  final String vehicleId;
  final RouterActionKind kind;
  final ProximityEvaluation? evaluation;
  final int? rssi;

  const RouterAction({
    required this.vehicleId,
    required this.kind,
    this.evaluation,
    this.rssi,
  });
}

/// Per-car result of one tick (what to show in the UI banner / notification).
class VehicleTickUpdate {
  final String vehicleId;
  final ProximityEvaluation evaluation;
  final int? rssi;
  final bool stateChanged;

  const VehicleTickUpdate({
    required this.vehicleId,
    required this.evaluation,
    required this.rssi,
    required this.stateChanged,
  });
}

class RouterTickResult {
  /// `true` when our own GATT link was open: no engine was fed.
  final bool suppressed;
  final List<VehicleTickUpdate> updates;
  final List<RouterAction> actions;

  const RouterTickResult({
    required this.suppressed,
    this.updates = const [],
    this.actions = const [],
  });
}

/// Which notification button was pressed. Buttons carry no payload, so the
/// router decides which car each one refers to (see
/// [MultiVehicleProximityRouter.resolveButtonTarget]).
enum NotificationButtonKind { unlock, lockMeIn, panic }

class _VehicleGuard {
  VehicleProfile vehicle;
  ProximityEngine engine;
  WalkAwayRelockGuard relock;

  /// Timestamp of the last advert per address (a WiCAN changes its private
  /// address, and the old entry stays in the scan results for a while).
  final Map<String, DateTime> lastAdvertAt = {};
  int? windowBestRssi;

  /// When this car's current sampling window opened (null: not known yet).
  DateTime? windowOpenedAt;
  DateTime? lastSeenAt;
  int? lastRssi;
  ProximityState? lastNotifiedState;
  String? lastReason;

  _VehicleGuard({
    required this.vehicle,
    required this.engine,
    required this.relock,
  });
}

/// Pure-Dart routing core of the Android multi-car walk-up guard.
///
/// ONE shared scan feeds this router; it matches each advertisement to the
/// paired car it belongs to (bonded address, else the stable `WiC_` name) and
/// keeps an independent [ProximityEngine] + [WalkAwayRelockGuard] per vehicle
/// id, so every safety invariant (away-cooldown, 3-sample average,
/// consecutive confirmations, start-in-cooldown on enable) holds per car.
///
/// Safety rules enforced here:
/// - A car that is newly enabled, or whose WiCAN id changed, gets a NEW
///   engine that starts in away-cooldown. Other cars keep their state.
/// - While a GATT link to ANY WiCAN is open, whoever opened it (`linkOpen`,
///   from [HeldLinkTracker]), no engine or
///   relock guard is fed (the radio and scan are shared; WiCAN also stops
///   advertising while connected, which would look like "walked away").
///   The window sample is dropped.
///
/// Notification buttons (no payload) resolve to a car as follows:
/// - **Lock me in** → the most recently unlocked car still believed unlocked.
/// - **Unlock** (tap-to-confirm) → the car with the newest pending tap-to-confirm
///   request, else the strongest recently seen car.
/// - **Panic** → the strongest car seen in the last [recentSeenWindow], else
///   the most recently unlocked, else the most recently seen, else the first.
class MultiVehicleProximityRouter {
  static const Duration recentSeenWindow = Duration(seconds: 30);
  static const Duration tapConfirmValidFor = Duration(seconds: 120);

  /// Shortest window of an armed car that is being heard: the walk-up reacts
  /// at iPhone speed (rssiSampleInterval in WicanIosProximityBridge.swift).
  static const Duration quickWindow = Duration(milliseconds: 500);

  /// Silence this long is a sample of its own ("not seen").
  static const Duration fullWindow = Duration(seconds: 2);

  /// Timers fire a little early or late; a window this close to full is full.
  static const Duration _tickSlack = Duration(milliseconds: 250);

  final DateTime Function() _clock;
  final Map<String, _VehicleGuard> _guards = {};

  /// Most recent last. Cars believed unlocked (an unlock succeeded, no lock since).
  final List<String> _unlockedRecency = [];
  String? _tapConfirmId;
  DateTime? _tapConfirmAt;

  MultiVehicleProximityRouter({DateTime Function()? clock})
      : _clock = clock ?? DateTime.now;

  bool get isEmpty => _guards.isEmpty;
  int get count => _guards.length;
  Iterable<String> get vehicleIds => _guards.keys;
  VehicleProfile? vehicle(String id) => _guards[id]?.vehicle;
  ProximityState? stateOf(String id) => _guards[id]?.engine.state;
  ProximityEngine? engineOf(String id) => _guards[id]?.engine;
  WalkAwayRelockGuard? relockOf(String id) => _guards[id]?.relock;

  static bool isEligible(VehicleProfile v) =>
      v.bleDeviceId != null && v.proximity.enabled;

  /// `true` if any car is armed or approaching (scan `lowLatency`).
  bool get anyArmedOrApproaching => _guards.values.any((g) =>
      g.engine.state == ProximityState.armedAway ||
      g.engine.state == ProximityState.approaching);

  bool get anyApproaching =>
      _guards.values.any((g) => g.engine.state == ProximityState.approaching);

  /// Applies the app's full vehicle list. Only cars with a paired WiCAN and
  /// proximity enabled are watched.
  void sync(List<VehicleProfile> vehicles) {
    final eligible = vehicles.where(isEligible).toList();
    final ids = eligible.map((v) => v.id).toSet();

    _guards.removeWhere((id, _) => !ids.contains(id));
    _unlockedRecency.removeWhere((id) => !ids.contains(id));
    if (_tapConfirmId != null && !ids.contains(_tapConfirmId)) {
      _tapConfirmId = null;
      _tapConfirmAt = null;
    }

    for (final v in eligible) {
      final existing = _guards[v.id];
      final deviceChanged = existing != null &&
          existing.vehicle.bleDeviceId?.toUpperCase() != v.bleDeviceId?.toUpperCase();
      if (existing == null || deviceChanged) {
        // Newly enabled / new WiCAN: always start in away-cooldown.
        _guards[v.id] = _VehicleGuard(
          vehicle: v,
          engine: ProximityEngine(config: v.proximity, clock: _clock),
          relock: WalkAwayRelockGuard(config: v.proximity, clock: _clock),
        );
        _unlockedRecency.remove(v.id);
        if (_tapConfirmId == v.id) {
          _tapConfirmId = null;
          _tapConfirmAt = null;
        }
      } else {
        existing.vehicle = v;
        existing.engine.updateConfig(v.proximity);
        existing.relock.updateConfig(v.proximity);
      }
    }
  }

  _VehicleGuard? _match(AdvertSample s) => _matchDevice(s.address, s.advName);

  _VehicleGuard? _matchDevice(String rawAddress, String? name) {
    final address = rawAddress.toUpperCase();
    for (final g in _guards.values) {
      if (g.vehicle.bleDeviceId?.toUpperCase() == address) return g;
    }
    // WiCAN PRO advertises from a rotating resolvable private address; its
    // advertised name WiC_<device id> is stable, so fall back to the name.
    if (name == null || name.isEmpty) return null;
    for (final g in _guards.values) {
      final paired = g.vehicle.bleDeviceName;
      if (paired != null && paired.startsWith('WiC_') && paired == name) return g;
    }
    return null;
  }

  /// Which car (if any) an advertisement belongs to.
  String? vehicleIdFor(AdvertSample s) => _match(s)?.vehicle.id;

  /// Which watched cars are among the [devices] Android reports as connected.
  Set<String> connectedVehicleIds(Iterable<ConnectedDevice> devices) =>
      {for (final d in devices) ?_matchDevice(d.address, d.name)?.vehicle.id};

  /// The phone is evidently at [vehicleId] (a link to it has been held): the
  /// next walk-up needs a full away-cooldown. Walk-away relock is untouched.
  void markAtCar(String vehicleId) => _guards[vehicleId]?.engine.markUnlockedNow();

  /// Feeds fresh advertisements from the shared scan.
  void onAdverts(Iterable<AdvertSample> samples) {
    for (final s in samples) {
      final g = _match(s);
      if (g == null) continue;
      // scanResults re-emits the accumulated list; only count fresh adverts.
      // Never compare which is newer: the phone's clock can be set back.
      if (g.lastAdvertAt.remove(s.address) case final last?) {
        g.lastAdvertAt[s.address] = s.timestamp; // moves it to the end
        if (last == s.timestamp) continue;
      } else {
        g.lastAdvertAt[s.address] = s.timestamp;
        if (g.lastAdvertAt.length > 64) g.lastAdvertAt.remove(g.lastAdvertAt.keys.first);
      }
      if (g.windowBestRssi == null || s.rssi > g.windowBestRssi!) {
        g.windowBestRssi = s.rssi;
      }
      g.lastSeenAt = _clock();
      g.lastRssi = s.rssi;
    }
  }

  /// Armed cars take quick windows. Not while walk-away relock watches the car:
  /// it keeps its 2 s pace, so a short fade beside the car never locks it.
  bool _isQuick(_VehicleGuard g) =>
      !g.relock.isWatching &&
      (g.engine.state == ProximityState.armedAway || g.engine.state == ProximityState.approaching);

  /// Time since [g]'s window opened, or null when unknown (first window, or
  /// the phone's clock was set back): the window then counts as full.
  Duration? _windowAge(_VehicleGuard g, DateTime now) {
    final age = g.windowOpenedAt == null ? null : now.difference(g.windowOpenedAt!);
    return age == null || age.isNegative ? null : age;
  }

  bool _quickReady(_VehicleGuard g, DateTime now) {
    if (g.windowBestRssi == null || !_isQuick(g)) return false;
    final age = _windowAge(g, now);
    return age == null || age >= quickWindow;
  }

  /// `true` when a fresh advert of an armed car is worth a [tick] with
  /// `quick: true` now, instead of at the end of the 2 s window.
  bool get quickSampleReady {
    final now = _clock();
    return _guards.values.any((g) => _quickReady(g, now));
  }

  /// Closes the sampling windows that are due.
  ///
  /// The regular tick (every [fullWindow]) closes every car's window. A
  /// [quick] tick, right after an advert, closes only the windows of armed
  /// cars that were heard for at least [quickWindow]. It never reports a car
  /// as unseen, and a regular tick soon after one waits for a full window
  /// before it does: a short silence is not "walked away".
  RouterTickResult tick({required bool linkOpen, bool quick = false}) {
    final now = _clock();
    // Always take (and reset) every window so stale samples never leak across.
    final samples = <String, int?>{};
    for (final entry in _guards.entries) {
      final g = entry.value;
      if (!linkOpen) {
        if (quick) {
          if (!_quickReady(g, now)) continue;
        } else if (_isQuick(g) && !_quickReady(g, now)) {
          final age = _windowAge(g, now);
          if (age != null && age < fullWindow - _tickSlack) continue;
        }
      }
      samples[entry.key] = g.windowBestRssi;
      g.windowBestRssi = null;
      g.windowOpenedAt = now;
    }
    if (linkOpen) {
      return const RouterTickResult(suppressed: true);
    }

    final updates = <VehicleTickUpdate>[];
    final actions = <RouterAction>[];
    for (final entry in _guards.entries) {
      final id = entry.key;
      final g = entry.value;
      if (!samples.containsKey(id)) continue; // its window is still open
      final sample = samples[id];
      final eval = g.engine.onScanSample(rssi: sample);
      g.lastReason = eval.reason;

      // Walk-away relock: the doors were unlocked recently and the signal is
      // fading. Locking needs no voltage check (always the safe direction).
      final relock = g.relock.onSample(rssi: sample);
      if (relock == RelockDecision.relockNow) {
        actions.add(RouterAction(
          vehicleId: id,
          kind: RouterActionKind.relock,
          evaluation: eval,
          rssi: sample,
        ));
      }

      final changed = eval.state != g.lastNotifiedState ||
          eval.trigger != ProximityTrigger.none;
      g.lastNotifiedState = eval.state;
      updates.add(VehicleTickUpdate(
        vehicleId: id,
        evaluation: eval,
        rssi: sample,
        stateChanged: changed,
      ));

      switch (eval.trigger) {
        case ProximityTrigger.stage1WelcomeLights:
          actions.add(RouterAction(
              vehicleId: id,
              kind: RouterActionKind.welcomeLights,
              evaluation: eval,
              rssi: sample));
          break;
        case ProximityTrigger.stage2DoorstepUnlock:
          actions.add(RouterAction(
              vehicleId: id,
              kind: RouterActionKind.unlock,
              evaluation: eval,
              rssi: sample));
          break;
        case ProximityTrigger.stage2RequestTapConfirmation:
          _tapConfirmId = id;
          _tapConfirmAt = _clock();
          actions.add(RouterAction(
              vehicleId: id,
              kind: RouterActionKind.requestTapConfirm,
              evaluation: eval,
              rssi: sample));
          break;
        case ProximityTrigger.none:
          break;
      }
    }
    return RouterTickResult(suppressed: false, updates: updates, actions: actions);
  }

  // ---- lock state ----

  /// A lock or unlock reached car [vehicleId] (walk-up, notification or app).
  void onLockCommanded(String vehicleId, {required bool locked}) {
    final g = _guards[vehicleId];
    if (locked) {
      g?.relock.cancel();
      _unlockedRecency.remove(vehicleId);
      return;
    }
    if (g != null) {
      // Unlocked by hand (app / notification) while near the car: the next
      // walk-up must still wait for a full away-cooldown.
      g.engine.markUnlockedNow();
      g.relock.armAfterUnlock();
    }
    _unlockedRecency
      ..remove(vehicleId)
      ..add(vehicleId);
    if (_tapConfirmId == vehicleId) {
      _tapConfirmId = null;
      _tapConfirmAt = null;
    }
  }

  /// The user pressed "Unlock" on a notification for [vehicleId].
  void onManualUnlockPressed(String vehicleId) {
    _guards[vehicleId]?.engine.markUnlockedNow();
  }

  void forceArm(String vehicleId) => _guards[vehicleId]?.engine.forceArmForTesting();

  // ---- notification target resolution ----

  /// Car "Lock me in" currently refers to (most recent unlock), if any.
  String? get lockMeInTargetId =>
      _unlockedRecency.isEmpty ? null : _unlockedRecency.last;

  /// Car with a still-valid pending tap-to-confirm request, if any.
  String? get pendingTapConfirmId {
    final id = _tapConfirmId;
    final at = _tapConfirmAt;
    if (id == null || at == null || !_guards.containsKey(id)) return null;
    if (_clock().difference(at) > tapConfirmValidFor) return null;
    return id;
  }

  /// Strongest car seen within [recentSeenWindow], else the most recently seen.
  String? get strongestRecentId {
    final now = _clock();
    String? best;
    var bestRssi = -1000;
    for (final e in _guards.entries) {
      final seen = e.value.lastSeenAt;
      final rssi = e.value.lastRssi;
      if (seen == null || rssi == null) continue;
      if (now.difference(seen) <= recentSeenWindow && rssi > bestRssi) {
        best = e.key;
        bestRssi = rssi;
      }
    }
    if (best != null) return best;
    DateTime? newest;
    for (final e in _guards.entries) {
      final seen = e.value.lastSeenAt;
      if (seen != null && (newest == null || seen.isAfter(newest))) {
        newest = seen;
        best = e.key;
      }
    }
    return best;
  }

  /// Which car does a payload-less notification [button] act on?
  String? resolveButtonTarget(NotificationButtonKind button) {
    switch (button) {
      case NotificationButtonKind.lockMeIn:
        return lockMeInTargetId ?? strongestRecentId ?? _firstId;
      case NotificationButtonKind.unlock:
        return pendingTapConfirmId ?? strongestRecentId ?? _firstId;
      case NotificationButtonKind.panic:
        return strongestRecentId ?? lockMeInTargetId ?? _firstId;
    }
  }

  String? get _firstId => _guards.isEmpty ? null : _guards.keys.first;

  // ---- notification summary ----

  String get summaryTitle {
    if (_guards.length == 1) {
      return 'Auto-Key • ${_guards.values.first.vehicle.displayName}';
    }
    return 'Watching ${_guards.length} cars';
  }

  String get summaryText {
    if (_guards.isEmpty) return 'No cars with walk-up guard enabled';
    if (_guards.length == 1) {
      final g = _guards.values.first;
      return g.lastReason ?? _stateLabel(g.engine.state);
    }
    return _guards.values
        .map((g) => '${g.vehicle.displayName}: ${_stateLabel(g.engine.state)}')
        .join(' · ');
  }

  static String _stateLabel(ProximityState s) {
    switch (s) {
      case ProximityState.armedAway:
        return 'armed';
      case ProximityState.approaching:
        return 'approaching';
      case ProximityState.cooldownWaitingAway:
        return 'arming';
      case ProximityState.disarmed:
        return 'off';
    }
  }
}

/// Parses the persisted vehicle list for the foreground-service isolate.
/// Reads [vehiclesJson] (JSON array); when absent falls back once to the
/// legacy single-vehicle [legacyVehicleJson] (`active_vehicle_json`).
List<VehicleProfile> parseStoredVehicles({
  String? vehiclesJson,
  String? legacyVehicleJson,
}) {
  try {
    if (vehiclesJson != null && vehiclesJson.isNotEmpty) {
      return parseVehicleList(vehiclesJson).$1;
    }
    if (legacyVehicleJson != null && legacyVehicleJson.isNotEmpty) {
      return [
        VehicleProfile.fromJson(
          Map<String, dynamic>.from(jsonDecode(legacyVehicleJson) as Map),
        ),
      ];
    }
  } catch (_) {}
  return const [];
}
