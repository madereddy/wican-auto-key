import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';

import '../models/vehicle_profile.dart';

/// Dart interface to `ios/Runner/WicanIosProximityBridge.swift`.
class IosProximityBridge {
  static const String methodChannelName = 'com.local.wican/ios_proximity';
  static const String eventChannelName = 'com.local.wican/ios_proximity_events';

  final MethodChannel _methodChannel;
  final EventChannel _eventChannel;

  IosProximityBridge({
    MethodChannel? methodChannel,
    EventChannel? eventChannel,
  })  : _methodChannel = methodChannel ?? const MethodChannel(methodChannelName),
        _eventChannel = eventChannel ?? const EventChannel(eventChannelName);

  Stream<Map<String, dynamic>> get events =>
      _eventChannel.receiveBroadcastStream().map((event) {
        if (event is Map) {
          return Map<String, dynamic>.from(event);
        }
        return <String, dynamic>{};
      });

  /// Hands iOS EVERY paired car (including `enabled: false` ones, so a disable
  /// is persisted natively) and which one is selected in the UI (the default
  /// target for App Intents when no car is clearly in range).
  Future<bool> configure(
    List<VehicleProfile> vehicles, {
    String? selectedVehicleId,
  }) async {
    final ok = await _methodChannel.invokeMethod<bool>(
      'configureProximity',
      {
        // The native side only uses `name` to title notifications, so it gets
        // the nickname when there is one (two "2015 Toyota Corolla"s stay apart).
        'vehiclesJson': jsonEncode(
            vehicles.map((v) => {...v.toJson(), 'name': v.displayName}).toList()),
        'selectedVehicleId': ?selectedVehicleId,
      },
    );
    return ok ?? false;
  }

  Future<void> stop() async {
    await _methodChannel.invokeMethod<bool>('stopProximity');
  }

  Future<void> forceArmForTesting({String? vehicleId}) async {
    await _methodChannel.invokeMethod<bool>(
      'forceArmForTesting',
      vehicleId == null ? null : {'vehicleId': vehicleId},
    );
  }

  /// The Flutter UI sent a lock / unlock that succeeded (see
  /// `WicanIosProximityBridge.noteLockCommand`).
  Future<void> noteLockCommand({
    required bool locked,
    required String vehicleId,
  }) async {
    await _methodChannel.invokeMethod<bool>(
      'noteLockCommand',
      {'locked': locked, 'vehicleId': vehicleId},
    );
  }

  Future<Map<String, dynamic>> getStatus() async {
    final res = await _methodChannel.invokeMethod<Map<dynamic, dynamic>>('getStatus');
    return res == null ? <String, dynamic>{} : Map<String, dynamic>.from(res);
  }

  Future<Map<String, dynamic>> runScriptNative(
    String scriptName, {
    bool checkVoltage = false,
    String? vehicleId,
  }) async {
    final res = await _methodChannel.invokeMethod<Map<dynamic, dynamic>>(
      'runScriptNative',
      {
        'scriptName': scriptName,
        'checkVoltage': checkVoltage,
        'vehicleId': ?vehicleId,
      },
    );
    return res == null ? <String, dynamic>{} : Map<String, dynamic>.from(res);
  }
}
