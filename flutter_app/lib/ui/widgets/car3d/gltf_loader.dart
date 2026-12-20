// SPDX-License-Identifier: MPL-2.0
import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'car_model.dart';

class GlbFormatException implements Exception {
  final String message;
  const GlbFormatException(this.message);
  @override
  String toString() => 'GlbFormatException: $message';
}

/// How to fit an imported model into the app's car frame
/// (+x = front, +y = up, ground at y = 0, centred on x/z).
class ModelImportOptions {
  /// Which model axis points out of the front bumper: '+x', '-x', '+z', '-z',
  /// or 'auto' (the longest horizontal axis, assumed to point forward along +).
  final String forward;

  /// Extra rotation about the vertical axis after [forward] is applied.
  final double yawDegrees;

  /// Uniformly scale so the model's length matches this (metres). Null keeps
  /// the file's own units.
  final double? targetLength;

  /// Material names (case-insensitive substrings) that should take the user's
  /// paint colour, in addition to the built-in name heuristics.
  final List<String> paintMaterials;

  /// Triangle budget for the software renderer; denser meshes are decimated.
  final int maxTriangles;

  const ModelImportOptions({
    this.forward = 'auto',
    this.yawDegrees = 0,
    this.targetLength,
    this.paintMaterials = const [],
    this.maxTriangles = 24000,
  });
}

/// Classifies a glTF material into one of the renderer's surface types.
CarMaterial classifyMaterial(
  String? name, {
  double alpha = 1,
  bool blend = false,
  List<String> paintMaterials = const [],
}) {
  final n = (name ?? '').toLowerCase();
  bool has(List<String> keys) => keys.any(n.contains);
  if (paintMaterials.any((p) => n.contains(p.toLowerCase()))) return CarMaterial.paint;
  if (has(['glass', 'window', 'windscreen', 'windshield'])) return CarMaterial.glass;
  if (has(['tail', 'brake', 'rear_light', 'rearlight', 'reverse'])) return CarMaterial.taillight;
  if (has(['headlight', 'head_light', 'headlamp', 'drl', 'front_light'])) {
    return CarMaterial.headlight;
  }
  if (has(['tire', 'tyre', 'rubber'])) return CarMaterial.tire;
  if (has(['chrome', 'rim', 'alloy', 'wheel_metal'])) return CarMaterial.chrome;
  if (has(['paint', 'carpaint', 'car_paint', 'body', 'exterior'])) return CarMaterial.paint;
  if (blend || alpha < 0.9) return CarMaterial.glass;
  return CarMaterial.custom;
}

/// Parses a binary glTF 2.0 (.glb) file into a [CarMesh].
///
/// Supports triangle primitives with float POSITION / NORMAL and
/// u8 / u16 / u32 indices, node hierarchies (matrix or TRS) and material
/// base-colour factors. Textures, skins, morph targets and Draco
/// compression are not supported.
CarMesh parseGlb(Uint8List bytes, {ModelImportOptions options = const ModelImportOptions()}) {
  final data = ByteData.sublistView(bytes);
  if (bytes.length < 20 || data.getUint32(0, Endian.little) != 0x46546C67) {
    throw const GlbFormatException('not a .glb file (bad magic)');
  }
  if (data.getUint32(4, Endian.little) != 2) {
    throw const GlbFormatException('only glTF 2.0 is supported');
  }
  Map<String, dynamic>? json;
  ByteData? bin;
  var offset = 12;
  while (offset + 8 <= bytes.length) {
    final len = data.getUint32(offset, Endian.little);
    final type = data.getUint32(offset + 4, Endian.little);
    final start = offset + 8;
    if (start + len > bytes.length) throw const GlbFormatException('truncated chunk');
    if (type == 0x4E4F534A) {
      json = jsonDecode(utf8.decode(bytes.sublist(start, start + len))) as Map<String, dynamic>;
    } else if (type == 0x004E4942) {
      bin = ByteData.sublistView(bytes, start, start + len);
    }
    offset = start + len;
  }
  if (json == null) throw const GlbFormatException('missing JSON chunk');
  if (bin == null) throw const GlbFormatException('missing BIN chunk');
  if ((json['extensionsRequired'] as List?)?.isNotEmpty ?? false) {
    throw GlbFormatException(
        'required extensions not supported: ${json['extensionsRequired']}');
  }
  return _GlbImporter(json, bin, options).run();
}

