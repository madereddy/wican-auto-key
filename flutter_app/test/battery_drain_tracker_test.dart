// SPDX-License-Identifier: MPL-2.0
import 'package:flutter_test/flutter_test.dart';
import 'package:wican_auto_key/services/battery_drain_tracker.dart';

final t0 = DateTime(2026, 12, 1, 18); // parked at 18:00

VoltageSample s(Duration after, double v, [VoltageSource src = VoltageSource.connect]) =>
    VoltageSample(t0.add(after), v, src);

BatteryLog logOf(List<VoltageSample> list) => list.fold(const BatteryLog(), (l, x) => l.add(x));

const h = Duration(hours: 1);

void main() {
  group('log', () {
    test('skips near-duplicates, keeps real changes and charging transitions', () {
      var log = const BatteryLog();
      log = log.add(s(Duration.zero, 14.1, VoltageSource.telemetry));
      log = log.add(s(const Duration(seconds: 2), 14.12, VoltageSource.telemetry)); // duplicate
      log = log.add(s(const Duration(minutes: 1), 12.7, VoltageSource.telemetry)); // engine off: kept
      log = log.add(s(const Duration(minutes: 2), 12.69, VoltageSource.telemetry)); // duplicate
      log = log.add(s(const Duration(minutes: 20), 12.68)); // 15 min later: kept
      expect(log.samples.map((x) => x.volts), [14.1, 12.7, 12.68]);
    });

    test('drops implausible readings, old readings and the excess', () {
      var log = logOf([s(Duration.zero, 0.0), s(h, 25.0)]);
      expect(log.isEmpty, isTrue);
      log = logOf([for (var i = 0; i < BatteryLog.maxSamples + 50; i++) s(h * i, 12.5 + (i % 2) * 0.1)]);
      expect(log.samples.length, BatteryLog.maxSamples);
      final old = logOf([s(Duration.zero, 12.6), s(const Duration(days: 60), 12.5)]);
      expect(old.samples.length, 1);
    });

    test('survives JSON, out-of-order input and junk', () {
      final log = logOf([s(h * 3, 12.5), s(h, 12.6, VoltageSource.walkUp)]);
      expect(log.samples.first.volts, 12.6);
      final back = BatteryLog.fromJson([...log.toJson(), 'junk', {'t': 'x', 'v': 1}]);
      expect(back.samples.map((x) => x.volts), [12.6, 12.5]);
      expect(back.samples.first.source, VoltageSource.walkUp);
      expect(BatteryLog.fromJson(null).isEmpty, isTrue);
    });
  });

  group('report', () {
    test('no readings', () {
      final r = analyzeBattery(const BatteryLog(), t0);
      expect(r.level, BatteryLevel.unknown);
      expect(r.warn, isFalse);
    });

    test('engine running: charging, never a warning', () {
      final r = analyzeBattery(logOf([s(Duration.zero, 11.9), s(h, 14.2)]), t0.add(h));
      expect(r.level, BatteryLevel.charging);
      expect(r.warn, isFalse);
    });

    test('healthy car with a WiCAN awake: slow drain, no warning', () {
      // Driven until 18:00, then parked three days losing ~0.03 V/day.
      final log = logOf([
        s(Duration.zero, 14.1),
        s(h * 0.5, 12.75), // surface charge: left out of the rate
        for (var i = 3; i <= 72; i += 6) s(h * i, 12.62 - 0.03 * i / 24),
      ]);
      final r = analyzeBattery(log, t0.add(h * 72));
      expect(r.level, BatteryLevel.good);
      expect(r.drainPerDay, closeTo(0.03, 0.005));
      expect(r.daysToWicanSleep, greaterThan(BatteryDrain.warnDays));
      expect(r.warn, isFalse);
      expect(r.headline, 'Healthy');
    });

    test('surface charge right after parking does not count as drain', () {
      final log = logOf([
        s(Duration.zero, 14.1),
        s(h * 0.2, 12.9),
        s(h * 0.6, 12.75),
        s(h * 1.2, 12.66),
        s(h * 3, 12.62),
        s(h * 6, 12.62),
        s(h * 10, 12.61),
      ]);
      final r = analyzeBattery(log, t0.add(h * 10));
      expect(r.drainPerDay, isNotNull);
      expect(r.drainPerDay!, lessThan(0.05));
      expect(r.warn, isFalse);
    });

    test('a fast parasitic drain warns before the battery is low', () {
      final log = logOf([
        s(Duration.zero, 14.0),
        for (var i = 3; i <= 27; i += 4) s(h * i, 12.6 - 0.25 * (i - 3) / 24),
      ]);
      final r = analyzeBattery(log, t0.add(h * 27));
      expect(r.level, anyOf(BatteryLevel.good, BatteryLevel.fair));
      expect(r.drainPerDay, closeTo(0.25, 0.01));
      expect(r.warn, isTrue);
      expect(r.headline, 'Draining fast');
      expect(r.detail, contains('faster than normal'));
      expect(r.daysToWicanSleep, lessThan(2));
    });

    test('moderate drain: warns when walk-up will stop within 3 days', () {
      final log = logOf([
        s(Duration.zero, 14.0),
        for (var i = 3; i <= 51; i += 6) s(h * i, 12.42 - 0.08 * (i - 3) / 24),
      ]);
      final r = analyzeBattery(log, t0.add(h * 51));
      expect(r.daysToWicanSleep, lessThan(BatteryDrain.warnDays));
      expect(r.warn, isTrue);
      expect(r.detail, contains('WiCAN sleeps'));
    });

    test('levels by resting voltage', () {
      BatteryReport at(double v) => analyzeBattery(logOf([s(Duration.zero, v)]), t0);
      expect(at(12.6).level, BatteryLevel.good);
      expect(at(12.35).level, BatteryLevel.fair);
      expect(at(12.35).warn, isFalse);
      expect(at(12.25).level, BatteryLevel.low);
      expect(at(12.25).headline, 'Low — drive soon');
      expect(at(12.1).headline, 'Low — walk-up asleep');
      expect(at(12.1).warn, isTrue);
      expect(at(11.8).level, BatteryLevel.critical);
      expect(at(11.8).detail, contains('may not start').or(contains('quarter')));
    });

    test('no drain rate until the car has been parked long enough', () {
      final log = logOf([s(Duration.zero, 14.0), s(h * 3, 12.6), s(h * 4, 12.6)]);
      final r = analyzeBattery(log, t0.add(h * 4));
      expect(r.drainPerDay, isNull);
      expect(r.detail, contains('parked for a few hours'));
    });

    test('the car\'s own WiCAN sleep voltage drives the countdown and the walk-up note', () {
      final log = logOf([
        s(Duration.zero, 14.0),
        for (var i = 3; i <= 51; i += 6) s(h * i, 12.62 - 0.04 * (i - 3) / 24),
      ]);
      final at12 = analyzeBattery(log, t0.add(h * 51));
      final at12_5 = analyzeBattery(log, t0.add(h * 51), t: const BatteryThresholds(wicanSleep: 12.5));
      expect(at12_5.daysToWicanSleep!, lessThan(at12.daysToWicanSleep!));
      expect(at12_5.daysToWicanSleep!, lessThan(BatteryDrain.warnDays));
      expect(at12_5.warn, isTrue);
      expect(at12.warn, isFalse);
      // Left at the 13.1 V default: healthy battery, but walk-up sleeps.
      final at13 = analyzeBattery(log, t0.add(h * 51), t: const BatteryThresholds(wicanSleep: 13.1));
      expect(at13.level, BatteryLevel.good);
      expect(at13.detail, contains('set to sleep below 13.10 V'));
      expect(at13.daysToWicanSleep, 0);
    });

    test('critical text only claims the WiCAN sleeps when it does', () {
      final r = analyzeBattery(logOf([s(Duration.zero, 11.95)]), t0, t: const BatteryThresholds(wicanSleep: 11.9));
      expect(r.level, BatteryLevel.critical);
      expect(r.detail, isNot(contains('asleep')));
    });

    test('a drive resets the parked period', () {
      final log = logOf([
        for (var i = 0; i <= 24; i += 6) s(h * i, 12.6 - 0.3 * i / 24), // fast drain...
        s(h * 26, 14.1), // ...then a drive
        s(h * 30, 12.65),
      ]);
      final r = analyzeBattery(log, t0.add(h * 30));
      expect(r.resting!.volts, 12.65);
      expect(r.drainPerDay, isNull);
      expect(r.warn, isFalse);
    });
  });
}

extension on Matcher {
  Matcher or(Matcher other) => anyOf(this, other);
}
