// SPDX-License-Identifier: MPL-2.0
//
// 12 V drain tracker. Walk-up needs the WiCAN awake while parked (sleep
// voltage lowered to ~12.2 V, berry_scripts/<pack>/README.md), which costs
// battery. Every 12 V reading the app gets (connect, telemetry, bring-up, the
// walk-up guard's voltage interlock) is logged per car; this file turns the
// log into: how charged the battery is at rest, how fast it is falling while
// parked, and how long until the WiCAN sleeps (walk-up stops) or the car may
// not start.
//
// Pure Dart, no I/O: everything here is unit tested
// (test/battery_drain_tracker_test.dart).
import 'dart:math' as math;

enum VoltageSource { connect, telemetry, bringup, walkUp }

class VoltageSample {
  final DateTime at;
  final double volts;
  final VoltageSource source;

  const VoltageSample(this.at, this.volts, this.source);

  Map<String, dynamic> toJson() => {
        't': at.toUtc().toIso8601String(),
        'v': volts,
        's': source.name,
      };

  static VoltageSample? fromJson(Object? j) {
    if (j is! Map) return null;
    final t = DateTime.tryParse('${j['t']}');
    final v = j['v'];
    if (t == null || v is! num) return null;
    final s = VoltageSource.values.where((e) => e.name == j['s']).firstOrNull ?? VoltageSource.connect;
    return VoltageSample(t.toLocal(), v.toDouble(), s);
  }
}

/// Voltages that matter for a 12 V lead-acid battery and the WiCAN.
class BatteryThresholds {
  /// At or above: the alternator is charging (engine running) — not a rest reading.
  final double charging;

  /// At or above (at rest): well charged.
  final double good;

  /// Below [good] down to here: fine, but drive soon if it keeps falling.
  final double fair;

  /// The WiCAN's sleep voltage: below it the WiCAN sleeps and walk-up stops.
  final double wicanSleep;

  /// Below: the car may not start (about 25 % charge at rest, less when cold).
  final double critical;

  const BatteryThresholds({
    this.charging = 13.2,
    this.good = 12.45,
    this.fair = 12.3,
    this.wicanSleep = 12.2,
    this.critical = 12.0,
  });
}

/// One car's 12 V readings, oldest first.
class BatteryLog {
  static const int maxSamples = 400;
  static const Duration keepFor = Duration(days: 45);

  /// A reading this close to the previous one, and within [minStep] of it,
  /// adds nothing (telemetry reports every second while driving).
  static const Duration minGap = Duration(minutes: 15);
  static const double minStep = 0.05;

  final List<VoltageSample> samples;

  const BatteryLog([this.samples = const []]);

  bool get isEmpty => samples.isEmpty;

  /// The log with [s] added (in time order), near-duplicates and implausible
  /// readings skipped, old and excess readings dropped.
  BatteryLog add(VoltageSample s, {DateTime? now}) {
    if (s.volts < 6 || s.volts > 16.5) return this; // not a 12 V reading
    final list = List<VoltageSample>.of(samples);
    final prev = list.lastWhereOrNull((p) => !p.at.isAfter(s.at));
    if (prev != null &&
        s.at.difference(prev.at) < minGap &&
        (s.volts - prev.volts).abs() < minStep &&
        _charging(prev) == _charging(s)) {
      return this;
    }
    list
      ..add(s)
      ..sort((a, b) => a.at.compareTo(b.at));
    final cutoff = (now ?? s.at).subtract(keepFor);
    list.removeWhere((p) => p.at.isBefore(cutoff));
    final over = list.length - maxSamples;
    if (over > 0) list.removeRange(0, over);
    return BatteryLog(List.unmodifiable(list));
  }

  static bool _charging(VoltageSample s) => s.volts >= const BatteryThresholds().charging;

  List<Map<String, dynamic>> toJson() => samples.map((s) => s.toJson()).toList();

  static BatteryLog fromJson(Object? j) {
    if (j is! List) return const BatteryLog();
    final list = j.map(VoltageSample.fromJson).whereType<VoltageSample>().toList()
      ..sort((a, b) => a.at.compareTo(b.at));
    return BatteryLog(List.unmodifiable(list));
  }
}

