// SPDX-License-Identifier: MPL-2.0
//
// Bring-up wizard rules, checked against the REAL output of the pack scripts
// (test/fixtures/bringup_probe_outputs.json, regenerated from the Berry
// simulator by tools/gen_bringup_fixtures.py; CI fails when it is stale).
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:wican_auto_key/models/pack_identity.dart';
import 'package:wican_auto_key/models/vehicle_capabilities.dart';
import 'package:wican_auto_key/services/bringup/bringup_plan.dart';
import 'package:wican_auto_key/services/bringup/bringup_session.dart';
import 'package:wican_auto_key/services/capability_enforcement.dart';

final Map<String, dynamic> fx =
    jsonDecode(File('test/fixtures/bringup_probe_outputs.json').readAsStringSync()) as Map<String, dynamic>;

String out(String key) => fx[key] as String;

StepVerdict v(StepCheck c) => c.verdict;

VehicleCapabilities capsFromRepo(String pack) =>
    VehicleCapabilities.tryParse(File('assets/packs/$pack.json').readAsStringSync())!;

PackIdentity id(PackIdentityState s) => PackIdentity(state: s, checkedAt: DateTime(2026));

const actuatingContract = {
  'veh_lock', 'veh_unlock', 'veh_unlock_safe', 'veh_trunk', 'veh_lights', 'veh_horn', 'veh_panic',
};

