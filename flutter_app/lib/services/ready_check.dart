// SPDX-License-Identifier: MPL-2.0
//
// "Is my WiCAN ready?": reads the WiCAN's own status pages and says, in plain
// words, what would stop lock/unlock or walk-up and which setting to change.
// Read-only: the app never changes a WiCAN setting.
//
// The CAN / sleep / Bluetooth rules are the ones in `settings_problems()` of
// tools/provision_wican.py: when one changes, change both. A field the
// firmware does not report is never judged.
//
// Pure Dart (test/ready_check_test.dart).
import 'dart:convert';

import '../models/pack_identity.dart';
import '../models/vehicle_capabilities.dart';
import 'vehicle_command_runner.dart' show LinkResponse;

const List<String> kReadyCheckPages = ['/api/can', '/api/sleep', '/api/ble', '/api/scripts'];

enum ReadyLevel { ok, warn, fix, unknown }

class ReadyItem {
  final String title;
  final ReadyLevel level;
  final String detail;

  /// Which setting to change, where; '' when there is nothing to do.
  final String fix;

  /// The app can fix it itself: Setup, Install Scripts.
  final bool installScripts;

  const ReadyItem(this.title, this.level, this.detail, [this.fix = '', this.installScripts = false]);
}

class ReadyReport {
  final List<ReadyItem> items;

  /// The WiCAN's own sleep voltage, when it reported one.
  final double? sleepVolts;

  const ReadyReport(this.items, {this.sleepVolts});

  int _count(ReadyLevel l) => items.where((i) => i.level == l).length;
  bool get canInstallScripts => items.any((i) => i.installScripts);
  bool get ready => _count(ReadyLevel.fix) == 0 && _count(ReadyLevel.unknown) == 0;

  String get headline {
    final fixes = _count(ReadyLevel.fix);
    if (fixes > 0) return fixes == 1 ? '1 thing to fix' : '$fixes things to fix';
    if (_count(ReadyLevel.unknown) > 0) return 'Could not check everything';
    return _count(ReadyLevel.warn) > 0 ? 'Ready, with a note' : 'Ready';
  }
}

Map<String, dynamic>? _json(LinkResponse? r) {
  if (r == null || !r.isOk) return null;
  try {
    final j = jsonDecode(r.bodyText);
    return j is Map<String, dynamic> ? j : null;
  } catch (_) {
    return null;
  }
}

const Map<String, String> _scriptNames = {
  'veh_lock': 'Lock',
  'veh_unlock': 'Unlock',
  'veh_unlock_safe': 'Walk-up unlock',
  'veh_trunk': 'Trunk',
  'veh_lights': 'Lights',
  'veh_horn': 'Horn',
  'veh_panic': 'Panic',
  'veh_health_check': 'Health scan',
  'veh_info': 'Identify scripts',
};

ReadyReport evaluateReady({
  required Map<String, LinkResponse> pages,
  required VehicleCapabilities caps,
  required PackIdentity identity,
}) {
  final sleep = _json(pages['/api/sleep']);
  final sleepV = sleep?['sleep_v'];
  return ReadyReport([
    _can(pages['/api/can']),
    _scripts(pages['/api/scripts'], caps, identity),
    _sleep(pages['/api/sleep']),
    _bluetooth(pages['/api/ble']),
  ], sleepVolts: sleep?['enabled'] != false && sleepV is num ? sleepV.toDouble() : null);
}

ReadyItem _unread(String title, LinkResponse? r) => r?.statusCode == 401
    ? ReadyItem(title, ReadyLevel.fix, 'The WiCAN refused to answer.',
        'It still has the factory Bluetooth passkey, or its firmware is too old. Set your own passkey and update it.')
    : ReadyItem(title, ReadyLevel.unknown, 'The WiCAN did not report this. Its firmware may be too old.');

const String _canFix = 'On the WiCAN\'s web page, open CAN Interface: turn it on, mode Normal, 500 kbit/s.';

