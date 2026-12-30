// SPDX-License-Identifier: MPL-2.0
//
// Bring-up wizard: the ordered first-time-at-the-car checklist for a script
// pack, and the rules that read each probe's output. Pure Dart (no Flutter,
// no I/O) so every rule is unit tested. The steps mirror the pack READMEs
// (berry_scripts/<pack>/README.md); keep them in step when either changes.
import 'dart:convert';

import '../../models/pack_identity.dart';

enum StepKind {
  /// Runs one Berry script on the WiCAN and reads its output.
  script,

  /// Reads the 12 V battery (`GET /api/battery`).
  battery,

  /// Done by hand (or on a computer); the user records what happened.
  manual,
}

enum StepVerdict { pending, pass, warn, fail, skipped }

class StepCheck {
  final StepVerdict verdict;
  final String summary;
  const StepCheck(this.verdict, this.summary);
}

/// Reads a script's output (log lines) and the HTTP status of the run.
typedef OutputRule = StepCheck Function(String output, int httpStatus);

/// Reads a script's output together with the saved outputs of earlier steps
/// (in [BringupStep.compareWith] order; '' for a step that has not run).
typedef CompareRule = StepCheck Function(String output, int httpStatus, List<String> earlier);

class BringupStep {
  final String id;
  final String title;

  /// One line: why this step exists.
  final String why;
  final List<String> instructions;

  /// A condition the user must confirm before the step may run
  /// (e.g. "Engine idling in Park"). Null = none.
  final String? precondition;
  final StepKind kind;
  final String? script;

  /// Run right after [script], as part of the same step; the outputs are joined.
  final List<String> moreScripts;

  /// True when the script can move something on the car if the step's
  /// expectation is wrong (e.g. the interlock check runs the real trunk script).
  final bool actuates;

  /// True for a read-only probe outside the 9-script contract. Such scripts may
  /// run on a telemetry-only pack once `veh_info` has matched.
  final bool readOnlyProbe;

  /// A failure here means: stop, later actuating steps stay locked.
  final bool stopOnFail;

  /// Rule for script output (script steps). Null = the user's observation decides.
  final OutputRule? rule;

  /// Yes/no question about what the car did. A "No" fails the step.
  final String? observation;

  /// Battery steps: the reading must be inside [minVolts, maxVolts].
  final double? minVolts;
  final double? maxVolts;

  /// Something that needs a computer (edit + re-upload, J2534 capture, ...).
  final String? computerNote;

  /// Steps whose saved outputs [compareRule] reads. When [compareRule] is set
  /// it replaces [rule].
  final List<String> compareWith;
  final CompareRule? compareRule;

  const BringupStep({
    required this.id,
    required this.title,
    required this.why,
    required this.kind,
    this.instructions = const [],
    this.precondition,
    this.script,
    this.moreScripts = const [],
    this.actuates = false,
    this.readOnlyProbe = false,
    this.stopOnFail = false,
    this.rule,
    this.observation,
    this.minVolts,
    this.maxVolts,
    this.computerNote,
    this.compareWith = const [],
    this.compareRule,
  });

  /// Applies [compareRule] (with the earlier outputs) or [rule]; null when the
  /// step has neither.
  StepCheck? check(String output, int httpStatus, String Function(String stepId) outputOf) {
    final cmp = compareRule;
    if (cmp != null) return cmp(output, httpStatus, [for (final id in compareWith) outputOf(id)]);
    return rule?.call(output, httpStatus);
  }
}

class BringupPlan {
  final String packId;
  final String title;
  final String intro;
  final List<BringupStep> steps;
  const BringupPlan({required this.packId, required this.title, required this.intro, required this.steps});

  BringupStep? step(String id) {
    for (final s in steps) {
      if (s.id == id) return s;
    }
    return null;
  }

  Set<String> get readOnlyProbeScripts =>
      {for (final s in steps) if (s.readOnlyProbe && s.script != null) ...[s.script!, ...s.moreScripts]};
}

// ---------------------------------------------------------------- output ----

/// The script's log text from a `POST /api/scripts/run` response body:
/// the JSON `output` field when present, otherwise the body as-is.
String scriptOutputOf(String body) {
  try {
    final j = jsonDecode(body);
    if (j is Map && j['output'] is String) return j['output'] as String;
  } catch (_) {}
  return body;
}

