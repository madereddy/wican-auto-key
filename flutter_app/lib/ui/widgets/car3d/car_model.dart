// SPDX-License-Identifier: MPL-2.0
import 'dart:math' as math;

import '../../../models/vehicle_profile.dart';

/// A 3D point / direction (metres). Tiny on purpose: the renderer only needs
/// add, scale, dot, cross and normalise.
class Vec3 {
  final double x, y, z;
  const Vec3(this.x, this.y, this.z);

  Vec3 operator +(Vec3 o) => Vec3(x + o.x, y + o.y, z + o.z);
  Vec3 operator -(Vec3 o) => Vec3(x - o.x, y - o.y, z - o.z);
  Vec3 operator *(double s) => Vec3(x * s, y * s, z * s);
  double dot(Vec3 o) => x * o.x + y * o.y + z * o.z;
  Vec3 cross(Vec3 o) => Vec3(y * o.z - z * o.y, z * o.x - x * o.z, x * o.y - y * o.x);
  double get length => math.sqrt(x * x + y * y + z * z);
  Vec3 normalized() {
    final l = length;
    return l == 0 ? this : Vec3(x / l, y / l, z / l);
  }
}

/// Surface finish of a triangle; the renderer maps each to a shading model.
enum CarMaterial {
  paint,
  glass,
  tire,
  rim,
  rimDark,
  trim,
  chrome,
  bedliner,
  headlight,
  taillight,

  /// Imported-model surface with its own base colour (see [CarMesh.customColors]).
  custom,
}

/// Front-end design language, so each model reads as itself at a glance.
enum GrilleStyle {
  /// Slim upper slot over a large trapezoid lower intake (2015 Corolla).
  lowerTrapezoid,

  /// Slim upper grille, modest lower intake (2015 Camry, 2025 Civic/Accord).
  slimUpper,

  /// Tall upright SUV grille (CR-V, Pilot).
  tallUpright,

  /// Big bold octagon / truck grille (2025 RAV4, Tacoma).
  bold,
}

class CarMesh {
  final List<Vec3> positions;
  final List<Vec3> normals; // per vertex (smooth shading)
  final List<int> indices; // 3 per triangle
  final List<CarMaterial> materials; // 1 per triangle

  /// ARGB base colour per triangle for [CarMaterial.custom] (imported models).
  final List<int>? customColors;

  /// Per-triangle depth bias (metres, negative = drawn later). Parts that sit
  /// on top of the body shell (glass, light bars) are biased forward so the
  /// painter's-algorithm sort never lets the shell poke through them.
  final List<double> depthBias;

  /// Bounding size, for framing the camera.
  final double length, width, height;

  const CarMesh({
    required this.positions,
    required this.normals,
    required this.indices,
    required this.materials,
    required this.depthBias,
    this.customColors,
    required this.length,
    required this.width,
    required this.height,
  });

  int get triangleCount => materials.length;
}

/// Overall proportions of one vehicle, in metres, plus a few styling knobs.
///
/// These are original, simplified studio models generated from published
/// exterior dimensions — not manufacturer CAD data.
class CarShape {
  final String key;
  final VehicleBodyStyle style;
  final double length, width, height, wheelbase;
  final double wheelRadius;
  final double groundClearance;
  final double frontOverhang;

  /// Fractions of length (0 = rear bumper, 1 = front bumper).
  final double windshieldBase, roofFront, roofRear, rearGlassBase;

  /// Heights as a fraction of [height].
  final double beltRatio, hoodRatio, deckRatio;

  /// Truck only: front of the bed as a fraction of length.
  final double bedFront;

  /// Styling cues.
  final GrilleStyle grille;
  final bool chromeWing; // Honda's chrome bar over the grille
  final bool roofRails;
  final bool archCladding; // black plastic wheel-arch flares

  const CarShape({
    required this.key,
    required this.style,
    required this.length,
    required this.width,
    required this.height,
    required this.wheelbase,
    required this.wheelRadius,
    required this.groundClearance,
    required this.frontOverhang,
    required this.windshieldBase,
    required this.roofFront,
    required this.roofRear,
    required this.rearGlassBase,
    required this.beltRatio,
    required this.hoodRatio,
    required this.deckRatio,
    this.bedFront = 0,
    this.grille = GrilleStyle.slimUpper,
    this.chromeWing = false,
    this.roofRails = false,
    this.archCladding = false,
  });

  // ---- Catalogue: one shape per built-in template -------------------------

  static const CarShape _sedan = CarShape(
    key: 'sedan',
    style: VehicleBodyStyle.sedan,
    length: 4.64, width: 1.78, height: 1.46, wheelbase: 2.70,
    wheelRadius: 0.315, groundClearance: 0.15, frontOverhang: 0.93,
    windshieldBase: 0.70, roofFront: 0.58, roofRear: 0.35, rearGlassBase: 0.22,
    beltRatio: 0.63, hoodRatio: 0.58, deckRatio: 0.66,
  );