ReadyItem _can(LinkResponse? r) {
  const title = 'Talking to the car';
  final can = _json(r);
  if (can == null) return _unread(title, r);
  ReadyItem fix(String why) => ReadyItem(title, ReadyLevel.fix, why, _canFix);
  if (can['enabled'] == false) return fix('CAN Interface is off (the factory setting), so nothing can be sent.');
  if (can['silent'] == true) return fix('CAN Interface is listen-only, so nothing can be sent.');
  if (can['baud_auto'] == true) {
    return fix('The CAN speed is Automatic. On a parked, quiet car the WiCAN then sends nothing.');
  }
  final kbps = can['baud_kbps'];
  if (kbps is num && kbps != 500) return fix('The CAN speed is $kbps kbit/s; these cars use 500.');
  if (can['state'] == 'mismatch') {
    return fix('The WiCAN sees car traffic it cannot read at this speed.');
  }
  return const ReadyItem(title, ReadyLevel.ok, 'CAN Interface is on and may send.');
}

ReadyItem _scripts(LinkResponse? r, VehicleCapabilities caps, PackIdentity identity) {
  const title = 'Car scripts';
  if (identity.isMismatch) {
    return ReadyItem(title, ReadyLevel.fix, 'The scripts on this WiCAN are for another car (${identity.detectedPack}).',
        'If it is plugged into this car, install the scripts for ${caps.displayName}.', true);
  }
  final page = _json(r);
  final list = page?['scripts'];
  if (page == null || list is! List) return _unread(title, r);
  if (page['enabled'] == false) {
    return const ReadyItem(title, ReadyLevel.fix, 'Berry scripting is off, so no button can work.',
        'On the WiCAN\'s web page, turn Berry scripts on.');
  }
  if (caps.isFallback) {
    return const ReadyItem(title, ReadyLevel.warn, 'This car has no script pack yet: live data only.');
  }
  final installed = {
    for (final s in list)
      if (s is String) s else if (s is Map && s['name'] is String) s['name'] as String,
  };
  final missing = [
    for (final s in kContractScripts)
      if (caps.statusOf(s).isUsable && !installed.contains(s)) _scriptNames[s] ?? s,
  ];
  if (missing.isNotEmpty) {
    return ReadyItem(title, ReadyLevel.fix, 'Not installed: ${missing.join(', ')}.',
        'Install them from this phone.', true);
  }
  final budget = page['max_runtime_ms'];
  if (budget is num && budget < 10000) {
    return ReadyItem(title, ReadyLevel.fix, 'Scripts are stopped after ${budget / 1000} s; they need 10 s.',
        'On the WiCAN\'s web page, set the script time limit to 10 seconds or more.');
  }
  return ReadyItem(title, ReadyLevel.ok,
      identity.state == PackIdentityState.match ? 'Installed, and they are for this car.' : 'Installed.');
}

ReadyItem _sleep(LinkResponse? r) {
  const title = 'Battery protection';
  final s = _json(r);
  if (s == null) return _unread(title, r);
  if (s['enabled'] == false) {
    return const ReadyItem(title, ReadyLevel.fix, 'Sleep is off: a parked WiCAN would drain the car\'s battery.',
        'On the WiCAN\'s web page, turn Sleep on at about 12.2 V.');
  }
  final v = s['sleep_v'];
  if (v is num && v > 12.4) {
    return ReadyItem(title, ReadyLevel.fix,
        'The WiCAN sleeps below $v V. A parked car rests lower than that, so walk-up would stop working.',
        'On the WiCAN\'s web page, set the sleep voltage to about 12.2 V.');
  }
  return ReadyItem(title, ReadyLevel.ok, v is num ? 'The WiCAN sleeps below $v V.' : 'Sleep is on.');
}

ReadyItem _bluetooth(LinkResponse? r) {
  const title = 'Bluetooth';
  final b = _json(r);
  if (b == null) return _unread(title, r);
  if (b['enabled'] == false) {
    return const ReadyItem(title, ReadyLevel.fix, 'The WiCAN reports Bluetooth off.',
        'On the WiCAN\'s web page, turn Bluetooth on.');
  }
  if (b['passkey_factory'] == true) {
    return const ReadyItem(title, ReadyLevel.fix, 'It still uses the factory passkey (123456): anyone nearby could pair.',
        'Set your own passkey on the WiCAN\'s web page, then pair this phone again.');
  }
  return const ReadyItem(title, ReadyLevel.ok, 'On, and not using the factory passkey.');
}
