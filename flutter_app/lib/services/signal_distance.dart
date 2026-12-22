// SPDX-License-Identifier: MPL-2.0
//
// Bluetooth signal strength as a rough distance, for people instead of dBm.
//
// Only for text on screen: every decision (doorstep, away, relock) still
// compares dBm. The anchors are the ones the calibration slider always showed
// (-48 dBm at the glass, -62 dBm ~4 ft, -78 dBm ~12 ft); in between and beyond
// it follows the usual log-distance curve. A purse, a body or a parked van can
// easily make it wrong by a factor of two, hence "about" everywhere.
import 'dart:math' as math;

const List<(double dbm, double feet)> _anchors = [(-48, 1), (-62, 4), (-78, 12)];

/// Rough distance for [dbm]. Never below 1 ft.
double approxFeet(num dbm) {
  final v = dbm.toDouble();
  if (v >= _anchors.first.$1) return _anchors.first.$2;
  var a = _anchors[_anchors.length - 2];
  var b = _anchors.last;
  for (var i = 0; i + 1 < _anchors.length; i++) {
    if (v >= _anchors[i + 1].$1) {
      a = _anchors[i];
      b = _anchors[i + 1];
      break;
    }
  }
  final t = (a.$1 - v) / (a.$1 - b.$1);
  return a.$2 * math.pow(b.$2 / a.$2, t).toDouble();
}

/// The signal strength that [approxFeet] would call [feet] (practice mode).
int approxDbm(double feet) {
  if (feet <= _anchors.first.$2) return _anchors.first.$1.round();
  var a = _anchors[_anchors.length - 2];
  var b = _anchors.last;
  for (var i = 0; i + 1 < _anchors.length; i++) {
    if (feet <= _anchors[i + 1].$2) {
      a = _anchors[i];
      b = _anchors[i + 1];
      break;
    }
  }
  final t = math.log(feet / a.$2) / math.log(b.$2 / a.$2);
  return (a.$1 - t * (a.$1 - b.$1)).round();
}

/// "about 4 ft" / "about 1.2 m"; "30+ ft" when it is only "far".
String approxDistance(num dbm, {bool metric = false}) {
  final ft = approxFeet(dbm);
  if (ft > 30) return metric ? '10+ m' : '30+ ft';
  if (metric) return 'about ${(ft * 0.3048).toStringAsFixed(1)} m';
  return 'about ${ft < 12.5 ? ft.round() : (ft / 5).round() * 5} ft';
}
