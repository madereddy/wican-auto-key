import 'package:flutter_test/flutter_test.dart';
import 'package:wican_auto_key/models/vehicle_profile.dart';
import 'package:wican_auto_key/services/proximity_engine.dart';

void main() {
  group('ProximityEngine Dark-Lot Safety Invariants', () {
    test('Never unlocks immediately while user is still near car; requires full away-cooldown', () {
      var now = DateTime(2026, 12, 20, 21, 0, 0);
      final engine = ProximityEngine(
        config: const ProximityConfig(
          enabled: true,
          unlockRssiDbm: -62,
          awayCooldownSeconds: 90,
          requiredConfirmSamples: 3,
        ),
        clock: () => now,
      );

      // Standing right next to car right after enabling -> stays in cooldown
      for (var i = 0; i < 5; i++) {
        final eval = engine.onScanSample(rssi: -55);
        expect(eval.state, ProximityState.cooldownWaitingAway);
        expect(eval.trigger, ProximityTrigger.none);
        now = now.add(const Duration(seconds: 4));
      }

      // Walk away for 60s (< 90s cooldown) -> still not armed
      engine.onScanSample(rssi: null);
      now = now.add(const Duration(seconds: 60));
      var eval = engine.onScanSample(rssi: null);
      expect(eval.state, ProximityState.cooldownWaitingAway);

      // Stay away another 35s (total 95s >= 90s) -> armed!
      now = now.add(const Duration(seconds: 35));
      eval = engine.onScanSample(rssi: null);
      expect(eval.state, ProximityState.armedAway);
    });

    test('Rejects a single RF reflection spike across a dark parking lot', () {
      final now = DateTime(2026, 12, 20, 21, 15, 0);
      final engine = ProximityEngine(
        config: const ProximityConfig(
          enabled: true,
          unlockRssiDbm: -62,
          requiredConfirmSamples: 3,
        ),
        clock: () => now,
        startArmedAway: true,
      );

      // Far away readings + single noisy spike to -58 dBm
      expect(engine.onScanSample(rssi: -78).trigger, ProximityTrigger.none);
      expect(engine.onScanSample(rssi: -76).trigger, ProximityTrigger.none);
      expect(engine.onScanSample(rssi: -58).trigger, ProximityTrigger.none);
      expect(engine.onScanSample(rssi: -75).trigger, ProximityTrigger.none);
    });

    test('Fires Stage 1 welcome lights at outer range, then Stage 2 doorstep unlock, then enters cooldown', () {
      final now = DateTime(2026, 12, 20, 21, 30, 0);
      final engine = ProximityEngine(
        config: const ProximityConfig(
          enabled: true,
          stage1WelcomeLights: true,
          welcomeLightsRssiDbm: -74,
          unlockRssiDbm: -62,
          requiredConfirmSamples: 3,
        ),
        clock: () => now,
        startArmedAway: true,
      );

      // Outer approach (~12 ft) -> fires Stage 1 welcome lights ONCE
      final s1 = engine.onScanSample(rssi: -72);
      expect(s1.trigger, ProximityTrigger.stage1WelcomeLights);

      // Second reading at outer range does NOT re-fire welcome lights
      expect(engine.onScanSample(rssi: -70).trigger, ProximityTrigger.none);

      // Reaching doorstep (~4 ft): requires 3 consecutive samples above -62 dBm avg
      // Window builds up: [-70, -58] avg -64 (no), [-70, -58, -56] avg -61.3 (hit 1),
      // [-58, -56, -57] avg -57.0 (hit 2), [-56, -57, -58] avg -57.0 (hit 3 -> UNLOCK!)
      expect(engine.onScanSample(rssi: -58).trigger, ProximityTrigger.none);
      expect(engine.onScanSample(rssi: -56).trigger, ProximityTrigger.none);
      expect(engine.onScanSample(rssi: -57).trigger, ProximityTrigger.none);

      final unlockEval = engine.onScanSample(rssi: -58);
      expect(unlockEval.trigger, ProximityTrigger.stage2DoorstepUnlock);
      expect(unlockEval.state, ProximityState.cooldownWaitingAway);

      // Subsequent doorstep readings must NOT double-fire unlock
      expect(engine.onScanSample(rssi: -55).trigger, ProximityTrigger.none);
    });

    test('Respects Tap-to-Confirm mode when enabled for unfamiliar locations', () {
      final engine = ProximityEngine(
        config: const ProximityConfig(
          enabled: true,
          unlockRssiDbm: -62,
          requiredConfirmSamples: 2,
          requireTapConfirmation: true,
        ),
        startArmedAway: true,
      );

      expect(engine.onScanSample(rssi: -58).trigger, ProximityTrigger.none);
      final eval = engine.onScanSample(rssi: -57);
      expect(eval.trigger, ProximityTrigger.stage2RequestTapConfirmation);
    });
  });
}
