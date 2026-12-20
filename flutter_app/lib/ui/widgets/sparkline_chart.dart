import 'dart:math';

import 'package:flutter/material.dart';

class SparklineChart extends StatelessWidget {
  final List<double> values;
  final Color color;
  final double height;

  const SparklineChart({
    super.key,
    required this.values,
    required this.color,
    this.height = 36,
  });

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: height,
      width: double.infinity,
      child: CustomPaint(
        painter: _SparklinePainter(values: values, color: color),
      ),
    );
  }
}

class _SparklinePainter extends CustomPainter {
  final List<double> values;
  final Color color;

  const _SparklinePainter({
    required this.values,
    required this.color,
  });

  @override
  void paint(Canvas canvas, Size size) {
    if (values.length < 2) {
      // Subtle baseline when waiting for history
      canvas.drawLine(
        Offset(0, size.height * 0.72),
        Offset(size.width, size.height * 0.72),
        Paint()
          ..color = const Color.fromRGBO(255, 255, 255, 0.08)
          ..strokeWidth = 1.2,
      );
      return;
    }

    final minV = values.reduce(min);
    final maxV = values.reduce(max);
    final span = (maxV - minV).abs() < 0.001 ? 1.0 : (maxV - minV);

    const padY = 4.0;
    final usableH = max(1.0, size.height - padY * 2);
    final stepX = size.width / (values.length - 1);

    final linePath = Path();
    final fillPath = Path();
    Offset? lastPt;

    for (var i = 0; i < values.length; i++) {
      final norm = (values[i] - minV) / span;
      final x = i * stepX;
      final y = size.height - padY - (norm * usableH);
      final pt = Offset(x, y);
      if (i == 0) {
        linePath.moveTo(x, y);
        fillPath.moveTo(x, size.height);
        fillPath.lineTo(x, y);
      } else {
        linePath.lineTo(x, y);
        fillPath.lineTo(x, y);
      }
      lastPt = pt;
    }

    if (lastPt != null) {
      fillPath.lineTo(lastPt.dx, size.height);
      fillPath.close();

      final fillPaint = Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            color.withValues(alpha: 0.28),
            color.withValues(alpha: 0.01),
          ],
        ).createShader(Rect.fromLTWH(0, 0, size.width, size.height));
      canvas.drawPath(fillPath, fillPaint);

      final strokePaint = Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.8
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round;
      canvas.drawPath(linePath, strokePaint);

      // Glowing live endpoint dot
      canvas.drawCircle(
        lastPt,
        3.2,
        Paint()..color = color,
      );
    }
  }

  @override
  bool shouldRepaint(covariant _SparklinePainter oldDelegate) =>
      oldDelegate.values != values || oldDelegate.color != color;
}