class _GlbImporter {
  final Map<String, dynamic> j;
  final ByteData bin;
  final ModelImportOptions opt;

  _GlbImporter(this.j, this.bin, this.opt);

  final List<Vec3> pos = [];
  final List<Vec3?> nrm = [];
  final List<int> idx = [];
  final List<CarMaterial> mat = [];
  final List<int> colors = [];

  List<dynamic> _list(String key) => (j[key] as List?) ?? const [];

  CarMesh run() {
    final scenes = _list('scenes');
    final sceneIndex = (j['scene'] as int?) ?? 0;
    final List<dynamic> roots = scenes.isNotEmpty
        ? ((scenes[sceneIndex] as Map)['nodes'] as List? ?? const [])
        : List.generate(_list('nodes').length, (i) => i);
    for (final r in roots) {
      _visit(r as int, _identity(), 0);
    }
    if (mat.isEmpty) throw const GlbFormatException('no triangle geometry found');
    _orientAndFit();
    return _decimate(_finish());
  }

  // ---- scene graph --------------------------------------------------------

  static List<double> _identity() => [1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1];

  /// Column-major 4x4 multiply.
  static List<double> _mul(List<double> a, List<double> b) {
    final r = List<double>.filled(16, 0);
    for (var c = 0; c < 4; c++) {
      for (var row = 0; row < 4; row++) {
        var s = 0.0;
        for (var k = 0; k < 4; k++) {
          s += a[k * 4 + row] * b[c * 4 + k];
        }
        r[c * 4 + row] = s;
      }
    }
    return r;
  }

  static List<double> _nodeMatrix(Map node) {
    final m = node['matrix'] as List?;
    if (m != null && m.length == 16) return [for (final v in m) (v as num).toDouble()];
    final t = (node['translation'] as List?)?.map((e) => (e as num).toDouble()).toList() ??
        [0.0, 0.0, 0.0];
    final q = (node['rotation'] as List?)?.map((e) => (e as num).toDouble()).toList() ??
        [0.0, 0.0, 0.0, 1.0];
    final s = (node['scale'] as List?)?.map((e) => (e as num).toDouble()).toList() ??
        [1.0, 1.0, 1.0];
    final x = q[0], y = q[1], z = q[2], w = q[3];
    final r = [
      1 - 2 * (y * y + z * z), 2 * (x * y + z * w), 2 * (x * z - y * w), //
      2 * (x * y - z * w), 1 - 2 * (x * x + z * z), 2 * (y * z + x * w), //
      2 * (x * z + y * w), 2 * (y * z - x * w), 1 - 2 * (x * x + y * y),
    ];
    return [
      r[0] * s[0], r[1] * s[0], r[2] * s[0], 0, //
      r[3] * s[1], r[4] * s[1], r[5] * s[1], 0, //
      r[6] * s[2], r[7] * s[2], r[8] * s[2], 0, //
      t[0], t[1], t[2], 1,
    ];
  }

  void _visit(int nodeIndex, List<double> parent, int depth) {
    if (depth > 64) throw const GlbFormatException('node hierarchy too deep');
    final nodes = _list('nodes');
    if (nodeIndex < 0 || nodeIndex >= nodes.length) return;
    final node = nodes[nodeIndex] as Map;
    final world = _mul(parent, _nodeMatrix(node));
    final meshIndex = node['mesh'] as int?;
    if (meshIndex != null) _addMesh(meshIndex, world);
    for (final c in (node['children'] as List?) ?? const []) {
      _visit(c as int, world, depth + 1);
    }
  }

  // ---- accessors ----------------------------------------------------------

