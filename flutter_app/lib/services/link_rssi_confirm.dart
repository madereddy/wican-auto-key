// SPDX-License-Identifier: MPL-2.0
//
// Second proof of "at the doorstep" for the Android walk-up guard.
//
// The guard decides from scan adverts, and WiCAN PRO advertises from a
// rotating private address, so the router also matches an advert by its
// `WiC_<device id>` name. A name is plain text anyone can broadcast (it is
// also the WiCAN's Wi-Fi SSID): a cheap BLE dongle advertising that name at
// high power next to the phone would satisfy the engine while the real car is
// 30 m away across the lot, and the guard would then connect to the REAL car
// (by its bonded address) and unlock it. That breaks the doorstep invariant.
//
// So before a hands-free unlock the guard reads RSSI on the bonded, encrypted
// GATT link to the car it actually connected to (an impostor cannot answer
// for that link) and needs the average to meet the same doorstep threshold.
// iOS already decides only from link RSSI (readRSSI on the connected link).
// Fails closed: too few readings means no unlock.
//
// Pure Dart (test/link_rssi_confirm_test.dart).

import 'signal_distance.dart';

/// Android reports 127 when RSSI is unavailable; real values are negative.
bool _plausibleRssi(int v) => v < 0 && v >= -127;

class LinkRssiCheck {
  final bool confirmed;

  /// Average of the usable readings, or null when there were none.
  final int? averageDbm;

  /// One line for the guard's status / notification.
  final String reason;

  const LinkRssiCheck(this.confirmed, this.averageDbm, this.reason);
}

/// Readings taken by the guard after connecting (null = a read that failed).
const int kLinkRssiReadings = 3;
const int kLinkRssiMinUsable = 2;

LinkRssiCheck confirmDoorstepOnLink(List<int?> readings, int unlockRssiDbm) {
  final usable = readings.whereType<int>().where(_plausibleRssi).toList();
  if (usable.length < kLinkRssiMinUsable) {
    return const LinkRssiCheck(
      false,
      null,
      'Walk-up unlock held: could not read the signal on the car link',
    );
  }
  final avg = (usable.reduce((a, b) => a + b) / usable.length).round();
  if (avg < unlockRssiDbm) {
    return LinkRssiCheck(
      false,
      avg,
      'Walk-up unlock held: the car is ${approxDistance(avg)} away, not at the door. '
      'Tap Unlock if you are at the car.',
    );
  }
  return LinkRssiCheck(true, avg, 'The car confirms you are at the door');
}
