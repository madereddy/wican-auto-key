import 'drive_settings.dart';
import 'dart:collection';
import 'dart:math';

enum UnitSystem {
  imperial, // °F, mph, psi
  metric,   // °C, km/h, kPa
}

enum SensorCategory {
  thermal,
  engine,
  fuelAir,
  electrical,
  drivetrain,
  custom,
}

enum AlertSeverity {
  normal,
  cold,
  caution,
  critical,
}

/// Canonical sensor identifiers mapped across varying WiCAN AutoPID naming conventions.
class CanonicalSensor {
  static const String rpm = 'rpm';
  static const String speedKmh = 'speed_kmh';
  static const String coolantTempC = 'coolant_temp_c';
  static const String oilTempC = 'oil_temp_c';
  static const String cvtTempC = 'cvt_temp_c';
  static const String intakeAirTempC = 'intake_air_temp_c';
  static const String ambientTempC = 'ambient_temp_c';
  static const String batteryVoltage = 'battery_voltage';
  static const String engineLoadPct = 'engine_load_pct';
  static const String throttlePct = 'throttle_pct';
  static const String mafGramsPerSec = 'maf_gps';
  static const String stftPct = 'stft_pct';
  static const String ltftPct = 'ltft_pct';
  static const String fuelLevelPct = 'fuel_level_pct';
  static const String timingAdvanceDeg = 'timing_advance_deg';
  static const String mapKpa = 'map_kpa';
}

class SensorMeta {
  final String canonicalId;
  final String label;
  final String shortLabel;
  final SensorCategory category;
  final String metricUnit;
  final String imperialUnit;
  final double minExpected;
  final double maxExpected;
  final int decimals;
  final String? note;

  const SensorMeta({
    required this.canonicalId,
    required this.label,
    required this.shortLabel,
    required this.category,
    required this.metricUnit,
    required this.imperialUnit,
    this.minExpected = 0,
    this.maxExpected = 100,
    this.decimals = 0,
    this.note,
  });
}

