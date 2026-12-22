// SPDX-License-Identifier: MPL-2.0
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wican_auto_key/models/vehicle_capabilities.dart';
import 'package:wican_auto_key/services/activity_log.dart';
import 'package:wican_auto_key/services/practice/practice_session.dart';
import 'package:wican_auto_key/services/proximity_engine.dart';
import 'package:wican_auto_key/services/script_run_result.dart';
import 'package:wican_auto_key/ui/screens/practice_screen.dart';
import 'package:wican_auto_key/ui/theme/app_theme.dart';

final corolla = VehicleCapabilities.tryParse(File('assets/packs/$kPracticePack.json').readAsStringSync())!;

PracticeSession session() => PracticeSession(
    caps: corolla, onChanged: () {}, now: DateTime(2026, 12, 4, 18), pace: Duration.zero, sleep: (_) async {});

Future<void> ticks(PracticeSession s, int n) async {
  for (var i = 0; i < n; i++) {
    s.tick();
    // Let a command that this tick started finish.
    for (var k = 0; k < 12; k++) {
      await Future<void>.delayed(Duration.zero);
    }
  }
}

List<String> titles(PracticeSession s) => [for (final e in s.activity.entries.reversed) e.title];

void main() {
  test('sealed off: no Bluetooth, storage or background guard is imported', () {
    final src = File('lib/services/practice/practice_session.dart').readAsStringSync();
    final imports = RegExp(r"^import '([^']+)'", multiLine: true).allMatches(src).map((m) => m.group(1)!).toList();
    expect(imports, isNotEmpty);
    for (final bad in ['flutter_blue_plus', 'ble_wican', 'ble_http', 'storage_service', 'foreground', 'coordinator', 'ios_']) {
      expect(imports.where((i) => i.contains(bad)), isEmpty, reason: bad);
    }
    final screen = File('lib/ui/screens/practice_screen.dart').readAsStringSync();
    expect(screen, isNot(contains('storage_service.dart')));
    expect(screen, isNot(contains('proximity_coordinator.dart')));
  });

  test('the pretend answers are read like the recorded real ones', () async {
    final recorded = jsonDecode(File('test/fixtures/sim_car_runs.json').readAsStringSync()) as Map<String, dynamic>;
    ScriptRunKind real(String k) =>
        ScriptRunResult.fromResponse(recorded[k]['status'] as int, recorded[k]['body'] as String).kind;
    Future<ScriptRunKind> pretend(String script, {bool engine = false}) async {
      final link = PracticeLink(PracticeCar()..engineOn = engine, pace: Duration.zero);
      final r = await link.runScript(script);
      return ScriptRunResult.fromResponse(r.statusCode, r.bodyText).kind;
    }

    expect(await pretend('veh_lock'), real('lock_unlocked'));
    expect(await pretend('veh_unlock'), real('unlock_awake'));
    expect(await pretend('veh_unlock_safe'), real('unlock_safe_asleep'));
    expect(await pretend('veh_unlock_safe', engine: true), real('unlock_safe_idling'));
    expect(await pretend('veh_trunk', engine: true), real('trunk_idling'));
    expect(await pretend('veh_panic'), real('panic_asleep'));
  });

  test('lock and unlock change the pretend car and the history', () async {
    final s = session();
    await s.run('veh_unlock', 'Unlock');
    expect(s.car.locked, isFalse);
    await s.run('veh_lock', 'Lock');
    expect(s.car.locked, isTrue);
    expect(titles(s), containsAll(['Unlock sent', 'Lock sent']));
  });

  test('walk-up: nothing at the car, ready after 90 s away, unlocks at the door, relocks when leaving', () async {
    final s = session();
    await ticks(s, 30);
    expect(s.car.locked, isTrue, reason: 'never fires while already standing there');

    s.walkTo(PracticeSession.farFeet);
    await ticks(s, 30);
    expect(s.guardState, ProximityState.cooldownWaitingAway, reason: 'less than 90 s away');
    await ticks(s, 30);
    expect(s.guardState, ProximityState.armedAway);

    s.walkTo(PracticeSession.doorFeet);
    await ticks(s, 25);
    expect(s.car.locked, isFalse);

    s.walkTo(PracticeSession.farFeet);
    await ticks(s, 25);
    expect(s.car.locked, isTrue, reason: 'walk-away relock');
    expect(titles(s), ['Walk-up ready', 'Unlock sent', 'Lock sent']);
    expect(s.activity.entries.first.detail, contains('walked away'));
  });

  test('engine running: walk-up is refused and says so', () async {
    final s = session()
      ..setEngine(true)
      ..walkTo(PracticeSession.farFeet);
    await ticks(s, 60);
    s.walkTo(PracticeSession.doorFeet);
    await ticks(s, 25);
    expect(s.car.locked, isTrue);
    expect(s.activity.entries.first.kind, ActivityKind.notDone);
    expect(s.activity.entries.first.detail, contains('engine was running (14.1 V)'));
  });

  test('walk-up off never unlocks', () async {
    final s = session()
      ..setWalkUp(false)
      ..walkTo(PracticeSession.farFeet);
    await ticks(s, 60);
    s.walkTo(PracticeSession.doorFeet);
    await ticks(s, 25);
    expect(s.car.locked, isTrue);
    expect(s.activity.isEmpty, isTrue);
  });

  testWidgets('screen says it is practice, and Unlock works', (t) async {
    t.view.physicalSize = const Size(800, 2000);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.pumpWidget(MaterialApp(theme: buildAppTheme(), home: PracticeScreen(caps: corolla)));
    expect(find.textContaining('Nothing is sent to a real one'), findsOneWidget);
    expect(find.text('Locked · Engine off'), findsOneWidget);
    await t.tap(find.byKey(const ValueKey('practice_unlock')));
    for (var i = 0; i < 30; i++) {
      await t.pump(const Duration(milliseconds: 100));
    }
    expect(find.text('Unlocked · Engine off'), findsOneWidget);
    expect(find.text('Unlock sent'), findsWidgets);
    await t.pumpWidget(const SizedBox());
    await t.pump(const Duration(seconds: 5));
  });
}
