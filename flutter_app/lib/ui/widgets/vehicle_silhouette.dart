import 'package:flutter/material.dart';

import '../../models/vehicle_profile.dart';

class VehicleHeroStage extends StatelessWidget {
  final VehicleBodyStyle bodyStyle;
  final VehiclePaintColor paintColor;
  final bool connected;
  final bool proximityArmed;
  final bool flashLights;

  const VehicleHeroStage({
    super.key,
    required this.bodyStyle,
    this.paintColor = VehiclePaintColor.classicSilver,
    required this.connected,
    required this.proximityArmed,
    required this.flashLights,
  });

  @override
  Widget build(BuildContext context) {
    final glowColor = flashLights
        ? const Color.fromRGBO(56, 189, 248, 0.35)
        : connected
            ? const Color.fromRGBO(255, 255, 255, 0.12)
            : proximityArmed
                ? const Color.fromRGBO(34, 197, 94, 0.12)
                : const Color.fromRGBO(255, 255, 255, 0.03);

    return SizedBox(
      height: 175,
      width: double.infinity,
      child: Stack(
        alignment: Alignment.center,
        children: [
          AnimatedContainer(
            duration: const Duration(milliseconds: 450),
            width: 265,
            height: 70,
            margin: const EdgeInsets.only(top: 72),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(120),
              boxShadow: [
                BoxShadow(
                  color: glowColor,
                  blurRadius: 48,
                  spreadRadius: 8,
                ),
              ],
            ),
          ),
          CustomPaint(
            size: const Size(290, 120),
            painter: _VehicleSilhouettePainter(
              bodyStyle: bodyStyle,
              paintColor: paintColor,
              connected: connected,
              flashLights: flashLights,
            ),
          ),
        ],
      ),
    );
  }
}

class _VehicleSilhouettePainter extends CustomPainter {
  final VehicleBodyStyle bodyStyle;
  final VehiclePaintColor paintColor;
  final bool connected;
  final bool flashLights;

  const _VehicleSilhouettePainter({
    required this.bodyStyle,
    this.paintColor = VehiclePaintColor.classicSilver,
    required this.connected,
    required this.flashLights,
  });

  List<Color> _paintGradient() {
    switch (paintColor) {
      case VehiclePaintColor.superWhite:
        return connected
            ? const [Color(0xFFE5E7EB), Color(0xFF6B7280)]
            : const [Color(0xFFA8B0BC), Color(0xFF474E5A)];
      case VehiclePaintColor.classicSilver:
        return connected
            ? const [Color(0xFF9CA3AF), Color(0xFF374151)]
            : const [Color(0xFF646C7A), Color(0xFF232730)];
      case VehiclePaintColor.sonicGray:
        return connected
            ? const [Color(0xFF7B8794), Color(0xFF2D3640)]
            : const [Color(0xFF4D5661), Color(0xFF1D2229)];
      case VehiclePaintColor.barcelonaRed:
        return connected
            ? const [Color(0xFFDC2626), Color(0xFF450A0A)]
            : const [Color(0xFF991B1B), Color(0xFF2E0707)];
      case VehiclePaintColor.blueprintBlue:
        return connected
            ? const [Color(0xFF2563EB), Color(0xFF0F1D45)]
            : const [Color(0xFF1D4ED8), Color(0xFF0B1430)];
      case VehiclePaintColor.midnightObsidian:
        return connected
            ? const [Color(0xFF3E4452), Color(0xFF14161C)]
            : const [Color(0xFF282B34), Color(0xFF111216)];
    }
  }

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final h = size.height;

    final bodyPath = Path();
    final cabinPath = Path();