const Map<String, SensorMeta> kKnownSensors = {
  CanonicalSensor.rpm: SensorMeta(
    canonicalId: CanonicalSensor.rpm,
    label: 'Engine RPM',
    shortLabel: 'RPM',
    category: SensorCategory.engine,
    metricUnit: 'rpm',
    imperialUnit: 'rpm',
    minExpected: 0,
    maxExpected: 7000,
    decimals: 0,
  ),
  CanonicalSensor.speedKmh: SensorMeta(
    canonicalId: CanonicalSensor.speedKmh,
    label: 'Vehicle Speed',
    shortLabel: 'Speed',
    category: SensorCategory.drivetrain,
    metricUnit: 'km/h',
    imperialUnit: 'mph',
    minExpected: 0,
    maxExpected: 200,
    decimals: 0,
  ),
  CanonicalSensor.coolantTempC: SensorMeta(
    canonicalId: CanonicalSensor.coolantTempC,
    label: 'Coolant Temp',
    shortLabel: 'Coolant',
    category: SensorCategory.thermal,
    metricUnit: '°C',
    imperialUnit: '°F',
    minExpected: 0,
    maxExpected: 120,
    decimals: 0,
    note: 'Standard OBD-II PID 01 05',
  ),
  CanonicalSensor.oilTempC: SensorMeta(
    canonicalId: CanonicalSensor.oilTempC,
    label: 'Engine Oil Temp',
    shortLabel: 'Oil Temp',
    category: SensorCategory.thermal,
    metricUnit: '°C',
    imperialUnit: '°F',
    minExpected: 0,
    maxExpected: 140,
    decimals: 0,
    note: 'OBD-II PID 01 5C (displays N/A on engines without a factory oil temp thermistor; populates automatically on supported vehicles)',
  ),
  CanonicalSensor.cvtTempC: SensorMeta(
    canonicalId: CanonicalSensor.cvtTempC,
    label: 'CVT / Trans Temp',
    shortLabel: 'Trans / CVT',
    category: SensorCategory.thermal,
    metricUnit: '°C',
    imperialUnit: '°F',
    minExpected: 0,
    maxExpected: 130,
    decimals: 0,
    note: 'Toyota ATF / CVT fluid check window: 35–45 °C (95–113 °F)',
  ),
  CanonicalSensor.intakeAirTempC: SensorMeta(
    canonicalId: CanonicalSensor.intakeAirTempC,
    label: 'Intake Air Temp',
    shortLabel: 'IAT',
    category: SensorCategory.thermal,
    metricUnit: '°C',
    imperialUnit: '°F',
    minExpected: -10,
    maxExpected: 80,
    decimals: 0,
  ),
  CanonicalSensor.ambientTempC: SensorMeta(
    canonicalId: CanonicalSensor.ambientTempC,
    label: 'Ambient Air Temp',
    shortLabel: 'Ambient',
    category: SensorCategory.thermal,
    metricUnit: '°C',
    imperialUnit: '°F',
    minExpected: -20,
    maxExpected: 55,
    decimals: 0,
  ),
  CanonicalSensor.batteryVoltage: SensorMeta(
    canonicalId: CanonicalSensor.batteryVoltage,
    label: '12V Battery / Alt',
    shortLabel: 'Battery',
    category: SensorCategory.electrical,
    metricUnit: 'V',
    imperialUnit: 'V',
    minExpected: 11.0,
    maxExpected: 15.0,
    decimals: 1,
  ),
  CanonicalSensor.engineLoadPct: SensorMeta(
    canonicalId: CanonicalSensor.engineLoadPct,
    label: 'Engine Load',
    shortLabel: 'Load',
    category: SensorCategory.engine,
    metricUnit: '%',
    imperialUnit: '%',
    minExpected: 0,
    maxExpected: 100,
    decimals: 0,
  ),
  CanonicalSensor.throttlePct: SensorMeta(
    canonicalId: CanonicalSensor.throttlePct,
    label: 'Throttle Position',
    shortLabel: 'Throttle',
    category: SensorCategory.engine,
    metricUnit: '%',
    imperialUnit: '%',
    minExpected: 0,
    maxExpected: 100,
    decimals: 0,
  ),
  CanonicalSensor.mafGramsPerSec: SensorMeta(
    canonicalId: CanonicalSensor.mafGramsPerSec,
    label: 'Mass Air Flow',
    shortLabel: 'MAF',
    category: SensorCategory.fuelAir,
    metricUnit: 'g/s',
    imperialUnit: 'g/s',
    minExpected: 0,
    maxExpected: 120,
    decimals: 1,
  ),
  CanonicalSensor.stftPct: SensorMeta(
    canonicalId: CanonicalSensor.stftPct,
    label: 'Short-Term Fuel Trim',
    shortLabel: 'STFT B1',
    category: SensorCategory.fuelAir,
    metricUnit: '%',
    imperialUnit: '%',
    minExpected: -25,
    maxExpected: 25,
    decimals: 1,
  ),
  CanonicalSensor.ltftPct: SensorMeta(
    canonicalId: CanonicalSensor.ltftPct,
    label: 'Long-Term Fuel Trim',
    shortLabel: 'LTFT B1',
    category: SensorCategory.fuelAir,
    metricUnit: '%',
    imperialUnit: '%',
    minExpected: -25,
    maxExpected: 25,
    decimals: 1,
  ),
  CanonicalSensor.fuelLevelPct: SensorMeta(
    canonicalId: CanonicalSensor.fuelLevelPct,
    label: 'Fuel Tank Level',
    shortLabel: 'Fuel',
    category: SensorCategory.fuelAir,
    metricUnit: '%',
    imperialUnit: '%',
    minExpected: 0,
    maxExpected: 100,
    decimals: 0,
  ),
  CanonicalSensor.timingAdvanceDeg: SensorMeta(
    canonicalId: CanonicalSensor.timingAdvanceDeg,
    label: 'Ignition Timing',
    shortLabel: 'Timing',
    category: SensorCategory.engine,
    metricUnit: '°',
    imperialUnit: '°',
    minExpected: -10,
    maxExpected: 50,
    decimals: 1,
  ),
  CanonicalSensor.mapKpa: SensorMeta(
    canonicalId: CanonicalSensor.mapKpa,
    label: 'Intake Manifold (MAP)',
    shortLabel: 'MAP',
    category: SensorCategory.fuelAir,
    metricUnit: 'kPa',
    imperialUnit: 'psi',
    minExpected: 15,
    maxExpected: 110,
    decimals: 1,
  ),
};

