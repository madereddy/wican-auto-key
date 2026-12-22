import 'dart:async';
import 'dart:convert';

import 'package:flutter/widgets.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';
import 'package:flutter_foreground_task/flutter_foreground_task.dart';
import 'package:wican_device_lock/wican_device_lock.dart';

import '../models/vehicle_profile.dart';
import '../protocol/wican_ble_http.dart';
import 'activity_log.dart';
import 'battery_drain_tracker.dart';
import 'ble_wican_link.dart';
import 'guard_health.dart';
import 'guard_trial.dart';
import 'held_link_tracker.dart';
import 'multi_vehicle_proximity_router.dart';
import 'storage_service.dart';
import 'walk_up_guard.dart';

export 'walk_up_guard.dart';

const List<NotificationButton> _kButtonsLocked = [
  NotificationButton(id: kNotifBtnUnlock, text: 'Unlock'),
  NotificationButton(id: kNotifBtnPanic, text: 'Panic'),
];

/// Shown after an unlock: one tap locks her in once she is seated.
const List<NotificationButton> _kButtonsUnlocked = [
  NotificationButton(id: kNotifBtnLockMeIn, text: 'Lock me in'),
  NotificationButton(id: kNotifBtnPanic, text: 'Panic'),
];

/// Entry point for the Android Foreground Service isolate.
@pragma('vm:entry-point')
void startProximityCallback() {
  FlutterForegroundTask.setTaskHandler(ProximityBleTaskHandler());
}

