// SPDX-License-Identifier: MPL-2.0
import 'dart:convert';
import 'dart:io' show gzip;

import '../models/vehicle_profile.dart';

/// Thrown for any payload that cannot be safely imported. [message] is
/// user-facing.
class VehicleShareException implements Exception {
  final String message;
  const VehicleShareException(this.message);
  @override
  String toString() => message;
}

/// Result of decoding a share payload: a profile that is safe to add
/// (proximity forced OFF, no pairing) plus display info for the preview.
class VehicleSharePreview {
  final VehicleProfile profile;
  final String? berryPack;
  const VehicleSharePreview(this.profile, this.berryPack);
}

/// Versioned, secret-free vehicle setup sharing: `wak1:` + base64url(gzip(JSON)).
///
/// NEVER included: bleDeviceId, bleDeviceName, lastRssi, lastVoltage,
/// securityHardened, or any credential. On import proximity auto-unlock is
/// always disabled — the receiving phone must pair and calibrate first.
class VehicleShareCodec {
  VehicleShareCodec._();

  static const String prefix = 'wak1:';
  static const String linkScheme = 'wicanautokey';
  static const int version = 1;
  static const int maxPayloadChars = 4096;
  static const int maxJsonBytes = 8192;
  static const int _maxText = 60;

  static final RegExp _scriptName = RegExp(r'^veh_[a-z0-9_]{1,40}$');

  /// Built-in pack for a profile when it still matches a known template.
  static String? berryPackFor(VehicleProfile p) {
    for (final t in VehicleProfile.templateCatalog) {
      if (t.name == p.name && t.subtitle == p.subtitle) return t.berryPack;
    }
    return null;
  }

  static Map<String, dynamic> toPayloadMap(VehicleProfile p) {
    final px = p.proximity;
    final pack = p.berryPack ?? berryPackFor(p);
    return {
      'v': version,
      'name': p.name,
      'nick': ?p.nickname,
      'sub': p.subtitle,
      'body': p.bodyStyle.name,
      'paint': p.paintColor.name,
      'trunk': p.trunkLabel,
      'oil': p.supportsFactoryOilTemp,
      'pack': ?pack,
      'sleepV': p.wicanSleepVolts,
      'prox': {
        'unlock': px.unlockRssiDbm,
        'stage1': px.stage1WelcomeLights,
        'lights': px.welcomeLightsRssiDbm,
        'away': px.awayRssiDbm,
        'cool': px.awayCooldownSeconds,
        'samples': px.requiredConfirmSamples,
        'vInterlock': px.enableVoltageInterlock,
        'vCut': px.runningVoltageCutoff,
        'tap': px.requireTapConfirmation,
        'relock': px.walkAwayRelock,
        'relockRssi': px.walkAwayLockRssiDbm,
        'relockWin': px.walkAwayRelockWindowSeconds,
        'lockPrompt': px.lockMeInPrompt,
        'unlockScript': px.unlockScriptName,
        'lightsScript': px.welcomeLightsScriptName,
      },
    };
  }

  static String encode(VehicleProfile p) {
    final bytes = gzip.encode(utf8.encode(jsonEncode(toPayloadMap(p))));
    return '$prefix${base64Url.encode(bytes).replaceAll('=', '')}';
  }

  static String toLink(VehicleProfile p) =>
      '$linkScheme://import?p=${Uri.encodeQueryComponent(encode(p))}';

  /// Accepts a raw `wak1:` payload, a `wicanautokey://import?p=` link, or text
  /// containing either (e.g. a shared message).
  static String extractPayload(String input) {
    final text = input.trim();
    if (text.isEmpty) throw const VehicleShareException('Nothing to import — paste a shared setup.');
    final link = RegExp('$linkScheme://[^\\s]+').firstMatch(text);
    if (link != null) {
      final uri = Uri.tryParse(link.group(0)!);
      final p = uri?.queryParameters['p'];
      if (p == null || p.isEmpty) {
        throw const VehicleShareException('That link does not contain a vehicle setup.');
      }
      return p.trim();
    }
    final m = RegExp('wak\\d+:[A-Za-z0-9_\\-]+').firstMatch(text);
    if (m == null) {
      throw const VehicleShareException("That doesn't look like a WiCAN Auto-Key setup.");
    }
    return m.group(0)!;
  }

  static VehicleSharePreview decode(String input, {Set<String> existingIds = const {}, DateTime? now}) {
    final payload = extractPayload(input);
    if (payload.length > maxPayloadChars) {
      throw const VehicleShareException('That setup is too large to be valid.');
    }
    final colon = payload.indexOf(':');
    final tag = payload.substring(0, colon + 1);
    if (tag != prefix) {
      throw VehicleShareException(
          'Unsupported setup version ($tag). Update WiCAN Auto-Key on both phones and re-share.');
    }
    final Map<String, dynamic> json;
    try {
      var b64 = payload.substring(prefix.length);
      b64 = b64.padRight(b64.length + (4 - b64.length % 4) % 4, '=');
      final raw = gzip.decode(base64Url.decode(b64));
      if (raw.length > maxJsonBytes) {
        throw const VehicleShareException('That setup is too large to be valid.');
      }
      final decoded = jsonDecode(utf8.decode(raw));
      if (decoded is! Map<String, dynamic>) throw const FormatException('not an object');
      json = decoded;
    } on VehicleShareException {
      rethrow;
    } catch (_) {
      throw const VehicleShareException('That setup is damaged or incomplete. Ask for a fresh share.');
    }
    if (json['v'] != version) {
      throw const VehicleShareException(
          'Unsupported setup version. Update WiCAN Auto-Key on both phones and re-share.');
    }

    var id = 'veh_${(now ?? DateTime.now()).millisecondsSinceEpoch}';
    var n = 1;
    while (existingIds.contains(id)) {
      id = 'veh_${(now ?? DateTime.now()).millisecondsSinceEpoch}_${n++}';
    }
    final profile = profileFromMap(json, id: id);
    return VehicleSharePreview(profile, profile.berryPack);
  }

