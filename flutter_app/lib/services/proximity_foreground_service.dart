import 'dart:async';
import 'dart:convert';

import 'package:flutter/widgets.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';
import 'package:flutter_foreground_task/flutter_foreground_task.dart';

import '../models/vehicle_profile.dart';
import '../protocol/wican_ble_http.dart';
import 'proximity_engine.dart';
import 'walk_away_relock.dart';

const String kNotifBtnUnlock = 'btn_quick_unlock';
const String kNotifBtnLockMeIn = 'btn_lock_me_in';
const String kNotifBtnPanic = 'btn_panic';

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
        allowWakeLock: true,
        allowWifiLock: false,
        // Walk-up must survive Android killing the service or the user
        // swiping the app away from Recents.
        allowAutoRestart: true,
        stopWithTask: false,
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

    const buttons = _kButtonsLocked;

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

  /// Tells the running guard that the app itself sent a lock or unlock, so
  /// walk-away relock and the "Lock me in" button follow the real state.
  static Future<void> sendLockCommanded({required bool locked}) async {
    if (!await FlutterForegroundTask.isRunningService) return;
    FlutterForegroundTask.sendDataToTask({
      'type': 'lock_commanded',
      'locked': locked,
    });
  }
}

/// Runs inside Android's `connectedDevice` foreground service.
///
/// Scanning strategy (see AGENTS.md §3):
/// - Android 7+ silently throttles apps that call `startScan` more than 5 times
///   per 30 s, so this handler keeps ONE long-running, hardware-filtered scan
///   (FFF0 service UUID, `continuousUpdates`) instead of a new scan per cycle.
/// - Every [kSampleIntervalMs] the strongest RSSI seen in that window (or
///   `null` if unseen) is fed into the shared [ProximityEngine].
/// - Scan mode is `lowLatency` only while armed/approaching (fast walk-up
///   response) and `balanced` while in away-cooldown (battery).
/// - Berry scripts run on a serial queue so a slow script never blocks
///   sampling, and samples are NOT fed to the engine while our own BLE
///   connection is open (WiCAN stops advertising while connected, which would
///   otherwise look like "walked away" and reset the approach).
class ProximityBleTaskHandler extends TaskHandler {
  static const int kSampleIntervalMs = 2000;
  static const Duration _scanRestartMinGap = Duration(seconds: 8);
  static const Duration _scanHygieneRestart = Duration(minutes: 10);
  static const Duration _postScriptSettle = Duration(milliseconds: 1500);

  VehicleProfile? _vehicle;
  ProximityEngine? _engine;
  WalkAwayRelockGuard? _relock;

  StreamSubscription<List<ScanResult>>? _scanSub;
  AndroidScanMode? _activeScanMode;
  DateTime? _lastScanStart;
  DateTime? _lastTargetTimestamp;
  int? _windowBestRssi;

  Future<void> _scriptChain = Future.value();
  int _scriptsInFlight = 0;
  DateTime? _scriptSettleUntil;

  ProximityState? _lastNotifiedState;
  bool _bluetoothWasOff = false;
  bool _tickBusy = false;

  @override
  Future<void> onStart(DateTime timestamp, TaskStarter starter) async {
    WidgetsFlutterBinding.ensureInitialized();
    await _loadConfigFromStore();
    _scanSub = FlutterBluePlus.onScanResults.listen(_onScanResults);
  }

  Future<void> _loadConfigFromStore() async {
    final raw = await FlutterForegroundTask.getData<String>(key: 'active_vehicle_json');
    if (raw == null || raw.isEmpty) return;
    try {
      final parsed = VehicleProfile.fromJson(jsonDecode(raw) as Map<String, dynamic>);
      _vehicle = parsed;
      _engine = ProximityEngine(config: parsed.proximity);
      _relock = WalkAwayRelockGuard(config: parsed.proximity);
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
      final deviceChanged = _vehicle?.bleDeviceId?.toUpperCase() !=
          parsed.bleDeviceId?.toUpperCase();
      _vehicle = parsed;
      if (_engine == null || deviceChanged) {
        // New car / new WiCAN: always start in away-cooldown.
        _engine = ProximityEngine(config: parsed.proximity);
        _relock = WalkAwayRelockGuard(config: parsed.proximity);
        _windowBestRssi = null;
        _lastTargetTimestamp = null;
      } else {
        _engine!.updateConfig(parsed.proximity);
        (_relock ??= WalkAwayRelockGuard(config: parsed.proximity))
            .updateConfig(parsed.proximity);
      }
    } else if (type == 'force_arm') {
      _engine?.forceArmForTesting();
      _pushStatusToUi('Armed manually for testing', null);
    } else if (type == 'lock_commanded' && data['locked'] is bool) {
      final v = _vehicle;
      if (v != null) unawaited(_onLockStateCommanded(v, locked: data['locked'] as bool));
    }
  }

