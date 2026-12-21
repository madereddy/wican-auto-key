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
