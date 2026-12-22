// SPDX-License-Identifier: MPL-2.0
import 'dart:convert';

import '../models/drive_settings.dart';
import '../models/vehicle_profile.dart';
import 'activity_log.dart';
import 'battery_drain_tracker.dart';
import 'bringup/bringup_session.dart';
import 'storage_service.dart';
import 'trouble_codes.dart';
import 'vehicle_share_codec.dart';

/// A file that is not a usable backup. [message] is user-facing.
class BackupException implements Exception {
  final String message;
  const BackupException(this.message);
  @override
  String toString() => message;
}

/// One car's saved history.
class CarHistory {
  final BatteryLog battery;
  final ActivityLog activity;
  final HealthScanLog health;
  final BringupSession? bringup;
  const CarHistory({
    this.battery = const BatteryLog(),
    this.activity = const ActivityLog(),
    this.health = const HealthScanLog(),
    this.bringup,
  });
}

/// Everything worth keeping when the app moves to another phone or is
/// reinstalled: cars, calibration, settings, history and bring-up results.
///
/// Cars go through [VehicleShareCodec], so a backup holds no BLE id or name,
/// no passkey and no "secured" / "driveway test done" tick, and a restored car
/// is always unpaired with walk-up OFF.
class AppBackup {
  static const String kind = 'wican-auto-key-backup';
  static const int version = 1;
  static const int maxBytes = 8 * 1024 * 1024;
  static const int maxCars = 50;
  static const int _maxRows = 5000;
  static final RegExp _safeId = RegExp(r'^[A-Za-z0-9_\-]{1,64}$');

  final DateTime createdAt;
  final List<VehicleProfile> vehicles;
  final DriveSettings settings;
  final Map<String, CarHistory> history;

  const AppBackup({
    required this.createdAt,
    required this.vehicles,
    required this.settings,
    this.history = const {},
  });

  String get fileName => 'wican-auto-key-backup-${createdAt.toLocal().toIso8601String().substring(0, 10)}.json';

  String encode() => jsonEncode({
        'kind': kind,
        'v': version,
        'at': createdAt.toUtc().toIso8601String(),
        'settings': settings.toJson(),
        'cars': [
          for (final v in vehicles)
            {
              'id': v.id,
              'setup': VehicleShareCodec.toPayloadMap(v),
              if (history[v.id] case final CarHistory h) ...{
                'battery': h.battery.toJson(),
                'activity': h.activity.toJson(),
                'health': h.health.toJson(),
                'bringup': ?h.bringup?.toJson(),
              },
            },
        ],
      });

  static AppBackup decode(String text) {
    if (text.length > maxBytes) throw const BackupException('That file is too large to be a backup.');
    final Object? json;
    try {
      json = jsonDecode(text);
    } catch (_) {
      throw const BackupException("That file isn't a WiCAN Auto-Key backup, or it is damaged.");
    }
    if (json is! Map<String, dynamic> || json['kind'] != kind) {
      throw const BackupException("That file isn't a WiCAN Auto-Key backup.");
    }
    if (json['v'] != version) {
      throw const BackupException('This backup was made by a newer app. Update WiCAN Auto-Key first.');
    }
    try {
      final vehicles = <VehicleProfile>[];
      final history = <String, CarHistory>{};
      for (final c in (json['cars'] as List).take(maxCars)) {
        if (c is! Map<String, dynamic>) continue;
        final id = c['id'], setup = c['setup'];
        if (id is! String || !_safeId.hasMatch(id) || setup is! Map<String, dynamic>) continue;
        if (vehicles.any((v) => v.id == id)) continue;
        final car = VehicleShareCodec.profileFromMap(setup, id: id);
        vehicles.add(car);
        List<Object?>? rows(String key) => c[key] is List ? (c[key] as List).take(_maxRows).toList() : null;
        final pack = car.berryPack;
        history[id] = CarHistory(
          battery: BatteryLog.fromJson(rows('battery')),
          activity: ActivityLog.fromJson(rows('activity')),
          health: HealthScanLog.fromJson(rows('health')),
          bringup: pack == null || c['bringup'] is! Map
              ? null
              : BringupSession.fromJson(c['bringup'], vehicleId: id, packId: pack),
        );
      }
      if (vehicles.isEmpty) throw const BackupException('That backup has no cars in it.');
      return AppBackup(
        createdAt: DateTime.parse(json['at'] as String),
        vehicles: vehicles,
        settings: DriveSettings.fromJson(json['settings'] as Map<String, dynamic>?),
        history: history,
      );
    } on BackupException {
      rethrow;
    } catch (_) {
      throw const BackupException('That backup is damaged.');
    }
  }
}

