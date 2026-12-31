// SPDX-License-Identifier: MPL-2.0
//
// Whole days of the Android walk-up guard, 2 s at a time: which scripts reach
// which car. The radio, clock, storage and notifications are fakes; every
// decision is the real guard's.
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:wican_auto_key/models/vehicle_profile.dart';
import 'package:wican_auto_key/services/battery_drain_tracker.dart';
import 'package:wican_auto_key/services/guard_health.dart';
import 'package:wican_auto_key/services/guard_trial.dart';
import 'package:wican_auto_key/services/held_link_tracker.dart';
import 'package:wican_auto_key/services/multi_vehicle_proximity_router.dart';
import 'package:wican_auto_key/services/vehicle_command_runner.dart';
import 'package:wican_auto_key/services/walk_up_guard.dart';

const _corolla = 'AA:AA:AA:AA:AA:01';
const _second = 'BB:BB:BB:BB:BB:02';
const _door = -50;

LinkResponse _ran([String log = 'sent']) => LinkResponse(200, jsonEncode({'ok': true, 'output': log}));

class FakeLink implements GuardLink {
  final World w;
  String? to;
  FakeLink(this.w);

  @override
  bool get isConnected => to != null;
  @override
  bool isConnectedTo(String? id) => to != null && (id == null || id == to);
  @override
  Future<void> connect(String id) async {
    if (w.connectFails) throw StateError('GATT 133');
    to = id;
  }

  @override
  Future<void> disconnect() async {
    to = null;
    if (w.disconnectFails) throw StateError('disconnect');
  }

  @override
  Future<int?> readRssi() async => w.linkRssi;
  @override
  Future<double?> readBatteryVoltage() async => w.volts;
  @override
  Future<LinkResponse> runScript(String name) async {
    w.sent.add(to == _corolla ? name : 'B:$name');
    if (w.answerLost.contains(name)) throw const LinkAnswerLost('timed out');
    return w.answers[name] ?? _ran();
  }

  @override
  Future<LinkResponse> getPage(String path) async => throw UnimplementedError();
}

class World implements GuardRadio, GuardStore, GuardNotifier {
  DateTime now = DateTime(2026, 12, 23, 18);
  final stored = <String, String>{};
  final sent = <String>[];
  final shown = <String>[];
  GuardButtons buttons = GuardButtons.keep;
  final scans = <({bool fast, String? only})>[];

  bool btOn = true;
  bool radioThrows = false;
  bool scanning = false;

  /// startScan throws; or it seems to work and Android reports failure later.
  bool scanRefused = false;
  bool scanDiesLater = false;
  Set<String> connected = {};
  bool connectFails = false;
  bool newLinkFails = false;
  bool disconnectFails = false;
  bool notifierThrows = false;
  bool phoneLocked = false;
  double? volts = 12.5;
  int? linkRssi = _door;
  final answers = <String, LinkResponse>{};
  final answerLost = <String>{};

  late WalkUpGuard guard;

  Future<void> boot() async {
    scanning = false;
    guard = WalkUpGuard(
      radio: this,
      store: this,
      notifier: this,
      sendToApp: (_) {},
      isDeviceLocked: () async => phoneLocked,
      clock: () => now,
      sleep: (_) async {},
    );
    await guard.start();
  }

  void _maybeThrow() {
    if (radioThrows) throw StateError('permission taken away');
  }

  @override
  Future<bool> bluetoothOn() async {
    _maybeThrow();
    return btOn;
  }

  @override
  Future<List<ConnectedDevice>> connectedDevices() async {
    _maybeThrow();
    return [for (final a in connected) (address: a, name: null)];
  }

  @override
  bool get isScanning => scanning && btOn;
  @override
  Future<void> startScan({required bool fast, String? onlyAddress}) async {
    _maybeThrow();
    if (scanRefused) {
      scanning = false;
      throw StateError('Location services are required');
    }
    scanning = !scanDiesLater;
    scans.add((fast: fast, only: onlyAddress));
  }

  @override
  Future<void> stopScan() async => scanning = false;
  @override
  GuardLink newLink() => newLinkFails ? throw StateError('no link') : FakeLink(this);

  @override
  Future<String?> read(String key) async => stored[key];
  @override
  Future<void> write(String key, String value) async => stored[key] = value;
  @override
  Future<void> remove(String key) async => stored.remove(key);
  @override
  Future<BatteryLog> batteryLog(String vehicleId) async => const BatteryLog();

