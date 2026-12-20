// SPDX-License-Identifier: MPL-2.0
import 'package:flutter/material.dart';

import '../theme/app_theme.dart';

/// Coarse time-of-day phase used to tint the hero backdrop, the way the
/// Rivian app's scenery shifts from dawn to night.
enum SkyPhase { dawn, day, dusk, night }

SkyPhase skyPhaseFor(DateTime time) {
  final h = time.hour;
  if (h >= 5 && h < 8) return SkyPhase.dawn;
  if (h >= 8 && h < 17) return SkyPhase.day;
  if (h >= 17 && h < 20) return SkyPhase.dusk;
  return SkyPhase.night;
}

/// Atmospheric gradient stage behind the car: a sky wash that follows the time
/// of day, a horizon glow tinted by vehicle status, and a soft studio floor.
///
/// Everything fades into pure black at the bottom so the Tesla-style menu
/// below the hero still sits on a true-black canvas.
class AmbientBackdrop extends StatelessWidget {
  final SkyPhase phase;

  /// Status accent for the horizon glow (link blue, armed green, ...), or null
  /// for a neutral studio light.
  final Color? statusGlow;
  final Widget child;

  const AmbientBackdrop({
    super.key,
    required this.phase,
    required this.child,
    this.statusGlow,
  });

  static List<Color> skyColors(SkyPhase phase) {
    switch (phase) {
      case SkyPhase.dawn:
        return const [Color(0xFF1B2236), Color(0xFF3A2C3A), Color(0xFF5A3B30)];
      case SkyPhase.day:
        return const [Color(0xFF16222F), Color(0xFF22384A), Color(0xFF34505E)];
      case SkyPhase.dusk:
        return const [Color(0xFF141A2E), Color(0xFF3B2540), Color(0xFF6B3A28)];
      case SkyPhase.night:
        return const [Color(0xFF05070D), Color(0xFF0B1222), Color(0xFF121A2C)];
    }
  }

  @override
  Widget build(BuildContext context) {
    final sky = skyColors(phase);
    final glow = statusGlow ?? Colors.white;

    return Stack(
      fit: StackFit.passthrough,
      children: [
        Positioned.fill(
          child: DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                stops: const [0.0, 0.42, 0.62, 1.0],
                colors: [AppColors.canvas, sky[0], sky[2], AppColors.canvas],
              ),
            ),
          ),
        ),
        // Horizon glow behind the car, tinted by status.
        Positioned.fill(
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 700),
            curve: Curves.easeOutCubic,
            decoration: BoxDecoration(
              gradient: RadialGradient(
                center: const Alignment(0, 0.25),
                radius: 0.9,
                colors: [
                  glow.withValues(alpha: statusGlow == null ? 0.07 : 0.16),
                  sky[1].withValues(alpha: 0.0),
                ],
              ),
            ),
          ),
        ),
        // Studio floor: a darker band with a faint specular line at the horizon.
        Positioned.fill(
          child: IgnorePointer(
            child: CustomPaint(painter: _FloorPainter(horizon: sky[2])),
          ),
        ),
        // Fade every layer into true black at the bottom edge.
        const Positioned.fill(
          child: IgnorePointer(
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  stops: [0.0, 0.06, 0.72, 1.0],
                  colors: [
                    AppColors.canvas,
                    Color(0x00000000),
                    Color(0x00000000),
                    AppColors.canvas,
                  ],
                ),
              ),
            ),
          ),
        ),
        child,
      ],
    );
  }
}

class _FloorPainter extends CustomPainter {
  final Color horizon;
  const _FloorPainter({required this.horizon});

  @override
  void paint(Canvas canvas, Size size) {
    final floorTop = size.height * 0.66;
    final rect = Rect.fromLTWH(0, floorTop, size.width, size.height - floorTop);
    canvas.drawRect(
      rect,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            Color.alphaBlend(horizon.withValues(alpha: 0.18), const Color(0xFF07080B)),
            AppColors.canvas,
          ],
        ).createShader(rect),
    );
    canvas.drawLine(
      Offset(size.width * 0.08, floorTop),
      Offset(size.width * 0.92, floorTop),
      Paint()
        ..strokeWidth = 1
        ..shader = LinearGradient(
          colors: [
            Colors.white.withValues(alpha: 0),
            Colors.white.withValues(alpha: 0.10),
            Colors.white.withValues(alpha: 0),
          ],
        ).createShader(Rect.fromLTWH(0, floorTop, size.width, 1)),
    );
  }

  @override
  bool shouldRepaint(covariant _FloorPainter oldDelegate) => oldDelegate.horizon != horizon;
}
