// SPDX-License-Identifier: MPL-2.0
import 'package:flutter/services.dart';

import '../models/vehicle_capabilities.dart';

/// All bundled pack manifests (`assets/packs/<pack>.json`, synced from
/// `berry_scripts/<pack>/vehicle.json` by `tools/sync_pack_manifests.py`).
class CapabilityCatalog {
  final Map<String, VehicleCapabilities> _packs;

  const CapabilityCatalog(this._packs);

  /// Fails closed: with no manifests every vehicle is telemetry-only.
  const CapabilityCatalog.empty() : _packs = const {};

  static const String assetPrefix = 'assets/packs/';

  Iterable<String> get packs => _packs.keys;

  /// Unknown pack (or no pack) -> telemetry_only with everything unsupported.
  VehicleCapabilities forPack(String? pack) {
    if (pack == null || pack.isEmpty) return VehicleCapabilities.unknown();
    return _packs[pack] ?? VehicleCapabilities.unknown(pack);
  }

  static CapabilityCatalog fromSources(Iterable<String> manifests) {
    final map = <String, VehicleCapabilities>{};
    for (final src in manifests) {
      final caps = VehicleCapabilities.tryParse(src);
      if (caps != null) map[caps.pack] = caps;
    }
    return CapabilityCatalog(map);
  }

  static Future<CapabilityCatalog> load({AssetBundle? bundle}) async {
    final b = bundle ?? rootBundle;
    try {
      final manifest = await AssetManifest.loadFromAssetBundle(b);
      final sources = <String>[];
      for (final key in manifest.listAssets()) {
        if (key.startsWith(assetPrefix) && key.endsWith('.json')) {
          sources.add(await b.loadString(key));
        }
      }
      return fromSources(sources);
    } catch (_) {
      return const CapabilityCatalog.empty();
    }
  }
}