List<String> _lines(String output) =>
    output.split(RegExp(r'\r?\n')).map((l) => l.trim()).where((l) => l.isNotEmpty).toList();

StepCheck? _httpProblem(int status) {
  if (status == 404) {
    return const StepCheck(StepVerdict.fail,
        'Script not installed on this WiCAN. Install it in Setup → Install Scripts and retry.');
  }
  if (status == 409) {
    return const StepCheck(StepVerdict.warn, 'WiCAN was busy running another script. Retry in a few seconds.');
  }
  if (status < 200 || status >= 300) {
    return StepCheck(StepVerdict.fail, 'The run failed (HTTP $status).');
  }
  return null;
}

/// veh_info: the WiCAN must report this pack.
OutputRule identityRule(String expectedPack) => (out, status) {
      final http = _httpProblem(status);
      if (http != null) return http;
      final r = PackIdentity.parseReport(out);
      if (r == null) {
        return const StepCheck(StepVerdict.fail, 'No pack identity in the output. Is veh_info from this repo installed?');
      }
      if (r.pack != expectedPack) {
        return StepCheck(StepVerdict.fail,
            'This WiCAN carries "${r.pack}", not "$expectedPack". Deploy the right pack before going on.');
      }
      return StepCheck(StepVerdict.pass, 'WiCAN carries $expectedPack (contract ${r.contract ?? '?'}).');
    };

/// veh_probe_api (Corolla): every binding present; RPM reply as expected.
OutputRule apiProbeRule({required bool engineRunning}) => (out, status) {
      final http = _httpProblem(status);
      if (http != null) return http;
      final missing = RegExp(r'probe API (\w+): MISSING').allMatches(out).map((m) => m.group(1)).toList();
      if (missing.isNotEmpty) {
        return StepCheck(StepVerdict.fail,
            'This firmware lacks ${missing.join(', ')}: scripts using them never run. Update the WiCAN firmware.');
      }
      final rpm = RegExp(r'probe uds 01 0C[^\n]*raw=\[([^\]]*)\]').firstMatch(out);
      if (rpm == null) {
        return const StepCheck(StepVerdict.warn, 'All bindings present, but no RPM line in the output.');
      }
      final raw = rpm.group(1)!.trim();
      final answered = raw.isNotEmpty && raw != 'nil';
      if (engineRunning) {
        return answered
            ? StepCheck(StepVerdict.pass, 'All bindings present. Engine computer answered RPM: [$raw].')
            : const StepCheck(StepVerdict.fail,
                'No RPM reply with the engine running: the interlock cannot see a running engine. Check CAN settings (ON, Normal, 500 kbit/s).');
      }
      return answered
          ? StepCheck(StepVerdict.warn, 'Engine computer still awake ([$raw]). Wait longer after locking and retry.')
          : const StepCheck(StepVerdict.pass, 'All bindings present. No reply while asleep, as expected.');
    };

/// Interlocked script run with the engine idling: it MUST block.
StepCheck interlockMustBlockRule(String out, int status) {
  final http = _httpProblem(status);
  if (http != null) return http;
  if (RegExp(r'BLOCKED: (engine running|RPM reply unreadable)').hasMatch(out)) {
    return const StepCheck(StepVerdict.pass, 'Blocked with the engine running, as it must.');
  }
  if (out.contains('BLOCKED')) {
    return StepCheck(StepVerdict.warn, 'Blocked, but not for the engine: ${_firstMatchLine(out, 'BLOCKED')}');
  }
  return const StepCheck(StepVerdict.fail,
      'NOT blocked with the engine running. Stop: walk-up unlock and the trunk are not safe on this car until fixed.');
}

/// veh_probe_driver_door: did the published frame go out, and what did the body
/// computer say? Only the user can see which doors opened.
StepCheck driverDoorProbeRule(String out, int status) {
  final http = _httpProblem(status);
  if (http != null) return http;
  if (out.contains('BLOCKED')) {
    return StepCheck(StepVerdict.fail, 'Nothing was sent. ${_firstMatchLine(out, 'BLOCKED')}');
  }
  if (out.contains('NEGATIVE')) {
    return const StepCheck(StepVerdict.fail, 'The body computer refused this frame. Use the manual search step instead.');
  }
  if (!out.contains('veh_probe_driver_door: sent')) {
    return const StepCheck(StepVerdict.fail, 'The output does not say the frame was sent.');
  }
  return out.contains('POSITIVE')
      ? const StepCheck(StepVerdict.pass, 'The body computer accepted the frame. Check which doors unlocked.')
      : const StepCheck(StepVerdict.warn, 'Sent, but no clear answer from the body computer. Check which doors unlocked.');
}

