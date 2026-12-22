// SPDX-License-Identifier: MPL-2.0
//
// The walk-up trial runs the real walk-up engine against a stand-in Bluetooth
// device. It must log honestly and can never send anything.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:wican_auto_key/services/guard_trial.dart';

const _standIn = 'AA:BB:CC:00:11:22';

void main() {
  late DateTime now;
  late GuardTrial trial;

  TrialConfig config({String? address = _standIn}) =>
      TrialConfig(startedAt: now, standInAddress: address, standInName: 'Pilot', pickedAt: now);

  setUp(() {
    now = DateTime.utc(2026, 12, 22, 18);
    trial = GuardTrial(config: config(), clock: () => now);
  });

  List<TrialEventKind> run(Duration d, {int? rssi, String address = _standIn, bool paused = false}) {
    final out = <TrialEventKind>[];
    for (var t = Duration.zero; t < d; t += const Duration(seconds: 2)) {
      now = now.add(const Duration(seconds: 2));
      if (rssi != null) trial.onAdvert(address, rssi, now);
      final e = trial.tick(samplingPaused: paused);
      if (e != null) out.add(e.kind);
    }
    return out;
  }

  test('away, then at the door: exactly one walk-up', () {
    expect(run(const Duration(minutes: 2)), [TrialEventKind.armed]);
    expect(run(const Duration(minutes: 5), rssi: -50), [TrialEventKind.wouldUnlock]);
    expect(trial.log.events.map((e) => e.kind), [TrialEventKind.armed, TrialEventKind.wouldUnlock]);
  });

  test('driving the stand-in: nothing until the owner has really been away', () {
    expect(run(const Duration(hours: 1), rssi: -50), isEmpty);
    expect(run(const Duration(minutes: 5), rssi: -50), isEmpty); // parked, still inside
    expect(run(const Duration(minutes: 2)), [TrialEventKind.armed]); // walked away
    expect(run(const Duration(minutes: 1), rssi: -50), [TrialEventKind.wouldUnlock]);
  });

  test('passing by without getting close is logged once per return', () {
    run(const Duration(minutes: 2));
    expect(run(const Duration(seconds: 30), rssi: -75), isEmpty);
    expect(run(const Duration(minutes: 5)), [TrialEventKind.seenNotClose]);
    expect(run(const Duration(seconds: 30), rssi: -75), isEmpty);
    expect(run(const Duration(minutes: 5)), [TrialEventKind.seenNotClose]);
  });

  test('in range for 10 min but never close: logged once, also after leaving', () {
    run(const Duration(minutes: 2));
    expect(run(const Duration(minutes: 30), rssi: -75), [TrialEventKind.seenNotClose]);
    expect(run(const Duration(minutes: 5)), isEmpty);
  });

  test('without a stand-in it only stays alive', () {
    trial = GuardTrial(config: config(address: null), clock: () => now);
    expect(run(const Duration(hours: 1), rssi: -50), isEmpty);
    expect(trial.log.events, isEmpty);
  });

  test('other devices are ignored, address case is not', () {
    run(const Duration(minutes: 2));
    expect(run(const Duration(minutes: 1), rssi: -50, address: '11:11:11:11:11:11'), isEmpty);
    expect(run(const Duration(minutes: 1), rssi: -50, address: _standIn.toLowerCase()),
        [TrialEventKind.wouldUnlock]);
  });

  test('paused sampling is not time away', () {
    expect(run(const Duration(minutes: 10), paused: true), isEmpty);
  });

  test('a stand-in is steady once seen again 20 min after it was picked', () {
    final c = config();
    TrialLog seenAfter(int minutes) => TrialLog(lastSeenAt: c.pickedAt!.add(Duration(minutes: minutes)));
    expect(standInIsSteady(c, const TrialLog()), isFalse);
    expect(standInIsSteady(c, seenAfter(19)), isFalse);
    expect(standInIsSteady(c, seenAfter(20)), isTrue);
  });

  test('config and log survive storage; damaged data does not stop the guard', () {
    run(const Duration(minutes: 2));
    run(const Duration(minutes: 1), rssi: -50);
    final c = TrialConfig.tryParse(jsonEncode(trial.config.toJson()))!;
    expect(c.standInAddress, _standIn);
    expect(c.standInName, 'Pilot');
    expect(c.pickedAt, trial.config.pickedAt);
    final log = TrialLog.fromJson(jsonDecode(jsonEncode(trial.log.toJson())));
    expect(log.events.map((e) => e.kind), trial.log.events.map((e) => e.kind));
    expect(log.lastSeenAt, trial.log.lastSeenAt);

    for (final junk in [null, '', '{bad', '[]', '{}']) {
      expect(TrialConfig.tryParse(junk), isNull, reason: '$junk');
    }
    for (final junk in [null, 'x', 3, {'events': 3}, {'events': [1, {'t': 'x', 'k': 'armed'}]}]) {
      expect(TrialLog.fromJson(junk).events, isEmpty, reason: '$junk');
    }
  });

  test('the log keeps the newest 200 events', () {
    for (var i = 0; i < 130; i++) {
      run(const Duration(minutes: 2));
      run(const Duration(seconds: 20), rssi: -50);
    }
    expect(trial.log.events, hasLength(200));
    expect(trial.log.events.last.kind, TrialEventKind.wouldUnlock);
  });

  test('never runs next to a watched car', () {
    expect(trialMayRun(anyCarWatched: true, config: config()), isFalse);
    expect(trialMayRun(anyCarWatched: false, config: null), isFalse);
    expect(trialMayRun(anyCarWatched: false, config: config()), isTrue);
  });

  test('sealed off: it has no way to connect or to run a script', () {
    final src = File('lib/services/guard_trial.dart').readAsStringSync();
    for (final word in ['wican_ble_http', 'flutter_blue_plus', 'runBerryScript', 'WicanLink', 'connect(', 'veh_']) {
      expect(src, isNot(contains(word)), reason: word);
    }
  });

  test('the stand-in never leaves the phone in a backup or a shared setup', () {
    for (final f in ['app_backup', 'vehicle_share_codec', 'storage_service']) {
      final src = File('lib/services/$f.dart').readAsStringSync();
      expect(src, isNot(contains('guard_trial')), reason: f);
      expect(src, isNot(contains('kStoreGuardTrial')), reason: f);
    }
  });
}