  static const _componentSize = {5120: 1, 5121: 1, 5122: 2, 5123: 2, 5125: 4, 5126: 4};
  static const _typeSize = {'SCALAR': 1, 'VEC2': 2, 'VEC3': 3, 'VEC4': 4};

  List<double> _readFloats(int accessorIndex, int expectComponents) {
    final acc = _list('accessors')[accessorIndex] as Map;
    if (acc['componentType'] != 5126) {
      throw const GlbFormatException('only float vertex attributes are supported');
    }
    if (acc['sparse'] != null) throw const GlbFormatException('sparse accessors unsupported');
    final comps = _typeSize[acc['type']] ?? 0;
    if (comps != expectComponents) throw const GlbFormatException('unexpected accessor type');
    final count = acc['count'] as int;
    final (base, stride) = _viewOf(acc, comps * 4);
    final out = List<double>.filled(count * comps, 0);
    for (var i = 0; i < count; i++) {
      for (var c = 0; c < comps; c++) {
        out[i * comps + c] = bin.getFloat32(base + i * stride + c * 4, Endian.little);
      }
    }
    return out;
  }

  List<int> _readIndices(int accessorIndex) {
    final acc = _list('accessors')[accessorIndex] as Map;
    final ct = acc['componentType'] as int;
    final size = _componentSize[ct];
    if (size == null || ct == 5126) throw const GlbFormatException('bad index type');
    final count = acc['count'] as int;
    final (base, stride) = _viewOf(acc, size);
    return List<int>.generate(count, (i) {
      final o = base + i * stride;
      switch (size) {
        case 1:
          return bin.getUint8(o);
        case 2:
          return bin.getUint16(o, Endian.little);
        default:
          return bin.getUint32(o, Endian.little);
      }
    });
  }

  (int, int) _viewOf(Map acc, int elementSize) {
    final viewIndex = acc['bufferView'] as int?;
    if (viewIndex == null) throw const GlbFormatException('accessor without bufferView');
    final view = _list('bufferViews')[viewIndex] as Map;
    if (((view['buffer'] as int?) ?? 0) != 0) {
      throw const GlbFormatException('external buffers are not supported in .glb');
    }
    final base = ((view['byteOffset'] as int?) ?? 0) + ((acc['byteOffset'] as int?) ?? 0);
    final stride = (view['byteStride'] as int?) ?? elementSize;
    final count = acc['count'] as int;
    if (base + (count - 1) * stride + elementSize > bin.lengthInBytes) {
      throw const GlbFormatException('accessor runs past the binary chunk');
    }
    return (base, stride);
  }

  // ---- geometry -----------------------------------------------------------

  void _addMesh(int meshIndex, List<double> m) {
    final mesh = _list('meshes')[meshIndex] as Map;
    for (final p in (mesh['primitives'] as List?) ?? const []) {
      final prim = p as Map;
      final mode = (prim['mode'] as int?) ?? 4;
      if (mode != 4) continue; // triangles only
      final attrs = prim['attributes'] as Map;
      final posAcc = attrs['POSITION'] as int?;
      if (posAcc == null) continue;
      final raw = _readFloats(posAcc, 3);
      final normalsRaw = attrs['NORMAL'] != null ? _readFloats(attrs['NORMAL'] as int, 3) : null;
      final vCount = raw.length ~/ 3;
      final indices = prim['indices'] != null
          ? _readIndices(prim['indices'] as int)
          : List<int>.generate(vCount, (i) => i);

      final (material, color) = _material(prim['material'] as int?);
      final base = pos.length;
      for (var i = 0; i < vCount; i++) {
        final x = raw[i * 3], y = raw[i * 3 + 1], z = raw[i * 3 + 2];
        pos.add(Vec3(
          m[0] * x + m[4] * y + m[8] * z + m[12],
          m[1] * x + m[5] * y + m[9] * z + m[13],
          m[2] * x + m[6] * y + m[10] * z + m[14],
        ));
        if (normalsRaw != null) {
          final nx = normalsRaw[i * 3], ny = normalsRaw[i * 3 + 1], nz = normalsRaw[i * 3 + 2];
          nrm.add(Vec3(
            m[0] * nx + m[4] * ny + m[8] * nz,
            m[1] * nx + m[5] * ny + m[9] * nz,
            m[2] * nx + m[6] * ny + m[10] * nz,
          ).normalized());
        } else {
          nrm.add(null);
        }
      }
      // A mirroring transform flips winding.
      final det = m[0] * (m[5] * m[10] - m[9] * m[6]) -
          m[4] * (m[1] * m[10] - m[9] * m[2]) +
          m[8] * (m[1] * m[6] - m[5] * m[2]);
      for (var t = 0; t + 2 < indices.length; t += 3) {
        final a = indices[t], b = indices[t + 1], c = indices[t + 2];
        if (a >= vCount || b >= vCount || c >= vCount) {
          throw const GlbFormatException('index out of range');
        }
        if (det < 0) {
          idx..add(base + a)..add(base + c)..add(base + b);
        } else {
          idx..add(base + a)..add(base + b)..add(base + c);
        }
        mat.add(material);
        colors.add(color);
      }
    }
  }