  static const CarShape _suv = CarShape(
    key: 'suv',
    style: VehicleBodyStyle.suv,
    length: 4.69, width: 1.86, height: 1.69, wheelbase: 2.70,
    wheelRadius: 0.36, groundClearance: 0.21, frontOverhang: 0.92,
    windshieldBase: 0.74, roofFront: 0.62, roofRear: 0.10, rearGlassBase: 0.03,
    beltRatio: 0.60, hoodRatio: 0.58, deckRatio: 0.62,
    grille: GrilleStyle.tallUpright, roofRails: true, archCladding: true,
  );

  static const CarShape _truck = CarShape(
    key: 'truck',
    style: VehicleBodyStyle.truck,
    length: 5.39, width: 1.91, height: 1.79, wheelbase: 3.30,
    wheelRadius: 0.39, groundClearance: 0.24, frontOverhang: 0.95,
    windshieldBase: 0.76, roofFront: 0.67, roofRear: 0.43, rearGlassBase: 0.42,
    beltRatio: 0.62, hoodRatio: 0.62, deckRatio: 0.60, bedFront: 0.40,
    grille: GrilleStyle.bold, archCladding: true,
  );

  static final Map<String, CarShape> catalog = {
    'toyota_corolla_2015': _sedan.copyWith(
      key: 'toyota_corolla_2015', grille: GrilleStyle.lowerTrapezoid),
    'toyota_camry_2015': _sedan.copyWith(
      key: 'toyota_camry_2015', length: 4.85, width: 1.82, height: 1.47, wheelbase: 2.775,
      wheelRadius: 0.33, roofRear: 0.33),
    'honda_civic_2015': _sedan.copyWith(
      key: 'honda_civic_2015', length: 4.55, width: 1.75, height: 1.43, wheelbase: 2.67,
      windshieldBase: 0.72, roofFront: 0.60, chromeWing: true),
    'honda_accord_2015': _sedan.copyWith(
      key: 'honda_accord_2015', length: 4.87, width: 1.85, height: 1.47, wheelbase: 2.775,
      wheelRadius: 0.33, chromeWing: true),
    // 2025 sedans: lower, longer, fastback rooflines.
    'honda_civic_2025': _sedan.copyWith(
      key: 'honda_civic_2025', length: 4.67, width: 1.80, height: 1.42, wheelbase: 2.735,
      wheelRadius: 0.33, roofRear: 0.30, rearGlassBase: 0.14, deckRatio: 0.64),
    'honda_accord_2025': _sedan.copyWith(
      key: 'honda_accord_2025', length: 4.97, width: 1.86, height: 1.45, wheelbase: 2.83,
      wheelRadius: 0.34, roofRear: 0.30, rearGlassBase: 0.13, deckRatio: 0.65),
    'toyota_camry_2025': _sedan.copyWith(
      key: 'toyota_camry_2025', length: 4.92, width: 1.84, height: 1.445, wheelbase: 2.825,
      wheelRadius: 0.34, roofRear: 0.31, rearGlassBase: 0.17, hoodRatio: 0.56,
      grille: GrilleStyle.lowerTrapezoid),
    'toyota_rav4_2015': _suv.copyWith(
      key: 'toyota_rav4_2015', length: 4.57, width: 1.845, height: 1.66, wheelbase: 2.66,
      wheelRadius: 0.35, roofRear: 0.12, rearGlassBase: 0.05, grille: GrilleStyle.slimUpper),
    'honda_crv_2025': _suv.copyWith(key: 'honda_crv_2025', roofRails: false),
    'toyota_rav4_2025': _suv.copyWith(
      key: 'toyota_rav4_2025', length: 4.60, width: 1.855, height: 1.68, wheelbase: 2.69,
      wheelRadius: 0.37, hoodRatio: 0.61, grille: GrilleStyle.bold),
    // Three-row SUV: long, tall, upright tailgate.
    'honda_pilot_2025': _suv.copyWith(
      key: 'honda_pilot_2025', length: 5.08, width: 2.00, height: 1.80, wheelbase: 2.89,
      wheelRadius: 0.375, groundClearance: 0.20, windshieldBase: 0.76, roofFront: 0.65,
      roofRear: 0.06, rearGlassBase: 0.02, hoodRatio: 0.60),
    'toyota_tacoma_2025': _truck.copyWith(key: 'toyota_tacoma_2025'),
  };

  /// Best shape for a profile: exact template id, then a name match, then the
  /// body-style default (custom vehicles).
  static CarShape forVehicle(VehicleProfile v) {
    final byId = catalog[v.id];
    if (byId != null && byId.style == v.bodyStyle) return byId;
    final name = v.name.toLowerCase();
    final year2025 = !name.contains('2015');
    const keywords = {
      'corolla': ['toyota_corolla_2015', 'toyota_corolla_2015'],
      'camry': ['toyota_camry_2015', 'toyota_camry_2025'],
      'civic': ['honda_civic_2015', 'honda_civic_2025'],
      'accord': ['honda_accord_2015', 'honda_accord_2025'],
      'rav4': ['toyota_rav4_2015', 'toyota_rav4_2025'],
      'cr-v': ['honda_crv_2025', 'honda_crv_2025'],
      'crv': ['honda_crv_2025', 'honda_crv_2025'],
      'pilot': ['honda_pilot_2025', 'honda_pilot_2025'],
      'tacoma': ['toyota_tacoma_2025', 'toyota_tacoma_2025'],
    };
    for (final e in keywords.entries) {
      if (name.contains(e.key)) {
        final s = catalog[e.value[year2025 ? 1 : 0]]!;
        if (s.style == v.bodyStyle) return s;
      }
    }
    return forStyle(v.bodyStyle);
  }

