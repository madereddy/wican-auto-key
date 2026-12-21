// SPDX-License-Identifier: MPL-2.0
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:wican_auto_key/services/battery_drain_tracker.dart';
import 'package:wican_auto_key/services/proximity_foreground_service.dart';
import 'package:wican_auto_key/services/storage_service.dart';
import 'package:wican_auto_key/ui/sheets/battery_health_sheet.dart';
import 'package:wican_auto_key/ui/theme/app_theme.dart';

final now = DateTime(2026, 12, 4, 18);
const h = Duration(hours: 1);

BatteryLog drainingLog() => [
      VoltageSample(now.subtract(h * 27), 14.0, VoltageSource.telemetry),
      for (var i = 3; i <= 27; i += 4)
        VoltageSample(now.subtract(h * 27).add(h * i), 12.6 - 0.25 * (i - 3) / 24, VoltageSource.walkUp),
    ].fold(const BatteryLog(), (l, s) => l.add(s, now: now));

void main() {
  group('walk-up guard buffer', () {
    test('append + parse round trip, capped, junk skipped', () {
      String? raw;
      for (var i = 0; i < kMaxBufferedBatteryReadings + 5; i++) {
        raw = appendBufferedBatteryReading(raw, i.isEven ? 'corolla' : 'pilot', now.add(h * i), 12.5);
      }
      final parsed = parseBufferedBatteryReadings(raw);
      expect(parsed.length, kMaxBufferedBatteryReadings);
      expect(parsed.last.sample.at, now.add(h * (kMaxBufferedBatteryReadings + 4)));
      expect(parsed.every((r) => r.sample.source == VoltageSource.walkUp), isTrue);

      expect(parseBufferedBatteryReadings('not json'), isEmpty);
      expect(parseBufferedBatteryReadings(null), isEmpty);
      expect(parseBufferedBatteryReadings('[{"t":"2026-01-01T00:00:00Z","v":12.5},{"id":"x","t":"bad","v":1}]'),
          isEmpty);
      expect(parseBufferedBatteryReadings(appendBufferedBatteryReading('garbage', 'c', now, 12.4)).single.vehicleId,
          'c');
    });
  });

  test('storage keeps one log per car', () async {
    SharedPreferences.setMockInitialValues({});
    final storage = StorageService();
    await storage.saveBatteryLog('corolla', drainingLog());
    expect((await storage.loadBatteryLog('corolla')).samples.length, drainingLog().samples.length);
    expect((await storage.loadBatteryLog('pilot')).isEmpty, isTrue);
    await storage.clearBatteryLog('corolla');
    expect((await storage.loadBatteryLog('corolla')).isEmpty, isTrue);
  });

  Future<void> pump(WidgetTester tester, BatteryLog log, {Future<void> Function()? onClear}) async {
    await tester.pumpWidget(MaterialApp(
      theme: buildAppTheme(),
      home: Scaffold(
        body: BatteryHealthSheet(vehicleName: 'Corolla', log: log, onClear: onClear ?? () async {}, now: now),
      ),
    ));
  }

  testWidgets('sheet: draining battery shows the warning, rate and chart', (tester) async {
    await pump(tester, drainingLog());
    expect(find.byKey(const Key('battery_headline')), findsOneWidget);
    expect(find.text('Draining fast'), findsOneWidget);
    expect(find.textContaining('0.25 V/day'), findsWidgets);
    expect(find.textContaining('faster than normal'), findsOneWidget);
    await tester.scrollUntilVisible(find.byKey(const Key('battery_chart')), 200,
        scrollable: find.byType(Scrollable).first);
    expect(find.byKey(const Key('battery_chart')), findsOneWidget);
  });

  testWidgets('sheet: empty log', (tester) async {
    await pump(tester, const BatteryLog());
    expect(find.text('No reading yet'), findsOneWidget);
    expect(find.text('Not enough readings yet'), findsOneWidget);
  });

  testWidgets('sheet: clear history calls back', (tester) async {
    var cleared = false;
    await pump(tester, drainingLog(), onClear: () async => cleared = true);
    await tester.scrollUntilVisible(find.textContaining('Clear history'), 200, scrollable: find.byType(Scrollable).first);
    await tester.tap(find.textContaining('Clear history'));
    await tester.pump();
    expect(cleared, isTrue);
  });
}
