import 'package:flutter/services.dart';

import '../models/drive_settings.dart';
import '../models/telemetry_models.dart';

/// Triggers audible system chimes & haptics when a thermal or electrical alert
/// crosses its configured threshold, with per-alert cooldown so it never spams.
class ThermalAlertNotifier {
  final Duration cooldown;
  final DateTime Function() _clock;
  final Future<void> Function() _playChime;
  final Future<void> Function(bool critical) _triggerHaptic;

  final Map<String, DateTime> _lastNotified = {};
  bool _muted = false;

  ThermalAlertNotifier({
    this.cooldown = const Duration(seconds: 30),
    DateTime Function()? clock,
    Future<void> Function()? playChime,
    Future<void> Function(bool critical)? triggerHaptic,
  })  : _clock = clock ?? DateTime.now,
        _playChime = playChime ?? (() => SystemSound.play(SystemSoundType.alert)),
        _triggerHaptic = triggerHaptic ??
            ((critical) => critical
                ? HapticFeedback.heavyImpact()
                : HapticFeedback.mediumImpact());

  bool get isMuted => _muted;

  void setMuted(bool muted) => _muted = muted;

  void reset() => _lastNotified.clear();

  /// Returns the list of alerts that freshly triggered a chime/haptic on this tick.
  Future<List<TelemetryAlert>> processAlerts(
    List<TelemetryAlert> activeAlerts,
    DriveSettings settings,
  ) async {
    if (_muted || activeAlerts.isEmpty) return const [];

    final now = _clock();
    final fired = <TelemetryAlert>[];
    var anyCritical = false;

    for (final alert in activeAlerts) {
      if (alert.severity != AlertSeverity.caution &&
          alert.severity != AlertSeverity.critical) {
        continue;
      }
      final prev = _lastNotified[alert.id];
      if (prev == null || now.difference(prev) >= cooldown) {
        _lastNotified[alert.id] = now;
        fired.add(alert);
        if (alert.severity == AlertSeverity.critical) anyCritical = true;
      }
    }

    if (fired.isNotEmpty) {
      if (settings.enableAlertHaptics) {
        try {
          await _triggerHaptic(anyCritical);
        } catch (_) {}
      }
      if (settings.enableAlertChime) {
        try {
          await _playChime();
        } catch (_) {}
      }
    }

    return fired;
  }
}
