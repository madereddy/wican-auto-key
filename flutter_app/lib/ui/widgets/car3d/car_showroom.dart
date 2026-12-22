// SPDX-License-Identifier: MPL-2.0
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';

import '../../../models/vehicle_profile.dart';
import '../../sheets/vehicle_switcher_sheet.dart' show paintColorLabel, paintSwatchColor;
import '../../theme/app_theme.dart';
import '../ambient_backdrop.dart';
import 'car_assets.dart';
import 'car_model.dart';
import 'car_openings.dart';
import 'car_renderer.dart';

/// Opens the full-screen 3D showroom for [vehicle].
///
/// [onPaintChanged] is called when the user applies a new paint finish.
Future<void> showCarShowroom({
  required BuildContext context,
  required VehicleProfile vehicle,
  ValueChanged<VehiclePaintColor>? onPaintChanged,
}) {
  return Navigator.of(context).push(
    PageRouteBuilder<void>(
      opaque: true,
      transitionDuration: const Duration(milliseconds: 380),
      reverseTransitionDuration: const Duration(milliseconds: 260),
      pageBuilder: (_, _, _) => CarShowroomScreen(
        vehicle: vehicle,
        onPaintChanged: onPaintChanged,
      ),
      transitionsBuilder: (_, anim, _, child) => FadeTransition(
        opacity: CurvedAnimation(parent: anim, curve: Curves.easeOut),
        child: ScaleTransition(
          scale: Tween(begin: 0.96, end: 1.0)
              .animate(CurvedAnimation(parent: anim, curve: Curves.easeOutCubic)),
          child: child,
        ),
      ),
    ),
  );
}

class CarShowroomScreen extends StatefulWidget {
  final VehicleProfile vehicle;
  final ValueChanged<VehiclePaintColor>? onPaintChanged;

  /// Start the slow turntable spin (disabled in tests).
  final bool autoRotate;

  const CarShowroomScreen({
    super.key,
    required this.vehicle,
    this.onPaintChanged,
    this.autoRotate = true,
  });

  @override
  State<CarShowroomScreen> createState() => _CarShowroomScreenState();
}