void main() {
  group('scriptOutputOf', () {
    test('takes the JSON output field', () {
      expect(scriptOutputOf(jsonEncode({'ok': true, 'output': 'a\nb'})), 'a\nb');
    });
    test('falls back to the raw body', () {
      expect(scriptOutputOf('plain text'), 'plain text');
      expect(scriptOutputOf('{"ok":true}'), '{"ok":true}');
    });
  });

  group('identity', () {
    test('matching pack passes, other pack fails, not installed fails', () {
      final rule = identityRule('toyota_2015_main_body');
      expect(v(rule(out('corolla_info'), 200)), StepVerdict.pass);
      expect(v(identityRule('honda_2025_cgw')(out('corolla_info'), 200)), StepVerdict.fail);
      expect(v(rule('', 404)), StepVerdict.fail);
      expect(v(rule('', 409)), StepVerdict.warn);
      expect(v(rule('veh_info: mock ok', 200)), StepVerdict.fail);
    });
  });

  group('Corolla API probe', () {
    test('asleep: no RPM reply passes, a reply only warns', () {
      final asleep = apiProbeRule(engineRunning: false);
      expect(v(asleep(out('corolla_api_asleep'), 200)), StepVerdict.pass);
      expect(v(asleep(out('corolla_api_idling'), 200)), StepVerdict.warn);
    });
    test('idling: an RPM reply passes, none fails', () {
      final idling = apiProbeRule(engineRunning: true);
      expect(v(idling(out('corolla_api_idling'), 200)), StepVerdict.pass);
      expect(v(idling(out('corolla_api_asleep'), 200)), StepVerdict.fail);
    });
    test('a missing binding fails', () {
      final o = out('corolla_api_asleep').replaceFirst('probe API uds: present', 'probe API uds: MISSING');
      final c = apiProbeRule(engineRunning: false)(o, 200);
      expect(c.verdict, StepVerdict.fail);
      expect(c.summary, contains('uds'));
    });
  });

  group('interlock must block while idling', () {
    test('real blocked output passes', () {
      expect(v(interlockMustBlockRule(out('corolla_trunk_idling'), 200)), StepVerdict.pass);
      expect(v(interlockMustBlockRule(out('corolla_unlock_safe_idling'), 200)), StepVerdict.pass);
    });
    test('a script that sent its frames FAILS', () {
      final c = interlockMustBlockRule(out('corolla_trunk_asleep'), 200);
      expect(c.verdict, StepVerdict.fail);
      expect(c.summary, contains('NOT blocked'));
    });
    test('blocked for another reason only warns', () {
      expect(v(interlockMustBlockRule('BLOCKED: vehicle moving (5 km/h)', 200)), StepVerdict.warn);
    });
  });

  group('Honda OBD addressing', () {
    final idling = obdAddressingRule(engineRunning: true);
    final asleep = obdAddressingRule(engineRunning: false);
    test('idling', () {
      expect(v(idling(out('honda_obd_idling'), 200)), StepVerdict.pass);
      expect(v(idling(out('honda_obd_29bit_only_idling'), 200)), StepVerdict.warn);
      expect(v(idling(out('honda_obd_asleep'), 200)), StepVerdict.fail);
    });
    test('asleep', () {
      expect(v(asleep(out('honda_obd_asleep'), 200)), StepVerdict.pass);
      expect(v(asleep(out('honda_obd_idling'), 200)), StepVerdict.warn);
    });
    test('no verdict line warns', () {
      expect(v(idling('something else', 200)), StepVerdict.warn);
    });
  });

  group('Honda ECU probe', () {
    test('parses addresses and part numbers', () {
      final found = parseEcuProbe(out('honda_ecus_found'));
      expect(found.map((f) => f.address), [0x40, 0x41, 0x42, 0x43, 0x44, 0x45]);
      expect(found.first.partNumber, '38809-T90-A010');
      final c = ecuProbeRule(out('honda_ecus_found'), 200);
      expect(c.verdict, StepVerdict.pass);
      expect(c.summary, contains('0x40 38809-T90-A010'));
      expect(c.summary, contains('START = 0x46'));
    });
    test('refused reads still count as present', () {
      final found = parseEcuProbe(out('honda_ecus_refused'));
      expect(found, hasLength(6));
      expect(found.every((f) => f.refused), isTrue);
      expect(ecuProbeRule(out('honda_ecus_refused'), 200).summary, contains('refused'));
    });
    test('nothing found warns and still says where to go next', () {
      final c = ecuProbeRule(out('honda_ecus_none'), 200);
      expect(c.verdict, StepVerdict.warn);
      expect(c.summary, contains('START = 0x46'));
    });
  });

  group('health check and battery', () {
    test('both log formats', () {
      expect(v(healthCheckRule(out('honda_health_awake'), 200)), StepVerdict.pass);
      expect(v(healthCheckRule(out('corolla_health_awake'), 200)), StepVerdict.pass);
      expect(v(healthCheckRule(out('corolla_health_asleep'), 200)), StepVerdict.warn);
    });
    test('battery ranges', () {
      final idling = bringupPlanFor('toyota_2015_main_body').step('battery_idling')!;
      expect(v(batteryRule(14.1, idling)), StepVerdict.pass);
      expect(v(batteryRule(12.6, idling)), StepVerdict.warn);
      expect(v(batteryRule(null, idling)), StepVerdict.fail);
    });
  });

  group('plans match the repo', () {
    for (final pack in ['toyota_2015_main_body', 'honda_2025_cgw', 'acme_unknown']) {
      test('$pack: every script exists, safety flags are honest', () {
        final plan = bringupPlanFor(pack);
        expect(plan.steps.map((s) => s.id).toSet(), hasLength(plan.steps.length), reason: 'unique ids');
        for (final s in plan.steps) {
          if (s.kind != StepKind.script) continue;
          expect(s.script, isNotNull, reason: s.id);
          if (pack == 'acme_unknown') continue;
          final f = File('../berry_scripts/$pack/${s.script}.be');
          expect(f.existsSync(), isTrue, reason: '${f.path} for step ${s.id}');
          final src = f.readAsStringSync();
          if (actuatingContract.contains(s.script)) {
            expect(s.actuates, isTrue, reason: '${s.id} runs an actuation script');
          }
          if (s.readOnlyProbe) {
            expect(actuatingContract.contains(s.script), isFalse, reason: s.id);
            expect(src.contains('can_tx('), isFalse, reason: '${s.script} must not transmit');
            expect(src.contains('obd_claim('), isFalse, reason: '${s.script} must not claim an ECU');
          }
          if (s.precondition == null) {
            expect(s.actuates, isFalse, reason: '${s.id}: an actuating step needs a condition');
          }
        }
        for (final s in plan.steps) {
          for (final c in s.compareWith) {
            final i = plan.steps.indexWhere((x) => x.id == c);
            expect(i, greaterThanOrEqualTo(0), reason: '${s.id} compares with unknown step $c');
            expect(i, lessThan(plan.steps.indexOf(s)), reason: '${s.id} compares with a later step $c');
          }
        }
      });
    }

    test('steps that check the interlock stop the checklist on failure', () {
      final plan = bringupPlanFor('toyota_2015_main_body');
      for (final id in ['interlock_trunk', 'interlock_unlock', 'api_idling', 'battery_idling', 'alarm']) {
        expect(plan.step(id)!.stopOnFail, isTrue, reason: id);
      }
      expect(bringupPlanFor('honda_2025_cgw').step('obd_idling')!.stopOnFail, isTrue);
    });

    test('the published driver-door frame is tried after the alarm check, before the manual search', () {
      final plan = bringupPlanFor('toyota_2015_main_body');
      final ids = plan.steps.map((s) => s.id).toList();
      final step = plan.step('driver_door_candidate')!;
      expect(step.script, 'veh_probe_driver_door');
      expect(step.actuates, isTrue);
      expect(step.readOnlyProbe, isFalse);
      expect(step.precondition, isNotNull);
      expect(step.observation, contains('ONLY the driver'));
      expect(ids.indexOf('driver_door_candidate'), ids.indexOf('alarm') + 1);
      expect(ids.indexOf('driver_door'), greaterThan(ids.indexOf('driver_door_candidate')));
    });

    test('driver-door rule reads the real script output', () {
      expect(v(driverDoorProbeRule(out('corolla_driver_door_accepted'), 200)), StepVerdict.pass);
      expect(v(driverDoorProbeRule(out('corolla_driver_door_silent'), 200)), StepVerdict.warn);
      expect(v(driverDoorProbeRule(out('corolla_driver_door_refused'), 200)), StepVerdict.fail);
      expect(v(driverDoorProbeRule(out('corolla_driver_door_idling'), 200)), StepVerdict.fail);
      expect(v(driverDoorProbeRule('', 200)), StepVerdict.fail);
      expect(v(driverDoorProbeRule('', 404)), StepVerdict.fail);
    });

    test('the Honda plan never actuates', () {
      expect(bringupPlanFor('honda_2025_cgw').steps.any((s) => s.actuates), isFalse);
    });
  });

  group('lock-state probe', () {
    test('parses only positive replies', () {
      expect(parseLockProbe(out('corolla_lockstate_locked')), {
        '21 05': '58056105801200',
        '21 0A': '5804610A0100',
        '21 10': '58046110AA55',
      });
      final h = parseLockProbe(out('honda_lockstate_locked'));
      expect(h.keys, ['22 F181', '22 B001'], reason: 'refused DID B002 is not a reading');
      expect(h['22 B001'], '62B00101');
    });

    test('Corolla: the lock byte is found, the counter is noise', () {
      final d = diffLockProbe(
          out('corolla_lockstate_locked'), out('corolla_lockstate_unlocked'), out('corolla_lockstate_relocked'));
      expect(d.compared, 3);
      expect(d.candidates, hasLength(1));
      final c = d.candidates.single;
      expect([c.key, c.byteIndex, c.locked, c.unlocked, c.mask], ['21 05', 4, 0x80, 0x00, 0x80]);
      expect(c.description, '21 05 byte 4: locked 0x80, unlocked 0x00 (bits 0x80)');
      expect(d.noisyKeys, ['21 0A']);
    });

    test('Honda (configured): DID B001 byte 3', () {
      final d = diffLockProbe(
          out('honda_lockstate_locked'), out('honda_lockstate_unlocked'), out('honda_lockstate_relocked'));
      expect(d.candidates.map((c) => c.description), ['22 B001 byte 3: locked 0x01, unlocked 0x00 (bits 0x01)']);
    });

    test('a byte that also changed between the two locked reads is never a candidate', () {
      const a = 'lockprobe 21 05: 61 05 80';
      const u = 'lockprobe 21 05: 61 05 00';
      const b = 'lockprobe 21 05: 61 05 81';
      final d = diffLockProbe(a, u, b);
      expect(d.candidates, isEmpty);
      expect(d.noisyKeys, ['21 05']);
    });

    test('identifiers missing from a run are reported, not compared', () {
      final d = diffLockProbe('lockprobe 21 05: 6105 80', 'lockprobe 21 06: 6106 00', 'lockprobe 21 05: 6105 80');
      expect(d.compared, 0);
      expect(d.missingKeys, ['21 05', '21 06']);
    });

    test('read rule', () {
      expect(v(lockReadRule(out('corolla_lockstate_locked'), 200)), StepVerdict.pass);
      expect(lockReadRule(out('corolla_lockstate_locked'), 200).summary, contains('START = 0x31'));
      expect(v(lockReadRule(out('corolla_lockstate_idling'), 200)), StepVerdict.fail);
      expect(v(lockReadRule(out('honda_lockstate_unconfigured'), 200)), StepVerdict.warn);
      expect(v(lockReadRule('lockprobe: done LIDs 0x01-0x30: 0 answered', 200)), StepVerdict.warn);
      expect(v(lockReadRule('', 404)), StepVerdict.fail);
    });

    test('compare step reads the two earlier steps through BringupStep.check', () {
      final step = bringupPlanFor('toyota_2015_main_body').step('lockstate_relocked')!;
      final saved = {
        'lockstate_locked': out('corolla_lockstate_locked'),
        'lockstate_unlocked': out('corolla_lockstate_unlocked'),
      };
      final c = step.check(out('corolla_lockstate_relocked'), 200, (id) => saved[id] ?? '')!;
      expect(c.verdict, StepVerdict.pass);
      expect(c.summary, contains('21 05 byte 4'));
      final early = step.check(out('corolla_lockstate_relocked'), 200, (_) => '')!;
      expect(early.verdict, StepVerdict.warn);
      expect(early.summary, contains('first'));
      // same reading every time -> nothing follows the locks
      final none = step.check(out('corolla_lockstate_relocked'), 200, (_) => out('corolla_lockstate_relocked'))!;
      expect(none.verdict, StepVerdict.warn);
      expect(none.summary, contains('no byte followed the lock state'));
    });

    test('Corolla reads come after the alarm check; Honda reads are read-only probes', () {
      final corolla = bringupPlanFor('toyota_2015_main_body');
      final ids = corolla.steps.map((s) => s.id).toList();
      expect(ids.indexOf('lockstate_locked'), greaterThan(ids.indexOf('alarm')));
      expect(corolla.step('lockstate_locked')!.readOnlyProbe, isFalse,
          reason: 'it transmits read requests on 0x750, so it is gated like any full-pack script');
      final honda = bringupPlanFor('honda_2025_cgw');
      expect(honda.readOnlyProbeScripts, contains('veh_probe_lockstate'));
      for (final p in [corolla, honda]) {
        for (final id in ['lockstate_locked', 'lockstate_unlocked', 'lockstate_relocked']) {
          expect(p.step(id)!.actuates, isFalse);
          expect(p.step(id)!.precondition, isNotNull);
        }
      }
    });
  });

  group('gateBringupScript', () {
    final honda = capsFromRepo('honda_2025_cgw');
    final probes = bringupPlanFor('honda_2025_cgw').readOnlyProbeScripts;

    test('read-only probes run on a telemetry-only pack once identity matched', () {
      expect(probes, containsAll(['veh_probe_obd', 'veh_probe_ecus']));
      expect(gateBringupScript('veh_probe_obd', honda, id(PackIdentityState.match), readOnlyProbes: probes).allowed,
          isTrue);
    });
    test('…but not before veh_info confirmed this pack', () {
      for (final s in [PackIdentityState.unknown, PackIdentityState.mismatch, PackIdentityState.missing]) {
        final g = gateBringupScript('veh_probe_obd', honda, id(s), readOnlyProbes: probes);
        expect(g.allowed, isFalse, reason: s.name);
        expect(g.reason, contains('veh_info'));
      }
    });
    test('names outside the plan get the normal gate', () {
      expect(gateBringupScript('veh_probe_x', honda, id(PackIdentityState.match), readOnlyProbes: probes).allowed,
          isFalse);
      expect(gateBringupScript('veh_lock', honda, id(PackIdentityState.match), readOnlyProbes: probes).allowed,
          isFalse, reason: 'placeholder stays blocked');
    });
  });

  group('session', () {
    final plan = bringupPlanFor('toyota_2015_main_body');
    BringupSession empty() => const BringupSession(vehicleId: 'v1', packId: 'toyota_2015_main_body');

    test('combineVerdict', () {
      expect(combineVerdict(StepVerdict.pass, null, hasObservation: true), StepVerdict.pending);
      expect(combineVerdict(StepVerdict.pass, true, hasObservation: true), StepVerdict.pass);
      expect(combineVerdict(StepVerdict.pass, false, hasObservation: true), StepVerdict.fail);
      expect(combineVerdict(StepVerdict.fail, true, hasObservation: true), StepVerdict.fail);
      expect(combineVerdict(StepVerdict.warn, null, hasObservation: true), StepVerdict.warn);
      expect(combineVerdict(StepVerdict.warn, true, hasObservation: true), StepVerdict.warn);
      expect(combineVerdict(null, true, hasObservation: true), StepVerdict.pass);
      expect(combineVerdict(StepVerdict.pass, null, hasObservation: false), StepVerdict.pass);
    });

    test('a failed stop step locks later actuating steps only', () {
      final s = empty().withRecord('interlock_trunk', const StepRecord(verdict: StepVerdict.fail));
      expect(s.blockingFailure(plan)!.id, 'interlock_trunk');
      expect(s.lockReason(plan, plan.step('lock_awake')!), contains('Interlock check: trunk'));
      expect(s.lockReason(plan, plan.step('battery_off')!), isNull, reason: 'reading 12 V moves nothing');
      expect(s.lockReason(plan, plan.step('interlock_trunk')!), isNull, reason: 'the failed step can be re-run');
      expect(empty().lockReason(plan, plan.step('lock_awake')!), isNull);
    });

    test('JSON round trip; another pack starts fresh', () {
      final s = empty().withRecord(
          'identity',
          StepRecord(
              verdict: StepVerdict.pass,
              ruleVerdict: StepVerdict.pass,
              summary: 'ok',
              output: 'x',
              observed: true,
              notes: 'n',
              at: DateTime(2026, 12, 20)));
      final back = BringupSession.fromJson(jsonDecode(jsonEncode(s.toJson())),
          vehicleId: 'v1', packId: 'toyota_2015_main_body');
      final r = back.recordOf('identity');
      expect([r.verdict, r.ruleVerdict, r.summary, r.output, r.observed, r.notes, r.at],
          [StepVerdict.pass, StepVerdict.pass, 'ok', 'x', true, 'n', DateTime(2026, 12, 20)]);
      final other = BringupSession.fromJson(jsonDecode(jsonEncode(s.toJson())), vehicleId: 'v1', packId: 'honda_2025_cgw');
      expect(other.records, isEmpty);
    });

    test('long output is truncated', () {
      final s = empty().withRecord('identity', StepRecord(output: 'a' * 10000));
      expect(s.recordOf('identity').output.length, lessThan(kMaxStoredOutput + 20));
      expect(s.recordOf('identity').output, endsWith('(truncated)'));
    });

    test('report has results, observations, notes and output, and a stop line', () {
      final s = empty()
          .withRecord('identity',
              StepRecord(verdict: StepVerdict.pass, summary: 'WiCAN carries it', output: out('corolla_info')))
          .withRecord('interlock_trunk',
              StepRecord(verdict: StepVerdict.fail, summary: 'NOT blocked', output: out('corolla_trunk_asleep'),
                  observed: false, notes: 'trunk opened ```oops```'));
      final r = buildBringupReport(plan: plan, session: s, vehicleName: 'Corolla', now: DateTime(2026, 12, 20));
      expect(r, contains('# 2015 Corolla bring-up: Corolla'));
      expect(r, contains('[PASS] Check the WiCAN carries'));
      expect(r, contains('[FAIL] Interlock check: trunk while idling'));
      expect(r, contains('Did the trunk stay shut? **No**'));
      expect(r, contains('**Stopped at: Interlock check: trunk while idling**'));
      expect(r, contains('veh_trunk: sent'));
      expect(r, contains('Notes: trunk opened'));
      expect('```'.allMatches(r).length.isEven, isTrue, reason: 'fences stay balanced');
      expect(r, isNot(contains('bleDeviceId')));
    });
  });
}
