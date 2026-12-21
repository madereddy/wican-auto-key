import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../models/drive_settings.dart';
import '../../models/telemetry_models.dart';
import '../../models/vehicle_profile.dart';
import '../../services/accel_timer.dart';
import '../../services/trip_tracker.dart';
import '../widgets/accel_timer_card.dart';
import '../widgets/radial_cluster_gauge.dart';
import '../widgets/thermal_hero_card.dart';
import '../theme/app_theme.dart';

class DriveCockpitTab extends StatelessWidget {
  final VehicleProfile vehicle;
  final bool connected;
  final TelemetrySnapshot? snapshot;
  final TripSummary tripSummary;
  final AccelRunSnapshot accelRun;
  final DriveSettings settings;
  final bool isSimulating;
  final bool alertsMuted;
  final ValueChanged<UnitSystem> onToggleUnits;
  final VoidCallback onToggleSimulation;
  final VoidCallback onToggleMuteAlerts;
  final VoidCallback onOpenSettings;
  final VoidCallback onConnectPressed;
  final VoidCallback onResetTrip;
  final VoidCallback onArmOrResetAccel;
  final String Function() onExportCsv;
  final VoidCallback? onBack;

  const DriveCockpitTab({
    super.key,
    required this.vehicle,
    required this.connected,
    required this.snapshot,
    required this.tripSummary,
    required this.accelRun,
    required this.settings,
    required this.isSimulating,
    required this.alertsMuted,
    required this.onToggleUnits,
    required this.onToggleSimulation,
    required this.onToggleMuteAlerts,
    required this.onOpenSettings,
    required this.onConnectPressed,
    required this.onResetTrip,
    required this.onArmOrResetAccel,
    required this.onExportCsv,
    this.onBack,
  });

  UnitSystem get units => settings.units;

  String _formatDuration(Duration d) {
    final m = d.inMinutes.toString().padLeft(2, '0');
    final s = (d.inSeconds % 60).toString().padLeft(2, '0');
    if (d.inHours > 0) {
      return '${d.inHours}:$m:$s';
    }
    return '$m:$s';
  }