class SensorReading {
  final String id;
  final String rawKey;
  final String label;
  final SensorCategory category;
  final double metricValue;
  final String metricUnit;
  final String imperialUnit;
  final int decimals;
  final DateTime timestamp;
  final double minMetric;
  final double maxMetric;
  final List<double> historyMetric;

  const SensorReading({
    required this.id,
    required this.rawKey,
    required this.label,
    required this.category,
    required this.metricValue,
    required this.metricUnit,
    required this.imperialUnit,
    required this.decimals,
    required this.timestamp,
    required this.minMetric,
    required this.maxMetric,
    required this.historyMetric,
  });

  double displayValue(UnitSystem units) =>
      TelemetryUnits.convertValue(metricValue, metricUnit, units);

  double displayMin(UnitSystem units) =>
      TelemetryUnits.convertValue(minMetric, metricUnit, units);

  double displayMax(UnitSystem units) =>
      TelemetryUnits.convertValue(maxMetric, metricUnit, units);

  String displayUnit(UnitSystem units) =>
      units == UnitSystem.imperial ? imperialUnit : metricUnit;

  String formattedValue(UnitSystem units) =>
      displayValue(units).toStringAsFixed(decimals);
}

class TelemetryAlert {
  final String id;
  final String title;
  final String detail;
  final AlertSeverity severity;

  const TelemetryAlert({
    required this.id,
    required this.title,
    required this.detail,
    required this.severity,
  });
}

class TelemetrySnapshot {
  final DateTime timestamp;
  final Map<String, SensorReading> sensors;
  final String? autopidPauseReason;
  final bool isSimulated;

  const TelemetrySnapshot({
    required this.timestamp,
    required this.sensors,
    this.autopidPauseReason,
    this.isSimulated = false,
  });

  SensorReading? operator [](String canonicalId) => sensors[canonicalId];

  double? get rpm => sensors[CanonicalSensor.rpm]?.metricValue;
  double? get speedKmh => sensors[CanonicalSensor.speedKmh]?.metricValue;
  double? get coolantTempC => sensors[CanonicalSensor.coolantTempC]?.metricValue;
  double? get oilTempC => sensors[CanonicalSensor.oilTempC]?.metricValue;
  double? get cvtTempC => sensors[CanonicalSensor.cvtTempC]?.metricValue;
  double? get batteryVoltage => sensors[CanonicalSensor.batteryVoltage]?.metricValue;

  bool get isEngineRunning => (rpm ?? 0) > 250 || (batteryVoltage ?? 0) >= 13.4;
  bool get isMoving => (speedKmh ?? 0) > 1.5;

  /// Toyota K313 CVT fluid-level check window: 35–45 °C (95–113 °F).
  bool get inToyotaCvtServiceWindow {
    final t = cvtTempC;
    if (t == null) return false;
    return t >= 35.0 && t <= 45.0;
  }