/// veh_probe_obd (Honda): which addressing answers.
OutputRule obdAddressingRule({required bool engineRunning}) => (out, status) {
      final http = _httpProblem(status);
      if (http != null) return http;
      if (out.contains('verdict: 11-bit OBD answers')) {
        return engineRunning
            ? const StepCheck(StepVerdict.pass, '11-bit OBD answers: both interlock entry points can see the engine.')
            : const StepCheck(StepVerdict.warn, 'Engine computer still awake. Wait ~10 min after locking and retry.');
      }
      if (out.contains('verdict: ONLY 29-bit answers')) {
        return engineRunning
            ? const StepCheck(StepVerdict.warn,
                'Only 29-bit OBD answers. Fine for this pack (it uses is_safe_to_actuate_dual), but never reuse an 11-bit-only script on this car.')
            : const StepCheck(StepVerdict.warn, 'Engine computer still awake (29-bit). Wait longer and retry.');
      }
      if (out.contains('verdict: nothing answered')) {
        return engineRunning
            ? const StepCheck(StepVerdict.fail,
                'Nothing answered with the engine running. Check CAN settings (ON, Normal, 500 kbit/s) before anything else.')
            : const StepCheck(StepVerdict.pass, 'Nothing answered while asleep, as expected.');
      }
      return const StepCheck(StepVerdict.warn, 'No verdict line in the output. Paste it into the report.');
    };

/// veh_health_check: did the engine computer answer Mode 03/07 at all?
StepCheck healthCheckRule(String out, int status) {
  final http = _httpProblem(status);
  if (http != null) return http;
  // Corolla logs "Stored DTCs (Mode 03) raw: ..."; Honda logs "Mode 03: ...".
  final answered = _lines(out).any((l) => l.contains(RegExp(r'Mode 0[37]')) && !l.contains('no reply'));
  return answered
      ? const StepCheck(StepVerdict.pass, 'DTC scan answered through the OBD port.')
      : const StepCheck(StepVerdict.warn, 'No DTC reply. Is the ignition ON?');
}

/// A module found by veh_probe_ecus.
class FoundModule {
  final int address;
  final String partNumber;
  final bool refused;
  const FoundModule(this.address, this.partNumber, {this.refused = false});
}

/// Modules that answered in a veh_probe_ecus run.
List<FoundModule> parseEcuProbe(String out) {
  final found = <FoundModule>[];
  for (final l in _lines(out)) {
    final m = RegExp(r'^0x([0-9A-Fa-f]{2}) \([0-9A-Fa-f]{8}\): (.*)$').firstMatch(l);
    if (m == null) continue;
    final addr = int.parse(m.group(1)!, radix: 16);
    final rest = m.group(2)!;
    if (rest.startsWith('no answer')) continue;
    if (rest.startsWith('present, refused')) {
      found.add(FoundModule(addr, '', refused: true));
      continue;
    }
    final pn = RegExp(r'"([^"]*)"').firstMatch(rest);
    found.add(FoundModule(addr, pn?.group(1) ?? ''));
  }
  return found;
}

StepCheck ecuProbeRule(String out, int status) {
  final http = _httpProblem(status);
  if (http != null) return http;
  final found = parseEcuProbe(out);
  final next = RegExp(r'next START = (0x[0-9A-Fa-f]{2})').firstMatch(out)?.group(1);
  final tail = next == null ? '' : ' Next sweep: START = $next.';
  if (found.isEmpty) {
    return StepCheck(StepVerdict.warn, 'No module answered in this range.$tail');
  }
  final list = found
      .map((f) => '0x${f.address.toRadixString(16).padLeft(2, '0').toUpperCase()}'
          '${f.refused ? ' (refused read)' : f.partNumber.isEmpty ? '' : ' ${f.partNumber}'}')
      .join(', ');
  return StepCheck(StepVerdict.pass, 'Found: $list.$tail');
}

String _firstMatchLine(String out, String needle) =>
    _lines(out).firstWhere((l) => l.contains(needle), orElse: () => needle);

// ------------------------------------------------------------ lock state ----

