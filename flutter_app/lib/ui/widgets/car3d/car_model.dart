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

  static const int _stations = 34;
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
        [0.975, s.hoodRatio * h * 0.93],
        [1.0, s.hoodRatio * h * 0.70],
      ];
    }
    return [
      [0.0, s.deckRatio * h * 0.80],
      [0.03, s.deckRatio * h * 0.97],
      [s.rearGlassBase, s.deckRatio * h],
      [(s.rearGlassBase + s.windshieldBase) / 2, belt * 0.99],
      [s.windshieldBase, belt * 0.95],
      [0.88, s.hoodRatio * h * 0.97],
      [0.96, s.hoodRatio * h * 0.86],
      [1.0, s.hoodRatio * h * 0.55],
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
    final taper = 1 - 0.22 * math.pow(e, 7).toDouble();
    return s.width / 2 * taper;
  }

  CarMesh build() {
    _buildBody();
    _currentBias = -0.35;
    _buildGreenhouse();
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
    final rings = <List<int>>[];
    for (var i = 0; i < _stations; i++) {
      final t = i / (_stations - 1);
      final x = _x(t);
      final top = _spline(_topLine, t);
      final bottom = math.min(_bottomAt(x), top - 0.08);
      final hw = _halfWidth(t);
      final mid = (top + bottom) / 2;
      final hh = (top - bottom) / 2;
      final ring = <int>[];
      for (var k = 0; k < _ring; k++) {
        final a = k / _ring * 2 * math.pi;
        final c = math.cos(a), sn = math.sin(a);
        // Superellipse cross-section: flat sides, rounded shoulders.
        const p = 0.42;
        final z = hw * c.sign * math.pow(c.abs(), p);
        final yy = mid + hh * sn.sign * math.pow(sn.abs(), p);
        ring.add(_v(Vec3(x, yy, z)));
      }
      rings.add(ring);
    }
    for (var i = 0; i + 1 < rings.length; i++) {
      final t = (i + 0.5) / (_stations - 1);
      for (var k = 0; k < _ring; k++) {
        final a = rings[i][k], b = rings[i][(k + 1) % _ring];
        final c = rings[i + 1][(k + 1) % _ring], d = rings[i + 1][k];
        var m = CarMaterial.paint;
        // Lower cladding / bumpers: bottom quarter of the ring.
        final ang = (k + 0.5) / _ring * 2 * math.pi;
        if (math.sin(ang) < -0.80) m = CarMaterial.trim;
        if (s.archCladding &&
            _nearArch((_pos[a] + _pos[b] + _pos[c] + _pos[d]) * 0.25)) {
          m = CarMaterial.trim;
        }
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

  void _buildGreenhouse() {
    const segs = 22;
    const ringPts = 12;
    final t0 = s.rearGlassBase, t1 = s.windshieldBase;
    final rings = <List<int>>[];
    for (var i = 0; i < segs; i++) {
      final t = t0 + (t1 - t0) * i / (segs - 1);
      final x = _x(t);
      final base = _spline(_topLine, t) - 0.01;
      final roof = math.max(math.min(_spline(_roofLine, t), s.height), base + 0.004);
      final hwBase = _halfWidth(t) * 0.90;
      final hwTop = hwBase * 0.80; // tumblehome
      final ring = <int>[];
      for (var k = 0; k < ringPts; k++) {
        // Arc from left base, over the roof, to right base.
        final a = math.pi * k / (ringPts - 1);
        final c = -math.cos(a), sn = math.sin(a);
        final yy = base + (roof - base) * math.pow(sn, 0.35);
        final hw = hwBase + (hwTop - hwBase) * math.pow(sn, 2.5);
        ring.add(_v(Vec3(x, yy.toDouble(), hw * c.sign * math.pow(c.abs(), 0.6))));
      }
      rings.add(ring);
    }
    for (var i = 0; i + 1 < rings.length; i++) {
      for (var k = 0; k + 1 < ringPts; k++) {
        final a = rings[i][k], b = rings[i][k + 1];
        final c = rings[i + 1][k + 1], d = rings[i + 1][k];
        // Roof panel (top-most strips) in paint, the rest glass; B-pillar
        // band in black trim.
        final roofStrip = k >= 4 && k < ringPts - 5;
        final tMid = t0 + (t1 - t0) * (i + 0.5) / (segs - 1);
        final pillar = !roofStrip &&
            ((tMid - (s.roofRear + s.roofFront) / 2 - 0.02).abs() < 0.012);
        final m = roofStrip ? CarMaterial.paint : (pillar ? CarMaterial.trim : CarMaterial.glass);
        _tri(a, b, c, m);
        _tri(a, c, d, m);
      }
    }
  }

  void _buildLights() {
    final h = s.height;
    // Front light bars (slim, Tesla/Rivian-style signatures).
    for (final side in [-1.0, 1.0]) {
      final tFront = 0.985;
      final y = _spline(_topLine, tFront) - 0.06;
      final zIn = side * s.width * 0.18, zOut = side * _halfWidth(tFront) * 0.95;
      final x = _x(tFront) + 0.025;
      _quad(Vec3(x, y + 0.045, zIn), Vec3(x - 0.10, y + 0.06, zOut),
          Vec3(x - 0.10, y - 0.01, zOut), Vec3(x, y - 0.005, zIn), CarMaterial.headlight,
          const Vec3(1, 0, 0), side < 0);
      // Tail light bar wraps to the rear face.
      final tRear = 0.012;
      final yr = _spline(_topLine, tRear) - (s.style == VehicleBodyStyle.truck ? h * 0.12 : 0.07);
      final xr = _x(tRear) - 0.02;
      final zr = side * _halfWidth(tRear) * 0.97;
      _quad(Vec3(xr, yr + 0.06, side * s.width * 0.08), Vec3(xr + 0.09, yr + 0.06, zr),
          Vec3(xr + 0.09, yr - 0.03, zr), Vec3(xr, yr - 0.03, side * s.width * 0.08),
          CarMaterial.taillight, const Vec3(-1, 0, 0), side > 0);
    }
  }

  bool _nearArch(Vec3 p) {
    final r = s.wheelRadius;
    for (final ax in [_frontAxleX, _rearAxleX]) {
      final dx = p.x - ax, dy = p.y - r;
      final d = math.sqrt(dx * dx + dy * dy);
      if (d < r * 1.42 && d > r * 0.9 && p.y > r * 0.6 && p.z.abs() > s.width * 0.30) {
        return true;
      }
    }
    return false;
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
      final mid = (s.roofRear + s.roofFront) / 2;
      final halfSpan = (s.roofFront - s.roofRear) * 0.36;
      final len = halfSpan * 2 * s.length;
      for (final side in [-1.0, 1.0]) {
        final zr = side * _halfWidth(mid) * 0.90 * 0.80 * 0.80;
        _box(Vec3(_x(mid), s.height - 0.005, zr), Vec3(len / 2, 0.018, 0.022),
            CarMaterial.trim);
      }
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

  void _quad(Vec3 a, Vec3 b, Vec3 c, Vec3 d, CarMaterial m, Vec3 n, bool flip) {
    final ia = _v(a, n), ib = _v(b, n), ic = _v(c, n), id = _v(d, n);
    if (flip) {
      _tri(ia, ic, ib, m);
      _tri(ia, id, ic, m);
    } else {
      _tri(ia, ib, ic, m);
      _tri(ia, ic, id, m);
    }
  }

  void _buildWheel(double ax, double side) {
    const segs = 22;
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
    // Sidewall ring + rim face with alternating spoke wedges.
    final face = Vec3(0, 0, side);
    final zf = zOuter + side * 0.004;
    final center = _v(Vec3(ax, cy, zf + side * 0.02), face);
    final rimR = r * 0.68;
    final rimPts = <int>[], wallIn = <int>[], wallOut = <int>[];
    for (var k = 0; k < segs; k++) {
      final a = k / segs * 2 * math.pi;
      rimPts.add(_v(Vec3(ax + math.cos(a) * rimR, cy + math.sin(a) * rimR, zf), face));
      wallIn.add(_v(Vec3(ax + math.cos(a) * rimR, cy + math.sin(a) * rimR, zf), face));
      wallOut.add(_v(Vec3(ax + math.cos(a) * r, cy + math.sin(a) * r, zOuter), face));
    }
    for (var k = 0; k < segs; k++) {
      final m = (k % 2 == 0) ? CarMaterial.rim : CarMaterial.rimDark;
      final a = rimPts[k], b = rimPts[(k + 1) % segs];
      if (side > 0) {
        _tri(center, a, b, m);
      } else {
        _tri(center, b, a, m);
      }
      final wa = wallIn[k], wb = wallIn[(k + 1) % segs];
      final oa = wallOut[k], ob = wallOut[(k + 1) % segs];
      if (side > 0) {
        _tri(wa, oa, ob, CarMaterial.tire);
        _tri(wa, ob, wb, CarMaterial.tire);
      } else {
        _tri(wa, ob, oa, CarMaterial.tire);
        _tri(wa, wb, ob, CarMaterial.tire);
      }
    }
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
