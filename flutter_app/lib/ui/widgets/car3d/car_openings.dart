// SPDX-License-Identifier: MPL-2.0
import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import 'car_model.dart';

/// Parts of the car that swing on a hinge.
enum CarPanel {
  frontLeftDoor,
  frontRightDoor,
  rearLeftDoor,
  rearRightDoor,
  hood,

  /// Boot lid, liftgate or tailgate.
  trunk;

  bool get isDoor => index < hood.index;
}

/// How far each group of panels stands open: 0 = shut, 1 = fully open.
///
/// This only poses the drawing. The car gives no door, hood or trunk feedback,
/// so never pass this off as the state of the real car.
@immutable
class CarOpenings {
  final double doors, hood, trunk;
  const CarOpenings({this.doors = 0, this.hood = 0, this.trunk = 0});

  static const CarOpenings closed = CarOpenings();

  bool get isClosed => doors <= 0 && hood <= 0 && trunk <= 0;

  double of(CarPanel p) => p.isDoor
      ? doors
      : p == CarPanel.hood
          ? hood
          : trunk;

  static CarOpenings lerp(CarOpenings a, CarOpenings b, double t) => CarOpenings(
        doors: a.doors + (b.doors - a.doors) * t,
        hood: a.hood + (b.hood - a.hood) * t,
        trunk: a.trunk + (b.trunk - a.trunk) * t,
      );

  @override
  bool operator ==(Object other) =>
      other is CarOpenings && other.doors == doors && other.hood == hood && other.trunk == trunk;

  @override
  int get hashCode => Object.hash(doors, hood, trunk);
}

/// Hinge line of a panel; [angle] (radians, right-handed about [axis]) is the
/// fully open position.
class CarHinge {
  final Vec3 pivot, axis;
  final double angle;
  const CarHinge(this.pivot, this.axis, this.angle);
}

/// The closed car plus what is needed to open it.
class CarRig {
  final CarMesh closed;

  /// Per triangle of [closed]: the panel it belongs to (null = fixed body).
  final List<CarPanel?> panels;

  /// Per triangle: part of the outer shell (gets an inside), not a part
  /// stuck on top of it such as a handle or a lamp.
  final List<bool> shell;

  /// Per triangle: hidden under the cabin while shut, left out once open.
  final List<bool> covered;
  final Map<CarPanel, CarHinge> hinges;

  /// Seats, engine bay and load space, only drawn when something is open.
  final CarMesh cabin, engineBay, cargo;

  const CarRig({
    required this.closed,
    required this.panels,
    required this.shell,
    required this.covered,
    required this.hinges,
    required this.cabin,
    required this.engineBay,
    required this.cargo,
  });

  static const double _bodyWall = 0.03, _panelWall = 0.05, _glassWall = 0.012;

  /// Extra depth for the body's inside, so it never sorts in front of the
  /// (larger) outer triangles right next to it.
  static const double _behind = 0.25, _overGlass = -0.4;