  (CarMaterial, int) _material(int? index) {
    if (index == null) return (CarMaterial.custom, 0xFF8A8F98);
    final m = _list('materials')[index] as Map;
    final pbr = m['pbrMetallicRoughness'] as Map?;
    final f = (pbr?['baseColorFactor'] as List?)?.map((e) => (e as num).toDouble()).toList() ??
        [0.8, 0.8, 0.8, 1.0];
    final kind = classifyMaterial(
      m['name'] as String?,
      alpha: f[3],
      blend: m['alphaMode'] == 'BLEND',
      paintMaterials: opt.paintMaterials,
    );
    int c(double v) => (math.pow(v.clamp(0.0, 1.0), 1 / 2.2) * 255).round(); // linear -> sRGB
    return (kind, 0xFF000000 | (c(f[0]) << 16) | (c(f[1]) << 8) | c(f[2]));
  }

  // ---- orientation & fit ---------------------------------------------------

  void _orientAndFit() {
    var minX = double.infinity, maxX = -double.infinity;
    var minZ = double.infinity, maxZ = -double.infinity;
    for (final p in pos) {
      minX = math.min(minX, p.x);
      maxX = math.max(maxX, p.x);
      minZ = math.min(minZ, p.z);
      maxZ = math.max(maxZ, p.z);
    }
    var forward = opt.forward;
    if (forward == 'auto') forward = (maxX - minX) >= (maxZ - minZ) ? '+x' : '+z';
    // Rotation (about y) taking the model's forward axis onto +x.
    final angle = switch (forward) {
      '+x' => 0.0,
      '-x' => math.pi,
      '+z' => -math.pi / 2,
      '-z' => math.pi / 2,
      _ => throw GlbFormatException('bad forward axis "$forward"'),
    } + opt.yawDegrees * math.pi / 180;
    final c = math.cos(angle), s = math.sin(angle);
    Vec3 rot(Vec3 v) => Vec3(v.x * c - v.z * s, v.y, v.x * s + v.z * c);
    for (var i = 0; i < pos.length; i++) {
      pos[i] = rot(pos[i]);
      final n = nrm[i];
      if (n != null) nrm[i] = rot(n);
    }

    var lo = const Vec3(double.infinity, double.infinity, double.infinity);
    var hi = const Vec3(-double.infinity, -double.infinity, -double.infinity);
    for (final p in pos) {
      lo = Vec3(math.min(lo.x, p.x), math.min(lo.y, p.y), math.min(lo.z, p.z));
      hi = Vec3(math.max(hi.x, p.x), math.max(hi.y, p.y), math.max(hi.z, p.z));
    }
    final len = hi.x - lo.x;
    if (len <= 0) throw const GlbFormatException('degenerate model bounds');
    final scale = opt.targetLength != null ? opt.targetLength! / len : 1.0;
    final cx = (lo.x + hi.x) / 2, cz = (lo.z + hi.z) / 2;
    for (var i = 0; i < pos.length; i++) {
      final p = pos[i];
      pos[i] = Vec3((p.x - cx) * scale, (p.y - lo.y) * scale, (p.z - cz) * scale);
    }
  }

