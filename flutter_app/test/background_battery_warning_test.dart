// SPDX-License-Identifier: MPL-2.0
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:wican_auto_key/models/vehicle_profile.dart';
import 'package:wican_auto_key/services/background_battery_warning.dart';
import 'package:wican_auto_key/services/battery_drain_tracker.dart';
import 'package:wican_auto_key/services/proximity_foreground_service.dart';

final t0 = DateTime(2026, 12, 1, 18); // parked at 18:00
const h = Duration(hours: 1);

VehicleProfile car({String id = 'pilot', double sleep = VehicleProfile.defaultWicanSleepVolts}) => VehicleProfile(
      id: id,
      name: 'Pilot',
      subtitle: '',
      bodyStyle: VehicleBodyStyle.suv,
      trunkLabel: 'Tailgate',
      bleDeviceId: 'AA:BB',
      berryPack: 'p',
      wicanSleepVolts: sleep,
      proximity: const ProximityConfig(enabled: true),
    );

BatteryLog logOf(List<(Duration, double)> r) => r.fold(
    const BatteryLog(), (l, x) => l.add(VoltageSample(t0.add(x.$1), x.$2, VoltageSource.walkUp)));

BatteryReport report(List<(Duration, double)> r, {double sleep = 12.2}) {
  final log = logOf(r);
  return analyzeBattery(log, log.samples.last.at, t: BatteryThresholds(wicanSleep: sleep));
}

