// SPDX-License-Identifier: MPL-2.0
//
// The Android walk-up guard skips scripts the app did not list in
// `proximity.guardScripts` (placeholder / unsupported, or settings from an
// older build): no BLE link, nothing reported as sent.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:wican_auto_key/models/vehicle_profile.dart';
import 'package:wican_auto_key/services/proximity_foreground_service.dart';

VehicleProfile _car(Set<String>? scripts) => VehicleProfile(
      id: 'v',
      name: 'Pilot',
      subtitle: '',
      bodyStyle: VehicleBodyStyle.suv,
      trunkLabel: 'Tailgate',
      bleDeviceId: 'AA:BB',
      proximity: ProximityConfig(enabled: true, guardScripts: scripts),
    );

void main() {
  test('pressed Panic on a car without it: notification points at Emergency SOS', () {
    final n = guardSkipNotice(_car({'veh_unlock_safe'}), 'veh_panic', pressed: true);
    expect(n.notify, isTrue);
    expect(n.title, 'Panic is not available on Pilot');
    expect(n.text, contains('Emergency SOS'));
    expect(n.text, contains('Nothing was sent'));
  });

  test('walk-away relock that cannot run warns the car may still be unlocked', () {
    final n = guardSkipNotice(_car({'veh_unlock_safe'}), 'veh_lock', isRelock: true);
    expect(n.notify, isTrue);
    expect(n.title, 'Pilot may still be UNLOCKED');
  });

  test('automatic actions are skipped quietly (status only)', () {
    final n = guardSkipNotice(_car({'veh_unlock_safe'}), 'veh_lights');
    expect(n.notify, isFalse);
    expect(n.status, contains('nothing sent'));
  });

  test('settings from an older build: ask to open the app, never run', () {
    final car = _car(null);
    expect(car.proximity.guardMayRun('veh_unlock_safe'), isFalse);
    final n = guardSkipNotice(car, 'veh_unlock_safe');
    expect(n.notify, isTrue);
    expect(n.title, 'Open WiCAN Auto-Key once');
  });

  test('the guard checks guardMayRun before it opens a link', () {
    // Source check: the skip must come before the script is queued (and so
    // before WicanBleHttpClient.connect), not after the run.
    final src = File('lib/services/proximity_foreground_service.dart').readAsStringSync();
    final enqueue = src.indexOf('void _enqueueScript(');
    final check = src.indexOf('guardMayRun(scriptName)', enqueue);
    final queued = src.indexOf('_scriptsInFlight += 1', enqueue);
    expect(enqueue, greaterThan(0));
    expect(check, allOf(greaterThan(enqueue), lessThan(queued)));
    // Every guard run goes through _enqueueScript.
    expect(RegExp(r'_executeScriptImmediate\(').allMatches(src).length, 2); // def + one call
  });
}