/// Manifest meta-data that names the guard notification's status-bar icon
/// (`@drawable/ic_stat_wican`, a white silhouette of the app logo). Without
/// it Android shows the full-colour launcher icon as a white blob.
const String kGuardNotificationIconMetaData = 'com.local.wican.wican_auto_key.NOTIFICATION_ICON';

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
        // Sampling cadence over ONE long-running filtered scan (see ProximityBleTaskHandler).
        eventAction: ForegroundTaskEventAction.repeat(ProximityBleTaskHandler.kSampleIntervalMs),
        autoRunOnBoot: true,
        // Installing an update kills the guard's process. Restart it from the
        // stored config, as after a reboot: every car gets a NEW engine that
        // starts in away-cooldown, so an update never arms it at the door.
        autoRunOnMyPackageReplaced: true,
        allowWakeLock: true,
        allowWifiLock: false,
        // Walk-up must survive Android killing the service or the user
        // swiping the app away from Recents.
        allowAutoRestart: true,
        stopWithTask: false,
      ),
    );
  }

  /// Syncs the full set of paired cars. ONE foreground service watches every
  /// car that has a paired WiCAN and proximity enabled; the rest are ignored.
  static Future<bool> syncVehicles(List<VehicleProfile> vehicles) async {
    final eligible = vehicles.where(MultiVehicleProximityRouter.isEligible).toList();
    if (eligible.isEmpty) {
      await stop();
      return false;
    }

    // A real car takes over from a trial.
    await FlutterForegroundTask.removeData(key: kStoreGuardTrial);

    final payload = eligible.map((v) => v.toJson()).toList();
    await FlutterForegroundTask.saveData(
      key: kStoreVehiclesJson,
      value: jsonEncode(payload),
    );
    // Single-vehicle storage key from older builds: superseded.
    await FlutterForegroundTask.removeData(key: kStoreLegacyVehicleJson);

    if (await FlutterForegroundTask.isRunningService) {
      // The task isolate owns the notification (it knows which car is
      // unlocked), so it re-publishes after applying the new config.
      FlutterForegroundTask.sendDataToTask({
        'type': 'config_update',
        'vehicles': payload,
      });
      return true;
    }

    final single = eligible.length == 1 ? eligible.first : null;
    return _startService(
      title: single != null ? 'Auto-Key Active • ${single.displayName}' : 'Watching ${eligible.length} cars',
      text: single != null
          ? 'Monitoring ${single.displayName} proximity...'
          : eligible.map((v) => v.displayName).join(' · '),
      buttons: _kButtonsLocked,
    );
  }

  static Future<bool> _startService({
    required String title,
    required String text,
    required List<NotificationButton> buttons,
  }) async {
    final result = await FlutterForegroundTask.startService(
      serviceId: 7501,
      notificationTitle: title,
      notificationText: text,
      notificationButtons: buttons,
      notificationIcon: const NotificationIcon(
        metaDataName: kGuardNotificationIconMetaData,
        backgroundColor: Color(0xFF3E9BFF), // AppColors.link
      ),
      callback: startProximityCallback,
    );
    return result is ServiceRequestSuccess;
  }

  /// Runs the guard without a car (guard_trial.dart). False when a real car is
  /// being watched, or Android refused to start the service.
  static Future<bool> startTrial(TrialConfig config) async {
    final cars = parseStoredVehicles(
      vehiclesJson: await FlutterForegroundTask.getData<String>(key: kStoreVehiclesJson),
    );
    if (!trialMayRun(anyCarWatched: cars.any(MultiVehicleProximityRouter.isEligible), config: config)) {
      return false;
    }
    final raw = jsonEncode(config.toJson());
    await FlutterForegroundTask.removeData(key: kStoreGuardTrialLog);
    await FlutterForegroundTask.saveData(key: kStoreGuardTrial, value: raw);
    if (await FlutterForegroundTask.isRunningService) {
      FlutterForegroundTask.sendDataToTask({'type': 'trial_update', 'trial': raw});
      return true;
    }
    final started = await _startService(title: kTrialTitle, text: kTrialText, buttons: const []);
    if (!started) await FlutterForegroundTask.removeData(key: kStoreGuardTrial);
    return started;
  }

  /// Ends the trial; its log stays readable until the next one starts.
  static Future<void> stopTrial() async {
    if (await FlutterForegroundTask.getData<String>(key: kStoreGuardTrial) == null) return;
    await FlutterForegroundTask.removeData(key: kStoreGuardTrial);
    await stop();
  }

  static Future<({TrialConfig? config, TrialLog log})> loadTrial() async {
    final raw = await FlutterForegroundTask.getData<String>(key: kStoreGuardTrial);
    final log = await FlutterForegroundTask.getData<String>(key: kStoreGuardTrialLog);
    return (config: TrialConfig.tryParse(raw), log: TrialLog.fromJson(decodeStoredJson(log)));
  }

  static Future<({GuardHealthLog log, DateTime? stoppedAt, bool running})> loadHealth() async {
    final raw = await FlutterForegroundTask.getData<String>(key: kStoreGuardHealth);
    final stopped = await FlutterForegroundTask.getData<String>(key: kStoreGuardStoppedAt);
    return (
      log: GuardHealthLog.fromJson(decodeStoredJson(raw)),
      stoppedAt: stopped == null ? null : DateTime.tryParse(stopped),
      running: await FlutterForegroundTask.isRunningService,
    );
  }

  /// Takes (and clears) the 12 V readings the guard buffered.
  static Future<List<({String vehicleId, VoltageSample sample})>> takeBufferedBatteryReadings() async {
    final raw = await FlutterForegroundTask.getData<String>(key: kStoreBatteryReadings);
    if (raw == null) return const [];
    await FlutterForegroundTask.removeData(key: kStoreBatteryReadings);
    return parseBufferedBatteryReadings(raw);
  }

  /// Takes (and clears) the activity entries the guard buffered.
  static Future<List<({String vehicleId, ActivityEntry entry})>> takeBufferedActivity() async {
    final raw = await FlutterForegroundTask.getData<String>(key: kStoreActivity);
    if (raw == null) return const [];
    await FlutterForegroundTask.removeData(key: kStoreActivity);
    return parseBufferedActivity(raw);
  }

  /// No car to watch any more. A running trial keeps the service.
  static Future<void> stop() async {
    await FlutterForegroundTask.removeData(key: kStoreVehiclesJson);
    await FlutterForegroundTask.removeData(key: kStoreLegacyVehicleJson);
    if (await FlutterForegroundTask.getData<String>(key: kStoreGuardTrial) != null) {
      if (await FlutterForegroundTask.isRunningService) {
        FlutterForegroundTask.sendDataToTask({'type': 'config_update', 'vehicles': const <Object>[]});
      }
      return;
    }
    if (await FlutterForegroundTask.isRunningService) {
      // On purpose: the silence that follows is not Android killing the guard.
      await FlutterForegroundTask.saveData(
          key: kStoreGuardStoppedAt, value: DateTime.now().toUtc().toIso8601String());
      await FlutterForegroundTask.stopService();
    }
  }

  /// Arms one car for driveway testing.
  static void sendForceArm({String? vehicleId}) {
    FlutterForegroundTask.sendDataToTask({
      'type': 'force_arm',
      'vehicleId': ?vehicleId,
    });
  }

  /// Tells the running guard that the app itself sent a lock or unlock to
  /// [vehicleId], so that car's walk-away relock and the "Lock me in" button
  /// follow the real state.
  static Future<void> sendLockCommanded({
    required bool locked,
    required String vehicleId,
  }) async {
    if (!await FlutterForegroundTask.isRunningService) return;
    FlutterForegroundTask.sendDataToTask({
      'type': 'lock_commanded',
      'vehicleId': vehicleId,
      'locked': locked,
    });
  }
}