final _lockLine = RegExp(r'^lockprobe (\S+) ([0-9A-Fa-f]+): (.+)$');

/// `veh_probe_lockstate` output -> {'21 05': '58056105800012', ...}: one entry
/// per positive reply, hex compacted and upper case. Refused / silent / odd
/// replies are not logged in this form and are skipped.
Map<String, String> parseLockProbe(String output) {
  final out = <String, String>{};
  for (final l in _lines(output)) {
    final m = _lockLine.firstMatch(l);
    if (m == null) continue;
    final hex = m.group(3)!.replaceAll(RegExp(r'[^0-9A-Fa-f]'), '').toUpperCase();
    if (hex.isEmpty || hex.length.isOdd) continue;
    out['${m.group(1)} ${m.group(2)!.toUpperCase()}'] = hex;
  }
  return out;
}

/// One byte that read the same in both locked runs and different unlocked.
class LockStateCandidate {
  /// Request, e.g. '21 05' (Toyota LID 0x05) or '22 B001' (Honda DID).
  final String key;

  /// Byte offset in the reply as logged (0 = first byte of the reply).
  final int byteIndex;
  final int locked;
  final int unlocked;
  const LockStateCandidate(this.key, this.byteIndex, this.locked, this.unlocked);

  /// Bits that changed with the lock state.
  int get mask => locked ^ unlocked;

  String get description => '$key byte $byteIndex: locked ${_h(locked)}, unlocked ${_h(unlocked)} '
      '(bits ${_h(mask)})';

  static String _h(int v) => '0x${v.toRadixString(16).padLeft(2, '0').toUpperCase()}';
}

class LockProbeDiff {
  final List<LockStateCandidate> candidates;

  /// Identifiers with at least one byte that changed between the two LOCKED
  /// runs (counters, sensors): those bytes are never candidates.
  final List<String> noisyKeys;

  /// Identifiers that did not answer in all three runs.
  final List<String> missingKeys;

  /// Identifiers that answered in all three runs.
  final int compared;
  const LockProbeDiff(this.candidates, this.noisyKeys, this.missingKeys, this.compared);
}

/// Locked / unlocked / locked-again comparison. A byte is a candidate when it
/// is equal in both locked runs and different in the unlocked run; bytes that
/// differ between the locked runs are noise.
LockProbeDiff diffLockProbe(String lockedA, String unlocked, String lockedB) {
  final a = parseLockProbe(lockedA), u = parseLockProbe(unlocked), b = parseLockProbe(lockedB);
  final keys = {...a.keys, ...u.keys, ...b.keys}.toList()..sort();
  final candidates = <LockStateCandidate>[];
  final noisy = <String>[];
  final missing = <String>[];
  var compared = 0;
  int byteAt(String hex, int i) => int.parse(hex.substring(i * 2, i * 2 + 2), radix: 16);
  for (final k in keys) {
    final ha = a[k], hu = u[k], hb = b[k];
    if (ha == null || hu == null || hb == null) {
      missing.add(k);
      continue;
    }
    compared++;
    final n = [ha.length, hu.length, hb.length].reduce((x, y) => x < y ? x : y) ~/ 2;
    var isNoisy = ha.length != hb.length;
    for (var i = 0; i < n; i++) {
      final ba = byteAt(ha, i), bu = byteAt(hu, i), bb = byteAt(hb, i);
      if (ba != bb) {
        isNoisy = true;
      } else if (bu != ba) {
        candidates.add(LockStateCandidate(k, i, ba, bu));
      }
    }
    if (isNoisy) noisy.add(k);
  }
  return LockProbeDiff(candidates, noisy, missing, compared);
}

String _nextStartTail(String out) {
  final all = RegExp(r'next START = (0x[0-9A-Fa-f]{2})').allMatches(out);
  return all.isEmpty ? '' : ' Next range: START = ${all.last.group(1)}.';
}

/// One `veh_probe_lockstate` run: did anything answer?
StepCheck lockReadRule(String out, int status) {
  final http = _httpProblem(status);
  if (http != null) return http;
  if (out.contains('BLOCKED')) {
    return const StepCheck(StepVerdict.fail,
        'The RPM/speed gate blocked the read. Turn the engine off (car in Park) and run it again.');
  }
  if (out.contains('not configured')) {
    return const StepCheck(StepVerdict.warn,
        'Not configured yet: set the body module address and its data IDs in the script (needs a computer).');
  }
  final n = parseLockProbe(out).length;
  if (n == 0) {
    return StepCheck(StepVerdict.warn,
        'No identifier answered in this range.${_nextStartTail(out)} Nothing to compare yet.');
  }
  return StepCheck(StepVerdict.pass, '$n identifier${n == 1 ? '' : 's'} answered.${_nextStartTail(out)}');
}