enum BatteryLevel { unknown, charging, good, fair, low, critical }

class BatteryReport {
  final BatteryLevel level;

  /// Newest reading of any kind.
  final VoltageSample? latest;

  /// Newest reading at rest (engine off), or null.
  final VoltageSample? resting;

  /// When the engine was last seen running (charging voltage), if logged.
  final DateTime? lastCharging;

  /// Fall of the resting voltage in V/day since the car was parked, or null
  /// while there is not enough parked history ([BatteryDrain.minSpan]).
  final double? drainPerDay;

  /// Days until the resting voltage reaches the WiCAN's sleep voltage at
  /// [drainPerDay], or null when unknown or not falling.
  final double? daysToWicanSleep;

  /// Short status for the 12 V card.
  final String headline;

  /// One or two sentences for the battery sheet.
  final String detail;

  /// Show a warning (amber card, toast).
  final bool warn;

  const BatteryReport({
    required this.level,
    this.latest,
    this.resting,
    this.lastCharging,
    this.drainPerDay,
    this.daysToWicanSleep,
    required this.headline,
    required this.detail,
    required this.warn,
  });
}

class BatteryDrain {
  /// Readings this soon after the engine stopped still carry surface charge
  /// (they read high, then sag for hours): left out of the drain rate.
  static const Duration settle = Duration(hours: 2);

  /// A drain rate needs parked readings at least this far apart...
  static const Duration minSpan = Duration(hours: 6);

  /// ...and at least this many of them.
  static const int minSamples = 3;

  /// Falling faster than this while parked is not normal (a healthy car with
  /// a WiCAN awake loses a few hundredths of a volt per day).
  static const double abnormalPerDay = 0.15;

  /// Warn when the WiCAN is expected to sleep within this many days.
  static const double warnDays = 3;
}