  /// Evaluates real-time thermal, electrical, and fuel-trim health alerts
  /// using optional custom thermal ceilings from [DriveSettings].
  List<TelemetryAlert> evaluateAlerts(
    UnitSystem units, {
    DriveSettings settings = const DriveSettings(),
  }) {
    final alerts = <TelemetryAlert>[];

    final coolant = coolantTempC;
    if (coolant != null) {
      if (coolant >= settings.coolantCriticalC) {
        final disp = TelemetryUnits.convertValue(coolant, '°C', units).round();
        final u = units == UnitSystem.imperial ? '°F' : '°C';
        alerts.add(TelemetryAlert(
          id: 'coolant_high',
          title: 'Coolant Overheating ($disp$u)',
          detail: 'Pull over safely and inspect coolant level / radiator fan.',
          severity: AlertSeverity.critical,
        ));
      } else if (coolant >= settings.coolantCautionC) {
        final disp = TelemetryUnits.convertValue(coolant, '°C', units).round();
        final u = units == UnitSystem.imperial ? '°F' : '°C';
        alerts.add(TelemetryAlert(
          id: 'coolant_warm',
          title: 'Coolant Running Warm ($disp$u)',
          detail: 'Monitor temperature under load or AC use.',
          severity: AlertSeverity.caution,
        ));
      }
    }

    final oil = oilTempC;
    if (oil != null && oil >= settings.oilCautionC) {
      final disp = TelemetryUnits.convertValue(oil, '°C', units).round();
      final u = units == UnitSystem.imperial ? '°F' : '°C';
      alerts.add(TelemetryAlert(
        id: 'oil_high',
        title: 'Engine Oil Hot ($disp$u)',
        detail: 'Reduce engine load and allow oil temperature to drop.',
        severity: oil >= settings.oilCriticalC ? AlertSeverity.critical : AlertSeverity.caution,
      ));
    }

    final cvt = cvtTempC;
    if (cvt != null && cvt >= settings.cvtCautionC) {
      final disp = TelemetryUnits.convertValue(cvt, '°C', units).round();
      final u = units == UnitSystem.imperial ? '°F' : '°C';
      alerts.add(TelemetryAlert(
        id: 'cvt_high',
        title: 'CVT Fluid Hot ($disp$u)',
        detail: 'Ease off throttle; sustained high CVT heat accelerates fluid wear.',
        severity: cvt >= settings.cvtCriticalC ? AlertSeverity.critical : AlertSeverity.caution,
      ));
    }

    final vbat = batteryVoltage;
    if (vbat != null) {
      if ((rpm ?? 0) > 550 && vbat < 13.0) {
        alerts.add(TelemetryAlert(
          id: 'alt_low',
          title: 'Alternator Not Charging (${vbat.toStringAsFixed(1)} V)',
          detail: 'Voltage is low while engine is running; check alternator/belt.',
          severity: AlertSeverity.critical,
        ));
      } else if ((rpm ?? 0) <= 50 && vbat < 12.1) {
        alerts.add(TelemetryAlert(
          id: 'batt_low',
          title: 'Low 12V Battery (${vbat.toStringAsFixed(1)} V)',
          detail: 'WiCAN enters protective sleep at 11.9 V to prevent a no-start.',
          severity: AlertSeverity.caution,
        ));
      }
    }

    final ltft = sensors[CanonicalSensor.ltftPct]?.metricValue;
    if (ltft != null && ltft.abs() >= 15.0) {
      alerts.add(TelemetryAlert(
        id: 'ltft_drift',
        title: 'Fuel Trim Drift (LTFT ${ltft >= 0 ? "+" : ""}${ltft.toStringAsFixed(1)}%)',
        detail: ltft > 0
            ? 'Running lean — possible vacuum leak or dirty MAF.'
            : 'Running rich — check O2 sensor or fuel pressure.',
        severity: AlertSeverity.caution,
      ));
    }

    return alerts;
  }

  /// Thermal severity helpers for color-coding gauges against custom ceilings.
  static AlertSeverity coolantSeverity(
    double? tempC, {
    DriveSettings settings = const DriveSettings(),
  }) {
    if (tempC == null) return AlertSeverity.normal;
    if (tempC >= settings.coolantCriticalC) return AlertSeverity.critical;
    if (tempC >= settings.coolantCautionC) return AlertSeverity.caution;
    if (tempC < 72.0) return AlertSeverity.cold;
    return AlertSeverity.normal;
  }