/// Third run: compares locked / unlocked / locked again.
StepCheck lockStateCompareRule(String out, int status, List<String> earlier) {
  final base = lockReadRule(out, status);
  if (base.verdict == StepVerdict.fail || parseLockProbe(out).isEmpty) return base;
  if (earlier.length < 2 || earlier.any((e) => parseLockProbe(e).isEmpty)) {
    return const StepCheck(StepVerdict.warn,
        'Run the "locked" and "unlocked" reads first (same script range), then this one again.');
  }
  final d = diffLockProbe(earlier[0], earlier[1], out);
  if (d.compared == 0) {
    return const StepCheck(StepVerdict.warn,
        'No identifier answered in all three runs. Check the script range was the same each time.');
  }
  if (d.candidates.isEmpty) {
    return StepCheck(StepVerdict.warn,
        'Compared ${d.compared} identifiers: no byte followed the lock state.'
        '${d.noisyKeys.isEmpty ? '' : ' Changing on their own: ${d.noisyKeys.join(', ')}.'}'
        '${_nextStartTail(out)} Try the next range.');
  }
  final shown = d.candidates.take(4).map((c) => c.description).join('; ');
  final more = d.candidates.length > 4 ? ' (+${d.candidates.length - 4} more in the outputs)' : '';
  return StepCheck(StepVerdict.pass,
      'Lock-state candidate${d.candidates.length == 1 ? '' : 's'}: $shown$more. '
      'Repeat the three reads once to confirm, then write it in the notes.');
}

/// Battery step verdict.
StepCheck batteryRule(double? volts, BringupStep step) {
  if (volts == null) {
    return const StepCheck(StepVerdict.fail, 'No reading from GET /api/battery.');
  }
  final v = volts.toStringAsFixed(2);
  final lo = step.minVolts, hi = step.maxVolts;
  if ((lo != null && volts < lo) || (hi != null && volts > hi)) {
    return StepCheck(StepVerdict.warn,
        '$v V is outside the expected ${lo?.toStringAsFixed(1) ?? '…'}–${hi?.toStringAsFixed(1) ?? '…'} V.');
  }
  return StepCheck(StepVerdict.pass, '$v V, as expected.');
}

// ----------------------------------------------------------------- plans ----

const _deploy = 'Install the scripts first: Setup → Install Scripts, or from a computer: '
    'python3 tools/provision_wican.py --vehicle <pack> --deploy-scripts --verify';

BringupStep _identity(String pack) => BringupStep(
      id: 'identity',
      title: 'Check the WiCAN carries this car\'s scripts',
      why: 'Every later step assumes the scripts on the WiCAN are this pack\'s.',
      kind: StepKind.script,
      script: 'veh_info',
      instructions: [_deploy.replaceAll('<pack>', pack), 'Then run veh_info (read-only, sends nothing to the car).'],
      rule: identityRule(pack),
      stopOnFail: true,
    );

const _settingsStep = BringupStep(
  id: 'settings',
  title: 'WiCAN settings',
  why: 'Out of the box several of these are off, and scripts then silently do nothing.',
  kind: StepKind.manual,
  instructions: [
    'CAN interface ON, Normal mode, bit rate fixed at 500 kbit/s (not Automatic, not listen-only).',
    'Scripts enabled; runtime budget 10 s; Exclusive bus on.',
    'BLE passkey changed from 123456 (WiCAN keeps BLE off with the factory passkey).',
    'Sleep ON, sleep voltage near 12.2 V, sleep after 30 min, so walk-up works after parking. '
        'Quick Setup proposes a voltage above resting: that stops walk-up soon after you park.',
  ],
  observation: 'Are all four set?',
);

