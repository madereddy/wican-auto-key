// SPDX-License-Identifier: MPL-2.0
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import '../../../models/vehicle_profile.dart';
import '../vehicle_silhouette.dart' show paintRamp;
import 'car_model.dart';
import 'car_openings.dart';

/// Orbit camera around the car. [yaw] 0 = pure side view (right side facing
/// the viewer); positive yaw swings the nose toward the viewer.
@immutable
class CarCamera {
  final double yaw;
  final double pitch;
  final double zoom;

  const CarCamera({this.yaw = 0.62, this.pitch = 0.20, this.zoom = 1.0});

  /// Tesla-style three-quarter front hero angle.
  static const CarCamera hero = CarCamera();

  CarCamera copyWith({double? yaw, double? pitch, double? zoom}) => CarCamera(
        yaw: yaw ?? this.yaw,
        pitch: pitch ?? this.pitch,
        zoom: zoom ?? this.zoom,
      );

  @override
  bool operator ==(Object other) =>
      other is CarCamera && other.yaw == yaw && other.pitch == pitch && other.zoom == zoom;

  @override
  int get hashCode => Object.hash(yaw, pitch, zoom);
}

/// Renders a [CarShape] with a dependency-free software rasteriser built on
/// [Canvas.drawVertices]: perspective projection, back-face culling,
/// depth-sorted triangles, Gouraud-shaded studio lighting (key light,
/// sky ambient, specular and a fresnel environment term), plus a soft
/// ground shadow and a fading floor reflection.
class CarRenderPainter extends CustomPainter {
  final CarShape shape;

  /// Imported mesh to draw instead of the procedural [shape] model.
  final CarMesh? mesh;
  final VehiclePaintColor paintColor;
  final CarCamera camera;
  final bool headlightsOn;
  final bool taillightsOn;
  final bool reflection;
  final bool shadow;

  /// Doors, hood and trunk pose; ignored for an imported [mesh].
  final CarOpenings openings;

  /// Fraction of the canvas height where the ground line sits.
  final double groundRatio;

  CarRenderPainter({
    required this.shape,
    this.mesh,
    required this.paintColor,
    this.camera = CarCamera.hero,
    this.headlightsOn = false,
    this.taillightsOn = false,
    this.reflection = true,
    this.shadow = true,
    this.openings = CarOpenings.closed,
    this.groundRatio = 0.78,
  });

  static const Vec3 _light = Vec3(-0.45, 0.78, 0.45);
  static const Vec3 _envSky = Vec3(0.55, 0.65, 0.80);

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final mesh = this.mesh ?? shape.build(openings);
    final proj = _Projector(mesh, camera, size, groundRatio);

