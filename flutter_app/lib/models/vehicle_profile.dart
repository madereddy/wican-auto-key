// SPDX-License-Identifier: MPL-2.0
import 'dart:convert';

import 'package:flutter/material.dart';

import 'pack_identity.dart';

enum VehicleBodyStyle {
  sedan,
  suv,
  truck,
}

enum VehiclePaintColor {
  midnightObsidian,
  classicSilver,
  superWhite,
  sonicGray,
  barcelonaRed,
  blueprintBlue,
}

/// Per-vehicle walk-up proximity & personal safety settings.
class ProximityConfig {
  final bool enabled;

  /// Tight close-range RSSI (dBm) to unlock ONLY at the door handle (~3-6 ft).
  final int unlockRssiDbm;

  /// Optional Stage 1 outer approach RSSI (~10-15 ft) to illuminate welcome lights first.
  final bool stage1WelcomeLights;
  final int welcomeLightsRssiDbm;

  /// RSSI below which the driver is considered "away" (or device not seen at all).
  final int awayRssiDbm;

  /// Must stay away for at least this long before auto-unlock re-arms.
  final int awayCooldownSeconds;

  /// Consecutive moving-average samples above threshold required to reject RF spikes.
  final int requiredConfirmSamples;

  /// Skip auto-unlock if 12V battery reads above this value (alternator/engine running).
  final bool enableVoltageInterlock;
  final double runningVoltageCutoff;

  /// If true, sends a lock-screen notification button instead of silent auto-unlock.
  final bool requireTapConfirmation;

  /// Berry script executed on close-range approach (`veh_unlock_safe` by default).
  final String unlockScriptName;

  /// Berry script executed on Stage 1 approach (`veh_lights` by default).
  final String welcomeLightsScriptName;

  /// Lock again automatically if the user walks away (signal fades) within
  /// [walkAwayRelockWindowSeconds] of an unlock. Locking is the fail-safe direction.
  final bool walkAwayRelock;

  /// Fade threshold (dBm) for walk-away relock. Must stay well inside BLE
  /// range so the lock can still be delivered; clamped below [unlockRssiDbm].
  final int walkAwayLockRssiDbm;

  /// How long after an unlock walk-away relock keeps watching.
  final int walkAwayRelockWindowSeconds;

  /// After an unlock, offer a one-tap "Lock me in" (notification + app).
  final bool lockMeInPrompt;

  /// Scripts the background walk-up guard may run for this car (walk-up
  /// unlock, welcome lights, Lock me in / walk-away relock, Panic, tiles).
  /// Never set by the user: `effectiveProximityProfile` fills it in from the
  /// pack manifest, so a `placeholder` / `unsupported` script is skipped
  /// without opening a BLE link. `null` (a profile from an older build, or the
  /// stored profile itself) means "not worked out": the guard runs nothing.
  final Set<String>? guardScripts;

  /// May the background guard run [script] for this car? Fails closed.
  bool guardMayRun(String script) => guardScripts?.contains(script) ?? false;

  const ProximityConfig({
    this.enabled = false,
    this.unlockRssiDbm = -62,
    this.stage1WelcomeLights = false,
    this.welcomeLightsRssiDbm = -74,
    this.awayRssiDbm = -86,
    this.awayCooldownSeconds = 90,
    this.requiredConfirmSamples = 3,
    this.enableVoltageInterlock = true,
    this.runningVoltageCutoff = 13.4,
    this.requireTapConfirmation = false,
    this.unlockScriptName = 'veh_unlock_safe',
    this.welcomeLightsScriptName = 'veh_lights',
    this.walkAwayRelock = true,
    this.walkAwayLockRssiDbm = -78,
    this.walkAwayRelockWindowSeconds = 180,
    this.lockMeInPrompt = true,
    this.guardScripts,
  });

