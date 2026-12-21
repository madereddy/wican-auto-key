// SPDX-License-Identifier: MPL-2.0
//
// Low-12 V warning while the app is closed (Android walk-up guard).
//
// The guard already reads the 12 V battery at every walk-up (the voltage
// interlock, `GET /api/battery`). That reading is the best resting reading
// there is, and it is taken while the app may be closed, so nobody would see
// the battery card turn amber. After each reading the guard puts the car's
// stored log together with the readings it buffered, runs [analyzeBattery],
// and asks [decideBackgroundBatteryWarning] whether to post a notification.
// No Bluetooth traffic is ever added for this.
//
// Pure Dart, no I/O (test/background_battery_warning_test.dart).
import 'dart:convert';

import '../models/vehicle_profile.dart';
import 'battery_drain_tracker.dart';

/// Guard-side memory of the last warning per car (flutter_foreground_task data).
const String kStoreBatteryWarned = 'battery_warned_json';

/// The same warning is not repeated sooner than this (one walk-up a day
/// already shows it every morning; more would be nagging).
const Duration kBatteryWarnRepeatAfter = Duration(hours: 20);

/// How bad a warning is; a worse one is shown at once, whatever the repeat
/// timer says.
int batteryWarnSeverity(BatteryReport r) {
  if (!r.warn) return 0;
  switch (r.level) {
    case BatteryLevel.critical:
      return 3;
    case BatteryLevel.low:
      return 2;
    default:
      return 1; // draining fast / WiCAN sleeps soon
  }
}

class BatteryWarnMemo {
  final int severity;
  final DateTime at;
  const BatteryWarnMemo(this.severity, this.at);
}

Map<String, BatteryWarnMemo> parseBatteryWarnMemos(String? raw) {
  if (raw == null || raw.isEmpty) return {};
  try {
    final j = jsonDecode(raw);
    if (j is! Map) return {};
    final out = <String, BatteryWarnMemo>{};
    j.forEach((k, v) {
      if (v is Map && v['s'] is int) {
        final at = DateTime.tryParse('${v['t']}');
        if (at != null) out['$k'] = BatteryWarnMemo(v['s'] as int, at.toLocal());
      }
    });
    return out;
  } catch (_) {
    return {};
  }
}

String encodeBatteryWarnMemos(Map<String, BatteryWarnMemo> memos) => jsonEncode({
      for (final e in memos.entries) e.key: {'s': e.value.severity, 't': e.value.at.toUtc().toIso8601String()},
    });

class BackgroundBatteryDecision {
  /// Post this notification, or null for none.
  final ({String title, String text})? notice;

  /// The memo to store for the car (null: forget it, the battery recovered).
  final BatteryWarnMemo? memo;

  const BackgroundBatteryDecision(this.notice, this.memo);
}

/// The car's log as the guard sees it: the stored log plus the readings the
/// guard buffered for this car and the app has not taken in yet.
BatteryLog guardBatteryLog(
  BatteryLog stored,
  String vehicleId,
  List<({String vehicleId, VoltageSample sample})> buffered,
  DateTime now,
) {
  var log = stored;
  for (final b in buffered) {
    if (b.vehicleId == vehicleId) log = log.add(b.sample, now: now);
  }
  return log;
}

/// Whether to warn about [vehicle]'s battery now, given its [report] and the
/// [last] warning shown for it.
BackgroundBatteryDecision decideBackgroundBatteryWarning(
  VehicleProfile vehicle,
  BatteryReport report,
  BatteryWarnMemo? last,
  DateTime now,
) {
  final severity = batteryWarnSeverity(report);
  if (severity == 0) {
    // Charging, healthy or unknown. Charging says nothing about the battery
    // at rest, so keep the memo then; otherwise it recovered: forget it, so
    // the next fall warns again at once.
    final keep = report.level == BatteryLevel.charging || report.level == BatteryLevel.unknown;
    return BackgroundBatteryDecision(null, keep ? last : null);
  }
  final due = last == null || severity > last.severity || now.difference(last.at) >= kBatteryWarnRepeatAfter;
  if (!due) return BackgroundBatteryDecision(null, last);
  final rest = report.resting?.volts;
  return BackgroundBatteryDecision(
    (
      title: '${vehicle.displayName} 12V battery: ${report.headline}'
          '${rest != null ? ' (${rest.toStringAsFixed(2)} V)' : ''}',
      text: report.detail,
    ),
    BatteryWarnMemo(severity, now),
  );
}

/// Stable Android notification id per car (separate from the guard's own
/// notification, so a warning never hides the Lock me in buttons).
int batteryNotificationId(String vehicleId) {
  var h = 0;
  for (final c in vehicleId.codeUnits) {
    h = (h * 31 + c) & 0x3fffffff;
  }
  return 20000 + (h % 10000);
}