void main() {
  group('decideBackgroundBatteryWarning', () {
    test('a healthy battery posts nothing and forgets an old warning', () {
      final r = report([(Duration.zero, 14.1), (h * 12, 12.6)]);
      final d = decideBackgroundBatteryWarning(car(), r, BatteryWarnMemo(2, t0), t0.add(h * 12));
      expect(d.notice, isNull);
      expect(d.memo, isNull, reason: 'recovered: the next fall must warn at once');
    });

    test('a low resting reading warns with the car, headline, voltage and advice', () {
      final r = report([(Duration.zero, 14.1), (h * 14, 12.25)]);
      expect(r.level, BatteryLevel.low);
      final now = t0.add(h * 14);
      final d = decideBackgroundBatteryWarning(car(), r, null, now);
      expect(d.notice!.title, 'Pilot 12V battery: Low — drive soon (12.25 V)');
      expect(d.notice!.text, contains('Drive the car'));
      expect(d.memo!.severity, 2);
      expect(d.memo!.at, now);
    });

    test('the same warning is not repeated within 20 h, then is', () {
      final r = report([(Duration.zero, 14.1), (h * 14, 12.25)]);
      final last = BatteryWarnMemo(2, t0.add(h * 14));
      final soon = decideBackgroundBatteryWarning(car(), r, last, t0.add(h * 30));
      expect(soon.notice, isNull);
      expect(soon.memo, same(last));
      final later = decideBackgroundBatteryWarning(car(), r, last, t0.add(h * 34));
      expect(later.notice, isNotNull);
    });

    test('a worse level warns at once', () {
      final r = report([(Duration.zero, 14.1), (h * 20, 11.9)]);
      expect(r.level, BatteryLevel.critical);
      final d = decideBackgroundBatteryWarning(car(), r, BatteryWarnMemo(2, t0.add(h * 19)), t0.add(h * 20));
      expect(d.notice!.title, contains('may not start'));
      expect(d.memo!.severity, 3);
    });

    test('a fast drain warns even while the level is still fair', () {
      // Parked readings after the 2 h settle, falling 0.2 V/day.
      final r = report([
        (Duration.zero, 14.1),
        (h * 3, 12.44),
        (h * 9, 12.39),
        (h * 15, 12.34),
      ]);
      expect(r.drainPerDay, greaterThan(BatteryDrain.abnormalPerDay));
      expect(batteryWarnSeverity(r), 1);
      final d = decideBackgroundBatteryWarning(car(), r, null, t0.add(h * 15));
      expect(d.notice, isNotNull);
    });

    test('charging says nothing about rest: no notice, the memo stays', () {
      final r = report([(Duration.zero, 12.25), (h, 14.2)]);
      expect(r.level, BatteryLevel.charging);
      final last = BatteryWarnMemo(2, t0);
      final d = decideBackgroundBatteryWarning(car(), r, last, t0.add(h));
      expect(d.notice, isNull);
      expect(d.memo, same(last));
    });

    test('uses the car\'s own WiCAN sleep voltage (via analyzeBattery thresholds)', () {
      // 12.35 V at rest: fair, not a warning. With the WiCAN set to sleep at
      // 12.4 V it is already asleep, which analyzeBattery calls out, but the
      // level itself (fair) still decides the notification.
      final r = report([(Duration.zero, 14.1), (h * 14, 12.35)], sleep: 12.4);
      expect(r.detail, contains('12.40 V'));
      expect(decideBackgroundBatteryWarning(car(sleep: 12.4), r, null, t0.add(h * 14)).notice, isNull);
    });
  });

  group('guard data', () {
    test('the guard log adds only this car\'s buffered readings to the stored log', () {
      final stored = logOf([(Duration.zero, 14.1), (h * 3, 12.5)]);
      var raw = appendBufferedBatteryReading(null, 'pilot', t0.add(h * 12), 12.28);
      raw = appendBufferedBatteryReading(raw, 'corolla', t0.add(h * 12), 11.5);
      final log = guardBatteryLog(stored, 'pilot', parseBufferedBatteryReadings(raw), t0.add(h * 12));
      expect(log.samples.map((s) => s.volts), [14.1, 12.5, 12.28]);
      expect(analyzeBattery(log, t0.add(h * 12)).level, BatteryLevel.low);
    });

    test('warning memos survive JSON and junk', () {
      final m = {'pilot': BatteryWarnMemo(3, t0), 'corolla': BatteryWarnMemo(1, t0.add(h))};
      final back = parseBatteryWarnMemos(encodeBatteryWarnMemos(m));
      expect(back.keys, unorderedEquals(['pilot', 'corolla']));
      expect(back['pilot']!.severity, 3);
      expect(back['corolla']!.at, t0.add(h));
      expect(parseBatteryWarnMemos('nope'), isEmpty);
      expect(parseBatteryWarnMemos('{"x": 1, "y": {"s": "2", "t": "z"}}'), isEmpty);
      expect(parseBatteryWarnMemos(null), isEmpty);
    });

    test('notification ids are stable, per car, and clear of the guard\'s own', () {
      expect(batteryNotificationId('pilot'), batteryNotificationId('pilot'));
      expect(batteryNotificationId('pilot'), isNot(batteryNotificationId('corolla')));
      for (final id in ['pilot', 'corolla', '', 'x' * 200]) {
        expect(batteryNotificationId(id), inInclusiveRange(20000, 29999));
      }
    });
  });

  group('guard source', () {
    final src = File('lib/services/proximity_foreground_service.dart').readAsStringSync();

    test('warns from the reading the voltage interlock already took, without waiting', () {
      final buffered = src.indexOf('appendBufferedBatteryReading(raw, vehicle.id');
      final warn = src.indexOf('unawaited(_warnIfBatteryLow(vehicle))');
      final run = src.indexOf('client.runBerryScript(scriptName)');
      expect(buffered, greaterThan(0));
      expect(warn, greaterThan(buffered));
      expect(warn, lessThan(run), reason: 'it must not wait for the script');
    });

    test('adds no Bluetooth traffic and uses the car\'s sleep voltage', () {
      final start = src.indexOf('Future<void> _checkBatteryAndWarn(');
      final body = src.substring(start, src.indexOf('Future<void> _executeScriptImmediate(', start));
      expect(body, isNot(contains('client')));
      expect(body, isNot(contains('readBatteryVoltage')));
      expect(body, contains('BatteryThresholds(wicanSleep: vehicle.wicanSleepVolts)'));
      expect(body, contains('loadBatteryLog(vehicle.id, fresh: true)'));
      expect(body, contains('WicanAlerts.showBatteryWarning('));
    });
  });
}