  /// Poses the panels. The shell is a single skin, so everything that can now
  /// be seen from behind gets an inner skin, and cut edges get a rim.
  CarMesh pose(CarOpenings o) {
    if (o.isClosed) return closed;
    final pos = <Vec3>[], nrm = <Vec3>[], idx = <int>[];
    final mat = <CarMaterial>[], bias = <double>[];

    int v(Vec3 p, Vec3 n) {
      pos.add(p);
      nrm.add(n);
      return pos.length - 1;
    }

    void tri(int a, int b, int c, CarMaterial m, double z) {
      idx
        ..add(a)
        ..add(b)
        ..add(c);
      mat.add(m);
      bias.add(z);
    }

    // The same point can be several vertices (each with its own normal).
    final weldIds = <(int, int, int), int>{};
    final weld = [
      for (final p in closed.positions)
        weldIds.putIfAbsent(
            ((p.x * 1e4).round(), (p.y * 1e4).round(), (p.z * 1e4).round()), () => weldIds.length),
    ];
    CarPanel? openPanel(int t) {
      final p = panels[t];
      return p != null && o.of(p) > 0 ? p : null;
    }

    // Which side of every directed shell edge is open.
    final edgeOwner = <(int, int), CarPanel?>{};
    for (var t = 0; t < closed.triangleCount; t++) {
      if (!shell[t] || covered[t]) continue;
      for (var k = 0; k < 3; k++) {
        final a = weld[closed.indices[t * 3 + k]], b = weld[closed.indices[t * 3 + (k + 1) % 3]];
        edgeOwner[(a, b)] = openPanel(t);
      }
    }

    final outerIds = <(int, CarPanel?), int>{}, innerIds = <(int, CarPanel?, bool), int>{};
    for (var t = 0; t < closed.triangleCount; t++) {
      if (covered[t]) continue;
      final panel = openPanel(t);
      final hinge = panel == null ? null : hinges[panel]!;
      final angle = hinge == null ? 0.0 : hinge.angle * o.of(panel!);
      Vec3 place(Vec3 p) =>
          hinge == null ? p : hinge.pivot + _rotate(p - hinge.pivot, hinge.axis, angle);
      Vec3 turn(Vec3 n) => hinge == null ? n : _rotate(n, hinge.axis, angle);

      // Windshield and rear window are biased toward the viewer; a raised hood
      // or boot lid stands in front of them.
      final lift = panel == null || panel.isDoor ? 0.0 : _overGlass;
      final m = closed.materials[t], z = closed.depthBias[t] + lift;
      final src = [for (var k = 0; k < 3; k++) closed.indices[t * 3 + k]];
      final out = [
        for (final i in src)
          outerIds.putIfAbsent(
              (i, panel), () => v(place(closed.positions[i]), turn(closed.normals[i]))),
      ];
      tri(out[0], out[1], out[2], m, z);
      if (!shell[t]) continue;

      final glass = m == CarMaterial.glass;
      final wall = glass
          ? _glassWall
          : panel == null
              ? _bodyWall
              : _panelWall;
      final inn = [
        for (final i in src)
          innerIds.putIfAbsent(
              (i, panel, glass),
              () => v(place(closed.positions[i] - closed.normals[i] * wall),
                  turn(closed.normals[i]) * -1)),
      ];
      tri(inn[0], inn[2], inn[1], glass ? CarMaterial.glass : CarMaterial.interior,
          z + (panel == null ? _behind : 0));

      for (var k = 0; k < 3; k++) {
        final n = (k + 1) % 3;
        final back = (weld[src[n]], weld[src[k]]);
        final other = edgeOwner[back];
        // A panel is trimmed all round, the body only where a panel left it.
        final cut = panel != null ? !edgeOwner.containsKey(back) || other != panel : other != null;
        if (!cut) continue;
        final a = pos[out[k]], b = pos[out[n]], a1 = pos[inn[k]], b1 = pos[inn[n]];
        final face = (a1 - a).cross(b1 - a).normalized();
        final q = [v(a, face), v(a1, face), v(b1, face), v(b, face)];
        final rim = glass ? CarMaterial.trim : m;
        tri(q[0], q[1], q[2], rim, z);
        tri(q[0], q[2], q[3], rim, z);
      }
    }

    void add(CarMesh part) {
      final base = pos.length;
      pos.addAll(part.positions);
      nrm.addAll(part.normals);
      idx.addAll(part.indices.map((i) => i + base));
      mat.addAll(part.materials);
      bias.addAll(part.depthBias);
    }

    if (o.doors > 0 || o.trunk > 0) add(cabin);
    if (o.hood > 0) add(engineBay);
    if (o.trunk > 0) add(cargo);

    return CarMesh(
      positions: pos,
      normals: nrm,
      indices: idx,
      materials: mat,
      depthBias: bias,
      length: closed.length,
      width: closed.width,
      height: closed.height,
    );
  }

  /// Rodrigues rotation about a unit [axis].
  static Vec3 _rotate(Vec3 p, Vec3 axis, double angle) {
    final c = math.cos(angle), s = math.sin(angle);
    return p * c + axis.cross(p) * s + axis * (axis.dot(p) * (1 - c));
  }
}
