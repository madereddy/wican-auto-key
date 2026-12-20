import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:wican_auto_key/models/vehicle_profile.dart';
import 'package:wican_auto_key/services/storage_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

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
