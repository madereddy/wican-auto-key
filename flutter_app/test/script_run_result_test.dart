// SPDX-License-Identifier: MPL-2.0
// Mirrors ios/RunnerTests/WicanBleFrameCodecTests.swift (WicanScriptRun).
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:wican_auto_key/services/script_run_result.dart';

ScriptRunResult run(int status, String output, {bool ok = true}) =>
    ScriptRunResult.fromResponse(status, jsonEncode({'ok': ok, 'name': 'x', 'output': output}));

void main() {
  test('HTTP 200 with a BLOCKED line is blocked, not sent', () {
    final r = run(200, 'OBD RPM: 750\nBLOCKED: engine running (RPM=750)');
    expect(r.kind, ScriptRunKind.blocked);
    expect(r.reason, 'engine running (RPM=750)');
    expect(r.summary('Unlock'), 'Unlock blocked: engine running (RPM=750)');
    expect(lockStateAfterRun(isLockScript: false, isUnlockScript: true, result: r), isNull);
  });

  test('done, refused, placeholder and failures', () {
    expect(run(200, 'veh_lock: sent').kind, ScriptRunKind.done);
    expect(run(200, 'veh_lock: sent').summary('Lock', latency: const Duration(milliseconds: 412)),
        'Lock sent (412 ms)');
    expect(run(200, '0x758 [unlock_1] NEGATIVE: 58 03 7F 30 22').kind, ScriptRunKind.refused);
    expect(run(200, 'veh_lock: placeholder — configure verified frames').kind, ScriptRunKind.failed);
    expect(run(200, 'veh_horn: unsupported on this car').kind, ScriptRunKind.failed);
    expect(run(200, 'note: a placeholder elsewhere is fine').kind, ScriptRunKind.done);
    expect(run(409, '').reason, contains('busy'));
    expect(run(404, '').reason, contains('not installed'));
    expect(run(500, '').reason, 'HTTP 500');
    expect(run(200, '', ok: false).kind, ScriptRunKind.failed);
    // A 2xx answer without its JSON `output` log cannot prove the run.
    expect(ScriptRunResult.fromResponse(200, 'plain text log').kind, ScriptRunKind.unconfirmed);
    // ...but a plain-text BLOCKED line is still a refusal (nothing was sent).
    expect(ScriptRunResult.fromResponse(200, 'BLOCKED: moving').kind, ScriptRunKind.blocked);
  });

  test('An empty or unreadable success never counts as done', () {
    for (final body in ['', '{"ok":true}', '{"ok":true,"out', '[]', 'null']) {
      final r = ScriptRunResult.fromResponse(200, body);
      expect(r.kind, ScriptRunKind.unconfirmed, reason: body);
      expect(r.summary('Lock'), isNot(startsWith('Lock sent')));
      // An unreadable lock is not "locked"; an unreadable unlock may have opened the car.
      expect(lockStateAfterRun(isLockScript: true, isUnlockScript: false, result: r), isNull);
      expect(lockStateAfterRun(isLockScript: false, isUnlockScript: true, result: r), isFalse);
    }
    // An empty log in a real answer is fine.
    expect(ScriptRunResult.fromResponse(200, '{"ok":true,"output":""}').kind, ScriptRunKind.done);
  });

  test('lock state rule', () {
    final done = run(200, 'ok'), refused = run(200, 'NEGATIVE'), blocked = run(200, 'BLOCKED: x');
    final failed = run(409, '');
    bool? lock(ScriptRunResult r) => lockStateAfterRun(isLockScript: true, isUnlockScript: false, result: r);
    bool? unlock(ScriptRunResult r) => lockStateAfterRun(isLockScript: false, isUnlockScript: true, result: r);
    expect([lock(done), lock(refused), lock(blocked), lock(failed)], [true, null, null, null]);
    expect([unlock(done), unlock(refused), unlock(blocked), unlock(failed)], [false, false, null, null]);
    expect(lockStateAfterRun(isLockScript: false, isUnlockScript: false, result: done), isNull);
  });

  test('phone-side voltage interlock', () {
    expect(voltageBlocksRun(14.1, 13.4), isTrue);
    expect(voltageBlocksRun(13.4, 13.4), isTrue);
    expect(voltageBlocksRun(12.6, 13.4), isFalse);
    expect(voltageBlocksRun(null, 13.4), isFalse);
  });

  test('Answer lost after sending: an unlock may have happened, a lock did not count', () {
    final r = ScriptRunResult.answerLost('timed out');
    expect(r.kind, ScriptRunKind.unconfirmed);
    expect(r.done, isFalse);
    expect(lockStateAfterRun(isLockScript: false, isUnlockScript: true, result: r), isFalse);
    expect(lockStateAfterRun(isLockScript: true, isUnlockScript: false, result: r), isNull);
    expect(lockStateAfterRun(isLockScript: false, isUnlockScript: false, result: r), isNull);
    expect(r.summary('Unlock'), isNot(startsWith('Unlock sent')));
  });
}
