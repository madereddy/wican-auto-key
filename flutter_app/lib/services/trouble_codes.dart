// SPDX-License-Identifier: MPL-2.0
//
// Turns the health scan's raw replies ("Mode 03 raw: 43 01 04 20") into
// trouble codes with a plain description, and keeps the scans per car.
//
// Fails honest: a reply that is missing, refused or cut short is never shown
// as "no codes". The scan asks the engine computer only (0x7E0 inside the
// script), so ABS or airbag lights are not covered; the UI says so.
//
// Pure Dart (test/trouble_codes_test.dart).

enum CodeRead {
  /// The car answered; [ModeRead.codes] is complete (possibly empty).
  ok,

  /// No reply: ignition off.
  noReply,

  /// Refused, cut short or not understood. Codes found so far are kept.
  unreadable,
}

class ModeRead {
  final CodeRead status;
  final List<String> codes;
  const ModeRead(this.status, [this.codes = const []]);
}

class HealthScan {
  final DateTime at;

  /// Confirmed faults (OBD mode 03): these light the check-engine light.
  final ModeRead stored;

  /// Seen once, not confirmed yet (mode 07).
  final ModeRead pending;

  const HealthScan({required this.at, required this.stored, required this.pending});

  bool get noAnswer => stored.status == CodeRead.noReply && pending.status == CodeRead.noReply;
  bool get complete => stored.status == CodeRead.ok && pending.status == CodeRead.ok;

  /// Pending codes that are not also stored.
  List<String> get pendingOnly => [
        for (final c in pending.codes)
          if (!stored.codes.contains(c)) c,
      ];
  Set<String> get allCodes => {...stored.codes, ...pending.codes};

  String get headline {
    final n = allCodes.length;
    if (n > 0) return n == 1 ? '1 trouble code' : '$n trouble codes';
    if (noAnswer) return 'No answer from the engine';
    return complete ? 'No trouble codes' : 'Could not read all codes';
  }

  Map<String, dynamic> toJson() => {
        't': at.toUtc().toIso8601String(),
        'ss': stored.status.name,
        's': stored.codes,
        'ps': pending.status.name,
        'p': pending.codes,
      };

  static HealthScan? fromJson(Object? j) {
    if (j is! Map || j['t'] is! String) return null;
    final at = DateTime.tryParse(j['t'] as String);
    if (at == null) return null;
    ModeRead mode(Object? status, Object? codes) => ModeRead(
          CodeRead.values.where((s) => s.name == status).firstOrNull ?? CodeRead.unreadable,
          codes is List ? codes.whereType<String>().toList() : const [],
        );
    return HealthScan(at: at.toLocal(), stored: mode(j['ss'], j['s']), pending: mode(j['ps'], j['p']));
  }
}

/// Reads the log of `veh_health_check` (every pack's wording).
HealthScan parseHealthScan(String output, {required DateTime at}) =>
    HealthScan(at: at, stored: _mode(output, 3), pending: _mode(output, 7));

ModeRead _mode(String output, int mode) {
  final m = RegExp('Mode 0$mode\\)?(?: raw)?:[ \\t]*([^\\r\\n]*)').firstMatch(output);
  if (m == null) return const ModeRead(CodeRead.unreadable);
  final text = m.group(1)!.trim();
  if (text.startsWith('no reply')) return const ModeRead(CodeRead.noReply);
  final hex = text.replaceAll(RegExp(r'\s'), '');
  if (hex.length < 4 || hex.length.isOdd || !RegExp(r'^[0-9A-Fa-f]+$').hasMatch(hex)) {
    return const ModeRead(CodeRead.unreadable);
  }
  final b = [for (var i = 0; i < hex.length; i += 2) int.parse(hex.substring(i, i + 2), radix: 16)];
  if (b[0] != 0x40 + mode) return const ModeRead(CodeRead.unreadable); // 7F.. = refused
  final count = b[1];
  final codes = <String>{};
  var i = 2;
  for (var n = 0; n < count && i + 1 < b.length; n++, i += 2) {
    if (b[i] != 0 || b[i + 1] != 0) codes.add(decodeTroubleCode(b[i], b[i + 1]));
  }
  final whole = b.length - 2 >= count * 2;
  return ModeRead(whole ? CodeRead.ok : CodeRead.unreadable, codes.toList());
}

/// Two bytes -> "P0420" (SAE J2012).
String decodeTroubleCode(int hi, int lo) {
  final digits = (((hi & 0x3F) << 8) | lo).toRadixString(16).toUpperCase().padLeft(4, '0');
  return '${'PCBU'[hi >> 6]}$digits';
}

