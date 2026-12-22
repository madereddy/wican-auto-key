// SPDX-License-Identifier: MPL-2.0
//
// Trying the walk-up guard before there is a car to unlock: the same engine,
// fed by a stand-in Bluetooth device, only writes down what it would have
// done. This file must stay without any way to reach a device
// (test/guard_trial_test.dart checks its source).
import 'dart:convert';

import '../models/vehicle_profile.dart';
import 'proximity_engine.dart';

const String kStoreGuardTrial = 'guard_trial_json';
const String kStoreGuardTrialLog = 'guard_trial_log_json';

DateTime? _time(Object? v) => v is String ? DateTime.tryParse(v)?.toUtc() : null;

class TrialConfig {
  final DateTime startedAt;
  final String? standInAddress;
  final String? standInName;
  final DateTime? pickedAt;

  const TrialConfig({required this.startedAt, this.standInAddress, this.standInName, this.pickedAt});

  Map<String, dynamic> toJson() => {
        'started': startedAt.toUtc().toIso8601String(),
        'address': ?standInAddress,
        'name': ?standInName,
        'picked': ?pickedAt?.toUtc().toIso8601String(),
      };

  static TrialConfig? tryParse(String? raw) {
    if (raw == null || raw.isEmpty) return null;
    try {
      final j = jsonDecode(raw);
      final started = j is Map ? _time(j['started']) : null;
      if (j is! Map || started == null) return null;
      return TrialConfig(
        startedAt: started,
        standInAddress: j['address'] is String ? j['address'] as String : null,
        standInName: j['name'] is String ? j['name'] as String : null,
        pickedAt: _time(j['picked']),
      );
    } catch (_) {
      return null;
    }
  }
}

enum TrialEventKind {
  /// Away long enough: the next approach counts.
  armed,

  /// A real car would have been sent an unlock now.
  wouldUnlock,

  /// Came back into range but never within unlocking distance.
  seenNotClose,
}

class TrialEvent {
  final DateTime at;
  final TrialEventKind kind;
  const TrialEvent(this.at, this.kind);
}

class TrialLog {
  static const int maxEvents = 200;

  final List<TrialEvent> events;
  final DateTime? lastSeenAt;

  const TrialLog({this.events = const [], this.lastSeenAt});

  Map<String, dynamic> toJson() => {
        'events': [
          for (final e in events) {'t': e.at.toUtc().toIso8601String(), 'k': e.kind.name},
        ],
        'seen': ?lastSeenAt?.toUtc().toIso8601String(),
      };

  factory TrialLog.fromJson(Object? json) {
    if (json is! Map) return const TrialLog();
    final raw = json['events'];
    final events = <TrialEvent>[];
    if (raw is List) {
      for (final e in raw) {
        if (e is! Map) continue;
        final at = _time(e['t']);
        final kind = TrialEventKind.values.asNameMap()[e['k']];
        if (at != null && kind != null) events.add(TrialEvent(at, kind));
      }
    }
    return TrialLog(events: events, lastSeenAt: _time(json['seen']));
  }
}

/// A trial must never share the guard with a real car.
bool trialMayRun({required bool anyCarWatched, required TrialConfig? config}) =>
    !anyCarWatched && config != null;

/// Many devices change their address every 15 minutes or so. One seen again
/// 20 minutes after it was picked keeps its address.
bool standInIsSteady(TrialConfig config, TrialLog log) {
  final picked = config.pickedAt;
  final seen = log.lastSeenAt;
  return picked != null && seen != null && seen.difference(picked) >= const Duration(minutes: 20);
}

class GuardTrial {
  static const Duration _goneAfter = Duration(seconds: 60);
  static const Duration _notCloseAfter = Duration(minutes: 10);

  final TrialConfig config;
  final DateTime Function() _clock;
  final ProximityEngine _engine;
  final List<TrialEvent> _events;
  DateTime? _lastSeenAt;

  int? _windowBestRssi;
  DateTime? _lastAdvertAt;

  // The current return to the stand-in while armed.
  DateTime? _inRangeSince;
  DateTime? _lastInRangeAt;
  bool _notCloseLogged = false;

  GuardTrial({required this.config, TrialLog? log, DateTime Function()? clock})
      : _clock = clock ?? DateTime.now,
        // The same defaults a car starts with.
        _engine = ProximityEngine(config: const ProximityConfig(enabled: true), clock: clock),
        _events = [...?log?.events],
        _lastSeenAt = log?.lastSeenAt;

  TrialLog get log => TrialLog(events: [..._events], lastSeenAt: _lastSeenAt);

  bool get armedOrApproaching =>
      _engine.state == ProximityState.armedAway || _engine.state == ProximityState.approaching;

  void onAdvert(String address, int rssi, DateTime at) {
    if (address.toUpperCase() != config.standInAddress?.toUpperCase()) return;
    // Scan results are re-emitted; only fresh ones count.
    // Never compare which is newer: the phone's clock can be set back.
    final last = _lastAdvertAt;
    if (at == last) return;
    _lastAdvertAt = at;
    _lastSeenAt = _clock().toUtc();
    final best = _windowBestRssi;
    if (best == null || rssi > best) _windowBestRssi = rssi;
  }

  /// A link to the stand-in was held for a while: the phone is at it, so only
  /// a new absence can arm the trial again.
  void markAtStandIn() {
    _engine.markUnlockedNow();
    _endReturn();
  }

  /// Closes one 2 s sampling window.
  TrialEvent? tick({required bool samplingPaused}) {
    final rssi = _windowBestRssi;
    _windowBestRssi = null;
    if (config.standInAddress == null || samplingPaused) return null;

    final now = _clock();
    final wasArmed = armedOrApproaching;
    final eval = _engine.onScanSample(rssi: rssi);

    if (eval.trigger == ProximityTrigger.stage2DoorstepUnlock) {
      _endReturn();
      return _add(now, TrialEventKind.wouldUnlock);
    }
    if (!wasArmed) {
      if (!armedOrApproaching) return null;
      _endReturn();
      return _add(now, TrialEventKind.armed);
    }

    if (rssi != null && rssi > _engine.config.awayRssiDbm) {
      _inRangeSince ??= now;
      _lastInRangeAt = now;
      if (!_notCloseLogged && now.difference(_inRangeSince!) >= _notCloseAfter) {
        _notCloseLogged = true;
        return _add(now, TrialEventKind.seenNotClose);
      }
    } else if (_lastInRangeAt != null && now.difference(_lastInRangeAt!) >= _goneAfter) {
      final alreadyLogged = _notCloseLogged;
      _endReturn();
      if (!alreadyLogged) return _add(now, TrialEventKind.seenNotClose);
    }
    return null;
  }

  void _endReturn() {
    _inRangeSince = null;
    _lastInRangeAt = null;
    _notCloseLogged = false;
  }

  TrialEvent _add(DateTime at, TrialEventKind kind) {
    final e = TrialEvent(at.toUtc(), kind);
    _events.add(e);
    if (_events.length > TrialLog.maxEvents) _events.removeAt(0);
    return e;
  }
}
