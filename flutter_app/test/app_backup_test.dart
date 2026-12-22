// SPDX-License-Identifier: MPL-2.0
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:wican_auto_key/models/drive_settings.dart';
import 'package:wican_auto_key/models/telemetry_models.dart';
import 'package:wican_auto_key/models/vehicle_profile.dart';
import 'package:wican_auto_key/services/activity_log.dart';
import 'package:wican_auto_key/services/app_backup.dart';
import 'package:wican_auto_key/services/battery_drain_tracker.dart';
import 'package:wican_auto_key/services/bringup/bringup_plan.dart';
import 'package:wican_auto_key/services/bringup/bringup_session.dart';
import 'package:wican_auto_key/services/storage_service.dart';
import 'package:wican_auto_key/services/trouble_codes.dart';
import 'package:wican_auto_key/ui/sheets/backup_sheet.dart';
import 'package:wican_auto_key/ui/theme/app_theme.dart';

final _now = DateTime(2026, 12, 22, 12);

VehicleProfile _pairedCar() {
  final d = VehicleProfile.defaults().first;
  return d.copyWith(
    nickname: 'Blue',
    bleDeviceId: 'AA:BB:CC:DD:EE:FF',
    bleDeviceName: 'WiC_abcdef123456',
    securityHardened: true,
    drivewayTestConfirmed: true,
    wicanSleepVolts: 12.1,
    proximity: d.proximity.copyWith(enabled: true, unlockRssiDbm: -58),
  );
}

ActivityEntry _entry(String title, {int hoursAgo = 1}) =>
    ActivityEntry(at: _now.subtract(Duration(hours: hoursAgo)), kind: ActivityKind.lock, title: title);

/// A phone with one paired, calibrated car that has every kind of history.
Future<AppBackup> _backupOfUsedPhone() async {
  SharedPreferences.setMockInitialValues({});
  final storage = StorageService();
  final car = _pairedCar();
  await storage.saveVehicles([car]);
  await storage.saveDriveSettings(const DriveSettings(units: UnitSystem.metric, coolantCautionC: 99));
  await storage.saveBatteryLog(
      car.id, BatteryLog([VoltageSample(_now.subtract(const Duration(hours: 5)), 12.6, VoltageSource.walkUp)]));
  await storage.saveActivity(car.id, ActivityLog([_entry('Lock sent')]));
  await storage.saveHealthScans(
      car.id,
      HealthScanLog([
        HealthScan(
          at: _now,
          stored: const ModeRead(CodeRead.ok, ['P0420']),
          pending: const ModeRead(CodeRead.ok, []),
        ),
      ]));
  await storage.saveBringupSession(BringupSession(
    vehicleId: car.id,
    packId: car.berryPack!,
    records: const {'identity': StepRecord(verdict: StepVerdict.pass, notes: 'ok')},
  ));
  return BackupService(storage).create(now: _now);
}

