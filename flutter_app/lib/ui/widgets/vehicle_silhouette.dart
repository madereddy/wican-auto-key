// SPDX-License-Identifier: MPL-2.0
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../models/vehicle_profile.dart';
import '../theme/app_theme.dart';
import 'car3d/car_assets.dart';
import 'car3d/car_model.dart';
import 'car3d/car_renderer.dart';

/// Body colour ramp (highlight, mid, shadow) for each paint finish.
List<Color> paintRamp(VehiclePaintColor paint) {
  switch (paint) {
    case VehiclePaintColor.superWhite:
      return const [Color(0xFFF4F5F7), Color(0xFFC9CDD3), Color(0xFF6E747D)];
    case VehiclePaintColor.classicSilver:
      return const [Color(0xFFD5D9DF), Color(0xFF8C939D), Color(0xFF3A3F47)];
    case VehiclePaintColor.sonicGray:
      return const [Color(0xFFA3ABB5), Color(0xFF5E6772), Color(0xFF262B32)];
    case VehiclePaintColor.barcelonaRed:
      return const [Color(0xFFF2545B), Color(0xFFB3141C), Color(0xFF4A0609)];
    case VehiclePaintColor.blueprintBlue:
      return const [Color(0xFF5B8DF5), Color(0xFF1F4FC2), Color(0xFF0B1A47)];
    case VehiclePaintColor.midnightObsidian:
      return const [Color(0xFF5A606C), Color(0xFF2A2E36), Color(0xFF0E0F13)];
  }
}

/// The "car is the interface" hero: a studio-lit 3D model of the vehicle at
/// a three-quarter angle, with live light signatures, a contact shadow, floor
/// reflection and a status-tinted floor glow. When the walk-up guard is armed
/// a slow radar pulse ripples across the floor.
class VehicleHeroStage extends StatefulWidget {
  final VehicleBodyStyle bodyStyle;
  final VehiclePaintColor paintColor;
  final bool connected;
  final bool proximityArmed;
  final bool flashLights;

  /// Per-model 3D shape; defaults to the body-style shape.
  final CarShape? shape;
  final CarCamera camera;
  final double height;

  const VehicleHeroStage({
    super.key,
    required this.bodyStyle,
    this.paintColor = VehiclePaintColor.classicSilver,
    required this.connected,
    required this.proximityArmed,
    required this.flashLights,
    this.shape,
    this.camera = CarCamera.hero,
    this.height = 200,
  });

  @override
  State<VehicleHeroStage> createState() => _VehicleHeroStageState();
}

class _VehicleHeroStageState extends State<VehicleHeroStage>
    with SingleTickerProviderStateMixin {
  static const double _groundRatio = 0.80;

  late final AnimationController _pulse = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 2600),
  );

  @override
  void initState() {
    super.initState();
    _syncPulse();
  }

  @override
  void didUpdateWidget(covariant VehicleHeroStage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.proximityArmed != widget.proximityArmed) _syncPulse();
  }

  void _syncPulse() {
    if (widget.proximityArmed) {
      _pulse.repeat();
    } else {
      _pulse
        ..stop()
        ..value = 0;
    }
  }

  @override
  void dispose() {
    _pulse.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final glow = widget.flashLights
        ? const Color(0xFFBFE3FF)
        : widget.connected
            ? AppColors.link
            : widget.proximityArmed
                ? AppColors.armed
                : null;

    return SizedBox(
      height: widget.height,
      width: double.infinity,
      child: LayoutBuilder(
        builder: (ctx, c) {
          final groundY = c.maxHeight * _groundRatio;
          final glowW = math.min(c.maxWidth * 0.95, 480.0);
          return Stack(
            clipBehavior: Clip.none,
            children: [
              Positioned(
                left: (c.maxWidth - glowW) / 2,
                top: groundY - c.maxHeight * 0.16,
                width: glowW,
                height: c.maxHeight * 0.32,
                child: RepaintBoundary(
                  child: AnimatedBuilder(
                    animation: _pulse,
                    builder: (_, _) => CustomPaint(
                      painter: _FloorGlowPainter(
                        glow: glow,
                        pulse: widget.proximityArmed ? _pulse.value : null,
                      ),
                    ),
                  ),
                ),
              ),
              Positioned.fill(
                child: VehicleCar3D(
                  shape: widget.shape ?? CarShape.forStyle(widget.bodyStyle),
                  paintColor: widget.paintColor,
                  camera: widget.camera,
                  headlightsOn: widget.connected || widget.flashLights,
                  taillightsOn: widget.flashLights,
                  groundRatio: _groundRatio,
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

class _FloorGlowPainter extends CustomPainter {
  final Color? glow;
  final double? pulse;

  const _FloorGlowPainter({required this.glow, required this.pulse});

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    final c = glow ?? Colors.white;
    canvas.drawOval(
      rect,
      Paint()
        ..shader = RadialGradient(
          colors: [
            c.withValues(alpha: glow == null ? 0.05 : 0.22),
            c.withValues(alpha: 0),
          ],
        ).createShader(rect)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 8),
    );

    final p = pulse;
    if (p != null) {
      for (final phase in [p, (p + 0.5) % 1.0]) {
        final scale = 0.35 + 0.65 * phase;
        final ring = Rect.fromCenter(
          center: rect.center,
          width: size.width * scale,
          height: size.height * scale,
        );
        canvas.drawOval(
          ring,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.4
            ..color = AppColors.armed.withValues(alpha: 0.45 * (1 - phase)),
        );
      }
    }
  }

  @override
  bool shouldRepaint(covariant _FloorGlowPainter oldDelegate) =>
      oldDelegate.glow != glow || oldDelegate.pulse != pulse;
}