/// One car's scans, newest first.
class HealthScanLog {
  static const int maxScans = 50;
  final List<HealthScan> scans;
  const HealthScanLog([this.scans = const []]);

  bool get isEmpty => scans.isEmpty;
  HealthScan? get latest => scans.firstOrNull;

  HealthScanLog add(HealthScan s) =>
      HealthScanLog(List.unmodifiable(([...scans, s]..sort((a, b) => b.at.compareTo(a.at))).take(maxScans)));

  /// The newest scan the car answered at all: what is known about the car. A
  /// later scan with the ignition off does not change it.
  HealthScan? get lastAnswered => scans.where((s) => !s.noAnswer).firstOrNull;

  /// Codes seen before but not in [lastAnswered], with the day last seen.
  List<({String code, DateTime lastSeen})> get past {
    final now = lastAnswered?.allCodes ?? const <String>{};
    final seen = <String, DateTime>{};
    for (final s in scans) {
      for (final c in s.allCodes) {
        if (!now.contains(c)) seen.putIfAbsent(c, () => s.at);
      }
    }
    return [for (final e in seen.entries) (code: e.key, lastSeen: e.value)];
  }

  List<Map<String, dynamic>> toJson() => [for (final s in scans) s.toJson()];

  static HealthScanLog fromJson(Object? j) {
    if (j is! List) return const HealthScanLog();
    final list = j.map(HealthScan.fromJson).whereType<HealthScan>().toList()
      ..sort((a, b) => b.at.compareTo(a.at));
    return HealthScanLog(List.unmodifiable(list.take(maxScans)));
  }
}

/// What to do about a code that should not wait; null for the rest.
String? urgentAdvice(String code) {
  final n = code.startsWith('P') ? int.tryParse(code.substring(1)) : null;
  if (n == null) return null;
  if (n >= 300 && n <= 312) {
    return 'If the check-engine light is flashing, slow down and stop soon: a misfire can ruin the catalytic converter.';
  }
  if (n == 217) return 'Stop when it is safe and let the engine cool.';
  if (n == 524) return 'Stop the engine when it is safe and check the oil level.';
  return null;
}

/// Plain description of a trouble code. Only the standard (SAE) codes have one
/// here; a maker's own code is said to be one, never guessed.
String describeTroubleCode(String code) {
  final known = _known[code];
  if (known != null) return known;
  final misfire = RegExp(r'^P03(0[1-9]|1[0-2])$').firstMatch(code);
  if (misfire != null) return 'Cylinder ${int.parse(misfire.group(1)!)} misfire';
  final area = switch (code.isEmpty ? '' : code[0]) {
    'P' => 'engine or transmission',
    'C' => 'chassis (brakes, steering)',
    'B' => 'body',
    'U' => 'network between the car\'s computers',
    _ => 'unknown',
  };
  final second = code.length > 1 ? code[1] : '';
  final third = code.length > 2 ? code[2] : '';
  final standard = second == '0' ||
      (code.startsWith('P') && (second == '2' || (second == '3' && RegExp('[4-9A-F]').hasMatch(third))));
  return standard
      ? 'Standard $area code. Look up "$code" for the exact meaning'
      : 'The car maker\'s own $area code. Look up "$code" with your car\'s make and year';
}