  /// Keeps walk-away relock and the notification buttons in step with the
  /// last lock / unlock that actually reached the car.
  Future<void> _onLockStateCommanded(VehicleProfile vehicle, {required bool locked}) async {
    if (locked) {
      _relock?.cancel();
    } else {
      // Unlocked by hand (app / notification) while near the car: the next
      // walk-up must still wait for a full away-cooldown.
      _engine?.markUnlockedNow();
      _relock?.armAfterUnlock();
    }
    final cfg = vehicle.proximity;
    final showLockMeIn = !locked && cfg.lockMeInPrompt;
    await FlutterForegroundTask.updateService(
      notificationTitle: locked ? 'Auto-Key • ${vehicle.name}' : '${vehicle.name} unlocked',
      notificationText: locked
          ? 'Locked'
          : (cfg.walkAwayRelock
              ? 'Tap "Lock me in" once seated. Relocks if you walk away.'
              : 'Tap "Lock me in" once seated.'),
      notificationButtons: showLockMeIn ? _kButtonsUnlocked : _kButtonsLocked,
    );
  }

  @override
  void onNotificationButtonPressed(String id) {
    final v = _vehicle;
    if (v == null || v.bleDeviceId == null) return;

    if (id == kNotifBtnPanic) {
      _enqueueScript(v, 'veh_panic', checkVoltage: false);
    } else if (id == kNotifBtnLockMeIn) {
      _enqueueScript(v, 'veh_lock', checkVoltage: false);
    } else if (id == kNotifBtnUnlock) {
      _engine?.markUnlockedNow();
      _enqueueScript(v, v.proximity.unlockScriptName, checkVoltage: false);
    }
  }

  void _onScanResults(List<ScanResult> results) {
    final target = _vehicle?.bleDeviceId?.toUpperCase();
    if (target == null) return;
    // WiCAN PRO advertises from a rotating resolvable private address; its
    // advertised name WiC_<device id> is stable (docs.meatpi.com BLE API), so
    // match either the bonded address or the paired device's name.
    final targetName = _vehicle?.bleDeviceName;
    final nameUsable = targetName != null && targetName.startsWith('WiC_');
    for (final r in results) {
      final idMatch = r.device.remoteId.str.toUpperCase() == target;
      final nameMatch = nameUsable && r.advertisementData.advName == targetName;
      if (!idMatch && !nameMatch) continue;
      // scanResults re-emits the accumulated list; only count fresh adverts.
      if (_lastTargetTimestamp != null && !r.timeStamp.isAfter(_lastTargetTimestamp!)) {
        continue;
      }
      _lastTargetTimestamp = r.timeStamp;
      if (_windowBestRssi == null || r.rssi > _windowBestRssi!) {
        _windowBestRssi = r.rssi;
      }
    }
  }

  @override
  void onRepeatEvent(DateTime timestamp) {
    if (_tickBusy) return;
    _tickBusy = true;
    unawaited(_tick().whenComplete(() => _tickBusy = false));
  }

  Future<void> _tick() async {
    final vehicle = _vehicle;
    final engine = _engine;
    if (vehicle == null ||
        engine == null ||
        vehicle.bleDeviceId == null ||
        !vehicle.proximity.enabled) {
      await _stopScanIfRunning();
      return;
    }

    try {
      final adapterState = await FlutterBluePlus.adapterState.first;
      if (adapterState != BluetoothAdapterState.on) {
        if (!_bluetoothWasOff) {
          _bluetoothWasOff = true;
          _activeScanMode = null;
          _pushStatusToUi('Bluetooth is OFF', null);
        }
        return;
      }
      _bluetoothWasOff = false;

      await _ensureScanning(engine.state);

      // Take this window's sample and start a new window.
      final sample = _windowBestRssi;
      _windowBestRssi = null;

      // While our own GATT link is open (or just closed) WiCAN is not
      // advertising: skip the sample instead of treating it as "away".
      final settle = _scriptSettleUntil;
      if (_scriptsInFlight > 0 || (settle != null && DateTime.now().isBefore(settle))) {
        return;
      }

      final eval = engine.onScanSample(rssi: sample);
      _pushStatusToUi(eval.reason, sample);

      // Walk-away relock: the doors were unlocked recently and the signal is
      // fading. Locking needs no voltage check (always the safe direction).
      final relock = _relock?.onSample(rssi: sample) ?? RelockDecision.none;
      if (relock == RelockDecision.relockNow) {
        _pushStatusToUi('Walked away from unlocked car — locking', sample);
        await FlutterForegroundTask.updateService(
          notificationTitle: 'Auto-Key • ${vehicle.name}',
          notificationText: 'You walked away — locking doors',
        );
        _enqueueScript(vehicle, 'veh_lock', checkVoltage: false, isRelock: true);
      }

      if (eval.state != _lastNotifiedState || eval.trigger != ProximityTrigger.none) {
        _lastNotifiedState = eval.state;
        await FlutterForegroundTask.updateService(
          notificationTitle: 'Auto-Key • ${vehicle.name}',
          notificationText: eval.reason,
        );
      }

      switch (eval.trigger) {
        case ProximityTrigger.stage1WelcomeLights:
          _enqueueScript(
            vehicle,
            vehicle.proximity.welcomeLightsScriptName,
            checkVoltage: vehicle.proximity.enableVoltageInterlock,
          );
          break;
        case ProximityTrigger.stage2DoorstepUnlock:
          _enqueueScript(
            vehicle,
            vehicle.proximity.unlockScriptName,
            checkVoltage: vehicle.proximity.enableVoltageInterlock,
          );
          break;
        case ProximityTrigger.stage2RequestTapConfirmation:
          await FlutterForegroundTask.updateService(
            notificationTitle: 'At ${vehicle.name} — Tap Unlock',
            notificationText: 'Tap "Unlock" below to unlock doors safely',
          );
          break;
        case ProximityTrigger.none:
          break;
      }
    } catch (e) {
      _pushStatusToUi('Scan error: $e', null);
    }
  }

