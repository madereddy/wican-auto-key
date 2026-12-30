// SPDX-License-Identifier: MPL-2.0
//
// The app's reading of WiCAN answers, checked against what the simulated car
// actually did. test/fixtures/sim_car_runs.json holds REAL answers recorded
// over HTTP from tools/mock_wican_server.py --sim-car, which runs the real pack
// scripts in the Berry simulator (tools/gen_sim_car_fixtures.py; CI --check).
// If a script's log changes so the app would misread it, these tests fail.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:wican_auto_key/models/vehicle_profile.dart';
import 'package:wican_auto_key/protocol/wican_ble_http.dart';
import 'package:wican_auto_key/services/script_run_result.dart';
import 'package:wican_auto_key/services/walk_away_relock.dart';

final Map<String, dynamic> runs =
    jsonDecode(File('test/fixtures/sim_car_runs.json').readAsStringSync()) as Map<String, dynamic>;

class Rec {
  final String key;
  final Map<String, dynamic> j;
  Rec(this.key) : j = runs[key] as Map<String, dynamic>;

  String get script => j['script'] as String;
  Map<String, dynamic> get before => j['car_before'] as Map<String, dynamic>;
  Map<String, dynamic> get after => j['car_after'] as Map<String, dynamic>;
  List<String> get events => (j['car_events'] as List).cast<String>();
  ScriptRunResult get result => ScriptRunResult.fromResponse(j['status'] as int, j['body'] as String);
  double? get volts => WicanBleHttpClient.extractVoltageFromJson(jsonDecode(j['battery_body'] as String));
  bool get carChanged => events.any((e) => !e.startsWith('body_refused') && e != 'script_error');
}

const cfg = ProximityConfig(enabled: true);

bool? recorded(Rec r) => lockStateAfterRun(
      isLockScript: WalkAwayRelockGuard.isLockScript(r.script),
      isUnlockScript: WalkAwayRelockGuard.isUnlockScript(r.script, cfg),
      result: r.result,
    );