  static CarShape forStyle(VehicleBodyStyle style) {
    switch (style) {
      case VehicleBodyStyle.sedan:
        return _sedan;
      case VehicleBodyStyle.suv:
        return _suv;
      case VehicleBodyStyle.truck:
        return _truck;
    }
  }

  CarShape copyWith({
    String? key,
    double? length,
    double? width,
    double? height,
    double? wheelbase,
    double? wheelRadius,
    double? groundClearance,
    double? windshieldBase,
    double? roofFront,
    double? roofRear,
    double? rearGlassBase,
    double? hoodRatio,
    double? deckRatio,
    GrilleStyle? grille,
    bool? chromeWing,
    bool? roofRails,
    bool? archCladding,
  }) {
    return CarShape(
      key: key ?? this.key,
      style: style,
      length: length ?? this.length,
      width: width ?? this.width,
      height: height ?? this.height,
      wheelbase: wheelbase ?? this.wheelbase,
      wheelRadius: wheelRadius ?? this.wheelRadius,
      groundClearance: groundClearance ?? this.groundClearance,
      frontOverhang: frontOverhang,
      windshieldBase: windshieldBase ?? this.windshieldBase,
      roofFront: roofFront ?? this.roofFront,
      roofRear: roofRear ?? this.roofRear,
      rearGlassBase: rearGlassBase ?? this.rearGlassBase,
      beltRatio: beltRatio,
      hoodRatio: hoodRatio ?? this.hoodRatio,
      deckRatio: deckRatio ?? this.deckRatio,
      bedFront: bedFront,
      grille: grille ?? this.grille,
      chromeWing: chromeWing ?? this.chromeWing,
      roofRails: roofRails ?? this.roofRails,
      archCladding: archCladding ?? this.archCladding,
    );
  }

  // ---- Mesh generation ----------------------------------------------------

  static final Map<String, CarMesh> _cache = {};

  /// Builds (and caches) the triangle mesh.
  CarMesh build() => _cache.putIfAbsent(_cacheKey, () => _CarMeshBuilder(this).build());

  String get _cacheKey =>
      '$key|$length|$width|$height|$wheelbase|$wheelRadius|$windshieldBase|$roofRear|$rearGlassBase|$deckRatio|$hoodRatio|$grille|$chromeWing|$roofRails|$archCladding';
}

/// Catmull-Rom interpolation through sorted (t, y) control points.
double _spline(List<List<double>> pts, double t) {
  if (t <= pts.first[0]) return pts.first[1];
  if (t >= pts.last[0]) return pts.last[1];
  var i = 0;
  while (i < pts.length - 2 && t > pts[i + 1][0]) {
    i++;
  }
  final p0 = pts[math.max(i - 1, 0)], p1 = pts[i], p2 = pts[i + 1];
  final p3 = pts[math.min(i + 2, pts.length - 1)];
  final u = (t - p1[0]) / (p2[0] - p1[0]);
  final m1 = (p2[1] - p0[1]) / (p2[0] - p0[0]) * (p2[0] - p1[0]) * 0.5;
  final m2 = (p3[1] - p1[1]) / (p3[0] - p1[0]) * (p2[0] - p1[0]) * 0.5;
  final u2 = u * u, u3 = u2 * u;
  return (2 * u3 - 3 * u2 + 1) * p1[1] +
      (u3 - 2 * u2 + u) * m1 +
      (-2 * u3 + 3 * u2) * p2[1] +
      (u3 - u2) * m2;
}

class _CarMeshBuilder {
  final CarShape s;
  _CarMeshBuilder(this.s);

  final List<Vec3> _pos = [];
  final List<Vec3?> _nrm = []; // explicit normal, or null = derive smooth
  final List<int> _idx = [];
  final List<CarMaterial> _mat = [];
  final List<double> _bias = [];
  double _currentBias = 0;

  static const int _ring = 28;

  int _v(Vec3 p, [Vec3? n]) {
    _pos.add(p);
    _nrm.add(n);
    return _pos.length - 1;
  }

  void _tri(int a, int b, int c, CarMaterial m) {
    _idx..add(a)..add(b)..add(c);
    _mat.add(m);
    _bias.add(_currentBias);
  }

  double _x(double t) => -s.length / 2 + t * s.length;

  late final double _frontAxleX = s.length / 2 - s.frontOverhang;
  late final double _rearAxleX = _frontAxleX - s.wheelbase;