  ProximityConfig copyWith({
    bool? enabled,
    int? unlockRssiDbm,
    bool? stage1WelcomeLights,
    int? welcomeLightsRssiDbm,
    int? awayRssiDbm,
    int? awayCooldownSeconds,
    int? requiredConfirmSamples,
    bool? enableVoltageInterlock,
    double? runningVoltageCutoff,
    bool? requireTapConfirmation,
    String? unlockScriptName,
    String? welcomeLightsScriptName,
    bool? walkAwayRelock,
    int? walkAwayLockRssiDbm,
    int? walkAwayRelockWindowSeconds,
    bool? lockMeInPrompt,
    Set<String>? guardScripts,
  }) {
    return ProximityConfig(
      enabled: enabled ?? this.enabled,
      unlockRssiDbm: unlockRssiDbm ?? this.unlockRssiDbm,
      stage1WelcomeLights: stage1WelcomeLights ?? this.stage1WelcomeLights,
      welcomeLightsRssiDbm: welcomeLightsRssiDbm ?? this.welcomeLightsRssiDbm,
      awayRssiDbm: awayRssiDbm ?? this.awayRssiDbm,
      awayCooldownSeconds: awayCooldownSeconds ?? this.awayCooldownSeconds,
      requiredConfirmSamples: requiredConfirmSamples ?? this.requiredConfirmSamples,
      enableVoltageInterlock: enableVoltageInterlock ?? this.enableVoltageInterlock,
      runningVoltageCutoff: runningVoltageCutoff ?? this.runningVoltageCutoff,
      requireTapConfirmation: requireTapConfirmation ?? this.requireTapConfirmation,
      unlockScriptName: unlockScriptName ?? this.unlockScriptName,
      welcomeLightsScriptName: welcomeLightsScriptName ?? this.welcomeLightsScriptName,
      walkAwayRelock: walkAwayRelock ?? this.walkAwayRelock,
      walkAwayLockRssiDbm: walkAwayLockRssiDbm ?? this.walkAwayLockRssiDbm,
      walkAwayRelockWindowSeconds:
          walkAwayRelockWindowSeconds ?? this.walkAwayRelockWindowSeconds,
      lockMeInPrompt: lockMeInPrompt ?? this.lockMeInPrompt,
      guardScripts: guardScripts ?? this.guardScripts,
    );
  }

  Map<String, dynamic> toJson() => {
        'enabled': enabled,
        'unlockRssiDbm': unlockRssiDbm,
        'stage1WelcomeLights': stage1WelcomeLights,
        'welcomeLightsRssiDbm': welcomeLightsRssiDbm,
        'awayRssiDbm': awayRssiDbm,
        'awayCooldownSeconds': awayCooldownSeconds,
        'requiredConfirmSamples': requiredConfirmSamples,
        'enableVoltageInterlock': enableVoltageInterlock,
        'runningVoltageCutoff': runningVoltageCutoff,
        'requireTapConfirmation': requireTapConfirmation,
        'unlockScriptName': unlockScriptName,
        'welcomeLightsScriptName': welcomeLightsScriptName,
        'walkAwayRelock': walkAwayRelock,
        'walkAwayLockRssiDbm': walkAwayLockRssiDbm,
        'walkAwayRelockWindowSeconds': walkAwayRelockWindowSeconds,
        'lockMeInPrompt': lockMeInPrompt,
        if (guardScripts != null) 'guardScripts': (guardScripts!.toList()..sort()),
      };

