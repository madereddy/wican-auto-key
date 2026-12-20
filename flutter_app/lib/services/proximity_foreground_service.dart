import 'dart:async';
import 'dart:convert';

import 'package:flutter/widgets.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';
import 'package:flutter_foreground_task/flutter_foreground_task.dart';

import '../models/vehicle_profile.dart';
import '../protocol/wican_ble_http.dart';
import 'proximity_engine.dart';

const String kNotifBtnUnlock = 'btn_quick_unlock';
const String kNotifBtnPanic = 'btn_panic';

/// Entry point for the Android Foreground Service isolate.
@pragma('vm:entry-point')
void startProximityCallback() {
  FlutterForegroundTask.setTaskHandler(ProximityBleTaskHandler());
}

class ProximityServiceController {
  static void init() {
    FlutterForegroundTask.init(
      androidNotificationOptions: AndroidNotificationOptions(
        channelId: 'wican_auto_key_proximity',
        channelName: 'WiCAN Auto-Key Walk-Up Guard',
        channelDescription: 'Monitors bonded WiCAN PRO BLE proximity for safe walk-up unlock',
        channelImportance: NotificationChannelImportance.LOW,
        priority: NotificationPriority.LOW,
        onlyAlertOnce: true,
      ),
      iosNotificationOptions: const IOSNotificationOptions(
        showNotification: false,
        playSound: false,
      ),
      foregroundTaskOptions: ForegroundTaskOptions(
        eventAction: ForegroundTaskEventAction.repeat(4000), // scan cadence: every 4 seconds
        autoRunOnBoot: true,
        allowWakeLock: true,
        allowWifiLock: false,
      ),
    );
  }

  static Future<bool> startOrUpdate(VehicleProfile vehicle) async {
    if (vehicle.bleDeviceId == null || !vehicle.proximity.enabled) {
      await stop();
      return false;
    }

    await FlutterForegroundTask.saveData(
      key: 'active_vehicle_json',
      value: jsonEncode(vehicle.toJson()),
    );

    final buttons = <NotificationButton>[
      const NotificationButton(id: kNotifBtnUnlock, text: 'Unlock'),
      const NotificationButton(id: kNotifBtnPanic, text: 'Panic'),
    ];

    if (await FlutterForegroundTask.isRunningService) {
      FlutterForegroundTask.sendDataToTask({
        'type': 'config_update',
        'vehicle': vehicle.toJson(),
      });
      await FlutterForegroundTask.updateService(
        notificationTitle: 'Auto-Key Active • ${vehicle.name}',
        notificationText: 'Walk-up guard armed (doorstep ${vehicle.proximity.unlockRssiDbm} dBm)',
        notificationButtons: buttons,
      );
      return true;
    }

    final result = await FlutterForegroundTask.startService(
      serviceId: 7501,
      notificationTitle: 'Auto-Key Active • ${vehicle.name}',
      notificationText: 'Monitoring ${vehicle.name} proximity...',
      notificationButtons: buttons,
      callback: startProximityCallback,
    );
    return result is ServiceRequestSuccess;
  }

  static Future<void> stop() async {
    if (await FlutterForegroundTask.isRunningService) {
      await FlutterForegroundTask.stopService();
    }
  }

  static void sendForceArm() {
    FlutterForegroundTask.sendDataToTask({'type': 'force_arm'});
  }
}

/// Runs inside Android's `connectedDevice` foreground service.
class ProximityBleTaskHandler extends TaskHandler {
  VehicleProfile? _vehicle;
  ProximityEngine? _engine;
  bool _cycleBusy = false;

  @override
  Future<void> onStart(DateTime timestamp, TaskStarter starter) async {
    WidgetsFlutterBinding.ensureInitialized();
    await _loadConfigFromStore();
  }

  Future<void> _loadConfigFromStore() async {
    final raw = await FlutterForegroundTask.getData<String>(key: 'active_vehicle_json');
    if (raw == null || raw.isEmpty) return;
    try {
      final parsed = VehicleProfile.fromJson(jsonDecode(raw) as Map<String, dynamic>);
      _vehicle = parsed;
      _engine = ProximityEngine(config: parsed.proximity);
    } catch (_) {}
  }

  @override
  void onReceiveData(Object data) {
    if (data is! Map) return;
    final type = data['type'];
    if (type == 'config_update' && data['vehicle'] is Map) {
      final parsed = VehicleProfile.fromJson(
        Map<String, dynamic>.from(data['vehicle'] as Map),
      );
      _vehicle = parsed;
      if (_engine == null) {
        _engine = ProximityEngine(config: parsed.proximity);
      } else {
        _engine!.updateConfig(parsed.proximity);
      }
    } else if (type == 'force_arm') {
      _engine?.forceArmForTesting();
      _pushStatusToUi('Armed manually for testing', null);
    }
  }

