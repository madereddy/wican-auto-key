// SPDX-License-Identifier: MPL-2.0
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../theme/app_theme.dart';

/// Tesla-style circular glass control.
///
/// For actions that need a deliberate gesture (trunk, panic) the button fills
/// a progress ring while held, Rivian-style, and fires only when the ring
/// completes. Releasing early cancels with no command sent. For normal actions
/// a tap fires and a long-press calls [onLongPress] (used to customise).
class HoldActionButton extends StatefulWidget {
  final IconData icon;
  final String label;
  final bool enabled;
  final bool running;
  final bool requireHold;
  final bool destructive;
  final double size;
  final Duration holdDuration;
  final VoidCallback onActivate;
  final VoidCallback? onLongPress;

  /// Called when a hold-required button is tapped or released early.
  final VoidCallback? onHoldHint;

  const HoldActionButton({
    super.key,
    required this.icon,
    required this.label,
    required this.onActivate,
    this.enabled = true,
    this.running = false,
    this.requireHold = false,
    this.destructive = false,
    this.size = 60,
    this.holdDuration = const Duration(milliseconds: 900),
    this.onLongPress,
    this.onHoldHint,
  });

  @override
  State<HoldActionButton> createState() => _HoldActionButtonState();
}

class _HoldActionButtonState extends State<HoldActionButton>
    with SingleTickerProviderStateMixin {
  late final AnimationController _hold =
      AnimationController(vsync: this, duration: widget.holdDuration)
        ..addStatusListener(_onHoldStatus);
  bool _pressed = false;

  void _onHoldStatus(AnimationStatus status) {
    if (status == AnimationStatus.completed && _pressed) {
      _pressed = false;
      HapticFeedback.heavyImpact();
      widget.onActivate();
      _hold.reverse();
      setState(() {});
    }
  }

  @override
  void dispose() {
    _hold.dispose();
    super.dispose();
  }

  void _down(TapDownDetails _) {
    if (!widget.enabled) return;
    setState(() => _pressed = true);
    if (widget.requireHold) {
      HapticFeedback.selectionClick();
      _hold.forward(from: 0);
    }
  }

  void _release({required bool fire}) {
    if (!_pressed) return;
    setState(() => _pressed = false);
    if (widget.requireHold) {
      if (_hold.status != AnimationStatus.completed) {
        _hold.reverse();
        if (fire) widget.onHoldHint?.call();
      }
    } else if (fire) {
      widget.onActivate();
    }
  }

  @override
  Widget build(BuildContext context) {
    final enabled = widget.enabled;
    final accent = widget.destructive ? AppColors.danger : Colors.white;
    final iconColor = !enabled
        ? Colors.white24
        : widget.destructive
            ? const Color(0xFFFF9EA1)
            : Colors.white;

    return Semantics(
      button: true,
      enabled: enabled,
      label: widget.requireHold ? 'Hold ${widget.label}' : widget.label,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTapDown: _down,
            onTapUp: (_) => _release(fire: true),
            onTapCancel: () => _release(fire: false),
            onLongPress: widget.requireHold ? null : widget.onLongPress,
            child: AnimatedScale(
              scale: _pressed ? 0.92 : 1.0,
              duration: const Duration(milliseconds: 120),
              curve: Curves.easeOut,
              child: SizedBox(
                width: widget.size,
                height: widget.size,
                child: AnimatedBuilder(
                  animation: _hold,
                  builder: (_, _) => CustomPaint(
                    painter: _RingPainter(
                      progress: _hold.value,
                      color: accent,
                      enabled: enabled,
                      pressed: _pressed,
                      destructive: widget.destructive,
                    ),
                    child: Center(
                      child: widget.running
                          ? const SizedBox(
                              width: 20,
                              height: 20,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: Colors.white,
                              ),
                            )
                          : Icon(widget.icon, size: widget.size * 0.4, color: iconColor),
                    ),
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(height: 8),
          Text(
            widget.label,
            style: TextStyle(
              fontSize: 11.5,
              fontWeight: FontWeight.w500,
              letterSpacing: 0.1,
              color: enabled ? AppColors.textSecondary : AppColors.textTertiary,
            ),
          ),
        ],
      ),
    );
  }
}

class _RingPainter extends CustomPainter {
  final double progress;
  final Color color;
  final bool enabled;
  final bool pressed;
  final bool destructive;

  const _RingPainter({
    required this.progress,
    required this.color,
    required this.enabled,
    required this.pressed,
    required this.destructive,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final c = size.center(Offset.zero);
    final r = size.shortestSide / 2;
    final rect = Rect.fromCircle(center: c, radius: r);

    // Frosted glass disc with a top-left sheen.
    canvas.drawCircle(
      c,
      r,
      Paint()
        ..shader = RadialGradient(
          center: const Alignment(-0.4, -0.6),
          radius: 1.2,
          colors: [
            Colors.white.withValues(alpha: enabled ? (pressed ? 0.16 : 0.11) : 0.04),
            Colors.white.withValues(alpha: enabled ? 0.03 : 0.01),
          ],
        ).createShader(rect),
    );
    canvas.drawCircle(
      c,
      r - 0.5,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1
        ..color = destructive && enabled
            ? AppColors.danger.withValues(alpha: 0.40)
            : Colors.white.withValues(alpha: enabled ? 0.13 : 0.05),
    );

    if (progress > 0) {
      canvas.drawArc(
        rect.deflate(1.5),
        -math.pi / 2,
        2 * math.pi * progress,
        false,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 3
          ..strokeCap = StrokeCap.round
          ..color = color,
      );
    }
  }

  @override
  bool shouldRepaint(covariant _RingPainter old) =>
      old.progress != progress ||
      old.enabled != enabled ||
      old.pressed != pressed ||
      old.color != color;
}

/// One glanceable Rivian-style status card in the horizontal status rail.
class StatusCard extends StatelessWidget {
  final IconData icon;
  final String title;
  final String value;
  final String? caption;
  final Color? accent;
  final Widget? visual;
  final VoidCallback? onTap;

  const StatusCard({
    super.key,
    required this.icon,
    required this.title,
    required this.value,
    this.caption,
    this.accent,
    this.visual,
    this.onTap,
  });

  /// Height of the rail that holds the cards: grows with the font size.
  static double railHeight(BuildContext context) {
    final scale = MediaQuery.textScalerOf(context).scale(20) / 20;
    return 60 + 52 * (scale < 1 ? 1 : scale);
  }

  @override
  Widget build(BuildContext context) {
    final tint = accent;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(AppRadii.card),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 350),
          width: 148,
          padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
          decoration: glassCardDecoration(tint: tint),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  Icon(icon, size: 15, color: tint ?? AppColors.textSecondary),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      title.toUpperCase(),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 10,
                        letterSpacing: 1.1,
                        fontWeight: FontWeight.w600,
                        color: AppColors.textSecondary,
                      ),
                    ),
                  ),
                  ?visual,
                ],
              ),
              const SizedBox(height: 10),
              Text(
                value,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 20,
                  fontWeight: FontWeight.w600,
                  letterSpacing: -0.4,
                  color: AppColors.textPrimary,
                ),
              ),
              if (caption != null) ...[
                const SizedBox(height: 2),
                Text(
                  caption!,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 11.5,
                    color: tint ?? AppColors.textTertiary,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// Four-bar BLE signal meter. [rssi] null = not seen.
class SignalBars extends StatelessWidget {
  final int? rssi;
  final Color color;
  const SignalBars({super.key, required this.rssi, this.color = Colors.white});

  /// 0..4 bars from RSSI (dBm). Thresholds line up with the walk-up defaults:
  /// -62 dBm doorstep = 4 bars, -86 dBm away = 0-1 bars.
  static int barsFor(int? rssi) {
    if (rssi == null) return 0;
    if (rssi >= -62) return 4;
    if (rssi >= -70) return 3;
    if (rssi >= -78) return 2;
    if (rssi >= -86) return 1;
    return 0;
  }

  @override
  Widget build(BuildContext context) {
    final bars = barsFor(rssi);
    return Row(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.end,
      children: List.generate(4, (i) {
        return Container(
          width: 3,
          height: 4.0 + i * 3,
          margin: const EdgeInsets.only(left: 2),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(1),
            color: i < bars ? color : Colors.white.withValues(alpha: 0.15),
          ),
        );
      }),
    );
  }
}

/// Floating pill that reports the last command result over the hero stage.
class StatusToastPill extends StatelessWidget {
  final String? message;
  final bool ok;

  const StatusToastPill({super.key, required this.message, required this.ok});

  @override
  Widget build(BuildContext context) {
    return AnimatedSwitcher(
      duration: const Duration(milliseconds: 280),
      switchInCurve: Curves.easeOutBack,
      switchOutCurve: Curves.easeIn,
      transitionBuilder: (child, anim) => FadeTransition(
        opacity: anim,
        child: SlideTransition(
          position: Tween(begin: const Offset(0, -0.4), end: Offset.zero).animate(anim),
          child: child,
        ),
      ),
      child: message == null
          ? const SizedBox(key: ValueKey('none'), height: 0)
          : Container(
              key: ValueKey(message),
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
              decoration: BoxDecoration(
                color: const Color(0xE61A1B1F),
                borderRadius: BorderRadius.circular(18),
                border: Border.all(
                  color: (ok ? Colors.white : AppColors.danger).withValues(alpha: 0.16),
                ),
                boxShadow: const [
                  BoxShadow(color: Color(0x99000000), blurRadius: 18, offset: Offset(0, 6)),
                ],
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    ok ? Icons.check_circle_rounded : Icons.error_outline_rounded,
                    size: 15,
                    color: ok ? AppColors.armed : AppColors.danger,
                  ),
                  const SizedBox(width: 7),
                  Flexible(
                    child: Text(
                      message!,
                      maxLines: 4,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w500),
                    ),
                  ),
                ],
              ),
            ),
    );
  }
}

