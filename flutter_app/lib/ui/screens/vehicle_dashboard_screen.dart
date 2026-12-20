import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';
import 'package:flutter_foreground_task/flutter_foreground_task.dart';
import 'package:permission_handler/permission_handler.dart';

import '../../models/drive_settings.dart';
import '../../models/telemetry_models.dart';
import '../../models/vehicle_profile.dart';
import '../../protocol/wican_ble_http.dart';
import '../../services/accel_timer.dart';
import '../../services/alert_notifier.dart';
import '../../services/engine_mode_detector.dart';
import '../../services/proximity_coordinator.dart';
import '../../services/screen_wakelock_service.dart';
import '../../services/storage_service.dart';
import '../../services/telemetry_service.dart';
import '../sheets/berry_scripts_sheet.dart';
import '../sheets/bluetooth_pairing_sheet.dart';
import '../sheets/diagnostics_sheet.dart';
import '../sheets/drive_settings_sheet.dart';
import '../sheets/quick_controls_sheet.dart';
import '../sheets/safety_proximity_sheet.dart';
import '../sheets/vehicle_switcher_sheet.dart';
import '../tabs/drive_cockpit_tab.dart';
import '../tabs/sensors_matrix_tab.dart';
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
  late final ProximityCoordinator _coordinator;
  late final TelemetryService _telemetry;
  final ScreenWakelockService _wakelock = ScreenWakelockService();
  final ThermalAlertNotifier _alertNotifier = ThermalAlertNotifier();
  final AccelTimer _accelTimer = AccelTimer();
  final EngineModeDetector _engineDetector = EngineModeDetector();
  final PageController _vehiclePageController = PageController();

  List<VehicleProfile> _vehicles = VehicleProfile.defaults();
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
  String? _lastDiagJson;
  String? _lastDtcReport;

  VehicleProfile get _vehicle => _vehicles[_selectedIndex];

  bool get _isCurrentVehicleConnected =>
      _client.isConnected &&
      (_vehicle.bleDeviceId == null ||
          _client.connectedDevice?.remoteId.str.toUpperCase() ==
              _vehicle.bleDeviceId!.toUpperCase());

  @override
  void initState() {
    super.initState();
    _client = WicanBleHttpClient(onLog: _appendLog);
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

    _bootstrapState();
  }

  Future<void> _bootstrapState() async {
    final loaded = await _storage.loadVehicles();
    final idx = await _storage.loadSelectedIndex(loaded.length);
    final autoDisc = await _storage.loadAutoDisconnect();
    final settings = await _storage.loadDriveSettings();
    if (!mounted) return;
    setState(() {
      _vehicles = loaded;
      _selectedIndex = idx;
      _autoDisconnect = autoDisc;
      _settings = settings;
    });
    if (_vehiclePageController.hasClients && idx != 0) {
      _vehiclePageController.jumpToPage(idx);
    }
    if (_vehicle.proximity.enabled && _vehicle.bleDeviceId != null) {
      await _coordinator.startOrUpdate(_vehicle);
    }
  }

  @override
  void dispose() {
    unawaited(_wakelock.setEnabled(false));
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
    if (type == 'proximity_status') {
      final msg = data['message'] as String?;
      final rssi = data['rssi'] as int?;
      setState(() {
        _proximityBanner = msg;
        if (rssi != null) _vehicle.lastRssi = rssi;
      });
    } else if (type == 'script_triggered') {
      final summary = (data['summary'] as String?) ?? 'Auto-unlock executed';
      final ok = (data['ok'] as bool?) ?? true;
      _appendLog('BG: $summary');
      _setToast(summary, ok: ok);
      if (ok) _triggerLightFlash();
    }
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
    _appendLog('Scanning FFF0 for ${_vehicle.name}...');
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
    } else if (rssi != null) {
      setState(() => _vehicle.lastRssi = rssi);
    }

    _setToast('Connected to ${_vehicle.name}');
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

  Future<void> _switchVehicle(int index, {bool animatePage = true}) async {
    if (index == _selectedIndex || index < 0 || index >= _vehicles.length) return;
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
      _lastDtcReport = null;
    });
    if (animatePage && _vehiclePageController.hasClients) {
      _vehiclePageController.animateToPage(
        index,
        duration: const Duration(milliseconds: 280),
        curve: Curves.easeOutCubic,
      );
    }
    _telemetry.resetSession();
    await _storage.saveSelectedIndex(index);
    await _coordinator.startOrUpdate(_vehicle);
  }

  Future<void> _refreshTelemetrySilent() async {
    if (!_client.isConnected) return;
    final vbat = await _client.readBatteryVoltage();
    if (vbat != null && mounted) {
      setState(() => _vehicle.lastVoltage = vbat);
    }
  }

  Future<void> _runBerryScript(
    String scriptName, {
    String? actionId,
    String? label,
  }) async {
    if (_busy) return;

    if (!_isCurrentVehicleConnected) {
      if (_vehicle.bleDeviceId == null) {
        _setToast('Pair WiCAN PRO first', ok: false);
        _openBluetoothSheet();
        return;
      }
      if (!await _ensurePermissions()) return;
    }

    final wasPolling = _telemetry.isPolling && !_telemetry.isSimulating;
    if (wasPolling) _telemetry.stop();

    await HapticFeedback.mediumImpact();
    setState(() {
      _busy = true;
      _runningActionId = actionId ?? scriptName;
    });

    try {
      if (!_isCurrentVehicleConnected) {
        final device = BluetoothDevice.fromId(_vehicle.bleDeviceId!);
        await _client.connect(device);
      }

      final res = await _client.runBerryScript(scriptName);
      _setToast(
        res.isOk
            ? '${label ?? scriptName} sent (${res.latency.inMilliseconds} ms)'
            : '${label ?? scriptName} HTTP ${res.statusCode}',
        ok: res.isOk,
      );

      if (scriptName == 'veh_health_check') {
        setState(() {
          _lastDtcReport = res.isOk
              ? (res.bodyText.trim().isEmpty
                  ? 'Health check completed (check WiCAN script output / DTC log).'
                  : res.bodyText.trim())
              : 'Health check failed (HTTP ${res.statusCode})';
        });
      }

      if (res.isOk) {
        _triggerLightFlash();
        final keepAlive =
            _activeView == _ActiveView.driveCockpit || _activeView == _ActiveView.sensorsMatrix;
        if (_autoDisconnect && !keepAlive) {
          await Future.delayed(const Duration(milliseconds: 250));
          await _client.disconnect();
        }
      }
    } catch (e) {
      _appendLog('Script "$scriptName" error: $e');
      _setToast('Failed: $scriptName', ok: false);
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _runningActionId = null;
        });
      }
      if (wasPolling && _isCurrentVehicleConnected) {
        _syncTelemetryAndWakelock();
      }
    }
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
        setState(() => _vehicles.add(newVehicle));
        await _storage.saveVehicles(_vehicles);
        await _switchVehicle(_vehicles.length - 1);
      },
      onEditVehicle: (index, updated) async {
        setState(() => _vehicles[index] = updated);
        await _storage.saveVehicles(_vehicles);
        if (index == _selectedIndex) {
          await _coordinator.startOrUpdate(updated);
        }
      },
      onDeleteVehicle: (index) async {
        if (_vehicles.length <= 1) return;
        setState(() {
          _vehicles.removeAt(index);
          if (_selectedIndex >= _vehicles.length) {
            _selectedIndex = _vehicles.length - 1;
          }
        });
        await _storage.saveVehicles(_vehicles);
        await _storage.saveSelectedIndex(_selectedIndex);
        await _coordinator.startOrUpdate(_vehicle);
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
          _setToast('Connect failed: $e', ok: false);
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
        await _coordinator.stop();
      },
    );
  }

  void _openSafetyProximitySheet() {
    showSafetyProximitySheet(
      context: context,
      vehicle: _vehicle,
      onSaveConfig: (newCfg) async {
        if (newCfg.enabled) {
          final ok = await _ensurePermissions(forForegroundService: true);
          if (!ok) return;
        }
        final updated = _vehicle.copyWith(proximity: newCfg);
        _replaceCurrentVehicle(updated);
        await _coordinator.startOrUpdate(updated);
      },
      onForceArmTest: () {
        unawaited(_coordinator.forceArmForTesting());
        _setToast('Walk-up guard armed for driveway test');
      },
    );
  }

  Future<void> _openScriptsSheet() async {
    if (_isCurrentVehicleConnected) await _fetchScripts();
    if (!mounted) return;
    await showBerryScriptsSheet(
      context: context,
      vehicle: _vehicle,
      connected: _isCurrentVehicleConnected,
      installedScripts: _installedScripts,
      onRunScript: (name) => _runBerryScript(name, label: name),
    );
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

  // ---------- TESLA-AUTHENTIC HOME BUILDING BLOCKS ----------

  Widget _buildTeslaTopHeader() {
    final connected = _isCurrentVehicleConnected;
    final proximityOn = _vehicle.proximity.enabled;
    final coolant = _snapshot?[CanonicalSensor.coolantTempC];

    return Padding(
      padding: const EdgeInsets.fromLTRB(22, 14, 14, 4),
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
                      Text(
                        _vehicle.name,
                        style: const TextStyle(
                          fontSize: 27,
                          fontWeight: FontWeight.w600,
                          letterSpacing: -0.6,
                        ),
                      ),
                      const SizedBox(width: 4),
                      const Icon(Icons.keyboard_arrow_down, color: Colors.white54, size: 22),
                    ],
                  ),
                  const SizedBox(height: 3),
                  Row(
                    children: [
                      Icon(
                        Icons.battery_std_rounded,
                        size: 14,
                        color: connected ? const Color(0xFF22C55E) : Colors.white38,
                      ),
                      const SizedBox(width: 3),
                      Text(
                        _vehicle.lastVoltage != null
                            ? '${_vehicle.lastVoltage!.toStringAsFixed(1)} V'
                            : (connected ? 'Awake' : 'Parked'),
                        style: const TextStyle(
                          fontSize: 13,
                          color: Colors.white60,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                      if (coolant != null) ...[
                        const Text('  •  ', style: TextStyle(color: Colors.white24)),
                        Text(
                          '${coolant.formattedValue(_settings.units)}${coolant.displayUnit(_settings.units)}',
                          style: const TextStyle(fontSize: 13, color: Colors.white60),
                        ),
                      ],
                      const Text('  •  ', style: TextStyle(color: Colors.white24)),
                      Text(
                        proximityOn
                            ? 'Walk-Up Armed'
                            : (connected ? 'BLE Connected' : 'Standby'),
                        style: TextStyle(
                          fontSize: 13,
                          color: proximityOn
                              ? const Color(0xFF22C55E)
                              : (connected ? const Color(0xFF38BDF8) : Colors.white38),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
          IconButton(
            tooltip: connected ? 'Disconnect BLE' : 'Connect BLE',
            onPressed: _busy ? null : (connected ? _disconnect : _connectCurrentVehicle),
            icon: Icon(
              connected ? Icons.bluetooth_connected : Icons.bluetooth_searching,
              size: 21,
              color: connected ? const Color(0xFF38BDF8) : Colors.white54,
            ),
          ),
          IconButton(
            tooltip: 'Cockpit & Alert Settings',
            onPressed: _openDriveSettingsSheet,
            icon: const Icon(Icons.tune_rounded, size: 21, color: Colors.white54),
          ),
        ],
      ),
    );
  }

  Widget _buildHeroStageAndQuickControls() {
    final connected = _isCurrentVehicleConnected;
    final proximityOn = _vehicle.proximity.enabled;
    final quickActions = _vehicle.resolveQuickActions(_settings.quickControlIds);

    return Column(
      children: [
        if (!_vehicle.securityHardened)
          Padding(
            padding: const EdgeInsets.fromLTRB(22, 6, 22, 0),
            child: GestureDetector(
              onTap: _openBluetoothSheet,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
                decoration: BoxDecoration(
                  color: const Color.fromRGBO(245, 158, 11, 0.10),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(
                    color: const Color.fromRGBO(245, 158, 11, 0.30),
                  ),
                ),
                child: const Row(
                  children: [
                    Icon(Icons.security, size: 15, color: Color(0xFFFBBF24)),
                    SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'Replace factory BLE PIN (123456) & AP password before daily use',
                        style: TextStyle(fontSize: 11, color: Color(0xFFFDE68A)),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),

        // Swipeable Multi-Vehicle Hero Stage (Corolla LE <-> Honda Pilot)
        SizedBox(
          height: 185,
          child: PageView.builder(
            controller: _vehiclePageController,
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
                onLongPress: () => showVehicleEditorDialog(
                  context: context,
                  existing: v,
                  onSave: (updated) async {
                    setState(() => _vehicles[idx] = updated);
                    await _storage.saveVehicles(_vehicles);
                  },
                ),
                child: VehicleHeroStage(
                  bodyStyle: v.bodyStyle,
                  paintColor: v.paintColor,
                  connected: isSelected && connected,
                  proximityArmed: v.proximity.enabled,
                  flashLights: isSelected && _flashLights,
                ),
              );
            },
          ),
        ),

        // Subtle multi-vehicle pagination dots
        if (_vehicles.length > 1)
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: List.generate(_vehicles.length, (i) {
              final active = i == _selectedIndex;
              return AnimatedContainer(
                duration: const Duration(milliseconds: 220),
                margin: const EdgeInsets.symmetric(horizontal: 3),
                width: active ? 14 : 5,
                height: 5,
                decoration: BoxDecoration(
                  color: active ? Colors.white70 : Colors.white24,
                  borderRadius: BorderRadius.circular(3),
                ),
              );
            }),
          ),

        const SizedBox(height: 10),

        // Subtle Connect Pill (if unpaired) or Toast / Proximity status
        if (!connected && _vehicle.bleDeviceId == null)
          OutlinedButton.icon(
            onPressed: _busy ? null : _openBluetoothSheet,
            style: OutlinedButton.styleFrom(
              foregroundColor: Colors.white,
              side: const BorderSide(color: Colors.white24),
              shape: const StadiumBorder(),
            ),
            icon: const Icon(Icons.bluetooth, size: 15),
            label: Text('Pair ${_vehicle.name} WiCAN PRO'),
          ),
        if (_statusToast != null)
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Text(
              _statusToast!,
              style: TextStyle(
                fontSize: 12,
                color: _statusToastOk ? Colors.white60 : Colors.redAccent,
              ),
            ),
          ),
        if (_proximityBanner != null && proximityOn)
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Text(
              _proximityBanner!,
              style: const TextStyle(
                fontSize: 11,
                color: Color(0xFF86EFAC),
                fontFamily: 'monospace',
              ),
            ),
          ),

        const SizedBox(height: 22),

        // Tesla Signature Monochrome Quick Controls Bar (Long-press bar to customize)
        GestureDetector(
          onLongPress: _openQuickControlsCustomizer,
          behavior: HitTestBehavior.translucent,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 20),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceEvenly,
              children: quickActions.map((action) {
                final isRunning = _runningActionId == action.id;
                final canTrigger = _vehicle.bleDeviceId != null && !_busy;
                final isPanic = action.id == 'panic';

                return Column(
                  children: [
                    Material(
                      color: const Color(0xFF141518),
                      shape: const CircleBorder(),
                      child: InkWell(
                        customBorder: const CircleBorder(),
                        onTap: !canTrigger
                            ? null
                            : action.requireLongPress
                                ? () => _setToast(
                                    'Hold ${action.label} to trigger safely')
                                : () => _runBerryScript(
                                      action.scriptName,
                                      actionId: action.id,
                                      label: action.label,
                                    ),
                        onLongPress: (!canTrigger || !action.requireLongPress)
                            ? _openQuickControlsCustomizer
                            : () => _runBerryScript(
                                  action.scriptName,
                                  actionId: action.id,
                                  label: action.label,
                                ),
                        child: Container(
                          width: quickActions.length >= 5 ? 54 : 60,
                          height: quickActions.length >= 5 ? 54 : 60,
                          alignment: Alignment.center,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            border: Border.all(
                              color: isPanic && canTrigger
                                  ? const Color.fromRGBO(239, 68, 68, 0.35)
                                  : (canTrigger
                                      ? const Color.fromRGBO(255, 255, 255, 0.12)
                                      : const Color.fromRGBO(255, 255, 255, 0.04)),
                            ),
                          ),
                          child: isRunning
                              ? const SizedBox(
                                  width: 20,
                                  height: 20,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                    color: Colors.white,
                                  ),
                                )
                              : Icon(
                                  action.icon,
                                  size: 24,
                                  color: canTrigger
                                      ? (isPanic ? const Color(0xFFFCA5A5) : Colors.white)
                                      : Colors.white24,
                                ),
                        ),
                      ),
                    ),
                    const SizedBox(height: 7),
                    Text(
                      action.label,
                      style: TextStyle(
                        fontSize: 11,
                        color: canTrigger ? Colors.white60 : Colors.white24,
                      ),
                    ),
                  ],
                );
              }).toList(),
            ),
          ),
        ),
        const SizedBox(height: 6),
        GestureDetector(
          onTap: _openQuickControlsCustomizer,
          child: const Text(
            'Long-press to customize controls',
            style: TextStyle(fontSize: 10, color: Colors.white24),
          ),
        ),
        const SizedBox(height: 18),
      ],
    );
  }

  Widget _buildTeslaMenuList() {
    final proximityOn = _vehicle.proximity.enabled;
    final sensorCount = _snapshot?.sensors.length ?? 0;

    return Column(
      children: [
        const Divider(height: 1),
        _buildTeslaRow(
          icon: Icons.speed_rounded,
          iconColor: const Color(0xFF38BDF8),
          title: 'Drive Cockpit',
          subtitle: _telemetry.isSimulating
              ? 'Simulator active • Gauges, Thermal & 0–60'
              : (_snapshot?.isEngineRunning == true
                  ? '${TelemetryUnits.convertValue(_snapshot!.speedKmh ?? 0, "km/h", _settings.units).round()} ${_settings.units == UnitSystem.imperial ? "MPH" : "KM/H"} • Live Telemetry'
                  : 'Coolant, CVT, RPM, 0–60 Timer & Landscape Dash'),
          onTap: () => _setActiveView(_ActiveView.driveCockpit),
        ),
        const Divider(height: 1, indent: 60),
        _buildTeslaRow(
          icon: Icons.sensors_rounded,
          title: 'Sensors & Health',
          subtitle: sensorCount > 0
              ? '$sensorCount live OBD-II sensors • DTC Health Scan'
              : 'Full AutoPID sensor matrix & Check Engine DTC scan',
          onTap: () => _setActiveView(_ActiveView.sensorsMatrix),
        ),
        const Divider(height: 1, indent: 60),
        _buildTeslaRow(
          icon: Icons.shield_outlined,
          iconColor: proximityOn ? const Color(0xFF22C55E) : Colors.white70,
          title: 'Walk-Up & Security',
          subtitle: proximityOn
              ? 'Armed • Doorstep ${_vehicle.proximity.unlockRssiDbm} dBm • ${_vehicle.proximity.awayCooldownSeconds}s cooldown'
              : 'Purse RSSI calibration, Away Cooldown & Tap-to-Confirm',
          onTap: _openSafetyProximitySheet,
        ),
        const Divider(height: 1, indent: 60),
        _buildTeslaRow(
          icon: Icons.code_rounded,
          title: 'Controls & Berry Scripts',
          subtitle: 'Run veh_* scripts, Panic alarm & quick commands',
          onTap: _openScriptsSheet,
        ),
        const Divider(height: 1, indent: 60),
        _buildTeslaRow(
          icon: Icons.bluetooth_connected_rounded,
          title: 'WiCAN Adapter & Diagnostics',
          subtitle: _vehicle.bleDeviceName != null
              ? '${_vehicle.bleDeviceName} • BLE pairing & frame logs'
              : 'Not paired yet • Tap to pair WiCAN PRO',
          onTap: _openBluetoothSheet,
          trailingExtra: IconButton(
            tooltip: 'BLE Frame Diagnostics',
            onPressed: _openDiagnosticsSheet,
            icon: const Icon(Icons.terminal_rounded, size: 18, color: Colors.white38),
          ),
        ),
        const Divider(height: 1, indent: 60),
        _buildTeslaRow(
          icon: Icons.tune_rounded,
          title: 'Cockpit Settings & Alerts',
          subtitle:
              '${_settings.units == UnitSystem.imperial ? "°F/MPH" : "°C/KMH"} • ${_settings.autoSwitchToDriveOnStart ? "Auto-Drive ON" : "Auto-Drive OFF"} • ${_settings.keepScreenAwakeInDrive ? "Awake ON" : "Awake OFF"}',
          onTap: _openDriveSettingsSheet,
        ),
        const SizedBox(height: 20),
      ],
    );
  }

  Widget _buildTeslaRow({
    required IconData icon,
    required String title,
    required String subtitle,
    required VoidCallback onTap,
    Color? iconColor,
    Widget? trailingExtra,
  }) {
    return ListTile(
      contentPadding: const EdgeInsets.symmetric(horizontal: 22, vertical: 7),
      leading: Icon(icon, color: iconColor ?? Colors.white70, size: 22),
      title: Text(title, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w500)),
      subtitle: Text(
        subtitle,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: const TextStyle(fontSize: 12, color: Colors.white38),
      ),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          ?trailingExtra,
          const Icon(Icons.chevron_right, color: Colors.white24),
        ],
      ),
      onTap: onTap,
    );
  }

  Widget _buildHomeBody() {
    return LayoutBuilder(
      builder: (ctx, constraints) {
        // Tesla App 4.62 large-screen / landscape split: left menu + right car stage
        if (constraints.maxWidth >= 720) {
          return Row(
            children: [
              SizedBox(
                width: 360,
                child: Column(
                  children: [
                    _buildTeslaTopHeader(),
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

        // Authentic single-scroll Tesla Mobile Home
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
              Text(
                '${_vehicle.name} Sensors',
                style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w600),
              ),
              const Spacer(),
              IconButton(
                tooltip: 'BLE Diagnostics',
                onPressed: _openDiagnosticsSheet,
                icon: const Icon(Icons.terminal_rounded, size: 19, color: Colors.white60),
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
            lastDtcReport: _lastDtcReport,
            onRunHealthScan: () => _runBerryScript(
              'veh_health_check',
              actionId: 'dtc_scan',
              label: 'DTC Health Scan',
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
        body: SafeArea(child: body),
      ),
    );

    return Platform.isAndroid ? WithForegroundTask(child: scaffold) : scaffold;
  }
}
