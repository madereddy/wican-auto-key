// SPDX-License-Identifier: MPL-2.0
//
// What a `POST /api/scripts/run` answer means. WiCAN answers HTTP 200 whenever
// the script ran to its end, INCLUDING when the script itself declined to
// actuate: the shared OBD interlock (berry_scripts/_lib/obd_interlock.be)
// returns early and logs `BLOCKED: <reason>` (engine running, moving, reply
// unreadable). `emit()` events do not appear in the run output, only `log()`
// lines do. So the app must read the log, not just the status code, before
// it shows "sent", records a lock state or arms walk-away relock.
//
// Pure Dart; checked against the real scripts' output in the simulated car
// (test/fixtures/sim_car_runs.json, tools/gen_sim_car_fixtures.py).
import 'dart:convert';

enum ScriptRunKind {
  /// Ran to the end and logged no refusal.
  done,

  /// The script declined before sending anything (`BLOCKED: ...` line).
  blocked,

  /// The script sent its frames, but the car answered at least one with a
  /// negative response (`NEGATIVE` line). It may or may not have acted.
  refused,

  /// The request reached the WiCAN but its answer was lost (timeout, link
  /// loss, broken answer) or could not be read (a 2xx answer without the JSON
  /// `output` log). The script may have run: an unlock may have opened
  /// the car. Never shown as "sent", but treated as a possible unlock.
  unconfirmed,

  /// Did not run, or ran a placeholder (HTTP error, not installed, busy,
  /// script error, `<name>: placeholder` line).
  failed,
}

class ScriptRunResult {
  final ScriptRunKind kind;
  final int statusCode;

  /// The script's log lines (the JSON `output` field), or the raw body.
  final String output;

  /// Why it was blocked / refused / failed; '' when done.
  final String reason;

  const ScriptRunResult(this.kind, {required this.statusCode, this.output = '', this.reason = ''});

  bool get done => kind == ScriptRunKind.done;

  /// The request went out and no usable answer came back ([ScriptRunKind.unconfirmed]).
  factory ScriptRunResult.answerLost(String why) => ScriptRunResult(ScriptRunKind.unconfirmed,
      statusCode: 0, reason: 'no answer from the WiCAN after it was sent ($why)');

  factory ScriptRunResult.fromResponse(int statusCode, String body) {
    var output = body;
    String? error;
    var okFlag = true;
    // A real run answer is a JSON object with an `output` string (the
    // script's log, possibly empty). Without one the app cannot tell whether
    // the script ran: never call that "done".
    var readable = false;
    try {
      final j = jsonDecode(body);
      if (j is Map) {
        if (j['output'] is String) {
          output = j['output'] as String;
          readable = true;
        }
        if (j['ok'] == false) okFlag = false;
        if (j['error'] is String) error = j['error'] as String;
      }
    } catch (_) {}

    if (statusCode == 404) {
      return ScriptRunResult(ScriptRunKind.failed,
          statusCode: statusCode, output: output, reason: 'script not installed on this WiCAN');
    }
    if (statusCode == 409) {
      return ScriptRunResult(ScriptRunKind.failed,
          statusCode: statusCode, output: output, reason: 'WiCAN is busy running another script');
    }
    if (statusCode < 200 || statusCode >= 300) {
      return ScriptRunResult(ScriptRunKind.failed, statusCode: statusCode, output: output, reason: 'HTTP $statusCode');
    }
    if (!okFlag) {
      return ScriptRunResult(ScriptRunKind.failed,
          statusCode: statusCode, output: output, reason: error ?? 'the script stopped with an error');
    }
    final lines = output.split(RegExp(r'\r?\n')).map((l) => l.trim());
    for (final l in lines) {
      if (l.startsWith('BLOCKED')) {
        final why = l.replaceFirst(RegExp(r'^BLOCKED:?\s*'), '');
        return ScriptRunResult(ScriptRunKind.blocked,
            statusCode: statusCode, output: output, reason: why.isEmpty ? 'blocked by the car-side safety check' : why);
      }
    }
    for (final l in lines) {
      // Inactive scripts must say so (tools/verify_berry_scripts.py rule 7):
      // an old placeholder still on the WiCAN answers 200 but did nothing.
      if (RegExp(r'^veh_\w+: (placeholder|unsupported)\b').hasMatch(l)) {
        return ScriptRunResult(ScriptRunKind.failed,
            statusCode: statusCode,
            output: output,
            reason: 'the script on this WiCAN is a placeholder and sent nothing');
      }
    }
    for (final l in lines) {
      if (l.contains('NEGATIVE')) {
        return ScriptRunResult(ScriptRunKind.refused,
            statusCode: statusCode, output: output, reason: 'the car answered a command with an error');
      }
    }
    if (!readable) {
      // Empty, cut-off or unexpected answer: an unlock may have opened the
      // car (Lock me in + relock), a lock must not count as locked.
      return ScriptRunResult(ScriptRunKind.unconfirmed,
          statusCode: statusCode, output: output, reason: 'the WiCAN answer could not be read');
    }
    return ScriptRunResult(ScriptRunKind.done, statusCode: statusCode, output: output);
  }

  /// One line for a toast / notification.
  String summary(String label, {Duration? latency}) {
    switch (kind) {
      case ScriptRunKind.done:
        return latency == null ? '$label sent' : '$label sent (${latency.inMilliseconds} ms)';
      case ScriptRunKind.blocked:
        return '$label blocked: $reason';
      case ScriptRunKind.refused:
        return '$label: $reason. Check the car.';
      case ScriptRunKind.unconfirmed:
        return '$label: no readable answer after it was sent. The car may have acted: check it.';
      case ScriptRunKind.failed:
        return '$label failed: $reason';
    }
  }
}

/// The lock state to record after a run ("last command sent", never a door
/// sensor), or null to leave it unchanged.
///
/// * A lock counts only when it is [ScriptRunKind.done]: never claim
///   "locked" (and so cancel walk-away relock) on a refused or failed lock.
/// * An unlock counts when done OR refused: the frames went out, so the car
///   may be open; offering Lock me in and arming relock is the safe side.
///   A BLOCKED unlock sent nothing, so nothing changes.
/// * An [ScriptRunKind.unconfirmed] unlock (sent, answer lost) counts as an
///   unlock too: the car may be open, so Lock me in and relock must be there.
///   An unconfirmed lock does NOT count as locked.
bool? lockStateAfterRun({
  required bool isLockScript,
  required bool isUnlockScript,
  required ScriptRunResult result,
}) {
  if (isLockScript) return result.done ? true : null;
  if (isUnlockScript) {
    return (result.kind == ScriptRunKind.done ||
            result.kind == ScriptRunKind.refused ||
            result.kind == ScriptRunKind.unconfirmed)
        ? false
        : null;
  }
  return null;
}

/// The phone-side interlock (AGENTS.md 2.3): a 12 V reading at or above
/// [cutoffVolts] (alternator charging = engine running) blocks an automatic
/// run. A missing reading does not block: the script's own RPM/speed gate is
/// the other layer.
bool voltageBlocksRun(double? volts, double cutoffVolts) => volts != null && volts >= cutoffVolts;
