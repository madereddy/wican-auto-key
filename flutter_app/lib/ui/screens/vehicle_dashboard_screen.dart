import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';
import 'package:app_links/app_links.dart';
import 'package:flutter_foreground_task/flutter_foreground_task.dart';
import 'package:permission_handler/permission_handler.dart';

import '../../models/drive_settings.dart';
import '../../models/pack_identity.dart';
import '../../models/telemetry_models.dart';
import '../../models/vehicle_capabilities.dart';
import '../../models/vehicle_profile.dart';
import '../../protocol/wican_ble_http.dart';
import '../../protocol/wican_connect_error.dart';
import '../../services/app_backup.dart';
import '../../services/accel_timer.dart';
import '../../services/activity_log.dart';
import '../../services/alert_notifier.dart';
import '../../services/bringup/bringup_plan.dart';
import '../../services/capability_enforcement.dart';
import '../../services/capability_service.dart';
import '../../services/battery_drain_tracker.dart';
import '../../services/ble_wican_link.dart';
import '../../services/engine_mode_detector.dart';
import '../../services/multi_vehicle_proximity_router.dart';
import '../../services/proximity_coordinator.dart';
import '../../services/proximity_foreground_service.dart';
import '../../services/practice/practice_session.dart' show kPracticePack;
import '../../services/ready_check.dart';
import '../../services/screen_wakelock_service.dart';
import '../../services/script_run_result.dart';
import '../../services/signal_distance.dart';
import '../../services/trouble_codes.dart';
import '../../services/script_installer.dart';
import '../../services/vehicle_command_runner.dart';
import '../../services/ble_security_check.dart';
import '../../services/storage_service.dart';
import '../../services/vehicle_share_codec.dart';
import '../../services/telemetry_service.dart';
import '../sheets/activity_sheet.dart';
import '../sheets/backup_sheet.dart';
import '../sheets/battery_health_sheet.dart';
import '../widgets/app_logo.dart';
import '../sheets/berry_scripts_sheet.dart';
import '../sheets/bluetooth_pairing_sheet.dart';
import '../sheets/diagnostics_sheet.dart';
import '../sheets/drive_settings_sheet.dart';
import '../sheets/health_scan_sheet.dart';
import '../sheets/quick_controls_sheet.dart';
import '../sheets/install_scripts_sheet.dart';
import '../sheets/ready_check_sheet.dart';
import '../sheets/safety_proximity_sheet.dart';
import '../sheets/vehicle_share_sheet.dart';
import '../sheets/vehicle_switcher_sheet.dart';
import '../tabs/drive_cockpit_tab.dart';
import 'bringup_wizard_screen.dart';
import 'practice_screen.dart';
import '../tabs/sensors_matrix_tab.dart';
import '../sheets/walk_up_health_plugin_source.dart';
import '../sheets/walk_up_health_sheet.dart';
import '../theme/app_theme.dart';
import '../widgets/ambient_backdrop.dart';
import '../widgets/car3d/car_model.dart';
import '../widgets/car3d/car_showroom.dart';
import '../widgets/home_controls.dart';
import '../widgets/lock_me_in_card.dart';
import '../widgets/vehicle_silhouette.dart';

enum _ActiveView {
  home,
  driveCockpit,
  sensorsMatrix,
}

class VehicleDashboardScreen extends StatefulWidget {
  const VehicleDashboardScreen({super.key});

  @override
  State<VehicleDashboardScreen> createState() => _VehicleDashboardScreenState();
}

class _VehicleDashboardScreenState extends State<VehicleDashboardScreen> {
  final StorageService _storage = StorageService();
  late final WicanBleHttpClient _client;
  late final VehicleCommandRunner _runner;
  late final ScriptInstaller _installer;
  late final ProximityCoordinator _coordinator;
  late final TelemetryService _telemetry;
  final ScreenWakelockService _wakelock = ScreenWakelockService();
  final ThermalAlertNotifier _alertNotifier = ThermalAlertNotifier();
  final AccelTimer _accelTimer = AccelTimer();
  final EngineModeDetector _engineDetector = EngineModeDetector();
  final PageController _vehiclePageController = PageController();

  List<VehicleProfile> _vehicles = VehicleProfile.defaults();
  // Bundled pack manifests. Until loaded (or if loading fails) every vehicle is
  // telemetry-only, which fails closed.
  CapabilityCatalog _catalog = const CapabilityCatalog.empty();
  int _selectedIndex = 0;
  _ActiveView _activeView = _ActiveView.home;
  bool _autoDisconnect = true;
  DriveSettings _settings = const DriveSettings();

  final List<String> _logs = [];
  List<String> _installedScripts = [];

  StreamSubscription<List<ScanResult>>? _scanSub;
  StreamSubscription<TelemetrySnapshot>? _telemetrySub;

  TelemetrySnapshot? _snapshot;
  AccelRunSnapshot _accelRun = const AccelRunSnapshot(
    state: AccelTimerState.waitingForStop,
    elapsed: Duration.zero,
    currentSpeedKmh: 0.0,
  );

  bool _busy = false;
  bool _flashLights = false;
  String? _runningActionId;
  String? _statusToast;
  bool _statusToastOk = true;
  String? _proximityBanner;

  /// What each car's WiCAN itself reports about its Bluetooth security, read
  /// on every connect (never the passkey). A weakness keeps the security
  /// banner up whatever the checklist says.
  final Map<String, BleSecurityReport> _bleSecurity = {};
  String? _lastDiagJson;
  Timer? _toastTimer;

  /// Last lock state this app *commanded* (null = no lock/unlock sent yet).
  /// The WiCAN has no door-state feedback, so this is not a sensor reading.
  bool? _lockedState;
  DateTime? _lockChangedAt;

  /// "Lock me in" stays on the home screen this long after an unlock.
  static const Duration _lockMeInVisibleFor = Duration(minutes: 10);
  bool _lockMeInDismissed = false;
  Timer? _lockMeInTimer;

  /// 12 V readings per vehicle id (battery_drain_tracker.dart).
  final Map<String, BatteryLog> _batteryLogs = {};

  /// What happened with each car, and its trouble-code scans, per vehicle id.
  final Map<String, ActivityLog> _activity = {};
  final Map<String, HealthScanLog> _health = {};
  AppLifecycleListener? _lifecycle;

  bool get _metric => _settings.units == UnitSystem.metric;

  VehicleProfile get _vehicle => _vehicles[_selectedIndex];

  BatteryReport get _battery => analyzeBattery(
      _batteryLogs[_vehicle.id] ?? const BatteryLog(), DateTime.now(),
      t: _batteryThresholdsFor(_vehicle.id));

  /// Battery thresholds with this car's own WiCAN sleep voltage.
  BatteryThresholds _batteryThresholdsFor(String vehicleId) {
    final v = _vehicleById(vehicleId);
    return BatteryThresholds(wicanSleep: v?.wicanSleepVolts ?? VehicleProfile.defaultWicanSleepVolts);
  }

  VehicleProfile? _vehicleById(String id) => _vehicles.where((v) => v.id == id).firstOrNull;

  VehicleCapabilities get _caps => _catalog.forPack(_vehicle.berryPack);

  /// The profile handed to the proximity coordinator: walk-up forced off unless
  /// the pack manifest + identity check + driveway-test confirmation allow it.
  VehicleProfile _effective(VehicleProfile v) => effectiveProximityProfile(
        v,
        _catalog.forPack(v.berryPack),
        v.packIdentity,
      );

  bool get _isCurrentVehicleConnected => _runner.connectedToVehicle;

  @override
  void initState() {
    super.initState();
    _client = WicanBleHttpClient(onLog: _appendLog);
    final link = BleWicanLink(_client);
    _runner = VehicleCommandRunner(link: link, host: _commandHost());
    _installer = ScriptInstaller(runner: _runner, files: link, beforeFirstWrite: _distrustScripts);
    _coordinator = ProximityCoordinator();
    _coordinator.listenEvents(_onProximityEvent);
    _telemetry = TelemetryService(client: _client, onLog: _appendLog);

    _telemetrySub = _telemetry.stream.listen(_onTelemetrySnapshot);

    _scanSub = FlutterBluePlus.scanResults.listen((results) {
      if (!mounted) return;
      final sorted = List<ScanResult>.from(results)
        ..sort((a, b) => b.rssi.compareTo(a.rssi));
      setState(() {
        for (final r in sorted) {
          if (_vehicle.bleDeviceId != null &&
              r.device.remoteId.str.toUpperCase() ==
                  _vehicle.bleDeviceId!.toUpperCase()) {
            _vehicle.lastRssi = r.rssi;
          }
        }
      });
    });

    // Walk-ups happen with the app closed: collect them when it comes back.
    _lifecycle = AppLifecycleListener(onResume: () {
      unawaited(_takeBackgroundActivity());
      unawaited(_takeBackgroundBatteryReadings());
    });

    _bootstrapState();
    _listenForShareLinks();
  }

  StreamSubscription<Uri>? _linkSub;

  /// `wicanautokey://import?p=…` deep links open the import preview — never auto-import.
  Future<void> _listenForShareLinks() async {
    try {
      final links = AppLinks();
      _linkSub = links.uriLinkStream.listen(_onShareLink, onError: (_) {});
      final initial = await links.getInitialLink();
      if (initial != null) _onShareLink(initial);
    } catch (_) {
      // Platform without deep-link support (tests/desktop): ignore.
    }
  }

