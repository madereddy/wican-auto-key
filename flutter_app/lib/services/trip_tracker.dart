import 'dart:math';

import '../models/telemetry_models.dart';

class TripSummary {
  final Duration duration;
  final double distanceKm;
  final double maxSpeedKmh;
  final double maxRpm;
  final double? peakCoolantC;
  final double? peakOilC;
  final double? peakCvtC;
  final double? minBatteryV;
  final int sampleCount;

  const TripSummary({
    required this.duration,
    required this.distanceKm,
    required this.maxSpeedKmh,
    required this.maxRpm,
    this.peakCoolantC,
    this.peakOilC,
    this.peakCvtC,
    this.minBatteryV,
    required this.sampleCount,
  });

  double displayDistance(UnitSystem units) =>
      units == UnitSystem.imperial ? distanceKm * 0.621371 : distanceKm;

  String distanceUnit(UnitSystem units) =>
      units == UnitSystem.imperial ? 'mi' : 'km';

  double displayMaxSpeed(UnitSystem units) =>
      TelemetryUnits.convertValue(maxSpeedKmh, 'km/h', units);
}

class _CsvRow {
  final DateTime ts;
  final double? rpm;
  final double? speedKmh;
  final double? coolantC;
  final double? oilC;
  final double? cvtC;
  final double? iatC;
  final double? loadPct;
  final double? throttlePct;
  final double? vbat;

  const _CsvRow({
    required this.ts,
    this.rpm,
    this.speedKmh,
    this.coolantC,
    this.oilC,
    this.cvtC,
    this.iatC,
    this.loadPct,
    this.throttlePct,
    this.vbat,
  });
}

/// Tracks active driving session statistics and keeps a rolling CSV buffer
/// so the driver can export a drive log cleanly for diagnostics.
class TripTracker {
  static const int maxCsvRows = 1200; // ~20-30 minutes at 1-1.5s polling

  DateTime? _startedAt;
  DateTime? _lastSampleAt;
  double _distanceKm = 0.0;
  double _maxSpeedKmh = 0.0;
  double _maxRpm = 0.0;
  double? _peakCoolantC;
  double? _peakOilC;
  double? _peakCvtC;
  double? _minBatteryV;
  int _sampleCount = 0;

  final List<_CsvRow> _rows = [];

  void reset() {
    _startedAt = null;
    _lastSampleAt = null;
    _distanceKm = 0.0;
    _maxSpeedKmh = 0.0;
    _maxRpm = 0.0;
    _peakCoolantC = null;
    _peakOilC = null;
    _peakCvtC = null;
    _minBatteryV = null;
    _sampleCount = 0;
    _rows.clear();
  }

  void record(TelemetrySnapshot snapshot) {
    final now = snapshot.timestamp;
    _startedAt ??= now;

    final speed = snapshot.speedKmh ?? 0.0;
    final rpm = snapshot.rpm ?? 0.0;

    if (_lastSampleAt != null) {
      final dtSec = now.difference(_lastSampleAt!).inMilliseconds / 1000.0;
      // Only integrate reasonable polling intervals (0..15s) to prevent jump artifacts
      if (dtSec > 0 && dtSec <= 15.0 && speed > 0) {
        _distanceKm += (speed / 3600.0) * dtSec;
      }
    }
    _lastSampleAt = now;
    _sampleCount += 1;

    _maxSpeedKmh = max(_maxSpeedKmh, speed);
    _maxRpm = max(_maxRpm, rpm);

    if (snapshot.coolantTempC != null) {
      _peakCoolantC = _peakCoolantC == null
          ? snapshot.coolantTempC!
          : max(_peakCoolantC!, snapshot.coolantTempC!);
    }
    if (snapshot.oilTempC != null) {
      _peakOilC = _peakOilC == null
          ? snapshot.oilTempC!
          : max(_peakOilC!, snapshot.oilTempC!);
    }
    if (snapshot.cvtTempC != null) {
      _peakCvtC = _peakCvtC == null
          ? snapshot.cvtTempC!
          : max(_peakCvtC!, snapshot.cvtTempC!);
    }
    if (snapshot.batteryVoltage != null) {
      _minBatteryV = _minBatteryV == null
          ? snapshot.batteryVoltage!
          : min(_minBatteryV!, snapshot.batteryVoltage!);
    }

    _rows.add(_CsvRow(
      ts: now,
      rpm: snapshot.rpm,
      speedKmh: snapshot.speedKmh,
      coolantC: snapshot.coolantTempC,
      oilC: snapshot.oilTempC,
      cvtC: snapshot.cvtTempC,
      iatC: snapshot[CanonicalSensor.intakeAirTempC]?.metricValue,
      loadPct: snapshot[CanonicalSensor.engineLoadPct]?.metricValue,
      throttlePct: snapshot[CanonicalSensor.throttlePct]?.metricValue,
      vbat: snapshot.batteryVoltage,
    ));
    if (_rows.length > maxCsvRows) {
      _rows.removeAt(0);
    }
  }

  TripSummary get summary => TripSummary(
        duration: _startedAt == null || _lastSampleAt == null
            ? Duration.zero
            : _lastSampleAt!.difference(_startedAt!),
        distanceKm: _distanceKm,
        maxSpeedKmh: _maxSpeedKmh,
        maxRpm: _maxRpm,
        peakCoolantC: _peakCoolantC,
        peakOilC: _peakOilC,
        peakCvtC: _peakCvtC,
        minBatteryV: _minBatteryV,
        sampleCount: _sampleCount,
      );

  /// Generates a clean RFC-4180 CSV string ready for clipboard copy or file export.
  String exportCsv() {
    final buf = StringBuffer();
    buf.writeln(
      'timestamp,rpm,speed_kmh,coolant_c,oil_c,cvt_c,iat_c,load_pct,throttle_pct,battery_v',
    );
    String fmt(double? v, [int d = 1]) => v == null ? '' : v.toStringAsFixed(d);
    for (final r in _rows) {
      buf.writeln(
        '${r.ts.toIso8601String()},${fmt(r.rpm, 0)},${fmt(r.speedKmh, 1)},'
        '${fmt(r.coolantC, 1)},${fmt(r.oilC, 1)},${fmt(r.cvtC, 1)},'
        '${fmt(r.iatC, 1)},${fmt(r.loadPct, 1)},${fmt(r.throttlePct, 1)},'
        '${fmt(r.vbat, 2)}',
      );
    }
    return buf.toString();
  }
}
