// SPDX-License-Identifier: MPL-2.0
//
// The Walk-up health screen's data on a real Android phone.
import 'dart:async';

import 'package:flutter_blue_plus/flutter_blue_plus.dart';
import 'package:flutter_foreground_task/flutter_foreground_task.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:wican_device_lock/wican_device_lock.dart';

import '../../services/guard_health.dart';
import '../../services/guard_trial.dart';
import '../../services/proximity_foreground_service.dart';
import 'walk_up_health_sheet.dart';

class PluginWalkUpHealthSource implements WalkUpHealthSource {
  final Future<bool> Function() ensurePermissions;
  final bool Function() carWatched;

  PluginWalkUpHealthSource({required this.ensurePermissions, required this.carWatched});

  @override
  Future<WalkUpHealthView> load() async {
    final health = await ProximityServiceController.loadHealth();
    final trial = await ProximityServiceController.loadTrial();
    return WalkUpHealthView(
      running: health.running,
      summary: summarizeGuardHealth(health.log, DateTime.now(), stoppedAt: health.stoppedAt),
      trial: trial.config,
      trialLog: trial.log,
      carWatched: carWatched(),
      settings: {
        PhoneSetting.batteryOptimization: await FlutterForegroundTask.isIgnoringBatteryOptimizations,
        PhoneSetting.nearbyDevices: await Permission.bluetoothScan.isGranted && await Permission.bluetoothConnect.isGranted,
        PhoneSetting.notifications: await Permission.notification.isGranted,
        if (await WicanScanRules.needsLocationOn())
          PhoneSetting.location: await Permission.location.serviceStatus.isEnabled,
      },
    );
  }

  @override
  Future<bool> startTrial({String? address, String? name}) async {
    if (!await ensurePermissions()) return false;
    final now = DateTime.now().toUtc();
    return ProximityServiceController.startTrial(TrialConfig(
      startedAt: now,
      standInAddress: address,
      standInName: name,
      pickedAt: address == null ? null : now,
    ));
  }

  @override
  Future<void> stopTrial() => ProximityServiceController.stopTrial();

  @override
  Stream<List<StandInCandidate>> scanCandidates() {
    late final StreamController<List<StandInCandidate>> out;
    StreamSubscription<List<ScanResult>>? sub;
    out = StreamController(
      onListen: () async {
        try {
          if (!await ensurePermissions()) throw StateError('Bluetooth permission is needed.');
          if (out.isClosed) return;
          sub = FlutterBluePlus.onScanResults.listen((results) {
            if (out.isClosed) return;
            out.add([
              for (final r in results)
                (
                  address: r.device.remoteId.str,
                  name: r.advertisementData.advName.isNotEmpty ? r.advertisementData.advName : r.device.platformName,
                  rssi: r.rssi,
                ),
            ]);
          }, onError: (Object e) {
            if (!out.isClosed) out.addError(e);
          });
          await FlutterBluePlus.startScan(
            timeout: const Duration(seconds: 15),
            androidCheckLocationServices: await WicanScanRules.needsLocationOn(),
          );
        } catch (e) {
          if (!out.isClosed) out.addError(e);
        }
      },
      onCancel: () async {
        unawaited(out.close());
        await sub?.cancel();
        try {
          await FlutterBluePlus.stopScan();
        } catch (_) {}
      },
    );
    return out.stream;
  }

  @override
  Future<void> fix(PhoneSetting s) async {
    switch (s) {
      case PhoneSetting.batteryOptimization:
        await FlutterForegroundTask.requestIgnoreBatteryOptimization();
      case PhoneSetting.nearbyDevices:
        final r = await [Permission.bluetoothScan, Permission.bluetoothConnect].request();
        if (r.values.any((x) => !x.isGranted)) await openAppSettings();
      case PhoneSetting.notifications:
        if (!await Permission.notification.request().isGranted) await openAppSettings();
      case PhoneSetting.location:
        break; // only the user can switch it on
    }
  }
}
