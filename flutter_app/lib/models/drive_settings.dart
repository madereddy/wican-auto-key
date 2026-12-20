import 'telemetry_models.dart';

/// User-configurable driving cockpit, alert ceiling, and Tesla-style quick control settings.
class DriveSettings {
  final UnitSystem units;
  final bool keepScreenAwakeInDrive;
  final bool autoSwitchToDriveOnStart;
  final bool enableAlertChime;
  final bool enableAlertHaptics;

  /// Thermal alert ceilings stored in Celsius internally
  final double coolantCautionC;
  final double coolantCriticalC;
  final double cvtCautionC;
  final double cvtCriticalC;
  final double oilCautionC;
  final double oilCriticalC;

  /// Customizable Tesla-style Quick Controls slot IDs (4 or 5 slots)
  /// Valid IDs: 'lock', 'unlock', 'trunk', 'lights', 'horn', 'panic'
  final List<String> quickControlIds;

  const DriveSettings({
    this.units = UnitSystem.imperial,
    this.keepScreenAwakeInDrive = true,
    this.autoSwitchToDriveOnStart = true,
    this.enableAlertChime = true,
    this.enableAlertHaptics = true,
    this.coolantCautionC = 101.0,  // ~214 °F
    this.coolantCriticalC = 107.0, // ~225 °F
    this.cvtCautionC = 105.0,      // ~221 °F
    this.cvtCriticalC = 115.0,     // ~239 °F
    this.oilCautionC = 124.0,      // ~255 °F
    this.oilCriticalC = 132.0,     // ~270 °F
    this.quickControlIds = const ['lock', 'unlock', 'trunk', 'lights'],
  });

  static const List<String> allAvailableQuickControls = [
    'lock',
    'unlock',
    'trunk',
    'lights',
    'horn',
    'panic',
  ];

  DriveSettings copyWith({
    UnitSystem? units,
    bool? keepScreenAwakeInDrive,
    bool? autoSwitchToDriveOnStart,
    bool? enableAlertChime,
    bool? enableAlertHaptics,
    double? coolantCautionC,
    double? coolantCriticalC,
    double? cvtCautionC,
    double? cvtCriticalC,
    double? oilCautionC,
    double? oilCriticalC,
    List<String>? quickControlIds,
  }) {
    return DriveSettings(
      units: units ?? this.units,
      keepScreenAwakeInDrive: keepScreenAwakeInDrive ?? this.keepScreenAwakeInDrive,
      autoSwitchToDriveOnStart: autoSwitchToDriveOnStart ?? this.autoSwitchToDriveOnStart,
      enableAlertChime: enableAlertChime ?? this.enableAlertChime,
      enableAlertHaptics: enableAlertHaptics ?? this.enableAlertHaptics,
      coolantCautionC: coolantCautionC ?? this.coolantCautionC,
      coolantCriticalC: coolantCriticalC ?? this.coolantCriticalC,
      cvtCautionC: cvtCautionC ?? this.cvtCautionC,
      cvtCriticalC: cvtCriticalC ?? this.cvtCriticalC,
      oilCautionC: oilCautionC ?? this.oilCautionC,
      oilCriticalC: oilCriticalC ?? this.oilCriticalC,
      quickControlIds: quickControlIds ?? this.quickControlIds,
    );
  }

  Map<String, dynamic> toJson() => {
        'units': units.name,
        'keepScreenAwakeInDrive': keepScreenAwakeInDrive,
        'autoSwitchToDriveOnStart': autoSwitchToDriveOnStart,
        'enableAlertChime': enableAlertChime,
        'enableAlertHaptics': enableAlertHaptics,
        'coolantCautionC': coolantCautionC,
        'coolantCriticalC': coolantCriticalC,
        'cvtCautionC': cvtCautionC,
        'cvtCriticalC': cvtCriticalC,
        'oilCautionC': oilCautionC,
        'oilCriticalC': oilCriticalC,
        'quickControlIds': quickControlIds,
      };

  factory DriveSettings.fromJson(Map<String, dynamic>? json) {
    if (json == null) return const DriveSettings();
    final rawSlots = json['quickControlIds'];
    final slots = (rawSlots is List)
        ? rawSlots
            .whereType<String>()
            .where((id) => allAvailableQuickControls.contains(id))
            .take(5)
            .toList()
        : const <String>[];

    return DriveSettings(
      units: json['units'] == 'metric' ? UnitSystem.metric : UnitSystem.imperial,
      keepScreenAwakeInDrive: (json['keepScreenAwakeInDrive'] as bool?) ?? true,
      autoSwitchToDriveOnStart: (json['autoSwitchToDriveOnStart'] as bool?) ?? true,
      enableAlertChime: (json['enableAlertChime'] as bool?) ?? true,
      enableAlertHaptics: (json['enableAlertHaptics'] as bool?) ?? true,
      coolantCautionC: (json['coolantCautionC'] as num?)?.toDouble() ?? 101.0,
      coolantCriticalC: (json['coolantCriticalC'] as num?)?.toDouble() ?? 107.0,
      cvtCautionC: (json['cvtCautionC'] as num?)?.toDouble() ?? 105.0,
      cvtCriticalC: (json['cvtCriticalC'] as num?)?.toDouble() ?? 115.0,
      oilCautionC: (json['oilCautionC'] as num?)?.toDouble() ?? 124.0,
      oilCriticalC: (json['oilCriticalC'] as num?)?.toDouble() ?? 132.0,
      quickControlIds: slots.length >= 3
          ? slots
          : const ['lock', 'unlock', 'trunk', 'lights'],
    );
  }
}