/// Locked / unlocked / locked-again reads of `veh_probe_lockstate`; the third
/// step compares the three (see [diffLockProbe]).
List<BringupStep> _lockStateSteps({
  required bool readOnlyProbe,
  String? computerNote,
  List<String> firstInstructions = const [],
  List<String> moreScripts = const [],
}) => [
      BringupStep(
        id: 'lockstate_locked',
        title: 'Lock state read 1: locked',
        why: 'The app only knows the last command it sent. This finds where the car itself reports its locks.',
        kind: StepKind.script,
        script: 'veh_probe_lockstate',
        moreScripts: moreScripts,
        precondition: 'Engine off, doors locked with the FOB (not the app), standing at the car',
        readOnlyProbe: readOnlyProbe,
        rule: lockReadRule,
        computerNote: computerNote,
        instructions: [
          ...firstInstructions,
          'Reads only: nothing on the car moves. Keep the car in the same state for all three reads apart from the locks.',
        ],
      ),
      BringupStep(
        id: 'lockstate_unlocked',
        title: 'Lock state read 2: unlocked',
        why: 'Same reads with the doors unlocked.',
        kind: StepKind.script,
        script: 'veh_probe_lockstate',
        moreScripts: moreScripts,
        precondition: 'Engine off, doors UNLOCKED with the fob, doors closed',
        readOnlyProbe: readOnlyProbe,
        rule: lockReadRule,
      ),
      BringupStep(
        id: 'lockstate_relocked',
        title: 'Lock state read 3: locked again',
        why: 'A byte that matches both locked reads and differs unlocked follows the locks; '
            'anything that changed between the two locked reads is noise.',
        kind: StepKind.script,
        script: 'veh_probe_lockstate',
        moreScripts: moreScripts,
        precondition: 'Engine off, doors locked again with the fob',
        readOnlyProbe: readOnlyProbe,
        compareWith: const ['lockstate_locked', 'lockstate_unlocked'],
        compareRule: lockStateCompareRule,
        instructions: const ['Write the candidate (identifier, byte, bits) in the notes and share the report.'],
      ),
    ];