  @override
  void onNotificationButtonPressed(String id) {
    final v = _vehicle;
    if (v == null || v.bleDeviceId == null) return;

    if (id == kNotifBtnPanic) {
      unawaited(_executeScriptImmediate(v, 'veh_panic', checkVoltage: false));
    } else if (id == kNotifBtnUnlock) {
      unawaited(_executeScriptImmediate(v, v.proximity.unlockScriptName, checkVoltage: false));
      _engine?.markUnlockedNow();
    }
  }

  @override
  void onRepeatEvent(DateTime timestamp) {
    if (_cycleBusy) return;
    unawaited(_runScanCycle());
  }

  Future<void> _runScanCycle() async {
    final vehicle = _vehicle;
    final engine = _engine;
    if (vehicle == null ||
        engine == null ||
        vehicle.bleDeviceId == null ||
        !vehicle.proximity.enabled) {
      return;
    }

    _cycleBusy = true;
    try {
      final adapterState = await FlutterBluePlus.adapterState.first;
      if (adapterState != BluetoothAdapterState.on) {
        _pushStatusToUi('Bluetooth is OFF', null);
        return;
      }

      int? strongestRssi;
      final sub = FlutterBluePlus.scanResults.listen((results) {
        for (final r in results) {
          if (r.device.remoteId.str.toUpperCase() ==
              vehicle.bleDeviceId!.toUpperCase()) {
            if (strongestRssi == null || r.rssi > strongestRssi!) {
              strongestRssi = r.rssi;
            }
          }
        }
      });

      try {
        await FlutterBluePlus.startScan(
          withServices: [WicanBleUuids.service],
          timeout: const Duration(milliseconds: 2200),
        );
        await Future.delayed(const Duration(milliseconds: 2400));
      } finally {
        await FlutterBluePlus.stopScan();
        await sub.cancel();
      }

      final eval = engine.onScanSample(rssi: strongestRssi);
      _pushStatusToUi(eval.reason, strongestRssi);

      await FlutterForegroundTask.updateService(
        notificationTitle: 'Auto-Key • ${vehicle.name}',
        notificationText: eval.reason,
      );

      if (eval.trigger == ProximityTrigger.stage1WelcomeLights) {
        await _executeScriptImmediate(
          vehicle,
          vehicle.proximity.welcomeLightsScriptName,
          checkVoltage: vehicle.proximity.enableVoltageInterlock,
        );
      } else if (eval.trigger == ProximityTrigger.stage2DoorstepUnlock) {
        await _executeScriptImmediate(
          vehicle,
          vehicle.proximity.unlockScriptName,
          checkVoltage: vehicle.proximity.enableVoltageInterlock,
        );
      } else if (eval.trigger == ProximityTrigger.stage2RequestTapConfirmation) {
        await FlutterForegroundTask.updateService(
          notificationTitle: 'At ${vehicle.name} — Tap Unlock',
          notificationText: 'Tap "Unlock" below to unlock doors safely',
        );
      }
    } catch (e) {
      _pushStatusToUi('Scan error: $e', null);
    } finally {
      _cycleBusy = false;
    }
  }

  Future<void> _executeScriptImmediate(
    VehicleProfile vehicle,
    String scriptName, {
    required bool checkVoltage,
  }) async {
    final client = WicanBleHttpClient();
    try {
      final device = BluetoothDevice.fromId(vehicle.bleDeviceId!);
      await client.connect(device);

      if (checkVoltage) {
        final vbat = await client.readBatteryVoltage();
        if (vbat != null && vbat >= vehicle.proximity.runningVoltageCutoff) {
          _pushStatusToUi(
            'Blocked $scriptName: engine running (${vbat.toStringAsFixed(1)} V)',
            null,
          );
          return;
        }
      }

      final res = await client.runBerryScript(scriptName);
      final ok = res.isOk;
      final summary = ok
          ? 'Auto-ran $scriptName (${res.latency.inMilliseconds} ms)'
          : '$scriptName HTTP ${res.statusCode}';

      await FlutterForegroundTask.updateService(
        notificationTitle: 'Auto-Key • ${vehicle.name}',
        notificationText: summary,
      );
      FlutterForegroundTask.sendDataToMain({
        'type': 'script_triggered',
        'script': scriptName,
        'ok': ok,
        'summary': summary,
      });
    } catch (e) {
      _pushStatusToUi('Trigger $scriptName failed: $e', null);
    } finally {
      await Future.delayed(const Duration(milliseconds: 250));
      await client.disconnect();
    }
  }

  void _pushStatusToUi(String message, int? rssi) {
    FlutterForegroundTask.sendDataToMain({
      'type': 'proximity_status',
      'state': _engine?.state.name ?? 'disarmed',
      'message': message,
      'rssi': rssi,
    });
  }

  @override
  Future<void> onDestroy(DateTime timestamp) async {
    try {
      await FlutterBluePlus.stopScan();
    } catch (_) {}
  }
}
