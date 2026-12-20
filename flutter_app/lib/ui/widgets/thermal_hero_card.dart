import 'package:flutter/material.dart';

import '../../models/telemetry_models.dart';
import 'sparkline_chart.dart';

class ThermalHeroCard extends StatelessWidget {
  final String title;
  final IconData icon;
  final SensorReading? reading;
  final AlertSeverity severity;
  final UnitSystem units;
  final String? badgeText;
  final String? unavailableHint;
  final VoidCallback? onTap;

  const ThermalHeroCard({
    super.key,
    required this.title,
    required this.icon,
    required this.reading,
    required this.severity,
    required this.units,
    this.badgeText,
    this.unavailableHint,
    this.onTap,
  });

  Color _accentColor() {
    if (reading == null) return Colors.white38;
    switch (severity) {
      case AlertSeverity.cold:
        return const Color(0xFF38BDF8);
      case AlertSeverity.normal:
        return const Color(0xFF22C55E);
      case AlertSeverity.caution:
        return const Color(0xFFF59E0B);
      case AlertSeverity.critical:
        return const Color(0xFFEF4444);
    }
  }

  String _statusLabel() {
    if (reading == null) return 'No sensor';
    switch (severity) {
      case AlertSeverity.cold:
        return 'Warming';
      case AlertSeverity.normal:
        return 'Optimal';
      case AlertSeverity.caution:
        return 'Warm';
      case AlertSeverity.critical:
        return 'HOT!';
    }
  }

  @override
  Widget build(BuildContext context) {
    final accent = _accentColor();
    final hasData = reading != null;

    return Material(
      color: const Color(0xFF13151C),
      borderRadius: BorderRadius.circular(18),
      child: InkWell(
        borderRadius: BorderRadius.circular(18),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(18),
            border: Border.all(
              color: hasData
                  ? accent.withValues(alpha: 0.35)
                  : const Color(0xFF222530),
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(icon, size: 16, color: accent),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 12,
                        color: Colors.white70,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              if (hasData)
                FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerLeft,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.baseline,
                    textBaseline: TextBaseline.alphabetic,
                    children: [
                      Text(
                        reading!.formattedValue(units),
                        style: const TextStyle(
                          fontSize: 28,
                          fontWeight: FontWeight.w700,
                          letterSpacing: -0.8,
                          fontFeatures: [FontFeature.tabularFigures()],
                        ),
                      ),
                      const SizedBox(width: 3),
                      Text(
                        reading!.displayUnit(units),
                        style: const TextStyle(
                          fontSize: 13,
                          color: Colors.white54,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ],
                  ),
                )
              else
                const Text(
                  'N/A',
                  style: TextStyle(
                    fontSize: 26,
                    fontWeight: FontWeight.w600,
                    color: Colors.white30,
                  ),
                ),
              const SizedBox(height: 6),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                decoration: BoxDecoration(
                  color: accent.withValues(alpha: 0.14),
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Text(
                  badgeText ?? _statusLabel(),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 10,
                    fontWeight: FontWeight.w700,
                    color: accent,
                  ),
                ),
              ),
              const SizedBox(height: 8),
              if (hasData)
                SparklineChart(
                  values: reading!.historyMetric,
                  color: accent,
                  height: 28,
                )
              else
                Text(
                  unavailableHint ?? 'Tap for info',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 10, color: Colors.white38),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