  static AlertSeverity oilSeverity(
    double? tempC, {
    DriveSettings settings = const DriveSettings(),
  }) {
    if (tempC == null) return AlertSeverity.normal;
    if (tempC >= settings.oilCriticalC) return AlertSeverity.critical;
    if (tempC >= settings.oilCautionC) return AlertSeverity.caution;
    if (tempC < 70.0) return AlertSeverity.cold;
    return AlertSeverity.normal;
  }

  static AlertSeverity cvtSeverity(
    double? tempC, {
    DriveSettings settings = const DriveSettings(),
  }) {
    if (tempC == null) return AlertSeverity.normal;
    if (tempC >= settings.cvtCriticalC) return AlertSeverity.critical;
    if (tempC >= settings.cvtCautionC) return AlertSeverity.caution;
    if (tempC < 35.0) return AlertSeverity.cold;
    return AlertSeverity.normal;
  }
}

class TelemetryUnits {
  static double cToF(double c) => (c * 9.0 / 5.0) + 32.0;
  static double kmhToMph(double kmh) => kmh * 0.621371;
  static double kpaToPsi(double kpa) => kpa * 0.1450377;

  static double convertValue(double metricValue, String metricUnit, UnitSystem target) {
    if (target == UnitSystem.metric) return metricValue;
    switch (metricUnit) {
      case '°C':
        return cToF(metricValue);
      case 'km/h':
        return kmhToMph(metricValue);
      case 'kPa':
        return kpaToPsi(metricValue);
      default:
        return metricValue;
    }
  }
}

/// Why WiCAN is not polling the car right now, from `GET /api/autopid`, or null
/// while it polls (or does not say). v6 reports it under `stats`; the flat
/// `paused` / `pause_reason` form is still read too.
String? autopidPauseReasonOf(Map<String, dynamic> body) {
  final stats = body['stats'];
  if (stats is Map) {
    if (stats['paused_voltage'] == true) return 'paused, 12 V below its limit';
    if (stats['paused_client'] == true) return 'paused, another app is reading the car';
    if (stats['paused_diag'] == true) return 'paused, a script or diagnostic tool is busy';
    if (stats['paused_bus'] == true) return 'paused, car uses another protocol';
    if (stats['running'] == false) return 'not running';
    return null;
  }
  final reason = body['pause_reason'] ?? body['reason'] ?? body['state'];
  if (reason is! String) return null;
  return body['paused'] == true || reason.toLowerCase().contains('paused') ? reason : null;
}

/// Normalizes heterogeneous WiCAN PRO `GET /api/autopid/data` payloads into
/// canonical sensors + rolling 60-point sparkline histories, while preserving
/// ANY unknown/custom AutoPID keys automatically.
class TelemetryParser {
  static const int maxHistoryPoints = 60;

  /// The names WiCAN PRO v6 gives its own standard PIDs
  /// (`GET /api/autopid/std_table`), lower case.
  static const Map<String, String> _wicanNames = {
    'enginerpm': CanonicalSensor.rpm,
    'vehiclespeed': CanonicalSensor.speedKmh,
    'enginecoolanttemp': CanonicalSensor.coolantTempC,
    'engineoiltemp': CanonicalSensor.oilTempC,
    'intakeairtemperature': CanonicalSensor.intakeAirTempC,
    'ambientairtemp': CanonicalSensor.ambientTempC,
    'controlmodulevolt': CanonicalSensor.batteryVoltage,
    'calcengineload': CanonicalSensor.engineLoadPct,
    'throttleposition': CanonicalSensor.throttlePct,
    'mafairflowrate': CanonicalSensor.mafGramsPerSec,
    'shortfueltrimbank1': CanonicalSensor.stftPct,
    'longfueltrimbank1': CanonicalSensor.ltftPct,
    'fueltanklevel': CanonicalSensor.fuelLevelPct,
    'timingadvance': CanonicalSensor.timingAdvanceDeg,
    'intakemaniabspress': CanonicalSensor.mapKpa,
  };

