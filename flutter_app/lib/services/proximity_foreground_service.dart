import 'dart:async';
import 'dart:convert';

import 'package:flutter/widgets.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';
import 'package:flutter_foreground_task/flutter_foreground_task.dart';
import 'package:wican_device_lock/wican_device_lock.dart';

import '../models/vehicle_profile.dart';
import '../protocol/wican_ble_http.dart';
import 'activity_log.dart';
import 'multi_vehicle_proximity_router.dart';
import 'proximity_engine.dart';
import 'walk_away_relock.dart';
import 'background_battery_warning.dart';
import 'battery_drain_tracker.dart';
import 'guard_health.dart';
import 'guard_trial.dart';
import 'held_link_tracker.dart';
import 'link_rssi_confirm.dart';
import 'signal_distance.dart';
import 'script_run_result.dart';
import 'storage_service.dart';
import 'walk_up_explainer.dart';

const String kNotifBtnUnlock = 'btn_quick_unlock';
const String kNotifBtnLockMeIn = 'btn_lock_me_in';
const String kNotifBtnPanic = 'btn_panic';

/// Quick Settings tiles (android/.../tiles/CarActionTileService.kt) press the
/// guard's buttons with these ids; same car rules as the notification buttons.
const String kTileBtnLock = 'tile_lock';
const String kTileBtnUnlock = 'tile_unlock';
const String kTileBtnPanic = 'tile_panic';

/// Which button a notification action / Quick Settings tile id means.
NotificationButtonKind? notificationButtonKindFor(String id) => switch (id) {
      kNotifBtnPanic || kTileBtnPanic => NotificationButtonKind.panic,
      kNotifBtnLockMeIn || kTileBtnLock => NotificationButtonKind.lockMeIn,
      kNotifBtnUnlock || kTileBtnUnlock => NotificationButtonKind.unlock,
      _ => null,
    };

/// Persisted list of paired cars with the walk-up guard (JSON array).
const String kStoreVehiclesJson = 'vehicles_json';

/// Unlock from a notification button or Quick Settings tile needs the phone
/// unlocked (secure lock screen passed), like the iOS unlock intent's
/// device authentication: someone holding a locked phone near the car must
/// not be able to open it. Lock and Panic work from the lock screen.
/// [deviceLocked] null (unknown, plugin missing) counts as locked.
bool mayRunButtonPress(NotificationButtonKind kind, {required bool? deviceLocked}) =>
    kind != NotificationButtonKind.unlock || deviceLocked == false;

/// What the guard shows when it skips [script] for [vehicle] because the app
/// did not list it in `proximity.guardScripts` (a placeholder / unsupported
/// script, or settings from an older build). Nothing is sent: no BLE link.
/// `notify` is false for an automatic walk-up action nobody is waiting on.
({String title, String text, bool notify, String status}) guardSkipNotice(
  VehicleProfile vehicle,
  String script, {
  bool isRelock = false,
  bool pressed = false,
}) {
  final name = vehicle.displayName;
  if (vehicle.proximity.guardScripts == null) {
    return (
      title: 'Open WiCAN Auto-Key once',
      text: '$name\'s settings need refreshing. $script was not sent.',
      notify: true,
      status: 'Skipped $script: open the app once to refresh car settings',
    );
  }
  final status = 'Skipped $script: not available on this car (nothing sent)';
  if (isRelock) {
    return (
      title: '$name may still be UNLOCKED',
      text: 'This car cannot be locked from the app yet. Lock it with the key.',
      notify: true,
      status: status,
    );
  }
  final what = switch (script) {
    'veh_panic' => 'Panic',
    'veh_lock' => 'Lock',
    _ => script,
  };
  return (
    title: '$what is not available on $name',
    text: script == 'veh_panic'
        ? 'Nothing was sent. In an emergency use your phone\'s Emergency SOS.'
        : 'Its script does nothing on this car yet. Nothing was sent.',
    notify: pressed,
    status: status,
  );
}

/// 12 V readings the guard took (voltage interlock) while the app may not be
/// running: `[{"id": vehicleId, "t": iso8601, "v": volts}]`. The dashboard
/// moves them into each car's battery log ([takeBufferedBatteryReadings]).
const String kStoreBatteryReadings = 'battery_readings_json';
const int kMaxBufferedBatteryReadings = 200;

/// Parses [kStoreBatteryReadings]; junk entries are skipped.
List<({String vehicleId, VoltageSample sample})> parseBufferedBatteryReadings(String? raw) {
  if (raw == null || raw.isEmpty) return const [];
  try {
    final list = jsonDecode(raw);
    if (list is! List) return const [];
    final out = <({String vehicleId, VoltageSample sample})>[];
    for (final e in list) {
      if (e is! Map || e['id'] is! String) continue;
      final s = VoltageSample.fromJson({'t': e['t'], 'v': e['v'], 's': VoltageSource.walkUp.name});
      if (s != null) out.add((vehicleId: e['id'] as String, sample: s));
    }
    return out;
  } catch (_) {
    return const [];
  }
}