  factory ProximityConfig.fromJson(Map<String, dynamic>? json) {
    if (json == null) return const ProximityConfig();
    return ProximityConfig(
      enabled: (json['enabled'] as bool?) ?? false,
      unlockRssiDbm: (json['unlockRssiDbm'] as num?)?.toInt() ?? -62,
      stage1WelcomeLights: (json['stage1WelcomeLights'] as bool?) ?? false,
      welcomeLightsRssiDbm: (json['welcomeLightsRssiDbm'] as num?)?.toInt() ?? -74,
      awayRssiDbm: (json['awayRssiDbm'] as num?)?.toInt() ?? -86,
      awayCooldownSeconds: (json['awayCooldownSeconds'] as num?)?.toInt() ?? 90,
      requiredConfirmSamples: (json['requiredConfirmSamples'] as num?)?.toInt() ?? 3,
      enableVoltageInterlock: (json['enableVoltageInterlock'] as bool?) ?? true,
      runningVoltageCutoff: (json['runningVoltageCutoff'] as num?)?.toDouble() ?? 13.4,
      requireTapConfirmation: (json['requireTapConfirmation'] as bool?) ?? false,
      unlockScriptName: (json['unlockScriptName'] as String?) ?? 'veh_unlock_safe',
      welcomeLightsScriptName: (json['welcomeLightsScriptName'] as String?) ?? 'veh_lights',
      walkAwayRelock: (json['walkAwayRelock'] as bool?) ?? true,
      walkAwayLockRssiDbm: (json['walkAwayLockRssiDbm'] as num?)?.toInt() ?? -78,
      walkAwayRelockWindowSeconds:
          (json['walkAwayRelockWindowSeconds'] as num?)?.toInt() ?? 180,
      lockMeInPrompt: (json['lockMeInPrompt'] as bool?) ?? true,
      guardScripts: json['guardScripts'] is List
          ? (json['guardScripts'] as List).whereType<String>().toSet()
          : null,
    );
  }
}

class VehicleQuickAction {
  final String id;
  final String label;
  final IconData icon;
  final String scriptName;
  final bool requireLongPress;

  const VehicleQuickAction({
    required this.id,
    required this.label,
    required this.icon,
    required this.scriptName,
    this.requireLongPress = false,
  });
}

class VehicleTemplate {
  final String templateId;
  final String name;
  final String subtitle;
  final VehicleBodyStyle bodyStyle;
  final VehiclePaintColor paintColor;
  final String trunkLabel;
  final String berryPack;
  final bool supportsFactoryOilTemp;

  const VehicleTemplate({
    required this.templateId,
    required this.name,
    required this.subtitle,
    required this.bodyStyle,
    required this.paintColor,
    required this.trunkLabel,
    required this.berryPack,
    this.supportsFactoryOilTemp = true,
  });

  VehicleProfile instantiate({String? customId}) => VehicleProfile(
        id: customId ?? templateId,
        name: name,
        subtitle: subtitle,
        bodyStyle: bodyStyle,
        paintColor: paintColor,
        trunkLabel: trunkLabel,
        supportsFactoryOilTemp: supportsFactoryOilTemp,
        berryPack: berryPack,
      );
}

class VehicleProfile {
  final String id;

  /// The model ("2015 Toyota Corolla"). Kept when a nickname is set.
  final String name;

  /// What the household calls this car ("Sarah's Corolla"), or null. Shown in
  /// place of [name] everywhere a car is named: home, switcher, notifications.
  final String? nickname;

  static const int maxNicknameLength = 32;

  /// Trimmed, length-limited nickname; blank means none.
  static String? cleanNickname(String? raw) {
    final t = raw?.replaceAll(RegExp(r'\s+'), ' ').trim() ?? '';
    if (t.isEmpty) return null;
    return t.length > maxNicknameLength ? t.substring(0, maxNicknameLength).trim() : t;
  }

  /// The name to show for this car: its nickname, else the model.
  String get displayName => nickname ?? name;
  final String subtitle;
  final VehicleBodyStyle bodyStyle;
  final VehiclePaintColor paintColor;
  final String trunkLabel;
  final bool supportsFactoryOilTemp;

  /// Paired WiCAN PRO BLE adapter for this specific vehicle
  final String? bleDeviceId;
  final String? bleDeviceName;

  /// Per-vehicle walk-up proximity & safety configuration
  final ProximityConfig proximity;

  /// User-confirmed security checklist (changed factory BLE PIN & AP password)
  final bool securityHardened;

  /// Script pack (`berry_scripts/<pack>`) this car uses; selects the capability
  /// manifest. Null = no pack chosen (custom vehicle): telemetry only.
  final String? berryPack;

  /// User confirmed they completed the driveway test (SAFETY_AND_CALIBRATION.md)
  /// for this car. Required before walk-up auto-unlock while `veh_unlock_safe`
  /// is only `unverified`. Per vehicle; reset if the pack changes.
  final bool drivewayTestConfirmed;

