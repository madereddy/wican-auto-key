import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wican_auto_key/models/vehicle_profile.dart';
import 'package:wican_auto_key/services/ios_proximity_bridge.dart';
import 'package:wican_auto_key/services/proximity_coordinator.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('ProximityCoordinator Cross-Platform Routing', () {
    const channel = MethodChannel(IosProximityBridge.methodChannelName);
    final iosCalls = <MethodCall>[];

    setUp(() {
      iosCalls.clear();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (MethodCall call) async {
        iosCalls.add(call);
        if (call.method == 'configureProximity') return true;
        if (call.method == 'stopProximity') return true;
        if (call.method == 'forceArmForTesting') return true;
        if (call.method == 'noteLockCommand') return true;
        if (call.method == 'getStatus') {
          return <String, dynamic>{'platform': 'ios', 'armedAway': true};
        }
        return null;
      });
    });

    tearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
    });

    test('iOS coordinator invokes native MethodChannel configure, forceArm, and stop', () async {
      final coordinator = ProximityCoordinator(
        isIosOverride: true,
        isAndroidOverride: false,
      );

      final vehicle = VehicleProfile.defaults().first.copyWith(
        bleDeviceId: '12345678-1234-1234-1234-1234567890AB',
        proximity: const ProximityConfig(enabled: true, unlockRssiDbm: -61),
      );

      final started = await coordinator.startOrUpdate(vehicle);
      expect(started, isTrue);
      expect(iosCalls.last.method, 'configureProximity');
      expect((iosCalls.last.arguments as Map)['vehicleJson'], contains('-61'));

      await coordinator.forceArmForTesting();
      expect(iosCalls.last.method, 'forceArmForTesting');

      await coordinator.notifyLockCommanded(locked: false);
      expect(iosCalls.last.method, 'noteLockCommand');
      expect((iosCalls.last.arguments as Map)['locked'], isFalse);

      // Disabling proximity pushes `enabled: false` to native iOS so the
      // disable is persisted (survives relaunch / state restoration).
      final stopped = await coordinator.startOrUpdate(
        vehicle.copyWith(proximity: const ProximityConfig(enabled: false)),
      );
      expect(stopped, isFalse);
      expect(iosCalls.last.method, 'configureProximity');
      final disabledJson = (iosCalls.last.arguments as Map)['vehicleJson'] as String;
      expect(disabledJson, contains('"enabled":false'));

      // Unassigning the WiCAN entirely stops native monitoring.
      final unassigned = await coordinator.startOrUpdate(
        vehicle.copyWith(clearBleDevice: true),
      );
      expect(unassigned, isFalse);
      expect(iosCalls.last.method, 'stopProximity');
    });

    test('Android coordinator routes cleanly to Android foreground service hooks without touching iOS', () async {
      var androidStarted = false;
      var androidStopped = false;
      var androidForced = false;
      final lockReports = <bool>[];

      final coordinator = ProximityCoordinator(
        isIosOverride: false,
        isAndroidOverride: true,
        androidStartOrUpdate: (_) async {
          androidStarted = true;
          return true;
        },
        androidStop: () async {
          androidStopped = true;
        },
        androidForceArm: () {
          androidForced = true;
        },
        androidLockCommanded: ({required bool locked}) async {
          lockReports.add(locked);
        },
      );

      final vehicle = VehicleProfile.defaults().first.copyWith(
        bleDeviceId: 'AA:BB:CC:DD:EE:FF',
        proximity: const ProximityConfig(enabled: true),
      );

      expect(await coordinator.startOrUpdate(vehicle), isTrue);
      expect(androidStarted, isTrue);
      expect(iosCalls, isEmpty);

      await coordinator.forceArmForTesting();
      expect(androidForced, isTrue);

      await coordinator.notifyLockCommanded(locked: false);
      await coordinator.notifyLockCommanded(locked: true);
      expect(lockReports, [false, true]);
      expect(iosCalls, isEmpty);

      await coordinator.stop();
      expect(androidStopped, isTrue);
    });
  });
}
