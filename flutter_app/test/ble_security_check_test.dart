import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:wican_auto_key/services/ble_security_check.dart';

const goodBle =
    '{"connected":true,"secured":true,"passkey_factory":false,"pair_failed":0,"pair_wait_s":0,'
    '"pairing_enabled":false,"pairing_left_s":0,"pairing_window_s":300}';
const goodMgr = '{"enabled":true,"passkey":"482913","bonding":true,"sc_only":true,"pairing_window_min":5}';

void main() {
  test('A hardened WiCAN reads as hardened', () {
    final r = evaluateBleSecurity(bleStatus: 200, bleBody: goodBle, managerStatus: 200, managerBody: goodMgr);
    expect(r.verdict, BleSecurityVerdict.hardened);
    expect(r.issues, isEmpty);
  });

  test('401 over the paired link = factory passkey (or pre-beta.18 firmware)', () {
    final r = evaluateBleSecurity(bleStatus: 401, bleBody: '');
    expect(r.weak, isTrue);
    expect(r.issues.single, contains('123456'));
  });

  test('passkey_factory, unsecured link and an always-open pairing window are weaknesses', () {
    final r = evaluateBleSecurity(
      bleStatus: 200,
      bleBody: '{"secured":false,"passkey_factory":true,"pairing_window_s":0}',
      managerStatus: 200,
      managerBody: goodMgr,
    );
    expect(r.weak, isTrue);
    expect(r.issues.length, 3);
    expect(r.issues.first, contains('factory'));
  });

  test('sc_only or bonding off is a weakness', () {
    final r = evaluateBleSecurity(
      bleStatus: 200,
      bleBody: goodBle,
      managerStatus: 200,
      managerBody: '{"bonding":false,"sc_only":false}',
    );
    expect(r.issues.length, 2);
  });

  test('Firmware without the beta.18 fields is flagged as old', () {
    final r = evaluateBleSecurity(bleStatus: 200, bleBody: '{"connected":true,"secured":true}');
    expect(r.weak, isTrue);
    expect(r.issues.single, contains('6.0.0-beta.18'));
  });

  test('Unreadable status is unknown, never hardened', () {
    expect(evaluateBleSecurity(bleStatus: 404, bleBody: '').verdict, BleSecurityVerdict.unknown);
    expect(evaluateBleSecurity(bleStatus: 200, bleBody: 'not json').verdict, BleSecurityVerdict.unknown);
  });

  test('Missing settings document is a note, not a weakness', () {
    final r = evaluateBleSecurity(bleStatus: 200, bleBody: goodBle, managerStatus: 404, managerBody: '');
    expect(r.verdict, BleSecurityVerdict.hardened);
    expect(r.notes, isNotEmpty);
  });

  test('Repeated failed pairings are reported', () {
    final r = evaluateBleSecurity(
        bleStatus: 200, bleBody: goodBle.replaceFirst('"pair_failed":0', '"pair_failed":4'),
        managerStatus: 200, managerBody: goodMgr);
    expect(r.notes.any((n) => n.contains('4 failed pairing')), isTrue);
  });

  test('The passkey never appears in the report', () {
    final r = evaluateBleSecurity(
        bleStatus: 200, bleBody: goodBle, managerStatus: 200, managerBody: goodMgr.replaceFirst('"sc_only":true', '"sc_only":false'));
    expect([...r.issues, ...r.notes].join(' '), isNot(contains('482913')));
  });

  test('The dashboard checks on connect and a confirmed weakness overrides the checklist', () {
    final src = File('lib/ui/screens/vehicle_dashboard_screen.dart').readAsStringSync();
    expect(src, contains('await _checkBleSecurity();'));
    expect(src, contains("_client.get('/api/ble')"));
    expect(src, contains('!_vehicle.securityHardened || (_bleSecurity[_vehicle.id]?.weak ?? false)'));
    // Bodies are never logged.
    expect(src, isNot(contains('ble.bodyText}')));
    expect(src, isNot(contains('mgrBody}')));
  });
}
