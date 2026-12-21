// SPDX-License-Identifier: MPL-2.0
//
// Reads the WiCAN's OWN Bluetooth security state instead of trusting the
// user's "I changed the PIN" checkbox. A paired phone is an admin over
// Bluetooth (it can upload Berry scripts that skip every check in this repo),
// so who can pair is the real lock on the car.
//
// Sources (docs.meatpi.com, WiCAN PRO, firmware >= 6.0.0-beta.18):
// * GET /api/ble: `secured` (paired and authenticated), `passkey_factory`
//   (the stored passkey is still 123456), `pairing_window_s` (0 = pairing
//   always open), `pairing_enabled` / `pairing_left_s`, `pair_failed`.
//   Over Bluetooth, a WiCAN still on the factory passkey answers 401.
// * GET /api/settings/ble_manager: `sc_only` (refuse legacy pairing),
//   `bonding` (off = no pairing window at all).
//
// Privacy: only the named fields are read. The settings document may hold the
// passkey itself: it is never kept, logged or shown.
//
// Pure Dart (test/ble_security_check_test.dart).
import 'dart:convert';

enum BleSecurityVerdict {
  /// Everything the WiCAN reports is as it should be.
  hardened,

  /// At least one confirmed weakness ([BleSecurityReport.issues]).
  weak,

  /// Could not read it (old firmware, error): fall back to the checklist.
  unknown,
}

class BleSecurityReport {
  final BleSecurityVerdict verdict;

  /// One plain line per weakness, worst first.
  final List<String> issues;

  /// What could not be checked (not a weakness by itself).
  final List<String> notes;

  const BleSecurityReport(this.verdict, {this.issues = const [], this.notes = const []});

  bool get weak => verdict == BleSecurityVerdict.weak;
}

Map<String, dynamic>? _jsonMap(String body) {
  try {
    final j = jsonDecode(body);
    return j is Map<String, dynamic> ? j : null;
  } catch (_) {
    return null;
  }
}

/// [bleStatus]/[bleBody]: the answer to `GET /api/ble`. [managerStatus] /
/// [managerBody]: `GET /api/settings/ble_manager`, or null when not read.
BleSecurityReport evaluateBleSecurity({
  required int bleStatus,
  required String bleBody,
  int? managerStatus,
  String? managerBody,
}) {
  final issues = <String>[];
  final notes = <String>[];

  if (bleStatus == 401) {
    // Over a paired link, 401 means the factory passkey (firmware >= beta.18)
    // or a firmware up to beta.17 with an admin password set.
    return const BleSecurityReport(BleSecurityVerdict.weak, issues: [
      'WiCAN still uses the factory Bluetooth passkey (123456), or runs firmware '
          'older than 6.0.0-beta.18. Set your own passkey and update the firmware.',
    ]);
  }
  final ble = bleStatus >= 200 && bleStatus < 300 ? _jsonMap(bleBody) : null;
  if (ble == null) {
    return const BleSecurityReport(BleSecurityVerdict.unknown,
        notes: ['Could not read the WiCAN Bluetooth status (GET /api/ble).']);
  }

  if (ble['passkey_factory'] == true) {
    issues.add('WiCAN still uses the factory Bluetooth passkey (123456): set your own.');
  }
  if (ble['secured'] == false) {
    issues.add('This Bluetooth link is not paired and authenticated.');
  }
  final window = ble['pairing_window_s'];
  if (window is num && window == 0) {
    issues.add('Pairing is always open (pairing window 0): anyone in range can try '
        'passkeys. Set a pairing window (default 5 minutes).');
  }
  if (!ble.containsKey('passkey_factory') && !ble.containsKey('pairing_window_s')) {
    issues.add('WiCAN firmware is older than 6.0.0-beta.18 (no pairing window, no '
        'lockout after wrong passkeys). Update the firmware.');
  }
  final failed = ble['pair_failed'];
  if (failed is num && failed >= 3) {
    // Not a setting, but worth knowing: someone tried to pair and failed.
    notes.add('${failed.toInt()} failed pairing attempts in a row were recorded on this WiCAN.');
  }

  final mgr = managerStatus != null && managerStatus >= 200 && managerStatus < 300 && managerBody != null
      ? _jsonMap(managerBody)
      : null;
  if (mgr == null) {
    notes.add('Could not read the Bluetooth settings (sc_only, bonding).');
  } else {
    if (mgr['sc_only'] == false) {
      issues.add('Secure Connections only is OFF: a phone may pair with the weaker '
          'legacy method. Turn sc_only on.');
    }
    if (mgr['bonding'] == false) {
      issues.add('Bonding is OFF: the passkey is asked on every connect and there is '
          'no pairing window. Turn bonding on.');
    }
  }

  if (issues.isNotEmpty) return BleSecurityReport(BleSecurityVerdict.weak, issues: issues, notes: notes);
  return BleSecurityReport(BleSecurityVerdict.hardened, notes: notes);
}