  @override
  Future<void> show({required String title, required String text, GuardButtons buttons = GuardButtons.keep}) async {
    if (notifierThrows) throw StateError('notification');
    shown.add('$title | $text');
    if (buttons != GuardButtons.keep) this.buttons = buttons;
  }

  @override
  Future<bool?> batteryWarning({required int id, required String title, required String text}) async => true;

  /// [corolla] / [second]: signal strength, or null when out of range.
  Future<void> spend(Duration d, {int? corolla, int? second}) async {
    for (var t = Duration.zero; t < d; t += const Duration(seconds: 2)) {
      now = now.add(const Duration(seconds: 2));
      if (isScanning) {
        guard.onAdverts([
          if (corolla != null && !connected.contains(_corolla))
            AdvertSample(address: _corolla, advName: 'WiC_A', rssi: corolla, timestamp: now),
          if (second != null && !connected.contains(_second))
            AdvertSample(address: _second, advName: 'WiC_B', rssi: second, timestamp: now),
        ]);
      }
      await guard.tick();
      await guard.idle.timeout(const Duration(seconds: 5));
    }
  }

  /// Like the real radio: an advert every 100 ms from each car in range, a
  /// regular tick every 2 s. Stops when a script was sent; returns how long it took.
  Future<Duration?> live(Duration d, {int? Function(Duration t)? corolla, int? Function(Duration t)? second}) async {
    final before = sent.length;
    const step = Duration(milliseconds: 100);
    for (var t = step; t <= d; t += step) {
      now = now.add(step);
      final a = corolla?.call(t);
      final b = second?.call(t);
      if (isScanning && (a != null || b != null)) {
        guard.onAdverts([
          if (a != null) AdvertSample(address: _corolla, advName: 'WiC_A', rssi: a, timestamp: now),
          if (b != null) AdvertSample(address: _second, advName: 'WiC_B', rssi: b, timestamp: now),
        ]);
      }
      if (t.inMilliseconds % 2000 == 0) await guard.tick();
      await pumpEventQueue();
      await guard.idle.timeout(const Duration(seconds: 5));
      if (sent.length > before) return t;
    }
    return null;
  }
}

const min1 = Duration(minutes: 1);
const min2 = Duration(minutes: 2);
const min5 = Duration(minutes: 5);
const min10 = Duration(minutes: 10);

