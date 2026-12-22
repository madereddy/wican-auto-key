// SPDX-License-Identifier: MPL-2.0
//
// "What happened with my car, and why": one plain-language line per command
// sent, refused or not attempted, per vehicle id. The point is the refusals: a
// walk-up unlock that did not happen must say why.
//
// Written by the dashboard (commands from the app) and by the Android walk-up
// guard, which runs in its own isolate with the app closed: it buffers entries
// (kStoreActivity) and the dashboard moves them here.
//
// Honesty: these are commands SENT, never door feedback. Privacy: entries stay
// on the phone and never hold Bluetooth ids, names, or raw error text.
//
// Pure Dart (test/activity_log_test.dart).
import 'dart:convert';

import 'script_run_result.dart';

enum ActivityKind {
  lock,
  unlock,
  panic,
  other,

  /// Something that should have happened did not.
  notDone,

  /// Sent, but the outcome is unclear: go and look at the car.
  checkCar,

  /// Background information (walk-up ready, Bluetooth off).
  info,
}

/// Who asked for a command.
enum ActivityOrigin {
  app('From the app'),
  walkUp('Walk-up'),
  button('From the notification or a tile'),
  relock('You walked away from the unlocked car'),
  bringup('Bring-up checklist');

  final String label;
  const ActivityOrigin(this.label);
}

class ActivityEntry {
  final DateTime at;
  final ActivityKind kind;
  final String title;
  final String detail;

  const ActivityEntry({required this.at, required this.kind, required this.title, this.detail = ''});

  Map<String, dynamic> toJson() => {
        't': at.toUtc().toIso8601String(),
        'k': kind.name,
        'm': title,
        if (detail.isNotEmpty) 'd': detail,
      };

  static ActivityEntry? fromJson(Object? j) {
    if (j is! Map || j['t'] is! String || j['m'] is! String) return null;
    final at = DateTime.tryParse(j['t'] as String);
    if (at == null) return null;
    return ActivityEntry(
      at: at.toLocal(),
      kind: ActivityKind.values.where((k) => k.name == j['k']).firstOrNull ?? ActivityKind.info,
      title: j['m'] as String,
      detail: j['d'] is String ? j['d'] as String : '',
    );
  }

  bool sameAs(ActivityEntry o) => at.isAtSameMomentAs(o.at) && title == o.title && detail == o.detail;
}

/// One car's history, newest first.
class ActivityLog {
  static const int maxEntries = 200;
  static const Duration keepFor = Duration(days: 60);

  final List<ActivityEntry> entries;
  const ActivityLog([this.entries = const []]);

  bool get isEmpty => entries.isEmpty;

  /// With [e] added; an exact repeat (the guard's buffer read twice) is ignored.
  ActivityLog add(ActivityEntry e, {DateTime? now}) {
    if (entries.any((x) => x.sameAs(e))) return this;
    final cutoff = (now ?? e.at).subtract(keepFor);
    final list = [...entries, e]
      ..sort((a, b) => b.at.compareTo(a.at))
      ..removeWhere((x) => x.at.isBefore(cutoff));
    return ActivityLog(List.unmodifiable(list.take(maxEntries)));
  }

  List<Map<String, dynamic>> toJson() => [for (final e in entries) e.toJson()];

  static ActivityLog fromJson(Object? j) {
    if (j is! List) return const ActivityLog();
    final list = j.map(ActivityEntry.fromJson).whereType<ActivityEntry>().toList()
      ..sort((a, b) => b.at.compareTo(a.at));
    return ActivityLog(List.unmodifiable(list.take(maxEntries)));
  }
}