  /// The profile in a [toPayloadMap] map from outside this phone, safe to add:
  /// text cleaned, numbers clamped, unpaired, walk-up OFF. Also used to
  /// restore backups.
  static VehicleProfile profileFromMap(Map<String, dynamic> json, {required String id}) {
    String text(Object? v, String fallback) {
      if (v is! String) return fallback;
      final t = v.replaceAll(RegExp(r'[\x00-\x1F\x7F]'), '').trim();
      if (t.isEmpty) return fallback;
      return t.length > _maxText ? t.substring(0, _maxText) : t;
    }

    int intIn(Object? v, int def, int lo, int hi) =>
        v is num ? v.toInt().clamp(lo, hi) : def;
    double dblIn(Object? v, double def, double lo, double hi) =>
        v is num ? v.toDouble().clamp(lo, hi) : def;
    String script(Object? v, String def) =>
        v is String && _scriptName.hasMatch(v) ? v : def;

    final style = VehicleBodyStyle.values.firstWhere(
      (e) => e.name == json['body'],
      orElse: () => VehicleBodyStyle.sedan,
    );
    final paint = VehiclePaintColor.values.firstWhere(
      (e) => e.name == json['paint'],
      orElse: () => VehiclePaintColor.classicSilver,
    );
    final px = json['prox'] is Map ? Map<String, dynamic>.from(json['prox'] as Map) : <String, dynamic>{};
    const d = ProximityConfig();
    final unlockRssi = intIn(px['unlock'], d.unlockRssiDbm, -90, -45);
    // Relock fade threshold stays >= 8 dB below the unlock threshold (AGENTS.md invariant).
    final relockRssi = intIn(px['relockRssi'], d.walkAwayLockRssiDbm, -90, -70);
    final proximity = ProximityConfig(
      enabled: false, // ALWAYS off: receiving phone must pair + calibrate first.
      unlockRssiDbm: unlockRssi,
      stage1WelcomeLights: px['stage1'] is bool ? px['stage1'] as bool : d.stage1WelcomeLights,
      welcomeLightsRssiDbm: intIn(px['lights'], d.welcomeLightsRssiDbm, -95, -50),
      awayRssiDbm: intIn(px['away'], d.awayRssiDbm, -100, -70),
      awayCooldownSeconds: intIn(px['cool'], d.awayCooldownSeconds, 60, 3600),
      requiredConfirmSamples: intIn(px['samples'], d.requiredConfirmSamples, 3, 10),
      enableVoltageInterlock: px['vInterlock'] is bool ? px['vInterlock'] as bool : d.enableVoltageInterlock,
      runningVoltageCutoff: dblIn(px['vCut'], d.runningVoltageCutoff, 12.8, 14.8),
      requireTapConfirmation: px['tap'] is bool ? px['tap'] as bool : d.requireTapConfirmation,
      walkAwayRelock: px['relock'] is bool ? px['relock'] as bool : d.walkAwayRelock,
      walkAwayLockRssiDbm: relockRssi > unlockRssi - 8 ? unlockRssi - 8 : relockRssi,
      walkAwayRelockWindowSeconds: intIn(px['relockWin'], d.walkAwayRelockWindowSeconds, 60, 600),
      lockMeInPrompt: px['lockPrompt'] is bool ? px['lockPrompt'] as bool : d.lockMeInPrompt,
      unlockScriptName: script(px['unlockScript'], d.unlockScriptName),
      welcomeLightsScriptName: script(px['lightsScript'], d.welcomeLightsScriptName),
    );

    final rawPack = json['pack'] is String ? text(json['pack'], '') : '';
    final pack = RegExp(r'^[a-z0-9_]{1,40}$').hasMatch(rawPack) ? rawPack : '';
    return VehicleProfile(
      id: id,
      name: text(json['name'], 'Vehicle'),
      // Plain text, cleaned and length-limited like a typed nickname.
      nickname: json['nick'] is String ? text(json['nick'], '') : null,
      subtitle: text(json['sub'], 'WiCAN PRO • Berry Scripts'),
      bodyStyle: style,
      paintColor: paint,
      trunkLabel: text(json['trunk'], style == VehicleBodyStyle.sedan ? 'Trunk' : 'Tailgate'),
      supportsFactoryOilTemp: json['oil'] is bool ? json['oil'] as bool : true,
      proximity: proximity,
      // Same WiCAN setting on every phone that drives this car (clamped).
      wicanSleepVolts: dblIn(json['sleepV'], VehicleProfile.defaultWicanSleepVolts,
          VehicleProfile.minWicanSleepVolts, VehicleProfile.maxWicanSleepVolts),
      // Identity is re-checked (veh_info) and the driveway test re-confirmed
      // on the receiving phone: both default to unknown / false.
      berryPack: pack.isEmpty ? null : pack,
    );
  }
}
