// SPDX-License-Identifier: MPL-2.0
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../../../models/vehicle_profile.dart';
import 'car_model.dart';
import 'car_openings.dart';
import 'car_renderer.dart';
import 'gltf_loader.dart';

/// A licensed real-vehicle model loaded from `assets/models/`.
class ImportedCarModel {
  final CarMesh mesh;
  final String? attribution;
  final String? license;

  const ImportedCarModel({required this.mesh, this.attribution, this.license});
}

/// Loads optional `.glb` models listed in `assets/models/models.json`:
///
/// ```json
/// { "models": { "toyota_corolla_2015": {
///     "file": "toyota_corolla_2015.glb", "forward": "+z",
///     "attribution": "…", "license": "CC-BY-4.0" } } }
/// ```
///
/// Keys are [CarShape] keys (the built-in template ids). Any template without
/// an entry, or whose file fails to parse, falls back to the procedural model.
class CarModelRepository {
  static const String manifestPath = 'assets/models/models.json';

  static final Map<String, Future<ImportedCarModel?>> _cache = {};
  static Future<Map<String, dynamic>>? _manifest;

  /// Test hook.
  @visibleForTesting
  static void clearCache() {
    _cache.clear();
    _manifest = null;
  }

  static Future<ImportedCarModel?> load(CarShape shape, {AssetBundle? bundle}) {
    return _cache.putIfAbsent(shape.key, () => _load(shape, bundle ?? rootBundle));
  }

  static Future<Map<String, dynamic>> _readManifest(AssetBundle bundle) async {
    try {
      final raw = await bundle.loadString(manifestPath, cache: false);
      final decoded = jsonDecode(raw);
      final models = decoded is Map ? decoded['models'] : null;
      return models is Map<String, dynamic> ? models : const {};
    } catch (_) {
      return const {};
    }
  }

  static Future<ImportedCarModel?> _load(CarShape shape, AssetBundle bundle) async {
    final manifest = await (_manifest ??= _readManifest(bundle));
    final entry = manifest[shape.key];
    if (entry is! Map || entry['file'] is! String) return null;
    try {
      final data = await bundle.load('assets/models/${entry['file']}');
      final bytes = data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
      final options = ModelImportOptions(
        forward: (entry['forward'] as String?) ?? 'auto',
        yawDegrees: (entry['yawDegrees'] as num?)?.toDouble() ?? 0,
        targetLength: shape.length,
        paintMaterials: [
          for (final m in (entry['paintMaterials'] as List?) ?? const []) m.toString(),
        ],
        maxTriangles: (entry['maxTriangles'] as num?)?.toInt() ?? 24000,
      );
      final mesh = await compute(_parse, (bytes, options));
      return ImportedCarModel(
        mesh: mesh,
        attribution: entry['attribution'] as String?,
        license: entry['license'] as String?,
      );
    } catch (e) {
      debugPrint('3D model for ${shape.key} failed to load, using procedural model: $e');
      return null;
    }
  }

  static CarMesh _parse((Uint8List, ModelImportOptions) args) =>
      parseGlb(args.$1, options: args.$2);
}

/// Renders the licensed model for [shape] when one is bundled, otherwise the
/// procedural studio model. [onModel] reports which one is showing.
class VehicleCar3D extends StatefulWidget {
  final CarShape shape;
  final VehiclePaintColor paintColor;
  final CarCamera camera;
  final bool headlightsOn;
  final bool taillightsOn;
  final double groundRatio;

  /// Doors, hood and trunk; a change swings them there. Imported models are
  /// one solid piece and stay shut.
  final CarOpenings openings;
  final ValueChanged<ImportedCarModel?>? onModel;

  const VehicleCar3D({
    super.key,
    required this.shape,
    required this.paintColor,
    this.camera = CarCamera.hero,
    this.headlightsOn = false,
    this.taillightsOn = false,
    this.groundRatio = 0.78,
    this.openings = CarOpenings.closed,
    this.onModel,
  });

  @override
  State<VehicleCar3D> createState() => _VehicleCar3DState();
}

class _VehicleCar3DState extends State<VehicleCar3D> {
  ImportedCarModel? _model;

  @override
  void initState() {
    super.initState();
    _resolve();
  }

  @override
  void didUpdateWidget(covariant VehicleCar3D old) {
    super.didUpdateWidget(old);
    if (old.shape.key != widget.shape.key) {
      _model = null;
      _resolve();
    }
  }

  void _resolve() {
    final key = widget.shape.key;
    CarModelRepository.load(widget.shape).then((m) {
      if (!mounted || widget.shape.key != key) return;
      setState(() => _model = m);
      widget.onModel?.call(m);
    });
  }

  @override
  Widget build(BuildContext context) {
    return TweenAnimationBuilder<CarOpenings>(
      tween: _OpeningsTween(begin: widget.openings, end: widget.openings),
      duration: const Duration(milliseconds: 750),
      curve: Curves.easeInOutCubic,
      builder: (_, openings, _) => Car3DView(
        shape: widget.shape,
        mesh: _model?.mesh,
        paintColor: widget.paintColor,
        camera: widget.camera,
        headlightsOn: widget.headlightsOn,
        taillightsOn: widget.taillightsOn,
        groundRatio: widget.groundRatio,
        openings: openings,
      ),
    );
  }
}

class _OpeningsTween extends Tween<CarOpenings> {
  _OpeningsTween({super.begin, super.end});

  @override
  CarOpenings lerp(double t) => CarOpenings.lerp(begin!, end!, t);
}