    if (shadow) _paintShadow(canvas, proj, mesh);
    if (reflection) {
      final groundY = proj.project(const Vec3(0, 0, 0)).dy;
      final fade = proj.carScreenHeight * 0.55;
      canvas.saveLayer(Offset.zero & size, Paint());
      _paintMesh(canvas, mesh, proj, mirror: true);
      canvas.drawRect(
        Offset.zero & size,
        Paint()
          ..blendMode = BlendMode.dstIn
          ..shader = ui.Gradient.linear(
            Offset(0, groundY),
            Offset(0, groundY + fade),
            [const Color(0x38FFFFFF), const Color(0x00FFFFFF)],
          ),
      );
      canvas.restore();
    }
    _paintMesh(canvas, mesh, proj, mirror: false);
  }

  void _paintShadow(Canvas canvas, _Projector proj, CarMesh mesh) {
    for (final pass in const [(1.12, 0.55, 22.0), (0.92, 0.75, 7.0)]) {
      final path = Path();
      for (var i = 0; i <= 32; i++) {
        final a = i / 32 * 2 * math.pi;
        final p = proj.project(Vec3(
          math.cos(a) * mesh.length / 2 * pass.$1,
          0,
          math.sin(a) * mesh.width / 2 * pass.$1,
        ));
        if (i == 0) {
          path.moveTo(p.dx, p.dy);
        } else {
          path.lineTo(p.dx, p.dy);
        }
      }
      canvas.drawPath(
        path,
        Paint()
          ..color = Colors.black.withValues(alpha: pass.$2)
          ..maskFilter = MaskFilter.blur(BlurStyle.normal, pass.$3),
      );
    }
  }

  void _paintMesh(Canvas canvas, CarMesh mesh, _Projector proj, {required bool mirror}) {
    final n = mesh.positions.length;
    final view = List<Vec3>.filled(n, const Vec3(0, 0, 0));
    final screen = Float32List(n * 2);
    for (var i = 0; i < n; i++) {
      var p = mesh.positions[i];
      if (mirror) p = Vec3(p.x, -p.y, p.z);
      final v = proj.toView(p);
      view[i] = v;
      final s = proj.viewToScreen(v);
      screen[i * 2] = s.dx;
      screen[i * 2 + 1] = s.dy;
    }

    // Cull + depth per triangle.
    final triCount = mesh.triangleCount;
    final visible = <int>[];
    final depth = Float64List(triCount);
    final cam = Vec3(0, 0, proj.distance);
    for (var t = 0; t < triCount; t++) {
      final a = view[mesh.indices[t * 3]];
      final b = view[mesh.indices[t * 3 + 1]];
      final c = view[mesh.indices[t * 3 + 2]];
      var fn = (b - a).cross(c - a);
      if (mirror) fn = fn * -1;
      if (fn.dot(cam - a) <= 0) continue;
      visible.add(t);
      depth[t] = (proj.distance - a.z) +
          (proj.distance - b.z) +
          (proj.distance - c.z) +
          3 * mesh.depthBias[t];
    }
    visible.sort((x, y) => depth[y].compareTo(depth[x]));

    final ramp = paintRamp(paintColor);
    final positions = Float32List(visible.length * 6);
    final colors = Int32List(visible.length * 3);
    var o = 0;
    for (final t in visible) {
      final m = mesh.materials[t];
      for (var k = 0; k < 3; k++) {
        final vi = mesh.indices[t * 3 + k];
        positions[o * 2] = screen[vi * 2];
        positions[o * 2 + 1] = screen[vi * 2 + 1];
        var nrm = mesh.normals[vi];
        if (mirror) nrm = Vec3(nrm.x, -nrm.y, nrm.z);
        colors[o] = _shade(m, proj.rotate(nrm), ramp, mesh.customColors?[t]);
        o++;
      }
    }
    if (visible.isEmpty) return;
    canvas.drawVertices(
      ui.Vertices.raw(ui.VertexMode.triangles, positions, colors: colors),
      BlendMode.dst,
      Paint(),
    );
  }

  int _shade(CarMaterial m, Vec3 n, List<Color> ramp, [int? customColor]) {
    final l = _light.normalized();
    final h = (l + const Vec3(0, 0, 1)).normalized();
    final diff = math.max(0.0, n.dot(l));
    final nh = math.max(0.0, n.dot(h));
    final sky = 0.5 + 0.5 * n.y; // hemispherical ambient
    final fresnel = math.pow(1 - n.z.abs().clamp(0.0, 1.0), 3).toDouble();

    double r, g, b;
    double specK = 0, specPow = 32, ambK = 0.25, envK = 0.0;
    switch (m) {
      case CarMaterial.paint:
        final base = ramp[1];
        r = base.r;
        g = base.g;
        b = base.b;
        specK = 0.9;
        specPow = 48;
        ambK = 0.18 + 0.20 * sky;
        envK = 0.35;
      case CarMaterial.glass:
        r = 0.05;
        g = 0.065;
        b = 0.085;
        specK = 1.1;
        specPow = 70;
        ambK = 0.6;
        envK = 0.45;
      case CarMaterial.tire:
        r = g = b = 0.055;
        specK = 0.05;
        ambK = 0.5;
      case CarMaterial.rim:
        r = 0.66;
        g = 0.68;
        b = 0.72;
        specK = 0.7;
        specPow = 24;
        ambK = 0.35;
      case CarMaterial.rimDark:
        r = g = b = 0.10;
        ambK = 0.6;
      case CarMaterial.trim:
        r = g = b = 0.045;
        specK = 0.25;
        ambK = 0.6;
        envK = 0.1;
      case CarMaterial.chrome:
        r = 0.78;
        g = 0.80;
        b = 0.84;
        specK = 1.2;
        specPow = 20;
        ambK = 0.45;
        envK = 0.6;
      case CarMaterial.custom:
        final c = Color(customColor ?? 0xFF808080);
        r = c.r;
        g = c.g;
        b = c.b;
        specK = 0.5;
        specPow = 30;
        ambK = 0.3;
        envK = 0.15;
      case CarMaterial.bedliner:
        r = g = b = 0.035;
        ambK = 0.7;
      case CarMaterial.interior:
        r = 0.115;
        g = 0.12;
        b = 0.13;
        ambK = 0.55 + 0.35 * sky;
      case CarMaterial.seat:
        r = 0.27;
        g = 0.265;
        b = 0.26;
        specK = 0.08;
        ambK = 0.35 + 0.35 * sky;
      case CarMaterial.headlight:
        if (headlightsOn) return const Color(0xFFF4FAFF).toARGB32();
        r = 0.55;
        g = 0.60;
        b = 0.66;
        specK = 1.0;
        ambK = 0.6;
      case CarMaterial.taillight:
        if (taillightsOn) return const Color(0xFFFF3B3B).toARGB32();
        r = 0.42;
        g = 0.04;
        b = 0.06;
        specK = 0.6;
        ambK = 0.8;
    }

    final lit = ambK + 0.85 * diff;
    final spec = specK * (math.pow(nh, specPow) + 0.08 * math.pow(nh, 6));
    double ch(double base, double env) =>
        (base * lit + spec + envK * fresnel * env).clamp(0.0, 1.0);
    return Color.from(
      alpha: 1,
      red: ch(r, _envSky.x),
      green: ch(g, _envSky.y),
      blue: ch(b, _envSky.z),
    ).toARGB32();
  }

  @override
  bool shouldRepaint(covariant CarRenderPainter old) =>
      old.shape != shape ||
      !identical(old.mesh, mesh) ||
      old.paintColor != paintColor ||
      old.camera != camera ||
      old.headlightsOn != headlightsOn ||
      old.taillightsOn != taillightsOn ||
      old.reflection != reflection ||
      old.shadow != shadow ||
      old.openings != openings ||
      old.groundRatio != groundRatio;
}