  final Map<String, ListQueue<double>> _histories = {};
  final Map<String, double> _mins = {};
  final Map<String, double> _maxs = {};

  void reset() {
    _histories.clear();
    _mins.clear();
    _maxs.clear();
  }

  static String? matchCanonicalId(String rawKey) {
    final wican = _wicanNames[rawKey.toLowerCase()];
    if (wican != null) return wican;

    final norm = rawKey
        .toLowerCase()
        .replaceAll(RegExp(r'[^a-z0-9]+'), '_')
        .replaceAll(RegExp(r'^_+|_+$'), '');

    // Direct aliases across WiCAN AutoPID built-ins & custom Toyota/Honda rows
    if (norm == 'rpm' || norm == 'engine_rpm' || norm == '0c_engine_rpm' || norm.endsWith('_rpm')) {
      return CanonicalSensor.rpm;
    }
    if (norm == 'speed' || norm == 'vehicle_speed' || norm == 'vss' || norm == '0d_vehicle_speed') {
      return CanonicalSensor.speedKmh;
    }
    if (norm.contains('coolant') || norm == 'ect' || norm == '05_engine_coolant_temp') {
      return CanonicalSensor.coolantTempC;
    }
    if ((norm.contains('oil') && norm.contains('temp')) || norm == 'eot' || norm == '5c_engine_oil_temp') {
      return CanonicalSensor.oilTempC;
    }
    if (norm.contains('cvt') || (norm.contains('trans') && !norm.contains('gear')) || norm == 'atf' || norm == 'atf_temp' || norm == 'tft') {
      return CanonicalSensor.cvtTempC;
    }
    if (norm.contains('intake') && norm.contains('temp') || norm == 'iat' || norm == '0f_intake_air_temp') {
      return CanonicalSensor.intakeAirTempC;
    }
    if (norm.contains('ambient') || norm == 'aat' || norm == '46_ambient_air_temp') {
      return CanonicalSensor.ambientTempC;
    }
    if (norm == 'vbatt' || norm == 'vbat' || norm == 'batt_voltage' || norm == 'battery_voltage' || norm == 'control_module_voltage' || norm == 'voltage') {
      return CanonicalSensor.batteryVoltage;
    }
    if (norm.contains('engine_load') || norm == 'load' || norm == '04_calculated_engine_load') {
      return CanonicalSensor.engineLoadPct;
    }
    if (norm.contains('throttle') || norm == 'tps' || norm == '11_throttle_pos') {
      return CanonicalSensor.throttlePct;
    }
    if (norm == 'maf' || norm.contains('mass_air') || norm == '10_maf') {
      return CanonicalSensor.mafGramsPerSec;
    }
    if (norm.contains('stft') || (norm.contains('short') && norm.contains('trim'))) {
      return CanonicalSensor.stftPct;
    }
    if (norm.contains('ltft') || (norm.contains('long') && norm.contains('trim'))) {
      return CanonicalSensor.ltftPct;
    }
    if (norm == 'fuel' || norm.contains('fuel_level') || norm == '2f_fuel_level') {
      return CanonicalSensor.fuelLevelPct;
    }
    if (norm.contains('timing') || norm == 'spark_advance') {
      return CanonicalSensor.timingAdvanceDeg;
    }
    if (norm == 'map' || norm.contains('manifold_pressure')) {
      return CanonicalSensor.mapKpa;
    }
    return null;
  }

  static double? _parseNum(dynamic raw) {
    if (raw is num) {
      if (raw.isNaN || raw.isInfinite) return null;
      return raw.toDouble();
    }
    if (raw is String) {
      final match = RegExp(r'-?\d+(?:\.\d+)?').firstMatch(raw);
      if (match != null) return double.tryParse(match.group(0)!);
    }
    return null;
  }

