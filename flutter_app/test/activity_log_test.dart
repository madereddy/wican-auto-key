// SPDX-License-Identifier: MPL-2.0
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:wican_auto_key/services/activity_log.dart';
import 'package:wican_auto_key/services/script_run_result.dart';
import 'package:wican_auto_key/services/storage_service.dart';
import 'package:wican_auto_key/ui/sheets/activity_sheet.dart';
import 'package:wican_auto_key/ui/theme/app_theme.dart';

final at = DateTime(2026, 12, 4, 18, 42);

ActivityEntry entry(String title, {DateTime? when, String detail = ''}) =>
    ActivityEntry(at: when ?? at, kind: ActivityKind.lock, title: title, detail: detail);

void main() {
  final recorded = jsonDecode(File('test/fixtures/sim_car_runs.json').readAsStringSync()) as Map<String, dynamic>;
  ActivityEntry? fromRecording(String key, String script, [ActivityOrigin origin = ActivityOrigin.walkUp]) {
    final j = recorded[key] as Map<String, dynamic>;
    return activityForRun(
        script: script,
        run: ScriptRunResult.fromResponse(j['status'] as int, j['body'] as String),
        origin: origin,
        at: at);
  }

  test('real script answers become plain lines', () {
    final ok = fromRecording('unlock_safe_asleep', 'veh_unlock_safe')!;
    expect((ok.kind, ok.title, ok.detail), (ActivityKind.unlock, 'Unlock sent', 'Walk-up'));

    final idling = fromRecording('unlock_safe_idling', 'veh_unlock_safe')!;
    expect((idling.kind, idling.title, idling.detail),
        (ActivityKind.notDone, 'Did not unlock', 'Walk-up. The engine was running.'));

    final canOff = fromRecording('lock_can_off', 'veh_lock', ActivityOrigin.app)!;
    expect(canOff.title, 'Did not lock');
    expect(canOff.detail, contains('Is my WiCAN ready?'));

    expect(fromRecording('unlock_safe_body_refuses', 'veh_unlock_safe')!.kind, ActivityKind.checkCar);
    expect(fromRecording('not_installed', 'veh_horn')!.title, 'Did not sound the horn');
  });

  test('a lost answer never leaks the raw error, and says to check the car', () {
    final e = activityForRun(
        script: 'veh_lock',
        run: ScriptRunResult.answerLost('device AA:BB:CC:DD:EE:FF gone'),
        origin: ActivityOrigin.relock,
        at: at)!;
    expect(e.kind, ActivityKind.checkCar);
    expect(e.detail, isNot(contains('AA:BB')));
    expect(e.detail, contains('check the car'));
  });

  test('read-only and probe scripts are not history', () {
    for (final s in ['veh_info', 'veh_health_check', 'veh_probe_obd']) {
      expect(activityNotSent(script: s, why: 'x', origin: ActivityOrigin.app, at: at), isNull, reason: s);
    }
  });

  test('log: newest first, repeats ignored, old and excess entries dropped', () {
    var log = const ActivityLog().add(entry('a')).add(entry('b', when: at.add(const Duration(minutes: 1))));
    expect(log.entries.map((e) => e.title), ['b', 'a']);
    expect(identical(log.add(entry('a')), log), isTrue);
    log = log.add(entry('c', when: at.add(const Duration(days: 70))));
    expect(log.entries.map((e) => e.title), ['c']);
    for (var i = 0; i < ActivityLog.maxEntries + 20; i++) {
      log = log.add(entry('n$i', when: at.add(Duration(days: 70, seconds: i + 1))));
    }
    expect(log.entries.length, ActivityLog.maxEntries);
    expect(ActivityLog.fromJson(jsonDecode(jsonEncode(log.toJson()))).entries.first.title, log.entries.first.title);
    expect(ActivityLog.fromJson('junk').isEmpty, isTrue);
  });

  test('the guard buffer round-trips, is capped, and survives junk', () {
    String? raw = 'garbage';
    for (var i = 0; i < kMaxBufferedActivity + 5; i++) {
      raw = appendBufferedActivity(raw, 'corolla', entry('n$i'));
    }
    final parsed = parseBufferedActivity(raw);
    expect(parsed.length, kMaxBufferedActivity);
    expect(parsed.last.entry.title, 'n${kMaxBufferedActivity + 4}');
    expect(parsed.last.vehicleId, 'corolla');
    expect(parsed.last.entry.at, at);
    expect(parseBufferedActivity('[{"id":"x"},3,{"id":"y","t":"bad","m":"t"}]'), isEmpty);
  });

  test('stored per car', () async {
    SharedPreferences.setMockInitialValues({'wican_activity_v1_broken': '{oops'});
    final s = StorageService();
    await s.saveActivity('a', const ActivityLog().add(entry('x')));
    expect((await s.loadActivity('a')).entries.single.title, 'x');
    expect((await s.loadActivity('b')).isEmpty, isTrue);
    expect((await s.loadActivity('broken')).isEmpty, isTrue);
    await s.clearActivity('a');
    expect((await s.loadActivity('a')).isEmpty, isTrue);
  });

  testWidgets('sheet groups by day', (t) async {
    final log = const ActivityLog()
        .add(entry('Unlock sent', detail: 'Walk-up'))
        .add(entry('Lock sent', when: at.subtract(const Duration(days: 1))));
    await t.pumpWidget(MaterialApp(
      theme: buildAppTheme(),
      home: Scaffold(
        body: ActivitySheetBody(
            vehicleName: 'Corolla', log: log, now: at.add(const Duration(hours: 1)), onClear: () {}),
      ),
    ));
    expect(find.text('Today'), findsOneWidget);
    expect(find.text('Yesterday'), findsOneWidget);
    expect(find.text('6:42 PM'), findsNWidgets(2));
    expect(find.text('Unlock sent'), findsOneWidget);
  });
}