  /// Top line of the lower body (hood, belt, deck), metres.
  late final List<List<double>> _topLine = () {
    final h = s.height;
    final belt = s.beltRatio * h;
    if (s.style == VehicleBodyStyle.truck) {
      return [
        [0.0, belt * 0.92],
        [0.02, belt],
        [s.bedFront, belt],
        [s.windshieldBase, belt],
        [0.90, s.hoodRatio * h],
        [0.975, s.hoodRatio * h * 0.95],
        [1.0, s.hoodRatio * h * 0.82],
      ];
    }
    return [
      [0.0, s.deckRatio * h * 0.80],
      [0.03, s.deckRatio * h * 0.97],
      [s.rearGlassBase, s.deckRatio * h],
      [(s.rearGlassBase + s.windshieldBase) / 2, belt * 0.99],
      [s.windshieldBase, math.max(belt * 0.95, s.hoodRatio * h * 1.01)],
      [0.88, s.hoodRatio * h * 0.98],
      [0.955, s.hoodRatio * h * 0.90],
      [0.985, s.hoodRatio * h * 0.82],
      [1.0, s.hoodRatio * h * 0.70],
    ];
  }();

  /// Roof line over the greenhouse span.
  late final List<List<double>> _roofLine = () {
    final h = s.height;
    final base0 = _spline(_topLine, s.rearGlassBase);
    final base1 = _spline(_topLine, s.windshieldBase);
    final roofMid = (s.roofRear + s.roofFront) / 2;
    return [
      [s.rearGlassBase, base0],
      [s.roofRear, h * 0.985],
      [roofMid, h],
      [s.roofFront, h * 0.985],
      [s.windshieldBase, base1],
    ];
  }();

  double _bottomAt(double x) {
    var bottom = s.groundClearance;
    final r = s.wheelRadius * 1.12;
    for (final ax in [_frontAxleX, _rearAxleX]) {
      final dx = (x - ax).abs();
      if (dx < r) {
        bottom = math.max(bottom, s.wheelRadius + math.sqrt(r * r - dx * dx) * 0.92);
      }
    }
    return bottom;
  }

  /// Half width with rounded corners at the bumpers (plan view).
  double _halfWidth(double t) {
    final e = (2 * t - 1).abs();
    final taper = 1 - 0.06 * math.pow(e, 4) - 0.17 * math.pow(e, 16);
    return s.width / 2 * taper;
  }

  /// Superellipse exponent of the body cross-section: flat sides, rounded
  /// shoulders.
  static const double _p = 0.42;

  /// A point on the lower body. [a] runs around the cross-section: 0 = widest
  /// point of the +z side, pi/2 = top, pi = the other side.
  Vec3 _surf(double t, double a) {
    final x = _x(t);
    final top = _spline(_topLine, t);
    final bottom = math.min(_bottomAt(x), top - 0.08);
    final mid = (top + bottom) / 2, hh = (top - bottom) / 2;
    final c = math.cos(a), sn = math.sin(a);
    final up = sn.sign * math.pow(sn.abs(), _p).toDouble();
    // Sides lean in a little above the crease and tuck under at the sill.
    final lean = up > 0 ? 1 - 0.05 * up : 1 - 0.04 * up * up;
    return Vec3(x, mid + hh * up, _halfWidth(t) * lean * c.sign * math.pow(c.abs(), _p));
  }

  /// Body stations: even spacing, plus points that trace each wheel arch so
  /// the cut-outs are round.
  late final List<double> _bodyT = () {
    final ts = <double>{for (var i = 0; i <= 36; i++) i / 36, 0.008, 0.992};
    final r = s.wheelRadius * 1.12;
    for (final ax in [_frontAxleX, _rearAxleX]) {
      for (var k = 0; k <= 12; k++) {
        ts.add((ax + r * 0.999 * math.cos(math.pi * k / 12) + s.length / 2) / s.length);
      }
      for (final e in [-1.0, 1.0]) {
        ts.add((ax + e * r * 1.004 + s.length / 2) / s.length);
      }
    }
    return ts.where((t) => t >= 0 && t <= 1).toList()..sort();
  }();

  /// Shut lines: front door's leading edge, rear door's trailing edge, and the
  /// B-pillar midway between them.
  late final double _doorFront = math.min(
      s.windshieldBase - 0.035, (_frontAxleX - s.wheelRadius * 1.25 + s.length / 2) / s.length);
  late final double _doorRear = math.max((_rearAxleX + s.wheelRadius * 1.05 + s.length / 2) / s.length,
      s.style == VehicleBodyStyle.truck ? s.roofRear + 0.008 : 0);
  late final double _bPillar = (_doorFront + _doorRear) / 2;

  CarMesh build() {
    _buildBody();
    _currentBias = -0.35;
    _buildGreenhouse();
    _currentBias = -0.08;
    _buildDoors();
    _currentBias = -0.30;
    if (s.archCladding) _buildArchCladding();
    _currentBias = -0.45;
    _buildLights();
    _buildDetails();
    _currentBias = 0;
    for (final ax in [_frontAxleX, _rearAxleX]) {
      for (final side in [-1.0, 1.0]) {
        _buildWheel(ax, side);
      }
    }
    return CarMesh(
      positions: _pos,
      normals: _smoothNormals(),
      indices: _idx,
      materials: _mat,
      depthBias: _bias,
      length: s.length,
      width: s.width,
      height: s.height,
    );
  }

