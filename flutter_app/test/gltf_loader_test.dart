import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wican_auto_key/ui/widgets/car3d/car_assets.dart';
import 'package:wican_auto_key/ui/widgets/car3d/car_model.dart';
import 'package:wican_auto_key/ui/widgets/car3d/gltf_loader.dart';

/// Minimal .glb writer: one buffer, primitives of float positions + u16 indices.
Uint8List buildGlb({
  required List<({List<double> positions, List<int> indices, String material, List<double> color})>
      prims,
  Map<String, dynamic>? node,
}) {
  final bin = BytesBuilder();
  final accessors = <Map<String, dynamic>>[];
  final views = <Map<String, dynamic>>[];
  final primitives = <Map<String, dynamic>>[];
  final materials = <Map<String, dynamic>>[];
  void pad() {
    while (bin.length % 4 != 0) {
      bin.addByte(0);
    }
  }

  for (final p in prims) {
    pad();
    final posOffset = bin.length;
    final pb = ByteData(p.positions.length * 4);
    for (var i = 0; i < p.positions.length; i++) {
      pb.setFloat32(i * 4, p.positions[i], Endian.little);
    }
    bin.add(pb.buffer.asUint8List());
    views.add({'buffer': 0, 'byteOffset': posOffset, 'byteLength': pb.lengthInBytes});
    accessors.add({
      'bufferView': views.length - 1,
      'componentType': 5126,
      'count': p.positions.length ~/ 3,
      'type': 'VEC3',
    });
    final posAcc = accessors.length - 1;
    pad();
    final idxOffset = bin.length;
    final ib = ByteData(p.indices.length * 2);
    for (var i = 0; i < p.indices.length; i++) {
      ib.setUint16(i * 2, p.indices[i], Endian.little);
    }
    bin.add(ib.buffer.asUint8List());
    views.add({'buffer': 0, 'byteOffset': idxOffset, 'byteLength': ib.lengthInBytes});
    accessors.add({
      'bufferView': views.length - 1,
      'componentType': 5123,
      'count': p.indices.length,
      'type': 'SCALAR',
    });
    materials.add({
      'name': p.material,
      'pbrMetallicRoughness': {'baseColorFactor': p.color},
    });
    primitives.add({
      'attributes': {'POSITION': posAcc},
      'indices': accessors.length - 1,
      'material': materials.length - 1,
    });
  }
  pad();
  final binBytes = bin.toBytes();
  final json = {
    'asset': {'version': '2.0'},
    'scene': 0,
    'scenes': [
      {
        'nodes': [0]
      }
    ],
    'nodes': [
      {'mesh': 0, ...?node}
    ],
    'meshes': [
      {'primitives': primitives}
    ],
    'materials': materials,
    'accessors': accessors,
    'bufferViews': views,
    'buffers': [
      {'byteLength': binBytes.length}
    ],
  };
  final jsonBytes = utf8.encode(jsonEncode(json));
  final jsonPadded = Uint8List((jsonBytes.length + 3) & ~3)..fillRange(0, (jsonBytes.length + 3) & ~3, 0x20);
  jsonPadded.setRange(0, jsonBytes.length, jsonBytes);

  final out = BytesBuilder();
  final header = ByteData(12)
    ..setUint32(0, 0x46546C67, Endian.little)
    ..setUint32(4, 2, Endian.little)
    ..setUint32(8, 12 + 8 + jsonPadded.length + 8 + binBytes.length, Endian.little);
  out.add(header.buffer.asUint8List());
  out.add((ByteData(8)
        ..setUint32(0, jsonPadded.length, Endian.little)
        ..setUint32(4, 0x4E4F534A, Endian.little))
      .buffer
      .asUint8List());
  out.add(jsonPadded);
  out.add((ByteData(8)
        ..setUint32(0, binBytes.length, Endian.little)
        ..setUint32(4, 0x004E4942, Endian.little))
      .buffer
      .asUint8List());
  out.add(binBytes);
  return out.toBytes();
}

/// Axis-aligned box as 8 corners / 12 triangles (outward winding).
({List<double> positions, List<int> indices}) box(double sx, double sy, double sz,
    {double oy = 0}) {
  final p = <double>[];
  for (final x in [-sx / 2, sx / 2]) {
    for (final y in [oy, oy + sy]) {
      for (final z in [-sz / 2, sz / 2]) {
        p.addAll([x, y, z]);
      }
    }
  }
  // corner index = xi*4 + yi*2 + zi
  const i = [
    0, 1, 3, 0, 3, 2, // -x
    4, 6, 7, 4, 7, 5, // +x
    0, 4, 5, 0, 5, 1, // -y
    2, 3, 7, 2, 7, 6, // +y
    0, 2, 6, 0, 6, 4, // -z
    1, 5, 7, 1, 7, 3, // +z
  ];
  return (positions: p, indices: i);
}