/// Reads [log] as of [now].
BatteryReport analyzeBattery(BatteryLog log, DateTime now,
    {BatteryThresholds t = const BatteryThresholds()}) {
  if (log.isEmpty) {
    return const BatteryReport(
      level: BatteryLevel.unknown,
      headline: 'No reading yet',
      detail: 'The app logs the 12 V battery each time it talks to the WiCAN.',
      warn: false,
    );
  }
  final samples = log.samples;
  final latest = samples.last;
  final lastChargingSample = samples.lastWhereOrNull((s) => s.volts >= t.charging);
  final lastCharging = lastChargingSample?.at;

  // The current parked period: readings after the engine was last seen running.
  final parked = samples
      .where((s) => s.volts < t.charging && (lastCharging == null || s.at.isAfter(lastCharging)))
      .toList();
  final resting = parked.lastOrNull;

  if (latest.volts >= t.charging) {
    return BatteryReport(
      level: BatteryLevel.charging,
      latest: latest,
      resting: resting,
      lastCharging: lastCharging,
      headline: 'Charging',
      detail: 'The engine is running (${_v(latest.volts)}). Resting voltage is read once the car is parked.',
      warn: false,
    );
  }

  // Drain rate over the settled part of the parked period.
  final settled = lastCharging == null
      ? parked
      : parked.where((s) => s.at.difference(lastCharging) >= BatteryDrain.settle).toList();
  double? perDay;
  if (settled.length >= BatteryDrain.minSamples &&
      settled.last.at.difference(settled.first.at) >= BatteryDrain.minSpan) {
    perDay = -_slopePerDay(settled);
  }
  double? daysToSleep;
  final rest = resting!.volts;
  if (perDay != null && perDay > 0.005) {
    daysToSleep = rest <= t.wicanSleep ? 0 : (rest - t.wicanSleep) / perDay;
  }

  final BatteryLevel level;
  if (rest < t.critical) {
    level = BatteryLevel.critical;
  } else if (rest < t.fair) {
    level = BatteryLevel.low;
  } else if (rest < t.good) {
    level = BatteryLevel.fair;
  } else {
    level = BatteryLevel.good;
  }

  final fastDrain = perDay != null && perDay >= BatteryDrain.abnormalPerDay;
  final sleepSoon = daysToSleep != null && daysToSleep < BatteryDrain.warnDays;
  final warn = level == BatteryLevel.low || level == BatteryLevel.critical || fastDrain || sleepSoon;

  final rate = perDay == null
      ? null
      : (perDay > 0.005 ? 'falling ${perDay.toStringAsFixed(2)} V/day while parked' : 'steady while parked');
  final String headline;
  final parts = <String>[];
  switch (level) {
    case BatteryLevel.critical:
      headline = 'Very low — may not start';
      parts.add('${_v(rest)} at rest is about a quarter charged or less. Start the car or charge the battery'
          '${rest < t.wicanSleep ? '; the WiCAN is asleep below ${_v(t.wicanSleep)}, so walk-up is off.' : '.'}');
    case BatteryLevel.low:
      headline = rest < t.wicanSleep ? 'Low — walk-up asleep' : 'Low — drive soon';
      parts.add(rest < t.wicanSleep
          ? '${_v(rest)} at rest is below the WiCAN sleep voltage (${_v(t.wicanSleep)}): walk-up stops until the car is driven.'
          : '${_v(rest)} at rest. Drive the car for 20 minutes or more soon.');
    case BatteryLevel.fair:
      headline = 'OK';
      parts.add('${_v(rest)} at rest: fine, but not fully charged.');
    case BatteryLevel.good:
      headline = 'Healthy';
      parts.add('${_v(rest)} at rest: well charged.');
    case BatteryLevel.unknown:
    case BatteryLevel.charging:
      headline = '';
  }
  if (rest < t.wicanSleep && (level == BatteryLevel.good || level == BatteryLevel.fair)) {
    parts.add('This WiCAN is set to sleep below ${_v(t.wicanSleep)}, so it sleeps (and walk-up stops) at this '
        'voltage. For walk-up, set its sleep voltage near 12.2 V.');
  }
  if (rate != null) parts.add('Resting voltage is $rate.');
  if (daysToSleep != null && rest > t.wicanSleep) {
    parts.add('At this rate the WiCAN sleeps (walk-up stops) in about ${_days(daysToSleep)}.');
  }
  if (fastDrain) {
    parts.add('That is faster than normal: something may be drawing power while parked '
        '(an interior light, an accessory, or the WiCAN never sleeping).');
  }
  if (perDay == null && lastCharging != null && now.difference(lastCharging) < BatteryDrain.minSpan) {
    parts.add('The drain rate shows once the car has been parked for a few hours.');
  }

  return BatteryReport(
    level: level,
    latest: latest,
    resting: resting,
    lastCharging: lastCharging,
    drainPerDay: perDay,
    daysToWicanSleep: daysToSleep,
    headline: fastDrain && !_warnLevel(level) ? 'Draining fast' : (sleepSoon && !_warnLevel(level) ? 'Walk-up stops soon' : headline),
    detail: parts.join(' '),
    warn: warn,
  );
}

bool _warnLevel(BatteryLevel l) => l == BatteryLevel.low || l == BatteryLevel.critical;

/// Least-squares slope of volts over time, in V/day.
double _slopePerDay(List<VoltageSample> s) {
  final t0 = s.first.at;
  final xs = s.map((p) => p.at.difference(t0).inSeconds / 86400.0).toList();
  final ys = s.map((p) => p.volts).toList();
  final n = s.length;
  final mx = xs.reduce((a, b) => a + b) / n;
  final my = ys.reduce((a, b) => a + b) / n;
  var num = 0.0;
  var den = 0.0;
  for (var i = 0; i < n; i++) {
    num += (xs[i] - mx) * (ys[i] - my);
    den += math.pow(xs[i] - mx, 2);
  }
  return den == 0 ? 0 : num / den;
}

String _v(double v) => '${v.toStringAsFixed(2)} V';

String _days(double d) {
  if (d < 1) return 'less than a day';
  final r = d.round();
  return r == 1 ? '1 day' : '$r days';
}

extension<T> on List<T> {
  T? lastWhereOrNull(bool Function(T) test) {
    for (var i = length - 1; i >= 0; i--) {
      if (test(this[i])) return this[i];
    }
    return null;
  }
}
