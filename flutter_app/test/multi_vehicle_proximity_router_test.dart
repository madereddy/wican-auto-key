import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:wican_auto_key/models/vehicle_profile.dart';
import 'package:wican_auto_key/services/multi_vehicle_proximity_router.dart';
import 'package:wican_auto_key/services/proximity_engine.dart';

const _addrA = 'AA:AA:AA:AA:AA:01';
const _addrB = 'BB:BB:BB:BB:BB:02';

void main() {
  test('one unreadable stored car does not stop the guard for the others', () {
    final cars = [for (final v in VehicleProfile.defaults().take(2)) v.toJson()];
    cars[0]['name'] = 5;
    final parsed = parseStoredVehicles(vehiclesJson: jsonEncode(cars));
    expect([for (final v in parsed) v.id], [VehicleProfile.defaults()[1].id]);
  });

  late DateTime now;
  late MultiVehicleProximityRouter router;
  late VehicleProfile carA;
  late VehicleProfile carB;

  const cfg = ProximityConfig(enabled: true, awayCooldownSeconds: 10);

  setUp(() {
    now = DateTime(2026, 12, 20, 22, 0, 0);
    router = MultiVehicleProximityRouter(clock: () => now);
    final d = VehicleProfile.defaults();
    carA = d[0].copyWith(bleDeviceId: _addrA, bleDeviceName: 'WiC_AAA', proximity: cfg);
    carB = d[1].copyWith(bleDeviceId: _addrB, bleDeviceName: 'WiC_BBB', proximity: cfg);
  });

  /// Delivers one advert per listed car, then closes the 2 s window.
  RouterTickResult step({
    int? a,
    int? b,
    bool linkOpen = false,
    String? addrForB,
    String? nameForB,
  }) {
    final adverts = <AdvertSample>[
      if (a != null)
        AdvertSample(address: _addrA, advName: 'WiC_AAA', rssi: a, timestamp: now),
      if (b != null)
        AdvertSample(
          address: addrForB ?? _addrB,
          advName: nameForB ?? 'WiC_BBB',
          rssi: b,
          timestamp: now,
        ),
    ];
    router.onAdverts(adverts);
    final r = router.tick(linkOpen: linkOpen);
    now = now.add(const Duration(seconds: 2));
    return r;
  }

  /// Both cars unseen long enough to arm (cooldown 10 s).
  void armBoth() {
    for (var i = 0; i < 8; i++) {
      step();
    }
    expect(router.stateOf(carA.id), ProximityState.armedAway);
    expect(router.stateOf(carB.id), ProximityState.armedAway);
  }

  test('only cars with a paired WiCAN and proximity enabled are watched', () {
    final disabled = carB.copyWith(proximity: cfg.copyWith(enabled: false));
    final unpaired = VehicleProfile.defaults()[2].copyWith(proximity: cfg);
    router.sync([carA, disabled, unpaired]);
    expect(router.vehicleIds, [carA.id]);
  });

  test('walk up to car B while A is selected/watched -> B unlocks, A untouched', () {
    router.sync([carA, carB]);
    armBoth();

    final unlocks = <String>[];
    for (var i = 0; i < 6; i++) {
      final r = step(b: -55); // only B in range, at the doorstep
      for (final act in r.actions) {
        if (act.kind == RouterActionKind.unlock) unlocks.add(act.vehicleId);
      }
    }
    expect(unlocks, [carB.id], reason: 'exactly one unlock, for car B only');
    expect(router.stateOf(carA.id), ProximityState.armedAway);
    expect(router.stateOf(carB.id), ProximityState.cooldownWaitingAway);
  });

  test('doorstep needs 3 consecutive confirmations per car (reflection spike)', () {
    router.sync([carA, carB]);
    armBoth();
    final kinds = <RouterActionKind>[];
    void run(int? b) => kinds.addAll(step(b: b).actions.map((a) => a.kind));
    run(-55);
    run(-95); // dip resets
    run(-55);
    run(-55);
    expect(kinds.where((k) => k == RouterActionKind.unlock), isEmpty);
    run(-55);
    expect(kinds.where((k) => k == RouterActionKind.unlock), hasLength(1));
  });

  test('samples are routed by bonded address', () {
    router.sync([carA, carB]);
    expect(
      router.vehicleIdFor(AdvertSample(address: _addrB.toLowerCase(), rssi: -60, timestamp: now)),
      carB.id,
    );
  });

  test('samples are routed by WiC_ name when the private address rotated', () {
    router.sync([carA, carB]);
    final rotated = AdvertSample(
      address: '7E:00:11:22:33:44',
      advName: 'WiC_BBB',
      rssi: -60,
      timestamp: now,
    );
    expect(router.vehicleIdFor(rotated), carB.id);
    // Unknown names / non-WiC_ names never match.
    expect(
      router.vehicleIdFor(AdvertSample(
          address: '7E:00:11:22:33:55', advName: 'WiC_ZZZ', rssi: -60, timestamp: now)),
      isNull,
    );
    final plain = carB.copyWith(bleDeviceName: 'My Phone');
    router.sync([carA, plain]);
    expect(
      router.vehicleIdFor(AdvertSample(
          address: '7E:00:11:22:33:66', advName: 'My Phone', rssi: -60, timestamp: now)),
      isNull,
    );
  });

  test('enabling car B near it starts in cooldown without disturbing A', () {
    router.sync([carA]);
    for (var i = 0; i < 8; i++) {
      step();
    }
    expect(router.stateOf(carA.id), ProximityState.armedAway);
    final engineA = router.engineOf(carA.id);

    // She enables B while standing at B's doorstep.
    router.sync([carA, carB]);
    expect(router.stateOf(carB.id), ProximityState.cooldownWaitingAway);
    expect(identical(router.engineOf(carA.id), engineA), isTrue);
    expect(router.stateOf(carA.id), ProximityState.armedAway);

    final unlocks = <String>[];
    for (var i = 0; i < 10; i++) {
      final r = step(b: -45);
      unlocks.addAll(r.actions
          .where((a) => a.kind == RouterActionKind.unlock)
          .map((a) => a.vehicleId));
    }
    expect(unlocks, isEmpty, reason: 'never fires while standing at the car');
    expect(router.stateOf(carB.id), ProximityState.cooldownWaitingAway);
  });

  test('changing a car\'s WiCAN restarts it in cooldown; others keep state', () {
    router.sync([carA, carB]);
    armBoth();
    final engineA = router.engineOf(carA.id);
    router.sync([carA, carB.copyWith(bleDeviceId: 'CC:CC:CC:CC:CC:03')]);
    expect(router.stateOf(carB.id), ProximityState.cooldownWaitingAway);
    expect(identical(router.engineOf(carA.id), engineA), isTrue);
  });

  test('disabling and re-enabling a car restarts it in cooldown', () {
    router.sync([carA, carB]);
    armBoth();
    router.sync([carA, carB.copyWith(proximity: cfg.copyWith(enabled: false))]);
    expect(router.vehicleIds, [carA.id]);
    router.sync([carA, carB]);
    expect(router.stateOf(carB.id), ProximityState.cooldownWaitingAway);
  });

  test('no engine is fed while our own GATT link is open (any car)', () {
    router.sync([carA, carB]);
    armBoth();
    // Link open for 20 s with nothing seen: must NOT look like "walked away"
    // and must not feed engines (state stays, no updates).
    for (var i = 0; i < 10; i++) {
      final r = step(b: -55, linkOpen: true);
      expect(r.suppressed, isTrue);
      expect(r.updates, isEmpty);
      expect(r.actions, isEmpty);
    }
    // The dropped window does not leak: first real sample starts fresh.
    expect(router.stateOf(carB.id), ProximityState.armedAway);
    final r = step(b: -55);
    expect(r.suppressed, isFalse);
    expect(r.actions, isEmpty, reason: '1/3 confirmations only');
  });

  group('quick windows', () {
    void hear(int rssi, {String address = _addrA}) => router.onAdverts(
        [AdvertSample(address: address, advName: null, rssi: rssi, timestamp: now)]);
    void wait(int ms) => now = now.add(Duration(milliseconds: ms));

    setUp(() => router.sync([carA, carB]));

    test('never in cooldown', () {
      hear(-50);
      expect(router.quickSampleReady, isFalse);
      expect(router.tick(linkOpen: false, quick: true).updates, isEmpty);
    });

    test('still need 3 windows of at least 0.5 s each', () {
      armBoth();
      final actions = <RouterAction>[];
      final start = now;
      while (actions.isEmpty) {
        hear(-50);
        if (router.quickSampleReady) actions.addAll(router.tick(linkOpen: false, quick: true).actions);
        wait(100);
      }
      expect(actions.single.kind, RouterActionKind.unlock);
      expect(now.difference(start), greaterThanOrEqualTo(const Duration(seconds: 1)));
    });

    test('leave a car that was not heard alone', () {
      armBoth();
      hear(-50);
      final r = router.tick(linkOpen: false, quick: true);
      expect(r.updates.map((u) => u.vehicleId), [carA.id]);
    });

    test('a regular tick right after one does not read the short silence as away', () {
      armBoth();
      hear(-50);
      router.tick(linkOpen: false, quick: true);
      expect(router.stateOf(carA.id), ProximityState.approaching);
      wait(300);
      router.tick(linkOpen: false);
      expect(router.stateOf(carA.id), ProximityState.approaching);
      wait(2000);
      router.tick(linkOpen: false);
      expect(router.stateOf(carA.id), ProximityState.armedAway);
    });

    test('not while walk-away relock watches the car', () {
      router.onLockCommanded(carA.id, locked: false);
      router.forceArm(carA.id);
      expect(router.stateOf(carA.id), ProximityState.armedAway);
      expect(router.relockOf(carA.id)!.isWatching, isTrue);
      hear(-50);
      expect(router.quickSampleReady, isFalse);
    });

    test('an open link drops the window', () {
      armBoth();
      hear(-50);
      expect(router.tick(linkOpen: true, quick: true).suppressed, isTrue);
      expect(router.quickSampleReady, isFalse);
    });
  });

  test('walk-away relock targets only the car that was unlocked', () {
    router.sync([carA, carB]);
    armBoth();
    // Unlock B (manual / walk-up success), A stays locked.
    router.onLockCommanded(carB.id, locked: false);
    expect(router.relockOf(carB.id)!.isWatching, isTrue);
    expect(router.relockOf(carA.id)!.isWatching, isFalse);

    final relocks = <String>[];
    // She is next to B, then walks away from both.
    for (final rssi in [-50, -52, -85, -90, -92, -95, -95]) {
      final r = step(a: rssi, b: rssi);
      relocks.addAll(r.actions
          .where((a) => a.kind == RouterActionKind.relock)
          .map((a) => a.vehicleId));
    }
    expect(relocks, [carB.id], reason: 'one-shot relock for B only, never A');

    // A lock cancels any watch.
    router.onLockCommanded(carB.id, locked: true);
    expect(router.lockMeInTargetId, isNull);
  });

  test('a manual unlock puts that car back into away-cooldown', () {
    router.sync([carA, carB]);
    armBoth();
    router.onLockCommanded(carA.id, locked: false);
    expect(router.stateOf(carA.id), ProximityState.cooldownWaitingAway);
    expect(router.stateOf(carB.id), ProximityState.armedAway);
  });

  group('notification buttons pick their car', () {
    test('Lock me in -> most recent unlock; Panic -> strongest recently seen', () {
      router.sync([carA, carB]);
      armBoth();
      router.onLockCommanded(carA.id, locked: false);
      now = now.add(const Duration(seconds: 1));
      router.onLockCommanded(carB.id, locked: false);
      expect(router.resolveButtonTarget(NotificationButtonKind.lockMeIn), carB.id);

      // B locked -> button falls back to A (still unlocked).
      router.onLockCommanded(carB.id, locked: true);
      expect(router.resolveButtonTarget(NotificationButtonKind.lockMeIn), carA.id);

      // Both seen; A is strongest.
      step(a: -50, b: -70);
      expect(router.resolveButtonTarget(NotificationButtonKind.panic), carA.id);
      // Later only B is seen within the window and A goes stale.
      now = now.add(const Duration(seconds: 40));
      step(b: -60);
      expect(router.resolveButtonTarget(NotificationButtonKind.panic), carB.id);
    });

    test('Unlock -> car with the pending tap-to-confirm request, which expires', () {
      final tapCfg = cfg.copyWith(requireTapConfirmation: true);
      router.sync([carA.copyWith(proximity: tapCfg), carB.copyWith(proximity: tapCfg)]);
      armBoth();
      RouterTickResult? last;
      for (var i = 0; i < 4; i++) {
        last = step(b: -50);
      }
      expect(
        router.pendingTapConfirmId,
        carB.id,
        reason: last?.actions.map((a) => a.kind).toString(),
      );
      expect(router.resolveButtonTarget(NotificationButtonKind.unlock), carB.id);
      now = now.add(MultiVehicleProximityRouter.tapConfirmValidFor + const Duration(seconds: 1));
      expect(router.pendingTapConfirmId, isNull);
    });
  });

  test('summary reads "Watching N cars"', () {
    router.sync([carA, carB]);
    expect(router.summaryTitle, 'Watching 2 cars');
    router.sync([carA]);
    expect(router.summaryTitle, contains(carA.name));
  });

  test('scan mode: any armed/approaching car means lowLatency', () {
    router.sync([carA, carB]);
    expect(router.anyArmedOrApproaching, isFalse);
    armBoth();
    expect(router.anyArmedOrApproaching, isTrue);
  });

  group('parseStoredVehicles', () {
    test('reads the list; falls back once to the legacy single key', () {
      final list = parseStoredVehicles(
        vehiclesJson: jsonEncode([carA.toJson(), carB.toJson()]),
      );
      expect(list.map((v) => v.id), [carA.id, carB.id]);

      final legacy = parseStoredVehicles(legacyVehicleJson: jsonEncode(carA.toJson()));
      expect(legacy.map((v) => v.id), [carA.id]);

      // New key wins over the legacy key.
      final both = parseStoredVehicles(
        vehiclesJson: jsonEncode([carB.toJson()]),
        legacyVehicleJson: jsonEncode(carA.toJson()),
      );
      expect(both.map((v) => v.id), [carB.id]);

      expect(parseStoredVehicles(vehiclesJson: 'not json'), isEmpty);
      expect(parseStoredVehicles(), isEmpty);
    });
  });
}