/// The car list after a restore.
///
/// A car already paired on this phone is never touched: its pairing, walk-up
/// calibration and driveway test belong to this phone. Any other car on this
/// phone that is not in the backup stays too, unless it is a starter car
/// nobody has changed.
class RestorePlan {
  final AppBackup backup;
  final List<VehicleProfile> vehicles;

  /// Cars taken from the backup / left as they are on this phone.
  final List<VehicleProfile> restored, kept;

  const RestorePlan._(this.backup, this.vehicles, this.restored, this.kept);

  factory RestorePlan.of(AppBackup backup, List<VehicleProfile> current) {
    final here = {for (final v in current) v.id: v};
    final starters = {for (final v in VehicleProfile.defaults()) v.id: jsonEncode(v.toJson())};
    final restored = <VehicleProfile>[], kept = <VehicleProfile>[], all = <VehicleProfile>[];
    for (final v in backup.vehicles) {
      final mine = here[v.id];
      final stays = mine?.bleDeviceId != null;
      (stays ? kept : restored).add(stays ? mine! : v);
      all.add(stays ? mine! : v);
    }
    for (final v in current) {
      if (all.any((x) => x.id == v.id) || starters[v.id] == jsonEncode(v.toJson())) continue;
      kept.add(v);
      all.add(v);
    }
    return RestorePlan._(backup, all, restored, kept);
  }
}

class BackupService {
  final StorageService storage;
  const BackupService(this.storage);

  Future<CarHistory> _load(VehicleProfile v) async {
    final pack = v.berryPack ?? VehicleShareCodec.berryPackFor(v);
    final bringup = pack == null ? null : await storage.loadBringupSession(v.id, pack);
    return CarHistory(
      battery: await storage.loadBatteryLog(v.id),
      activity: await storage.loadActivity(v.id),
      health: await storage.loadHealthScans(v.id),
      bringup: bringup == null || bringup.records.isEmpty ? null : bringup,
    );
  }

  Future<AppBackup> create({DateTime? now}) async {
    final vehicles = await storage.loadVehicles();
    return AppBackup(
      createdAt: now ?? DateTime.now(),
      vehicles: vehicles,
      settings: await storage.loadDriveSettings(),
      history: {for (final v in vehicles) v.id: await _load(v)},
    );
  }

  /// Saves [plan]. History is added to what is already on this phone; bring-up
  /// results are only filled in where this phone has none.
  Future<void> restore(RestorePlan plan, {DateTime? now}) async {
    final at = now ?? DateTime.now();
    for (final v in plan.vehicles) {
      final old = plan.backup.history[v.id];
      if (old == null) continue;
      final mine = await _load(v);
      var battery = mine.battery;
      for (final s in old.battery.samples) {
        battery = battery.add(s, now: at);
      }
      var activity = mine.activity;
      for (final e in old.activity.entries) {
        activity = activity.add(e, now: at);
      }
      var health = mine.health;
      for (final s in old.health.scans) {
        if (!health.scans.any((x) => x.at == s.at)) health = health.add(s);
      }
      await storage.saveBatteryLog(v.id, battery);
      await storage.saveActivity(v.id, activity);
      await storage.saveHealthScans(v.id, health);
      final bringup = old.bringup;
      if (bringup != null && mine.bringup == null && bringup.packId == (v.berryPack ?? VehicleShareCodec.berryPackFor(v))) {
        await storage.saveBringupSession(bringup);
      }
    }
    await storage.saveDriveSettings(plan.backup.settings);
    // Last, so an interrupted restore leaves the car list as it was.
    await storage.saveVehicles(plan.vehicles);
  }
}
