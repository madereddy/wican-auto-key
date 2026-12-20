import 'package:flutter_test/flutter_test.dart';
import 'package:wican_auto_key/models/telemetry_models.dart';
import 'package:wican_auto_key/services/trip_tracker.dart';

void main() {
  group('TelemetryParser & Alert Engine', () {
    test('Maps diverse WiCAN AutoPID keys into canonical sensors + preserves custom PIDs', () {
      final parser = TelemetryParser();
      final snap = parser.ingest({
        '0C_Engine_RPM': 2150,
        'Speed': 96.5,
        'CoolantTemp': 91.0,
        'CVT_Fluid_Temp': 40.0,
        'IntakeAirTemp': 32.0,
        'vbatt': '14.2V',
        'STFT_B1': -1.5,
        'LTFT_B1': 2.3,
        'Custom_VVT_Angle': 14.5,
      });

      expect(snap.rpm, 2150);
      expect(snap.speedKmh, 96.5);
      expect(snap.coolantTempC, 91.0);
      expect(snap.oilTempC, isNull); // 2015 Corolla has no oil temp thermistor
      expect(snap.cvtTempC, 40.0);
      expect(snap.inToyotaCvtServiceWindow, isTrue); // 35..45 C
      expect(snap.batteryVoltage, 14.2);
      expect(snap.isEngineRunning, isTrue);
      expect(snap.isMoving, isTrue);
      expect(snap['custom_custom_vvt_angle']?.metricValue, 14.5);

      // Verify Imperial conversion
      expect(
        snap[CanonicalSensor.coolantTempC]!.displayValue(UnitSystem.imperial),
        closeTo(195.8, 0.1),
      );
      expect(
        snap[CanonicalSensor.speedKmh]!.displayValue(UnitSystem.imperial),
        closeTo(60.0, 0.2),
      );
    });

    test('Raises critical alerts for coolant overheat and alternator failure while running', () {
      final parser = TelemetryParser();
      final snap = parser.ingest({
        'RPM': 1800,
        'CoolantTemp': 109.0, // > 107 C critical
        'CVT_Fluid_Temp': 118.0, // > 115 C critical
        'vbatt': 12.2, // low while engine running
        'LTFT_B1': 18.5, // lean drift
      });

      final alerts = snap.evaluateAlerts(UnitSystem.imperial);
      final ids = alerts.map((a) => a.id).toSet();
      expect(ids, containsAll(['coolant_high', 'cvt_high', 'alt_low', 'ltft_drift']));
      expect(
        alerts.firstWhere((a) => a.id == 'coolant_high').severity,
        AlertSeverity.critical,
      );
    });

    test('Tracks rolling history and min/max bounds accurately', () {
      final parser = TelemetryParser();
      for (final val in [80.0, 88.0, 95.0, 90.0]) {
        parser.ingest({'CoolantTemp': val});
      }
      final snap = parser.ingest({'CoolantTemp': 92.0});
      final reading = snap[CanonicalSensor.coolantTempC]!;
      expect(reading.minMetric, 80.0);
      expect(reading.maxMetric, 95.0);
      expect(reading.historyMetric, [80.0, 88.0, 95.0, 90.0, 92.0]);
    });
  });

  group('TripTracker & CSV Export', () {
    test('Integrates distance, tracks peaks, and formats valid CSV', () {
      final parser = TelemetryParser();
      final tracker = TripTracker();
      final t0 = DateTime(2026, 12, 20, 8, 0, 0);

      // Drive 72 km/h for 10 seconds -> 0.2 km
      tracker.record(parser.ingest(
        {'RPM': 2000, 'Speed': 72.0, 'CoolantTemp': 88.0, 'CVT_Fluid_Temp': 70.0, 'vbatt': 14.1},
        timestamp: t0,
      ));
      tracker.record(parser.ingest(
        {'RPM': 2600, 'Speed': 72.0, 'CoolantTemp': 93.0, 'CVT_Fluid_Temp': 76.0, 'vbatt': 13.9},
        timestamp: t0.add(const Duration(seconds: 10)),
      ));

      final sum = tracker.summary;
      expect(sum.duration, const Duration(seconds: 10));
      expect(sum.distanceKm, closeTo(0.2, 0.001));
      expect(sum.maxRpm, 2600);
      expect(sum.peakCoolantC, 93.0);
      expect(sum.peakCvtC, 76.0);
      expect(sum.minBatteryV, 13.9);

      final csv = tracker.exportCsv();
      final lines = csv.trim().split('\n');
      expect(lines.length, 3); // header + 2 rows
      expect(lines.first, contains('coolant_c,oil_c,cvt_c'));
      expect(lines.last, contains('2600,72.0,93.0,,76.0'));
    });
  });
}
