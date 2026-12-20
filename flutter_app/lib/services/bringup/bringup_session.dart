// SPDX-License-Identifier: MPL-2.0
//
// What happened at each bring-up step for one car, and the shareable report.
// Pure Dart. The report never contains the WiCAN's BLE id / name, RSSI or any
// secret: it is meant to be pasted into an issue or a chat.
import 'bringup_plan.dart';

/// Output kept per step (WiCAN caps a run's output at 4 KB as well).
const int kMaxStoredOutput = 4096;

class StepRecord {
  final StepVerdict verdict;

  /// What the output rule / battery reading said, before the observation.
  final StepVerdict? ruleVerdict;
  final String summary;
  final String output;

  /// Answer to the step's yes/no observation, if asked.
  final bool? observed;
  final String notes;
  final DateTime? at;

  const StepRecord({
    this.verdict = StepVerdict.pending,
    this.ruleVerdict,
    this.summary = '',
    this.output = '',
    this.observed,
    this.notes = '',
    this.at,
  });

  StepRecord copyWith({
    StepVerdict? verdict,
    StepVerdict? ruleVerdict,
    String? summary,
    String? output,
    bool? observed,
    bool clearObserved = false,
    String? notes,
    DateTime? at,
  }) =>
      StepRecord(
        verdict: verdict ?? this.verdict,
        ruleVerdict: ruleVerdict ?? this.ruleVerdict,
        summary: summary ?? this.summary,
        output: output ?? this.output,
        observed: clearObserved ? null : (observed ?? this.observed),
        notes: notes ?? this.notes,
        at: at ?? this.at,
      );

  Map<String, dynamic> toJson() => {
        'verdict': verdict.name,
        if (ruleVerdict != null) 'ruleVerdict': ruleVerdict!.name,
        'summary': summary,
        'output': output,
        if (observed != null) 'observed': observed,
        'notes': notes,
        if (at != null) 'at': at!.toIso8601String(),
      };

  factory StepRecord.fromJson(Object? json) {
    if (json is! Map) return const StepRecord();
    return StepRecord(
      verdict: StepVerdict.values.firstWhere((v) => v.name == json['verdict'], orElse: () => StepVerdict.pending),
      ruleVerdict: StepVerdict.values.where((v) => v.name == json['ruleVerdict']).firstOrNull,
      summary: json['summary'] as String? ?? '',
      output: json['output'] as String? ?? '',
      observed: json['observed'] as bool?,
      notes: json['notes'] as String? ?? '',
      at: DateTime.tryParse(json['at'] as String? ?? ''),
    );
  }
}

/// Combines the script's own verdict with the user's observation: a "No"
/// always fails the step, and an observation never upgrades a failed run.
StepVerdict combineVerdict(StepVerdict? fromOutput, bool? observed, {required bool hasObservation}) {
  if (observed == false) return StepVerdict.fail;
  if (fromOutput == StepVerdict.fail) return StepVerdict.fail;
  if (hasObservation && observed == null) {
    return fromOutput == StepVerdict.warn ? StepVerdict.warn : StepVerdict.pending;
  }
  return fromOutput ?? (observed == true ? StepVerdict.pass : StepVerdict.pending);
}

class BringupSession {
  final String vehicleId;
  final String packId;
  final Map<String, StepRecord> records;

  const BringupSession({required this.vehicleId, required this.packId, this.records = const {}});

  StepRecord recordOf(String stepId) => records[stepId] ?? const StepRecord();

  BringupSession withRecord(String stepId, StepRecord record) {
    final trimmed = record.output.length > kMaxStoredOutput
        ? record.copyWith(output: '${record.output.substring(0, kMaxStoredOutput)}\n…(truncated)')
        : record;
    return BringupSession(vehicleId: vehicleId, packId: packId, records: {...records, stepId: trimmed});
  }

  int doneCount(BringupPlan plan) => plan.steps
      .where((s) => const {StepVerdict.pass, StepVerdict.warn, StepVerdict.skipped}.contains(recordOf(s.id).verdict))
      .length;

  /// The first `stopOnFail` step that failed, if any. Later actuating steps
  /// must not run while it stands.
  BringupStep? blockingFailure(BringupPlan plan) {
    for (final s in plan.steps) {
      if (s.stopOnFail && recordOf(s.id).verdict == StepVerdict.fail) return s;
    }
    return null;
  }

  /// May [step] be run now? Null = yes, otherwise the reason it may not.
  String? lockReason(BringupPlan plan, BringupStep step) {
    if (!step.actuates) return null;
    final idx = plan.steps.indexOf(step);
    for (final s in plan.steps.take(idx < 0 ? 0 : idx)) {
      if (s.stopOnFail && recordOf(s.id).verdict == StepVerdict.fail) {
        return 'Locked: "${s.title}" failed. Fix that first.';
      }
    }
    return null;
  }

  Map<String, dynamic> toJson() => {
        'vehicleId': vehicleId,
        'packId': packId,
        'records': {for (final e in records.entries) e.key: e.value.toJson()},
      };

  factory BringupSession.fromJson(Object? json, {required String vehicleId, required String packId}) {
    if (json is! Map || json['packId'] != packId) {
      return BringupSession(vehicleId: vehicleId, packId: packId);
    }
    final raw = json['records'];
    return BringupSession(
      vehicleId: vehicleId,
      packId: packId,
      records: {
        if (raw is Map)
          for (final e in raw.entries) e.key.toString(): StepRecord.fromJson(e.value),
      },
    );
  }
}

const _icons = {
  StepVerdict.pending: '[ ]',
  StepVerdict.pass: '[PASS]',
  StepVerdict.warn: '[WARN]',
  StepVerdict.fail: '[FAIL]',
  StepVerdict.skipped: '[SKIP]',
};

/// Markdown report for an issue / a chat with the coding agent.
String buildBringupReport({
  required BringupPlan plan,
  required BringupSession session,
  required String vehicleName,
  String? appVersion,
  DateTime? now,
}) {
  final b = StringBuffer()
    ..writeln('# ${plan.title}: $vehicleName')
    ..writeln()
    ..writeln('- Pack: `${plan.packId}`')
    ..writeln('- Progress: ${session.doneCount(plan)} of ${plan.steps.length} steps done')
    ..writeln('- Generated: ${(now ?? DateTime.now()).toIso8601String()}');
  if (appVersion != null) b.writeln('- App: $appVersion');
  final stop = session.blockingFailure(plan);
  if (stop != null) b.writeln('- **Stopped at: ${stop.title}**');
  b.writeln();
  var n = 0;
  for (final s in plan.steps) {
    n++;
    final r = session.recordOf(s.id);
    b.writeln('## $n. ${_icons[r.verdict]} ${s.title}');
    if (s.script != null) b.writeln('Script: `${s.script}`');
    if (s.precondition != null) b.writeln('Condition: ${s.precondition}');
    if (r.at != null) b.writeln('When: ${r.at!.toIso8601String()}');
    if (r.summary.isNotEmpty) b.writeln('Result: ${r.summary}');
    if (s.observation != null && r.observed != null) {
      b.writeln('${s.observation} **${r.observed! ? 'Yes' : 'No'}**');
    }
    if (r.notes.trim().isNotEmpty) b.writeln('Notes: ${r.notes.trim()}');
    if (r.output.trim().isNotEmpty) {
      b
        ..writeln()
        ..writeln('```')
        ..writeln(r.output.trim().replaceAll('```', "'''"))
        ..writeln('```');
    }
    b.writeln();
  }
  return b.toString();
}
