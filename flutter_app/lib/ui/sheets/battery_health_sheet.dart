// SPDX-License-Identifier: MPL-2.0
//
// 12 V battery sheet: resting voltage, drain while parked, days until the
// WiCAN sleeps, and the last 14 days of readings.
import 'package:flutter/material.dart';

import '../../models/vehicle_profile.dart';
import '../../services/battery_drain_tracker.dart';
import '../theme/app_theme.dart';

Future<void> showBatteryHealthSheet({
  required BuildContext context,
  required String vehicleName,
  required BatteryLog log,
  required double wicanSleepVolts,
  required ValueChanged<double> onSleepVoltsChanged,
  required Future<void> Function() onClear,
  DateTime? now,
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    builder: (ctx) => BatteryHealthSheet(
      vehicleName: vehicleName,
      log: log,
      wicanSleepVolts: wicanSleepVolts,
      onSleepVoltsChanged: onSleepVoltsChanged,
      onClear: onClear,
      now: now ?? DateTime.now(),
    ),
  );
}

Color batteryAccent(BatteryReport r) {
  if (r.level == BatteryLevel.critical) return AppColors.danger;
  if (r.warn) return AppColors.amber;
  if (r.level == BatteryLevel.charging) return AppColors.link;
  if (r.level == BatteryLevel.unknown) return AppColors.textSecondary;
  return AppColors.armed;
}

class BatteryHealthSheet extends StatefulWidget {
  final String vehicleName;
  final BatteryLog log;

  /// This car's WiCAN sleep voltage ([VehicleProfile.wicanSleepVolts]).
  final double wicanSleepVolts;
  final ValueChanged<double> onSleepVoltsChanged;
  final Future<void> Function() onClear;
  final DateTime now;

  const BatteryHealthSheet({
    super.key,
    required this.vehicleName,
    required this.log,
    this.wicanSleepVolts = VehicleProfile.defaultWicanSleepVolts,
    required this.onSleepVoltsChanged,
    required this.onClear,
    required this.now,
  });

  static const chartDays = 14;

  @override
  State<BatteryHealthSheet> createState() => _BatteryHealthSheetState();
}

class _BatteryHealthSheetState extends State<BatteryHealthSheet> {
  late double _sleepV = widget.wicanSleepVolts;

  BatteryLog get log => widget.log;
  DateTime get now => widget.now;
  static const chartDays = BatteryHealthSheet.chartDays;

  Future<void> _editSleepVolts() async {
    final picked = await showWicanSleepVoltsDialog(context, _sleepV);
    if (picked == null || !mounted) return;
    setState(() => _sleepV = picked);
    widget.onSleepVoltsChanged(picked);
  }

  @override
  Widget build(BuildContext context) {
    final t = BatteryThresholds(wicanSleep: _sleepV);
    final r = analyzeBattery(log, now, t: t);
    final accent = batteryAccent(r);
    final shown = r.level == BatteryLevel.charging ? r.latest : (r.resting ?? r.latest);
    final from = now.subtract(const Duration(days: chartDays));
    final points = log.samples.where((s) => s.at.isAfter(from)).toList();

    return DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.7,
      maxChildSize: 0.92,
      builder: (ctx, scroll) => ListView(
        controller: scroll,
        padding: const EdgeInsets.all(20),
        children: [
          Text('${widget.vehicleName} · 12V battery',
              style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w600)),
          const SizedBox(height: 16),
          Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Text(
                shown == null ? '—' : '${shown.volts.toStringAsFixed(2)} V',
                key: const Key('battery_volts'),
                style: TextStyle(fontSize: 40, fontWeight: FontWeight.w300, color: accent),
              ),
              const SizedBox(width: 12),
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Text(r.headline,
                    key: const Key('battery_headline'),
                    style: TextStyle(fontSize: 15, color: accent, fontWeight: FontWeight.w600)),
              ),
            ],
          ),
          if (shown != null)
            Text(
              '${r.level == BatteryLevel.charging ? 'Engine running' : 'At rest'} · read ${_ago(shown.at)}',
              style: const TextStyle(fontSize: 12, color: AppColors.textSecondary),
            ),
          const SizedBox(height: 14),
          Text(r.detail, key: const Key('battery_detail'), style: const TextStyle(fontSize: 14, height: 1.4)),
          const SizedBox(height: 18),
          Wrap(spacing: 10, runSpacing: 10, children: [
            _Stat(
              label: 'Drain while parked',
              value: r.drainPerDay == null
                  ? 'Not yet'
                  : (r.drainPerDay! > 0.005 ? '${r.drainPerDay!.toStringAsFixed(2)} V/day' : 'Steady'),
            ),
            _Stat(
              label: 'Walk-up left',
              value: r.daysToWicanSleep == null
                  ? '—'
                  : (r.daysToWicanSleep! < 1 ? '< 1 day' : '~${r.daysToWicanSleep!.round()} days'),
            ),
            _Stat(label: 'Last drive', value: r.lastCharging == null ? 'Not seen' : _ago(r.lastCharging!)),
          ]),
          const SizedBox(height: 12),
          ListTile(
            key: const Key('wican_sleep_volts'),
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.bedtime_outlined),
            title: Text('WiCAN sleep voltage: ${_sleepV.toStringAsFixed(1)} V'),
            subtitle: const Text('Must match the setting on this car\'s WiCAN. The app only reads it.'),
            trailing: const Icon(Icons.chevron_right),
            onTap: _editSleepVolts,
          ),
          const SizedBox(height: 20),
          const Text('Last $chartDays days', style: TextStyle(fontSize: 13, color: AppColors.textSecondary)),
          const SizedBox(height: 8),
          SizedBox(
            height: 150,
            child: points.length < 2
                ? const Center(
                    child: Text('Not enough readings yet',
                        style: TextStyle(fontSize: 12, color: AppColors.textTertiary)))
                : CustomPaint(
                    key: const Key('battery_chart'),
                    painter: _VoltageChartPainter(points, from, now, t),
                    size: Size.infinite,
                  ),
          ),
          const SizedBox(height: 6),
          Text(
            'Dashed line: WiCAN sleep voltage (${t.wicanSleep.toStringAsFixed(1)} V). '
            'Readings come from connecting, live data, bring-up and the walk-up guard\'s voltage check. '
            'A cold battery reads lower; a reading just after driving reads high for a couple of hours.',
            style: const TextStyle(fontSize: 11, color: AppColors.textTertiary, height: 1.4),
          ),
          const SizedBox(height: 16),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton(
              onPressed: log.isEmpty
                  ? null
                  : () async {
                      await widget.onClear();
                      if (context.mounted) Navigator.of(context).pop();
                    },
              child: const Text('Clear history (after a new battery)'),
            ),
          ),
        ],
      ),
    );
  }

  String _ago(DateTime t) {
    final d = now.difference(t);
    if (d.inMinutes < 1) return 'just now';
    if (d.inMinutes < 60) return '${d.inMinutes} min ago';
    if (d.inHours < 48) return '${d.inHours} h ago';
    return '${d.inDays} days ago';
  }
}

