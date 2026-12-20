import 'package:flutter_test/flutter_test.dart';
import 'package:wican_auto_key/models/pack_identity.dart';
import 'package:wican_auto_key/models/vehicle_capabilities.dart';
import 'package:wican_auto_key/models/vehicle_profile.dart';
import 'package:wican_auto_key/services/capability_enforcement.dart';
import 'package:wican_auto_key/services/multi_vehicle_proximity_router.dart';
import 'package:wican_auto_key/services/proximity_coordinator.dart';

VehicleCapabilities _caps(String pack, String status) => VehicleCapabilities.fromJson({
      'schema': 1,
      'pack': pack,
      'contract_version': 1,
      'display_name': pack,
      'support_tier': 'full',
      'allowed_can_tx_ids': ['0x750'],
      'interlocked_scripts': ['veh_unlock_safe', 'veh_trunk'],
      'capabilities': {
        for (final s in kContractScripts) s: {'status': status, 'notes': 'n'},
      },
    });

VehicleProfile _car(String id, String addr, String pack) => VehicleProfile(
      id: id,
      name: id,
      subtitle: '',
      bodyStyle: VehicleBodyStyle.sedan,
      trunkLabel: 'Trunk',
      bleDeviceId: addr,
      berryPack: pack,
      proximity: const ProximityConfig(enabled: true),
    );

void main() {
  test('a car with a closed walk-up gate is not watched while another car is', () async {
    final caps = {'open': _caps('open', 'verified'), 'closed': _caps('closed', 'placeholder')};
    final garage = [_car('a', 'AA:AA:AA:AA:AA:01', 'closed'), _car('b', 'BB:BB:BB:BB:BB:02', 'open')];
    // Same mapping the dashboard's `_syncProximity` applies to every car.
    final effective = garage
        .map((v) => effectiveProximityProfile(v, caps[v.berryPack]!, PackIdentity.unknown))
        .toList();
    expect(effective[0].proximity.enabled, isFalse);
    expect(effective[1].proximity.enabled, isTrue);
    expect(garage[0].proximity.enabled, isTrue, reason: 'stored intent unchanged');

    List<VehicleProfile>? synced;
    final coordinator = ProximityCoordinator(
      isIosOverride: false,
      isAndroidOverride: true,
      androidSyncVehicles: (v) async {
        synced = v;
        return true;
      },
      androidStop: () async {},
    );
    expect(await coordinator.syncVehicles(effective), isTrue);
    expect(synced!.map((v) => v.id), ['b']);

    final router = MultiVehicleProximityRouter()..sync(effective);
    expect(router.vehicleIds, ['b']);
    expect(router.vehicle('a'), isNull);

    // Both gates closed -> nothing watched, guard stopped.
    var stopped = false;
    final none = ProximityCoordinator(
      isIosOverride: false,
      isAndroidOverride: true,
      androidSyncVehicles: (_) async => true,
      androidStop: () async => stopped = true,
    );
    final allClosed = garage
        .map((v) => effectiveProximityProfile(v, caps['closed']!, PackIdentity.unknown))
        .toList();
    expect(await none.syncVehicles(allClosed), isFalse);
    expect(stopped, isTrue);
  });
}