void main() {
  test('imports a z-forward model: orients, centres, grounds, scales and maps materials', () {
    final body = box(1.8, 1.4, 4.0, oy: 0.3); // long axis = z
    final glass = box(1.0, 0.3, 1.0, oy: 1.7);
    final bytes = buildGlb(
      prims: [
        (positions: body.positions, indices: body.indices, material: 'CarPaint_Body', color: [0.5, 0.0, 0.0, 1.0]),
        (positions: glass.positions, indices: glass.indices, material: 'Window_Glass', color: [0.1, 0.1, 0.1, 0.4]),
      ],
      node: {
        'translation': [5.0, 2.0, -3.0]
      },
    );
    final mesh = parseGlb(bytes,
        options: const ModelImportOptions(forward: '+z', targetLength: 4.64));

    expect(mesh.length, closeTo(4.64, 1e-6));
    expect(mesh.width, closeTo(1.8 * 4.64 / 4.0, 1e-6));
    final ys = mesh.positions.map((p) => p.y);
    expect(ys.reduce((a, b) => a < b ? a : b), closeTo(0, 1e-9));
    final xs = mesh.positions.map((p) => p.x);
    expect(xs.reduce((a, b) => a > b ? a : b), closeTo(2.32, 1e-6));
    expect(mesh.triangleCount, 24);
    expect(mesh.materials.where((m) => m == CarMaterial.paint).length, 12);
    expect(mesh.materials.where((m) => m == CarMaterial.glass).length, 12);
    for (final n in mesh.normals) {
      expect(n.length, closeTo(1, 1e-6));
    }
  });

  test('auto orientation picks the longest horizontal axis', () {
    final b = box(1.0, 1.0, 3.0);
    final mesh = parseGlb(
      buildGlb(prims: [(positions: b.positions, indices: b.indices, material: 'x', color: [1, 1, 1, 1])]),
    );
    expect(mesh.length, closeTo(3.0, 1e-6));
    expect(mesh.width, closeTo(1.0, 1e-6));
  });

  test('material heuristics', () {
    expect(classifyMaterial('Tyre_Rubber'), CarMaterial.tire);
    expect(classifyMaterial('TailLight_Red'), CarMaterial.taillight);
    expect(classifyMaterial('Headlamp_Lens'), CarMaterial.headlight);
    expect(classifyMaterial('Chrome_Trim'), CarMaterial.chrome);
    expect(classifyMaterial('Mat.004', alpha: 0.3), CarMaterial.glass);
    expect(classifyMaterial('Mat.004'), CarMaterial.custom);
    expect(classifyMaterial('Mat.004', paintMaterials: ['mat.004']), CarMaterial.paint);
  });

  test('dense models are decimated to the triangle budget', () {
    // 80x80 grid of quads = 12 800 triangles, wavy so it has height.
    const n = 80;
    final p = <double>[];
    for (var i = 0; i <= n; i++) {
      for (var k = 0; k <= n; k++) {
        p.addAll([i / n * 4.0, (i % 3) * 0.01 + 0.5, k / n * 1.8]);
      }
    }
    final idx = <int>[];
    for (var i = 0; i < n; i++) {
      for (var k = 0; k < n; k++) {
        final a = i * (n + 1) + k;
        idx.addAll([a, a + 1, a + n + 2, a, a + n + 2, a + n + 1]);
      }
    }
    final mesh = parseGlb(
      buildGlb(prims: [(positions: p, indices: idx, material: 'Body', color: [1, 1, 1, 1])]),
      options: const ModelImportOptions(maxTriangles: 2000),
    );
    expect(mesh.triangleCount, lessThanOrEqualTo(2000));
    expect(mesh.triangleCount, greaterThan(200));
    expect(mesh.customColors!.length, mesh.triangleCount);
  });

  test('rejects files that are not glb', () {
    expect(() => parseGlb(Uint8List.fromList(List.filled(32, 0))),
        throwsA(isA<GlbFormatException>()));
  });

  group('CarModelRepository', () {
    setUp(CarModelRepository.clearCache);

    test('loads a registered model and falls back when missing or broken', () async {
      final b = box(1.8, 1.4, 4.0);
      final bundle = _MapBundle({
        'assets/models/models.json': utf8.encode(jsonEncode({
          'models': {
            'toyota_corolla_2015': {
              'file': 'corolla.glb',
              'forward': '+z',
              'attribution': 'Test model by Someone',
              'license': 'CC-BY-4.0',
            },
            'honda_pilot_2025': {'file': 'broken.glb'},
          }
        })),
        'assets/models/corolla.glb':
            buildGlb(prims: [(positions: b.positions, indices: b.indices, material: 'Body', color: [1, 1, 1, 1])]),
        'assets/models/broken.glb': Uint8List.fromList([1, 2, 3]),
      });

      final corolla = await CarModelRepository.load(
          CarShape.catalog['toyota_corolla_2015']!, bundle: bundle);
      expect(corolla, isNotNull);
      expect(corolla!.license, 'CC-BY-4.0');
      expect(corolla.mesh.length, closeTo(CarShape.catalog['toyota_corolla_2015']!.length, 1e-6));

      expect(await CarModelRepository.load(CarShape.catalog['honda_pilot_2025']!, bundle: bundle),
          isNull);
      expect(await CarModelRepository.load(CarShape.catalog['honda_crv_2025']!, bundle: bundle),
          isNull);
    });
  });
}

class _MapBundle extends CachingAssetBundle {
  final Map<String, List<int>> files;
  _MapBundle(this.files);

  @override
  Future<ByteData> load(String key) async {
    final f = files[key];
    if (f == null) throw StateError('missing $key');
    return ByteData.sublistView(Uint8List.fromList(f));
  }
}