/// (what was sent, what did not happen, kind) for a command script; null for
/// scripts that belong elsewhere (health scan) or do nothing to the car.
({String sent, String didNot, ActivityKind kind})? _words(String script) => switch (script) {
      'veh_lock' => (sent: 'Lock sent', didNot: 'Did not lock', kind: ActivityKind.lock),
      'veh_unlock' ||
      'veh_unlock_safe' =>
        (sent: 'Unlock sent', didNot: 'Did not unlock', kind: ActivityKind.unlock),
      'veh_trunk' => (sent: 'Trunk release sent', didNot: 'Did not open the trunk', kind: ActivityKind.other),
      'veh_lights' => (sent: 'Lights turned on', didNot: 'Did not turn on the lights', kind: ActivityKind.other),
      'veh_horn' => (sent: 'Horn chirp sent', didNot: 'Did not sound the horn', kind: ActivityKind.other),
      'veh_panic' => (sent: 'Panic sent', didNot: 'Panic did not start', kind: ActivityKind.panic),
      _ => null,
    };

/// The interlock's `BLOCKED` reason in plain words.
String plainBlockedReason(String reason) {
  final r = reason.toLowerCase();
  if (r.contains('may not transmit')) {
    return 'The WiCAN is not allowed to talk to the car. Run "Is my WiCAN ready?" to see which setting to change.';
  }
  if (r.contains('engine running')) return 'The engine was running.';
  if (r.contains('moving')) return 'The car was moving.';
  if (r.contains('unreadable')) return 'The car\'s answer to the safety check could not be read, so nothing was sent.';
  return 'The safety check on the car side said no: $reason.';
}

/// The entry for a command that reached the WiCAN, or null when [script] is
/// not something to list.
ActivityEntry? activityForRun({
  required String script,
  required ScriptRunResult run,
  required ActivityOrigin origin,
  required DateTime at,
}) {
  final w = _words(script);
  if (w == null) return null;
  ActivityEntry e(ActivityKind kind, String title, String why) =>
      ActivityEntry(at: at, kind: kind, title: title, detail: why.isEmpty ? origin.label : '${origin.label}. $why');
  return switch (run.kind) {
    ScriptRunKind.done => e(w.kind, w.sent, ''),
    ScriptRunKind.blocked => e(ActivityKind.notDone, w.didNot, plainBlockedReason(run.reason)),
    ScriptRunKind.refused =>
      e(ActivityKind.checkCar, w.sent, 'The car answered with an error, so it may not have worked: check it.'),
    ScriptRunKind.unconfirmed =>
      e(ActivityKind.checkCar, w.sent, 'No answer came back. It may or may not have worked: check the car.'),
    ScriptRunKind.failed => e(ActivityKind.notDone, w.didNot, '${_sentence(run.reason)}.'),
  };
}

/// The entry for a command that never went out (out of reach, engine running
/// by voltage, not at the door, ...).
ActivityEntry? activityNotSent({
  required String script,
  required String why,
  required ActivityOrigin origin,
  required DateTime at,
}) {
  final w = _words(script);
  if (w == null) return null;
  return ActivityEntry(at: at, kind: ActivityKind.notDone, title: w.didNot, detail: '${origin.label}. $why');
}

String _sentence(String s) => s.isEmpty ? s : s[0].toUpperCase() + s.substring(1);

/// Why a command never left, when the link could not be opened.
const String kCouldNotReachCar =
    'Could not connect: too far away, the WiCAN is asleep, or another phone is connected to it.';

// ------------------------------------------------- the guard's buffer --

const int kMaxBufferedActivity = 200;

/// Parses the guard's buffer `[{"id": vehicleId, ...entry}]`; junk is skipped.
List<({String vehicleId, ActivityEntry entry})> parseBufferedActivity(String? raw) {
  if (raw == null || raw.isEmpty) return const [];
  try {
    final list = jsonDecode(raw);
    if (list is! List) return const [];
    return [
      for (final j in list)
        if (j is Map && j['id'] is String)
          if (ActivityEntry.fromJson(j) case final ActivityEntry e) (vehicleId: j['id'] as String, entry: e),
    ];
  } catch (_) {
    return const [];
  }
}

String appendBufferedActivity(String? raw, String vehicleId, ActivityEntry entry) {
  final all = [...parseBufferedActivity(raw), (vehicleId: vehicleId, entry: entry)];
  final kept = all.length > kMaxBufferedActivity ? all.sublist(all.length - kMaxBufferedActivity) : all;
  return jsonEncode([
    for (final e in kept) {'id': e.vehicleId, ...e.entry.toJson()},
  ]);
}
