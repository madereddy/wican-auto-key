// SPDX-License-Identifier: MPL-2.0
import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:wican_auto_key/protocol/wican_connect_error.dart';

void main() {
  test('a failed bond explains how to open pairing', () {
    final m = describeConnectError(const WicanPairingException('bond failed'));
    expect(m, startsWith('Pairing failed.'));
    expect(m, contains(kOpenPairingHint));
    expect(m, contains('forget the WiCAN'));
  });

  test('a bond timeout is a pairing problem, not "out of range"', () {
    final m = describeConnectError(WicanPairingException(TimeoutException('bond')));
    expect(m, startsWith('Pairing failed.'));
  });

  test('a stale pairing says to forget the device', () {
    for (final e in ['Encryption is insufficient.', 'GATT_INSUFFICIENT_AUTHENTICATION', 'Peer removed pairing information']) {
      expect(describeConnectError(Exception(e)), contains('Forget the WiCAN'), reason: e);
    }
  });

  test('a connect timeout points at range, other phones and sleep', () {
    for (final e in <Object>[TimeoutException('connect'), Exception('Timed out after 15s')]) {
      expect(describeConnectError(e), contains('Move closer'));
    }
  });

  test('a dropped link covers both closed pairing and range', () {
    for (final e in ['Device is disconnected', 'device is not connected']) {
      final m = describeConnectError(Exception(e));
      expect(m, contains(kOpenPairingHint));
      expect(m, contains('move closer'));
    }
  });

  test('anything else keeps the original error', () {
    expect(describeConnectError(StateError('FFF3 not found')), contains('FFF3 not found'));
  });
}