  TelemetrySnapshot ingest(
    Map<String, dynamic> flatData, {
    double? fallbackBatteryVoltage,
    String? autopidPauseReason,
    bool isSimulated = false,
    DateTime? timestamp,
  }) {
    final now = timestamp ?? DateTime.now();
    final parsed = <String, SensorReading>{};

    // Unwrap nested `autopid_data` if a firmware build wraps it
    final source = (flatData['autopid_data'] is Map<String, dynamic>)
        ? flatData['autopid_data'] as Map<String, dynamic>
        : flatData;

    // A loosely matched name (AbsThrottlePosB) must not replace WiCAN's own
    // value for that sensor (ThrottlePosition).
    final named = {
      for (final e in source.entries)
        if (_parseNum(e.value) != null) _wicanNames[e.key.toLowerCase()],
    };

    for (final entry in source.entries) {
      final val = _parseNum(entry.value);
      if (val == null) continue;

      var canonical = matchCanonicalId(entry.key);
      if (named.contains(canonical) && !_wicanNames.containsKey(entry.key.toLowerCase())) {
        canonical = null;
      }
      final id = canonical ?? 'custom_${entry.key.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]+'), '_')}';
      final meta = canonical != null ? kKnownSensors[canonical] : null;

      parsed[id] = _record(
        id: id,
        rawKey: entry.key,
        label: meta?.label ?? _prettifyKey(entry.key),
        category: meta?.category ?? SensorCategory.custom,
        metricValue: val,
        metricUnit: meta?.metricUnit ?? '',
        imperialUnit: meta?.imperialUnit ?? '',
        decimals: meta?.decimals ?? (val % 1 == 0 ? 0 : 1),
        timestamp: now,
      );
    }

    if (fallbackBatteryVoltage != null && !parsed.containsKey(CanonicalSensor.batteryVoltage)) {
      final meta = kKnownSensors[CanonicalSensor.batteryVoltage]!;
      parsed[CanonicalSensor.batteryVoltage] = _record(
        id: CanonicalSensor.batteryVoltage,
        rawKey: 'vbatt',
        label: meta.label,
        category: meta.category,
        metricValue: fallbackBatteryVoltage,
        metricUnit: meta.metricUnit,
        imperialUnit: meta.imperialUnit,
        decimals: meta.decimals,
        timestamp: now,
      );
    }

    return TelemetrySnapshot(
      timestamp: now,
      sensors: parsed,
      autopidPauseReason: autopidPauseReason,
      isSimulated: isSimulated,
    );
  }

  SensorReading _record({
    required String id,
    required String rawKey,
    required String label,
    required SensorCategory category,
    required double metricValue,
    required String metricUnit,
    required String imperialUnit,
    required int decimals,
    required DateTime timestamp,
  }) {
    final q = _histories.putIfAbsent(id, () => ListQueue<double>());
    q.addLast(metricValue);
    while (q.length > maxHistoryPoints) {
      q.removeFirst();
    }
    _mins[id] = _mins.containsKey(id) ? min(_mins[id]!, metricValue) : metricValue;
    _maxs[id] = _maxs.containsKey(id) ? max(_maxs[id]!, metricValue) : metricValue;

    return SensorReading(
      id: id,
      rawKey: rawKey,
      label: label,
      category: category,
      metricValue: metricValue,
      metricUnit: metricUnit,
      imperialUnit: imperialUnit,
      decimals: decimals,
      timestamp: timestamp,
      minMetric: _mins[id]!,
      maxMetric: _maxs[id]!,
      historyMetric: List<double>.unmodifiable(q),
    );
  }

  static String _prettifyKey(String key) {
    final cleaned = key.replaceAll('_', ' ').trim();
    if (cleaned.isEmpty) return key;
    return cleaned
        .split(RegExp(r'\s+'))
        .map((w) => w.isEmpty ? '' : '${w[0].toUpperCase()}${w.substring(1)}')
        .join(' ');
  }
}
