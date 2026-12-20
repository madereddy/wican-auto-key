import 'package:flutter_test/flutter_test.dart';
import 'package:wican_auto_key/models/telemetry_models.dart';
import 'package:wican_auto_key/services/accel_timer.dart';

void main() {
  group('AccelTimer (0-60 mph & 0-100 km/h)', () {
    test('Arms at full stop, starts on launch, records 0-30 split, completes at 60 mph, and saves best', () {
      final timer = AccelTimer();
      final t0 = DateTime(2026, 12, 20, 10, 0, 0);

      // Moving initially -> waitingForStop
      var run = timer.onSpeedSample(speedKmh: 30, timestamp: t0, units: UnitSystem.imperial);
      expect(run.state, AccelTimerState.waitingForStop);

      // Full stop -> armedAtStop
      run = timer.onSpeedSample(
        speedKmh: 0.0,
        timestamp: t0.add(const Duration(seconds: 2)),
        units: UnitSystem.imperial,
      );
      expect(run.state, AccelTimerState.armedAtStop);

      // Launch! (>= 2 km/h)
      final launch = t0.add(const Duration(seconds: 3));
      run = timer.onSpeedSample(speedKmh: 5.0, timestamp: launch, units: UnitSystem.imperial);
      expect(run.state, AccelTimerState.running);

      // Pass 30 mph (48.28 km/h) at 3.4s
      run = timer.onSpeedSample(
        speedKmh: 50.0,
        timestamp: launch.add(const Duration(milliseconds: 3400)),
        units: UnitSystem.imperial,
      );
      expect(run.state, AccelTimerState.running);
      expect(run.splitTime, const Duration(milliseconds: 3400));

      // Hit 60 mph (96.56 km/h) at 9.2s -> completed + best saved
      run = timer.onSpeedSample(
        speedKmh: 98.0,
        timestamp: launch.add(const Duration(milliseconds: 9200)),
        units: UnitSystem.imperial,
      );
      expect(run.state, AccelTimerState.completed);
      expect(run.finalTime, const Duration(milliseconds: 9200));
      expect(run.bestTime, const Duration(milliseconds: 9200));

      // Come to a stop again -> auto-rearms while preserving bestTime
      run = timer.onSpeedSample(
        speedKmh: 0.0,
        timestamp: launch.add(const Duration(seconds: 20)),
        units: UnitSystem.imperial,
      );
      expect(run.state, AccelTimerState.armedAtStop);
      expect(run.bestTime, const Duration(milliseconds: 9200));
    });

    test('Aborts and re-arms cleanly if driver stops mid-run', () {
      final timer = AccelTimer();
      final t0 = DateTime(2026, 12, 20, 10, 5, 0);
      timer.armNow();

      timer.onSpeedSample(speedKmh: 6.0, timestamp: t0, units: UnitSystem.metric);
      final aborted = timer.onSpeedSample(
        speedKmh: 0.0,
        timestamp: t0.add(const Duration(seconds: 2)),
        units: UnitSystem.metric,
      );
      expect(aborted.state, AccelTimerState.armedAtStop);
      expect(aborted.finalTime, isNull);
    });
  });
}
