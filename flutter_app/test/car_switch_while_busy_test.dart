// SPDX-License-Identifier: MPL-2.0
//
// While something runs on one car's link, the car on screen must not change.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
// ignore: depend_on_referenced_packages
import 'package:flutter_blue_plus_platform_interface/flutter_blue_plus_platform_interface.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:wican_auto_key/models/vehicle_profile.dart';
import 'package:wican_auto_key/services/storage_service.dart';
import 'package:wican_auto_key/ui/screens/vehicle_dashboard_screen.dart';
import 'package:wican_auto_key/ui/theme/app_theme.dart';

const refused = 'Wait for the command to finish';

/// Bluetooth is on, and connecting never ends.
final class StuckBluetooth extends FlutterBluePlusPlatform {
  @override
  Stream<BmConnectionStateResponse> get onConnectionStateChanged => StreamController<BmConnectionStateResponse>().stream;
  @override
  Stream<BmBluetoothAdapterState> get onAdapterStateChanged => StreamController<BmBluetoothAdapterState>().stream;
  @override
  Stream<BmDetachedFromEngineResponse> get onDetachedFromEngine =>
      StreamController<BmDetachedFromEngineResponse>().stream;
  @override
  Future<BmBluetoothAdapterState> getAdapterState(BmBluetoothAdapterStateRequest request) async =>
      BmBluetoothAdapterState(adapterState: BmAdapterStateEnum.on);
  @override
  Future<bool> connect(BmConnectRequest request) => Completer<bool>().future;
  @override
  Future<bool> disconnect(BmDisconnectRequest request) async => false;
}

void main() {
  /// The dashboard with two cars, stuck connecting to the first one.
  Future<void> pumpBusy(WidgetTester t) async {
    final m = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    m.setMockMethodCallHandler(const MethodChannel('com.llfbandit.app_links/messages'), (_) async => null);
    m.setMockStreamHandler(const EventChannel('com.llfbandit.app_links/events'),
        MockStreamHandler.inline(onListen: (_, _) {}));
    FlutterBluePlusPlatform.instance = StuckBluetooth();
    await t.runAsync(() async {
      SharedPreferences.resetStatic();
      SharedPreferences.setMockInitialValues({});
      rootBundle.clear();
      final cars = VehicleProfile.defaults().take(2).toList();
      cars[0] = cars[0].copyWith(bleDeviceId: 'AA:BB:CC:DD:EE:FF', nickname: 'First car');
      cars[1] = cars[1].copyWith(nickname: 'Second car');
      await StorageService().saveVehicles(cars);
    });
    t.view.physicalSize = const Size(780, 1688);
    t.view.devicePixelRatio = 2;
    addTearDown(t.view.reset);
    await t.pumpWidget(MaterialApp(theme: buildAppTheme(), home: const VehicleDashboardScreen()));
    for (var i = 0; i < 4; i++) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
      await t.pump(const Duration(milliseconds: 400));
    }
    expect(find.text('First car'), findsOneWidget);
    await t.tap(find.byTooltip('Connect BLE'));
    await t.pump(const Duration(milliseconds: 100));
  }

  Future<void> settle(WidgetTester t) async {
    for (var i = 0; i < 4; i++) {
      await t.pump(const Duration(milliseconds: 250));
    }
  }

  /// Leaves nothing pending: the connect attempt times out after 15 s.
  Future<void> finish(WidgetTester t) async {
    await t.pumpWidget(const SizedBox());
    await t.pump(const Duration(minutes: 1));
  }

  testWidgets('a dot tap is refused with a reason', (t) async {
    await pumpBusy(t);
    await t.tap(find.byKey(const ValueKey('vehicle_dot_1')));
    await t.pump(const Duration(milliseconds: 600));
    expect(find.text(refused), findsOneWidget);
    expect(find.text('First car'), findsOneWidget);
    expect(find.text('Second car'), findsNothing);
    await finish(t);
  });

  testWidgets('a swipe is refused with a reason', (t) async {
    await pumpBusy(t);
    final stage = t.getRect(find.byType(PageView));
    await t.dragFrom(Offset(stage.right - 8, stage.center.dy), const Offset(-330, 0));
    await t.pump(const Duration(milliseconds: 600));
    expect(find.text(refused), findsOneWidget);
    expect(find.text('First car'), findsOneWidget);
    expect(t.widget<PageView>(find.byType(PageView)).controller!.page, 0);
    await finish(t);
  });

  testWidgets('removing a car is refused with a reason', (t) async {
    await pumpBusy(t);
    await t.tap(find.text('First car'));
    await settle(t);
    await t.ensureVisible(find.byTooltip('More for Second car'));
    await settle(t);
    await t.tap(find.byTooltip('More for Second car'));
    await settle(t);
    await t.tap(find.textContaining('Remove').last);
    await settle(t);
    await t.tap(find.textContaining('Remove').last);
    await settle(t);
    expect(find.text(refused), findsOneWidget);
    final cars = await t.runAsync(() => StorageService().loadVehicles());
    expect(cars, hasLength(2));
    await finish(t);
  });
}