  /// Cached result of the `veh_info` identity check (persisted).
  final PackIdentity packIdentity;

  /// The sleep voltage set on this car's WiCAN (its web UI). Below it the
  /// WiCAN sleeps and walk-up stops; the 12 V drain tracker counts down to it.
  /// Only a record of the WiCAN's setting: the app never changes the WiCAN.
  final double wicanSleepVolts;

  static const double defaultWicanSleepVolts = 12.2;
  /// WiCAN sleeps below 11.9 V whatever its setting (battery protection).
  static const double minWicanSleepVolts = 11.9;
  static const double maxWicanSleepVolts = 13.5;

  static double clampWicanSleepVolts(double v) =>
      v.isFinite ? v.clamp(minWicanSleepVolts, maxWicanSleepVolts).toDouble() : defaultWicanSleepVolts;

  /// Runtime-only telemetry (not persisted)
  double? lastVoltage;
  int? lastRssi;

  VehicleProfile({
    required this.id,
    required this.name,
    String? nickname,
    required this.subtitle,
    required this.bodyStyle,
    this.paintColor = VehiclePaintColor.classicSilver,
    required this.trunkLabel,
    this.supportsFactoryOilTemp = true,
    this.bleDeviceId,
    this.bleDeviceName,
    this.proximity = const ProximityConfig(),
    this.securityHardened = false,
    this.berryPack,
    this.drivewayTestConfirmed = false,
    this.packIdentity = PackIdentity.unknown,
    double wicanSleepVolts = defaultWicanSleepVolts,
    this.lastVoltage,
    this.lastRssi,
  })  : nickname = cleanNickname(nickname),
        wicanSleepVolts = clampWicanSleepVolts(wicanSleepVolts);

  Map<String, VehicleQuickAction> get quickActionCatalog => {
        'lock': const VehicleQuickAction(
          id: 'lock',
          label: 'Lock',
          icon: Icons.lock_outline_rounded,
          scriptName: 'veh_lock',
        ),
        'unlock': const VehicleQuickAction(
          id: 'unlock',
          label: 'Unlock',
          icon: Icons.lock_open_rounded,
          scriptName: 'veh_unlock',
        ),
        'trunk': VehicleQuickAction(
          id: 'trunk',
          label: trunkLabel,
          icon: Icons.directions_car_filled_outlined,
          scriptName: 'veh_trunk',
          requireLongPress: true,
        ),
        'lights': const VehicleQuickAction(
          id: 'lights',
          label: 'Lights',
          icon: Icons.wb_sunny_outlined,
          scriptName: 'veh_lights',
        ),
        'horn': const VehicleQuickAction(
          id: 'horn',
          label: 'Horn',
          icon: Icons.volume_up_outlined,
          scriptName: 'veh_horn',
        ),
        'panic': const VehicleQuickAction(
          id: 'panic',
          label: 'Panic',
          icon: Icons.campaign_outlined,
          scriptName: 'veh_panic',
          requireLongPress: true,
        ),
      };

  List<VehicleQuickAction> get quickActions =>
      resolveQuickActions(const ['lock', 'unlock', 'trunk', 'lights']);

  /// Resolves the user's customized Tesla-style quick control bar (3 to 5 slots).
  List<VehicleQuickAction> resolveQuickActions(List<String> slotIds) {
    final catalog = quickActionCatalog;
    final resolved = <VehicleQuickAction>[];
    for (final id in slotIds) {
      final action = catalog[id];
      if (action != null && !resolved.any((a) => a.id == id)) {
        resolved.add(action);
      }
    }
    return resolved.isEmpty ? quickActions : resolved;
  }

