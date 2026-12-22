import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:wican_auto_key/models/vehicle_profile.dart';
import 'package:wican_auto_key/services/storage_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Damaged or unreadable cars are never replaced silently', () {
    const key = 'wican_vehicles_v1';
    const damagedKey = 'wican_vehicles_damaged_v1';

    Future<SharedPreferences> start(Map<String, Object> values) {
      SharedPreferences.resetStatic();
      SharedPreferences.setMockInitialValues(values);
      return SharedPreferences.getInstance();
    }

    String threeCarsSecondBad() {
      final cars = [for (final v in VehicleProfile.defaults().take(3)) v.toJson()];
      cars[1]['name'] = 5;
      return jsonEncode(cars);
    }

    test('one bad car of three: the others load, the original text is kept', () async {
      final raw = threeCarsSecondBad();
      final prefs = await start({key: raw});
      final load = await StorageService().loadVehiclesChecked();
      final ids = [for (final v in VehicleProfile.defaults()) v.id];
      expect([for (final v in load.vehicles) v.id], [ids[0], ids[2]]);
      expect(load.damaged, 1);
      expect(load.storageFailed, isFalse);
      expect(prefs.getString(damagedKey), raw);
    });

    test('text that is not JSON: starter cars, original kept, also after a save', () async {
      final prefs = await start({key: '{not valid json!!!'});
      final storage = StorageService();
      final load = await storage.loadVehiclesChecked();
      expect(load.vehicles, hasLength(3));
      expect(load.damaged, 1);
      await storage.saveVehicles(load.vehicles);
      expect(prefs.getString(damagedKey), '{not valid json!!!');
      expect((await storage.loadVehiclesChecked()).damaged, 0);
    });

    test('a second damaged load keeps the first copy', () async {
      final prefs = await start({key: '{first'});
      final storage = StorageService();
      await storage.loadVehiclesChecked();
      await prefs.setString(key, '{second');
      expect((await storage.loadVehiclesChecked()).damaged, 1);
      expect(prefs.getString(damagedKey), '{first');
    });

    test('empty storage is not damage', () async {
      final prefs = await start({});
      final load = await StorageService().loadVehiclesChecked();
      expect((load.vehicles.length, load.damaged, load.storageFailed), (3, 0, false));
      expect(prefs.containsKey(damagedKey), isFalse);
    });

    test('storage that cannot be read is never written over', () async {
      final prefs = await start({key: 7}); // not text: reading it throws
      final storage = StorageService();
      final load = await storage.loadVehiclesChecked();
      expect(load.storageFailed, isTrue);
      expect(load.vehicles, hasLength(3));
      await storage.saveVehicles(load.vehicles);
      expect(prefs.get(key), 7);
    });
  });

  group('StorageService Persistence & Recovery', () {
    setUp(() {
      SharedPreferences.setMockInitialValues({});
    });

    test('Returns default vehicles when storage is empty', () async {
      final storage = StorageService();
      final vehicles = await storage.loadVehicles();
      expect(vehicles.length, 3);
      expect(vehicles.first.id, 'toyota_corolla_2015');
    });

    test('Saves and reloads customized vehicle list and selected index', () async {
      final storage = StorageService();
      final list = VehicleProfile.defaults();
      list[0] = list[0].copyWith(
        bleDeviceId: 'DE:AD:BE:EF:00:01',
        bleDeviceName: 'WiC_Primary',
        securityHardened: true,
      );

      await storage.saveVehicles(list);
      await storage.saveSelectedIndex(1);
      await storage.saveAutoDisconnect(false);

      final reloaded = await storage.loadVehicles();
      expect(reloaded[0].bleDeviceId, 'DE:AD:BE:EF:00:01');
      expect(reloaded[0].securityHardened, isTrue);
      expect(await storage.loadSelectedIndex(reloaded.length), 1);
      expect(await storage.loadAutoDisconnect(), isFalse);
    });

    test('Clamps out-of-range selected index and recovers from corrupt JSON', () async {
      SharedPreferences.setMockInitialValues({
        'wican_vehicles_v1': '{not valid json!!!',
        'wican_selected_vehicle_idx_v1': 99,
      });

      final storage = StorageService();
      final vehicles = await storage.loadVehicles();
      expect(vehicles.length, 3);
      expect(await storage.loadSelectedIndex(vehicles.length), 0);
    });
  });
}
