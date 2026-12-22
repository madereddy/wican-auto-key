// SPDX-License-Identifier: MPL-2.0
//
// Whether the phone is locked behind a PIN / pattern / password / biometric
// (Android KeyguardManager.isDeviceLocked). Registered in every Flutter
// engine, including flutter_foreground_task's background isolate, so the
// walk-up guard can refuse a lock-screen Unlock button press.
import 'package:flutter/services.dart';

class WicanDeviceLock {
  WicanDeviceLock._();

  static const MethodChannel channel = MethodChannel('wican_device_lock');

  /// true: locked behind a secure lock screen. false: unlocked, or no secure
  /// lock is set (nothing to protect). null: unknown (not Android, plugin
  /// missing, error) — callers that guard an unlock must treat null as locked.
  static Future<bool?> isDeviceLocked() async {
    try {
      return await channel.invokeMethod<bool>('isDeviceLocked');
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }
}

/// Android's rules for Bluetooth scans.
class WicanScanRules {
  WicanScanRules._();

  static bool? _needsLocation;

  /// Before Android 12 a scan finds nothing while the phone's Location switch
  /// is off. Later versions don't need it: BLUETOOTH_SCAN is declared
  /// `neverForLocation`. Unknown counts as needed.
  static Future<bool> needsLocationOn() async {
    final known = _needsLocation;
    if (known != null) return known;
    try {
      final sdk = await WicanDeviceLock.channel.invokeMethod<int>('sdkInt');
      if (sdk != null) return _needsLocation = sdk < 31;
    } on MissingPluginException {
      // Unknown.
    } on PlatformException {
      // Unknown.
    }
    return true;
  }
}

/// The walk-up guard's own notifications (Android only), on the same channel.
class WicanAlerts {
  WicanAlerts._();

  /// Posts a low-12 V warning as a separate notification [id] (tapping it
  /// opens the app). true: posted. false: notifications not allowed. null:
  /// not Android / plugin missing / error.
  static Future<bool?> showBatteryWarning({required int id, required String title, required String text}) async {
    try {
      return await WicanDeviceLock.channel
          .invokeMethod<bool>('showBatteryWarning', {'id': id, 'title': title, 'text': text});
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }
}