BringupPlan _corollaPlan() => BringupPlan(
      packId: 'toyota_2015_main_body',
      title: '2015 Corolla bring-up',
      intro: 'Car in Park, windows down, key fob in your pocket. Do the steps in order and stop at the first failure.',
      steps: [
        _settingsStep,
        _identity('toyota_2015_main_body'),
        BringupStep(
          id: 'api_asleep',
          title: 'API probe, car asleep',
          why: 'Proves the firmware has every binding the scripts use, and what "asleep" looks like.',
          kind: StepKind.script,
          script: 'veh_probe_api',
          precondition: 'Car locked about 10 minutes ago',
          readOnlyProbe: true,
          rule: apiProbeRule(engineRunning: false),
        ),
        BringupStep(
          id: 'api_idling',
          title: 'API probe, engine idling',
          why: 'The interlock reads RPM; this proves the engine computer answers.',
          kind: StepKind.script,
          script: 'veh_probe_api',
          precondition: 'Engine idling in Park',
          readOnlyProbe: true,
          stopOnFail: true,
          rule: apiProbeRule(engineRunning: true),
        ),
        const BringupStep(
          id: 'interlock_trunk',
          title: 'Interlock check: trunk while idling',
          why: 'The trunk script must refuse to fire with the engine running.',
          kind: StepKind.script,
          script: 'veh_trunk',
          precondition: 'Engine idling in Park, nobody near the trunk',
          actuates: true,
          stopOnFail: true,
          rule: interlockMustBlockRule,
          observation: 'Did the trunk stay shut?',
        ),
        const BringupStep(
          id: 'interlock_unlock',
          title: 'Interlock check: walk-up unlock while idling',
          why: 'Walk-up unlock must refuse to fire with the engine running.',
          kind: StepKind.script,
          script: 'veh_unlock_safe',
          precondition: 'Engine idling in Park',
          actuates: true,
          stopOnFail: true,
          rule: interlockMustBlockRule,
          observation: 'Did the doors stay as they were?',
        ),
        const BringupStep(
          id: 'battery_off',
          title: '12 V reading, engine off',
          why: 'The phone-side interlock blocks auto-unlock at 13.4 V and above.',
          kind: StepKind.battery,
          precondition: 'Engine off',
          minVolts: 11.8,
          maxVolts: 13.3,
        ),
        const BringupStep(
          id: 'battery_idling',
          title: '12 V reading, engine idling',
          why: 'Idling must read at or above 13.4 V, or the phone-side interlock cannot see it.',
          kind: StepKind.battery,
          precondition: 'Engine idling in Park',
          minVolts: 13.4,
          maxVolts: 15.0,
          stopOnFail: true,
        ),
        const BringupStep(
          id: 'lock_awake',
          title: 'Lock, car awake',
          why: 'First real command. Unlock the car with the fob first: after a fob LOCK a Corolla ignores the app.',
          kind: StepKind.script,
          script: 'veh_lock',
          precondition: 'Engine off, car unlocked with the fob, door just closed, fob in your pocket',
          actuates: true,
          observation: 'Did all doors lock?',
        ),
        const BringupStep(
          id: 'unlock_awake',
          title: 'Unlock, car awake',
          why: 'The community-known unlock frame.',
          kind: StepKind.script,
          script: 'veh_unlock',
          precondition: 'Engine off, locked by the step before (not with the fob), standing at the car',
          actuates: true,
          observation: 'Did the doors unlock?',
        ),
        const BringupStep(
          id: 'unlock_asleep',
          title: 'Unlock, car asleep',
          why: 'Walk-up happens with the car asleep; the script double-sends to wake the bus. '
              'Worth repeating after a whole night.',
          kind: StepKind.script,
          script: 'veh_unlock',
          precondition: 'Car locked from the APP (not the fob) at least 10 minutes ago, standing at the car',
          actuates: true,
          observation: 'Did it unlock on the first try?',
        ),
        const BringupStep(
          id: 'alarm',
          title: 'OEM alarm check',
          why: 'If unlocking over the diagnostic bus sets off the alarm, walk-up is not safe.',
          kind: StepKind.manual,
          instructions: [
            'Lock from the app, wait 60 seconds, unlock from the app, then open the driver\'s door from outside.',
            'If the doors did not unlock, the alarm had nothing to react to: that does not count as silent.',
            'If the alarm sounds, stop: walk-up unlock is not safe to enable yet.',
          ],
          observation: 'Did the doors unlock AND the alarm stay silent?',
          stopOnFail: true,
        ),
        const BringupStep(
          id: 'driver_door_candidate',
          title: 'Try the driver-door-only unlock',
          why: 'Walk-up opens only the driver door with this frame. It must work on your car.',
          kind: StepKind.script,
          script: 'veh_probe_driver_door',
          precondition: 'Engine off, all doors just locked from the APP (not the fob), standing at the driver door',
          actuates: true,
          rule: driverDoorProbeRule,
          instructions: [
            'Try every door handle, not just the driver door. Lock the car again from the app afterwards.',
            'If it works, run it once more about 10 minutes after locking: walk-up happens with the car asleep.',
          ],
          observation: 'Did ONLY the driver door unlock?',
        ),
        ..._lockStateSteps(
          readOnlyProbe: false,
          moreScripts: const [
            'veh_probe_lockstate_31',
            'veh_probe_lockstate_61',
            'veh_probe_lockstate_91',
            'veh_probe_lockstate_c1',
          ],
          firstInstructions: const [
            'Each read runs five scripts, one after the other. Wait until all are done before you touch the locks.',
          ],
        ),
        const BringupStep(
          id: 'lights',
          title: 'Welcome lights timing',
          why: 'Tells us whether the body ECU drops the light test before the script turns it off.',
          kind: StepKind.script,
          script: 'veh_lights',
          precondition: 'Dark enough to see the lights, headlight stalk OFF',
          actuates: true,
          instructions: ['Time how long the lights stay on. Write the seconds in the notes.'],
          observation: 'Did the lights stay on for about 6 seconds, then turn off?',
        ),
        const BringupStep(
          id: 'driver_door',
          title: 'Search for the driver-door-only unlock',
          why: 'Only needed if the published frame did not work. Skip this step if it did.',
          kind: StepKind.manual,
          computerNote: 'Needs a computer: edit veh_probe_body.be (ARMED = true, BYTE, BIT), upload, run, '
              'then set ARMED = false again. Follow step 8a of berry_scripts/toyota_2015_main_body/README.md.',
          instructions: ['Write which BYTE/BIT unlocked only the driver door (and which popped the trunk) in the notes.'],
          observation: 'Did you find the driver-door-only bit?',
        ),
        const BringupStep(
          id: 'walkup',
          title: 'Driveway walk-up',
          why: 'The real thing, with the safety checks above passed.',
          kind: StepKind.manual,
          instructions: [
            'Do Phase 3 calibration in SAFETY_AND_CALIBRATION.md (Home → Walk-Up Unlock).',
            'Always lock from the app: after a fob lock the car ignores walk-up.',
            'Walk out of range, wait at least 90 s, walk back. Repeat with both phones.',
          ],
          observation: 'Did walk-up unlock only the driver door, only at the door, on both phones?',
        ),
      ],
    );

