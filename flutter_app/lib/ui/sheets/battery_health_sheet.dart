// SPDX-License-Identifier: MPL-2.0
//
// 12 V battery sheet: resting voltage, drain while parked, days until the
// WiCAN sleeps, and the last 14 days of readings.
import 'package:flutter/material.dart';

import '../../services/battery_drain_tracker.dart';
import '../theme/app_theme.dart';

Future<void> showBatteryHealthSheet({
  required BuildContext context,
  required String vehicleName,
  required BatteryLog log,
  required Future<void> Function() onClear,
  DateTime? now,
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    builder: (ctx) => BatteryHealthSheet(
      vehicleName: vehicleName,
      log: log,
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

class BatteryHealthSheet extends StatelessWidget {
  final String vehicleName;
  final BatteryLog log;
  final Future<void> Function() onClear;
  final DateTime now;

  const BatteryHealthSheet({
    super.key,
    required this.vehicleName,
    required this.log,
    required this.onClear,
    required this.now,
  });

  static const chartDays = 14;

  @override
  Widget build(BuildContext context) {
    final r = analyzeBattery(log, now);
    final accent = batteryAccent(r);
    final shown = r.level == BatteryLevel.charging ? r.latest : (r.resting ?? r.latest);
    final from = now.subtract(const Duration(days: chartDays));
    final points = log.samples.where((s) => s.at.isAfter(from)).toList();
    const t = BatteryThresholds();

    return DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.7,
      maxChildSize: 0.92,
      builder: (ctx, scroll) => ListView(
        controller: scroll,
        padding: const EdgeInsets.all(20),
        children: [
          Text('$vehicleName · 12V battery',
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
                      await onClear();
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
      old.points != points || old.from != from || old.to != to;
}