  void _buildBody() {
    final rings = <List<int>>[
      for (final t in _bodyT)
        [for (var k = 0; k < _ring; k++) _v(_surf(t, k / _ring * 2 * math.pi))],
    ];
    for (var i = 0; i + 1 < rings.length; i++) {
      final t = (_bodyT[i] + _bodyT[i + 1]) / 2;
      for (var k = 0; k < _ring; k++) {
        final a = rings[i][k], b = rings[i][(k + 1) % _ring];
        final c = rings[i + 1][(k + 1) % _ring], d = rings[i + 1][k];
        var m = CarMaterial.paint;
        // Lower cladding / bumpers: bottom quarter of the ring.
        final ang = (k + 0.5) / _ring * 2 * math.pi;
        if (math.sin(ang) < -0.80) m = CarMaterial.trim;
        if (s.style == VehicleBodyStyle.truck && t < s.bedFront - 0.01 && t > 0.02 &&
            math.sin(ang) > 0.93) {
          m = CarMaterial.bedliner;
        }
        _tri(a, c, b, m);
        _tri(a, d, c, m);
      }
    }
    // End caps (bumpers).
    for (final end in [0, rings.length - 1]) {
      final ring = rings[end];
      var cx = 0.0, cy = 0.0, cz = 0.0;
      for (final i in ring) {
        cx += _pos[i].x;
        cy += _pos[i].y;
        cz += _pos[i].z;
      }
      final n = Vec3(end == 0 ? -1 : 1, 0, 0);
      final center = _v(Vec3(cx / ring.length, cy / ring.length, cz / ring.length), n);
      final capRing = [for (final i in ring) _v(_pos[i], n)];
      for (var k = 0; k < _ring; k++) {
        final a = capRing[k], b = capRing[(k + 1) % _ring];
        if (end == 0) {
          _tri(center, a, b, CarMaterial.paint);
        } else {
          _tri(center, b, a, CarMaterial.paint);
        }
      }
    }
  }

  /// Cabin: side windows, windshield and rear window in glass; roof, A- and
  /// C-pillars in body colour; black B-pillar.
  void _buildGreenhouse() {
    final t0 = s.rearGlassBase, t1 = s.windshieldBase;
    final b = _bPillar;
    final suv = s.style == VehicleBodyStyle.suv;
    final c0 = _doorRear - 0.02;
    final ts = <double>{
      for (var i = 0; i <= 22; i++) t0 + (t1 - t0) * i / 22,
      s.roofFront, s.roofRear, b - 0.007, b + 0.007,
      // SUVs have a third side window behind the rear door.
      if (suv) ...[c0 - 0.007, c0 + 0.007, s.roofRear + 0.012],
    }.toList()
      ..sort();
    // Height (0 = belt, 1 = roof) and width (1 = belt) of one half section:
    // side glass up to 2, pillar/roof rail to 3, then the roof or windshield.
    const hs = [0.0, 0.45, 0.86, 0.96, 1.0, 1.0];
    const ws = [1.0, 0.915, 0.82, 0.74, 0.50, 0.0];
    final rings = <List<int>>[];
    for (final t in ts) {
      final belt = _spline(_topLine, t) - 0.05;
      final roof = math.max(math.min(_spline(_roofLine, t), s.height), belt + 0.004);
      final hw = _halfWidth(t) * 0.90;
      Vec3 at(int k, double side) =>
          Vec3(_x(t), belt + (roof - belt) * hs[k], side * hw * ws[k]);
      rings.add([
        for (var k = 0; k < hs.length; k++) _v(at(k, -1)),
        for (var k = hs.length - 2; k >= 0; k--) _v(at(k, 1)),
      ]);
    }
    final n = rings.first.length;
    for (var i = 0; i + 1 < rings.length; i++) {
      final t = (ts[i] + ts[i + 1]) / 2;
      for (var k = 0; k + 1 < n; k++) {
        final fromSide = math.min(k, n - 2 - k); // 0,1 side glass, 2 rail, 3+ top
        final CarMaterial m;
        if (fromSide < 2) {
          m = (t - b).abs() < 0.007 || (suv && (t - c0).abs() < 0.007)
              ? CarMaterial.trim
              : t < s.roofRear - (s.style == VehicleBodyStyle.sedan ? 0.035 : -0.012)
                  ? CarMaterial.paint // C-pillar
                  : CarMaterial.glass;
        } else if (fromSide == 2) {
          m = CarMaterial.paint;
        } else {
          m = t > s.roofFront || t < s.roofRear ? CarMaterial.glass : CarMaterial.paint;
        }
        final a = rings[i][k], b1 = rings[i][k + 1];
        final c = rings[i + 1][k + 1], d = rings[i + 1][k];
        _tri(a, b1, c, m);
        _tri(a, c, d, m);
      }
    }
  }

