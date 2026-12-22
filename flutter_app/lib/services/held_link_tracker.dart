// SPDX-License-Identifier: MPL-2.0
//
// A WiCAN stops advertising while anything holds a Bluetooth link to it. The
// walk-up guard would read that silence as "the owner walked away" and arm
// while they sit in the car. This class turns "which devices does Android say
// are connected" into: may the guard sample now, and which cars is the phone
// evidently at. Pure Dart (test/held_link_test.dart).

/// A device Android reports as connected, by any app.
typedef ConnectedDevice = ({String address, String? name});

typedef HeldLinkState = ({
  /// No engine may be fed this tick.
  bool linkOpen,

  /// Cars held long enough that the phone is at them: back to away-cooldown.
  Set<String> atCar,

  /// Android could not say who is connected; the tick is dropped to be safe.
  bool queryFailed,
});

class HeldLinkTracker {
  /// A link held this long means the user is at the car (Drive, Sensors, a
  /// manual Connect), not sending one quick command on the way to it.
  static const Duration atCarAfter = Duration(seconds: 30);

  final DateTime Function() _clock;
  final Map<String, DateTime> _heldSince = {};

  HeldLinkTracker({DateTime Function()? clock}) : _clock = clock ?? DateTime.now;

  /// [connectedIds]: watched cars Android reports as connected, or null when
  /// the query failed. [ownLinkOpen]: the guard's own script link is open or
  /// just closed; that time never counts as held.
  HeldLinkState update({required Set<String>? connectedIds, required bool ownLinkOpen}) {
    if (ownLinkOpen) {
      _heldSince.clear();
      return (linkOpen: true, atCar: const {}, queryFailed: connectedIds == null);
    }
    if (connectedIds == null) return (linkOpen: true, atCar: const {}, queryFailed: true);

    final now = _clock();
    _heldSince.removeWhere((id, _) => !connectedIds.contains(id));
    for (final id in connectedIds) {
      final since = _heldSince[id];
      // Later than now: the phone's clock was set back.
      if (since == null || since.isAfter(now)) _heldSince[id] = now;
    }
    return (
      linkOpen: connectedIds.isNotEmpty,
      atCar: {
        for (final e in _heldSince.entries)
          if (now.difference(e.value) >= atCarAfter) e.key,
      },
      queryFailed: false,
    );
  }
}