  AndroidScanMode _scanModeFor(ProximityState state) {
    switch (state) {
      case ProximityState.armedAway:
      case ProximityState.approaching:
        return AndroidScanMode.lowLatency;
      case ProximityState.cooldownWaitingAway:
      case ProximityState.disarmed:
        return AndroidScanMode.balanced;
    }
  }

  Future<void> _ensureScanning(ProximityState state) async {
    final wanted = _scanModeFor(state);
    final now = DateTime.now();
    final last = _lastScanStart;

    final needsStart = !FlutterBluePlus.isScanningNow || _activeScanMode == null;
    final needsModeChange = _activeScanMode != null && _activeScanMode!.value != wanted.value;
    final needsHygiene = last != null &&
        now.difference(last) >= _scanHygieneRestart &&
        state != ProximityState.approaching;

    if (!needsStart && !needsModeChange && !needsHygiene) return;

    // Never exceed Android's 5-starts-per-30s budget (startScan also
    // stops any running scan, so every call counts).
    if (last != null && now.difference(last) < _scanRestartMinGap) return;

    _lastScanStart = now;
    _activeScanMode = wanted;
    await FlutterBluePlus.startScan(
      withServices: [WicanBleUuids.service],
      continuousUpdates: true,
      androidScanMode: wanted,
    );
  }

  Future<void> _stopScanIfRunning() async {
    if (FlutterBluePlus.isScanningNow) {
      try {
        await FlutterBluePlus.stopScan();
      } catch (_) {}
    }
    _activeScanMode = null;
  }

  void _enqueueScript(
    VehicleProfile vehicle,
    String scriptName, {
    required bool checkVoltage,
    bool isRelock = false,
  }) {
    _scriptsInFlight += 1;
    _scriptChain = _scriptChain.then((_) async {
      try {
        await _executeScriptImmediate(
          vehicle,
          scriptName,
          checkVoltage: checkVoltage,
          isRelock: isRelock,
        );
      } finally {
        _scriptsInFlight -= 1;
        _scriptSettleUntil = DateTime.now().add(_postScriptSettle);
      }
    });
  }

  Future<void> _executeScriptImmediate(
    VehicleProfile vehicle,
    String scriptName, {
    required bool checkVoltage,
    bool isRelock = false,
  }) async {
    final client = WicanBleHttpClient();
    var reachedCar = false;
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
      reachedCar = true;
      final ok = res.isOk;
      final summary = ok
          ? (isRelock
              ? 'Walk-away lock sent (${res.latency.inMilliseconds} ms)'
              : 'Auto-ran $scriptName (${res.latency.inMilliseconds} ms)')
          : '$scriptName HTTP ${res.statusCode}';

      final cfg = vehicle.proximity;
      if (ok && WalkAwayRelockGuard.isLockScript(scriptName)) {
        await _onLockStateCommanded(vehicle, locked: true);
        await FlutterForegroundTask.updateService(notificationText: summary);
      } else if (ok && WalkAwayRelockGuard.isUnlockScript(scriptName, cfg)) {
        await _onLockStateCommanded(vehicle, locked: false);
      } else if (isRelock) {
        await FlutterForegroundTask.updateService(
          notificationTitle: '${vehicle.name} may still be UNLOCKED',
          notificationText: 'Walk-away lock failed ($summary). Lock it from the app.',
          notificationButtons: _kButtonsUnlocked,
        );
      } else {
        await FlutterForegroundTask.updateService(
          notificationTitle: 'Auto-Key • ${vehicle.name}',
          notificationText: summary,
        );
      }
      FlutterForegroundTask.sendDataToMain({
        'type': 'script_triggered',
        'script': scriptName,
        'ok': ok,
        'summary': summary,
      });
    } catch (e) {
      _pushStatusToUi('Trigger $scriptName failed: $e', null);
      if (isRelock && !reachedCar) {
        // Out of reach already: say so loudly instead of failing silently.
        await FlutterForegroundTask.updateService(
          notificationTitle: '${vehicle.name} may still be UNLOCKED',
          notificationText: 'Walk-away lock could not reach the car. Lock it when back in range.',
          notificationButtons: _kButtonsUnlocked,
        );
      }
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
  Future<void> onDestroy(DateTime timestamp, bool isTimeout) async {
    await _scanSub?.cancel();
    _scanSub = null;
    try {
      await FlutterBluePlus.stopScan();
    } catch (_) {}
  }
}