  /// [nickname]: pass '' (or [clearNickname]) to remove it.
  VehicleProfile copyWith({
    String? name,
    String? nickname,
    bool clearNickname = false,
    String? subtitle,
    VehicleBodyStyle? bodyStyle,
    VehiclePaintColor? paintColor,
    String? trunkLabel,
    bool? supportsFactoryOilTemp,
    String? bleDeviceId,
    bool clearBleDevice = false,
    String? bleDeviceName,
    ProximityConfig? proximity,
    bool? securityHardened,
    String? berryPack,
    bool clearBerryPack = false,
    bool? drivewayTestConfirmed,
    PackIdentity? packIdentity,
    double? wicanSleepVolts,
    double? lastVoltage,
    int? lastRssi,
  }) {
    // A different WiCAN or a different pack invalidates the cached identity;
    // a different pack also invalidates the per-car driveway-test confirmation.
    final newPack = clearBerryPack ? null : (berryPack ?? this.berryPack);
    final packChanged = newPack != this.berryPack;
    final deviceChanged = clearBleDevice ||
        (bleDeviceId != null && bleDeviceId != this.bleDeviceId);
    return VehicleProfile(
      id: id,
      name: name ?? this.name,
      nickname: clearNickname ? null : (nickname ?? this.nickname),
      subtitle: subtitle ?? this.subtitle,
      bodyStyle: bodyStyle ?? this.bodyStyle,
      paintColor: paintColor ?? this.paintColor,
      trunkLabel: trunkLabel ?? this.trunkLabel,
      supportsFactoryOilTemp: supportsFactoryOilTemp ?? this.supportsFactoryOilTemp,
      bleDeviceId: clearBleDevice ? null : (bleDeviceId ?? this.bleDeviceId),
      bleDeviceName: clearBleDevice ? null : (bleDeviceName ?? this.bleDeviceName),
      proximity: proximity ?? this.proximity,
      securityHardened: securityHardened ?? this.securityHardened,
      berryPack: newPack,
      drivewayTestConfirmed:
          drivewayTestConfirmed ?? (packChanged ? false : this.drivewayTestConfirmed),
      packIdentity: packIdentity ??
          ((packChanged || deviceChanged) ? PackIdentity.unknown : this.packIdentity),
      wicanSleepVolts: wicanSleepVolts ?? this.wicanSleepVolts,
      lastVoltage: lastVoltage ?? this.lastVoltage,
      lastRssi: lastRssi ?? this.lastRssi,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        if (nickname != null) 'nickname': nickname,
        'subtitle': subtitle,
        'bodyStyle': bodyStyle.name,
        'paintColor': paintColor.name,
        'trunkLabel': trunkLabel,
        'supportsFactoryOilTemp': supportsFactoryOilTemp,
        'bleDeviceId': bleDeviceId,
        'bleDeviceName': bleDeviceName,
        'proximity': proximity.toJson(),
        'securityHardened': securityHardened,
        'berryPack': berryPack,
        'drivewayTestConfirmed': drivewayTestConfirmed,
        'packIdentity': packIdentity.toJson(),
        'wicanSleepVolts': wicanSleepVolts,
      };

  factory VehicleProfile.fromJson(Map<String, dynamic> json) {
    final styleName = (json['bodyStyle'] as String?) ?? 'sedan';
    final style = VehicleBodyStyle.values.firstWhere(
      (e) => e.name == styleName,
      orElse: () => VehicleBodyStyle.sedan,
    );
    final paintName = (json['paintColor'] as String?) ?? 'classicSilver';
    final paint = VehiclePaintColor.values.firstWhere(
      (e) => e.name == paintName,
      orElse: () => VehiclePaintColor.classicSilver,
    );
    return VehicleProfile(
      id: (json['id'] as String?) ?? 'veh_${DateTime.now().millisecondsSinceEpoch}',
      name: (json['name'] as String?) ?? 'Vehicle',
      nickname: json['nickname'] is String ? json['nickname'] as String : null,
      subtitle: (json['subtitle'] as String?) ?? 'WiCAN PRO • Berry Scripts',
      bodyStyle: style,
      paintColor: paint,
      trunkLabel:
          (json['trunkLabel'] as String?) ?? (style == VehicleBodyStyle.sedan ? 'Trunk' : 'Tailgate'),
      supportsFactoryOilTemp: (json['supportsFactoryOilTemp'] as bool?) ?? true,
      bleDeviceId: json['bleDeviceId'] as String?,
      bleDeviceName: json['bleDeviceName'] as String?,
      proximity: ProximityConfig.fromJson(json['proximity'] as Map<String, dynamic>?),
      securityHardened: (json['securityHardened'] as bool?) ?? false,
      berryPack: (json['berryPack'] as String?) ??
          inferBerryPack(
            id: json['id'] as String?,
            subtitle: json['subtitle'] as String?,
          ),
      drivewayTestConfirmed: (json['drivewayTestConfirmed'] as bool?) ?? false,
      packIdentity: PackIdentity.fromJson(json['packIdentity']),
      wicanSleepVolts: json['wicanSleepVolts'] is num
          ? (json['wicanSleepVolts'] as num).toDouble()
          : defaultWicanSleepVolts,
    );
  }

  /// Profiles saved before packs were stored carry no `berryPack`. Recover it
  /// from the template they were created from: the id is the template id (or
  /// `<templateId>_<timestamp>`), else the template-specific subtitle. Fully
  /// custom vehicles stay null (telemetry only) rather than being guessed.
  static String? inferBerryPack({String? id, String? subtitle}) {
    if (id != null) {
      for (final t in templateCatalog) {
        if (id == t.templateId || id.startsWith('${t.templateId}_')) return t.berryPack;
      }
    }
    if (subtitle != null) {
      final packs = {
        for (final t in templateCatalog)
          if (t.subtitle == subtitle) t.berryPack,
      };
      if (packs.length == 1) return packs.first;
    }
    return null;
  }

  /// Built-in multi-vehicle sample catalog across 2015-era and 2025-era platforms.
  static const List<VehicleTemplate> templateCatalog = [
    // 2015-era popular sedans & SUVs
    VehicleTemplate(
      templateId: 'toyota_camry_2015',
      name: '2015 Toyota Camry',
      subtitle: 'Toyota Main Body 0x750 • 500 kbps',
      bodyStyle: VehicleBodyStyle.sedan,
      paintColor: VehiclePaintColor.midnightObsidian,
      trunkLabel: 'Trunk',
      berryPack: 'toyota_2015_main_body',
      supportsFactoryOilTemp: false,
    ),
    VehicleTemplate(
      templateId: 'toyota_corolla_2015',
      name: '2015 Toyota Corolla',
      subtitle: 'Toyota Main Body 0x750 • 500 kbps',
      bodyStyle: VehicleBodyStyle.sedan,
      paintColor: VehiclePaintColor.classicSilver,
      trunkLabel: 'Trunk',
      berryPack: 'toyota_2015_main_body',
      supportsFactoryOilTemp: false,
    ),
    VehicleTemplate(
      templateId: 'toyota_rav4_2015',
      name: '2015 Toyota RAV4',
      subtitle: 'Toyota Main Body 0x750 • 500 kbps',
      bodyStyle: VehicleBodyStyle.suv,
      paintColor: VehiclePaintColor.superWhite,
      trunkLabel: 'Liftgate',
      berryPack: 'toyota_2015_main_body',
      supportsFactoryOilTemp: false,
    ),
    VehicleTemplate(
      templateId: 'honda_civic_2015',
      name: '2015 Honda Civic',
      subtitle: 'Honda MICU / B-CAN Template',
      bodyStyle: VehicleBodyStyle.sedan,
      paintColor: VehiclePaintColor.blueprintBlue,
      trunkLabel: 'Trunk',
      berryPack: 'honda_2015_micu',
      supportsFactoryOilTemp: false,
    ),
    VehicleTemplate(
      templateId: 'honda_accord_2015',
      name: '2015 Honda Accord',
      subtitle: 'Honda MICU / B-CAN Template',
      bodyStyle: VehicleBodyStyle.sedan,
      paintColor: VehiclePaintColor.barcelonaRed,
      trunkLabel: 'Trunk',
      berryPack: 'honda_2015_micu',
      supportsFactoryOilTemp: false,
    ),

    // 2025-era modern sedans, SUVs & trucks
    VehicleTemplate(
      templateId: 'honda_civic_2025',
      name: '2025 Honda Civic',
      subtitle: 'Honda CGW / B-CAN Contract',
      bodyStyle: VehicleBodyStyle.sedan,
      paintColor: VehiclePaintColor.sonicGray,
      trunkLabel: 'Trunk',
      berryPack: 'honda_2025_cgw',
      supportsFactoryOilTemp: true,
    ),
    VehicleTemplate(
      templateId: 'honda_accord_2025',
      name: '2025 Honda Accord',
      subtitle: 'Honda CGW / B-CAN Contract',
      bodyStyle: VehicleBodyStyle.sedan,
      paintColor: VehiclePaintColor.superWhite,
      trunkLabel: 'Trunk',
      berryPack: 'honda_2025_cgw',
      supportsFactoryOilTemp: true,
    ),
    VehicleTemplate(
      templateId: 'honda_crv_2025',
      name: '2025 Honda CR-V',
      subtitle: 'Honda CGW / B-CAN Contract',
      bodyStyle: VehicleBodyStyle.suv,
      paintColor: VehiclePaintColor.blueprintBlue,
      trunkLabel: 'Tailgate',
      berryPack: 'honda_2025_cgw',
      supportsFactoryOilTemp: true,
    ),
    VehicleTemplate(
      templateId: 'honda_pilot_2025',
      name: '2025 Honda Pilot',
      subtitle: 'Honda CGW / B-CAN Contract',
      bodyStyle: VehicleBodyStyle.suv,
      paintColor: VehiclePaintColor.sonicGray,
      trunkLabel: 'Tailgate',
      berryPack: 'honda_2025_cgw',
      supportsFactoryOilTemp: true,
    ),
    VehicleTemplate(
      templateId: 'toyota_camry_2025',
      name: '2025 Toyota Camry',
      subtitle: 'Toyota TNGA-K Contract',
      bodyStyle: VehicleBodyStyle.sedan,
      paintColor: VehiclePaintColor.classicSilver,
      trunkLabel: 'Trunk',
      berryPack: 'toyota_2025_tnga',
      supportsFactoryOilTemp: true,
    ),
    VehicleTemplate(
      templateId: 'toyota_rav4_2025',
      name: '2025 Toyota RAV4',
      subtitle: 'Toyota TNGA-K Contract',
      bodyStyle: VehicleBodyStyle.suv,
      paintColor: VehiclePaintColor.midnightObsidian,
      trunkLabel: 'Liftgate',
      berryPack: 'toyota_2025_tnga',
      supportsFactoryOilTemp: true,
    ),
    VehicleTemplate(
      templateId: 'toyota_tacoma_2025',
      name: '2025 Toyota Tacoma',
      subtitle: 'Toyota TNGA-F Contract',
      bodyStyle: VehicleBodyStyle.truck,
      paintColor: VehiclePaintColor.barcelonaRed,
      trunkLabel: 'Tailgate',
      berryPack: 'toyota_2025_tnga',
      supportsFactoryOilTemp: true,
    ),
  ];

  /// Neutral starter garage shown on first launch (users can add any of the
  /// 12 built-in templates or custom vehicles from the Vehicles sheet).
  static List<VehicleProfile> defaults() => [
        templateCatalog[1].instantiate(), // 2015 Toyota Corolla (Sedan) — primary target
        templateCatalog[7].instantiate(), // 2025 Honda CR-V (SUV)
        templateCatalog[11].instantiate(), // 2025 Toyota Tacoma (Truck)
      ];
}

/// Reads a stored car list one car at a time: the cars that could be read, and
/// how many could not. Text that is no list at all counts as one.
(List<VehicleProfile>, int) parseVehicleList(String raw) {
  final Object? list;
  try {
    list = jsonDecode(raw);
  } catch (_) {
    return (const [], 1);
  }
  if (list is! List) return (const [], 1);
  final cars = <VehicleProfile>[];
  for (final item in list) {
    try {
      cars.add(VehicleProfile.fromJson(Map<String, dynamic>.from(item as Map)));
    } catch (_) {}
  }
  return (cars, list.length - cars.length);
}
