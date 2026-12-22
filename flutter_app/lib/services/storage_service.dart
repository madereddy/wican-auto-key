import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../models/drive_settings.dart';
import '../models/telemetry_models.dart';
import '../models/vehicle_profile.dart';
import 'activity_log.dart';
import 'battery_drain_tracker.dart';
import 'bringup/bringup_session.dart';
import 'trouble_codes.dart';

/// [damaged]: how many saved cars could not be read. [storageFailed]: the saved
/// cars could not be opened at all, so [vehicles] are starters and nothing will
/// be saved.
typedef VehicleLoad = ({List<VehicleProfile> vehicles, int damaged, bool storageFailed});

class StorageService {
  static const String _vehiclesKey = 'wican_vehicles_v1';
  static const String _damagedKey = 'wican_vehicles_damaged_v1';
  static const String _selectedIndexKey = 'wican_selected_vehicle_idx_v1';
  static const String _autoDisconnectKey = 'wican_auto_disconnect_v1';
  static const String _unitSystemKey = 'wican_unit_system_v1';
  static const String _driveSettingsKey = 'wican_drive_settings_v1';
  static const String _bringupKeyPrefix = 'wican_bringup_v1_';
  static const String _batteryKeyPrefix = 'wican_battery_log_v1_';
  static const String _activityKeyPrefix = 'wican_activity_v1_';
  static const String _healthKeyPrefix = 'wican_health_v1_';

  Future<List<VehicleProfile>> loadVehicles() async => (await loadVehiclesChecked()).vehicles;

  /// Set once the saved cars could not be opened: writing now would replace
  /// them with whatever is on screen.
  bool _storageFailed = false;

  /// The saved cars, and what went wrong reading them. One unreadable car
  /// costs only itself, and the original text is kept under [_damagedKey].
  Future<VehicleLoad> loadVehiclesChecked() async {
    final SharedPreferences prefs;
    final String? raw;
    try {
      prefs = await SharedPreferences.getInstance();
      raw = prefs.getString(_vehiclesKey);
      _storageFailed = false;
    } catch (_) {
      _storageFailed = true;
      return (vehicles: VehicleProfile.defaults(), damaged: 0, storageFailed: true);
    }
    if (raw == null || raw.isEmpty) {
      return (vehicles: VehicleProfile.defaults(), damaged: 0, storageFailed: false);
    }
    final (cars, damaged) = parseVehicleList(raw);
    if (damaged > 0 && !prefs.containsKey(_damagedKey)) {
      try {
        await prefs.setString(_damagedKey, raw);
      } catch (_) {}
    }
    return (vehicles: cars.isEmpty ? VehicleProfile.defaults() : cars, damaged: damaged, storageFailed: false);
  }

  Future<void> saveVehicles(List<VehicleProfile> vehicles) async {
    if (_storageFailed) return;
    final prefs = await SharedPreferences.getInstance();
    final encoded = jsonEncode(vehicles.map((v) => v.toJson()).toList());
    await prefs.setString(_vehiclesKey, encoded);
  }

  Future<int> loadSelectedIndex(int maxLen) async {
    final prefs = await SharedPreferences.getInstance();
    final idx = prefs.getInt(_selectedIndexKey) ?? 0;
    if (idx < 0 || idx >= maxLen) return 0;
    return idx;
  }

