// SPDX-License-Identifier: MPL-2.0
//
// While anything on the phone holds a link to a WiCAN, the WiCAN stops
// advertising. That silence must never read as "the owner walked away".
import 'package:flutter_test/flutter_test.dart';
import 'package:wican_auto_key/models/vehicle_profile.dart';
import 'package:wican_auto_key/services/held_link_tracker.dart';
import 'package:wican_auto_key/services/multi_vehicle_proximity_router.dart';
import 'package:wican_auto_key/services/proximity_engine.dart';

const _addrA = 'AA:AA:AA:AA:AA:01';
const _addrB = 'BB:BB:BB:BB:BB:02';

void main() {
  late DateTime now;
  late MultiVehicleProximityRouter router;
  late HeldLinkTracker tracker;
  late VehicleProfile carA;
  late VehicleProfile carB;

  setUp(() {
    now = DateTime(2026, 12, 22, 22);
    router = MultiVehicleProximityRouter(clock: () => now);
    tracker = HeldLinkTracker(clock: () => now);
    const cfg = ProximityConfig(enabled: true);
    final d = VehicleProfile.defaults();
    carA = d[0].copyWith(bleDeviceId: _addrA, bleDeviceName: 'WiC_AAA', proximity: cfg);
    carB = d[1].copyWith(bleDeviceId: _addrB, bleDeviceName: 'WiC_BBB', proximity: cfg);
    router.sync([carA]);
  });

  /// [n] windows of 2 s, wired like the guard's tick.
  List<RouterAction> stepMany(int n,
      {int? rssi, bool connected = false, bool queryFails = false, bool ownLink = false}) {
    final actions = <RouterAction>[];
    for (var i = 0; i < n; i++) {
      now = now.add(const Duration(seconds: 2));
      if (rssi != null) {
        router.onAdverts([AdvertSample(address: _addrA, advName: 'WiC_AAA', rssi: rssi, timestamp: now)]);
      }
      final devices = <ConnectedDevice>[if (connected || ownLink) (address: _addrA, name: 'WiC_AAA')];
      final held = tracker.update(
        connectedIds: queryFails ? null : router.connectedVehicleIds(devices),
        ownLinkOpen: ownLink,
      );
      held.atCar.forEach(router.markAtCar);
      actions.addAll(router.tick(linkOpen: held.linkOpen).actions);
    }
    return actions;
  }

  test('app holds the link while the owner sits in the car: no unlock when it closes', () {
    stepMany(10, rssi: -50);
    stepMany(1800, connected: true); // an hour in Drive
    final actions = stepMany(30, rssi: -50); // link closed, still seated
    expect(actions, isEmpty);
    expect(router.stateOf(carA.id), ProximityState.cooldownWaitingAway);
  });

  test('armed, then the app holds the link for 30 s: back to cooldown', () {
    stepMany(50);
    expect(router.stateOf(carA.id), ProximityState.armedAway);
    stepMany(16, connected: true);
    expect(router.stateOf(carA.id), ProximityState.cooldownWaitingAway);
  });

  test('a quick command on the way to the car keeps the walk-up', () {
    stepMany(50);
    stepMany(5, connected: true); // 10 s
    expect(stepMany(6, rssi: -50).map((a) => a.kind), [RouterActionKind.unlock]);
  });

  test('a failed query drops the tick and changes nothing', () {
    stepMany(50, queryFails: true);
    expect(router.stateOf(carA.id), ProximityState.cooldownWaitingAway);
    expect(tracker.update(connectedIds: null, ownLinkOpen: false).queryFailed, isTrue);
  });

  test('a failed query in the middle of a held link does not restart its clock', () {
    stepMany(50);
    stepMany(8, connected: true);
    stepMany(1, queryFails: true);
    stepMany(7, connected: true);
    expect(router.stateOf(carA.id), ProximityState.cooldownWaitingAway);
  });

  test("the guard's own link never counts as held", () {
    stepMany(50);
    stepMany(30, ownLink: true); // 60 s
    expect(router.stateOf(carA.id), ProximityState.armedAway);
    // ...and the time does not carry over to a link it did not open.
    stepMany(5, connected: true);
    expect(router.stateOf(carA.id), ProximityState.armedAway);
  });

  test('connected devices match by address (any case) or WiC_ name, nothing else', () {
    expect(router.connectedVehicleIds([(address: _addrA.toLowerCase(), name: null)]), {carA.id});
    expect(router.connectedVehicleIds([(address: '11:22:33:44:55:66', name: 'WiC_AAA')]), {carA.id});
    expect(router.connectedVehicleIds([(address: '11:22:33:44:55:66', name: 'Galaxy Watch')]), isEmpty);
  });

  test('a held link to one car sends only that car to cooldown', () {
    router.sync([carA, carB]);
    stepMany(50);
    stepMany(20, connected: true);
    expect(router.stateOf(carA.id), ProximityState.cooldownWaitingAway);
    expect(router.stateOf(carB.id), ProximityState.armedAway);
  });
}