/// [raw] with one more reading, keeping the newest [kMaxBufferedBatteryReadings].
String appendBufferedBatteryReading(String? raw, String vehicleId, DateTime at, double volts) {
  List<dynamic> list;
  try {
    final d = raw == null || raw.isEmpty ? const [] : jsonDecode(raw);
    list = d is List ? List<dynamic>.of(d) : <dynamic>[];
  } catch (_) {
    list = <dynamic>[];
  }
  list.add({'id': vehicleId, 't': at.toUtc().toIso8601String(), 'v': volts});
  if (list.length > kMaxBufferedBatteryReadings) {
    list = list.sublist(list.length - kMaxBufferedBatteryReadings);
  }
  return jsonEncode(list);
}

/// Activity history the guard wrote while the app may not be running
/// ([appendBufferedActivity]); the dashboard moves it into each car's log.
const String kStoreActivity = 'activity_json';

/// Legacy single-vehicle key; read once as a fallback, then removed.
const String kStoreLegacyVehicleJson = 'active_vehicle_json';

const List<NotificationButton> _kButtonsLocked = [
  NotificationButton(id: kNotifBtnUnlock, text: 'Unlock'),
  NotificationButton(id: kNotifBtnPanic, text: 'Panic'),
];

/// Shown after an unlock: one tap locks her in once she is seated.
const List<NotificationButton> _kButtonsUnlocked = [
  NotificationButton(id: kNotifBtnLockMeIn, text: 'Lock me in'),
  NotificationButton(id: kNotifBtnPanic, text: 'Panic'),
];

const String kTrialTitle = 'Trial running';
const String kTrialText = 'Nothing is sent to any car.';

