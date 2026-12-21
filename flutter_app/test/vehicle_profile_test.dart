// SPDX-License-Identifier: MPL-2.0
import 'package:flutter_test/flutter_test.dart';
import 'package:wican_auto_key/models/vehicle_profile.dart';

void main() {
  group('VehicleProfile, Template Catalog & ProximityConfig Serialization', () {
    test('Starter defaults include Sedan, SUV, and Truck with safe defaults', () {
      final defaults = VehicleProfile.defaults();
      expect(defaults.length, 3);
      expect(defaults.map((v) => v.bodyStyle).toSet(), {
        VehicleBodyStyle.sedan,
        VehicleBodyStyle.suv,
        VehicleBodyStyle.truck,
      });

      final first = defaults.first;
      expect(first.proximity.enabled, isFalse);
      expect(first.proximity.unlockRssiDbm, -62);
      expect(first.proximity.awayCooldownSeconds, 90);
      expect(first.proximity.requiredConfirmSamples, 3);
      expect(first.proximity.enableVoltageInterlock, isTrue);
      expect(first.proximity.unlockScriptName, 'veh_unlock_safe');
      expect(first.securityHardened, isFalse);
    });

    test('Template catalog includes diverse 2015 & 2025 Toyota and Honda presets', () {
      final ids = VehicleProfile.templateCatalog.map((t) => t.templateId).toSet();
      expect(VehicleProfile.templateCatalog.length, 12);
      expect(ids, containsAll([
        'toyota_camry_2015',
        'toyota_corolla_2015',
        'toyota_rav4_2015',
        'honda_civic_2015',
        'honda_accord_2015',
        'honda_civic_2025',
        'honda_accord_2025',
        'honda_crv_2025',
        'honda_pilot_2025',
        'toyota_camry_2025',
        'toyota_rav4_2025',
        'toyota_tacoma_2025',
      ]));
    });

    test('JSON roundtrip preserves all safety settings, paint color, and BLE assignment', () {
      final original = VehicleProfile(
        id: 'sedan_custom',
        name: '2015 Toyota Camry',
        subtitle: 'Toyota Main Body 0x750',
        bodyStyle: VehicleBodyStyle.sedan,
        paintColor: VehiclePaintColor.blueprintBlue,
        trunkLabel: 'Trunk',
        supportsFactoryOilTemp: false,
        bleDeviceId: 'AA:BB:CC:DD:EE:FF',
        bleDeviceName: 'WiC_Primary',
        securityHardened: true,
        proximity: const ProximityConfig(
          enabled: true,
          unlockRssiDbm: -60,
          stage1WelcomeLights: true,
          welcomeLightsRssiDbm: -72,
          awayRssiDbm: -88,
          awayCooldownSeconds: 120,
          requiredConfirmSamples: 4,
          enableVoltageInterlock: true,
          runningVoltageCutoff: 13.5,
          requireTapConfirmation: true,
          unlockScriptName: 'veh_unlock_safe',
          welcomeLightsScriptName: 'veh_lights',
        ),
      );

      final restored = VehicleProfile.fromJson(original.toJson());
      expect(restored.id, original.id);
      expect(restored.name, original.name);
      expect(restored.paintColor, VehiclePaintColor.blueprintBlue);
      expect(restored.supportsFactoryOilTemp, isFalse);
      expect(restored.bleDeviceId, 'AA:BB:CC:DD:EE:FF');
      expect(restored.bleDeviceName, 'WiC_Primary');
      expect(restored.securityHardened, isTrue);
      expect(restored.proximity.enabled, isTrue);
      expect(restored.proximity.unlockRssiDbm, -60);
      expect(restored.proximity.awayCooldownSeconds, 120);
      expect(restored.proximity.requireTapConfirmation, isTrue);
    });

    test('copyWith(clearBleDevice: true) cleanly removes paired BLE adapter', () {
      final paired = VehicleProfile.defaults().first.copyWith(
            bleDeviceId: '11:22:33:44:55:66',
            bleDeviceName: 'WiCAN-PRO',
          );
      expect(paired.bleDeviceId, isNotNull);

      final unpaired = paired.copyWith(clearBleDevice: true);
      expect(unpaired.bleDeviceId, isNull);
      expect(unpaired.bleDeviceName, isNull);
    });

    test('quickActions strictly follow the standardized veh_* Berry contract', () {
      final actions = VehicleProfile.defaults().first.quickActions;
      expect(actions.map((a) => a.scriptName).toList(), [
        'veh_lock',
        'veh_unlock',
        'veh_trunk',
        'veh_lights',
      ]);
      final trunk = actions.firstWhere((a) => a.id == 'trunk');
      expect(trunk.requireLongPress, isTrue);
    });
  });

  test('WiCAN sleep voltage: default, saved, clamped', () {
    final v = VehicleProfile.defaults().first;
    expect(v.wicanSleepVolts, VehicleProfile.defaultWicanSleepVolts);
    final changed = v.copyWith(wicanSleepVolts: 12.4);
    expect(VehicleProfile.fromJson(changed.toJson()).wicanSleepVolts, 12.4);
    expect(v.copyWith(wicanSleepVolts: 9.0).wicanSleepVolts, VehicleProfile.minWicanSleepVolts);
    expect(v.copyWith(wicanSleepVolts: 20).wicanSleepVolts, VehicleProfile.maxWicanSleepVolts);
    final old = Map<String, dynamic>.from(v.toJson())..remove('wicanSleepVolts');
    expect(VehicleProfile.fromJson(old).wicanSleepVolts, VehicleProfile.defaultWicanSleepVolts);
    // Pairing a different WiCAN keeps the setting.
    expect(changed.copyWith(bleDeviceId: 'NEW').wicanSleepVolts, 12.4);
  });
}

