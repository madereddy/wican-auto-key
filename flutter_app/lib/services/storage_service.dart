import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../models/drive_settings.dart';
import '../models/telemetry_models.dart';
import '../models/vehicle_profile.dart';

class StorageService {
  static const String _vehiclesKey = 'wican_vehicles_v1';
  static const String _selectedIndexKey = 'wican_selected_vehicle_idx_v1';
  static const String _autoDisconnectKey = 'wican_auto_disconnect_v1';
  static const String _unitSystemKey = 'wican_unit_system_v1';
  static const String _driveSettingsKey = 'wican_drive_settings_v1';

  Future<List<VehicleProfile>> loadVehicles() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_vehiclesKey);
    if (raw == null || raw.isEmpty) {
      return VehicleProfile.defaults();
    }
    try {
      final list = jsonDecode(raw) as List<dynamic>;
      final parsed = list
          .whereType<Map<String, dynamic>>()
          .map(VehicleProfile.fromJson)
          .toList();
      return parsed.isEmpty ? VehicleProfile.defaults() : parsed;
    } catch (_) {
      return VehicleProfile.defaults();
    }
  }

  Future<void> saveVehicles(List<VehicleProfile> vehicles) async {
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
}