  void _onShareLink(Uri uri) {
    if (!mounted || uri.scheme != VehicleShareCodec.linkScheme) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      showImportSetupDialog(
        context: context,
        existingIds: _vehicles.map((e) => e.id).toSet(),
        initialText: uri.toString(),
        onImport: _addImportedVehicle,
      );
    });
  }

  Future<void> _addImportedVehicle(VehicleProfile v) async {
    if (_refuseWhileBusy()) return;
    setState(() => _vehicles.add(v));
    await _storage.saveVehicles(_vehicles);
    await _switchVehicle(_vehicles.length - 1);
    await _syncProximity();
    _promptPairAfterImport(v);
  }

  void _promptPairAfterImport(VehicleProfile v) {
    if (!mounted) return;
    _setToast('Imported ${v.displayName}. Pair its WiCAN next.', ok: true);
    _openBluetoothSheet();
  }

  Future<void> _showStorageProblem(String title, String text) => showDialog<void>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(title),
          content: Text(text),
          actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('OK'))],
        ),
      );

  Future<void> _bootstrapState() async {
    // One unreadable item must not leave the app on starter cars.
    Future<T> read<T>(Future<T> Function() load, T fallback) async {
      try {
        return await load();
      } catch (e) {
        _appendLog('Could not read saved data: $e');
        return fallback;
      }
    }

    final stored = await _storage.loadVehiclesChecked();
    final loaded = stored.vehicles;
    final idx = await read(() => _storage.loadSelectedIndex(loaded.length), 0);
    final autoDisc = await read(_storage.loadAutoDisconnect, true);
    final settings = await read(_storage.loadDriveSettings, _settings);
    final catalog = await CapabilityCatalog.load();
    final logs = {for (final v in loaded) v.id: await read(() => _storage.loadBatteryLog(v.id), const BatteryLog())};
    final activity = {for (final v in loaded) v.id: await read(() => _storage.loadActivity(v.id), const ActivityLog())};
    final health = {for (final v in loaded) v.id: await read(() => _storage.loadHealthScans(v.id), const HealthScanLog())};
    if (!mounted) return;
    setState(() {
      _batteryLogs.addAll(logs);
      _activity.addAll(activity);
      _health.addAll(health);
      _catalog = catalog;
      _vehicles = loaded;
      _selectedIndex = idx;
      _autoDisconnect = autoDisc;
      _settings = settings;
    });
    if (_vehiclePageController.hasClients && idx != 0) {
      _vehiclePageController.jumpToPage(idx);
    }
    if (stored.storageFailed) {
      unawaited(_showStorageProblem('Saved cars could not be opened',
          'Changes will not be saved. Close the app and open it again.'));
    } else if (stored.damaged > 0) {
      unawaited(_showStorageProblem('Some cars could not be read',
          'The original data is kept on this phone. If a car is missing, restore a backup in Setup → Backup & Restore.'));
    }
    if (_vehicles.any((v) => v.proximity.enabled && v.bleDeviceId != null)) {
      await _syncProximity();
    }
    await _takeBackgroundBatteryReadings();
    await _takeBackgroundActivity();
  }

  /// Logs a 12 V reading for [vehicleId]; warns once when the battery report
  /// for the selected car turns into a warning.
  void _recordVoltage(String vehicleId, double volts, VoltageSource source, {DateTime? at}) {
    if (!mounted) return;
    final now = DateTime.now();
    final before = _batteryLogs[vehicleId] ?? const BatteryLog();
    final after = before.add(VoltageSample(at ?? now, volts, source), now: now);
    if (identical(before, after)) return;
    final t = _batteryThresholdsFor(vehicleId);
    final wasWarn = analyzeBattery(before, now, t: t).warn;
    setState(() => _batteryLogs[vehicleId] = after);
    unawaited(_storage.saveBatteryLog(vehicleId, after));
    final report = analyzeBattery(after, now, t: t);
    if (vehicleId == _vehicle.id && report.warn && !wasWarn) {
      _setToast('12V battery: ${report.headline}', ok: false);
    }
  }

  /// Readings the Android walk-up guard took while the app was closed.
  Future<void> _takeBackgroundBatteryReadings() async {
    if (!Platform.isAndroid) return;
    try {
      final readings = await ProximityServiceController.takeBufferedBatteryReadings();
      for (final r in readings) {
        _recordVoltage(r.vehicleId, r.sample.volts, VoltageSource.walkUp, at: r.sample.at);
      }
    } catch (e) {
      _appendLog('Battery readings from the walk-up guard: $e');
    }
  }

  /// Adds to a car's history. Entries for a car that was removed are dropped.
  void _recordActivity(String vehicleId, ActivityEntry? entry) {
    if (!mounted || entry == null || !_vehicles.any((v) => v.id == vehicleId)) return;
    final before = _activity[vehicleId] ?? const ActivityLog();
    final after = before.add(entry, now: DateTime.now());
    if (identical(before, after)) return;
    setState(() => _activity[vehicleId] = after);
    unawaited(_storage.saveActivity(vehicleId, after));
  }

  /// A command from the app: what went out, or why nothing did.
  void _recordOutcome(String vehicleId, String script, CommandOutcome out, ActivityOrigin origin) {
    final now = DateTime.now();
    final run = out.run;
    if (run != null) {
      _recordActivity(vehicleId, activityForRun(script: script, run: run, origin: origin, at: now));
    } else if (out.status == CommandStatus.error) {
      _recordActivity(vehicleId, activityNotSent(script: script, why: kCouldNotReachCar, origin: origin, at: now));
    } else if (out.status == CommandStatus.notRun) {
      _recordActivity(vehicleId, activityNotSent(script: script, why: out.reason, origin: origin, at: now));
    }
  }

  /// History the Android walk-up guard wrote, possibly while the app was closed.
  Future<void> _takeBackgroundActivity() async {
    if (!Platform.isAndroid) return;
    try {
      for (final a in await ProximityServiceController.takeBufferedActivity()) {
        _recordActivity(a.vehicleId, a.entry);
      }
    } catch (e) {
      _appendLog('Activity from the walk-up guard: $e');
    }
  }

  /// Single entry point to the background walk-up guard: it watches EVERY
  /// paired car, so always hand it the whole list. Each car goes through
  /// [_effective] with its OWN pack capabilities + identity, so a car whose
  /// gate is closed is sent with `enabled: false` (iOS still receives it so
  /// the disable persists) while other cars keep being watched.
  Future<bool> _syncProximity() => _coordinator.syncVehicles(
        _vehicles.map(_effective).toList(),
        selectedVehicleId: _vehicle.id,
      );

  @override
  void dispose() {
    unawaited(_wakelock.setEnabled(false));
    _toastTimer?.cancel();
    _lockMeInTimer?.cancel();
    _lifecycle?.dispose();
    _linkSub?.cancel();
    _telemetrySub?.cancel();
    _telemetry.dispose();
    _coordinator.dispose();
    _scanSub?.cancel();
    _vehiclePageController.dispose();
    _client.disconnect();
    super.dispose();
  }

  void _onTelemetrySnapshot(TelemetrySnapshot snap) {
    if (!mounted) return;

    // 1. Feed 0-60 / 0-100 acceleration timer
    final nextAccel = _accelTimer.onSpeedSample(
      speedKmh: snap.speedKmh ?? 0.0,
      timestamp: snap.timestamp,
      units: _settings.units,
    );

    // 2. Evaluate thermal/electrical alerts and trigger chime/haptics on threshold breach
    final alerts = snap.evaluateAlerts(_settings.units, settings: _settings);
    if (alerts.isNotEmpty) {
      unawaited(_alertNotifier.processAlerts(alerts, _settings));
    }

    // 3. Auto-Switch to Drive Cockpit on Engine Start (only on real live telemetry)
    if (!snap.isSimulated && _settings.autoSwitchToDriveOnStart) {
      final transition = _engineDetector.evaluate(snap);
      if (transition == EngineModeTransition.enterDriveMode &&
          _activeView == _ActiveView.home) {
        _appendLog('Engine start detected — switching to Drive Cockpit.');
        _setActiveView(_ActiveView.driveCockpit);
      } else if (transition == EngineModeTransition.exitDriveMode &&
          _activeView == _ActiveView.driveCockpit) {
        _appendLog('Engine shut off — returning to Tesla Home.');
        _setActiveView(_ActiveView.home);
      }
    }

    setState(() {
      _snapshot = snap;
      _accelRun = nextAccel;
      if (snap.batteryVoltage != null) {
        _vehicle.lastVoltage = snap.batteryVoltage;
      }
    });
    final v = snap.batteryVoltage;
    if (v != null && !snap.isSimulated) _recordVoltage(_vehicle.id, v, VoltageSource.telemetry);
  }

  void _setActiveView(_ActiveView next) {
    setState(() => _activeView = next);
    _syncTelemetryAndWakelock();
  }

  void _syncTelemetryAndWakelock() {
    final inDrive = _activeView == _ActiveView.driveCockpit;
    final inSensors = _activeView == _ActiveView.sensorsMatrix;

    // Screen keep-awake strictly tied to Drive Cockpit visibility
    unawaited(_wakelock.setEnabled(inDrive && _settings.keepScreenAwakeInDrive));

    if (_telemetry.isSimulating) return;

    final shouldPoll = _isCurrentVehicleConnected &&
        !_runner.busy &&
        (inDrive || inSensors || _settings.autoSwitchToDriveOnStart);
    if (shouldPoll) {
      if (!_telemetry.isPolling) {
        _telemetry.startLivePolling(
          interval: (inDrive || inSensors)
              ? const Duration(milliseconds: 1100)
              : const Duration(milliseconds: 2500),
        );
      }
    } else {
      _telemetry.stop();
    }
  }

  void _onProximityEvent(Map<String, dynamic> data) {
    if (!mounted) return;
    final type = data['type'];
    // Background events carry the car they are about; events without an id
    // (e.g. "Bluetooth is OFF") apply to the selected car.
    final vehicleId = data['vehicleId'] as String?;
    final forSelected = vehicleId == null || vehicleId == _vehicle.id;
    final eventIndex =
        vehicleId == null ? -1 : _vehicles.indexWhere((v) => v.id == vehicleId);
    final eventCarName = eventIndex >= 0 ? _vehicles[eventIndex].displayName : null;
    // The guard buffers its history and 12 V readings; collect them while we are here.
    unawaited(_takeBackgroundActivity());
    unawaited(_takeBackgroundBatteryReadings());

    if (type == 'proximity_status') {
      final msg = data['message'] as String?;
      final rssi = data['rssi'] as int?;
      setState(() {
        if (forSelected) _proximityBanner = msg;
        if (rssi != null) {
          if (forSelected) {
            _vehicle.lastRssi = rssi;
          } else if (eventIndex >= 0) {
            _vehicles[eventIndex].lastRssi = rssi;
          }
        }
      });
    } else if (type == 'script_triggered') {
      final summary = (data['summary'] as String?) ?? 'Auto-unlock executed';
      final ok = (data['ok'] as bool?) ?? true;
      final script = data['script'] as String?;
      if (!Platform.isAndroid && script != null) {
        // iOS has no buffer: history gets what happens while the app runs.
        final lock = data['lockState'];
        final now = DateTime.now();
        _recordActivity(
          vehicleId ?? _vehicle.id,
          ok
              ? activityForRun(
                  script: script,
                  run: const ScriptRunResult(ScriptRunKind.done, statusCode: 200),
                  origin: ActivityOrigin.walkUp,
                  at: now)
              : lock == 'unlocked'
                  ? activityForRun(
                      script: script, run: ScriptRunResult.answerLost(''), origin: ActivityOrigin.walkUp, at: now)
                  : activityNotSent(script: script, why: summary, origin: ActivityOrigin.walkUp, at: now),
        );
      }
      if (!forSelected) {
        // Another paired car (not the one on screen) was handled in the
        // background: name it, but leave the selected car's lock state alone.
        final label = eventCarName ?? (data['vehicleName'] as String?) ?? 'Other car';
        _appendLog('BG [$label]: $summary');
        _setToast('$label: $summary', ok: ok);
        return;
      }
      _appendLog('BG: $summary');
      _setToast(summary, ok: ok);
      if (ok) _triggerLightFlash();
      // The background guard (or iOS native bridge) already recorded the lock
      // state from the run's output; only mirror it here.
      final lockState = data['lockState'] as String?;
      if (script != null && (lockState == 'locked' || lockState == 'unlocked')) {
        _recordLockCommand(vehicleId ?? _vehicle.id, lockState == 'locked');
      }
    }
  }

  /// Shows "last command sent", for the car on screen only.
  void _recordLockCommand(String vehicleId, bool locked) {
    if (!mounted || vehicleId != _vehicle.id) return;
    _lockMeInTimer?.cancel();
    setState(() {
      _lockedState = locked;
      _lockChangedAt = DateTime.now();
      _lockMeInDismissed = false;
    });
    if (!locked) {
      _lockMeInTimer = Timer(_lockMeInVisibleFor, () {
        if (mounted) setState(() {});
      });
    }
  }

  bool get _showLockMeIn {
    final at = _lockChangedAt;
    return _lockedState == false &&
        !_lockMeInDismissed &&
        _vehicle.proximity.lockMeInPrompt &&
        _vehicle.bleDeviceId != null &&
        at != null &&
        DateTime.now().difference(at) < _lockMeInVisibleFor;
  }

  void _appendLog(String line) {
    final now = DateTime.now();
    final ts =
        '${now.hour.toString().padLeft(2, '0')}:${now.minute.toString().padLeft(2, '0')}:${now.second.toString().padLeft(2, '0')}';
    if (!mounted) return;
    setState(() {
      _logs.insert(0, '[$ts] $line');
      if (_logs.length > 100) _logs.removeLast();
    });
  }

  void _setToast(String msg, {bool ok = true}) {
    if (!mounted) return;
    setState(() {
      _statusToast = msg;
      _statusToastOk = ok;
    });
    _toastTimer?.cancel();
    _toastTimer = Timer(const Duration(seconds: 4), () {
      if (mounted) setState(() => _statusToast = null);
    });
  }

  void _triggerLightFlash() {
    if (!mounted) return;
    setState(() => _flashLights = true);
    Future.delayed(const Duration(milliseconds: 650), () {
      if (mounted) setState(() => _flashLights = false);
    });
  }

  void _toggleSimulation() {
    setState(() {
      if (_telemetry.isSimulating) {
        _telemetry.stop();
        _snapshot = null;
        _accelTimer.reset();
        _accelRun = _accelTimer.currentSnapshot;
      } else {
        final includeOil = _vehicle.supportsFactoryOilTemp;
        _accelTimer.reset();
        _telemetry.startSimulation(includeOilSensor: includeOil);
      }
    });
  }

  void _updateDriveSettings(DriveSettings next) {
    setState(() => _settings = next);
    unawaited(_storage.saveDriveSettings(next));
    _syncTelemetryAndWakelock();
  }

  Future<bool> _ensurePermissions({bool forForegroundService = false}) async {
    if (Platform.isIOS) {
      // Bluetooth is prompted by CoreBluetooth on first use, and notification
      // permission is requested natively by WicanIosProximityBridge when
      // proximity is enabled (permission_handler's iOS notification support is
      // compiled out unless the Podfile sets PERMISSION_NOTIFICATIONS=1).
      return true;
    }
    if (!Platform.isAndroid) return true;
    final requested = <Permission>[
      Permission.bluetoothScan,
      Permission.bluetoothConnect,
      Permission.locationWhenInUse,
      if (forForegroundService) Permission.notification,
    ];
    final statuses = await requested.request();

    final bleOk = ((statuses[Permission.bluetoothScan]?.isGranted ?? false) &&
            (statuses[Permission.bluetoothConnect]?.isGranted ?? false)) ||
        (statuses[Permission.locationWhenInUse]?.isGranted ?? false);

    if (!bleOk) {
      _setToast('Enable Nearby Devices permission in Android Settings', ok: false);
      return false;
    }
    return true;
  }

  Future<void> _startScan() async {
    if (!await _ensurePermissions()) return;
    final state = await FlutterBluePlus.adapterState.first;
    if (state != BluetoothAdapterState.on) {
      try {
        await FlutterBluePlus.turnOn();
      } catch (_) {
        _setToast('Turn on Bluetooth to scan', ok: false);
        return;
      }
    }
    _appendLog('Scanning FFF0 for ${_vehicle.displayName}...');
    await FlutterBluePlus.startScan(
      withServices: [WicanBleUuids.service],
      timeout: const Duration(seconds: 8),
    );
  }

  Future<void> _connectCurrentVehicle() async {
    if (_busy) return;
    if (_vehicle.bleDeviceId == null) {
      _openBluetoothSheet();
      return;
    }
    if (!await _ensurePermissions()) return;
    setState(() => _busy = true);
    try {
      final device = BluetoothDevice.fromId(_vehicle.bleDeviceId!);
      await _connectAndBind(device, assignToCurrent: false);
    } catch (e) {
      _appendLog('Direct connect failed ($e) — opening scanner...');
      if (mounted) {
        setState(() => _busy = false);
        _openBluetoothSheet();
      }
      return;
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _connectAndBind(
    BluetoothDevice device, {
    required bool assignToCurrent,
    int? rssi,
  }) async {
    await FlutterBluePlus.stopScan();
    await _client.connect(device);

    if (assignToCurrent) {
      final updated = _vehicle.copyWith(
        bleDeviceId: device.remoteId.str,
        bleDeviceName:
            device.platformName.isNotEmpty ? device.platformName : device.remoteId.str,
        lastRssi: rssi,
      );
      _replaceCurrentVehicle(updated);
      // A new WiCAN restarts that car's walk-up guard in away-cooldown.
      await _syncProximity();
    } else if (rssi != null) {
      setState(() => _vehicle.lastRssi = rssi);
    }

    _setToast('Connected to ${_vehicle.displayName}');
    await _runner.checkPackIdentity();
    await _checkBleSecurity();
    await _refreshTelemetrySilent();
    _syncTelemetryAndWakelock();
  }

  Future<void> _disconnect() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      if (!_telemetry.isSimulating) _telemetry.stop();
      await _client.disconnect();
      _setToast('Disconnected — WiCAN Wi-Fi resuming');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _replaceCurrentVehicle(VehicleProfile updated) {
    setState(() {
      _vehicles[_selectedIndex] = updated;
    });
    unawaited(_storage.saveVehicles(_vehicles));
  }

  /// The car on screen and the list stay as they are while something runs on
  /// a car's link. Says so and returns true when that is the case.
  bool _refuseWhileBusy() {
    if (!_busy) return false;
    _setToast('Wait for the command to finish', ok: false);
    return true;
  }

  Future<void> _switchVehicle(int index, {bool animatePage = true}) async {
    if (index == _selectedIndex || index < 0 || index >= _vehicles.length) return;
    if (_refuseWhileBusy()) {
      // A swipe that was already under way: bring the right car back.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _vehiclePageController.hasClients) _vehiclePageController.jumpToPage(_selectedIndex);
      });
      return;
    }
    _telemetry.stop();
    if (_client.isConnected) await _client.disconnect();
    _engineDetector.reset();
    _accelTimer.reset(clearBest: true);
    setState(() {
      _selectedIndex = index;
      _installedScripts = [];
      _snapshot = null;
      _accelRun = _accelTimer.currentSnapshot;
      _statusToast = null;
      _proximityBanner = null;
      _lastDiagJson = null;
      _lockedState = null;
      _lockChangedAt = null;
      _lockMeInDismissed = false;
    });
    _lockMeInTimer?.cancel();
    if (animatePage && _vehiclePageController.hasClients) {
      _vehiclePageController.animateToPage(
        index,
        duration: const Duration(milliseconds: 280),
        curve: Curves.easeOutCubic,
      );
    }
    _telemetry.resetSession();
    await _storage.saveSelectedIndex(index);
    await _syncProximity();
  }

  /// Reads the WiCAN's own Bluetooth security state (GET /api/ble and the
  /// ble_manager settings). Only named fields are evaluated; the bodies (the
  /// settings may hold the passkey) are never logged or kept.
  Future<void> _checkBleSecurity() async {
    if (!_client.isConnected || _runner.busy) return;
    final id = _vehicle.id;
    try {
      final ble = await _client.get('/api/ble');
      int? mgrStatus;
      String? mgrBody;
      if (ble.isOk && !_runner.busy) {
        try {
          final mgr = await _client.get('/api/settings/ble_manager');
          mgrStatus = mgr.statusCode;
          mgrBody = mgr.bodyText;
        } catch (_) {}
      }
      final report = evaluateBleSecurity(
        bleStatus: ble.statusCode,
        bleBody: ble.bodyText,
        managerStatus: mgrStatus,
        managerBody: mgrBody,
      );
      if (!mounted) return;
      final wasWeak = _bleSecurity[id]?.weak ?? false;
      setState(() => _bleSecurity[id] = report);
      _appendLog('Bluetooth security: ${report.verdict.name}'
          '${[...report.issues, ...report.notes].map((l) => '\n  - $l').join()}');
      if (report.weak && !wasWeak) _setToast(report.issues.first, ok: false);
    } catch (e) {
      _appendLog('Bluetooth security check failed: $e');
    }
  }

  Future<void> _refreshTelemetrySilent() async {
    if (!_client.isConnected || _runner.busy) return;
    final vbat = await _client.readBatteryVoltage();
    if (vbat != null && mounted) {
      setState(() => _vehicle.lastVoltage = vbat);
      _recordVoltage(_vehicle.id, vbat, VoltageSource.connect);
    }
  }

  /// How the command runner sees this screen.
  CommandHost _commandHost() => CallbackCommandHost(
        vehicleOf: () => _vehicle,
        vehicleByIdOf: _vehicleById,
        capsOf: (v) => _catalog.forPack(v.berryPack),
        autoDisconnectOf: () => _autoDisconnect,
        keepLinkOpenOf: () =>
            _activeView == _ActiveView.driveCockpit || _activeView == _ActiveView.sensorsMatrix,
        askPermissions: _ensurePermissions,
        pauseTelemetryFn: () async {
          final wasPolling = await _telemetry.pause();
          // Anything still running is a read of this screen (every script goes
          // through the runner, one at a time).
          await _client.freeLink();
          return wasPolling;
        },
        resumeTelemetryFn: _syncTelemetryAndWakelock,
        storeIdentity: (vehicleId, verdict) async {
          final i = _vehicles.indexWhere((v) => v.id == vehicleId);
          if (i < 0 || !mounted) return;
          setState(() => _vehicles[i] = _vehicles[i].copyWith(packIdentity: verdict));
          unawaited(_storage.saveVehicles(_vehicles));
          // A mismatch must pause walk-up immediately.
          await _syncProximity();
        },
        lockCommanded: (vehicleId, locked) {
          _recordLockCommand(vehicleId, locked);
          // Arms / cancels walk-away relock in the background guard.
          unawaited(_coordinator.notifyLockCommanded(locked: locked, vehicleId: vehicleId));
        },
        busyChanged: (busy, actionId) {
          if (!mounted) return;
          setState(() {
            _busy = busy;
            _runningActionId = actionId;
          });
          // Drive may have been opened meanwhile.
          if (!busy) _syncTelemetryAndWakelock();
        },
        logFn: _appendLog,
      );

  Future<void> _runBerryScript(
    String scriptName, {
    String? actionId,
    String? label,
  }) async {
    if (_busy) return;
    if (_vehicle.bleDeviceId != null) await HapticFeedback.mediumImpact();
    final vehicleId = _vehicle.id;
    final out = await _runner.run(scriptName, actionId: actionId);
    _recordOutcome(vehicleId, scriptName, out, ActivityOrigin.app);
    switch (out.status) {
      case CommandStatus.busy:
      case CommandStatus.noPermission: // _ensurePermissions already said why
        return;
      case CommandStatus.needsPairing:
        _setToast('Pair WiCAN PRO first', ok: false);
        _openBluetoothSheet();
        return;
      case CommandStatus.notRun:
        _setToast(out.reason, ok: false);
        return;
      case CommandStatus.error:
        _setToast(out.reason, ok: false);
        return;
      case CommandStatus.ran:
        break;
    }
    final res = out.response;
    final run = out.run!;
    // No response = sent but the answer was lost (ScriptRunKind.unconfirmed):
    // the runner already recorded a possible unlock (Lock me in shows).
    if (scriptName == 'veh_health_check' && run.done) {
      final scan = _recordHealthScan(vehicleId, run.output);
      _setToast(scan.headline, ok: scan.complete && scan.allCodes.isEmpty);
      _openHealthSheet();
      return;
    }
    _setToast(run.summary(label ?? scriptName, latency: res?.latency), ok: run.done);
    if (run.done && !kReadOnlyScripts.contains(scriptName)) _triggerLightFlash();
  }

  HealthScan _recordHealthScan(String vehicleId, String output) {
    final scan = parseHealthScan(output, at: DateTime.now());
    if (mounted && _vehicles.any((v) => v.id == vehicleId)) {
      final log = (_health[vehicleId] ?? const HealthScanLog()).add(scan);
      setState(() => _health[vehicleId] = log);
      unawaited(_storage.saveHealthScans(vehicleId, log));
    }
    return scan;
  }

  Future<String?> _pingPath(String path) async {
    if (!_isCurrentVehicleConnected) return null;
    try {
      final res = await _client.get(path);
      String formatted = res.bodyText;
      try {
        formatted = const JsonEncoder.withIndent('  ').convert(jsonDecode(res.bodyText));
      } catch (_) {}
      final combined = 'GET $path (HTTP ${res.statusCode})\n$formatted';
      if (mounted) {
        setState(() => _lastDiagJson = combined);
      }
      return combined;
    } catch (e) {
      _appendLog('GET $path failed: $e');
      return 'ERROR: $e';
    }
  }

  Future<void> _fetchScripts() async {
    if (!_isCurrentVehicleConnected) return;
    try {
      final res = await _client.get('/api/scripts');
      if (!res.isOk) return;
      final decoded = jsonDecode(res.bodyText);
      final names = <String>[];
      final list = decoded is List
          ? decoded
          : (decoded is Map && decoded['scripts'] is List ? decoded['scripts'] as List : []);
      for (final item in list) {
        if (item is String) names.add(item);
        if (item is Map && item['name'] is String) names.add(item['name'] as String);
      }
      if (mounted) setState(() => _installedScripts = names);
    } catch (e) {
      _appendLog('GET /api/scripts error: $e');
    }
  }

  // ---------- SHEET OPENERS ----------

  void _openVehicleSwitcher() {
    showVehicleSwitcherSheet(
      context: context,
      vehicles: _vehicles,
      selectedIndex: _selectedIndex,
      onSelect: (idx) => _switchVehicle(idx),
      onAddVehicle: (newVehicle) async {
        if (_refuseWhileBusy()) return;
        setState(() => _vehicles.add(newVehicle));
        await _storage.saveVehicles(_vehicles);
        await _switchVehicle(_vehicles.length - 1);
      },
      onEditVehicle: (index, updated) async {
        setState(() => _vehicles[index] = updated);
        await _storage.saveVehicles(_vehicles);
        await _syncProximity();
      },
      onImported: _addImportedVehicle,
      onDeleteVehicle: (index) async {
        if (_refuseWhileBusy()) return;
        if (_vehicles.length <= 1 || index < 0 || index >= _vehicles.length) return;
        final removed = _vehicles[index];
        // Removing the car on screen: move to a neighbour first (disconnects,
        // clears its lock state, telemetry and toasts like any switch).
        if (index == _selectedIndex) {
          await _switchVehicle(index == 0 ? 1 : index - 1, animatePage: false);
        }
        if (!mounted) return;
        // Keep the car the user is looking at selected (removing a car listed
        // before it must not silently switch to another one).
        final keepId = _vehicle.id;
        setState(() {
          _vehicles.removeAt(index);
          _selectedIndex = _vehicles.indexWhere((v) => v.id == keepId).clamp(0, _vehicles.length - 1);
          _batteryLogs.remove(removed.id);
          _bleSecurity.remove(removed.id);
          _activity.remove(removed.id);
          _health.remove(removed.id);
        });
        if (_vehiclePageController.hasClients) _vehiclePageController.jumpToPage(_selectedIndex);
        await _storage.saveVehicles(_vehicles);
        await _storage.saveSelectedIndex(_selectedIndex);
        await _storage.clearBatteryLog(removed.id);
        await _storage.clearBringupSession(removed.id);
        await _storage.clearActivity(removed.id);
        await _storage.clearHealthScans(removed.id);
        await _syncProximity();
      },
    );
  }

  void _openQuickControlsCustomizer() {
    showQuickControlsSheet(
      context: context,
      vehicle: _vehicle,
      selectedIds: _settings.quickControlIds,
      onSave: (slots) => _updateDriveSettings(_settings.copyWith(quickControlIds: slots)),
    );
  }

  void _openDriveSettingsSheet() {
    showDriveSettingsSheet(
      context: context,
      settings: _settings,
      onChanged: _updateDriveSettings,
    );
  }

  /// A dialog, not a toast: the steps to fix pairing take longer to follow
  /// than a toast stays on screen.
  Future<void> _showConnectError(Object error) async {
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Could not connect'),
        content: Text(describeConnectError(error)),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('OK')),
        ],
      ),
    );
  }

  void _openBluetoothSheet() {
    _startScan();
    showBluetoothPairingSheet(
      context: context,
      vehicle: _vehicle,
      busy: _busy,
      autoDisconnect: _autoDisconnect,
      onRescan: _startScan,
      onAutoDisconnectChanged: (v) {
        setState(() => _autoDisconnect = v);
        unawaited(_storage.saveAutoDisconnect(v));
      },
      onSecurityHardenedChanged: (v) {
        _replaceCurrentVehicle(_vehicle.copyWith(securityHardened: v));
      },
      onAssignDevice: (device, rssi) async {
        setState(() => _busy = true);
        try {
          await _connectAndBind(device, assignToCurrent: true, rssi: rssi);
        } catch (e) {
          _appendLog('Connect failed: $e');
          await _showConnectError(e);
        } finally {
          if (mounted) setState(() => _busy = false);
        }
      },
      onUnassignDevice: () async {
        await _client.disconnect();
        _replaceCurrentVehicle(
          _vehicle.copyWith(
            clearBleDevice: true,
            proximity: _vehicle.proximity.copyWith(enabled: false),
          ),
        );
        await _syncProximity();
      },
    );
  }

  void _openSafetyProximitySheet() {
    showSafetyProximitySheet(
      context: context,
      vehicle: _vehicle,
      walkUpGate: walkUpGate(_vehicle, _caps, _vehicle.packIdentity),
      ownerNote: _caps.ownerNote,
      onConfirmDrivewayTest: () {
        final updated = _vehicle.copyWith(drivewayTestConfirmed: true);
        _replaceCurrentVehicle(updated);
        unawaited(_syncProximity());
      },
      onSaveConfig: (newCfg) async {
        if (newCfg.enabled) {
          final ok = await _ensurePermissions(forForegroundService: true);
          if (!ok) return;
        }
        final updated = _vehicle.copyWith(proximity: newCfg);
        _replaceCurrentVehicle(updated);
        await _syncProximity();
      },
      onForceArmTest: () {
        unawaited(_coordinator.forceArmForTesting(vehicleId: _vehicle.id));
        _setToast('Walk-up guard armed for driveway test');
      },
      onOpenChecklist: _openBringupWizard,
      metric: _metric,
    );
  }

  // ------------------------------------------------------------ bring-up --

  Future<void> _openBringupWizard() async {
    final vehicle = _vehicle;
    final plan = bringupPlanFor(vehicle.berryPack);
    final session = await _storage.loadBringupSession(vehicle.id, plan.packId);
    if (!mounted) return;
    await Navigator.of(context).push(MaterialPageRoute<void>(
      builder: (_) => BringupWizardScreen(
        // The model, never the nickname: the report is pasted into issues and chats.
        vehicleName: vehicle.name,
        plan: plan,
        initialSession: session,
        runScript: (name, {required readOnlyProbe}) =>
            _runScriptForBringup(name, readOnlyProbe ? plan.readOnlyProbeScripts : const {}),
        readBattery: _readBatteryForBringup,
        onReadyCheck: _openReadyCheckSheet,
        onSessionChanged: (s) => unawaited(_storage.saveBringupSession(s)),
      ),
    ));
  }

  Future<BringupRunOutcome> _runScriptForBringup(String name, Set<String> readOnlyProbes) async {
    if (_busy) return const BringupRunOutcome(notRunReason: 'Another command is running. Try again in a moment.');
    final vehicleId = _vehicle.id;
    final out = await _runner.run(name, bringupProbes: readOnlyProbes);
    _recordOutcome(vehicleId, name, out, ActivityOrigin.bringup);
    if (!out.ran) return BringupRunOutcome(notRunReason: out.reason);
    final res = out.response;
    if (res == null) {
      // Sent, answer lost: the step cannot pass (HTTP 0 fails its rule), and
      // the run may have acted on the car.
      _appendLog('Bring-up: $name: ${out.run?.summary(name) ?? 'no answer'}');
      return const BringupRunOutcome(httpStatus: 0, output: '');
    }
    _appendLog('Bring-up: $name HTTP ${res.statusCode} (${res.latency.inMilliseconds} ms)');
    return BringupRunOutcome(httpStatus: res.statusCode, output: scriptOutputOf(res.bodyText));
  }

  Future<({double? volts, String? notRunReason})> _readBatteryForBringup() async {
    if (_busy) return (volts: null, notRunReason: 'Another command is running. Try again in a moment.');
    final car = _vehicle.id;
    final read = await _runner.readBattery();
    final v = read.volts;
    if (v != null && mounted) {
      setState(() => _vehicleById(car)?.lastVoltage = v);
      _recordVoltage(car, v, VoltageSource.bringup);
    }
    return (volts: v, notRunReason: read.outcome.ran ? null : read.outcome.reason);
  }

  Future<void> _openScriptsSheet() async {
    if (_isCurrentVehicleConnected) await _fetchScripts();
    if (!mounted) return;
    await showBerryScriptsSheet(
      context: context,
      vehicle: _vehicle,
      caps: _caps,
      identity: _vehicle.packIdentity,
      connected: _isCurrentVehicleConnected,
      busy: _busy,
      // Only trust the list while it is this car's WiCAN that answered.
      installedScripts: _isCurrentVehicleConnected ? _installedScripts : const [],
      onRunScript: (name, label, actionId) =>
          _runBerryScript(name, actionId: actionId, label: label),
    );
  }

  void _openBatterySheet() {
    final vehicle = _vehicle;
    showBatteryHealthSheet(
      context: context,
      vehicleName: vehicle.displayName,
      log: _batteryLogs[vehicle.id] ?? const BatteryLog(),
      wicanSleepVolts: vehicle.wicanSleepVolts,
      onSleepVoltsChanged: (volts) {
        final i = _vehicles.indexWhere((x) => x.id == vehicle.id);
        if (i < 0 || !mounted) return;
        setState(() => _vehicles[i] = _vehicles[i].copyWith(wicanSleepVolts: volts));
        unawaited(_storage.saveVehicles(_vehicles));
      },
      onClear: () async {
        setState(() => _batteryLogs[vehicle.id] = const BatteryLog());
        await _storage.clearBatteryLog(vehicle.id);
      },
    );
  }

  Future<void> _openActivitySheet() async {
    await _takeBackgroundActivity();
    if (!mounted) return;
    final vehicle = _vehicle;
    await showActivitySheet(
      context: context,
      vehicleName: vehicle.displayName,
      log: _activity[vehicle.id] ?? const ActivityLog(),
      onClear: () async {
        setState(() => _activity[vehicle.id] = const ActivityLog());
        await _storage.clearActivity(vehicle.id);
      },
    );
  }

  void _openWalkUpHealthSheet() {
    unawaited(showWalkUpHealthSheet(
      context: context,
      source: PluginWalkUpHealthSource(
        ensurePermissions: () => _ensurePermissions(forForegroundService: true),
        carWatched: () => _vehicles.map(_effective).any(MultiVehicleProximityRouter.isEligible),
      ),
    ));
  }

  void _openReadyCheckSheet() {
    final vehicle = _vehicle;
    showReadyCheckSheet(
      context: context,
      vehicleName: vehicle.displayName,
      paired: vehicle.bleDeviceId != null,
      onCheck: () async {
        if (_busy) return (report: null, error: 'Another command is running. Try again in a moment.');
        final read = await _runner.readPages(kReadyCheckPages);
        if (!read.outcome.ran) return (report: null, error: read.outcome.reason);
        final report = evaluateReady(pages: read.pages, caps: _caps, identity: _vehicle.packIdentity);
        // The battery countdown uses the app's copy of the WiCAN's sleep
        // voltage: now that the WiCAN itself told us, keep the copy right.
        final sleepV = report.sleepVolts;
        final i = _vehicles.indexWhere((v) => v.id == vehicle.id);
        if (sleepV != null && mounted && i >= 0 && _vehicles[i].wicanSleepVolts != sleepV) {
          setState(() => _vehicles[i] = _vehicles[i].copyWith(wicanSleepVolts: sleepV));
          await _storage.saveVehicles(_vehicles);
        }
        return (report: report, error: null);
      },
      onInstallScripts: () => unawaited(_openInstallScriptsSheet()),
    );
  }

  /// The scripts on this car's WiCAN are about to change: walk-up must not run
  /// them until the owner has repeated the driveway test.
  Future<void> _distrustScripts(String vehicleId) async {
    final i = _vehicles.indexWhere((v) => v.id == vehicleId);
    if (i < 0 || !mounted) throw StateError('car removed');
    final car = _vehicles[i];
    setState(() => _vehicles[i] = car.copyWith(
          drivewayTestConfirmed: false,
          packIdentity: PackIdentity.unknown,
          proximity: car.proximity.copyWith(enabled: false),
        ));
    await _storage.saveVehicles(_vehicles);
    await _syncProximity();
  }

  Future<void> _openInstallScriptsSheet() async {
    if (!mounted) return;
    final vehicle = _vehicle;
    final pack = vehicle.berryPack;
    PackScripts? bundle;
    if (pack != null && !_caps.isFallback) {
      try {
        bundle = PackScripts.tryParse(await rootBundle.loadString(PackScripts.assetFor(pack)));
      } catch (e) {
        _appendLog('Scripts for $pack: $e');
      }
    }
    if (!mounted) return;
    final scripts = bundle;
    await showInstallScriptsSheet(
      context: context,
      vehicleName: vehicle.displayName,
      cannotInstall: scripts == null
          ? 'This app has no scripts for this car.'
          : vehicle.bleDeviceId == null
              ? 'Pair this car\'s WiCAN first (Setup, WiCAN Adapter).'
              : null,
      onCompare: () => _installer.compare(scripts!),
      onInstall: (plan, onProgress) async {
        final r = await _installer.install(plan, onProgress: onProgress);
        // The sheet may have been closed meanwhile.
        _setToast(r.ok ? 'Scripts installed' : 'Scripts not fully installed', ok: r.ok);
        if (r.written > 0) {
          _recordActivity(
            vehicle.id,
            ActivityEntry(
              at: DateTime.now(),
              kind: ActivityKind.info,
              title: r.ok ? 'Scripts installed' : 'Script install incomplete',
              detail: 'Walk-up is off until the driveway test is done again.',
            ),
          );
        }
        return r;
      },
    );
  }

  void _openHealthSheet() {
    if (!mounted) return;
    final vehicle = _vehicle;
    final gate = gateScript('veh_health_check', _caps, vehicle.packIdentity);
    final paired = vehicle.bleDeviceId != null;
    showHealthScanSheet(
      context: context,
      vehicleName: vehicle.displayName,
      log: _health[vehicle.id] ?? const HealthScanLog(),
      cannotScan: !gate.allowed ? gate.reason : 'Pair this car\'s WiCAN first (Setup, WiCAN Adapter).',
      onScan: !paired || !gate.allowed
          ? null
          : () async {
              final out = await _runner.run('veh_health_check', actionId: 'dtc_scan');
              final run = out.run;
              String? error;
              if (run == null) {
                error = out.reason;
              } else if (run.done) {
                _recordHealthScan(vehicle.id, run.output);
              } else {
                error = run.summary('Scan');
              }
              return (log: _health[vehicle.id] ?? const HealthScanLog(), error: error);
            },
      onClear: () async {
        if (mounted) setState(() => _health[vehicle.id] = const HealthScanLog());
        await _storage.clearHealthScans(vehicle.id);
      },
    );
  }

  Future<void> _openPractice() async {
    final caps = _catalog.forPack(kPracticePack);
    if (caps.isFallback) {
      _setToast('Practice mode is still loading. Try again.', ok: false);
      return;
    }
    await Navigator.of(context).push(MaterialPageRoute<void>(
      builder: (_) => PracticeScreen(caps: caps, metric: _metric),
    ));
  }

  void _openBackupSheet() {
    final service = BackupService(_storage);
    showBackupSheet(
      context: context,
      currentCars: () => _vehicles,
      onCreate: () async {
        await _takeBackgroundBatteryReadings();
        await _takeBackgroundActivity();
        return service.create();
      },
      onRestore: (plan) async {
        final selected = _vehicle.id;
        await service.restore(plan);
        // The selected car may have moved in the list; a paired one is always still there.
        final i = plan.vehicles.indexWhere((v) => v.id == selected);
        await _storage.saveSelectedIndex(i < 0 ? 0 : i);
        await _bootstrapState();
        if (!mounted) return;
        if (_vehiclePageController.hasClients) _vehiclePageController.jumpToPage(_selectedIndex);
        _setToast('Backup restored.${plan.restored.isEmpty ? '' : ' Pair each WiCAN again.'}');
      },
    );
  }

  /// "Last scan: 1 trouble code (P0420)", or null before the first scan.
  String? get _healthSummary {
    final log = _health[_vehicle.id];
    if (log == null || log.isEmpty) return null;
    final scan = log.lastAnswered ?? log.latest!;
    final codes = scan.allCodes;
    return '${scan.headline}${codes.isEmpty ? '' : ' (${codes.take(3).join(', ')}${codes.length > 3 ? '…' : ''})'}'
        ' · ${_ago(scan.at)}';
  }

  void _openDiagnosticsSheet() {
    showDiagnosticsSheet(
      context: context,
      connected: _isCurrentVehicleConnected,
      initialJson: _lastDiagJson,
      logs: _logs,
      onPingPath: _pingPath,
    );
  }

  // ---------- TESLA / RIVIAN HOME BUILDING BLOCKS ----------

  String _ago(DateTime t) {
    final d = DateTime.now().difference(t);
    if (d.inSeconds < 60) return 'just now';
    if (d.inMinutes < 60) return '${d.inMinutes} min ago';
    if (d.inHours < 24) return '${d.inHours} h ago';
    return '${d.inDays} d ago';
  }

  /// Headline vehicle state, Tesla-style ("Parked", "Driving", ...).
  String get _vehicleStateLabel {
    final snap = _snapshot;
    if (snap != null && snap.isEngineRunning) {
      final speed = snap.speedKmh ?? 0;
      return speed > 0 ? 'Driving' : 'Engine On';
    }
    return 'Parked';
  }

  void _openShowroom(int index) {
    final v = _vehicles[index];
    showCarShowroom(
      context: context,
      vehicle: v,
      onPaintChanged: (paint) async {
        setState(() => _vehicles[index] = _vehicles[index].copyWith(paintColor: paint));
        await _storage.saveVehicles(_vehicles);
      },
    );
  }

  Widget _buildTeslaTopHeader() {
    final connected = _isCurrentVehicleConnected;
    final locked = _lockedState;

    return Padding(
      padding: const EdgeInsets.fromLTRB(22, 14, 10, 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: GestureDetector(
              onTap: _openVehicleSwitcher,
              behavior: HitTestBehavior.opaque,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Flexible(
                        child: FittedBox(
                          fit: BoxFit.scaleDown,
                          alignment: Alignment.centerLeft,
                          child: Text(
                            _vehicle.displayName,
                            maxLines: 1,
                            style: const TextStyle(
                              fontSize: 28,
                              fontWeight: FontWeight.w600,
                              letterSpacing: -0.8,
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 4),
                      const Icon(Icons.keyboard_arrow_down_rounded,
                          color: AppColors.textSecondary, size: 24),
                    ],
                  ),
                  if (_vehicle.nickname != null)
                    Text(
                      _vehicle.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 13, color: AppColors.textSecondary),
                    ),
                  const SizedBox(height: 4),
                  Wrap(
                    crossAxisAlignment: WrapCrossAlignment.center,
                    spacing: 6,
                    children: [
                      Text(
                        _vehicleStateLabel,
                        style: const TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w500,
                          color: AppColors.textPrimary,
                        ),
                      ),
                      if (locked != null) ...[
                        const Text('·', style: TextStyle(color: AppColors.textTertiary)),
                        Text(
                          locked ? 'Locked' : 'Unlocked',
                          style: TextStyle(
                            fontSize: 14,
                            color: locked ? AppColors.textSecondary : AppColors.amber,
                          ),
                        ),
                      ],
                      const Text('·', style: TextStyle(color: AppColors.textTertiary)),
                      Text(
                        connected ? 'Connected' : 'Standby',
                        style: TextStyle(
                          fontSize: 14,
                          color: connected ? AppColors.link : AppColors.textTertiary,
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
          // Tesla's signature top-right lock toggle. It only reflects the last
          // lock/unlock command this app sent (there is no door-state feedback).
          IconButton(
            tooltip: locked == true ? 'Unlock' : 'Lock',
            onPressed: (_busy || _vehicle.bleDeviceId == null)
                ? null
                : () => locked == true
                    ? _runBerryScript('veh_unlock', actionId: 'unlock', label: 'Unlock')
                    : _runBerryScript('veh_lock', actionId: 'lock', label: 'Lock'),
            icon: AnimatedSwitcher(
              duration: const Duration(milliseconds: 220),
              transitionBuilder: (c, a) => ScaleTransition(scale: a, child: c),
              child: Icon(
                // Before the first command nothing is known: an open padlock
                // would read as "your car is unlocked".
                switch (locked) {
                  true => Icons.lock_rounded,
                  false => Icons.lock_open_rounded,
                  null => Icons.lock_outline_rounded,
                },
                key: ValueKey(locked),
                size: 22,
                color: switch (locked) {
                  true => Colors.white,
                  false => AppColors.amber,
                  null => AppColors.textSecondary,
                },
              ),
            ),
          ),
          IconButton(
            tooltip: connected ? 'Disconnect BLE' : 'Connect BLE',
            onPressed: _busy ? null : (connected ? _disconnect : _connectCurrentVehicle),
            icon: Icon(
              connected ? Icons.bluetooth_connected_rounded : Icons.bluetooth_searching_rounded,
              size: 21,
              color: connected ? AppColors.link : AppColors.textSecondary,
            ),
          ),
          IconButton(
            tooltip: 'Cockpit & Alert Settings',
            onPressed: _openDriveSettingsSheet,
            icon: const Icon(Icons.tune_rounded, size: 21, color: AppColors.textSecondary),
          ),
        ],
      ),
    );
  }

  /// The banner stays while the checklist is not ticked OR the WiCAN itself
  /// reports a weakness (the tick cannot hide a confirmed one).
  bool get _showSecurityBanner =>
      !_vehicle.securityHardened || (_bleSecurity[_vehicle.id]?.weak ?? false);

  Widget _buildSecurityBanner() {
    final report = _bleSecurity[_vehicle.id];
    final message = report != null && report.weak
        ? report.issues.first
        : 'Replace factory BLE PIN (123456) & AP password before daily use';
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 6, 16, 0),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: _openBluetoothSheet,
          borderRadius: BorderRadius.circular(14),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
            decoration: glassCardDecoration(tint: AppColors.amber, radius: 14),
            child: Row(
              children: [
                const Icon(Icons.shield_outlined, size: 16, color: AppColors.amber),
                const SizedBox(width: 9),
                Expanded(
                  child: Text(
                    message,
                    style: const TextStyle(fontSize: 11.5, color: Color(0xFFFFE1A8)),
                  ),
                ),
                const Icon(Icons.chevron_right_rounded, size: 18, color: AppColors.amber),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildHeroStage() {
    final connected = _isCurrentVehicleConnected;
    final proximityOn = _effective(_vehicle).proximity.enabled;
    final glow = connected
        ? AppColors.link
        : proximityOn
            ? AppColors.armed
            : null;

    return AmbientBackdrop(
      phase: skyPhaseFor(DateTime.now()),
      statusGlow: glow,
      child: Column(
        children: [
          SizedBox(
            height: 226,
            child: Stack(
              children: [
                // Swipeable multi-vehicle hero stage.
                PageView.builder(
                  controller: _vehiclePageController,
                  physics: _busy ? const NeverScrollableScrollPhysics() : null,
                  itemCount: _vehicles.length,
                  onPageChanged: (idx) {
                    if (idx != _selectedIndex) {
                      unawaited(_switchVehicle(idx, animatePage: false));
                    }
                  },
                  itemBuilder: (ctx, idx) {
                    final v = _vehicles[idx];
                    final isSelected = idx == _selectedIndex;
                    return GestureDetector(
                      onTap: () => _openShowroom(idx),
                      onHorizontalDragStart: _busy ? (_) => _refuseWhileBusy() : null,
                      onLongPress: () => showVehicleEditorDialog(
                        context: context,
                        existing: v,
                        onSave: (updated) async {
                          setState(() => _vehicles[idx] = updated);
                          await _storage.saveVehicles(_vehicles);
                        },
                      ),
                      child: AnimatedBuilder(
                        animation: _vehiclePageController,
                        builder: (context, child) {
                          // Parallax: neighbouring cars shrink and fade.
                          var delta = 0.0;
                          if (_vehiclePageController.hasClients &&
                              _vehiclePageController.position.haveDimensions) {
                            delta = ((_vehiclePageController.page ?? 0) - idx).abs();
                          }
                          final t = delta.clamp(0.0, 1.0);
                          return Opacity(
                            opacity: 1 - 0.6 * t,
                            child: Transform.scale(scale: 1 - 0.12 * t, child: child),
                          );
                        },
                        child: Padding(
                          padding: const EdgeInsets.only(top: 18),
                          child: VehicleHeroStage(
                            shape: CarShape.forVehicle(v),
                            bodyStyle: v.bodyStyle,
                            paintColor: v.paintColor,
                            connected: isSelected && connected,
                            proximityArmed: _effective(v).proximity.enabled,
                            flashLights: isSelected && _flashLights,
                            dragZone: _vehicles.length > 1 ? 0.64 : 1,
                            height: 200,
                          ),
                        ),
                      ),
                    );
                  },
                ),
                Positioned(
                  top: 0,
                  right: 12,
                  child: IconButton(
                    tooltip: 'View in 3D',
                    onPressed: () => _openShowroom(_selectedIndex),
                    icon: const Icon(Icons.view_in_ar_rounded,
                        size: 20, color: AppColors.textSecondary),
                  ),
                ),
                Positioned(
                  top: 6,
                  left: 56,
                  right: 56,
                  child: IgnorePointer(
                    child: Center(
                      child: StatusToastPill(message: _statusToast, ok: _statusToastOk),
                    ),
                  ),
                ),
              ],
            ),
          ),
          if (_vehicles.length > 1)
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: List.generate(_vehicles.length, (i) {
                final active = i == _selectedIndex;
                return Semantics(
                  button: true,
                  selected: active,
                  label: 'Show ${_vehicles[i].displayName}',
                  child: GestureDetector(
                    key: ValueKey('vehicle_dot_$i'),
                    behavior: HitTestBehavior.opaque,
                    onTap: active ? null : () => unawaited(_switchVehicle(i)),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                      child: AnimatedContainer(
                        duration: const Duration(milliseconds: 220),
                        width: active ? 16 : 6,
                        height: 6,
                        decoration: BoxDecoration(
                          color: active ? Colors.white : Colors.white24,
                          borderRadius: BorderRadius.circular(3),
                        ),
                      ),
                    ),
                  ),
                );
              }),
            ),
          if (_proximityBanner != null && proximityOn)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(
                _proximityBanner!,
                style: const TextStyle(
                  fontSize: 11,
                  color: AppColors.armed,
                  fontFeatures: [FontFeature.tabularFigures()],
                ),
              ),
            ),
          if (!connected && _vehicle.bleDeviceId == null)
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 12, 24, 0),
              child: FilledButton.icon(
                onPressed: _busy ? null : _openBluetoothSheet,
                icon: const Icon(Icons.bluetooth_rounded, size: 16),
                label: const Text('Pair WiCAN PRO'),
              ),
            ),
          if (!connected && _vehicle.bleDeviceId == null)
            TextButton(onPressed: _openPractice, child: const Text('No WiCAN yet? Practice first')),
          const SizedBox(height: 18),
        ],
      ),
    );
  }

  Widget _buildQuickControls() {
    final plan = planQuickActions(
      _vehicle.resolveQuickActions(_settings.quickControlIds),
      _caps,
      _vehicle.packIdentity,
    );
    final quickActions = plan.actions;
    final blocked = quickActions.where((q) => !q.gate.allowed).toList();
    final canTrigger = _vehicle.bleDeviceId != null && !_busy;
    final size = quickActions.length >= 5 ? 56.0 : 62.0;

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceEvenly,
            children: quickActions.map((state) {
              final action = state.action;
              return HoldActionButton(
                key: ValueKey('qc_${action.id}'),
                icon: action.icon,
                label: action.label,
                size: size,
                enabled: canTrigger && state.gate.allowed,
                running: _runningActionId == action.id,
                requireHold: action.requireLongPress,
                destructive: action.id == 'panic',
                onActivate: () => _runBerryScript(
                  action.scriptName,
                  actionId: action.id,
                  label: action.label,
                ),
                onHoldHint: () => _setToast('Hold ${action.label} until the ring fills'),
                onLongPress: _openQuickControlsCustomizer,
              );
            }).toList(),
          ),
        ),
        ..._buildCapabilityNotes(plan, blocked),
        TextButton(
          onPressed: _openQuickControlsCustomizer,
          style: TextButton.styleFrom(foregroundColor: AppColors.textTertiary),
          child: const Text('Customize', style: TextStyle(fontSize: 11.5)),
        ),
      ],
    );
  }

  /// One compact line each (never per button): what is unavailable, what is
  /// unverified, the SOS pointer when panic is missing, the identity warning.
  List<Widget> _buildCapabilityNotes(QuickActionPlan plan, List<QuickActionState> blocked) {
    final identity = _vehicle.packIdentity;
    final notes = <(String, Color)>[];
    if (identity.isMismatch) {
      notes.add((identityMismatchMessage(_caps, identity), AppColors.danger));
    } else if (blocked.isNotEmpty) {
      notes.add((
        'Not available on this car yet: ${blocked.map((q) => q.action.label).join(', ')}',
        AppColors.textTertiary,
      ));
    }
    if (plan.showPanicSosNote) notes.add((kPanicSosNote, const Color(0xFFFCA5A5)));
    if (plan.anyUnverified && !identity.isMismatch) {
      notes.add(('Not proven on a real car yet. Try it in a safe place first.', AppColors.textTertiary));
    }
    if (identity.state == PackIdentityState.missing && !_caps.isFallback) {
      notes.add((
        'Tip: use Setup → Install Scripts so the app can confirm the WiCAN\'s scripts match this car',
        AppColors.textTertiary,
      ));
    }
    final paused = _vehicle.proximity.enabled &&
        walkUpGate(_vehicle, _caps, identity).needsDrivewayConfirmation;
    return [
      for (final n in notes)
        Padding(
          padding: const EdgeInsets.fromLTRB(24, 6, 24, 0),
          child: Text(n.$1,
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 11, color: n.$2)),
        ),
      if (paused)
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 10, 20, 0),
          child: Container(
            padding: const EdgeInsets.all(14),
            decoration: glassCardDecoration(tint: AppColors.amber, radius: 14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'Walk-up auto-unlock is paused',
                  style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600, color: AppColors.amber),
                ),
                const SizedBox(height: 4),
                const Text(
                  'Unlocking at the door has not been verified on this car yet. Once you have done the '
                  'driveway test in the checklist (including the alarm check), confirm it to resume. '
                  'Manual buttons and Lock Me In are unaffected.',
                  style: TextStyle(fontSize: 11.5, height: 1.35, color: Color(0xFFFFE1A8)),
                ),
                Wrap(
                  spacing: 8,
                  children: [
                    TextButton(onPressed: _openBringupWizard, child: const Text('Open the checklist')),
                    TextButton(
                      onPressed: _confirmDrivewayTest,
                      child: const Text('I completed the driveway test'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
    ];
  }

  Future<void> _confirmDrivewayTest() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Confirm driveway test'),
        content: Text(
          'Confirm that for ${_vehicle.displayName} you have: unlocked and locked it from the app in a '
          'safe place, checked that the factory alarm stays silent when armed, and calibrated the '
          'doorstep range so it cannot unlock from across a parking lot.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Not yet')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Yes, resume')),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    final updated = _vehicle.copyWith(drivewayTestConfirmed: true);
    _replaceCurrentVehicle(updated);
    await _syncProximity();
    _setToast('Walk-up auto-unlock resumed');
  }

  Widget _buildStatusRail() {
    final connected = _isCurrentVehicleConnected;
    final proximity = _effective(_vehicle).proximity;
    final battery = _battery;
    final liveVoltage = _vehicle.lastVoltage;
    final voltage = liveVoltage ?? battery.latest?.volts;
    final rssi = _vehicle.lastRssi;
    final coolant = _snapshot?[CanonicalSensor.coolantTempC];
    final running = _snapshot?.isEngineRunning == true;

    final String batteryCaption;
    if (battery.level != BatteryLevel.unknown) {
      batteryCaption = battery.headline;
    } else if (liveVoltage == null && battery.latest != null) {
      batteryCaption = 'Read ${_ago(battery.latest!.at)}';
    } else if (voltage == null) {
      batteryCaption = connected ? 'Reading…' : 'Connect to read';
    } else {
      batteryCaption = 'Tap for history';
    }
    final batteryCardAccent = battery.level == BatteryLevel.unknown ? null : batteryAccent(battery);

    String signalCaption;
    if (rssi == null) {
      signalCaption = 'Not in range';
    } else if (rssi >= proximity.unlockRssiDbm) {
      signalCaption = 'At the door';
    } else if (rssi > proximity.awayRssiDbm) {
      signalCaption = 'Nearby';
    } else {
      signalCaption = 'Away';
    }

    final cards = <Widget>[
      StatusCard(
        icon: _lockedState == false ? Icons.lock_open_rounded : Icons.lock_rounded,
        title: 'Doors',
        value: _lockedState == null ? '—' : (_lockedState! ? 'Locked' : 'Unlocked'),
        caption: _lockChangedAt == null ? 'No command yet' : 'Sent ${_ago(_lockChangedAt!)}',
        accent: _lockedState == false ? AppColors.amber : null,
        onTap: _openScriptsSheet,
      ),
      StatusCard(
        icon: Icons.battery_charging_full_rounded,
        title: '12V Battery',
        value: voltage == null ? '—' : '${voltage.toStringAsFixed(1)} V',
        caption: batteryCaption,
        accent: batteryCardAccent,
        onTap: _openBatterySheet,
      ),
      StatusCard(
        icon: Icons.shield_outlined,
        title: 'Walk-Up',
        value: proximity.enabled ? 'Armed' : 'Off',
        caption: proximity.enabled
            ? 'At ${approxDistance(proximity.unlockRssiDbm, metric: _metric)}'
            : 'Tap to set up',
        accent: proximity.enabled ? AppColors.armed : null,
        onTap: _openSafetyProximitySheet,
      ),
      StatusCard(
        icon: Icons.bluetooth_rounded,
        title: 'Distance',
        value: rssi == null ? '—' : approxDistance(rssi, metric: _metric).replaceFirst('about ', '~'),
        caption: signalCaption,
        accent: connected ? AppColors.link : null,
        visual: SignalBars(rssi: rssi, color: connected ? AppColors.link : Colors.white70),
        onTap: _openBluetoothSheet,
      ),
      StatusCard(
        icon: Icons.thermostat_rounded,
        title: 'Engine',
        value: coolant != null
            ? '${coolant.formattedValue(_settings.units)}${coolant.displayUnit(_settings.units)}'
            : (running ? 'Running' : 'Off'),
        caption: coolant != null ? 'Coolant' : 'No live data',
        accent: running ? AppColors.link : null,
        onTap: () => _setActiveView(_ActiveView.driveCockpit),
      ),
    ];

    return SizedBox(
      height: StatusCard.railHeight(context),
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 16),
        itemCount: cards.length,
        separatorBuilder: (_, _) => const SizedBox(width: 10),
        itemBuilder: (_, i) => cards[i],
      ),
    );
  }

  Widget _buildHeroStageAndQuickControls() {
    return Column(
      children: [
        if (_showSecurityBanner) _buildSecurityBanner(),
        _buildHeroStage(),
        if (_showLockMeIn)
          LockMeInCard(
            vehicleName: _vehicle.displayName,
            unlockedAt: _lockChangedAt!,
            busy: _busy,
            walkAwayRelockOn:
                _effective(_vehicle).proximity.enabled && _vehicle.proximity.walkAwayRelock,
            onLock: () => _runBerryScript('veh_lock', actionId: 'lock', label: 'Lock'),
            onDismiss: () => setState(() => _lockMeInDismissed = true),
          ),
        _buildQuickControls(),
        const SizedBox(height: 8),
        _buildStatusRail(),
        const SizedBox(height: 20),
      ],
    );
  }

  Widget _buildTeslaMenuList() {
    final proximityOn = _effective(_vehicle).proximity.enabled;
    final sensorCount = _snapshot?.sensors.length ?? 0;
    final lastActivity = _activity[_vehicle.id]?.entries.firstOrNull;

    return Column(
      children: [
        MenuGroup(
          title: 'Drive',
          children: [
            MenuRow(
              icon: Icons.speed_rounded,
              iconColor: AppColors.link,
              title: 'Drive Cockpit',
              subtitle: _telemetry.isSimulating
                  ? 'Demo data'
                  : (_snapshot?.isEngineRunning == true
                      ? '${TelemetryUnits.convertValue(_snapshot!.speedKmh ?? 0, "km/h", _settings.units).round()} ${_settings.units == UnitSystem.imperial ? "mph" : "km/h"} · Live'
                      : 'Gauges, temperatures & 0–60 timer'),
              onTap: () => _setActiveView(_ActiveView.driveCockpit),
            ),
            MenuRow(
              icon: Icons.sensors_rounded,
              title: 'Sensors',
              subtitle: sensorCount > 0 ? '$sensorCount live sensors' : 'Everything the car reports',
              onTap: () => _setActiveView(_ActiveView.sensorsMatrix),
            ),
            MenuRow(
              icon: Icons.health_and_safety_outlined,
              iconColor: (_health[_vehicle.id]?.lastAnswered?.allCodes.isNotEmpty ?? false) ? AppColors.amber : null,
              title: 'Check Engine',
              subtitle: _healthSummary ?? 'Read trouble codes in plain words',
              onTap: _openHealthSheet,
            ),
          ],
        ),
        MenuGroup(
          title: 'Security',
          children: [
            MenuRow(
              icon: Icons.shield_outlined,
              iconColor: proximityOn ? AppColors.armed : null,
              title: 'Walk-Up Unlock',
              subtitle: proximityOn
                  ? 'On · Unlocks at ${approxDistance(_vehicle.proximity.unlockRssiDbm, metric: _metric)}'
                  : 'Off · Calibrate & turn on',
              onTap: _openSafetyProximitySheet,
            ),
            MenuRow(
              icon: Icons.key_rounded,
              title: 'Controls',
              subtitle: 'Lock, ${_vehicle.trunkLabel.toLowerCase()}, lights, horn & panic',
              onTap: _openScriptsSheet,
            ),
            MenuRow(
              icon: Icons.history_rounded,
              title: 'Activity',
              subtitle: lastActivity == null
                  ? 'What was sent, and what did not happen'
                  : '${lastActivity.title} · ${_ago(lastActivity.at)}',
              onTap: _openActivitySheet,
            ),
          ],
        ),
        MenuGroup(
          title: 'Setup',
          children: [
            MenuRow(
              icon: Icons.bluetooth_connected_rounded,
              iconColor: _isCurrentVehicleConnected ? AppColors.link : null,
              title: 'WiCAN Adapter',
              subtitle: _vehicle.bleDeviceName != null
                  ? '${_vehicle.bleDeviceName} · ${_isCurrentVehicleConnected ? 'Connected' : 'Paired'}'
                  : 'Not paired · Tap to pair',
              onTap: _openBluetoothSheet,
              trailingExtra: IconButton(
                tooltip: 'BLE Frame Diagnostics',
                onPressed: _openDiagnosticsSheet,
                icon: const Icon(Icons.terminal_rounded, size: 18, color: AppColors.textTertiary),
              ),
            ),
            MenuRow(
              icon: Icons.checklist_rounded,
              title: 'Bring-Up Checklist',
              subtitle: 'First time at the car, step by step',
              onTap: _openBringupWizard,
            ),
            MenuRow(
              icon: Icons.install_mobile_rounded,
              title: 'Install Scripts',
              subtitle: 'Puts this car\'s scripts on its WiCAN',
              onTap: () => unawaited(_openInstallScriptsSheet()),
            ),
            MenuRow(
              icon: Icons.fact_check_outlined,
              title: 'Is my WiCAN ready?',
              subtitle: 'Checks its settings and says what to change',
              onTap: _openReadyCheckSheet,
            ),
            if (_coordinator.isAndroid)
              MenuRow(
                icon: Icons.monitor_heart_outlined,
                title: 'Walk-up health',
                subtitle: 'Is the background guard staying alive?',
                onTap: _openWalkUpHealthSheet,
              ),
            MenuRow(
              icon: Icons.sports_esports_outlined,
              title: 'Practice Mode',
              subtitle: 'A pretend Corolla to lock, unlock and walk up to',
              onTap: _openPractice,
            ),
            MenuRow(
              icon: Icons.save_alt_rounded,
              title: 'Backup & Restore',
              subtitle: 'Keep your cars, calibration and history',
              onTap: _openBackupSheet,
            ),
            MenuRow(
              icon: Icons.tune_rounded,
              title: 'Settings',
              subtitle:
                  '${_settings.units == UnitSystem.imperial ? "°F · mph" : "°C · km/h"} · Alerts & auto-switch to Drive',
              onTap: _openDriveSettingsSheet,
            ),
          ],
        ),
        const SizedBox(height: 8),
        const AppBrandFooter(),
        const SizedBox(height: 12),
      ],
    );
  }

  Widget _buildHomeBody() {
    return LayoutBuilder(
      builder: (ctx, constraints) {
        // Large-screen / landscape split: left menu + right car stage.
        if (constraints.maxWidth >= 720) {
          return Row(
            children: [
              SizedBox(
                width: 380,
                child: Column(
                  children: [
                    _buildTeslaTopHeader(),
                    const SizedBox(height: 8),
                    Expanded(child: SingleChildScrollView(child: _buildTeslaMenuList())),
                  ],
                ),
              ),
              const VerticalDivider(width: 1),
              Expanded(
                child: Center(
                  child: SingleChildScrollView(
                    child: _buildHeroStageAndQuickControls(),
                  ),
                ),
              ),
            ],
          );
        }

        // Single-scroll mobile home.
        return ListView(
          children: [
            _buildTeslaTopHeader(),
            _buildHeroStageAndQuickControls(),
            _buildTeslaMenuList(),
          ],
        );
      },
    );
  }

  Widget _buildSensorsScreen() {
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(8, 8, 16, 0),
          child: Row(
            children: [
              IconButton(
                onPressed: () => _setActiveView(_ActiveView.home),
                icon: const Icon(Icons.arrow_back_ios_new_rounded, size: 18),
              ),
              Flexible(
                child: Text(
                  _vehicle.displayName,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w600),
                ),
              ),
              const Spacer(),
              IconButton(
                tooltip: 'BLE Diagnostics',
                onPressed: _openDiagnosticsSheet,
                icon: const Icon(Icons.terminal_rounded, size: 19, color: AppColors.textSecondary),
              ),
            ],
          ),
        ),
        Expanded(
          child: SensorsMatrixTab(
            snapshot: _snapshot,
            units: _settings.units,
            connected: _isCurrentVehicleConnected,
            isSimulating: _telemetry.isSimulating,
            busy: _busy,
            healthSummary: _healthSummary,
            onOpenHealth: _openHealthSheet,
            onRunHealthScan: () => _runBerryScript(
              'veh_health_check',
              actionId: 'dtc_scan',
              label: 'Health scan',
            ),
            onToggleSimulation: _toggleSimulation,
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    Widget body;
    switch (_activeView) {
      case _ActiveView.home:
        body = _buildHomeBody();
        break;
      case _ActiveView.driveCockpit:
        body = DriveCockpitTab(
          vehicle: _vehicle,
          connected: _isCurrentVehicleConnected,
          snapshot: _snapshot,
          tripSummary: _telemetry.trip.summary,
          accelRun: _accelRun,
          settings: _settings,
          isSimulating: _telemetry.isSimulating,
          alertsMuted: _alertNotifier.isMuted,
          onToggleUnits: (u) => _updateDriveSettings(_settings.copyWith(units: u)),
          onToggleSimulation: _toggleSimulation,
          onToggleMuteAlerts: () {
            setState(() => _alertNotifier.setMuted(!_alertNotifier.isMuted));
          },
          onOpenSettings: _openDriveSettingsSheet,
          onConnectPressed: _connectCurrentVehicle,
          onResetTrip: () => setState(() => _telemetry.resetSession()),
          onArmOrResetAccel: () {
            setState(() {
              if (_accelTimer.state == AccelTimerState.waitingForStop) {
                _accelTimer.armNow();
              } else {
                _accelTimer.reset();
              }
              _accelRun = _accelTimer.currentSnapshot;
            });
          },
          onExportCsv: () => _telemetry.trip.exportCsv(),
          onBack: () => _setActiveView(_ActiveView.home),
        );
        break;
      case _ActiveView.sensorsMatrix:
        body = _buildSensorsScreen();
        break;
    }

    final scaffold = PopScope(
      canPop: _activeView == _ActiveView.home,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && _activeView != _ActiveView.home) {
          _setActiveView(_ActiveView.home);
        }
      },
      child: Scaffold(
        body: SafeArea(
          child: AnimatedSwitcher(
            duration: const Duration(milliseconds: 320),
            switchInCurve: Curves.easeOutCubic,
            switchOutCurve: Curves.easeInCubic,
            transitionBuilder: (child, anim) => FadeTransition(
              opacity: anim,
              child: ScaleTransition(
                scale: Tween(begin: 0.98, end: 1.0).animate(anim),
                child: child,
              ),
            ),
            child: KeyedSubtree(key: ValueKey(_activeView), child: body),
          ),
        ),
      ),
    );

    return Platform.isAndroid ? WithForegroundTask(child: scaffold) : scaffold;
  }
}