class _Projector {
  final double cy0; // model-space y the camera orbits around
  final double cosY, sinY, cosP, sinP;
  final double distance;
  final double focal;
  final Offset origin;
  final double carScreenHeight;

  factory _Projector(CarMesh mesh, CarCamera cam, Size size, double groundRatio) {
    final distance = mesh.length * 3.2;
    final cy0 = mesh.height * 0.45;
    // Fit the car's diagonal footprint into the canvas.
    final span = math.sqrt(mesh.length * mesh.length + mesh.width * mesh.width);
    final fitW = size.width * 0.74 / span;
    final fitH = size.height * 0.62 / (mesh.height * 1.25);
    final scale = math.min(fitW, fitH) * cam.zoom;
    final focal = scale * distance;
    final origin = Offset(size.width / 2, size.height * groundRatio);
    return _Projector._(
      cy0,
      math.cos(cam.yaw),
      math.sin(cam.yaw),
      math.cos(cam.pitch),
      math.sin(cam.pitch),
      distance,
      focal,
      origin,
      mesh.height * scale,
      cy0 * scale,
    );
  }

  _Projector._(this.cy0, this.cosY, this.sinY, this.cosP, this.sinP, this.distance,
      this.focal, Offset origin, this.carScreenHeight, double lift)
      // Origin is placed so the ground under the car lands at groundRatio.
      : origin = origin.translate(0, -lift);

  Vec3 rotate(Vec3 v) {
    final x1 = v.x * cosY - v.z * sinY;
    final z1 = v.x * sinY + v.z * cosY;
    final y2 = v.y * cosP - z1 * sinP;
    final z2 = v.y * sinP + z1 * cosP;
    return Vec3(x1, y2, z2);
  }

  Vec3 toView(Vec3 p) => rotate(Vec3(p.x, p.y - cy0, p.z));

  Offset viewToScreen(Vec3 v) {
    final d = math.max(0.1, distance - v.z);
    return Offset(origin.dx + focal * v.x / d, origin.dy - focal * v.y / d);
  }

  Offset project(Vec3 p) => viewToScreen(toView(p));
}

/// Convenience widget: a 3D car filling its box.
class Car3DView extends StatelessWidget {
  final CarShape shape;
  final CarMesh? mesh;
  final VehiclePaintColor paintColor;
  final CarCamera camera;
  final bool headlightsOn;
  final bool taillightsOn;
  final bool reflection;
  final double groundRatio;
  final CarOpenings openings;

  const Car3DView({
    super.key,
    required this.shape,
    this.mesh,
    required this.paintColor,
    this.camera = CarCamera.hero,
    this.headlightsOn = false,
    this.taillightsOn = false,
    this.reflection = true,
    this.groundRatio = 0.78,
    this.openings = CarOpenings.closed,
  });

  @override
  Widget build(BuildContext context) {
    return RepaintBoundary(
      child: CustomPaint(
        size: Size.infinite,
        painter: CarRenderPainter(
          shape: shape,
          mesh: mesh,
          paintColor: paintColor,
          camera: camera,
          headlightsOn: headlightsOn,
          taillightsOn: taillightsOn,
          reflection: reflection,
          groundRatio: groundRatio,
          openings: openings,
        ),
      ),
    );
  }
}
