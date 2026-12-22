// SPDX-License-Identifier: MPL-2.0
import 'package:flutter_test/flutter_test.dart';
import 'package:wican_auto_key/models/vehicle_profile.dart';
import 'package:wican_auto_key/services/activity_log.dart';
import 'package:wican_auto_key/services/proximity_engine.dart';
import 'package:wican_auto_key/services/signal_distance.dart';
import 'package:wican_auto_key/services/walk_up_explainer.dart';

/// The real engine and the explainer, one 2 s sample at a time.
class _Rig {
  DateTime now = DateTime(2026, 12, 4, 18);
  final car = VehicleProfile(
    id: 'c',
    name: 'Car',
    subtitle: '',
    bodyStyle: VehicleBodyStyle.sedan,
    trunkLabel: 'Trunk',
    proximity: const ProximityConfig(enabled: true),
  );
  late final engine = ProximityEngine(config: car.proximity, clock: () => now);
  final explainer = WalkUpExplainer();
  final notes = <ActivityEntry>[];
  int unlocks = 0;

  void feed(int? rssi, int samples) {
    for (var i = 0; i < samples; i++) {
      now = now.add(const Duration(seconds: 2));
      final e = engine.onScanSample(rssi: rssi);
      if (e.trigger == ProximityTrigger.stage2DoorstepUnlock) unlocks++;
      final n = explainer.onUpdate(car, e, rssi, now);
      if (n != null) notes.add(n);
    }
  }
}

void main() {
  test('a normal walk-up says "ready" once and never complains', () {
    final r = _Rig()
      ..feed(-55, 5)
      ..feed(null, 50)
      ..feed(-80, 3)
      ..feed(-55, 6)
      ..feed(-50, 30);
    expect(r.unlocks, 1);
    expect(r.notes.map((n) => n.title), ['Walk-up ready']);
  });

  test('coming near but not to the door is explained with distances', () {
    final r = _Rig()
      ..feed(null, 50)
      ..feed(-67, 8)
      ..feed(null, 3);
    expect(r.unlocks, 0);
    expect(r.notes.last.title, 'Did not unlock');
    expect(r.notes.last.detail, contains('only got to about 6 ft'));
    expect(r.notes.last.detail, contains('about 4 ft'));
  });

  test('coming back too soon is explained', () {
    final r = _Rig()
      ..feed(-55, 3)
      ..feed(null, 20)
      ..feed(-55, 5);
    expect(r.unlocks, 0);
    expect(r.notes.single.detail, contains('only away 40 s'));
    expect(r.notes.single.detail, contains('90 s'));
  });

  test('a flickering signal at the car, or a car merely in range, is no walk-up', () {
    final sitting = _Rig();
    for (var i = 0; i < 40; i++) {
      sitting
        ..feed(-55, 4)
        ..feed(null, 3);
    }
    expect(sitting.notes, isEmpty);

    final parkedOutside = _Rig()..feed(null, 50);
    for (var i = 0; i < 40; i++) {
      parkedOutside
        ..feed(-78, 5)
        ..feed(null, 2);
    }
    expect(parkedOutside.notes.map((n) => n.title), ['Walk-up ready']);
  });

  test('repeated near misses are not repeated in the history', () {
    final r = _Rig()..feed(null, 50);
    for (var i = 0; i < 6; i++) {
      r
        ..feed(-66, 5)
        ..feed(null, 5);
    }
    expect(r.notes.where((n) => n.kind == ActivityKind.notDone), hasLength(1));
  });

  test('distance text: the slider\'s anchors, monotonic, and back again', () {
    expect(approxDistance(-62), 'about 4 ft');
    expect(approxDistance(-78), 'about 12 ft');
    expect(approxDistance(-40), 'about 1 ft');
    expect(approxDistance(-120), '30+ ft');
    expect(approxDistance(-62, metric: true), 'about 1.2 m');
    for (var dbm = -49; dbm > -110; dbm--) {
      expect(approxFeet(dbm), greaterThan(approxFeet(dbm + 1)));
      expect(approxDbm(approxFeet(dbm)), dbm);
    }
  });
}