/// Rounded grouped menu section (Rivian-style card containing Tesla rows).
class MenuGroup extends StatelessWidget {
  final String? title;
  final List<Widget> children;

  const MenuGroup({super.key, this.title, required this.children});

  @override
  Widget build(BuildContext context) {
    final rows = <Widget>[];
    for (var i = 0; i < children.length; i++) {
      if (i > 0) {
        rows.add(const Divider(height: 1, indent: 64, color: AppColors.hairline));
      }
      rows.add(children[i]);
    }
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (title != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(6, 6, 6, 8),
              child: Text(
                title!.toUpperCase(),
                style: const TextStyle(
                  fontSize: 11,
                  letterSpacing: 1.2,
                  fontWeight: FontWeight.w600,
                  color: AppColors.textTertiary,
                ),
              ),
            ),
          ClipRRect(
            borderRadius: BorderRadius.circular(AppRadii.card),
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: AppColors.surface,
                borderRadius: BorderRadius.circular(AppRadii.card),
                border: Border.all(color: AppColors.hairline),
              ),
              // Rows paint their ink here, above the card's own colour.
              child: Material(type: MaterialType.transparency, child: Column(children: rows)),
            ),
          ),
        ],
      ),
    );
  }
}

/// A row inside a [MenuGroup]: tinted squircle icon, title, subtitle, chevron.
class MenuRow extends StatelessWidget {
  final IconData icon;
  final String title;
  final String subtitle;
  final VoidCallback onTap;
  final Color? iconColor;
  final Widget? trailingExtra;

  const MenuRow({
    super.key,
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.onTap,
    this.iconColor,
    this.trailingExtra,
  });

  @override
  Widget build(BuildContext context) {
    final tint = iconColor ?? Colors.white;
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 12, 8, 12),
        child: Row(
          children: [
            Container(
              width: 36,
              height: 36,
              decoration: BoxDecoration(
                color: tint.withValues(alpha: 0.10),
                borderRadius: BorderRadius.circular(11),
              ),
              child: Icon(icon, size: 19, color: iconColor ?? Colors.white70),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: const TextStyle(fontSize: 15.5, fontWeight: FontWeight.w500),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    subtitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 12, color: AppColors.textTertiary),
                  ),
                ],
              ),
            ),
            ?trailingExtra,
            const Icon(Icons.chevron_right_rounded, color: Colors.white24),
          ],
        ),
      ),
    );
  }
}
