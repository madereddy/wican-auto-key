// SPDX-License-Identifier: MPL-2.0

/// Result of asking a WiCAN which script pack it carries (`veh_info`).
enum PackIdentityState {
  /// Not checked yet, or the check was inconclusive (busy / auth / BLE error).
  unknown,

  /// The WiCAN's pack and contract match the vehicle profile.
  match,

  /// The WiCAN carries a different pack (or contract) than the profile expects.
  mismatch,

  /// `veh_info` is not installed (older provisioning). Allowed, with a hint.
  missing,
}

class PackIdentity {
  final PackIdentityState state;
  final String? detectedPack;
  final int? detectedContract;
  final DateTime? checkedAt;

  const PackIdentity({
    this.state = PackIdentityState.unknown,
    this.detectedPack,
    this.detectedContract,
    this.checkedAt,
  });

  static const PackIdentity unknown = PackIdentity();

  bool get isMismatch => state == PackIdentityState.mismatch;

  /// `veh_info` is cheap but not free (a BLE round trip), so the verdict is
  /// cached: a match for a week, mismatch/missing for 10 minutes (the user may
  /// just have fixed the install), unknown on every connect.
  bool needsCheck(DateTime now) {
    final at = checkedAt;
    if (state == PackIdentityState.unknown || at == null) return true;
    final age = now.difference(at);
    if (age.isNegative) return true;
    return age >
        (state == PackIdentityState.match
            ? const Duration(days: 7)
            : const Duration(minutes: 10));
  }

  Map<String, dynamic> toJson() => {
        'state': state.name,
        'detectedPack': detectedPack,
        'detectedContract': detectedContract,
        'checkedAt': checkedAt?.toIso8601String(),
      };

  factory PackIdentity.fromJson(Object? json) {
    if (json is! Map) return unknown;
    final state = PackIdentityState.values.firstWhere(
      (s) => s.name == json['state'],
      orElse: () => PackIdentityState.unknown,
    );
    return PackIdentity(
      state: state,
      detectedPack: json['detectedPack'] as String?,
      detectedContract: (json['detectedContract'] as num?)?.toInt(),
      checkedAt: DateTime.tryParse((json['checkedAt'] as String?) ?? ''),
    );
  }

  /// Extracts `{"wican_auto_key_pack":"<id>","contract":N}` from a
  /// `POST /api/scripts/run` response body. The JSON line may sit anywhere in
  /// the body (plain text output, or embedded in a JSON string where the quotes
  /// are escaped as `\"`), so this scans for the keys instead of decoding.
  static ({String pack, int? contract})? parseReport(String body) {
    final pack = RegExp(r'wican_auto_key_pack\W{1,6}([A-Za-z0-9_.\-]+)').firstMatch(body);
    if (pack == null) return null;
    final contract = RegExp(r'\bcontract\b\W{1,6}(\d+)').firstMatch(body);
    return (
      pack: pack.group(1)!,
      contract: contract == null ? null : int.tryParse(contract.group(1)!),
    );
  }

  /// Turns a `veh_info` run response into a verdict for [expectedPack].
  /// Inconclusive responses (busy 409, 401, 5xx, no identity in a 2xx) yield
  /// [PackIdentityState.unknown] so a transient failure is never cached.
  static PackIdentity evaluate({
    required int statusCode,
    required String body,
    required String expectedPack,
    required int expectedContract,
    DateTime? now,
  }) {
    final at = now ?? DateTime.now();
    if (statusCode >= 200 && statusCode < 300) {
      final report = parseReport(body);
      if (report == null) return PackIdentity(checkedAt: at);
      final ok = report.pack == expectedPack &&
          (report.contract == null ||
              expectedContract <= 0 ||
              report.contract == expectedContract);
      return PackIdentity(
        state: ok ? PackIdentityState.match : PackIdentityState.mismatch,
        detectedPack: report.pack,
        detectedContract: report.contract,
        checkedAt: at,
      );
    }
    final lower = body.toLowerCase();
    final notInstalled = statusCode == 404 ||
        (statusCode == 400 &&
            (lower.contains('not installed') ||
                lower.contains('not found') ||
                lower.contains('no such')));
    if (notInstalled) {
      return PackIdentity(state: PackIdentityState.missing, checkedAt: at);
    }
    return PackIdentity(checkedAt: at); // unknown: retry next time
  }
}
