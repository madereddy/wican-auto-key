// SPDX-License-Identifier: MPL-2.0
import 'dart:convert';

/// The Standard Berry Script Contract (mirrors `tools/verify_berry_scripts.py`).
const List<String> kContractScripts = [
  'veh_lock',
  'veh_unlock',
  'veh_unlock_safe',
  'veh_trunk',
  'veh_lights',
  'veh_horn',
  'veh_panic',
  'veh_health_check',
  'veh_info',
];

/// Scripts that never actuate the car. Everything else in the contract does.
const Set<String> kReadOnlyScripts = {'veh_health_check', 'veh_info'};

/// How far a script has been proven on a real car.
enum CapabilityStatus {
  /// Confirmed working on a real car.
  verified,

  /// Sends real frames but has not been confirmed on a car yet.
  unverified,

  /// Script exists but does nothing useful (logs only).
  placeholder,

  /// Cannot be done on this car.
  unsupported;

  /// `placeholder` and `unsupported` scripts must never be offered or run.
  bool get isUsable => this == verified || this == unverified;

  static CapabilityStatus parse(Object? raw) {
    for (final s in values) {
      if (s.name == raw) return s;
    }
    // Anything unrecognised (a newer manifest schema) fails closed.
    return CapabilityStatus.unsupported;
  }
}

enum SupportTier {
  full,
  partial,
  telemetryOnly;

  static SupportTier parse(Object? raw) {
    switch (raw) {
      case 'full':
        return SupportTier.full;
      case 'partial':
        return SupportTier.partial;
      default:
        return SupportTier.telemetryOnly; // fail closed
    }
  }
}

class ScriptCapability {
  final CapabilityStatus status;
  final String notes;
  final String? verifiedBy;
  final String? verifiedOn;
  final String? firmware;

  const ScriptCapability({
    required this.status,
    this.notes = '',
    this.verifiedBy,
    this.verifiedOn,
    this.firmware,
  });

  static const ScriptCapability unsupported =
      ScriptCapability(status: CapabilityStatus.unsupported);

  factory ScriptCapability.fromJson(Object? json) {
    if (json is! Map) return unsupported;
    return ScriptCapability(
      status: CapabilityStatus.parse(json['status']),
      notes: (json['notes'] as String?) ?? '',
      verifiedBy: json['verified_by'] as String?,
      verifiedOn: json['verified_on'] as String?,
      firmware: json['firmware'] as String?,
    );
  }
}

/// What a script pack (`berry_scripts/<pack>/vehicle.json`) can do on a car.
class VehicleCapabilities {
  final String pack;
  final int contractVersion;
  final String displayName;
  final SupportTier tier;
  final Set<String> allowedCanTxIds;
  final Set<String> interlockedScripts;
  final Map<String, ScriptCapability> capabilities;

  /// One thing the owner must know to use this car's commands, or ''.
  final String ownerNote;

  /// True when this is the "unknown pack" fallback rather than a real manifest.
  final bool isFallback;

  const VehicleCapabilities({
    required this.pack,
    required this.contractVersion,
    required this.displayName,
    required this.tier,
    this.allowedCanTxIds = const {},
    this.interlockedScripts = const {},
    this.capabilities = const {},
    this.ownerNote = '',
    this.isFallback = false,
  });

  /// Unknown / missing pack: telemetry only, every contract script unsupported.
  factory VehicleCapabilities.unknown([String? pack]) => VehicleCapabilities(
        pack: pack ?? '',
        contractVersion: 0,
        displayName:
            pack == null || pack.isEmpty ? 'No script pack' : 'Unknown pack "$pack"',
        tier: SupportTier.telemetryOnly,
        isFallback: true,
      );

  factory VehicleCapabilities.fromJson(Map<String, dynamic> json) {
    final caps = <String, ScriptCapability>{};
    final rawCaps = json['capabilities'];
    if (rawCaps is Map) {
      rawCaps.forEach((k, v) {
        if (k is String) caps[k] = ScriptCapability.fromJson(v);
      });
    }
    return VehicleCapabilities(
      pack: (json['pack'] as String?) ?? '',
      contractVersion: (json['contract_version'] as num?)?.toInt() ?? 0,
      displayName:
          (json['display_name'] as String?) ?? ((json['pack'] as String?) ?? 'Unknown'),
      tier: SupportTier.parse(json['support_tier']),
      allowedCanTxIds: {
        for (final x in (json['allowed_can_tx_ids'] as List? ?? const [])) x.toString(),
      },
      interlockedScripts: {
        for (final x in (json['interlocked_scripts'] as List? ?? const [])) x.toString(),
      },
      capabilities: caps,
      ownerNote: json['owner_note'] is String ? json['owner_note'] as String : '',
    );
  }

  /// Parses a manifest string; returns null when it is not a usable manifest.
  static VehicleCapabilities? tryParse(String source) {
    try {
      final decoded = jsonDecode(source);
      if (decoded is! Map<String, dynamic>) return null;
      if (decoded['schema'] != 1) return null; // unknown schema: do not guess
      if ((decoded['pack'] as String?)?.isNotEmpty != true) return null;
      return VehicleCapabilities.fromJson(decoded);
    } catch (_) {
      return null;
    }
  }

  /// Status of a script. Scripts the manifest does not list are `unsupported`.
  CapabilityStatus statusOf(String script) =>
      capabilities[script]?.status ?? CapabilityStatus.unsupported;

  ScriptCapability capabilityOf(String script) =>
      capabilities[script] ?? ScriptCapability.unsupported;

  bool isContractScript(String script) => capabilities.containsKey(script);
}