const Map<String, String> _known = {
  // Valve timing
  'P0010': 'Intake camshaft position actuator circuit (bank 1)',
  'P0011': 'Intake camshaft timing too far advanced (bank 1)',
  'P0012': 'Intake camshaft timing too far retarded (bank 1)',
  'P0013': 'Exhaust camshaft position actuator circuit (bank 1)',
  'P0014': 'Exhaust camshaft timing too far advanced (bank 1)',
  'P0015': 'Exhaust camshaft timing too far retarded (bank 1)',
  'P0016': 'Crankshaft and intake camshaft do not line up (bank 1)',
  'P0017': 'Crankshaft and exhaust camshaft do not line up (bank 1)',
  'P0018': 'Crankshaft and intake camshaft do not line up (bank 2)',
  'P0019': 'Crankshaft and exhaust camshaft do not line up (bank 2)',
  'P0021': 'Intake camshaft timing too far advanced (bank 2)',
  'P0022': 'Intake camshaft timing too far retarded (bank 2)',
  // Oxygen / air-fuel sensor heaters
  'P0030': 'Front oxygen sensor heater circuit (bank 1)',
  'P0031': 'Front oxygen sensor heater circuit low (bank 1)',
  'P0032': 'Front oxygen sensor heater circuit high (bank 1)',
  'P0036': 'Rear oxygen sensor heater circuit (bank 1)',
  'P0037': 'Rear oxygen sensor heater circuit low (bank 1)',
  'P0038': 'Rear oxygen sensor heater circuit high (bank 1)',
  'P0051': 'Front oxygen sensor heater circuit low (bank 2)',
  'P0052': 'Front oxygen sensor heater circuit high (bank 2)',
  'P0057': 'Rear oxygen sensor heater circuit low (bank 2)',
  'P0058': 'Rear oxygen sensor heater circuit high (bank 2)',
  // Fuel rail, air and temperature sensors
  'P0087': 'Fuel pressure too low',
  'P0088': 'Fuel pressure too high',
  'P0101': 'Air flow sensor reading out of range',
  'P0102': 'Air flow sensor signal low',
  'P0103': 'Air flow sensor signal high',
  'P0106': 'Manifold pressure sensor reading out of range',
  'P0107': 'Manifold pressure sensor signal low',
  'P0108': 'Manifold pressure sensor signal high',
  'P0111': 'Intake air temperature reading out of range',
  'P0112': 'Intake air temperature sensor signal low',
  'P0113': 'Intake air temperature sensor signal high',
  'P0115': 'Coolant temperature sensor circuit',
  'P0116': 'Coolant temperature reading out of range',
  'P0117': 'Coolant temperature sensor signal low',
  'P0118': 'Coolant temperature sensor signal high',
  'P0120': 'Throttle position sensor circuit',
  'P0121': 'Throttle position reading out of range',
  'P0122': 'Throttle position sensor signal low',
  'P0123': 'Throttle position sensor signal high',
  'P0125': 'Engine too slow to warm up for normal fuel control',
  'P0128': 'Coolant stays too cool, often a stuck-open thermostat',
  // Oxygen sensors
  'P0130': 'Front oxygen sensor circuit (bank 1)',
  'P0131': 'Front oxygen sensor voltage low (bank 1)',
  'P0132': 'Front oxygen sensor voltage high (bank 1)',
  'P0133': 'Front oxygen sensor slow to respond (bank 1)',
  'P0134': 'Front oxygen sensor shows no activity (bank 1)',
  'P0135': 'Front oxygen sensor heater (bank 1)',
  'P0136': 'Rear oxygen sensor circuit (bank 1)',
  'P0137': 'Rear oxygen sensor voltage low (bank 1)',
  'P0138': 'Rear oxygen sensor voltage high (bank 1)',
  'P0139': 'Rear oxygen sensor slow to respond (bank 1)',
  'P0140': 'Rear oxygen sensor shows no activity (bank 1)',
  'P0141': 'Rear oxygen sensor heater (bank 1)',
  'P0150': 'Front oxygen sensor circuit (bank 2)',
  'P0153': 'Front oxygen sensor slow to respond (bank 2)',
  'P0155': 'Front oxygen sensor heater (bank 2)',
  'P0156': 'Rear oxygen sensor circuit (bank 2)',
  'P0161': 'Rear oxygen sensor heater (bank 2)',
  // Fuel mixture
  'P0171': 'Fuel mixture too lean (bank 1): too much air or too little fuel',
  'P0172': 'Fuel mixture too rich (bank 1): too much fuel or too little air',
  'P0174': 'Fuel mixture too lean (bank 2): too much air or too little fuel',
  'P0175': 'Fuel mixture too rich (bank 2): too much fuel or too little air',
  'P0201': 'Fuel injector circuit, cylinder 1',
  'P0202': 'Fuel injector circuit, cylinder 2',
  'P0203': 'Fuel injector circuit, cylinder 3',
  'P0204': 'Fuel injector circuit, cylinder 4',
  'P0205': 'Fuel injector circuit, cylinder 5',
  'P0206': 'Fuel injector circuit, cylinder 6',
  'P0217': 'Engine too hot',
  'P0220': 'Second throttle or pedal position sensor circuit',
  // Ignition and misfire
  'P0300': 'Random misfire in more than one cylinder',
  'P0325': 'Knock sensor circuit (bank 1)',
  'P0327': 'Knock sensor signal low (bank 1)',
  'P0328': 'Knock sensor signal high (bank 1)',
  'P0335': 'Crankshaft position sensor circuit',
  'P0336': 'Crankshaft position sensor reading out of range',
  'P0339': 'Crankshaft position sensor signal cuts out',
  'P0340': 'Camshaft position sensor circuit (bank 1)',
  'P0341': 'Camshaft position sensor reading out of range (bank 1)',
  'P0351': 'Ignition coil circuit, cylinder 1',
  'P0352': 'Ignition coil circuit, cylinder 2',
  'P0353': 'Ignition coil circuit, cylinder 3',
  'P0354': 'Ignition coil circuit, cylinder 4',
  'P0355': 'Ignition coil circuit, cylinder 5',
  'P0356': 'Ignition coil circuit, cylinder 6',
  // Emissions
  'P0401': 'Too little exhaust gas recirculation (EGR)',
  'P0402': 'Too much exhaust gas recirculation (EGR)',
  'P0403': 'EGR control circuit',
  'P0420': 'Catalytic converter not cleaning well enough (bank 1)',
  'P0430': 'Catalytic converter not cleaning well enough (bank 2)',
  'P0440': 'Fuel vapor (EVAP) system fault',
  'P0441': 'Fuel vapor (EVAP) purge flow incorrect',
  'P0442': 'Small fuel vapor (EVAP) leak',
  'P0443': 'Fuel vapor (EVAP) purge valve circuit',
  'P0446': 'Fuel vapor (EVAP) vent control circuit',
  'P0451': 'Fuel tank pressure sensor reading out of range',
  'P0452': 'Fuel tank pressure sensor signal low',
  'P0453': 'Fuel tank pressure sensor signal high',
  'P0455': 'Large fuel vapor (EVAP) leak: check the fuel cap first',
  'P0456': 'Very small fuel vapor (EVAP) leak: check the fuel cap first',
  'P0457': 'Fuel vapor (EVAP) leak: fuel cap loose or off',
  'P0461': 'Fuel level sensor reading out of range',
  'P0462': 'Fuel level sensor signal low',
  'P0463': 'Fuel level sensor signal high',
  'P0496': 'Fuel vapor (EVAP) purge flow too high',
  // Speed, idle, oil, battery
  'P0500': 'Vehicle speed sensor',
  'P0504': 'Brake light switches disagree',
  'P0505': 'Idle control system',
  'P0506': 'Idle speed lower than expected',
  'P0507': 'Idle speed higher than expected',
  'P0520': 'Engine oil pressure sensor circuit',
  'P0521': 'Engine oil pressure reading out of range',
  'P0522': 'Engine oil pressure sensor signal low',
  'P0523': 'Engine oil pressure sensor signal high',
  'P0524': 'Engine oil pressure too low',
  'P0560': 'System voltage fault',
  'P0562': 'System voltage low: check the battery and charging',
  'P0563': 'System voltage high: check the charging system',
  // Engine computer
  'P0601': 'Engine computer memory checksum error',
  'P0604': 'Engine computer memory (RAM) error',
  'P0605': 'Engine computer memory (ROM) error',
  'P0606': 'Engine computer processor fault',
  'P0607': 'Engine computer performance',
  // Transmission
  'P0700': 'Transmission computer reports a fault of its own',
  'P0705': 'Gear selector position sensor circuit',
  'P0710': 'Transmission fluid temperature sensor circuit',
  'P0711': 'Transmission fluid temperature reading out of range',
  'P0715': 'Transmission input speed sensor circuit',
  'P0717': 'Transmission input speed sensor shows no signal',
  'P0720': 'Transmission output speed sensor circuit',
  'P0741': 'Torque converter clutch not engaging properly',
  'P0746': 'Transmission pressure control A stuck off or weak',
  // Electronic throttle
  'P2101': 'Throttle motor reading out of range',
  'P2111': 'Throttle stuck open',
  'P2112': 'Throttle stuck closed',
  'P2118': 'Throttle motor current out of range',
  'P2119': 'Throttle body reading out of range',
  'P2135': 'Throttle position sensors disagree',
  'P2138': 'Accelerator pedal sensors disagree',
  'P2195': 'Front oxygen sensor stuck lean (bank 1)',
  'P2196': 'Front oxygen sensor stuck rich (bank 1)',
  'P2610': 'Engine computer engine-off timer',
  // Network
  'U0073': 'Communication bus off: control modules cannot talk',
  'U0100': 'Lost communication with the engine computer',
  'U0101': 'Lost communication with the transmission computer',
  'U0121': 'Lost communication with the brake (ABS) computer',
  'U0140': 'Lost communication with the body computer',
};
