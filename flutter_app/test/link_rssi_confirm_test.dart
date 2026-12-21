import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:wican_auto_key/services/link_rssi_confirm.dart';

void main() {
  group('confirmDoorstepOnLink', () {
    test('Confirms when the link average meets the doorstep threshold', () {
      final c = confirmDoorstepOnLink([-58, -60, -61], -62);
      expect(c.confirmed, isTrue);
      expect(c.averageDbm, -60);
    });

    test('Holds the unlock when the real car is far (spoofed or reflected advert)', () {
      final c = confirmDoorstepOnLink([-80, -78, -82], -62);
      expect(c.confirmed, isFalse);
      expect(c.averageDbm, -80);
    });

    test('Fails closed with too few usable readings', () {
      expect(confirmDoorstepOnLink([null, null, -50], -62).confirmed, isFalse);
      expect(confirmDoorstepOnLink([], -62).confirmed, isFalse);
      // 127 = "unavailable" on Android, 0 is not a real reading.
      expect(confirmDoorstepOnLink([127, 0, -50], -62).confirmed, isFalse);
    });

    test('Ignores one failed read', () {
      expect(confirmDoorstepOnLink([-55, null, -57], -62).confirmed, isTrue);
    });

    test('Exactly at the threshold confirms (same rule as the engine)', () {
      expect(confirmDoorstepOnLink([-62, -62, -62], -62).confirmed, isTrue);
    });
  });

  test('The Android guard confirms on the link before a hands-free unlock', () {
    final src = File('lib/services/proximity_foreground_service.dart').readAsStringSync();
    final unlockCase = RegExp(r'case RouterActionKind\.unlock:[\s\S]*?break;').firstMatch(src)!.group(0)!;
    expect(unlockCase, contains('confirmLinkProximity: true'));
    // The check runs right after connect, before the voltage read and the run.
    final connect = src.indexOf('await client.connect(device);');
    final confirm = src.indexOf('confirmDoorstepOnLink(readings');
    final run = src.indexOf('client.runBerryScript(scriptName)');
    expect(connect, greaterThan(0));
    expect(confirm, greaterThan(connect));
    expect(run, greaterThan(confirm));
  });
}
