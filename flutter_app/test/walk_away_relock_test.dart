import 'package:flutter_test/flutter_test.dart';
import 'package:wican_auto_key/models/vehicle_profile.dart';
import 'package:wican_auto_key/services/walk_away_relock.dart';

void main() {
  group('WalkAwayRelockGuard (turned back after unlock)', () {
    late DateTime now;
    WalkAwayRelockGuard build([ProximityConfig? cfg]) => WalkAwayRelockGuard(
          config: cfg ?? const ProximityConfig(enabled: true),
          clock: () => now,
        );

    setUp(() => now = DateTime(2026, 12, 20, 22, 0, 0));

    RelockDecision feed(WalkAwayRelockGuard g, int? rssi) {
      final d = g.onSample(rssi: rssi);
      now = now.add(const Duration(seconds: 2));
      return d;
    }

    test('does nothing until an unlock was sent', () {
      final g = build();
      for (var i = 0; i < 10; i++) {
        expect(feed(g, -95), RelockDecision.none);
      }
      expect(g.isWatching, isFalse);
    });

    test('locks once after a confirmed fade, then stops watching', () {
      final g = build()..armAfterUnlock();
      expect(feed(g, -60), RelockDecision.none); // at the door
      expect(feed(g, -70), RelockDecision.none);
      // Walking back toward the building.
      final decisions = [for (final r in [-80, -84, -86, -88, -90]) feed(g, r)];
      expect(decisions, contains(RelockDecision.relockNow));
      expect(decisions.where((d) => d == RelockDecision.relockNow), hasLength(1));
      expect(g.isWatching, isFalse);
      expect(feed(g, -95), RelockDecision.none, reason: 'one shot per unlock');
    });

    test('a single RF dip while standing at the door never locks', () {
      final g = build()..armAfterUnlock();
      for (final r in [-58, -60, -95, -59, -61, -96, -60, -58]) {
        expect(feed(g, r), isNot(RelockDecision.relockNow));
      }
    });

    test('sitting in the car for the whole window expires quietly', () {
      final g = build(const ProximityConfig(enabled: true, walkAwayRelockWindowSeconds: 60))
        ..armAfterUnlock();
      for (var i = 0; i < 40; i++) {
        expect(feed(g, -55), RelockDecision.none);
      }
      expect(g.isWatching, isFalse);
      // Leaving much later is a normal walk away, not a relock case.
      for (var i = 0; i < 6; i++) {
        expect(feed(g, null), RelockDecision.none);
      }
    });

    test('unseen samples count as fading (link about to drop)', () {
      final g = build()..armAfterUnlock();
      feed(g, -65);
      final ds = [for (var i = 0; i < 4; i++) feed(g, null)];
      expect(ds, contains(RelockDecision.relockNow));
    });

    test('a lock command cancels the watch', () {
      final g = build()..armAfterUnlock();
      g.cancel();
      for (var i = 0; i < 6; i++) {
        expect(feed(g, -95), RelockDecision.none);
      }
    });

    test('disabled setting or disabled guard never arms', () {
      final off = build(const ProximityConfig(enabled: true, walkAwayRelock: false))..armAfterUnlock();
      final guardOff = build(const ProximityConfig(enabled: false))..armAfterUnlock();
      for (var i = 0; i < 6; i++) {
        expect(feed(off, -95), RelockDecision.none);
        expect(feed(guardOff, -95), RelockDecision.none);
      }
    });

    test('turning the setting off mid-watch cancels it', () {
      final g = build()..armAfterUnlock();
      g.updateConfig(const ProximityConfig(enabled: true, walkAwayRelock: false));
      expect(g.isWatching, isFalse);
    });

    test('fade threshold always stays below the doorstep threshold', () {
      final g = build(const ProximityConfig(
        enabled: true,
        unlockRssiDbm: -62,
        walkAwayLockRssiDbm: -60, // misconfigured: above the doorstep threshold
      ));
      expect(g.fadeThresholdDbm, -70);
      g.armAfterUnlock();
      for (var i = 0; i < 6; i++) {
        expect(feed(g, -64), RelockDecision.none, reason: 'standing at the door');
      }
    });

    test('the driver-door probe counts as an unlock, so Lock me in and relock follow it', () {
      expect(WalkAwayRelockGuard.isUnlockScript('veh_probe_driver_door', const ProximityConfig()), isTrue);
    });

    test('classifies lock and unlock scripts', () {
      const cfg = ProximityConfig(unlockScriptName: 'veh_unlock_driver');
      expect(WalkAwayRelockGuard.isUnlockScript('veh_unlock_safe', cfg), isTrue);
      expect(WalkAwayRelockGuard.isUnlockScript('veh_unlock', cfg), isTrue);
      expect(WalkAwayRelockGuard.isUnlockScript('veh_unlock_driver', cfg), isTrue);
      expect(WalkAwayRelockGuard.isUnlockScript('veh_lights', cfg), isFalse);
      expect(WalkAwayRelockGuard.isLockScript('veh_lock'), isTrue);
    });
  });

  group('ProximityConfig relock fields', () {
    test('default on and round-trip through JSON', () {
      const cfg = ProximityConfig(walkAwayLockRssiDbm: -80, walkAwayRelockWindowSeconds: 120);
      final back = ProximityConfig.fromJson(cfg.toJson());
      expect(back.walkAwayRelock, isTrue);
      expect(back.lockMeInPrompt, isTrue);
      expect(back.walkAwayLockRssiDbm, -80);
      expect(back.walkAwayRelockWindowSeconds, 120);
    });

    test('profiles saved before this feature get safe defaults', () {
      final legacy = ProximityConfig.fromJson({'enabled': true, 'unlockRssiDbm': -62});
      expect(legacy.walkAwayRelock, isTrue);
      expect(legacy.walkAwayLockRssiDbm, -78);
      expect(legacy.walkAwayRelockWindowSeconds, 180);
      expect(legacy.lockMeInPrompt, isTrue);
    });
  });
}
