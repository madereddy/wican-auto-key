import 'dart:async';
import 'dart:io';

import 'package:flutter_foreground_task/flutter_foreground_task.dart';

import '../models/vehicle_profile.dart';
import 'ios_proximity_bridge.dart';
import 'proximity_foreground_service.dart';

/// Unified cross-platform proximity service coordinator.
///
/// Routes background walk-up proximity to:
/// - **Android:** `ProximityServiceController` (`flutter_foreground_task` connectedDevice FGS)
/// - **iOS:** `IosProximityBridge` (native Swift `CBCentralManager` + State Restoration)
class ProximityCoordinator {
  final bool _isIos;
  final bool _isAndroid;
  final IosProximityBridge _iosBridge;
  final Future<bool> Function(VehicleProfile) _androidStartOrUpdate;
  final Future<void> Function() _androidStop;
  final void Function() _androidForceArm;
  final Future<void> Function({required bool locked}) _androidLockCommanded;

  StreamSubscription<Map<String, dynamic>>? _iosEventSub;
  void Function(Object data)? _androidCallback;

  ProximityCoordinator({
    bool? isIosOverride,
    bool? isAndroidOverride,
    IosProximityBridge? iosBridge,
    Future<bool> Function(VehicleProfile)? androidStartOrUpdate,
    Future<void> Function()? androidStop,
    void Function()? androidForceArm,
    Future<void> Function({required bool locked})? androidLockCommanded,
  })  : _isIos = isIosOverride ?? Platform.isIOS,
        _isAndroid = isAndroidOverride ?? Platform.isAndroid,
        _iosBridge = iosBridge ?? IosProximityBridge(),
        _androidStartOrUpdate = androidStartOrUpdate ?? ProximityServiceController.startOrUpdate,
        _androidStop = androidStop ?? ProximityServiceController.stop,
        _androidForceArm = androidForceArm ?? ProximityServiceController.sendForceArm,
        _androidLockCommanded =
            androidLockCommanded ?? ProximityServiceController.sendLockCommanded;

  bool get isIos => _isIos;
  bool get isAndroid => _isAndroid;

  void listenEvents(void Function(Map<String, dynamic> event) onEvent) {
    if (_isIos) {
      _iosEventSub?.cancel();
      _iosEventSub = _iosBridge.events.listen(
        onEvent,
        onError: (_) {},
      );
    } else if (_isAndroid) {
      _androidCallback = (Object data) {
        if (data is Map) {
          onEvent(Map<String, dynamic>.from(data));
        }
      };
      FlutterForegroundTask.addTaskDataCallback(_androidCallback!);
    }
  }

  void dispose() {
    _iosEventSub?.cancel();
    _iosEventSub = null;
    if (_androidCallback != null) {
      FlutterForegroundTask.removeTaskDataCallback(_androidCallback!);
      _androidCallback = null;
    }
  }

  Future<bool> startOrUpdate(VehicleProfile vehicle) async {
    if (_isIos && vehicle.bleDeviceId != null) {
      // Always hand iOS the full config, including `enabled: false`. The native
      // bridge persists it, so a disable survives app relaunch / CoreBluetooth
      // state restoration, and App Intents (Siri, Action Button, Control
      // Center) still know which WiCAN PRO to talk to.
      final ok = await _iosBridge.configure(vehicle);
      return ok && vehicle.proximity.enabled;
    }
    if (vehicle.bleDeviceId == null || !vehicle.proximity.enabled) {
      await stop();
      return false;
    }
    if (_isIos) {
      return _iosBridge.configure(vehicle);
    }
    if (_isAndroid) {
      return _androidStartOrUpdate(vehicle);
    }
    return false;
  }

  Future<void> stop() async {
    if (_isIos) {
      await _iosBridge.stop();
    } else if (_isAndroid) {
      await _androidStop();
    }
  }

  /// The app itself sent a lock (`locked: true`) or unlock that succeeded.
  /// Lets the background guard arm / cancel walk-away relock and swap its
  /// "Lock me in" action. No-op when the guard is not running.
  Future<void> notifyLockCommanded({required bool locked}) async {
    try {
      if (_isIos) {
        await _iosBridge.noteLockCommand(locked: locked);
      } else if (_isAndroid) {
        await _androidLockCommanded(locked: locked);
      }
    } catch (_) {
      // Best effort: the command itself already succeeded.
    }
  }

  Future<void> forceArmForTesting() async {
    if (_isIos) {
      await _iosBridge.forceArmForTesting();
    } else if (_isAndroid) {
      _androidForceArm();
    }
  }
}
