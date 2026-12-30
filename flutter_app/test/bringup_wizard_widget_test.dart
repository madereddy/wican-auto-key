// SPDX-License-Identifier: MPL-2.0
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wican_auto_key/services/bringup/bringup_plan.dart';
import 'package:wican_auto_key/services/bringup/bringup_session.dart';
import 'package:wican_auto_key/ui/screens/bringup_wizard_screen.dart';

final Map<String, dynamic> fx =
    jsonDecode(File('test/fixtures/bringup_probe_outputs.json').readAsStringSync()) as Map<String, dynamic>;

class FakeCar {
  final runs = <String>[];
  final Map<String, String> outputs;
  String? notRun;
  double? volts = 12.6;
  FakeCar(this.outputs);

  Future<BringupRunOutcome> run(String script, {required bool readOnlyProbe}) async {
    if (notRun != null) return BringupRunOutcome(notRunReason: notRun);
    runs.add(script);
    return BringupRunOutcome(httpStatus: 200, output: outputs[script] ?? '');
  }

  Future<({double? volts, String? notRunReason})> battery() async => (volts: volts, notRunReason: null);
}

void main() {
  late BringupSession saved;

  Widget host(BringupPlan plan, FakeCar car, {BringupSession? session, VoidCallback? onReadyCheck}) => MaterialApp(
        home: BringupWizardScreen(
          vehicleName: 'Corolla',
          plan: plan,
          initialSession: session ?? BringupSession(vehicleId: 'v1', packId: plan.packId),
          runScript: car.run,
          readBattery: car.battery,
          onSessionChanged: (s) => saved = s,
          onReadyCheck: onReadyCheck,
        ),
      );

  // The checklist's own ListView (the notes TextFields are scrollables too).
  final listScroll = find.descendant(of: find.byType(ListView), matching: find.byType(Scrollable)).first;

  Future<void> open(WidgetTester t, String stepId) async {
    final card = find.byKey(ValueKey('step_$stepId'));
    // Back to the top first: after a run the wizard moves on to the next step.
    await t.fling(find.byType(ListView), const Offset(0, 4000), 4000);
    await t.pumpAndSettle();
    await t.scrollUntilVisible(card, 200, scrollable: listScroll);
    if (find.byKey(ValueKey('skip_$stepId')).evaluate().isEmpty) {
      final header = find.descendant(of: card, matching: find.byType(ListTile)).first;
      await t.ensureVisible(header);
      await t.pumpAndSettle();
      await t.tap(header);
      await t.pumpAndSettle();
      // Opening a card collapses the one above it, so the list jumps: find it again.
      await t.fling(find.byType(ListView), const Offset(0, 4000), 4000);
      await t.pumpAndSettle();
      await t.scrollUntilVisible(find.byKey(ValueKey('skip_$stepId')), 200, scrollable: listScroll);
    }
  }

  Future<void> tapKey(WidgetTester t, String key) async {
    final f = find.byKey(ValueKey(key));
    await t.ensureVisible(f);
    await t.pumpAndSettle();
    await t.tap(f);
    await t.pumpAndSettle();
  }

  FilledButton runButton(WidgetTester t, String stepId) =>
      t.widget<FilledButton>(find.byKey(ValueKey('run_$stepId')));

  testWidgets('run needs the condition confirmed, every time', (t) async {
    final plan = bringupPlanFor('honda_2025_cgw');
    final car = FakeCar({'veh_probe_obd': fx['honda_obd_idling'] as String});
    await t.pumpWidget(host(plan, car));
    await open(t, 'obd_idling');

    expect(runButton(t, 'obd_idling').onPressed, isNull);
    await tapKey(t, 'confirm_obd_idling');
    expect(runButton(t, 'obd_idling').onPressed, isNotNull);
    await tapKey(t, 'run_obd_idling');

    expect(car.runs, ['veh_probe_obd']);
    expect(saved.recordOf('obd_idling').verdict, StepVerdict.pass);
    expect(saved.recordOf('obd_idling').output, contains('11-bit OBD answers'));

    // The condition was consumed by the run: confirm again to re-run.
    await open(t, 'obd_idling');
    expect(runButton(t, 'obd_idling').onPressed, isNull);
  });

  testWidgets('a failed interlock check stops the checklist and locks actuating steps', (t) async {
    final plan = bringupPlanFor('toyota_2015_main_body');
    // The trunk script sent its frames with the engine "idling": must fail.
    final car = FakeCar({'veh_trunk': fx['corolla_trunk_asleep'] as String});
    await t.pumpWidget(host(plan, car));
    await open(t, 'interlock_trunk');
    await tapKey(t, 'confirm_interlock_trunk');
    await tapKey(t, 'run_interlock_trunk');

    expect(saved.recordOf('interlock_trunk').verdict, StepVerdict.fail);
    await t.scrollUntilVisible(find.byKey(const ValueKey('stop_banner')), -200, scrollable: listScroll);
    expect(find.byKey(const ValueKey('stop_banner')), findsOneWidget);

    await open(t, 'lock_awake');
    expect(find.textContaining('Locked: "Interlock check: trunk while idling" failed'), findsOneWidget);
    final confirm = t.widget<CheckboxListTile>(find.byKey(const ValueKey('confirm_lock_awake')));
    expect(confirm.onChanged, isNull);
    expect(runButton(t, 'lock_awake').onPressed, isNull);

    // Reading 12 V moves nothing, so it stays available.
    await open(t, 'battery_off');
    await tapKey(t, 'confirm_battery_off');
    await tapKey(t, 'run_battery_off');
    expect(saved.recordOf('battery_off').verdict, StepVerdict.pass);
  });

  testWidgets('a "No" observation fails a step whose output passed', (t) async {
    final plan = bringupPlanFor('toyota_2015_main_body');
    final car = FakeCar({'veh_trunk': fx['corolla_trunk_idling'] as String});
    await t.pumpWidget(host(plan, car));
    await open(t, 'interlock_trunk');
    await tapKey(t, 'confirm_interlock_trunk');
    await tapKey(t, 'run_interlock_trunk');
    expect(saved.recordOf('interlock_trunk').verdict, StepVerdict.pending, reason: 'waits for the answer');

    await open(t, 'interlock_trunk');
    await tapKey(t, 'no_interlock_trunk');
    expect(saved.recordOf('interlock_trunk').verdict, StepVerdict.fail);
    await open(t, 'interlock_trunk');
    await tapKey(t, 'yes_interlock_trunk');
    expect(saved.recordOf('interlock_trunk').verdict, StepVerdict.pass);
  });

  testWidgets('lock-state: the third read compares with the two saved reads', (t) async {
    final plan = bringupPlanFor('toyota_2015_main_body');
    final ranges = plan.step('lockstate_locked')!.moreScripts;
    expect(ranges, hasLength(4));
    final car = FakeCar({});
    await t.pumpWidget(host(plan, car));
    for (final (step, fixture) in [
      ('lockstate_locked', 'corolla_lockstate_locked'),
      ('lockstate_unlocked', 'corolla_lockstate_unlocked'),
      ('lockstate_relocked', 'corolla_lockstate_relocked'),
    ]) {
      car.outputs['veh_probe_lockstate'] = fx[fixture] as String;
      for (final x in ranges) {
        car.outputs[x] = 'lockprobe: done LIDs';
      }
      await open(t, step);
      await tapKey(t, 'confirm_$step');
      await tapKey(t, 'run_$step');
    }
    final read = ['veh_probe_lockstate', ...ranges];
    expect(car.runs, [...read, ...read, ...read]);
    expect(saved.recordOf('lockstate_locked').output, contains('lockprobe: done LIDs'));
    final r = saved.recordOf('lockstate_relocked');
    expect(r.verdict, StepVerdict.pass);
    expect(r.summary, contains('21 05 byte 4: locked 0x80, unlocked 0x00'));
  });

  testWidgets('not connected: nothing is recorded, the reason is shown', (t) async {
    final plan = bringupPlanFor('honda_2025_cgw');
    final car = FakeCar({})..notRun = 'Pair the WiCAN PRO first';
    await t.pumpWidget(host(plan, car));
    await open(t, 'identity');
    await tapKey(t, 'run_identity');
    expect(find.text('Pair the WiCAN PRO first'), findsOneWidget);
    expect(car.runs, isEmpty);
  });

  testWidgets('manual steps, skip, and copying the report', (t) async {
    String? clip;
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') clip = (call.arguments as Map)['text'] as String?;
      return null;
    });
    final plan = bringupPlanFor('honda_2025_cgw');
    final car = FakeCar({'veh_info': fx['honda_info'] as String});
    await t.pumpWidget(host(plan, car));

    await open(t, 'settings');
    await tapKey(t, 'yes_settings');
    expect(saved.recordOf('settings').verdict, StepVerdict.pass);

    await open(t, 'identity');
    await tapKey(t, 'run_identity');
    expect(saved.recordOf('identity').verdict, StepVerdict.pass);

    await open(t, 'obd_asleep');
    await tapKey(t, 'skip_obd_asleep');
    expect(saved.recordOf('obd_asleep').verdict, StepVerdict.skipped);

    await t.tap(find.byKey(const ValueKey('copy_report')));
    await t.pumpAndSettle();
    expect(clip, contains('# 2023–2025 Honda (Pilot) bring-up: Corolla'));
    expect(clip, contains('[PASS] Check the WiCAN carries'));
    expect(clip, contains('[SKIP] OBD addressing, car asleep'));
    expect(clip, contains('"wican_auto_key_pack":"honda_2025_cgw"'));
  });

  testWidgets('the settings step offers the ready check, which decides nothing by itself', (t) async {
    final plan = bringupPlanFor('toyota_2015_main_body');
    var opened = 0;
    await t.pumpWidget(host(plan, FakeCar({}), onReadyCheck: () => opened++));
    await tapKey(t, 'ready_check');
    expect(opened, 1);
    // Back at the top: the step still waits for the user's own answer.
    await t.drag(find.byType(ListView).first, const Offset(0, 3000));
    await t.pumpAndSettle();
    expect(find.text('0 of ${plan.steps.length} steps done'), findsOneWidget);
  });

  testWidgets('progress resumes from a saved session', (t) async {
    final plan = bringupPlanFor('honda_2025_cgw');
    final session = BringupSession(vehicleId: 'v1', packId: plan.packId)
        .withRecord('settings', const StepRecord(verdict: StepVerdict.pass))
        .withRecord('identity', const StepRecord(verdict: StepVerdict.pass, summary: 'WiCAN carries honda'));
    await t.pumpWidget(host(plan, FakeCar({}), session: session));
    expect(find.text('2 of ${plan.steps.length} steps done'), findsOneWidget);
    // The first unfinished step is open.
    expect(find.byKey(const ValueKey('run_obd_idling')), findsOneWidget);
  });
}
