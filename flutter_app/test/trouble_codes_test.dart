// SPDX-License-Identifier: MPL-2.0
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:wican_auto_key/services/storage_service.dart';
import 'package:wican_auto_key/services/trouble_codes.dart';
import 'package:wican_auto_key/ui/sheets/health_scan_sheet.dart';
import 'package:wican_auto_key/ui/theme/app_theme.dart';

final at = DateTime(2026, 12, 4, 18);
HealthScan scan(String m3, [String m7 = '47 00', DateTime? when]) =>
    parseHealthScan('Stored DTCs (Mode 03) raw: $m3\nPending DTCs (Mode 07) raw: $m7', at: when ?? at);

void main() {
  test('reads what the real scripts print, for both packs', () {
    final f = jsonDecode(File('test/fixtures/bringup_probe_outputs.json').readAsStringSync()) as Map<String, dynamic>;
    for (final k in ['corolla_health_awake', 'honda_health_awake']) {
      final s = parseHealthScan(f[k] as String, at: at);
      expect((s.complete, s.headline), (true, 'No trouble codes'), reason: k);
    }
    final asleep = parseHealthScan(f['corolla_health_asleep'] as String, at: at);
    expect((asleep.noAnswer, asleep.headline), (true, 'No answer from the engine'));
  });

  test('decodes codes of every family, ignores padding', () {
    expect(decodeTroubleCode(0x04, 0x20), 'P0420');
    expect(decodeTroubleCode(0x41, 0x23), 'C0123');
    expect(decodeTroubleCode(0x92, 0x34), 'B1234');
    expect(decodeTroubleCode(0xC1, 0x00), 'U0100');
    final s = scan('43 02 04 20 01 71 00 00', '4702 0420 0302');
    expect(s.stored.codes, ['P0420', 'P0171']);
    expect(s.pendingOnly, ['P0302']);
    expect(s.headline, '3 trouble codes');
  });

  test('a refused, cut or garbled answer is never "no codes"', () {
    for (final bad in ['7F 03 11', '43', '43 02 04 20', 'zz', '', '47 00', '430']) {
      final s = scan(bad);
      expect(s.complete, isFalse, reason: '"$bad"');
      expect(s.headline, isNot('No trouble codes'), reason: '"$bad"');
    }
    expect(scan('43 02 04 20').stored.codes, ['P0420'], reason: 'keeps what it did read');
    expect(parseHealthScan('', at: at).complete, isFalse);
  });

  test('descriptions: known, misfire, generic and maker codes', () {
    expect(describeTroubleCode('P0420'), startsWith('Catalytic converter'));
    expect(describeTroubleCode('P0304'), 'Cylinder 4 misfire');
    expect(describeTroubleCode('P0312'), 'Cylinder 12 misfire');
    expect(describeTroubleCode('P0999'), startsWith('Standard engine'));
    expect(describeTroubleCode('P1604'), contains('car maker\'s own'));
    expect(describeTroubleCode('P3190'), contains('car maker\'s own'));
    expect(describeTroubleCode('P34A0'), startsWith('Standard'));
    expect(urgentAdvice('P0302'), contains('flashing'));
    expect(urgentAdvice('P0A80'), isNull);
    expect(urgentAdvice('P0420'), isNull);
  });

  test('past codes; an ignition-off scan does not hide the last real one', () async {
    final log = const HealthScanLog()
        .add(scan('43 01 04 56', '47 00', at.subtract(const Duration(days: 5))))
        .add(scan('43 01 04 20'))
        .add(parseHealthScan('Mode 03: no reply\nMode 07: no reply', at: at.add(const Duration(hours: 1))));
    expect(log.latest!.noAnswer, isTrue);
    expect(log.lastAnswered!.stored.codes, ['P0420']);
    expect(log.past.map((p) => p.code), ['P0456']);

    SharedPreferences.setMockInitialValues({});
    final s = StorageService();
    await s.saveHealthScans('a', log);
    final back = await s.loadHealthScans('a');
    expect(back.scans.length, 3);
    expect(back.lastAnswered!.stored.codes, ['P0420']);
    await s.clearHealthScans('a');
    expect((await s.loadHealthScans('a')).isEmpty, isTrue);
  });

  testWidgets('sheet shows the code, its meaning, and earlier ones', (t) async {
    t.view.physicalSize = const Size(800, 1800);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.pumpWidget(MaterialApp(
      theme: buildAppTheme(),
      home: Scaffold(
        body: HealthScanSheetBody(
          vehicleName: 'Corolla',
          initialLog: const HealthScanLog(),
          onScan: () async => (
            log: const HealthScanLog()
                .add(scan('43 01 04 56', '47 00', at.subtract(const Duration(days: 5))))
                .add(scan('43 01 04 20')),
            error: null,
          ),
        ),
      ),
    ));
    expect(find.textContaining('No scan yet'), findsOneWidget);
    await t.tap(find.byKey(const Key('health_scan_run')));
    await t.pumpAndSettle();
    expect(find.text('1 trouble code'), findsOneWidget);
    expect(find.text('P0420'), findsOneWidget);
    expect(find.textContaining('Catalytic converter'), findsOneWidget);
    expect(find.text('P0456'), findsOneWidget);
  });
}