void main() {
  late World w;

  Future<void> begin({bool two = false}) async {
    w = World();
    const p = ProximityConfig(
      enabled: true,
      guardScripts: {'veh_unlock_safe', 'veh_lock', 'veh_panic', 'veh_lights'},
    );
    final d = VehicleProfile.defaults();
    w.stored[kStoreVehiclesJson] = jsonEncode([
      d[0].copyWith(bleDeviceId: _corolla, bleDeviceName: 'WiC_A', proximity: p).toJson(),
      if (two) d[1].copyWith(bleDeviceId: _second, bleDeviceName: 'WiC_B', proximity: p).toJson(),
    ]);
    await w.boot();
  }

  group('a day', () {
    setUp(begin);

    test('away, back to the door, stay: one unlock', () async {
      await w.spend(min5);
      await w.spend(min10, corolla: _door);
      expect(w.sent, ['veh_unlock_safe']);
    });

    test('drive with the app connected, park, close Drive, stay seated: nothing', () async {
      await w.spend(min1, corolla: _door);
      w.connected = {_corolla};
      await w.spend(const Duration(hours: 1));
      w.connected = {};
      await w.spend(min10, corolla: _door);
      expect(w.sent, isEmpty);
    });

    test('after that drive, really walking away and back unlocks', () async {
      w.connected = {_corolla};
      await w.spend(const Duration(hours: 1));
      w.connected = {};
      await w.spend(min1, corolla: _door);
      await w.spend(min5);
      await w.spend(min1, corolla: _door);
      expect(w.sent, ['veh_unlock_safe']);
    });

    test('Bluetooth off at the car for 2 h, back on, still there: nothing', () async {
      await w.spend(min1, corolla: _door);
      await w.spend(const Duration(seconds: 4)); // a missed sample or two
      w.btOn = false;
      await w.spend(const Duration(hours: 2));
      w.btOn = true;
      await w.spend(const Duration(seconds: 6)); // the scan is only starting
      await w.spend(min10, corolla: _door);
      expect(w.sent, isEmpty);
    });

    test('Bluetooth off while away, back on, then home: one unlock', () async {
      w.btOn = false;
      await w.spend(const Duration(hours: 2));
      w.btOn = true;
      await w.spend(min2);
      await w.spend(min1, corolla: _door);
      expect(w.sent, ['veh_unlock_safe']);
    });

    test('the guard restarts at the car: nothing', () async {
      await w.spend(min5);
      await w.boot();
      await w.spend(min10, corolla: _door);
      expect(w.sent, isEmpty);
    });

    test('the guard restarts while away: the next return unlocks', () async {
      await w.spend(min5);
      await w.boot();
      await w.spend(min2);
      await w.spend(min1, corolla: _door);
      expect(w.sent, ['veh_unlock_safe']);
    });

    test('unlock, then walk away at once: relocks once', () async {
      await w.spend(min5);
      await w.spend(const Duration(seconds: 20), corolla: _door);
      await w.spend(min5);
      expect(w.sent, ['veh_unlock_safe', 'veh_lock']);
    });

    test('unlock answer lost, then walk away: still relocks', () async {
      w.answerLost.add('veh_unlock_safe');
      await w.spend(min5);
      await w.spend(const Duration(seconds: 20), corolla: _door);
      await w.spend(min5);
      expect(w.sent, ['veh_unlock_safe', 'veh_lock']);
    });

    test('a BLOCKED unlock is no unlock: nothing to relock', () async {
      w.answers['veh_unlock_safe'] = _ran('BLOCKED: engine running');
      await w.spend(min5);
      await w.spend(const Duration(seconds: 20), corolla: _door);
      await w.spend(min5);
      expect(w.sent, ['veh_unlock_safe']);
    });

    test('engine running (13.8 V): nothing', () async {
      w.volts = 13.8;
      await w.spend(min5);
      await w.spend(min10, corolla: _door);
      expect(w.sent, isEmpty);
    });

    test('the car measures the phone too far away: nothing', () async {
      w.linkRssi = -75;
      await w.spend(min5);
      await w.spend(min10, corolla: _door);
      expect(w.sent, isEmpty);
    });

    test('a failed connection does not spoil the next walk-up', () async {
      w.connectFails = true;
      await w.spend(min5);
      await w.spend(min1, corolla: _door);
      expect(w.sent, isEmpty);
      w.connectFails = false;
      await w.spend(min5);
      await w.spend(min1, corolla: _door);
      expect(w.sent, ['veh_unlock_safe']);
    });

    test('permission taken away for 10 min: survives, and says so in the health record', () async {
      await w.spend(min1, corolla: _door);
      w.radioThrows = true;
      await w.spend(min10, corolla: _door);
      expect(w.sent, isEmpty);
      w.radioThrows = false;
      await w.spend(min5);
      await w.spend(min1, corolla: _door);
      expect(w.sent, ['veh_unlock_safe']);
      final log = GuardHealthLog.fromJson(jsonDecode(w.stored[kStoreGuardHealth]!));
      final s = summarizeGuardHealth(log, w.now);
      expect(s.failedScans, greaterThanOrEqualTo(9));
      expect(s.longestGap, isNull);
    });

    test('Unlock button with the phone locked: nothing; unlocked: sent', () async {
      await w.spend(min1, corolla: _door);
      w.phoneLocked = true;
      w.guard.onButton(kNotifBtnUnlock);
      await w.spend(const Duration(seconds: 4), corolla: _door);
      expect(w.sent, isEmpty);
      w.phoneLocked = false;
      w.guard.onButton(kNotifBtnUnlock);
      await w.spend(const Duration(seconds: 4), corolla: _door);
      expect(w.sent, ['veh_unlock_safe']);
      expect(w.buttons, GuardButtons.unlocked);
    });

    test('damaged health and trial data do not stop the guard', () async {
      w.stored[kStoreGuardHealth] = '{bad';
      w.stored[kStoreGuardTrial] = '[1';
      w.stored[kStoreGuardTrialLog] = '7';
      await w.boot();
      await w.spend(min5);
      await w.spend(min1, corolla: _door);
      expect(w.sent, ['veh_unlock_safe']);
    });

    for (final later in [false, true]) {
      test('scanning fails at the car for 20 min${later ? ', reported late' : ''}: nothing, and it is on record', () async {
        await w.spend(min5, corolla: _door);
        w.scanning = false;
        later ? w.scanDiesLater = true : w.scanRefused = true;
        await w.spend(const Duration(minutes: 20), corolla: _door);
        w.scanDiesLater = w.scanRefused = false;
        await w.spend(min10, corolla: _door);
        expect(w.sent, isEmpty);
        final log = GuardHealthLog.fromJson(jsonDecode(w.stored[kStoreGuardHealth]!));
        expect(summarizeGuardHealth(log, w.now).failedScans, greaterThanOrEqualTo(15));
        await w.spend(min5);
        await w.spend(min1, corolla: _door);
        expect(w.sent, ['veh_unlock_safe'], reason: 'a real return still works');
      });
    }

    test('the clock is set back 5 min at the car: nothing', () async {
      await w.spend(min5, corolla: _door);
      w.now = w.now.subtract(min5);
      await w.spend(min10, corolla: _door);
      expect(w.sent, isEmpty);
    });

    test('the clock is set back 1 h, Bluetooth restarts, then a real return: one unlock', () async {
      await w.spend(min5, corolla: _door);
      w.now = w.now.subtract(const Duration(hours: 1));
      w.btOn = false;
      await w.spend(min1);
      w.btOn = true;
      w.scanning = false;
      await w.spend(min5);
      await w.spend(min1, corolla: _door);
      expect(w.sent, ['veh_unlock_safe']);
    });

    test('the clock is set back right after an unlock: walking away still relocks', () async {
      await w.spend(min5);
      while (w.sent.isEmpty) {
        await w.spend(const Duration(seconds: 2), corolla: _door);
      }
      w.now = w.now.subtract(const Duration(hours: 1));
      await w.spend(min5);
      expect(w.sent, ['veh_unlock_safe', 'veh_lock']);
    });

    test('scans restart at most once per 8 s', () async {
      await w.spend(min5);
      final before = w.scans.length;
      for (var i = 0; i < 15; i++) {
        w.scanning = false;
        await w.spend(const Duration(seconds: 2));
      }
      expect(w.scans.length - before, lessThanOrEqualTo(4));
    });
  });

  group('speed at the door', () {
    setUp(() => begin(two: true));

    test('unlocks within 2 s of reaching the door', () async {
      await w.spend(min5);
      final took = await w.live(const Duration(seconds: 20), corolla: (_) => _door);
      expect(w.sent, ['veh_unlock_safe']);
      expect(took, lessThanOrEqualTo(const Duration(seconds: 2)));
    });

    test('walking up from far: within 3 s of the signal reaching the door level', () async {
      await w.spend(min5);
      // -84 dBm, 2 dB stronger every second: -62 (the door) after 11 s.
      final took = await w.live(const Duration(seconds: 40),
          corolla: (t) => (-84 + t.inMilliseconds ~/ 500).clamp(-84, _door));
      expect(w.sent, ['veh_unlock_safe']);
      expect(took, greaterThan(const Duration(seconds: 11)));
      expect(took, lessThanOrEqualTo(const Duration(seconds: 14)));
    });

    test('reflections of 0.4 s every 3 s from across the lot: nothing', () async {
      await w.spend(min5);
      await w.live(min2, corolla: (t) => t.inMilliseconds % 3000 < 400 ? _door : -80);
      expect(w.sent, isEmpty);
    });

    test('standing at the door before the 90 s are over: nothing, however fast the adverts', () async {
      await w.spend(const Duration(seconds: 60));
      await w.live(min2, corolla: (_) => _door);
      expect(w.sent, isEmpty);
    });

    test('welcome lights first: the unlock follows within 2 s of the lights script ending', () async {
      final cars = jsonDecode(w.stored[kStoreVehiclesJson]!) as List;
      (cars.first as Map)['proximity']['stage1WelcomeLights'] = true;
      w.stored[kStoreVehiclesJson] = jsonEncode(cars);
      await w.boot();
      await w.spend(min5);
      await w.live(const Duration(seconds: 5), corolla: (_) => -70);
      expect(w.sent, ['veh_lights']);
      final took = await w.live(const Duration(seconds: 20), corolla: (_) => -45);
      expect(w.sent, ['veh_lights', 'veh_unlock_safe']);
      expect(took, lessThanOrEqualTo(const Duration(seconds: 2)));
    });

    test('a second car heard only now and then does not slow down or unlock', () async {
      await w.spend(min5);
      final took = await w.live(const Duration(seconds: 20),
          corolla: (_) => _door, second: (t) => t.inMilliseconds % 1500 == 0 ? -80 : null);
      expect(w.sent, ['veh_unlock_safe']);
      expect(took, lessThanOrEqualTo(const Duration(seconds: 2)));
    });
  });

  test('app connected to one car: the armed second car still unlocks, only it', () async {
    await begin(two: true);
    await w.spend(min5, corolla: _door);
    w.connected = {_corolla};
    await w.spend(const Duration(hours: 1));
    w.connected = {};
    await w.spend(min1, corolla: _door, second: _door);
    expect(w.sent, ['B:veh_unlock_safe']);
  });

  group('one error never ends the guard:', () {
    setUp(begin);

    Future<void> nextWalkUpWorks() async {
      w.sent.clear();
      await w.spend(min5);
      await w.spend(min1, corolla: _door);
      expect(w.sent, ['veh_unlock_safe']);
    }

    test('notifications throw during an unlock; it is still an unlock', () async {
      await w.spend(min5);
      w.notifierThrows = true;
      await w.spend(const Duration(seconds: 20), corolla: _door);
      expect(w.sent, ['veh_unlock_safe']);
      w.notifierThrows = false;
      await w.spend(min2);
      expect(w.sent, ['veh_unlock_safe', 'veh_lock'], reason: 'walk-away relock was armed');
      await nextWalkUpWorks();
    });

    test('notifications throw while the connection fails too', () async {
      await w.spend(min5);
      w.notifierThrows = w.connectFails = true;
      w.guard.onButton(kNotifBtnPanic);
      await w.spend(min1, corolla: _door);
      w.notifierThrows = w.connectFails = false;
      await nextWalkUpWorks();
    });

    test('no link can be made', () async {
      await w.spend(min5);
      w.newLinkFails = true;
      await w.spend(min1, corolla: _door);
      w.newLinkFails = false;
      await nextWalkUpWorks();
    });

    test('closing the link throws', () async {
      await w.spend(min5);
      w.disconnectFails = true;
      await w.spend(const Duration(seconds: 20), corolla: _door);
      w.disconnectFails = false;
      await w.spend(min5);
      expect(w.sent, ['veh_unlock_safe', 'veh_lock'], reason: 'that unlock did reach the car');
      await nextWalkUpWorks();
    });
  });

  group('trial', () {
    setUp(() async {
      w = World();
      w.stored[kStoreGuardTrial] =
          jsonEncode(TrialConfig(startedAt: w.now, standInAddress: _corolla, pickedAt: w.now).toJson());
      await w.boot();
    });

    test('logs the walk-up, sends nothing, has no buttons, survives a restart', () async {
      await w.spend(min5);
      await w.boot();
      await w.spend(min5);
      await w.spend(min1, corolla: _door);
      expect(w.sent, isEmpty);
      expect(w.scans.every((s) => s.only == _corolla), isTrue);
      expect(w.buttons, GuardButtons.none);
      expect(w.shown.last, contains('Would have unlocked'));
      final log = TrialLog.fromJson(jsonDecode(w.stored[kStoreGuardTrialLog]!));
      expect(log.events.where((e) => e.kind == TrialEventKind.wouldUnlock), hasLength(1));
    });

    test('armed, then an hour connected to the stand-in: parking is no walk-up', () async {
      await w.spend(min5);
      w.connected = {_corolla};
      await w.spend(const Duration(hours: 1));
      w.connected = {};
      await w.spend(min10, corolla: _door);
      final log = TrialLog.fromJson(jsonDecode(w.stored[kStoreGuardTrialLog]!));
      expect([for (final e in log.events) e.kind], [TrialEventKind.armed]);
    });

    test('scanning fails near the stand-in: no walk-up logged', () async {
      await w.spend(min1, corolla: _door);
      w.scanning = false;
      w.scanRefused = true;
      await w.spend(min10, corolla: _door);
      w.scanRefused = false;
      await w.spend(min5, corolla: _door);
      expect(TrialLog.fromJson(jsonDecode(w.stored[kStoreGuardTrialLog]!)).events, isEmpty);
    });

    test('tiles send nothing and say so', () async {
      for (final id in [kTileBtnLock, kTileBtnUnlock, kTileBtnPanic]) {
        w.guard.onButton(id);
      }
      await w.spend(const Duration(seconds: 4), corolla: _door);
      expect(w.sent, isEmpty);
      expect(w.shown, contains(startsWith('Nothing was sent')));
    });

    test('a real car takes over: buttons and the WiCAN scan return', () async {
      await w.spend(min5);
      final car = VehicleProfile.defaults()[0].copyWith(
          bleDeviceId: _corolla,
          bleDeviceName: 'WiC_A',
          proximity: const ProximityConfig(enabled: true, guardScripts: {'veh_unlock_safe'}));
      w.stored.remove(kStoreGuardTrial);
      w.guard.onAppMessage({'type': 'config_update', 'vehicles': [car.toJson()]});
      await w.spend(const Duration(seconds: 20), corolla: _door);
      expect(w.buttons, GuardButtons.locked);
      expect(w.scans.last.only, isNull);
      expect(w.sent, isEmpty, reason: 'a newly watched car starts in cooldown');
    });
  });
}