  CarMesh _finish() {
    final acc = List<Vec3>.filled(pos.length, const Vec3(0, 0, 0));
    for (var i = 0; i < idx.length; i += 3) {
      final a = idx[i], b = idx[i + 1], c = idx[i + 2];
      final n = (pos[b] - pos[a]).cross(pos[c] - pos[a]);
      acc[a] = acc[a] + n;
      acc[b] = acc[b] + n;
      acc[c] = acc[c] + n;
    }
    final normals = [for (var i = 0; i < pos.length; i++) (nrm[i] ?? acc[i]).normalized()];
    return _meshFrom(pos, normals, idx, mat, colors);
  }

  static CarMesh _meshFrom(List<Vec3> p, List<Vec3> n, List<int> i, List<CarMaterial> m,
      List<int> colors) {
    var hi = const Vec3(-double.infinity, -double.infinity, -double.infinity);
    var lo = const Vec3(double.infinity, double.infinity, double.infinity);
    for (final v in p) {
      lo = Vec3(math.min(lo.x, v.x), math.min(lo.y, v.y), math.min(lo.z, v.z));
      hi = Vec3(math.max(hi.x, v.x), math.max(hi.y, v.y), math.max(hi.z, v.z));
    }
    return CarMesh(
      positions: p,
      normals: n,
      indices: i,
      materials: m,
      depthBias: List<double>.filled(m.length, 0),
      customColors: colors,
      length: hi.x - lo.x,
      width: hi.z - lo.z,
      height: hi.y - lo.y,
    );
  }

  /// Vertex-clustering decimation down to [ModelImportOptions.maxTriangles].
  CarMesh _decimate(CarMesh mesh) {
    if (mesh.triangleCount <= opt.maxTriangles) return mesh;
    final extent = math.max(mesh.length, math.max(mesh.width, mesh.height));
    for (final res in const [400, 320, 256, 200, 160, 128, 100, 80, 64, 48, 32]) {
      final cell = extent / res;
      final cellOf = <int, int>{};
      final sumP = <Vec3>[], sumN = <Vec3>[];
      final counts = <int>[];
      final remap = List<int>.filled(mesh.positions.length, 0);
      for (var v = 0; v < mesh.positions.length; v++) {
        final p = mesh.positions[v];
        final key = ((p.x / cell).floor() + 1024) +
            ((p.y / cell).floor() + 1024) * 2048 +
            ((p.z / cell).floor() + 1024) * 2048 * 2048;
        final id = cellOf.putIfAbsent(key, () {
          sumP.add(const Vec3(0, 0, 0));
          sumN.add(const Vec3(0, 0, 0));
          counts.add(0);
          return sumP.length - 1;
        });
        sumP[id] = sumP[id] + p;
        sumN[id] = sumN[id] + mesh.normals[v];
        counts[id]++;
        remap[v] = id;
      }
      final ni = <int>[];
      final nm = <CarMaterial>[];
      final nc = <int>[];
      for (var t = 0; t < mesh.triangleCount; t++) {
        final a = remap[mesh.indices[t * 3]];
        final b = remap[mesh.indices[t * 3 + 1]];
        final c = remap[mesh.indices[t * 3 + 2]];
        if (a == b || b == c || a == c) continue;
        ni..add(a)..add(b)..add(c);
        nm.add(mesh.materials[t]);
        nc.add(mesh.customColors![t]);
      }
      if (nm.length <= opt.maxTriangles || res == 32) {
        return _meshFrom(
          [for (var k = 0; k < sumP.length; k++) sumP[k] * (1 / counts[k])],
          [for (final n in sumN) n.normalized()],
          ni,
          nm,
          nc,
        );
      }
    }
    return mesh;
  }
}