/// Runs inside Android's `connectedDevice` foreground service and connects the
/// plugins to [WalkUpGuard], which makes every decision.
class ProximityBleTaskHandler extends TaskHandler {
  static const int kSampleIntervalMs = WalkUpGuard.kSampleIntervalMs;

  final WalkUpGuard _guard = WalkUpGuard(
    radio: _PluginRadio(),
    store: _PluginStore(),
    notifier: _PluginNotifier(),
    sendToApp: FlutterForegroundTask.sendDataToMain,
    isDeviceLocked: WicanDeviceLock.isDeviceLocked,
  );

  StreamSubscription<List<ScanResult>>? _scanSub;

  @override
  Future<void> onStart(DateTime timestamp, TaskStarter starter) async {
    WidgetsFlutterBinding.ensureInitialized();
    await _guard.start();
    _scanSub = FlutterBluePlus.onScanResults.listen((results) => _guard.onAdverts([
          for (final r in results)
            AdvertSample(
              address: r.device.remoteId.str,
              advName: r.advertisementData.advName,
              rssi: r.rssi,
              timestamp: r.timeStamp,
            ),
        ]),
        // Android ended the scan; the guard sees that on its next tick.
        onError: (Object _) {});
  }

  @override
  void onReceiveData(Object data) => _guard.onAppMessage(data);

  @override
  void onNotificationButtonPressed(String id) => _guard.onButton(id);

  @override
  void onRepeatEvent(DateTime timestamp) => unawaited(_guard.tick());

  @override
  Future<void> onDestroy(DateTime timestamp, bool isTimeout) async {
    await _scanSub?.cancel();
    _scanSub = null;
    await _guard.close();
  }
}

class _PluginRadio implements GuardRadio {
  @override
  Future<bool> bluetoothOn() async => await FlutterBluePlus.adapterState.first == BluetoothAdapterState.on;

  @override
  Future<List<ConnectedDevice>> connectedDevices() async => [
        for (final d in await FlutterBluePlus.systemDevices([WicanBleUuids.service]))
          (address: d.remoteId.str, name: d.platformName),
      ];

  @override
  bool get isScanning => FlutterBluePlus.isScanningNow;

  @override
  Future<void> startScan({required bool fast, String? onlyAddress}) async => FlutterBluePlus.startScan(
        withServices: [if (onlyAddress == null) WicanBleUuids.service],
        withRemoteIds: [?onlyAddress],
        continuousUpdates: true,
        androidCheckLocationServices: await WicanScanRules.needsLocationOn(),
        androidScanMode: fast ? AndroidScanMode.lowLatency : AndroidScanMode.balanced,
      );

  @override
  Future<void> stopScan() => FlutterBluePlus.stopScan();

  @override
  GuardLink newLink() => BleGuardLink(WicanBleHttpClient());
}

class _PluginStore implements GuardStore {
  @override
  Future<String?> read(String key) => FlutterForegroundTask.getData<String>(key: key);
  @override
  Future<void> write(String key, String value) => FlutterForegroundTask.saveData(key: key, value: value);
  @override
  Future<void> remove(String key) => FlutterForegroundTask.removeData(key: key);
  @override
  Future<BatteryLog> batteryLog(String vehicleId) => StorageService().loadBatteryLog(vehicleId, fresh: true);
}

class _PluginNotifier implements GuardNotifier {
  @override
  Future<void> show({required String title, required String text, GuardButtons buttons = GuardButtons.keep}) =>
      FlutterForegroundTask.updateService(
        notificationTitle: title,
        notificationText: text,
        // An empty list removes the buttons, null keeps them.
        notificationButtons: switch (buttons) {
          GuardButtons.keep => null,
          GuardButtons.none => const [],
          GuardButtons.locked => _kButtonsLocked,
          GuardButtons.unlocked => _kButtonsUnlocked,
        },
      );

  @override
  Future<bool?> batteryWarning({required int id, required String title, required String text}) =>
      WicanAlerts.showBatteryWarning(id: id, title: title, text: text);
}