  /// A panel lying on the body side, given by corners in (t, angle) and lifted
  /// slightly off it. [side] +1 / -1 picks the side of the car.
  void _patch(List<(double, double)> q, double side, CarMaterial m,
      {int nu = 4, int nv = 2, double lift = 0.006}) {
    double a(double v) => side > 0 ? v : math.pi - v;
    Vec3 at(double u, double v) {
      final t = (1 - v) * ((1 - u) * q[0].$1 + u * q[1].$1) + v * ((1 - u) * q[3].$1 + u * q[2].$1);
      final g = (1 - v) * ((1 - u) * q[0].$2 + u * q[1].$2) + v * ((1 - u) * q[3].$2 + u * q[2].$2);
      return _surf(t, a(g)) + Vec3(0, 0, side * lift);
    }

    final ids = [
      for (var j = 0; j <= nv; j++) [for (var i = 0; i <= nu; i++) _v(at(i / nu, j / nv))],
    ];
    for (var j = 0; j < nv; j++) {
      for (var i = 0; i < nu; i++) {
        for (final t in [
          [ids[j][i], ids[j][i + 1], ids[j + 1][i + 1]],
          [ids[j][i], ids[j + 1][i + 1], ids[j + 1][i]],
        ]) {
          final n = (_pos[t[1]] - _pos[t[0]]).cross(_pos[t[2]] - _pos[t[0]]);
          if (n.z * side >= 0) {
            _tri(t[0], t[1], t[2], m);
          } else {
            _tri(t[0], t[2], t[1], m);
          }
        }
      }
    }
  }

  /// Lamps wrap from the flank onto the flat front / rear face.
  void _buildLights() {
    final truck = s.style == VehicleBodyStyle.truck;
    final tall = truck || s.style == VehicleBodyStyle.suv;
    for (final side in [-1.0, 1.0]) {
      double a(double v) => side > 0 ? v : math.pi - v;
      void lamp(double tEdge, double tBack, double lo, double hi, double backLo, double backHi,
          double inward, double innerLift, CarMaterial m) {
        final face = tEdge > 0.5 ? 1.0 : -1.0;
        _patch([(tBack, backLo), (tEdge, lo), (tEdge, hi), (tBack, backHi)], side, m);
        final p0 = _surf(tEdge, a(lo)), p1 = _surf(tEdge, a(hi));
        final x = p0.x + face * 0.007;
        final h = p1.y - p0.y;
        _face([
          Vec3(x, p0.y, p0.z),
          Vec3(x, p1.y, p1.z),
          Vec3(x, p1.y - h * 0.10, p1.z * inward),
          Vec3(x, p0.y + h * innerLift, p0.z * inward),
        ], m, Vec3(face, 0, 0));
      }

      lamp(1.0, tall ? 0.945 : 0.925, 0.09, 0.50, 0.30, 0.56, 0.52, 0.35, CarMaterial.headlight);
      if (tall) {
        lamp(0.0, 0.03, 0.02, 0.62, 0.02, 0.62, truck ? 0.80 : 0.72, 0.0, CarMaterial.taillight);
      } else {
        lamp(0.0, 0.055, 0.10, 0.62, 0.26, 0.62, 0.50, 0.30, CarMaterial.taillight);
      }
    }
  }

  /// Door shut lines and handles.
  void _buildDoors() {
    final front = _doorFront, rear = _doorRear;
    const w = 0.0013;
    for (final side in [-1.0, 1.0]) {
      for (final t in [front, _bPillar, rear]) {
        _patch([(t - w, -0.55), (t + w, -0.55), (t + w, 0.85), (t - w, 0.85)], side,
            CarMaterial.trim, nu: 1, nv: 8, lift: 0.003);
      }
      for (final t in [_bPillar + 0.022, rear + 0.022]) {
        _patch([(t, 0.155), (t + 0.034, 0.155), (t + 0.034, 0.215), (t, 0.215)], side,
            CarMaterial.chrome, nu: 1, nv: 1, lift: 0.018);
      }
    }
  }

  /// Black plastic flares: a band around each wheel arch, laid on the flank.
  void _buildArchCladding() {
    const segs = 20;
    final r0 = s.wheelRadius * 1.12, r1 = s.wheelRadius * 1.30;
    for (final ax in [_frontAxleX, _rearAxleX]) {
      for (final side in [-1.0, 1.0]) {
        Vec3 at(double r, double a) {
          final x = ax + math.cos(a) * r;
          final y = s.wheelRadius * (a < 0 || a > math.pi ? 0.98 : 1) + math.sin(a) * r * 0.96;
          final t = (x + s.length / 2) / s.length;
          // Height -> angle on the cross-section, then the flank at that angle.
          final top = _spline(_topLine, t);
          final bottom = math.min(_bottomAt(x), top - 0.08);
          final up = ((y - (top + bottom) / 2) / ((top - bottom) / 2)).clamp(-0.96, 0.96);
          final g = up.sign * math.asin(math.pow(up.abs(), 1 / _p).toDouble());
          final z = _surf(t, g).z;
          return Vec3(x, y, side * (z + 0.012));
        }

        const from = -0.30, to = math.pi + 0.30;
        for (var k = 0; k < segs; k++) {
          final a0 = from + (to - from) * k / segs, a1 = from + (to - from) * (k + 1) / segs;
          _face([at(r0, a0), at(r1, a0), at(r1, a1), at(r0, a1)], CarMaterial.trim,
              Vec3(0, 0, side));
        }
      }
    }
  }

