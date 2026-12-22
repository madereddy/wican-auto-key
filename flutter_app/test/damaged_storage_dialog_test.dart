// SPDX-License-Identifier: MPL-2.0
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:wican_auto_key/ui/screens/vehicle_dashboard_screen.dart';
import 'package:wican_auto_key/ui/theme/app_theme.dart';

void main() {
  Future<void> open(WidgetTester t, Map<String, Object> stored) async {
    final m = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    m.setMockMethodCallHandler(const MethodChannel('com.llfbandit.app_links/messages'), (_) async => null);
    m.setMockStreamHandler(const EventChannel('com.llfbandit.app_links/events'),
        MockStreamHandler.inline(onListen: (_, _) {}));
    SharedPreferences.resetStatic();
    SharedPreferences.setMockInitialValues(stored);
    rootBundle.clear();
    t.view.physicalSize = const Size(780, 1688);
    t.view.devicePixelRatio = 2;
    addTearDown(t.view.reset);
    await t.pumpWidget(MaterialApp(theme: buildAppTheme(), home: const VehicleDashboardScreen()));
    for (var i = 0; i < 4; i++) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
      await t.pump(const Duration(milliseconds: 400));
    }
  }

  testWidgets('damaged cars: says so and points at the backup', (t) async {
    await open(t, {'wican_vehicles_v1': '{bad'});
    expect(find.text('Some cars could not be read'), findsOneWidget);
    expect(find.textContaining('restore a backup in Setup → Backup & Restore'), findsOneWidget);
  });

  testWidgets('unreadable storage: says changes are not saved', (t) async {
    await open(t, {'wican_vehicles_v1': 7});
    expect(find.text('Saved cars could not be opened'), findsOneWidget);
  });

  testWidgets('damaged settings do not hide the saved cars', (t) async {
    await open(t, {
      'wican_vehicles_v1': '[{"id":"mine","name":"My only car"}]',
      'wican_selected_vehicle_idx_v1': 'x',
      'wican_auto_disconnect_v1': 'x',
      'wican_drive_settings_v1': 3,
      'wican_battery_log_v1_mine': 4,
    });
    expect(find.text('My only car'), findsWidgets);
    expect(find.byType(AlertDialog), findsNothing);
  });
}