    if (bodyStyle == VehicleBodyStyle.suv) {
      // Squared-off SUV silhouette (CR-V / Pilot / RAV4)
      bodyPath.moveTo(w * 0.07, h * 0.72);
      bodyPath.lineTo(w * 0.08, h * 0.44);
      bodyPath.quadraticBezierTo(w * 0.10, h * 0.24, w * 0.17, h * 0.22);
      bodyPath.lineTo(w * 0.56, h * 0.22);
      bodyPath.lineTo(w * 0.70, h * 0.41);
      bodyPath.lineTo(w * 0.90, h * 0.46);
      bodyPath.quadraticBezierTo(w * 0.94, h * 0.52, w * 0.93, h * 0.72);
      bodyPath.close();

      cabinPath.moveTo(w * 0.17, h * 0.43);
      cabinPath.lineTo(w * 0.20, h * 0.28);
      cabinPath.lineTo(w * 0.54, h * 0.28);
      cabinPath.lineTo(w * 0.65, h * 0.43);
      cabinPath.close();
    } else if (bodyStyle == VehicleBodyStyle.truck) {
      // Crew-cab pickup silhouette
      bodyPath.moveTo(w * 0.06, h * 0.72);
      bodyPath.lineTo(w * 0.06, h * 0.47);
      bodyPath.lineTo(w * 0.36, h * 0.47);
      bodyPath.lineTo(w * 0.38, h * 0.23);
      bodyPath.lineTo(w * 0.60, h * 0.23);
      bodyPath.lineTo(w * 0.71, h * 0.44);
      bodyPath.lineTo(w * 0.91, h * 0.47);
      bodyPath.quadraticBezierTo(w * 0.94, h * 0.54, w * 0.93, h * 0.72);
      bodyPath.close();

      cabinPath.moveTo(w * 0.41, h * 0.44);
      cabinPath.lineTo(w * 0.42, h * 0.29);
      cabinPath.lineTo(w * 0.58, h * 0.29);
      cabinPath.lineTo(w * 0.66, h * 0.44);
      cabinPath.close();
    } else {
      // Sedan silhouette (Camry / Corolla / Civic / Accord)
      bodyPath.moveTo(w * 0.06, h * 0.72);
      bodyPath.quadraticBezierTo(w * 0.06, h * 0.54, w * 0.11, h * 0.48);
      bodyPath.lineTo(w * 0.22, h * 0.45);
      bodyPath.quadraticBezierTo(w * 0.34, h * 0.24, w * 0.51, h * 0.24);
      bodyPath.lineTo(w * 0.68, h * 0.44);
      bodyPath.quadraticBezierTo(w * 0.85, h * 0.46, w * 0.92, h * 0.54);
      bodyPath.lineTo(w * 0.93, h * 0.72);
      bodyPath.close();

      cabinPath.moveTo(w * 0.27, h * 0.45);
      cabinPath.quadraticBezierTo(w * 0.37, h * 0.30, w * 0.50, h * 0.30);
      cabinPath.lineTo(w * 0.63, h * 0.45);
      cabinPath.close();
    }

    final bodyFill = Paint()
      ..shader = LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: _paintGradient(),
      ).createShader(Rect.fromLTWH(0, 0, w, h));

    final bodyStroke = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.6
      ..color = connected
          ? const Color.fromRGBO(255, 255, 255, 0.48)
          : const Color.fromRGBO(255, 255, 255, 0.20);

    canvas.drawPath(bodyPath, bodyFill);
    canvas.drawPath(bodyPath, bodyStroke);

    canvas.drawPath(
      cabinPath,
      Paint()
        ..color = const Color(0xFF090A0D)
        ..style = PaintingStyle.fill,
    );

    final wheelRadius = bodyStyle == VehicleBodyStyle.suv ? h * 0.165 : h * 0.145;
    for (final center in [Offset(w * 0.24, h * 0.72), Offset(w * 0.76, h * 0.72)]) {
      canvas.drawCircle(center, wheelRadius + 3, Paint()..color = const Color(0xFF000000));
      canvas.drawCircle(center, wheelRadius, Paint()..color = const Color(0xFF1B1D24));
      canvas.drawCircle(
        center,
        wheelRadius * 0.56,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.4
          ..color = connected
              ? const Color.fromRGBO(255, 255, 255, 0.38)
              : const Color.fromRGBO(255, 255, 255, 0.15),
      );
    }

    if (flashLights) {
      // Welcome headlight beam cone + taillight flash
      final beamPath = Path()
        ..moveTo(w * 0.91, h * 0.54)
        ..lineTo(w * 1.04, h * 0.44)
        ..lineTo(w * 1.04, h * 0.68)
        ..close();

      canvas.drawPath(
        beamPath,
        Paint()
          ..color = const Color.fromRGBO(224, 242, 254, 0.25)
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 10),
      );

      canvas.drawOval(
        Rect.fromCenter(center: Offset(w * 0.91, h * 0.55), width: 14, height: 8),
        Paint()
          ..color = const Color(0xFFE0F2FE)
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 7),
      );

      canvas.drawOval(
        Rect.fromCenter(center: Offset(w * 0.08, h * 0.53), width: 12, height: 8),
        Paint()
          ..color = const Color(0xFFEF4444)
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 7),
      );
    }
  }

  @override
  bool shouldRepaint(covariant _VehicleSilhouettePainter oldDelegate) =>
      oldDelegate.bodyStyle != bodyStyle ||
      oldDelegate.paintColor != paintColor ||
      oldDelegate.connected != connected ||
      oldDelegate.flashLights != flashLights;
}
