import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wican_auto_key/models/drive_settings.dart';
import 'package:wican_auto_key/models/telemetry_models.dart';
import 'package:wican_auto_key/models/vehicle_profile.dart';
import 'package:wican_auto_key/services/accel_timer.dart';
import 'package:wican_auto_key/services/trip_tracker.dart';
import 'package:wican_auto_key/ui/tabs/drive_cockpit_tab.dart';
import 'package:wican_auto_key/ui/tabs/sensors_matrix_tab.dart';

void main() {
  testWidgets('DriveCockpitTab renders portrait gauges, 0-60 timer, thermal trio, and CVT service badge',
      (tester) async {
    final parser = TelemetryParser();
    final tracker = TripTracker();
    final snap = parser.ingest({
      'RPM': 2450,
      'Speed': 100.0,
      'CoolantTemp': 92.0,
      'CVT_Fluid_Temp': 40.0, // inside Toyota K313 35..45 C service window
      'IntakeAirTemp': 29.0,
      'EngineLoad': 44.0,
      'ThrottlePos': 31.0,
      'LTFT_B1': 1.5,
      'FuelLevel': 68.0,
      'vbatt': 14.2,
    });
    tracker.record(snap);

    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.dark(useMaterial3: true),
        home: Scaffold(
          body: DriveCockpitTab(
            vehicle: VehicleProfile.defaults().first,
            connected: true,
            snapshot: snap,
            tripSummary: tracker.summary,
            accelRun: const AccelRunSnapshot(
              state: AccelTimerState.armedAtStop,
              elapsed: Duration.zero,
              currentSpeedKmh: 0.0,
            ),
            settings: const DriveSettings(),
            isSimulating: false,
            alertsMuted: false,
            onToggleUnits: (_) {},
            onToggleSimulation: () {},
            onToggleMuteAlerts: () {},
            onOpenSettings: () {},
            onConnectPressed: () {},
            onResetTrip: () {},
            onArmOrResetAccel: () {},
            onExportCsv: tracker.exportCsv,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('2015 Toyota Corolla Drive'), findsOneWidget);
    expect(find.text('2450 RPM'), findsOneWidget);
    expect(find.text('Coolant'), findsOneWidget);
    expect(find.text('Oil Temp'), findsOneWidget);
    expect(find.text('N/A'), findsOneWidget);
    expect(find.text('SVC WINDOW'), findsOneWidget);
    expect(find.text('0–60 MPH'), findsOneWidget);
    expect(find.text('ARMED • LAUNCH'), findsOneWidget);
    expect(find.text('14.2 V'), findsOneWidget);
  });

  testWidgets('DriveCockpitTab switches cleanly to 2-column Landscape Dash layout on wide screens',
      (tester) async {
    tester.view.physicalSize = const Size(920, 440);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final parser = TelemetryParser();
    final tracker = TripTracker();
    final snap = parser.ingest({
      'RPM': 3100,
      'Speed': 105.0,
      'CoolantTemp': 91.0,
      'CVT_Fluid_Temp': 78.0,
      'vbatt': 14.1,
    });
    tracker.record(snap);

    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.dark(useMaterial3: true),
        home: Scaffold(
          body: DriveCockpitTab(
            vehicle: VehicleProfile.defaults().first,
            connected: true,
            snapshot: snap,
            tripSummary: tracker.summary,
            accelRun: const AccelRunSnapshot(
              state: AccelTimerState.completed,
              elapsed: Duration(milliseconds: 9420),
              splitTime: Duration(milliseconds: 3550),
              finalTime: Duration(milliseconds: 9420),
              bestTime: Duration(milliseconds: 9420),
              currentSpeedKmh: 105.0,
            ),
            settings: const DriveSettings(),
            isSimulating: false,
            alertsMuted: false,
            onToggleUnits: (_) {},
            onToggleSimulation: () {},
            onToggleMuteAlerts: () {},
            onOpenSettings: () {},
            onConnectPressed: () {},
            onResetTrip: () {},
            onArmOrResetAccel: () {},
            onExportCsv: tracker.exportCsv,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('3100 RPM'), findsOneWidget);
    expect(find.text('9.42 s'), findsOneWidget);
    expect(find.text('TRIP COMPUTER'), findsOneWidget);
  });

  testWidgets('SensorsMatrixTab renders live sensors and filters by search query',
      (tester) async {
    final parser = TelemetryParser();
    final snap = parser.ingest({
      'RPM': 1500,
      'CoolantTemp': 88.0,
      'MAF': 9.4,
      'Custom_Boost': 12.0,
    });

    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.dark(useMaterial3: true),
        home: Scaffold(
          body: SensorsMatrixTab(
            snapshot: snap,
            units: UnitSystem.imperial,
            connected: true,
            isSimulating: false,
            busy: false,
            healthSummary: null,
          onOpenHealth: () {},
            onRunHealthScan: () {},
            onToggleSimulation: () {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('4 active'), findsOneWidget);
    expect(find.text('Coolant Temp'), findsOneWidget);
    expect(find.text('Mass Air Flow'), findsOneWidget);

    await tester.enterText(find.byType(TextField), 'coolant');
    await tester.pump();
    expect(find.text('Coolant Temp'), findsOneWidget);
    expect(find.text('Mass Air Flow'), findsNothing);
  });
}
