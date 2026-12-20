import 'package:flutter_test/flutter_test.dart';
import 'package:wican_auto_key/models/drive_settings.dart';
import 'package:wican_auto_key/models/telemetry_models.dart';
import 'package:wican_auto_key/services/alert_notifier.dart';
import 'package:wican_auto_key/services/engine_mode_detector.dart';
import 'package:wican_auto_key/services/screen_wakelock_service.dart';

void main() {
  group('EngineModeDetector (Auto-Switch to Drive on Start)', () {
    test('Enters Drive mode after 2 consecutive running readings and exits after 10s shutdown', () {
      final parser = TelemetryParser();
      final detector = EngineModeDetector(
        shutdownHoldDuration: const Duration(seconds: 10),
        requiredStartSamples: 2,
      );
      final t0 = DateTime(2026, 12, 20, 9, 0, 0);

      // Parked initially
      expect(
        detector.evaluate(parser.ingest({'RPM': 0, 'vbatt': 12.6}, timestamp: t0)),
        EngineModeTransition.none,
      );

      // First running hit -> not yet
      expect(
        detector.evaluate(parser.ingest({'RPM': 850, 'vbatt': 14.2}, timestamp: t0.add(const Duration(seconds: 2)))),
        EngineModeTransition.none,
      );

      // Second consecutive running hit -> enterDriveMode!
      expect(
        detector.evaluate(parser.ingest({'RPM': 900, 'vbatt': 14.2}, timestamp: t0.add(const Duration(seconds: 4)))),
        EngineModeTransition.enterDriveMode,
      );
      expect(detector.inDriveMode, isTrue);

      // Brief stop (5s < 10s hold) -> stays in Drive mode
      expect(
        detector.evaluate(parser.ingest({'RPM': 0, 'vbatt': 12.6}, timestamp: t0.add(const Duration(seconds: 10)))),
        EngineModeTransition.none,
      );
      expect(
        detector.evaluate(parser.ingest({'RPM': 0, 'vbatt': 12.6}, timestamp: t0.add(const Duration(seconds: 15)))),
        EngineModeTransition.none,
      );

      // Full 10s elapsed at 0 RPM -> exitDriveMode
      expect(
        detector.evaluate(parser.ingest({'RPM': 0, 'vbatt': 12.5}, timestamp: t0.add(const Duration(seconds: 21)))),
        EngineModeTransition.exitDriveMode,
      );
      expect(detector.inDriveMode, isFalse);
    });
  });

  group('ThermalAlertNotifier (Custom Ceilings, Chimes, Haptics & Cooldown)', () {
    test('Fires chime and haptic once per 30s cooldown and respects mute', () async {
      var now = DateTime(2026, 12, 20, 14, 0, 0);
      var chimes = 0;
      var haptics = 0;
      var lastCritical = false;

      final notifier = ThermalAlertNotifier(
        cooldown: const Duration(seconds: 30),
        clock: () => now,
        playChime: () async => chimes++,
        triggerHaptic: (crit) async {
          haptics++;
          lastCritical = crit;
        },
      );

      const customSettings = DriveSettings(
        coolantCautionC: 96.0,
        coolantCriticalC: 102.0,
        enableAlertChime: true,
        enableAlertHaptics: true,
      );

      final parser = TelemetryParser();
      final hotSnap = parser.ingest({'CoolantTemp': 103.0}, timestamp: now);
      final alerts = hotSnap.evaluateAlerts(UnitSystem.imperial, settings: customSettings);
      expect(alerts.length, 1);
      expect(alerts.first.severity, AlertSeverity.critical);

      // First breach fires both chime and critical haptic
      final fired1 = await notifier.processAlerts(alerts, customSettings);
      expect(fired1.length, 1);
      expect(chimes, 1);
      expect(haptics, 1);
      expect(lastCritical, isTrue);

      // 10 seconds later -> suppressed by 30s cooldown
      now = now.add(const Duration(seconds: 10));
      final fired2 = await notifier.processAlerts(alerts, customSettings);
      expect(fired2, isEmpty);
      expect(chimes, 1);

      // 35 seconds later while muted -> suppressed
      now = now.add(const Duration(seconds: 35));
      notifier.setMuted(true);
      expect(await notifier.processAlerts(alerts, customSettings), isEmpty);
      expect(chimes, 1);

      // Unmuted -> fires again
      notifier.setMuted(false);
      final fired3 = await notifier.processAlerts(alerts, customSettings);
      expect(fired3.length, 1);
      expect(chimes, 2);
    });
  });

  group('DriveSettings & ScreenWakelockService', () {
    test('DriveSettings JSON roundtrip preserves thresholds and customized 5 quick controls', () {
      const original = DriveSettings(
        units: UnitSystem.metric,
        keepScreenAwakeInDrive: false,
        autoSwitchToDriveOnStart: true,
        enableAlertChime: false,
        coolantCautionC: 98.0,
        coolantCriticalC: 104.0,
        cvtCautionC: 100.0,
        cvtCriticalC: 110.0,
        quickControlIds: ['lock', 'unlock', 'trunk', 'lights', 'panic'],
      );

      final restored = DriveSettings.fromJson(original.toJson());
      expect(restored.units, UnitSystem.metric);
      expect(restored.keepScreenAwakeInDrive, isFalse);
      expect(restored.enableAlertChime, isFalse);
      expect(restored.coolantCriticalC, 104.0);
      expect(restored.cvtCriticalC, 110.0);
      expect(restored.quickControlIds, ['lock', 'unlock', 'trunk', 'lights', 'panic']);
    });

    test('ScreenWakelockService deduplicates toggle calls cleanly', () async {
      final calls = <bool>[];
      final wl = ScreenWakelockService(overrideToggle: (v) async => calls.add(v));

      await wl.setEnabled(true);
      await wl.setEnabled(true); // deduplicated
      await wl.setEnabled(false);

      expect(calls, [true, false]);
      expect(wl.isEnabled, isFalse);
    });
  });
}
