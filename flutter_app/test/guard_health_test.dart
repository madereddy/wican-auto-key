// SPDX-License-Identifier: MPL-2.0
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:wican_auto_key/services/guard_health.dart';

void main() {
  late DateTime now;
  late GuardHealthRecorder r;

  setUp(() {
    now = DateTime.utc(2026, 12, 22, 7);
    r = GuardHealthRecorder(clock: () => now);
  });

  void tickFor(Duration d, {GuardHealthRecorder? on, bool bluetoothOn = true}) {
    final end = now.add(d);
    while (now.isBefore(end)) {
      now = now.add(const Duration(seconds: 2));
      (on ?? r).onTick(bluetoothOn: bluetoothOn);
    }
  }

  GuardHealthLog reload(GuardHealthLog log) => GuardHealthLog.fromJson(jsonDecode(jsonEncode(log.toJson())));

  test('an undisturbed hour: all of it running, no gap, no restart', () {
    r.onStart();
    tickFor(const Duration(hours: 1));
    final s = summarizeGuardHealth(r.log, now);
    expect(s.watched, const Duration(hours: 1));
    expect(s.running, const Duration(hours: 1));
    expect(s.longestGap, isNull);
    expect(s.starts, hasLength(1));
    expect(s.restarts, isEmpty);
    expect(s.lastAliveAt, now);
  });

  test('a killed guard shows as a gap and a restart', () {
    r.onStart();
    tickFor(const Duration(hours: 1));
    now = now.add(const Duration(minutes: 12));
    final r2 = GuardHealthRecorder(log: reload(r.log), clock: () => now)..onStart();
    final s = summarizeGuardHealth(r2.log, now);
    expect(s.longestGap, const Duration(minutes: 12));
    expect(s.running, const Duration(hours: 1));
    expect(s.starts, hasLength(2));
    expect(s.restarts, [now]);
  });

  test('a guard that is dead right now shows the gap before any restart', () {
    r.onStart();
    tickFor(const Duration(hours: 1));
    now = now.add(const Duration(minutes: 40));
    expect(summarizeGuardHealth(r.log, now).longestGap, const Duration(minutes: 40));
  });

  test('30 s between ticks is no gap, 31 s is', () {
    r.onStart();
    now = now.add(const Duration(seconds: 30));
    r.onTick(bluetoothOn: true);
    expect(summarizeGuardHealth(r.log, now).longestGap, isNull);
    now = now.add(const Duration(seconds: 31));
    r.onTick(bluetoothOn: true);
    expect(summarizeGuardHealth(r.log, now).longestGap, const Duration(seconds: 31));
  });

  test('time after a deliberate stop is neither a gap nor watched', () {
    r.onStart();
    tickFor(const Duration(hours: 1));
    final stoppedAt = now;
    now = now.add(const Duration(hours: 5));
    final off = summarizeGuardHealth(r.log, now, stoppedAt: stoppedAt);
    expect(off.longestGap, isNull);
    expect(off.watched, const Duration(hours: 1));

    final r2 = GuardHealthRecorder(log: reload(r.log), clock: () => now)..onStart(stoppedAt: stoppedAt);
    final s = summarizeGuardHealth(r2.log, now);
    expect(s.longestGap, isNull);
    expect(s.watched, const Duration(hours: 1));
    expect(s.restarts, isEmpty);
  });

  test('killed first, switched off later: only the time until the stop is a gap', () {
    r.onStart();
    tickFor(const Duration(hours: 1));
    now = now.add(const Duration(hours: 2));
    final stoppedAt = now;
    now = now.add(const Duration(hours: 3));
    final r2 = GuardHealthRecorder(log: r.log, clock: () => now)..onStart(stoppedAt: stoppedAt);
    expect(summarizeGuardHealth(r2.log, now).longestGap, const Duration(hours: 2));
  });

  test('Bluetooth off is counted, and is not a gap', () {
    r.onStart();
    tickFor(const Duration(minutes: 5));
    tickFor(const Duration(minutes: 10), bluetoothOn: false);
    tickFor(const Duration(minutes: 5));
    final s = summarizeGuardHealth(r.log, now);
    expect(s.bluetoothOff, const Duration(minutes: 10));
    expect(s.longestGap, isNull);
    expect(s.running, const Duration(minutes: 20));
  });

  test('only the last 24 h count, also when the guard has run for days', () {
    r.onStart();
    tickFor(const Duration(days: 8));
    final s = summarizeGuardHealth(r.log, now);
    expect(s.watched, const Duration(hours: 24));
    expect(s.running, const Duration(hours: 24));
    expect(s.starts, isEmpty);
  });

  test('entries older than 7 days are dropped, lists stay bounded', () {
    r.onStart();
    for (var i = 0; i < 700; i++) {
      now = now.add(const Duration(minutes: 1));
      r.onTick(bluetoothOn: true);
    }
    expect((r.log.toJson()['gaps'] as List), hasLength(500));
    now = now.add(const Duration(days: 8));
    r.onTick(bluetoothOn: true);
    expect((r.log.toJson()['gaps'] as List), hasLength(1));
  });

  test('a clock that jumps back gives no negative value', () {
    r.onStart();
    tickFor(const Duration(minutes: 10));
    now = now.subtract(const Duration(hours: 1));
    r.onTick(bluetoothOn: true);
    final s = summarizeGuardHealth(r.log, now);
    for (final d in [s.watched, s.running, s.bluetoothOff, s.longestGap ?? Duration.zero]) {
      expect(d.isNegative, isFalse);
    }
  });

  test('damaged data starts an empty log', () {
    for (final junk in ['junk', null, 3, <dynamic>[], {'gaps': 3}, {'gaps': [1, ['x', 'y']], 'starts': [null]}]) {
      final log = GuardHealthLog.fromJson(junk);
      expect(summarizeGuardHealth(log, now).watched, Duration.zero, reason: '$junk');
      expect(() => GuardHealthRecorder(log: log, clock: () => now)..onStart(), returnsNormally);
    }
  });

  test('saves on a start, a Bluetooth change and a gap, else once a minute', () {
    bool take() {
      final n = r.needsSave;
      if (n) r.markSaved();
      return n;
    }

    r.onStart();
    expect(take(), isTrue);
    var saves = 0;
    for (var i = 0; i < 30; i++) {
      now = now.add(const Duration(seconds: 2));
      r.onTick(bluetoothOn: true);
      if (take()) saves++;
    }
    expect(saves, 1);
    now = now.add(const Duration(seconds: 2));
    r.onTick(bluetoothOn: false);
    expect(take(), isTrue);
    now = now.add(const Duration(seconds: 40));
    r.onTick(bluetoothOn: false);
    expect(take(), isTrue);
  });

  test('failures and sightings are kept; failures at most once a minute', () {
    r.onStart();
    for (var i = 0; i < 60; i++) {
      now = now.add(const Duration(seconds: 2));
      r.onScanFailed();
      r.onLinkQueryFailed();
    }
    r.onCarSeen();
    final s = summarizeGuardHealth(reload(r.log), now);
    expect(s.failedScans, 2);
    expect(s.failedLinkQueries, 2);
    expect(s.lastSeenCarAt, now);
  });
}
