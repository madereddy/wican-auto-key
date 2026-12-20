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

  Future<bool> configure(VehicleProfile vehicle) async {
    final ok = await _methodChannel.invokeMethod<bool>(
      'configureProximity',
      {'vehicleJson': jsonEncode(vehicle.toJson())},
    );
    return ok ?? false;
  }

  Future<void> stop() async {
    await _methodChannel.invokeMethod<bool>('stopProximity');
  }

  Future<void> forceArmForTesting() async {
    await _methodChannel.invokeMethod<bool>('forceArmForTesting');
  }

  /// The Flutter UI sent a lock / unlock that succeeded (see
  /// `WicanIosProximityBridge.noteLockCommand`).
  Future<void> noteLockCommand({required bool locked}) async {
    await _methodChannel.invokeMethod<bool>('noteLockCommand', {'locked': locked});
  }

  Future<Map<String, dynamic>> getStatus() async {
    final res = await _methodChannel.invokeMethod<Map<dynamic, dynamic>>('getStatus');
    return res == null ? <String, dynamic>{} : Map<String, dynamic>.from(res);
  }

  Future<Map<String, dynamic>> runScriptNative(
    String scriptName, {
    bool checkVoltage = false,
  }) async {
    final res = await _methodChannel.invokeMethod<Map<dynamic, dynamic>>(
      'runScriptNative',
      {
        'scriptName': scriptName,
        'checkVoltage': checkVoltage,
      },
    );
    return res == null ? <String, dynamic>{} : Map<String, dynamic>.from(res);
  }
}