  /// A planar polygon facing [outward]; winding is fixed up automatically.
  void _face(List<Vec3> pts, CarMaterial m, Vec3 outward) {
    final n = (pts[1] - pts[0]).cross(pts[2] - pts[0]);
    final ordered = n.dot(outward) >= 0 ? pts : pts.reversed.toList();
    final nn = outward.normalized();
    final ids = [for (final p in ordered) _v(p, nn)];
    for (var i = 1; i + 1 < ids.length; i++) {
      _tri(ids[0], ids[i], ids[i + 1], m);
    }
  }

  /// Axis-aligned box (all six faces).
  void _box(Vec3 c, Vec3 half, CarMaterial m) {
    final x0 = c.x - half.x, x1 = c.x + half.x;
    final y0 = c.y - half.y, y1 = c.y + half.y;
    final z0 = c.z - half.z, z1 = c.z + half.z;
    _face([Vec3(x1, y0, z0), Vec3(x1, y1, z0), Vec3(x1, y1, z1), Vec3(x1, y0, z1)], m,
        const Vec3(1, 0, 0));
    _face([Vec3(x0, y0, z0), Vec3(x0, y0, z1), Vec3(x0, y1, z1), Vec3(x0, y1, z0)], m,
        const Vec3(-1, 0, 0));
    _face([Vec3(x0, y1, z0), Vec3(x0, y1, z1), Vec3(x1, y1, z1), Vec3(x1, y1, z0)], m,
        const Vec3(0, 1, 0));
    _face([Vec3(x0, y0, z0), Vec3(x1, y0, z0), Vec3(x1, y0, z1), Vec3(x0, y0, z1)], m,
        const Vec3(0, -1, 0));
    _face([Vec3(x0, y0, z1), Vec3(x1, y0, z1), Vec3(x1, y1, z1), Vec3(x0, y1, z1)], m,
        const Vec3(0, 0, 1));
    _face([Vec3(x0, y0, z0), Vec3(x0, y1, z0), Vec3(x1, y1, z0), Vec3(x1, y0, z0)], m,
        const Vec3(0, 0, -1));
  }

  /// Grille, chrome wing, mirrors, roof rails and rear plate recess.
  void _buildDetails() {
    const fwd = Vec3(1, 0, 0);
    final xf = s.length / 2 + 0.006;
    final yTop = _spline(_topLine, 1.0);
    final yBot = _bottomAt(s.length / 2);
    final span = yTop - yBot;
    final hwFront = _halfWidth(1.0) * 0.80;
    List<Vec3> slot(double z0, double z1, double y0, double y1, {double inset = 0}) => [
          Vec3(xf, y0, -z0),
          Vec3(xf, y0, z0),
          Vec3(xf, y1, z1),
          Vec3(xf, y1, -z1 + inset),
        ];

    switch (s.grille) {
      case GrilleStyle.lowerTrapezoid:
        _face(slot(hwFront * 0.55, hwFront * 0.32, yBot + span * 0.70, yBot + span * 0.84),
            CarMaterial.trim, fwd);
        _face(slot(hwFront * 0.62, hwFront * 0.78, yBot + span * 0.12, yBot + span * 0.58),
            CarMaterial.trim, fwd);
      case GrilleStyle.slimUpper:
        _face(slot(hwFront * 0.62, hwFront * 0.55, yBot + span * 0.62, yBot + span * 0.84),
            CarMaterial.trim, fwd);
        _face(slot(hwFront * 0.55, hwFront * 0.62, yBot + span * 0.14, yBot + span * 0.40),
            CarMaterial.trim, fwd);
      case GrilleStyle.tallUpright:
        _face(slot(hwFront * 0.60, hwFront * 0.66, yBot + span * 0.30, yBot + span * 0.86),
            CarMaterial.trim, fwd);
        _face(slot(hwFront * 0.70, hwFront * 0.70, yBot + span * 0.05, yBot + span * 0.20),
            CarMaterial.trim, fwd);
      case GrilleStyle.bold:
        _face(slot(hwFront * 0.78, hwFront * 0.74, yBot + span * 0.22, yBot + span * 0.88),
            CarMaterial.trim, fwd);
    }
    if (s.chromeWing) {
      _face(slot(hwFront * 0.82, hwFront * 0.86, yBot + span * 0.80, yBot + span * 0.88),
          CarMaterial.chrome, fwd);
    }

    // Side mirrors at the A-pillar base (depth-sorted normally so the far
    // mirror hides behind the cabin).
    _currentBias = 0;
    final tm = s.windshieldBase - 0.03;
    final ym = _spline(_topLine, tm) + 0.035;
    final hwm = _halfWidth(tm) * 0.97;
    for (final side in [-1.0, 1.0]) {
      _box(Vec3(_x(tm), ym, side * (hwm + 0.045)), const Vec3(0.045, 0.04, 0.06),
          CarMaterial.paint);
      _face([
        Vec3(_x(tm) - 0.047, ym - 0.03, side * (hwm + 0.0)),
        Vec3(_x(tm) - 0.047, ym + 0.03, side * (hwm + 0.0)),
        Vec3(_x(tm) - 0.047, ym + 0.03, side * (hwm + 0.095)),
        Vec3(_x(tm) - 0.047, ym - 0.03, side * (hwm + 0.095)),
      ], CarMaterial.glass, const Vec3(-1, 0, 0));
    }
    _currentBias = -0.45;

    // Roof rails.
    if (s.roofRails) {
      _currentBias = -0.9; // on top of the (biased) roof
      final mid = (s.roofRear + s.roofFront) / 2;
      final halfSpan = (s.roofFront - s.roofRear) * 0.36;
      final len = halfSpan * 2 * s.length;
      for (final side in [-1.0, 1.0]) {
        final zr = side * _halfWidth(mid) * 0.90 * 0.80 * 0.80;
        _box(Vec3(_x(mid), s.height - 0.005, zr), Vec3(len / 2, 0.018, 0.022),
            CarMaterial.trim);
      }
      _currentBias = -0.45;
    }

    // Rear licence-plate recess.
    final yr = s.style == VehicleBodyStyle.truck
        ? s.beltRatio * s.height * 0.62
        : _spline(_topLine, 0.0) * 0.78;
    final xr = -s.length / 2 - 0.006;
    _face([
      Vec3(xr, yr - 0.08, -0.17),
      Vec3(xr, yr + 0.08, -0.17),
      Vec3(xr, yr + 0.08, 0.17),
      Vec3(xr, yr - 0.08, 0.17),
    ], CarMaterial.trim, const Vec3(-1, 0, 0));
  }