Object? _decodeOrNull(String? raw) {
  if (raw == null || raw.isEmpty) return null;
  try {
    return jsonDecode(raw);
  } catch (_) {
    return null;
  }
}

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
    return (config: TrialConfig.tryParse(raw), log: TrialLog.fromJson(_decodeOrNull(log)));
  }

  static Future<({GuardHealthLog log, DateTime? stoppedAt, bool running})> loadHealth() async {
    final raw = await FlutterForegroundTask.getData<String>(key: kStoreGuardHealth);
    final stopped = await FlutterForegroundTask.getData<String>(key: kStoreGuardStoppedAt);
    return (
      log: GuardHealthLog.fromJson(_decodeOrNull(raw)),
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

/// Runs inside Android's `connectedDevice` foreground service.
///
/// Scanning strategy (see AGENTS.md §3):
/// - Android 7+ silently throttles apps that call `startScan` more than 5 times
///   per 30 s, so this handler keeps ONE long-running, hardware-filtered scan
///   (FFF0 service UUID, `continuousUpdates`) shared by EVERY paired car,
///   instead of a new scan per cycle or per car.
/// - Every [kSampleIntervalMs] each car's strongest RSSI seen in that window
///   (or `null` if unseen) is fed into that car's own [ProximityEngine] by the
///   [MultiVehicleProximityRouter].
/// - Scan mode is `lowLatency` while ANY car is armed/approaching (fast walk-up
///   response) and `balanced` while all are in away-cooldown (battery).
/// - Berry scripts run on ONE serial queue (all cars) so a slow script never
///   blocks sampling, and samples are NOT fed to ANY engine while our own BLE
///   connection to any WiCAN is open (the radio and scan are shared, and a
///   connected WiCAN stops advertising, which would otherwise look like
///   "walked away" and reset the approach).
///
/// Notification buttons carry no payload; the router resolves them (Lock me
/// in = most recent unlock, Unlock = pending tap-to-confirm car, Panic =
/// strongest recently seen car). See [MultiVehicleProximityRouter].
class ProximityBleTaskHandler extends TaskHandler {
  static const int kSampleIntervalMs = 2000;
  static const Duration _scanRestartMinGap = Duration(seconds: 8);
  static const Duration _scanHygieneRestart = Duration(minutes: 10);
  static const Duration _postScriptSettle = Duration(milliseconds: 1500);

  final MultiVehicleProximityRouter _router = MultiVehicleProximityRouter();
  final WalkUpExplainer _explainer = WalkUpExplainer();
  final HeldLinkTracker _heldLinks = HeldLinkTracker();

  // One at a time: entries written together must not overwrite each other.
  Future<void> _activityChain = Future<void>.value();

  /// Adds [entry] to [vehicleId]'s history. A courtesy like the battery
  /// warning: it never throws and nothing in the unlock path waits for it.
  Future<void> _record(String vehicleId, ActivityEntry? entry) {
    if (entry == null) return _activityChain;
    return _activityChain = _activityChain.then((_) async {
      try {
        final raw = await FlutterForegroundTask.getData<String>(key: kStoreActivity);
        await FlutterForegroundTask.saveData(
            key: kStoreActivity, value: appendBufferedActivity(raw, vehicleId, entry));
      } catch (_) {}
    });
  }

  void _recordNotSent(String vehicleId, String script, String why, ActivityOrigin origin) => unawaited(_record(
      vehicleId, activityNotSent(script: script, why: why, origin: origin, at: DateTime.now())));

  static ActivityOrigin _originOf({required bool isRelock, required bool pressed}) => isRelock
      ? ActivityOrigin.relock
      : pressed
          ? ActivityOrigin.button
          : ActivityOrigin.walkUp;

  StreamSubscription<List<ScanResult>>? _scanSub;
  AndroidScanMode? _activeScanMode;
  DateTime? _lastScanStart;

  Future<void> _scriptChain = Future.value();
  int _scriptsInFlight = 0;
  DateTime? _scriptSettleUntil;

  bool _bluetoothWasOff = false;
  bool _tickBusy = false;

  /// Longest any one Bluetooth question may take. Without a limit, a call that
  /// never answers would stop sampling for good.
  static const Duration _radioTimeout = Duration(seconds: 5);

  GuardHealthRecorder _health = GuardHealthRecorder();

  Future<void> _loadHealth() async {
    try {
      final raw = await FlutterForegroundTask.getData<String>(key: kStoreGuardHealth);
      final stopped = await FlutterForegroundTask.getData<String>(key: kStoreGuardStoppedAt);
      await FlutterForegroundTask.removeData(key: kStoreGuardStoppedAt);
      _health = GuardHealthRecorder(log: GuardHealthLog.fromJson(_decodeOrNull(raw)))
        ..onStart(stoppedAt: stopped == null ? null : DateTime.tryParse(stopped));
    } catch (_) {
      _health = GuardHealthRecorder()..onStart();
    }
    await _saveHealth();
  }

  /// Set only while no car is watched ([trialMayRun]).
  GuardTrial? _trial;

  Future<void> _loadTrial() async {
    try {
      final raw = await FlutterForegroundTask.getData<String>(key: kStoreGuardTrial);
      final log = await FlutterForegroundTask.getData<String>(key: kStoreGuardTrialLog);
      _setTrial(raw, TrialLog.fromJson(_decodeOrNull(log)));
    } catch (_) {}
  }

  void _setTrial(String? raw, [TrialLog log = const TrialLog()]) {
    final config = TrialConfig.tryParse(raw);
    _trial = trialMayRun(anyCarWatched: !_router.isEmpty, config: config)
        ? GuardTrial(config: config!, log: log)
        : null;
    _activeScanMode = null; // the scan filter changed
    unawaited(_publishNotification());
  }

  Future<void> _saveTrial() async {
    final trial = _trial;
    if (trial == null) return;
    try {
      await FlutterForegroundTask.saveData(key: kStoreGuardTrialLog, value: jsonEncode(trial.log.toJson()));
    } catch (_) {}
  }

  Future<void> _tickTrial(GuardTrial trial) async {
    await _ensureScanning();
    final devices = await _connectedDevices();
    if (devices == null) _health.onLinkQueryFailed();
    final standIn = trial.config.standInAddress?.toUpperCase();
    final event = trial.tick(
      samplingPaused: devices == null || devices.any((d) => d.address.toUpperCase() == standIn),
    );
    if (event == null) return;
    await _saveTrial();
    await _publishNotification();
  }

  /// A courtesy like the activity history: it can never stop the guard.
  Future<void> _saveHealth() async {
    if (!_health.needsSave) return;
    _health.markSaved();
    await _saveTrial();
    try {
      await FlutterForegroundTask.saveData(key: kStoreGuardHealth, value: jsonEncode(_health.log.toJson()));
    } catch (_) {}
  }

  @override
  Future<void> onStart(DateTime timestamp, TaskStarter starter) async {
    WidgetsFlutterBinding.ensureInitialized();
    await _loadHealth();
    await _loadConfigFromStore();
    await _loadTrial();
    _scanSub = FlutterBluePlus.onScanResults.listen(_onScanResults);
  }

  Future<void> _loadConfigFromStore() async {
    final vehiclesJson = await FlutterForegroundTask.getData<String>(key: kStoreVehiclesJson);
    final legacy = vehiclesJson == null || vehiclesJson.isEmpty
        ? await FlutterForegroundTask.getData<String>(key: kStoreLegacyVehicleJson)
        : null;
    _router.sync(parseStoredVehicles(
      vehiclesJson: vehiclesJson,
      legacyVehicleJson: legacy,
    ));
  }

  @override
  void onReceiveData(Object data) {
    if (data is! Map) return;
    final type = data['type'];
    if (type == 'config_update') {
      final raw = data['vehicles'] ?? (data['vehicle'] != null ? [data['vehicle']] : null);
      if (raw is List) {
        _router.sync(raw
            .whereType<Map>()
            .map((m) => VehicleProfile.fromJson(Map<String, dynamic>.from(m)))
            .toList());
        if (!_router.isEmpty && _trial != null) {
          _trial = null;
          _activeScanMode = null; // back to the WiCAN filter
        }
        unawaited(_publishNotification());
      }
    } else if (type == 'trial_update') {
      final raw = data['trial'];
      _setTrial(raw is String ? raw : null);
    } else if (type == 'force_arm') {
      final id = (data['vehicleId'] as String?) ??
          (_router.count == 1 ? _router.vehicleIds.first : null);
      if (id != null && _router.vehicle(id) != null) {
        _router.forceArm(id);
        _pushStatusToUi(id, 'Armed manually for testing', null);
      }
    } else if (type == 'lock_commanded' && data['locked'] is bool) {
      final id = data['vehicleId'];
      if (id is String) {
        unawaited(_onLockStateCommanded(id, locked: data['locked'] as bool));
      }
    }
  }

  /// Keeps walk-away relock and the notification buttons in step with the
  /// last lock / unlock that actually reached [vehicleId].
  Future<void> _onLockStateCommanded(String vehicleId, {required bool locked}) async {
    _router.onLockCommanded(vehicleId, locked: locked);
    await _publishNotification();
  }

  /// Publishes the foreground notification:
  /// 1. a car was unlocked → "CAR unlocked" with Lock me in / Panic
  ///    (for the most recent unlock; the buttons act on THAT car),
  /// 2. a tap-to-confirm request is pending → "At CAR — Tap Unlock",
  /// 3. otherwise the multi-car summary ("Watching 2 cars").
  Future<void> _publishNotification() async {
    final trial = _trial;
    if (trial != null) {
      final last = trial.log.events.lastOrNull;
      final at = last?.at.toLocal();
      final hhmm = at == null
          ? ''
          : '${at.hour.toString().padLeft(2, '0')}:${at.minute.toString().padLeft(2, '0')}';
      await FlutterForegroundTask.updateService(
        notificationTitle: kTrialTitle,
        notificationText: last?.kind == TrialEventKind.wouldUnlock
            ? 'Would have unlocked at $hhmm. $kTrialText'
            : kTrialText,
        notificationButtons: const [],
      );
      return;
    }
    final unlockedId = _router.lockMeInTargetId;
    final unlocked = unlockedId == null ? null : _router.vehicle(unlockedId);
    if (unlocked != null && unlocked.proximity.lockMeInPrompt) {
      final cfg = unlocked.proximity;
      await FlutterForegroundTask.updateService(
        notificationTitle: '${unlocked.displayName} unlocked',
        notificationText: cfg.walkAwayRelock
            ? 'Tap "Lock me in" once seated. Relocks if you walk away.'
            : 'Tap "Lock me in" once seated.',
        notificationButtons: _kButtonsUnlocked,
      );
      return;
    }
    final tapId = _router.pendingTapConfirmId;
    final tapCar = tapId == null ? null : _router.vehicle(tapId);
    if (tapCar != null) {
      await FlutterForegroundTask.updateService(
        notificationTitle: 'At ${tapCar.displayName} — Tap Unlock',
        notificationText: 'Tap "Unlock" below to unlock doors safely',
        notificationButtons: _kButtonsLocked,
      );
      return;
    }
    await FlutterForegroundTask.updateService(
      notificationTitle: _router.summaryTitle,
      notificationText: _router.summaryText,
      notificationButtons: _kButtonsLocked,
    );
  }

  @override
  void onNotificationButtonPressed(String id) {
    final kind = notificationButtonKindFor(id);
    if (kind == null) return;
    if (_trial != null) {
      // Only a Quick Settings tile can still get here.
      unawaited(FlutterForegroundTask.updateService(
        notificationTitle: 'Nothing was sent',
        notificationText: 'A walk-up trial is running and no car is being watched.',
        notificationButtons: const [],
      ));
      return;
    }
    if (kind == NotificationButtonKind.unlock) {
      unawaited(_unlockIfPhoneUnlocked());
      return;
    }
    _runButton(kind);
  }

  Future<void> _unlockIfPhoneUnlocked() async {
    final locked = await WicanDeviceLock.isDeviceLocked();
    if (!mayRunButtonPress(NotificationButtonKind.unlock, deviceLocked: locked)) {
      // Nothing sent; a pending tap-to-confirm request stays open, so the
      // same button works once the phone is unlocked.
      await FlutterForegroundTask.updateService(
        notificationTitle: 'Unlock your phone first',
        notificationText: locked == null
            ? 'Could not check the phone lock. Open the app to unlock the car.'
            : 'Then tap Unlock again. The car was not unlocked.',
        notificationButtons: _kButtonsLocked,
      );
      _pushStatusToUi(null, 'Unlock refused: phone is locked', null);
      final id = _router.resolveButtonTarget(NotificationButtonKind.unlock);
      if (id != null) {
        _recordNotSent(id, 'veh_unlock', 'The phone was locked. Unlock the phone first.', ActivityOrigin.button);
      }
      return;
    }
    _runButton(NotificationButtonKind.unlock);
  }

  void _runButton(NotificationButtonKind kind) {
    final targetId = _router.resolveButtonTarget(kind);
    final v = targetId == null ? null : _router.vehicle(targetId);
    if (v == null || v.bleDeviceId == null) return;

    switch (kind) {
      case NotificationButtonKind.panic:
        _enqueueScript(v, 'veh_panic', checkVoltage: false, pressed: true);
        break;
      case NotificationButtonKind.lockMeIn:
        _enqueueScript(v, 'veh_lock', checkVoltage: false, pressed: true);
        break;
      case NotificationButtonKind.unlock:
        _router.onManualUnlockPressed(v.id);
        _enqueueScript(v, v.proximity.unlockScriptName, checkVoltage: false, pressed: true);
        break;
    }
  }

  void _onScanResults(List<ScanResult> results) {
    final trial = _trial;
    if (trial != null) {
      for (final r in results) {
        trial.onAdvert(r.device.remoteId.str, r.rssi, r.timeStamp);
      }
      return;
    }
    if (_router.isEmpty) return;
    _router.onAdverts(results.map((r) => AdvertSample(
          address: r.device.remoteId.str,
          advName: r.advertisementData.advName,
          rssi: r.rssi,
          timestamp: r.timeStamp,
        )));
  }

  @override
  void onRepeatEvent(DateTime timestamp) {
    if (_tickBusy) return;
    _tickBusy = true;
    unawaited(_tick().whenComplete(() {
      _tickBusy = false;
      unawaited(_saveHealth());
    }));
  }

  /// Throws when the phone will not say (e.g. permission taken away).
  Future<bool> _bluetoothOn() async {
    try {
      final state = await FlutterBluePlus.adapterState.first.timeout(_radioTimeout);
      final on = state == BluetoothAdapterState.on;
      _health.onTick(bluetoothOn: on);
      return on;
    } catch (_) {
      _health.onTick(bluetoothOn: true);
      _health.onScanFailed();
      rethrow;
    }
  }

  Future<void> _tick() async {
    try {
      final bluetoothOn = await _bluetoothOn();
      if (_router.isEmpty && _trial == null) {
        await _stopScanIfRunning();
        return;
      }
      if (!bluetoothOn) {
        if (!_bluetoothWasOff) {
          _bluetoothWasOff = true;
          _activeScanMode = null;
          _pushStatusToUi(null, 'Bluetooth is OFF', null);
          for (final id in _router.vehicleIds) {
            unawaited(_record(
              id,
              ActivityEntry(
                at: DateTime.now(),
                kind: ActivityKind.info,
                title: 'Phone Bluetooth is off',
                detail: 'Walk-up unlock and relock cannot work until it is back on.',
              ),
            ));
          }
        }
        return;
      }
      _bluetoothWasOff = false;

      final trial = _trial;
      if (trial != null) return await _tickTrial(trial);

      await _ensureScanning();

      // While our own GATT link is open (or just closed) WiCAN is not
      // advertising: the router drops the window instead of treating it as
      // "away" (for every car: the radio and scan are shared).
      final settle = _scriptSettleUntil;
      final ownLinkOpen =
          _scriptsInFlight > 0 || (settle != null && DateTime.now().isBefore(settle));
      // The app (Drive, Sensors, Connect) may hold a link too. Ask Android
      // itself, so an app that crashed cannot leave the guard stuck.
      final held = _heldLinks.update(connectedIds: await _connectedCars(), ownLinkOpen: ownLinkOpen);
      if (held.queryFailed) _health.onLinkQueryFailed();
      held.atCar.forEach(_router.markAtCar);

      final result = _router.tick(linkOpen: held.linkOpen);
      if (result.suppressed) return;

      var needsNotification = false;
      for (final u in result.updates) {
        _pushStatusToUi(u.vehicleId, u.evaluation.reason, u.rssi);
        if (u.stateChanged) needsNotification = true;
        if (u.rssi != null) _health.onCarSeen();
        final car = _router.vehicle(u.vehicleId);
        if (car != null) {
          unawaited(_record(car.id, _explainer.onUpdate(car, u.evaluation, u.rssi, DateTime.now())));
        }
      }

      for (final action in result.actions) {
        final vehicle = _router.vehicle(action.vehicleId);
        if (vehicle == null) continue;
        switch (action.kind) {
          case RouterActionKind.relock:
            _pushStatusToUi(
                vehicle.id, 'Walked away from unlocked car — locking', action.rssi);
            await FlutterForegroundTask.updateService(
              notificationTitle: 'Auto-Key • ${vehicle.displayName}',
              notificationText: 'You walked away — locking doors',
            );
            needsNotification = false;
            _enqueueScript(vehicle, 'veh_lock', checkVoltage: false, isRelock: true);
            break;
          case RouterActionKind.welcomeLights:
            _enqueueScript(
              vehicle,
              vehicle.proximity.welcomeLightsScriptName,
              checkVoltage: vehicle.proximity.enableVoltageInterlock,
            );
            break;
          case RouterActionKind.unlock:
            _enqueueScript(
              vehicle,
              vehicle.proximity.unlockScriptName,
              checkVoltage: vehicle.proximity.enableVoltageInterlock,
              // The advert may have matched by name only: prove the doorstep
              // on the car's own encrypted link before unlocking.
              confirmLinkProximity: true,
            );
            break;
          case RouterActionKind.requestTapConfirm:
            needsNotification = true;
            unawaited(_record(
              vehicle.id,
              ActivityEntry(
                at: DateTime.now(),
                kind: ActivityKind.info,
                title: 'Asked you to tap Unlock',
                detail: 'You were at the door. Tap-to-confirm is on, so nothing was sent until you tap.',
              ),
            ));
            break;
        }
      }

      if (needsNotification) await _publishNotification();
    } catch (e) {
      _pushStatusToUi(null, 'Scan error: $e', null);
    }
  }

  /// Watched cars that are connected to this phone, or null if unknown.
  Future<Set<String>?> _connectedCars() async {
    final devices = await _connectedDevices();
    return devices == null ? null : _router.connectedVehicleIds(devices);
  }

  /// Everything connected to this phone by any app, or null if unknown.
  Future<List<ConnectedDevice>?> _connectedDevices() async {
    try {
      final devices = await FlutterBluePlus.systemDevices([WicanBleUuids.service]).timeout(_radioTimeout);
      return [for (final d in devices) (address: d.remoteId.str, name: d.platformName)];
    } catch (_) {
      return null;
    }
  }

  AndroidScanMode _scanMode() => _router.anyArmedOrApproaching || (_trial?.armedOrApproaching ?? false)
      ? AndroidScanMode.lowLatency
      : AndroidScanMode.balanced;

  Future<void> _ensureScanning() async {
    final wanted = _scanMode();
    final now = DateTime.now();
    final last = _lastScanStart;

    final needsStart = !FlutterBluePlus.isScanningNow || _activeScanMode == null;
    final needsModeChange = _activeScanMode != null && _activeScanMode!.value != wanted.value;
    final needsHygiene = last != null &&
        now.difference(last) >= _scanHygieneRestart &&
        !_router.anyApproaching;

    if (!needsStart && !needsModeChange && !needsHygiene) return;

    // Never exceed Android's 5-starts-per-30s budget (startScan also
    // stops any running scan, so every call counts).
    if (last != null && now.difference(last) < _scanRestartMinGap) return;

    _lastScanStart = now;
    _activeScanMode = wanted;
    try {
      final standIn = _trial?.config.standInAddress;
      await FlutterBluePlus.startScan(
        withServices: [if (standIn == null) WicanBleUuids.service],
        withRemoteIds: [?standIn],
        continuousUpdates: true,
        androidScanMode: wanted,
      ).timeout(_radioTimeout);
    } catch (_) {
      _activeScanMode = null; // not running: try again after the restart gap
      _health.onScanFailed();
      rethrow;
    }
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
    bool pressed = false,
    bool confirmLinkProximity = false,
  }) {
    if (!vehicle.proximity.guardMayRun(scriptName)) {
      // A placeholder / unsupported script does nothing: don't open a link
      // (it would take WiCAN off Wi-Fi) or report it as sent.
      final n = guardSkipNotice(vehicle, scriptName, isRelock: isRelock, pressed: pressed);
      _pushStatusToUi(vehicle.id, n.status, null);
      _recordNotSent(
        vehicle.id,
        scriptName,
        vehicle.proximity.guardScripts == null
            ? 'Open the app once so the guard gets this car\'s settings.'
            : 'Not available on this car yet.',
        _originOf(isRelock: isRelock, pressed: pressed),
      );
      if (n.notify) {
        unawaited(FlutterForegroundTask.updateService(
          notificationTitle: n.title,
          notificationText: n.text,
          notificationButtons: isRelock ? _kButtonsUnlocked : null,
        ));
      }
      return;
    }
    _scriptsInFlight += 1;
    _scriptChain = _scriptChain.then((_) async {
      try {
        await _executeScriptImmediate(
          vehicle,
          scriptName,
          checkVoltage: checkVoltage,
          isRelock: isRelock,
          pressed: pressed,
          confirmLinkProximity: confirmLinkProximity,
        );
      } finally {
        _scriptsInFlight -= 1;
        _scriptSettleUntil = DateTime.now().add(_postScriptSettle);
      }
    });
  }

  /// Posts the low-12 V notification for [vehicle] when its log (stored +
  /// buffered, including the reading just taken) calls for one.
  Future<void> _batteryWarnChain = Future<void>.value();

  // One at a time: two cars' checks must not overwrite each other's memo.
  Future<void> _warnIfBatteryLow(VehicleProfile vehicle) =>
      _batteryWarnChain = _batteryWarnChain.then((_) => _checkBatteryAndWarn(vehicle));

  Future<void> _checkBatteryAndWarn(VehicleProfile vehicle) async {
    try {
      final now = DateTime.now();
      final stored = await StorageService().loadBatteryLog(vehicle.id, fresh: true);
      final buffered =
          parseBufferedBatteryReadings(await FlutterForegroundTask.getData<String>(key: kStoreBatteryReadings));
      final log = guardBatteryLog(stored, vehicle.id, buffered, now);
      final report = analyzeBattery(log, now, t: BatteryThresholds(wicanSleep: vehicle.wicanSleepVolts));
      final memos = parseBatteryWarnMemos(await FlutterForegroundTask.getData<String>(key: kStoreBatteryWarned));
      final d = decideBackgroundBatteryWarning(vehicle, report, memos[vehicle.id], now);
      final notice = d.notice;
      if (notice != null) {
        final posted = await WicanAlerts.showBatteryWarning(
            id: batteryNotificationId(vehicle.id), title: notice.title, text: notice.text);
        // Not posted (notifications off): don't remember it, try next walk-up.
        if (posted != true) return;
        _pushStatusToUi(vehicle.id, notice.title, null);
      }
      if (d.memo == null) {
        memos.remove(vehicle.id);
      } else {
        memos[vehicle.id] = d.memo!;
      }
      await FlutterForegroundTask.saveData(key: kStoreBatteryWarned, value: encodeBatteryWarnMemos(memos));
    } catch (_) {
      // A warning is a courtesy: never let it disturb the walk-up guard.
    }
  }

  Future<void> _executeScriptImmediate(
    VehicleProfile vehicle,
    String scriptName, {
    required bool checkVoltage,
    bool isRelock = false,
    // A notification button or Quick Settings tile: the user is looking at
    // the notification for the answer, so a failure must show there too.
    bool pressed = false,
    // Hands-free walk-up unlock: confirm the doorstep on the GATT link first.
    bool confirmLinkProximity = false,
  }) async {
    final client = WicanBleHttpClient();
    final origin = _originOf(isRelock: isRelock, pressed: pressed);
    var reachedCar = false;
    try {
      final device = BluetoothDevice.fromId(vehicle.bleDeviceId!);
      await client.connect(device);

      if (confirmLinkProximity) {
        final readings = <int?>[];
        for (var i = 0; i < kLinkRssiReadings; i++) {
          if (i > 0) await Future.delayed(const Duration(milliseconds: 150));
          try {
            readings.add(await device.readRssi(timeout: 3));
          } catch (_) {
            readings.add(null);
          }
        }
        final check = confirmDoorstepOnLink(readings, vehicle.proximity.unlockRssiDbm);
        _pushStatusToUi(vehicle.id, check.reason, check.averageDbm);
        if (!check.confirmed) {
          await FlutterForegroundTask.updateService(
            notificationTitle: 'Auto-Key • ${vehicle.displayName}',
            notificationText: check.reason,
          );
          _recordNotSent(
            vehicle.id,
            scriptName,
            check.averageDbm == null
                ? 'The signal could not be checked at the car.'
                : 'The car measured you ${approxDistance(check.averageDbm!)} away, not at the door.',
            origin,
          );
          return; // nothing sent; the finally block releases the link
        }
      }

      if (checkVoltage) {
        final vbat = await client.readBatteryVoltage();
        if (vbat != null) {
          // The walk-up moment is the best resting reading there is (parked
          // for hours): keep it for the 12 V drain tracker.
          try {
            final raw = await FlutterForegroundTask.getData<String>(key: kStoreBatteryReadings);
            await FlutterForegroundTask.saveData(
              key: kStoreBatteryReadings,
              value: appendBufferedBatteryReading(raw, vehicle.id, DateTime.now(), vbat),
            );
          } catch (_) {}
          // The app may be closed: warn here if this reading shows a low or
          // draining battery. Not awaited, so the unlock is never delayed.
          unawaited(_warnIfBatteryLow(vehicle));
        }
        if (voltageBlocksRun(vbat, vehicle.proximity.runningVoltageCutoff)) {
          _pushStatusToUi(
            vehicle.id,
            'Blocked $scriptName: engine running (${vbat!.toStringAsFixed(1)} V)',
            null,
          );
          _recordNotSent(vehicle.id, scriptName,
              'The engine was running (${vbat.toStringAsFixed(1)} V).', origin);
          return;
        }
      }

      ScriptRunResult run;
      var latency = Duration.zero;
      try {
        final res = await client.runBerryScript(scriptName);
        latency = res.latency;
        // HTTP 200 also when the script declined (BLOCKED: engine running /
        // moving): the log decides, never the status code alone.
        run = ScriptRunResult.fromResponse(res.statusCode, res.bodyText);
      } on WicanAnswerLostException catch (e) {
        // Sent, answer lost: an unlock may have opened the car, so it is
        // recorded as one below (Lock me in + walk-away relock).
        run = ScriptRunResult.answerLost('${e.cause}');
      }
      reachedCar = true;
      // Written before the event below, so the dashboard finds it at once.
      final recorded =
          _record(vehicle.id, activityForRun(script: scriptName, run: run, origin: origin, at: DateTime.now()));
      final ok = run.done;
      final summary = ok
          ? (isRelock
              ? 'Walk-away lock sent (${latency.inMilliseconds} ms)'
              : 'Auto-ran $scriptName (${latency.inMilliseconds} ms)')
          : run.summary(scriptName);

      final cfg = vehicle.proximity;
      final locked = lockStateAfterRun(
        isLockScript: WalkAwayRelockGuard.isLockScript(scriptName),
        isUnlockScript: WalkAwayRelockGuard.isUnlockScript(scriptName, cfg),
        result: run,
      );
      if (locked == true) {
        await _onLockStateCommanded(vehicle.id, locked: true);
        await FlutterForegroundTask.updateService(
          notificationTitle: '${vehicle.displayName} locked',
          notificationText: summary,
        );
      } else if (locked == false) {
        await _onLockStateCommanded(vehicle.id, locked: false);
        if (!ok) {
          await FlutterForegroundTask.updateService(
            notificationTitle: 'Auto-Key • ${vehicle.displayName}',
            notificationText: summary,
            notificationButtons: _kButtonsUnlocked,
          );
        }
      } else if (isRelock) {
        await FlutterForegroundTask.updateService(
          notificationTitle: '${vehicle.displayName} may still be UNLOCKED',
          notificationText: 'Walk-away lock failed ($summary). Lock it from the app.',
          notificationButtons: _kButtonsUnlocked,
        );
      } else {
        await FlutterForegroundTask.updateService(
          notificationTitle: 'Auto-Key • ${vehicle.displayName}',
          notificationText: summary,
        );
      }
      await recorded;
      FlutterForegroundTask.sendDataToMain({
        'type': 'script_triggered',
        'vehicleId': vehicle.id,
        'vehicleName': vehicle.displayName,
        'script': scriptName,
        'ok': ok,
        'summary': summary,
        // What was recorded, mirrored by the dashboard: never re-derived there.
        'lockState': locked == null ? null : (locked ? 'locked' : 'unlocked'),
      });
    } catch (e) {
      _pushStatusToUi(vehicle.id, 'Trigger $scriptName failed: $e', null);
      if (!reachedCar) _recordNotSent(vehicle.id, scriptName, kCouldNotReachCar, origin);
      if (isRelock && !reachedCar) {
        // Out of reach already: say so loudly instead of failing silently.
        // (The car stays in the router's "unlocked" list, so the Lock me in
        // button still targets it; relock stays one-shot per unlock.)
        await FlutterForegroundTask.updateService(
          notificationTitle: '${vehicle.displayName} may still be UNLOCKED',
          notificationText: 'Walk-away lock could not reach the car. Lock it when back in range.',
          notificationButtons: _kButtonsUnlocked,
        );
      } else if (pressed && !reachedCar) {
        await FlutterForegroundTask.updateService(
          notificationTitle: 'Could not reach ${vehicle.displayName}',
          notificationText: '$scriptName was not sent. Move closer and try again.',
        );
      }
    } finally {
      await Future.delayed(const Duration(milliseconds: 250));
      await client.disconnect();
    }
  }

  void _pushStatusToUi(String? vehicleId, String message, int? rssi) {
    FlutterForegroundTask.sendDataToMain({
      'type': 'proximity_status',
      'vehicleId': ?vehicleId,
      'state': (vehicleId == null ? null : _router.stateOf(vehicleId))?.name ?? 'disarmed',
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