void main() {
  test('a backup moves cars, calibration, settings and history to a new phone', () async {
    final text = (await _backupOfUsedPhone()).encode();
    SharedPreferences.setMockInitialValues({}); // new phone
    final storage = StorageService();
    final plan = RestorePlan.of(AppBackup.decode(text), await storage.loadVehicles());
    await BackupService(storage).restore(plan, now: _now);

    final car = (await storage.loadVehicles()).single; // untouched starter cars are replaced
    expect(car.displayName, 'Blue');
    expect(car.proximity.unlockRssiDbm, -58);
    expect(car.wicanSleepVolts, 12.1);
    final settings = await storage.loadDriveSettings();
    expect((settings.units, settings.coolantCautionC), (UnitSystem.metric, 99));
    expect((await storage.loadBatteryLog(car.id)).samples.single.volts, 12.6);
    expect((await storage.loadActivity(car.id)).entries.single.title, 'Lock sent');
    expect((await storage.loadHealthScans(car.id)).latest!.allCodes, {'P0420'});
    expect((await storage.loadBringupSession(car.id, car.berryPack!)).recordOf('identity').notes, 'ok');
  });

  test('a restored car is unpaired, walk-up off, driveway test to be repeated', () async {
    final car = AppBackup.decode((await _backupOfUsedPhone()).encode()).vehicles.single;
    expect(car.bleDeviceId, isNull);
    expect(car.bleDeviceName, isNull);
    expect(car.proximity.enabled, isFalse);
    expect(car.drivewayTestConfirmed, isFalse);
    expect(car.securityHardened, isFalse);
    expect(car.packIdentity, VehicleProfile.defaults().first.packIdentity);
  });

  test('the file names no Bluetooth device', () async {
    final text = (await _backupOfUsedPhone()).encode();
    for (final secret in ['AA:BB', 'WiC_', 'bleDevice', 'securityHardened', 'guardScripts']) {
      expect(text, isNot(contains(secret)));
    }
  });

  test('an edited file cannot loosen the walk-up limits or run other scripts', () async {
    final json = jsonDecode((await _backupOfUsedPhone()).encode()) as Map<String, dynamic>;
    final px = ((json['cars'] as List).single['setup'] as Map)['prox'] as Map;
    for (final k in px.keys.toList()) {
      if (px[k] is num) px[k] = 0;
      if (px[k] is String) px[k] = 'rm_everything';
    }
    expect(px, isNotEmpty);
    px['enabled'] = true;
    final p = AppBackup.decode(jsonEncode(json)).vehicles.single.proximity;
    expect(p.enabled, isFalse);
    expect(p.unlockRssiDbm, lessThanOrEqualTo(-45));
    expect(p.requiredConfirmSamples, greaterThanOrEqualTo(3));
    expect(p.awayCooldownSeconds, greaterThanOrEqualTo(60));
    expect(p.unlockScriptName, startsWith('veh_'));
  });

  test('a paired car on this phone and a car the user added are kept', () async {
    final backup = AppBackup.decode((await _backupOfUsedPhone()).encode());
    final mine = _pairedCar().copyWith(nickname: 'Mine');
    final added = VehicleProfile.defaults()[1].copyWith(nickname: 'Hers');
    final plan = RestorePlan.of(backup, [mine, added, VehicleProfile.defaults()[2]]);
    expect(plan.restored, isEmpty);
    expect(plan.vehicles.map((v) => v.displayName), ['Mine', 'Hers']);
    expect(plan.vehicles.first.bleDeviceId, mine.bleDeviceId);
    expect(plan.vehicles.first.proximity.enabled, isTrue);
    expect(plan.vehicles.first.drivewayTestConfirmed, isTrue);
  });

  test('restoring adds to newer history, and twice changes nothing', () async {
    final backup = await _backupOfUsedPhone();
    final storage = StorageService();
    final id = backup.vehicles.single.id;
    await storage.saveActivity(id, ActivityLog([_entry('Unlock sent', hoursAgo: 0)]));
    for (var i = 0; i < 2; i++) {
      await BackupService(storage).restore(RestorePlan.of(backup, await storage.loadVehicles()), now: _now);
    }
    expect((await storage.loadActivity(id)).entries.map((e) => e.title), ['Unlock sent', 'Lock sent']);
    expect((await storage.loadHealthScans(id)).scans, hasLength(1));
    expect((await storage.loadBatteryLog(id)).samples, hasLength(1));
  });

  test('wrong, damaged and newer files are refused with a reason', () {
    void refused(String text, String reason) => expect(() => AppBackup.decode(text),
        throwsA(isA<BackupException>().having((e) => e.message, 'message', contains(reason))));
    refused('hello', "isn't a WiCAN");
    refused('{"a":1}', "isn't a WiCAN");
    refused('{"kind":"${AppBackup.kind}","v":2}', 'newer app');
    refused('{"kind":"${AppBackup.kind}","v":1}', 'damaged');
    refused('{"kind":"${AppBackup.kind}","v":1,"cars":[]}', 'no cars');
  });

  testWidgets('nothing is restored before the preview is confirmed', (tester) async {
    final backup = AppBackup(
      createdAt: _now,
      vehicles: [VehicleProfile.defaults().first.copyWith(nickname: 'Blue')],
      settings: const DriveSettings(),
    );
    String? file = 'not a backup';
    AppBackup? shared;
    RestorePlan? restored;
    await tester.pumpWidget(MaterialApp(
      theme: buildAppTheme(),
      home: Builder(
        builder: (context) => TextButton(
          onPressed: () => showBackupSheet(
            context: context,
            onCreate: () async => backup,
            currentCars: VehicleProfile.defaults,
            onRestore: (p) async => restored = p,
            share: (b) async => shared = b,
            pick: () async => file,
          ),
          child: const Text('open'),
        ),
      ),
    ));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('backup_save')));
    await tester.pumpAndSettle();
    expect(shared, backup);
    expect(backup.fileName, 'wican-auto-key-backup-2026-12-22.json');

    await tester.tap(find.byKey(const Key('backup_choose')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('backup_error')), findsOneWidget);

    file = backup.encode();
    await tester.tap(find.byKey(const Key('backup_choose')));
    await tester.pumpAndSettle();
    expect(find.textContaining('From the backup: Blue'), findsOneWidget);
    expect(find.byKey(const Key('backup_error')), findsNothing);
    expect(restored, isNull);
    await tester.tap(find.byKey(const Key('backup_restore')));
    await tester.pumpAndSettle();
    expect(restored!.restored.single.displayName, 'Blue');
    expect(find.text('Restore this backup?'), findsNothing);
  });
}