  void _buildWheel(double ax, double side) {
    const segs = 28;
    final r = s.wheelRadius;
    final tw = s.width * 0.13;
    final zOuter = side * (s.width / 2 - 0.035);
    final zInner = zOuter - side * tw;
    final cy = r;
    final outer = <int>[], inner = <int>[];
    for (var k = 0; k < segs; k++) {
      final a = k / segs * 2 * math.pi;
      final dx = math.cos(a) * r, dy = math.sin(a) * r;
      final n = Vec3(math.cos(a), math.sin(a), 0);
      outer.add(_v(Vec3(ax + dx, cy + dy, zOuter), n));
      inner.add(_v(Vec3(ax + dx, cy + dy, zInner), n));
    }
    for (var k = 0; k < segs; k++) {
      final a = outer[k], b = outer[(k + 1) % segs];
      final c = inner[(k + 1) % segs], d = inner[k];
      if (side < 0) {
        _tri(a, b, c, CarMaterial.tire);
        _tri(a, c, d, CarMaterial.tire);
      } else {
        _tri(a, c, b, CarMaterial.tire);
        _tri(a, d, c, CarMaterial.tire);
      }
    }
    // Inner side, so the far wheels look solid under the car.
    final back = [
      for (var k = 0; k < segs; k++) _pos[inner[k]],
    ];
    _face(back, CarMaterial.tire, Vec3(0, 0, -side));

    // Sidewall, rim lip, dark barrel and five split spokes.
    final face = Vec3(0, 0, side);
    Vec3 at(double radius, double a, double lift) =>
        Vec3(ax + math.cos(a) * radius, cy + math.sin(a) * radius, zOuter + side * lift);
    void ring(double r0, double r1, double l0, double l1, CarMaterial m) {
      for (var k = 0; k < segs; k++) {
        final a0 = k / segs * 2 * math.pi, a1 = (k + 1) / segs * 2 * math.pi;
        _face([at(r0, a0, l0), at(r1, a0, l1), at(r1, a1, l1), at(r0, a1, l0)], m, face);
      }
    }

    final rimR = r * 0.70;
    ring(rimR, r, 0.006, 0, CarMaterial.tire);
    _currentBias = -0.01;
    ring(rimR * 0.92, rimR, 0.004, 0.008, CarMaterial.rim);
    _face([for (var k = 0; k < segs; k++) at(rimR * 0.92, k / segs * 2 * math.pi, 0.002)],
        CarMaterial.rimDark, face);
    _currentBias = -0.03;
    for (var k = 0; k < 5; k++) {
      final a = math.pi / 2 + k * 2 * math.pi / 5;
      for (final e in [-1.0, 1.0]) {
        _face([
          at(rimR * 0.16, a + e * 0.10, 0.012),
          at(rimR * 0.16, a + e * 0.75, 0.012),
          at(rimR * 0.95, a + e * 0.27, 0.008),
          at(rimR * 0.95, a + e * 0.11, 0.008),
        ], CarMaterial.rim, face);
      }
    }
    _currentBias = -0.05;
    _face([for (var k = 0; k < 10; k++) at(rimR * 0.20, k / 10 * 2 * math.pi, 0.014)],
        CarMaterial.rim, face);
    _currentBias = 0;
  }

  List<Vec3> _smoothNormals() {
    final acc = List<Vec3>.filled(_pos.length, const Vec3(0, 0, 0));
    for (var i = 0; i < _idx.length; i += 3) {
      final a = _idx[i], b = _idx[i + 1], c = _idx[i + 2];
      final n = (_pos[b] - _pos[a]).cross(_pos[c] - _pos[a]);
      acc[a] = acc[a] + n;
      acc[b] = acc[b] + n;
      acc[c] = acc[c] + n;
    }
    return [
      for (var i = 0; i < _pos.length; i++) (_nrm[i] ?? acc[i]).normalized(),
    ];
  }
}