class _Stat extends StatelessWidget {
  final String label;
  final String value;

  const _Stat({required this.label, required this.value});

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 150,
      padding: const EdgeInsets.all(12),
      decoration: glassCardDecoration(),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(label, style: const TextStyle(fontSize: 11, color: AppColors.textSecondary)),
        const SizedBox(height: 4),
        Text(value, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
      ]),
    );
  }
}

class _VoltageChartPainter extends CustomPainter {
  final List<VoltageSample> points;
  final DateTime from;
  final DateTime to;
  final BatteryThresholds t;

  _VoltageChartPainter(this.points, this.from, this.to, this.t);

  static const double vMin = 11.6;
  static const double vMax = 14.6;

  @override
  void paint(Canvas canvas, Size size) {
    double x(DateTime at) =>
        size.width * at.difference(from).inSeconds / to.difference(from).inSeconds.clamp(1, 1 << 31);
    double y(double v) => size.height * (1 - ((v.clamp(vMin, vMax) - vMin) / (vMax - vMin)));

    // WiCAN sleep line (dashed).
    final dash = Paint()
      ..color = AppColors.amber.withValues(alpha: 0.6)
      ..strokeWidth = 1;
    final sy = y(t.wicanSleep);
    for (double dx = 0; dx < size.width; dx += 8) {
      canvas.drawLine(Offset(dx, sy), Offset(dx + 4, sy), dash);
    }
    // Charging band.
    canvas.drawRect(
      Rect.fromLTRB(0, 0, size.width, y(t.charging)),
      Paint()..color = AppColors.link.withValues(alpha: 0.06),
    );

    // Resting readings joined within a parked period; charging readings as dots.
    final line = Paint()
      ..color = AppColors.armed
      ..strokeWidth = 2
      ..style = PaintingStyle.stroke;
    Path? path;
    for (final p in points) {
      final o = Offset(x(p.at), y(p.volts));
      if (p.volts >= t.charging) {
        if (path != null) canvas.drawPath(path, line);
        path = null;
        canvas.drawCircle(o, 2.5, Paint()..color = AppColors.link);
        continue;
      }
      if (path == null) {
        path = Path()..moveTo(o.dx, o.dy);
      } else {
        path.lineTo(o.dx, o.dy);
      }
      canvas.drawCircle(o, 2, Paint()..color = AppColors.armed);
    }
    if (path != null) canvas.drawPath(path, line);
  }

  @override
  bool shouldRepaint(covariant _VoltageChartPainter old) =>
      old.points != points || old.from != from || old.to != to || old.t.wicanSleep != t.wicanSleep;
}

/// Picks a WiCAN sleep voltage (0.1 V steps); null when cancelled.
Future<double?> showWicanSleepVoltsDialog(BuildContext context, double current) {
  var v = VehicleProfile.clampWicanSleepVolts(current);
  return showDialog<double>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setLocal) => AlertDialog(
        title: const Text('WiCAN sleep voltage'),
        content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('${v.toStringAsFixed(1)} V',
              key: const Key('sleep_volts_value'), style: const TextStyle(fontSize: 28, fontWeight: FontWeight.w300)),
          Slider(
            key: const Key('sleep_volts_slider'),
            value: v,
            min: VehicleProfile.minWicanSleepVolts,
            max: VehicleProfile.maxWicanSleepVolts,
            divisions: ((VehicleProfile.maxWicanSleepVolts - VehicleProfile.minWicanSleepVolts) * 10).round(),
            onChanged: (x) => setLocal(() => v = (x * 10).round() / 10),
          ),
          const Text(
            'Copy the sleep voltage from the WiCAN\'s settings page. Walk-up needs it awake while parked, '
            'so around 12.2 V is usual; the WiCAN default is 13.1 V, which sleeps soon after parking. '
            'This only changes what the app expects; it does not change the WiCAN.',
            style: TextStyle(fontSize: 12, color: AppColors.textSecondary, height: 1.4),
          ),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.of(ctx).pop(), child: const Text('Cancel')),
          TextButton(
            key: const Key('sleep_volts_save'),
            onPressed: () => Navigator.of(ctx).pop(v),
            child: const Text('Save'),
          ),
        ],
      ),
    ),
  );
}
