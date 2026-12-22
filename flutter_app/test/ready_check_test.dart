// SPDX-License-Identifier: MPL-2.0
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wican_auto_key/models/pack_identity.dart';
import 'package:wican_auto_key/models/vehicle_capabilities.dart';
import 'package:wican_auto_key/services/ready_check.dart';
import 'package:wican_auto_key/services/vehicle_command_runner.dart';
import 'package:wican_auto_key/ui/sheets/ready_check_sheet.dart';
import 'package:wican_auto_key/ui/theme/app_theme.dart';

final corolla =
    VehicleCapabilities.tryParse(File('assets/packs/toyota_2015_main_body.json').readAsStringSync())!;

Map<String, dynamic> good() => {
      '/api/can': {'enabled': true, 'silent': false, 'baud_auto': false, 'baud_kbps': 500, 'state': 'ok'},
      '/api/sleep': {'enabled': true, 'sleep_v': 12.2},
      '/api/ble': {'enabled': true, 'passkey_factory': false},
      '/api/scripts': {
        'enabled': true,
        'max_runtime_ms': 10000,
        'scripts': [for (final s in kContractScripts) {'name': s}],
      },
    };

ReadyReport check(Map<String, dynamic> pages, {VehicleCapabilities? caps, PackIdentity? identity}) => evaluateReady(
      pages: {
        for (final e in pages.entries)
          e.key: e.value is LinkResponse ? e.value as LinkResponse : LinkResponse(200, jsonEncode(e.value)),
      },
      caps: caps ?? corolla,
      identity: identity ?? const PackIdentity(state: PackIdentityState.match, detectedPack: 'toyota_2015_main_body'),
    );

void main() {
  test('a well set up WiCAN is ready and reports its sleep voltage', () {
    final r = check(good());
    expect(r.items.map((i) => i.level), everyElement(ReadyLevel.ok));
    expect((r.ready, r.headline, r.sleepVolts), (true, 'Ready', 12.2));
  });

  // The same rules as settings_problems() in tools/provision_wican.py.
  final bad = <String, (String, Map<String, dynamic>, String)>{
    'CAN off': ('/api/can', {'enabled': false}, 'factory setting'),
    'listen-only': ('/api/can', {'enabled': true, 'silent': true}, 'listen-only'),
    'automatic rate': ('/api/can', {'enabled': true, 'baud_auto': true, 'baud_kbps': 0}, 'Automatic'),
    'wrong rate': ('/api/can', {'enabled': true, 'baud_kbps': 250}, '250'),
    'mismatch': ('/api/can', {'enabled': true, 'baud_kbps': 500, 'state': 'mismatch'}, 'cannot read'),
    'sleep off': ('/api/sleep', {'enabled': false}, 'drain'),
    'sleep too high': ('/api/sleep', {'enabled': true, 'sleep_v': 13.1}, '13.1'),
    'bluetooth off': ('/api/ble', {'enabled': false}, 'off'),
    'factory passkey': ('/api/ble', {'enabled': true, 'passkey_factory': true}, '123456'),
    'scripting off': ('/api/scripts', {'enabled': false, 'scripts': []}, 'off'),
    'nothing installed': ('/api/scripts', {'enabled': true, 'scripts': []}, 'Lock, Unlock'),
  };
  bad.forEach((name, c) {
    test('needs fixing: $name', () {
      final r = check({...good(), c.$1: c.$2});
      final fixes = r.items.where((i) => i.level == ReadyLevel.fix).toList();
      expect(fixes, hasLength(1));
      expect(fixes.single.detail, contains(c.$3));
      expect(fixes.single.fix, isNotEmpty, reason: 'must say what to change');
      expect(r.ready, isFalse);
      expect(r.headline, '1 thing to fix');
    });
  });

  test('fields the firmware does not report are never judged; unread pages never pass', () {
    expect(check({...good(), '/api/can': <String, dynamic>{}, '/api/sleep': <String, dynamic>{}}).ready, isTrue);

    final missing = check(good()..remove('/api/can'));
    expect((missing.ready, missing.headline), (false, 'Could not check everything'));
    final broken = check({...good(), '/api/ble': const LinkResponse(200, 'oops')});
    expect(broken.ready, isFalse);
    final refused = check({...good(), '/api/ble': const LinkResponse(401, '')});
    expect(refused.items.last.level, ReadyLevel.fix);
  });

  test('scripts for another car, a short time limit, and a car without a pack', () {
    final other = check(good(), identity: const PackIdentity(state: PackIdentityState.mismatch, detectedPack: 'x'));
    expect(other.items[1].detail, contains('another car'));
    final short = good();
    (short['/api/scripts'] as Map)['max_runtime_ms'] = 5000;
    expect(check(short).items[1].detail, contains('5.0 s'));
    expect(check(good(), caps: VehicleCapabilities.unknown()).items[1].level, ReadyLevel.warn);
  });

  testWidgets('sheet: one tap shows the result; an error is shown, not a pass', (t) async {
    var answer = (report: check({...good(), '/api/can': {'enabled': false}}), error: null) as ReadyCheckResult;
    await t.pumpWidget(MaterialApp(
      theme: buildAppTheme(),
      home: Scaffold(
          body: ReadyCheckSheetBody(vehicleName: 'Corolla', paired: true, onCheck: () async => answer)),
    ));
    await t.tap(find.byKey(const Key('ready_check_run')));
    await t.pumpAndSettle();
    expect(find.text('1 thing to fix'), findsOneWidget);
    expect(find.textContaining('500 kbit/s'), findsOneWidget);

    answer = (report: null, error: 'Not sent.');
    await t.tap(find.byKey(const Key('ready_check_run')));
    await t.pumpAndSettle();
    expect(find.byKey(const Key('ready_headline')), findsNothing);
    expect(find.text('Not sent.'), findsOneWidget);
  });
}