  void _showOilSensorInfo(BuildContext context) {
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF141518),
        title: const Text('Engine Oil Temperature Sensor'),
        content: const Text(
          'Standard OBD-II PID 01 5C reports engine oil temperature.\n\n'
          '• Older Economy Engines (e.g., 2012–2017 Toyota 2ZR-FE / 2AR-FE & many 2015-era Hondas): Often ship with only an oil pressure switch rather than an oil temp thermistor, so this card shows N/A rather than displaying a fake number.\n\n'
          '• Multi-Vehicle Ready: On vehicles that publish oil temp via WiCAN AutoPID (such as newer 2023–2025 models or aftermarket sensors), this gauge activates automatically with zero code changes.',
          style: TextStyle(fontSize: 13, color: Colors.white70),
        ),
        actions: [
          FilledButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Got It'),
          ),
        ],
      ),
    );
  }

  Widget _buildHeader(BuildContext context, {required bool landscape}) {
    final snap = snapshot;
    final statusText = isSimulating
        ? 'Demo data'
        : (connected
            ? (snap?.autopidPauseReason != null
                ? 'AutoPID: ${snap!.autopidPauseReason}'
                : 'Live from WiCAN')
            : 'Not connected');
    final statusColor = isSimulating
        ? AppColors.amber
        : (connected ? AppColors.armed : AppColors.textTertiary);

    Widget pill(String label, {required VoidCallback onTap, Color? color, String? tooltip}) {
      final c = color ?? AppColors.textPrimary;
      return Tooltip(
        message: tooltip ?? label,
        child: Material(
          color: color == null ? AppColors.glassFill : c.withValues(alpha: 0.14),
          shape: StadiumBorder(
            side: BorderSide(color: color == null ? AppColors.glassBorder : c.withValues(alpha: 0.45)),
          ),
          child: InkWell(
            customBorder: const StadiumBorder(),
            onTap: onTap,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
              child: Text(label,
                  style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: c)),
            ),
          ),
        ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            if (onBack != null)
              IconButton(
                tooltip: 'Back',
                onPressed: onBack,
                icon: const Icon(Icons.arrow_back_ios_new_rounded, size: 18),
                visualDensity: VisualDensity.compact,
              ),
            Expanded(
              child: Text(
                '${vehicle.displayName} Drive',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: landscape ? 18 : 21,
                  fontWeight: FontWeight.w700,
                  letterSpacing: -0.4,
                ),
              ),
            ),
            IconButton(
              tooltip: 'Cockpit & Alert Settings',
              visualDensity: VisualDensity.compact,
              onPressed: onOpenSettings,
              icon: const Icon(Icons.tune_rounded, size: 20, color: AppColors.textSecondary),
            ),
          ],
        ),
        Padding(
          padding: EdgeInsets.only(left: onBack != null ? 14 : 0, top: 2),
          child: Row(
            children: [
              Container(
                width: 7,
                height: 7,
                decoration: BoxDecoration(shape: BoxShape.circle, color: statusColor),
              ),
              const SizedBox(width: 7),
              Expanded(
                child: Text(
                  statusText,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 12, color: AppColors.textSecondary),
                ),
              ),
              if (settings.keepScreenAwakeInDrive)
                const Padding(
                  padding: EdgeInsets.only(right: 4),
                  child: Tooltip(
                    message: 'Screen stays awake',
                    child: Icon(Icons.light_mode_outlined, size: 15, color: AppColors.textTertiary),
                  ),
                ),
              IconButton(
                tooltip: alertsMuted ? 'Unmute Alert Chimes' : 'Mute Alert Chimes',
                visualDensity: VisualDensity.compact,
                onPressed: onToggleMuteAlerts,
                icon: Icon(
                  alertsMuted ? Icons.notifications_off_outlined : Icons.notifications_active_outlined,
                  size: 19,
                  color: alertsMuted ? AppColors.textTertiary : AppColors.textSecondary,
                ),
              ),
              pill(
                units == UnitSystem.imperial ? '°F' : '°C',
                tooltip: 'Switch units',
                onTap: () => onToggleUnits(
                  units == UnitSystem.imperial ? UnitSystem.metric : UnitSystem.imperial,
                ),
              ),
              const SizedBox(width: 6),
              pill(
                isSimulating ? 'Stop' : 'Demo',
                tooltip: isSimulating ? 'Stop demo data' : 'Preview with demo data',
                color: isSimulating ? AppColors.amber : null,
                onTap: onToggleSimulation,
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildAlerts(List<TelemetryAlert> alerts) {
    return Column(
      children: alerts.map((a) {
        final isCrit = a.severity == AlertSeverity.critical;
        final color = isCrit ? const Color(0xFFEF4444) : const Color(0xFFF59E0B);
        return Container(
          margin: const EdgeInsets.only(bottom: 10),
          padding: const EdgeInsets.all(11),
          decoration: BoxDecoration(
            color: color.withValues(alpha: 0.14),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: color.withValues(alpha: 0.45),
            ),
          ),
          child: Row(
            children: [
              Icon(
                isCrit ? Icons.warning_rounded : Icons.info_outline_rounded,
                color: color,
                size: 20,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      a.title,
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w700,
                        color: color,
                      ),
                    ),
                    Text(
                      a.detail,
                      style: const TextStyle(fontSize: 11, color: Colors.white70),
                    ),
                  ],
                ),
              ),
            ],
          ),
        );
      }).toList(),
    );
  }

  Widget _buildThermalTrio(BuildContext context) {
    final snap = snapshot;
    final coolantReading = snap?[CanonicalSensor.coolantTempC];
    final oilReading = snap?[CanonicalSensor.oilTempC];
    final cvtReading = snap?[CanonicalSensor.cvtTempC];

    return Row(
      children: [
        Expanded(
          child: ThermalHeroCard(
            title: 'Coolant',
            icon: Icons.thermostat_rounded,
            reading: coolantReading,
            severity: TelemetrySnapshot.coolantSeverity(
              coolantReading?.metricValue,
              settings: settings,
            ),
            units: units,
            unavailableHint: 'PID 01 05',
          ),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: ThermalHeroCard(
            title: 'Oil Temp',
            icon: Icons.water_drop_outlined,
            reading: oilReading,
            severity: TelemetrySnapshot.oilSeverity(
              oilReading?.metricValue,
              settings: settings,
            ),
            units: units,
            unavailableHint: 'Tap for info',
            onTap: oilReading == null ? () => _showOilSensorInfo(context) : null,
          ),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: ThermalHeroCard(
            title: 'Trans / CVT',
            icon: Icons.settings_outlined,
            reading: cvtReading,
            severity: TelemetrySnapshot.cvtSeverity(
              cvtReading?.metricValue,
              settings: settings,
            ),
            units: units,
            badgeText: (snap?.inToyotaCvtServiceWindow ?? false) ? 'SVC WINDOW' : null,
            unavailableHint: 'Add AutoPID',
          ),
        ),
      ],
    );
  }

  Widget _buildElectricalStrip() {
    final snap = snapshot;
    final vbat = snap?.batteryVoltage;
    final rpm = snap?.rpm ?? 0;
    final chargingOk = vbat != null && (rpm > 500 ? vbat >= 13.2 : vbat >= 12.2);

    return Container(
      padding: const EdgeInsets.all(13),
      decoration: BoxDecoration(
        color: const Color(0xFF13151C),
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: const Color(0xFF222530)),
      ),
      child: Row(
        children: [
          Expanded(
            child: _QuickMetric(
              label: '12V / ALT',
              value: vbat != null ? '${vbat.toStringAsFixed(1)} V' : '--',
              valueColor: vbat == null
                  ? Colors.white54
                  : (chargingOk ? const Color(0xFF22C55E) : const Color(0xFFEF4444)),
            ),
          ),
          _divider(),
          Expanded(
            child: _QuickMetric(
              label: 'IAT',
              value: snap?[CanonicalSensor.intakeAirTempC] != null
                  ? '${snap![CanonicalSensor.intakeAirTempC]!.formattedValue(units)}${snap[CanonicalSensor.intakeAirTempC]!.displayUnit(units)}'
                  : '--',
            ),
          ),
          _divider(),
          Expanded(
            child: _QuickMetric(
              label: 'LTFT',
              value: snap?[CanonicalSensor.ltftPct] != null
                  ? '${snap![CanonicalSensor.ltftPct]!.metricValue >= 0 ? "+" : ""}${snap[CanonicalSensor.ltftPct]!.metricValue.toStringAsFixed(1)}%'
                  : '--',
            ),
          ),
          _divider(),
          Expanded(
            child: _QuickMetric(
              label: 'FUEL',
              value: snap?[CanonicalSensor.fuelLevelPct] != null
                  ? '${snap![CanonicalSensor.fuelLevelPct]!.metricValue.round()}%'
                  : '--',
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildTripCard(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: const Color(0xFF13151C),
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: const Color(0xFF222530)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Text(
                'TRIP COMPUTER',
                style: TextStyle(
                  fontSize: 11,
                  letterSpacing: 1.5,
                  color: Colors.white38,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const Spacer(),
              TextButton.icon(
                style: TextButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                ),
                onPressed: tripSummary.sampleCount > 0
                    ? () async {
                        final csv = onExportCsv();
                        await Clipboard.setData(ClipboardData(text: csv));
                        if (context.mounted) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(
                              content: Text(
                                'Copied ${tripSummary.sampleCount}-sample CSV drive log.',
                              ),
                            ),
                          );
                        }
                      }
                    : null,
                icon: const Icon(Icons.copy_all_rounded, size: 14),
                label: const Text('Copy CSV', style: TextStyle(fontSize: 11)),
              ),
              TextButton(
                style: TextButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                ),
                onPressed: tripSummary.sampleCount > 0 ? onResetTrip : null,
                child: const Text('Reset', style: TextStyle(fontSize: 11)),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: _QuickMetric(
                  label: 'TIME',
                  value: _formatDuration(tripSummary.duration),
                ),
              ),
              Expanded(
                child: _QuickMetric(
                  label: 'DIST',
                  value:
                      '${tripSummary.displayDistance(units).toStringAsFixed(1)} ${tripSummary.distanceUnit(units)}',
                ),
              ),
              Expanded(
                child: _QuickMetric(
                  label: 'MAX SPD',
                  value: '${tripSummary.displayMaxSpeed(units).round()}',
                ),
              ),
              Expanded(
                child: _QuickMetric(
                  label: 'PEAK ECT',
                  value: tripSummary.peakCoolantC != null
                      ? '${TelemetryUnits.convertValue(tripSummary.peakCoolantC!, "°C", units).round()}°'
                      : '--',
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final snap = snapshot;
    final alerts = snap?.evaluateAlerts(units, settings: settings) ?? const <TelemetryAlert>[];
    final rpm = snap?.rpm ?? 0;
    final speedKmh = snap?.speedKmh ?? 0;

    return LayoutBuilder(
      builder: (ctx, constraints) {
        final isLandscapeDash = constraints.maxWidth >= 680;

        if (isLandscapeDash) {
          // Horizontal 2-column Automotive Dash Layout (zero-scroll cockpit)
          return Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
            child: Column(
              children: [
                _buildHeader(context, landscape: true),
                const SizedBox(height: 10),
                Expanded(
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      // Left Dash Column: Sweeping Cluster + 0-60 Timer
                      Expanded(
                        flex: 5,
                        child: ListView(
                          children: [
                            RadialClusterGauge(
                              rpm: rpm,
                              speedKmh: speedKmh,
                              engineLoadPct: snap?[CanonicalSensor.engineLoadPct]?.metricValue,
                              throttlePct: snap?[CanonicalSensor.throttlePct]?.metricValue,
                              units: units,
                            ),
                            const SizedBox(height: 10),
                            AccelTimerCard(
                              run: accelRun,
                              units: units,
                              onArmOrReset: onArmOrResetAccel,
                              compact: true,
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 14),
                      // Right Dash Column: Alerts + Thermal Trio + Electrical + Trip
                      Expanded(
                        flex: 6,
                        child: ListView(
                          children: [
                            if (alerts.isNotEmpty) _buildAlerts(alerts),
                            _buildThermalTrio(context),
                            const SizedBox(height: 10),
                            _buildElectricalStrip(),
                            const SizedBox(height: 10),
                            _buildTripCard(context),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          );
        }

        // Portrait Mode
        return ListView(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 28),
          children: [
            _buildHeader(context, landscape: false),
            const SizedBox(height: 12),
            if (!connected && !isSimulating) ...[
              Container(
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: const Color(0xFF141720),
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(color: const Color(0xFF252A38)),
                ),
                child: Row(
                  children: [
                    const Icon(Icons.bluetooth_searching, color: Color(0xFF38BDF8)),
                    const SizedBox(width: 12),
                    const Expanded(
                      child: Text(
                        'Connect to WiCAN PRO for live sensors, or tap Demo to preview.',
                        style: TextStyle(fontSize: 12, color: Colors.white70),
                      ),
                    ),
                    const SizedBox(width: 8),
                    FilledButton(
                      onPressed: onConnectPressed,
                      child: const Text('Connect'),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 12),
            ],
            if (alerts.isNotEmpty) _buildAlerts(alerts),
            RadialClusterGauge(
              rpm: rpm,
              speedKmh: speedKmh,
              engineLoadPct: snap?[CanonicalSensor.engineLoadPct]?.metricValue,
              throttlePct: snap?[CanonicalSensor.throttlePct]?.metricValue,
              units: units,
            ),
            const SizedBox(height: 12),
            const Padding(
              padding: EdgeInsets.only(left: 4, bottom: 8),
              child: Text(
                'THERMAL MONITOR',
                style: TextStyle(
                  fontSize: 11,
                  letterSpacing: 1.5,
                  color: Colors.white38,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
            _buildThermalTrio(context),
            const SizedBox(height: 12),
            AccelTimerCard(
              run: accelRun,
              units: units,
              onArmOrReset: onArmOrResetAccel,
            ),
            const SizedBox(height: 12),
            _buildElectricalStrip(),
            const SizedBox(height: 12),
            _buildTripCard(context),
          ],
        );
      },
    );
  }

  Widget _divider() => Container(
        height: 28,
        width: 1,
        color: const Color(0xFF232734),
      );
}

class _QuickMetric extends StatelessWidget {
  final String label;
  final String value;
  final Color? valueColor;

  const _QuickMetric({
    required this.label,
    required this.value,
    this.valueColor,
  });

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        Text(
          label,
          style: const TextStyle(
            fontSize: 10,
            letterSpacing: 1.0,
            color: Colors.white38,
            fontWeight: FontWeight.w600,
          ),
        ),
        const SizedBox(height: 4),
        Text(
          value,
          style: TextStyle(
            fontFamily: 'monospace',
            fontSize: 14,
            fontWeight: FontWeight.w700,
            color: valueColor ?? Colors.white,
          ),
        ),
      ],
    );
  }
}