BringupPlan _hondaPlan() => BringupPlan(
      packId: 'honda_2025_cgw',
      title: '2023–2025 Honda (Pilot) bring-up',
      intro: 'Read-only so far: nothing here moves anything on the car. Car in Park, key fob in your pocket.',
      steps: [
        _settingsStep,
        _identity('honda_2025_cgw'),
        BringupStep(
          id: 'obd_idling',
          title: 'OBD addressing, engine idling',
          why: 'Shows whether the engine computer answers on 11-bit, 29-bit or both. The interlock depends on it.',
          kind: StepKind.script,
          script: 'veh_probe_obd',
          precondition: 'Engine idling in Park',
          readOnlyProbe: true,
          stopOnFail: true,
          rule: obdAddressingRule(engineRunning: true),
        ),
        BringupStep(
          id: 'obd_asleep',
          title: 'OBD addressing, car asleep',
          why: 'Shows what "parked" looks like, which the interlock treats as safe.',
          kind: StepKind.script,
          script: 'veh_probe_obd',
          precondition: 'Car locked with the fob about 10 minutes ago',
          readOnlyProbe: true,
          rule: obdAddressingRule(engineRunning: false),
        ),
        const BringupStep(
          id: 'health',
          title: 'DTC health check',
          why: 'Confirms OBD reads work through the gateway.',
          kind: StepKind.script,
          script: 'veh_health_check',
          precondition: 'Ignition ON (engine may be off)',
          rule: healthCheckRule,
        ),
        const BringupStep(
          id: 'ecus',
          title: 'Find the body control module',
          why: 'Its 29-bit address is not public; lock/unlock go through it.',
          kind: StepKind.script,
          script: 'veh_probe_ecus',
          precondition: 'Ignition ON, engine off, CAN Monitor -> Trace running in WiCAN\'s web UI',
          readOnlyProbe: true,
          rule: ecuProbeRule,
          instructions: [
            'Each run reads 6 addresses from START (shipped as 0x40). The trace also shows every module that answered the broadcast.',
            'Look up each part number prefix in a Honda parts catalog. Write the body module\'s address in the notes.',
          ],
          computerNote: 'To sweep other addresses, edit START in veh_probe_ecus.be and re-upload from a computer.',
        ),
        const BringupStep(
          id: 'hds',
          title: 'Capture i-HDS Unit Output Control',
          why: 'The real lock/unlock/tailgate/lights/horn requests come from Honda\'s own tool.',
          kind: StepKind.manual,
          computerNote: 'Needs a Windows computer: Honda i-HDS (techinfo.honda.com) through MeatPi\'s WiCAN J2534 '
              'driver. Run the body module\'s Door lock / unlock / driver-door / tailgate / lights / horn tests, '
              'then: python3 tools/parse_hds_log.py <capture.log>.',
          observation: 'Did you capture the door lock and unlock tests?',
        ),
        ..._lockStateSteps(
          readOnlyProbe: true,
          computerNote: 'Needs a computer first: in veh_probe_lockstate.be set BODY_TX to the body module\'s address '
              '(from the ECU sweep) and add one read_did line per data ID i-HDS reads on the door Data List '
              '(parse_hds_log.py lists them), then re-upload.',
        ),
      ],
    );

BringupPlan _genericPlan(String? pack) => BringupPlan(
      packId: pack ?? 'unknown',
      title: 'Bring-up',
      intro: 'This pack has no dedicated bring-up plan yet. These checks are read-only.',
      steps: [
        _settingsStep,
        if (pack != null) _identity(pack),
        const BringupStep(
          id: 'health',
          title: 'DTC health check',
          why: 'Confirms OBD reads work.',
          kind: StepKind.script,
          script: 'veh_health_check',
          precondition: 'Ignition ON',
          rule: healthCheckRule,
        ),
      ],
    );

BringupPlan bringupPlanFor(String? pack) {
  switch (pack) {
    case 'toyota_2015_main_body':
      return _corollaPlan();
    case 'honda_2025_cgw':
      return _hondaPlan();
    default:
      return _genericPlan(pack);
  }
}
