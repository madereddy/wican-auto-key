import 'dart:async';
import 'dart:io';

import 'package:flutter_foreground_task/flutter_foreground_task.dart';

import '../models/vehicle_profile.dart';
import 'ios_proximity_bridge.dart';
import 'multi_vehicle_proximity_router.dart';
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
  final Future<bool> Function(List<VehicleProfile>) _androidSyncVehicles;
  final Future<void> Function() _androidStop;
  final void Function(String? vehicleId) _androidForceArm;
  final Future<void> Function({required bool locked, required String vehicleId})
      _androidLockCommanded;

  StreamSubscription<Map<String, dynamic>>? _iosEventSub;
  void Function(Object data)? _androidCallback;

  ProximityCoordinator({
    bool? isIosOverride,
    bool? isAndroidOverride,
    IosProximityBridge? iosBridge,
    Future<bool> Function(List<VehicleProfile>)? androidSyncVehicles,
    Future<void> Function()? androidStop,
    void Function(String? vehicleId)? androidForceArm,
    Future<void> Function({required bool locked, required String vehicleId})?
        androidLockCommanded,
  })  : _isIos = isIosOverride ?? Platform.isIOS,
        _isAndroid = isAndroidOverride ?? Platform.isAndroid,
        _iosBridge = iosBridge ?? IosProximityBridge(),
        _androidSyncVehicles = androidSyncVehicles ?? ProximityServiceController.syncVehicles,
        _androidStop = androidStop ?? ProximityServiceController.stop,
        _androidForceArm = androidForceArm ??
            ((String? id) => ProximityServiceController.sendForceArm(vehicleId: id)),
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

  /// Syncs EVERY paired car to the background walk-up guard (the guard watches
  /// all cars with proximity enabled, not just the selected one).
  ///
  /// [selectedVehicleId] is the car currently selected in the UI; iOS uses it
  /// as the App Intent target when no car is clearly in range.
  ///
  /// Returns `true` if at least one car is being watched.
  Future<bool> syncVehicles(
    List<VehicleProfile> vehicles, {
    String? selectedVehicleId,
  }) async {
    final paired = vehicles.where((v) => v.bleDeviceId != null).toList();
    if (_isIos) {
      if (paired.isEmpty) {
        await _iosBridge.stop();
        return false;
      }
      // Always hand iOS the full config, including `enabled: false`. The native
      // bridge persists it, so a disable survives app relaunch / CoreBluetooth
      // state restoration, and App Intents (Siri, Action Button, Control
      // Center) still know which WiCAN PRO to talk to.
      final ok = await _iosBridge.configure(paired, selectedVehicleId: selectedVehicleId);
      return ok && paired.any((v) => v.proximity.enabled);
    }
    final eligible = vehicles.where(MultiVehicleProximityRouter.isEligible).toList();
    if (eligible.isEmpty) {
      await stop();
      return false;
    }
    if (_isAndroid) {
      return _androidSyncVehicles(eligible);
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
  Future<void> notifyLockCommanded({
    required bool locked,
    required String vehicleId,
  }) async {
    try {
      if (_isIos) {
        await _iosBridge.noteLockCommand(locked: locked, vehicleId: vehicleId);
      } else if (_isAndroid) {
        await _androidLockCommanded(locked: locked, vehicleId: vehicleId);
      }
    } catch (_) {
      // Best effort: the command itself already succeeded.
    }
  }

  /// Arms one car (default: the selected one) for driveway testing.
  Future<void> forceArmForTesting({String? vehicleId}) async {
    if (_isIos) {
      await _iosBridge.forceArmForTesting(vehicleId: vehicleId);
    } else if (_isAndroid) {
      _androidForceArm(vehicleId);
    }
  }
}
