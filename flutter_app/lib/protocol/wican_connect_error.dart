// SPDX-License-Identifier: MPL-2.0
//
// Turns a failed connect into one line the driver can act on. Pairing rules
// from docs.meatpi.com (WiCAN PRO, Bluetooth LE, firmware >= 6.0.0-beta.18):
// a NEW phone pairs only while pairing is open (5 minutes by default), the
// first phone that pairs closes it, and repeated failures add a growing wait.
//
// Pure Dart (test/wican_connect_error_test.dart).
import 'dart:async';

/// The phone reached the WiCAN, but creating the Bluetooth bond failed.
class WicanPairingException implements Exception {
  final Object cause;
  const WicanPairingException(this.cause);

  @override
  String toString() => 'Pairing with the WiCAN failed ($cause)';
}

/// How to open pairing on the WiCAN; also shown in the pairing sheet.
const String kOpenPairingHint =
    'Press the WiCAN\'s button briefly (its LED breathes blue), then pair within 5 minutes. '
    'Pairing closes after each new phone, so press it again for the next one.';

String describeConnectError(Object error) {
  if (error is WicanPairingException) {
    return 'Pairing failed. $kOpenPairingHint '
        'If this phone was paired before, first forget the WiCAN in the phone\'s Bluetooth settings.';
  }
  final text = '$error'.toLowerCase();
  // The phone holds a bond the WiCAN no longer has (new passkey, factory
  // reset), or iOS was refused on the first encrypted access.
  if (text.contains('insufficient') || text.contains('removed pairing')) {
    return 'The WiCAN refused this phone\'s pairing. Forget the WiCAN in the phone\'s Bluetooth '
        'settings, then pair again. $kOpenPairingHint';
  }
  // With pairing closed the WiCAN hangs up before a passkey is asked for (this
  // is how iOS sees it), but walking out of range looks the same.
  if (text.contains('disconnected') || text.contains('not connected')) {
    return 'The WiCAN dropped the connection. If this phone is new to it: $kOpenPairingHint '
        'Otherwise move closer and try again.';
  }
  if (error is TimeoutException || text.contains('timed out') || text.contains('timeout')) {
    return 'The WiCAN did not answer. Move closer, disconnect any other phone from it (Bluetooth '
        'or its Wi-Fi), and check it is not asleep.';
  }
  return 'Could not connect to the WiCAN: $error';
}