void main() {
  final all = runs.keys.map(Rec.new).toList();

  test('the recordings cover every outcome', () {
    // unconfirmed never comes from an answer: it is a request whose answer was lost.
    expect(all.map((r) => r.result.kind).toSet(),
        ScriptRunKind.values.where((k) => k != ScriptRunKind.unconfirmed).toSet());
  });

  group('every recorded run: what the app concludes matches the car', () {
    for (final r in all) {
      test(r.key, () {
        final res = r.result;
        switch (res.kind) {
          case ScriptRunKind.done:
            expect(r.events, isNot(contains('body_refused')));
          case ScriptRunKind.blocked:
            // Blocked = nothing reached the car.
            expect(r.events, isEmpty, reason: 'a BLOCKED run must not have touched the car');
            expect(r.after, r.before);
          case ScriptRunKind.refused:
            expect(r.events, contains('body_refused'));
          case ScriptRunKind.failed:
            expect(r.carChanged, isFalse, reason: 'a failed run changed the car: ${r.events}');
          case ScriptRunKind.unconfirmed:
            fail('a recorded answer is never unconfirmed');
        }
        // Never claim the car did something it did not.
        final lock = recorded(r);
        if (lock == true) expect(r.after['doors'], 'locked');
        if (lock == false && res.done) expect(r.after['doors'], isNot('locked'));
        // ...and never miss an unlock that happened (Lock me in / relock depend on it).
        if (r.before['doors'] == 'locked' && r.after['doors'] != 'locked') expect(lock, isFalse);
        // Lights and horn always end off.
        expect(r.after['lights_on'], isFalse);
        expect(r.after['horn_on'], isFalse);
      });
    }
  });

  group('walk-up unlock, layer by layer', () {
    test('asleep / ignition on: unlocks, recorded as unlocked', () {
      for (final k in ['unlock_safe_asleep', 'unlock_safe_awake']) {
        final r = Rec(k);
        expect(voltageBlocksRun(r.volts, cfg.runningVoltageCutoff), isFalse, reason: k);
        expect(r.result.kind, ScriptRunKind.done, reason: k);
        expect(recorded(r), isFalse);
        expect(r.after['doors'], 'driver_unlocked', reason: 'the other doors stay locked');
      }
    });

    test('engine running or moving: the phone 12 V check stops it first', () {
      for (final k in ['unlock_safe_idling', 'unlock_safe_moving']) {
        expect(voltageBlocksRun(Rec(k).volts, cfg.runningVoltageCutoff), isTrue, reason: k);
      }
    });

    test('...and if that check is off or the reading fails, the script stops itself', () {
      for (final k in ['unlock_safe_idling', 'unlock_safe_moving', 'trunk_idling']) {
        final r = Rec(k);
        expect(r.j['status'], 200, reason: 'WiCAN answers 200 even though nothing was sent');
        expect(r.result.kind, ScriptRunKind.blocked, reason: k);
        expect(r.result.reason, startsWith('engine running'));
        expect(r.result.summary('Unlock'), contains('blocked'));
        expect(recorded(r), isNull, reason: 'a blocked unlock is not an unlock');
      }
      expect(voltageBlocksRun(null, cfg.runningVoltageCutoff), isFalse);
    });

    test('WiCAN refusing to transmit is never shown as sent or recorded', () {
      for (final k in ['lock_can_off', 'unlock_can_off', 'unlock_safe_can_off', 'panic_can_off']) {
        final r = Rec(k);
        expect(r.j['status'], 200, reason: k);
        expect(r.result.kind, ScriptRunKind.blocked, reason: k);
        expect(r.result.reason, contains('CAN Interface'), reason: k);
        expect(recorded(r), isNull, reason: k);
        expect(r.after['doors'], r.before['doors'], reason: k);
      }
    });

    test('a blocked unlock does not arm walk-away relock', () {
      var t = DateTime(2026, 12, 21, 20);
      final guard = WalkAwayRelockGuard(config: cfg, clock: () => t);
      if (recorded(Rec('unlock_safe_idling')) == false) guard.armAfterUnlock();
      expect(guard.isWatching, isFalse);
      if (recorded(Rec('unlock_safe_asleep')) == false) guard.armAfterUnlock();
      expect(guard.isWatching, isTrue);
      t = t.add(const Duration(seconds: 10));
      if (recorded(Rec('lock_unlocked')) == true) guard.cancel();
      expect(guard.isWatching, isFalse);
    });

    test('the body computer refusing: possibly open, so Lock me in stays offered', () {
      final r = Rec('unlock_safe_body_refuses');
      expect(r.result.kind, ScriptRunKind.refused);
      expect(recorded(r), isFalse);
      expect(r.result.summary('Unlock'), contains('Check the car'));
    });
  });

  test('locks are never voltage-gated and count when sent', () {
    final r = Rec('lock_idling');
    expect(r.result.done, isTrue);
    expect(recorded(r), isTrue);
    expect(r.after['doors'], 'locked');
  });

  test('a placeholder left on the WiCAN is not "locked"', () {
    final r = Rec('pilot_lock');
    expect(r.j['status'], 200);
    expect(r.result.kind, ScriptRunKind.failed);
    expect(r.result.reason, contains('placeholder'));
    expect(recorded(r), isNull);
    expect(Rec('pilot_unlock_safe_idling').result.kind, ScriptRunKind.failed);
  });

  test('busy, missing and broken scripts fail with a reason', () {
    expect(Rec('busy').result.reason, contains('busy'));
    expect(Rec('not_installed').result.reason, contains('not installed'));
    final err = Rec('script_error').result;
    expect(err.kind, ScriptRunKind.failed);
    expect(err.reason, contains('string:2'));
  });

  test('read-only scripts are "done" and record no lock state', () {
    for (final k in ['info', 'pilot_info', 'health_awake']) {
      expect(Rec(k).result.done, isTrue, reason: k);
      expect(recorded(Rec(k)), isNull, reason: k);
    }
  });
}