class _CarShowroomScreenState extends State<CarShowroomScreen>
    with SingleTickerProviderStateMixin {
  static const double _minPitch = 0.02, _maxPitch = 0.80;
  static const double _minZoom = 0.7, _maxZoom = 2.2;
  static const double _turntableSpeed = 0.28; // rad/s

  late final CarShape _shape = CarShape.forVehicle(widget.vehicle);
  late VehiclePaintColor _paint = widget.vehicle.paintColor;
  static const CarCamera _home = CarCamera(zoom: 1.3);
  CarCamera _camera = _home;
  bool _lights = true;
  CarOpenings _openings = CarOpenings.closed;
  late bool _turntable = widget.autoRotate;
  bool _dragging = false;
  ImportedCarModel? _imported;

  double _yawVelocity = 0; // rad/s, inertia after a fling
  double _zoomAtStart = 1;
  late final Ticker _ticker = createTicker(_tick);
  Duration _lastTick = Duration.zero;

  @override
  void initState() {
    super.initState();
    _ensureTicking();
  }

  @override
  void dispose() {
    _ticker.dispose();
    super.dispose();
  }

  bool get _needsTicks => !_dragging && (_turntable || _yawVelocity.abs() > 0.01);

  void _ensureTicking() {
    if (_needsTicks && !_ticker.isActive) {
      _lastTick = Duration.zero;
      _ticker.start();
    } else if (!_needsTicks && _ticker.isActive) {
      _ticker.stop();
    }
  }

  void _tick(Duration elapsed) {
    final dt = _lastTick == Duration.zero
        ? 0.0
        : (elapsed - _lastTick).inMicroseconds / 1e6;
    _lastTick = elapsed;
    if (dt <= 0) return;
    // Exponential friction on fling velocity; turntable adds a steady spin.
    _yawVelocity *= (1 - (dt * 3.2)).clamp(0.0, 1.0);
    if (_yawVelocity.abs() < 0.01) _yawVelocity = 0;
    final spin = _yawVelocity + (_turntable ? _turntableSpeed : 0);
    setState(() => _camera = _camera.copyWith(yaw: _camera.yaw + spin * dt));
    _ensureTicking();
  }

  void _onScaleStart(ScaleStartDetails d) {
    _dragging = true;
    _yawVelocity = 0;
    _zoomAtStart = _camera.zoom;
    _ensureTicking();
  }

  void _onScaleUpdate(ScaleUpdateDetails d) {
    setState(() {
      _camera = _camera.copyWith(
        yaw: _camera.yaw - d.focalPointDelta.dx * 0.011,
        pitch: (_camera.pitch + d.focalPointDelta.dy * 0.006).clamp(_minPitch, _maxPitch),
        zoom: d.pointerCount > 1
            ? (_zoomAtStart * d.scale).clamp(_minZoom, _maxZoom)
            : _camera.zoom,
      );
    });
  }

  void _onScaleEnd(ScaleEndDetails d) {
    _dragging = false;
    _yawVelocity = -d.velocity.pixelsPerSecond.dx * 0.011 * 0.5;
    _ensureTicking();
  }

  void _resetView() {
    HapticFeedback.selectionClick();
    setState(() {
      _camera = _home;
      _yawVelocity = 0;
    });
  }

  String _dim(double m) => '${m.toStringAsFixed(2)} m';
  String _feet(double m) {
    final inches = (m / 0.0254).round();
    return '${inches ~/ 12}′ ${inches % 12}″';
  }

  @override
  Widget build(BuildContext context) {
    final changedPaint = _paint != widget.vehicle.paintColor;

    return Scaffold(
      backgroundColor: AppColors.canvas,
      body: AmbientBackdrop(
        phase: skyPhaseFor(DateTime.now()),
        statusGlow: _lights ? const Color(0xFFBFE3FF) : null,
        child: SafeArea(
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(6, 6, 10, 0),
                child: Row(
                  children: [
                    IconButton(
                      tooltip: 'Close',
                      onPressed: () => Navigator.of(context).maybePop(),
                      icon: const Icon(Icons.close_rounded),
                    ),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            widget.vehicle.displayName,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 20,
                              fontWeight: FontWeight.w600,
                              letterSpacing: -0.4,
                            ),
                          ),
                          Text(
                            '3D Studio · ${paintColorLabel(_paint)}',
                            style: const TextStyle(fontSize: 12.5, color: AppColors.textSecondary),
                          ),
                        ],
                      ),
                    ),
                    _RoundToggle(
                      tooltip: 'Lights',
                      icon: Icons.light_mode_outlined,
                      active: _lights,
                      onTap: () => setState(() => _lights = !_lights),
                    ),
                    const SizedBox(width: 8),
                    _RoundToggle(
                      tooltip: 'Turntable',
                      icon: Icons.threesixty_rounded,
                      active: _turntable,
                      onTap: () {
                        setState(() => _turntable = !_turntable);
                        _ensureTicking();
                      },
                    ),
                    const SizedBox(width: 8),
                    _RoundToggle(
                      tooltip: 'Reset view',
                      icon: Icons.center_focus_strong_outlined,
                      active: false,
                      onTap: _resetView,
                    ),
                  ],
                ),
              ),
              Expanded(
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onScaleStart: _onScaleStart,
                  onScaleUpdate: _onScaleUpdate,
                  onScaleEnd: _onScaleEnd,
                  onDoubleTap: _resetView,
                  child: VehicleCar3D(
                    key: const ValueKey('showroom_car'),
                    onModel: (m) => setState(() => _imported = m),
                    shape: _shape,
                    paintColor: _paint,
                    camera: _camera,
                    headlightsOn: _lights,
                    taillightsOn: _lights,
                    groundRatio: 0.70,
                    openings: _openings,
                  ),
                ),
              ),
              const Text(
                'Drag to rotate · Pinch to zoom · Double-tap to reset',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 11.5, color: AppColors.textTertiary),
              ),
              const SizedBox(height: 14),
              // An imported model is one solid piece: nothing to open.
              if (_imported == null)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
                  child: Row(
                    children: [
                      for (final (id, label, open, next) in [
                        (
                          'doors',
                          'Doors',
                          _openings.doors > 0,
                          (double v) =>
                              CarOpenings(doors: v, hood: _openings.hood, trunk: _openings.trunk),
                        ),
                        (
                          'hood',
                          'Hood',
                          _openings.hood > 0,
                          (double v) =>
                              CarOpenings(doors: _openings.doors, hood: v, trunk: _openings.trunk),
                        ),
                        (
                          'trunk',
                          widget.vehicle.trunkLabel,
                          _openings.trunk > 0,
                          (double v) =>
                              CarOpenings(doors: _openings.doors, hood: _openings.hood, trunk: v),
                        ),
                      ])
                        Expanded(
                          child: Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 4),
                            child: _PanelToggle(
                              key: ValueKey('open_$id'),
                              label: label,
                              open: open,
                              onTap: () {
                                HapticFeedback.selectionClick();
                                setState(() => _openings = next(open ? 0 : 1));
                              },
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Row(
                  children: [
                    for (final spec in [
                      ('Length', _shape.length),
                      ('Width', _shape.width),
                      ('Height', _shape.height),
                      ('Wheelbase', _shape.wheelbase),
                    ])
                      Expanded(
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 4),
                          child: _SpecTile(
                            label: spec.$1,
                            value: _feet(spec.$2),
                            secondary: _dim(spec.$2),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
              const SizedBox(height: 16),
              SizedBox(
                height: 44,
                child: ListView(
                  scrollDirection: Axis.horizontal,
                  padding: const EdgeInsets.symmetric(horizontal: 20),
                  children: [
                    for (final c in VehiclePaintColor.values)
                      Padding(
                        padding: const EdgeInsets.only(right: 12),
                        child: Tooltip(
                          message: paintColorLabel(c),
                          child: GestureDetector(
                            onTap: () {
                              HapticFeedback.selectionClick();
                              setState(() => _paint = c);
                            },
                            child: AnimatedContainer(
                              duration: const Duration(milliseconds: 200),
                              width: 40,
                              height: 40,
                              padding: const EdgeInsets.all(3),
                              decoration: BoxDecoration(
                                shape: BoxShape.circle,
                                border: Border.all(
                                  color: c == _paint ? Colors.white : Colors.transparent,
                                  width: 2,
                                ),
                              ),
                              child: DecoratedBox(
                                decoration: BoxDecoration(
                                  shape: BoxShape.circle,
                                  gradient: RadialGradient(
                                    center: const Alignment(-0.4, -0.5),
                                    colors: [
                                      Color.lerp(paintSwatchColor(c), Colors.white, 0.35)!,
                                      paintSwatchColor(c),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 14, 20, 10),
                child: SizedBox(
                  width: double.infinity,
                  height: 48,
                  child: AnimatedSwitcher(
                    duration: const Duration(milliseconds: 200),
                    child: changedPaint && widget.onPaintChanged != null
                        ? FilledButton(
                            key: const ValueKey('apply'),
                            onPressed: () {
                              widget.onPaintChanged!(_paint);
                              Navigator.of(context).maybePop();
                            },
                            child: Text('Apply ${paintColorLabel(_paint)}'),
                          )
                        : Center(
                            key: const ValueKey('note'),
                            child: Text(
                              _imported != null
                                  ? [
                                      if (_imported!.attribution != null) _imported!.attribution!,
                                      if (_imported!.license != null) _imported!.license!,
                                    ].join(' · ')
                                  : 'Simplified studio model generated from published dimensions',
                              textAlign: TextAlign.center,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(fontSize: 11, color: AppColors.textTertiary),
                            ),
                          ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _RoundToggle extends StatelessWidget {
  final String tooltip;
  final IconData icon;
  final bool active;
  final VoidCallback onTap;

  const _RoundToggle({
    required this.tooltip,
    required this.icon,
    required this.active,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: Material(
        color: active ? Colors.white : AppColors.glassFill,
        shape: const CircleBorder(side: BorderSide(color: AppColors.glassBorder)),
        child: InkWell(
          customBorder: const CircleBorder(),
          onTap: onTap,
          child: SizedBox(
            width: 40,
            height: 40,
            child: Icon(icon, size: 19, color: active ? Colors.black : Colors.white),
          ),
        ),
      ),
    );
  }
}

/// Opens or shuts part of the model. It never sends anything to the car.
class _PanelToggle extends StatelessWidget {
  final String label;
  final bool open;
  final VoidCallback onTap;

  const _PanelToggle({super.key, required this.label, required this.open, required this.onTap});

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      toggled: open,
      label: '$label on the 3D model',
      excludeSemantics: true,
      onTap: onTap,
      child: Material(
        color: open ? Colors.white : AppColors.glassFill,
        shape: const StadiumBorder(side: BorderSide(color: AppColors.glassBorder)),
        child: InkWell(
          customBorder: const StadiumBorder(),
          onTap: onTap,
          child: Container(
            height: 44,
            alignment: Alignment.center,
            padding: const EdgeInsets.symmetric(horizontal: 10),
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(
                label,
                style: TextStyle(
                  fontSize: 13.5,
                  fontWeight: FontWeight.w600,
                  color: open ? Colors.black : Colors.white,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _SpecTile extends StatelessWidget {
  final String label;
  final String value;
  final String secondary;

  const _SpecTile({required this.label, required this.value, required this.secondary});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 8),
      decoration: glassCardDecoration(radius: 14),
      child: Column(
        children: [
          FittedBox(
            fit: BoxFit.scaleDown,
            child: Text(
              value,
              style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
            ),
          ),
          const SizedBox(height: 2),
          FittedBox(
            fit: BoxFit.scaleDown,
            child: Text(
              label.toUpperCase(),
              style: const TextStyle(
                fontSize: 9.5,
                letterSpacing: 0.9,
                color: AppColors.textSecondary,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          Text(
            secondary,
            style: const TextStyle(fontSize: 10, color: AppColors.textTertiary),
          ),
        ],
      ),
    );
  }
}
