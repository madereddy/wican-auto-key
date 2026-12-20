import 'dart:math';

import 'package:flutter/material.dart';

import '../../models/telemetry_models.dart';

class RadialClusterGauge extends StatelessWidget {
  final double rpm;
  final double speedKmh;
  final double? engineLoadPct;
  final double? throttlePct;
  final UnitSystem units;
  final double maxRpm;
  final double redlineRpm;

  const RadialClusterGauge({
    super.key,
    required this.rpm,
    required this.speedKmh,
    this.engineLoadPct,
    this.throttlePct,
    required this.units,
    this.maxRpm = 7000,
    this.redlineRpm = 6200,
  });

  @override
  Widget build(BuildContext context) {
    final speedVal = TelemetryUnits.convertValue(speedKmh, 'km/h', units);
    final speedUnit = units == UnitSystem.imperial ? 'MPH' : 'KM/H';
    final rpmFraction = (rpm / maxRpm).clamp(0.0, 1.0);
    final isRedline = rpm >= redlineRpm;

    return TweenAnimationBuilder<double>(
      tween: Tween<double>(end: rpmFraction),
      duration: const Duration(milliseconds: 350),
      curve: Curves.easeOutCubic,
      builder: (ctx, animatedFrac, _) {
        return Container(
          padding: const EdgeInsets.fromLTRB(16, 18, 16, 14),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(24),
            gradient: const LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [Color(0xFF161922), Color(0xFF0C0E13)],
            ),
            border: Border.all(
              color: isRedline
                  ? const Color.fromRGBO(239, 68, 68, 0.50)
                  : const Color(0xFF232734),
            ),
          ),
          child: Column(
            children: [
              SizedBox(
                height: 196,
                width: 248,
                child: Stack(
                  alignment: Alignment.center,
                  children: [
                    CustomPaint(
                      size: const Size(240, 196),
                      painter: _TachArcPainter(
                        fraction: animatedFrac,
                        redlineFraction: redlineRpm / maxRpm,
                      ),
                    ),
                    Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const SizedBox(height: 14),
                        Text(
                          speedVal.round().toString(),
                          style: const TextStyle(
                            fontSize: 58,
                            fontWeight: FontWeight.w700,
                            letterSpacing: -2.0,
                            height: 1.0,
                            fontFeatures: [FontFeature.tabularFigures()],
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          speedUnit,
                          style: const TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                            letterSpacing: 2.2,
                            color: Colors.white54,
                          ),
                        ),
                        const SizedBox(height: 12),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 4,
                          ),
                          decoration: BoxDecoration(
                            color: const Color.fromRGBO(255, 255, 255, 0.06),
                            borderRadius: BorderRadius.circular(20),
                          ),
                          child: Text(
                            '${rpm.round()} RPM',
                            style: TextStyle(
                              fontFamily: 'monospace',
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                              color: isRedline
                                  ? const Color(0xFFF87171)
                                  : const Color(0xFF38BDF8),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 4),
              // Subtle Load + Throttle telemetry bars
              Row(
                children: [
                  Expanded(
                    child: _MiniBar(
                      label: 'LOAD',
                      percent: engineLoadPct,
                      color: const Color(0xFF38BDF8),
                    ),
                  ),
                  const SizedBox(width: 14),
                  Expanded(
                    child: _MiniBar(
                      label: 'THROTTLE',
                      percent: throttlePct,
                      color: const Color(0xFF22C55E),
                    ),
                  ),
                ],
              ),
            ],
          ),
        );
      },
    );
  }
}

class _MiniBar extends StatelessWidget {
  final String label;
  final double? percent;
  final Color color;

  const _MiniBar({
    required this.label,
    required this.percent,
    required this.color,
  });

  @override
  Widget build(BuildContext context) {
    final frac = ((percent ?? 0) / 100.0).clamp(0.0, 1.0);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(
              label,
              style: const TextStyle(
                fontSize: 10,
                letterSpacing: 1.2,
                color: Colors.white38,
                fontWeight: FontWeight.w600,
              ),
            ),
            Text(
              percent != null ? '${percent!.round()}%' : '--',
              style: const TextStyle(
                fontFamily: 'monospace',
                fontSize: 11,
                color: Colors.white70,
              ),
            ),
          ],
        ),
        const SizedBox(height: 5),
        ClipRRect(
          borderRadius: BorderRadius.circular(4),
          child: LinearProgressIndicator(
            minHeight: 4,
            value: frac,
            backgroundColor: const Color(0xFF1F2430),
            valueColor: AlwaysStoppedAnimation<Color>(color),
          ),
        ),
      ],
    );
  }
}

class _TachArcPainter extends CustomPainter {
  final double fraction;
  final double redlineFraction;

  const _TachArcPainter({
    required this.fraction,
    required this.redlineFraction,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height * 0.57);
    final radius = min(size.width, size.height) * 0.48;
    const startAngle = pi * 0.78;
    const sweepTotal = pi * 1.44;
    final rect = Rect.fromCircle(center: center, radius: radius);

    // Background track
    canvas.drawArc(
      rect,
      startAngle,
      sweepTotal,
      false,
      Paint()
        ..color = const Color(0xFF1E2230)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 11
        ..strokeCap = StrokeCap.round,
    );

    // Redline warning zone marker on track
    final redStart = startAngle + sweepTotal * redlineFraction;
    final redSweep = sweepTotal * (1.0 - redlineFraction);
    canvas.drawArc(
      rect,
      redStart,
      redSweep,
      false,
      Paint()
        ..color = const Color.fromRGBO(239, 68, 68, 0.25)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 11
        ..strokeCap = StrokeCap.round,
    );

    // Active illuminated sweep
    if (fraction > 0.005) {
      final activeSweep = sweepTotal * fraction;
      final activeColor = fraction >= redlineFraction
          ? const Color(0xFFEF4444)
          : const Color(0xFF38BDF8);

      // Soft outer glow
      canvas.drawArc(
        rect,
        startAngle,
        activeSweep,
        false,
        Paint()
          ..color = activeColor.withValues(alpha: 0.28)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 16
          ..strokeCap = StrokeCap.round
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 7),
      );

      // Crisp foreground arc
      canvas.drawArc(
        rect,
        startAngle,
        activeSweep,
        false,
        Paint()
          ..shader = const SweepGradient(
            startAngle: startAngle,
            endAngle: startAngle + sweepTotal,
            colors: [
              Color(0xFF0EA5E9),
              Color(0xFF38BDF8),
              Color(0xFF22C55E),
              Color(0xFFF59E0B),
              Color(0xFFEF4444),
            ],
            stops: [0.0, 0.35, 0.65, 0.84, 1.0],
          ).createShader(rect)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 10
          ..strokeCap = StrokeCap.round,
      );
    }

    // Subtle tick marks (0..7k RPM)
    for (var i = 0; i <= 7; i++) {
      final a = startAngle + (sweepTotal * (i / 7.0));
      final outer = Offset(center.dx + cos(a) * (radius - 13), center.dy + sin(a) * (radius - 13));
      final inner = Offset(center.dx + cos(a) * (radius - 19), center.dy + sin(a) * (radius - 19));
      canvas.drawLine(
        inner,
        outer,
        Paint()
          ..color = i >= 6
              ? const Color.fromRGBO(239, 68, 68, 0.7)
              : const Color.fromRGBO(255, 255, 255, 0.28)
          ..strokeWidth = 1.6,
      );
    }
  }

  @override
  bool shouldRepaint(covariant _TachArcPainter oldDelegate) =>
      oldDelegate.fraction != fraction;
}