  Future<void> saveSelectedIndex(int index) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt(_selectedIndexKey, index);
  }

  Future<bool> loadAutoDisconnect() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getBool(_autoDisconnectKey) ?? true;
  }

  Future<void> saveAutoDisconnect(bool enabled) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_autoDisconnectKey, enabled);
  }

  Future<DriveSettings> loadDriveSettings() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_driveSettingsKey);
    if (raw != null && raw.isNotEmpty) {
      try {
        final map = jsonDecode(raw) as Map<String, dynamic>;
        return DriveSettings.fromJson(map);
      } catch (_) {}
    }
    // Migrate legacy unit preference if present
    final legacyUnits = prefs.getString(_unitSystemKey);
    return DriveSettings(
      units: legacyUnits == 'metric' ? UnitSystem.metric : UnitSystem.imperial,
    );
  }

  Future<void> saveDriveSettings(DriveSettings settings) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_driveSettingsKey, jsonEncode(settings.toJson()));
    await prefs.setString(_unitSystemKey, settings.units.name);
  }

  Future<UnitSystem> loadUnitSystem() async => (await loadDriveSettings()).units;

  Future<void> saveUnitSystem(UnitSystem units) async {
    final current = await loadDriveSettings();
    await saveDriveSettings(current.copyWith(units: units));
  }

  /// Bring-up wizard progress for one car (per vehicle id and pack).
  Future<BringupSession> loadBringupSession(String vehicleId, String packId) async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString('$_bringupKeyPrefix$vehicleId');
    if (raw == null || raw.isEmpty) return BringupSession(vehicleId: vehicleId, packId: packId);
    try {
      return BringupSession.fromJson(jsonDecode(raw), vehicleId: vehicleId, packId: packId);
    } catch (_) {
      return BringupSession(vehicleId: vehicleId, packId: packId);
    }
  }

  Future<void> saveBringupSession(BringupSession session) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('$_bringupKeyPrefix${session.vehicleId}', jsonEncode(session.toJson()));
  }

  Future<void> clearBringupSession(String vehicleId) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove('$_bringupKeyPrefix$vehicleId');
  }

  /// [fresh]: re-read from disk first. The Android walk-up guard runs in its
  /// own isolate, whose cached copy does not see what the app saved since.
  Future<BatteryLog> loadBatteryLog(String vehicleId, {bool fresh = false}) async {
    final prefs = await SharedPreferences.getInstance();
    if (fresh) await prefs.reload();
    final raw = prefs.getString('$_batteryKeyPrefix$vehicleId');
    if (raw == null || raw.isEmpty) return const BatteryLog();
    try {
      return BatteryLog.fromJson(jsonDecode(raw));
    } catch (_) {
      return const BatteryLog();
    }
  }

  Future<void> saveBatteryLog(String vehicleId, BatteryLog log) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('$_batteryKeyPrefix$vehicleId', jsonEncode(log.toJson()));
  }

  Future<void> clearBatteryLog(String vehicleId) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove('$_batteryKeyPrefix$vehicleId');
  }

  Future<ActivityLog> loadActivity(String vehicleId) async =>
      ActivityLog.fromJson(await _loadJson('$_activityKeyPrefix$vehicleId'));

  Future<void> saveActivity(String vehicleId, ActivityLog log) => _saveJson('$_activityKeyPrefix$vehicleId', log.toJson());

  Future<void> clearActivity(String vehicleId) => _remove('$_activityKeyPrefix$vehicleId');

  Future<HealthScanLog> loadHealthScans(String vehicleId) async =>
      HealthScanLog.fromJson(await _loadJson('$_healthKeyPrefix$vehicleId'));

  Future<void> saveHealthScans(String vehicleId, HealthScanLog log) =>
      _saveJson('$_healthKeyPrefix$vehicleId', log.toJson());

  Future<void> clearHealthScans(String vehicleId) => _remove('$_healthKeyPrefix$vehicleId');

  /// The JSON stored under [key], or null when absent or damaged.
  Future<Object?> _loadJson(String key) async {
    final raw = (await SharedPreferences.getInstance()).getString(key);
    if (raw == null || raw.isEmpty) return null;
    try {
      return jsonDecode(raw);
    } catch (_) {
      return null;
    }
  }

  Future<void> _saveJson(String key, Object value) async =>
      (await SharedPreferences.getInstance()).setString(key, jsonEncode(value));

  Future<void> _remove(String key) async => (await SharedPreferences.getInstance()).remove(key);
}
