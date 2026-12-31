import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';
import 'package:flutter_foreground_task/flutter_foreground_task.dart';

import '../../models/vehicle_profile.dart';
import '../../protocol/wican_ble_http.dart';
import '../../services/capability_enforcement.dart';
import '../../services/signal_distance.dart';
import '../theme/app_theme.dart';
import '../widgets/sheet_chrome.dart';

/// Dedicated Walk-Up Safety & Purse RSSI Calibration sheet (Android + iOS).
Future<void> showSafetyProximitySheet({
  required BuildContext context,
  required VehicleProfile vehicle,
  required WalkUpGate walkUpGate,
  required VoidCallback onConfirmDrivewayTest,
  required ValueChanged<ProximityConfig> onSaveConfig,
  required VoidCallback onForceArmTest,
  required VoidCallback onOpenChecklist,
  String ownerNote = '',
  bool metric = false,
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    builder: (ctx) => _SafetyProximityContent(
      vehicle: vehicle,
      walkUpGate: walkUpGate,
      onConfirmDrivewayTest: onConfirmDrivewayTest,
      onSaveConfig: onSaveConfig,
      onForceArmTest: onForceArmTest,
      onOpenChecklist: onOpenChecklist,
      ownerNote: ownerNote,
      metric: metric,
    ),
  );
}

class _SafetyProximityContent extends StatefulWidget {
  final VehicleProfile vehicle;
  final WalkUpGate walkUpGate;
  final VoidCallback onConfirmDrivewayTest;
  final ValueChanged<ProximityConfig> onSaveConfig;
  final VoidCallback onForceArmTest;
  final VoidCallback onOpenChecklist;
  final String ownerNote;
  final bool metric;

  const _SafetyProximityContent({
    required this.vehicle,
    required this.walkUpGate,
    required this.onConfirmDrivewayTest,
    required this.onSaveConfig,
    required this.onForceArmTest,
    required this.onOpenChecklist,
    required this.ownerNote,
    required this.metric,
  });

  @override
  State<_SafetyProximityContent> createState() => _SafetyProximityContentState();
}

class _SafetyProximityContentState extends State<_SafetyProximityContent> {
  late ProximityConfig _cfg;
  StreamSubscription<List<ScanResult>>? _calSub;
  bool _calibrating = false;
  int? _liveRssi;
  bool _ignoringBatteryOpt = true;
  late WalkUpGate _gate;

  @override
  void initState() {
    super.initState();
    _cfg = widget.vehicle.proximity;
    _gate = widget.walkUpGate;
    if (Platform.isAndroid) {
      _checkBatteryOpt();
    }
  }

  @override
  void dispose() {
    _stopCalibration();
    super.dispose();
  }

  Future<void> _checkBatteryOpt() async {
    try {
      final ignoring = await FlutterForegroundTask.isIgnoringBatteryOptimizations;
      if (mounted) setState(() => _ignoringBatteryOpt = ignoring);
    } catch (_) {}
  }

  Future<void> _toggleCalibration() async {
    if (_calibrating) {
      await _stopCalibration();
      return;
    }
    if (widget.vehicle.bleDeviceId == null) return;

    setState(() {
      _calibrating = true;
      _liveRssi = null;
    });

    _calSub = FlutterBluePlus.scanResults.listen((results) {
      for (final r in results) {
        if (r.device.remoteId.str.toUpperCase() ==
            widget.vehicle.bleDeviceId!.toUpperCase()) {
          if (mounted) setState(() => _liveRssi = r.rssi);
        }
      }
    });

    await FlutterBluePlus.startScan(
      withServices: [WicanBleUuids.service],
      timeout: const Duration(seconds: 30),
    );
  }

  Future<void> _stopCalibration() async {
    await _calSub?.cancel();
    _calSub = null;
    try {
      await FlutterBluePlus.stopScan();
    } catch (_) {}
    if (mounted) setState(() => _calibrating = false);
  }

  String _dist(int dbm) => approxDistance(dbm, metric: widget.metric);

  void _update(ProximityConfig next) {
    setState(() => _cfg = next);
    widget.onSaveConfig(next);
  }

  @override
  Widget build(BuildContext context) {
    final paired = widget.vehicle.bleDeviceId != null;

    return DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.85,
      maxChildSize: 0.94,
      builder: (ctx, scrollCtrl) => ListView(
        controller: scrollCtrl,
        padding: const EdgeInsets.fromLTRB(20, 14, 20, 28),
        children: [
          SheetHeader(
            leading: const Icon(Icons.shield_outlined, color: AppColors.armed),
            title: 'Walk-Up Unlock',
            subtitle: '${widget.vehicle.displayName} · Built for dark parking lots: unlocks only at the '
                'door handle, after a full walk-away cooldown.',
          ),
          const SizedBox(height: 14),

          if (!paired)
            Container(
              padding: const EdgeInsets.all(12),
              decoration: glassCardDecoration(tint: AppColors.amber, radius: 14),
              child: const Text(
                'Pair this vehicle to its WiCAN PRO first before enabling walk-up auto-unlock.',
                style: TextStyle(fontSize: 12, color: Color(0xFFFFE1A8)),
              ),
            ),

          if (widget.ownerNote.isNotEmpty)
            Container(
              margin: const EdgeInsets.only(bottom: 10),
              padding: const EdgeInsets.all(12),
              decoration: glassCardDecoration(tint: AppColors.amber, radius: 14),
              child: Text(
                widget.ownerNote,
                style: const TextStyle(fontSize: 12, color: Color(0xFFFFE1A8)),
              ),
            ),

          if (!_gate.allowed)
            Container(
              margin: const EdgeInsets.only(bottom: 10),
              padding: const EdgeInsets.all(12),
              decoration: glassCardDecoration(tint: AppColors.amber, radius: 14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    _gate.reason,
                    style: const TextStyle(fontSize: 12, color: Color(0xFFFFE1A8)),
                  ),
                  if (_gate.needsDrivewayConfirmation) ...[
                    const SizedBox(height: 10),
                    Wrap(spacing: 8, runSpacing: 4, children: [
                      FilledButton(
                        key: const Key('open_checklist'),
                        onPressed: () {
                          Navigator.pop(context);
                          widget.onOpenChecklist();
                        },
                        child: const Text('Open the checklist'),
                      ),
                      TextButton(
                        onPressed: () {
                          widget.onConfirmDrivewayTest();
                          setState(() => _gate = const WalkUpGate(WalkUpDecision.allowed));
                        },
                        child: const Text('I completed the driveway test'),
                      ),
                    ]),
                  ],
                ],
              ),
            ),

          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Enable Walk-Up Auto-Unlock',
                style: TextStyle(fontWeight: FontWeight.w600)),
            subtitle: Text(
              !_gate.allowed
                  ? (_cfg.enabled ? 'Paused — see above' : 'Unavailable — see above')
                  : _cfg.enabled
                  ? (Platform.isIOS
                      ? 'On. iPhone watches for the car in the background'
                      : 'On. Watching for the car in the background')
                  : 'Off: buttons only',
              style: const TextStyle(fontSize: 12, color: Colors.white54),
            ),
            value: _cfg.enabled && _gate.allowed,
            // When blocked the switch can only be turned OFF (clears a paused intent).
            onChanged: !paired
                ? null
                : _gate.allowed
                    ? (v) => _update(_cfg.copyWith(enabled: v))
                    : (_cfg.enabled ? (v) => _update(_cfg.copyWith(enabled: false)) : null),
          ),

          if (Platform.isAndroid && !_ignoringBatteryOpt) ...[
            const SizedBox(height: 6),
            OutlinedButton.icon(
              onPressed: () async {
                await FlutterForegroundTask.requestIgnoreBatteryOptimization();
                await _checkBatteryOpt();
              },
              icon: const Icon(Icons.battery_saver, size: 18),
              label: const Text('Disable Android Battery Optimization (Recommended)'),
            ),
          ],

          if (Platform.isIOS) ...[
            const SizedBox(height: 8),
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: const Color.fromRGBO(56, 189, 248, 0.10),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: const Color.fromRGBO(56, 189, 248, 0.30)),
              ),
              child: const Text(
                'iPhone Tip: You can also bind "Unlock Car Safely" or "Car Emergency Panic" in iOS Shortcuts to the Action Button, Lock Screen, or Control Center for instant eyes-free dark-lot access.',
                style: TextStyle(fontSize: 12, color: Color(0xFFBAE6FD)),
              ),
            ),
          ],

          const Divider(height: 24),

          // Live Purse RSSI Calibration Box
          Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: const Color(0xFF0A0B0E),
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: const Color(0xFF23252A)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    const Expanded(
                      child: Text(
                        'Calibrate for your purse or pocket',
                        style: TextStyle(fontWeight: FontWeight.w600, fontSize: 14),
                      ),
                    ),
                    TextButton(
                      onPressed: paired ? _toggleCalibration : null,
                      child: Text(_calibrating ? 'Stop' : 'Measure Live'),
                    ),
                  ],
                ),
                const Text(
                  'Stand at the driver door with the phone where you carry it, tap Measure Live, then tap Set Here.',
                  style: TextStyle(fontSize: 12, color: Colors.white54),
                ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        _liveRssi != null
                            ? 'Now: ${_dist(_liveRssi!)} ($_liveRssi dBm)'
                            : (_calibrating
                                ? 'Listening for WiCAN PRO...'
                                : 'Unlocks at ${_dist(_cfg.unlockRssiDbm)}'),
                        style: TextStyle(
                          fontSize: 14,
                          color: _liveRssi != null
                              ? AppColors.link
                              : Colors.white70,
                        ),
                      ),
                    ),
                    if (_liveRssi != null)
                      FilledButton(
                        onPressed: () {
                          final clamped = _liveRssi!.clamp(-78, -45);
                          _update(_cfg.copyWith(unlockRssiDbm: clamped));
                        },
                        child: const Text('Set Here'),
                      ),
                  ],
                ),
              ],
            ),
          ),

          const SizedBox(height: 16),

          Text(
            'Unlock when you are ${_dist(_cfg.unlockRssiDbm)} away (closer is safer)',
            style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w500),
          ),
          Slider(
            min: -78,
            max: -48,
            divisions: 30,
            value: _cfg.unlockRssiDbm.toDouble().clamp(-78, -48),
            label: _dist(_cfg.unlockRssiDbm),
            onChanged: (v) => _update(_cfg.copyWith(unlockRssiDbm: v.round())),
          ),
          const Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text('Farther', style: TextStyle(fontSize: 12, color: AppColors.textSecondary)),
              Text('At the glass', style: TextStyle(fontSize: 12, color: AppColors.textSecondary)),
            ],
          ),
          const SizedBox(height: 6),
          const Text(
            'Distances are estimates: a purse, your body or a parked car weakens the signal.',
            style: TextStyle(fontSize: 12, color: AppColors.textSecondary),
          ),

          const SizedBox(height: 16),

          Text(
            'Time away before it is ready again: ${_cfg.awayCooldownSeconds} s',
            style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w500),
          ),
          Slider(
            min: 30,
            max: 300,
            divisions: 9,
            value: _cfg.awayCooldownSeconds.toDouble().clamp(30, 300),
            label: '${_cfg.awayCooldownSeconds}s',
            onChanged: (v) => _update(_cfg.copyWith(awayCooldownSeconds: v.round())),
          ),

          const Divider(height: 22),

          SwitchListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            title: const Text('Welcome Lights First'),
            subtitle: Text(
              'Flashes the lights at ${_dist(_cfg.welcomeLightsRssiDbm)}. Can delay the unlock by a few seconds',
              style: const TextStyle(fontSize: 12, color: Colors.white54),
            ),
            value: _cfg.stage1WelcomeLights,
            onChanged: (v) => _update(_cfg.copyWith(stage1WelcomeLights: v)),
          ),

          SwitchListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            title: const Text('Ask Before Unlocking'),
            subtitle: const Text(
              'Shows an Unlock button in the notification instead of unlocking by itself',
              style: TextStyle(fontSize: 12, color: Colors.white54),
            ),
            value: _cfg.requireTapConfirmation,
            onChanged: (v) => _update(_cfg.copyWith(requireTapConfirmation: v)),
          ),

          SwitchListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            title: const Text('Never Unlock While the Engine Runs'),
            subtitle: Text(
              'The phone checks the car battery first (${_cfg.runningVoltageCutoff.toStringAsFixed(1)} V or more means running)',
              style: const TextStyle(fontSize: 12, color: Colors.white54),
            ),
            value: _cfg.enableVoltageInterlock,
            onChanged: (v) => _update(_cfg.copyWith(enableVoltageInterlock: v)),
          ),

          const Divider(height: 22),

          SwitchListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            title: const Text('"Lock Me In" Button After Unlock'),
            subtitle: const Text(
              'Big one-tap lock on the home screen and in the notification once you are seated',
              style: TextStyle(fontSize: 12, color: Colors.white54),
            ),
            value: _cfg.lockMeInPrompt,
            onChanged: (v) => _update(_cfg.copyWith(lockMeInPrompt: v)),
          ),

          SwitchListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            title: const Text('Relock If I Walk Away'),
            subtitle: Text(
              'Within ${(_cfg.walkAwayRelockWindowSeconds / 60).round()} min of an unlock, locks again if '
              'you get ${_dist(_cfg.walkAwayLockRssiDbm)} away. '
              'Needs the walk-up guard on.',
              style: const TextStyle(fontSize: 12, color: Colors.white54),
            ),
            value: _cfg.walkAwayRelock,
            onChanged: (v) => _update(_cfg.copyWith(walkAwayRelock: v)),
          ),
          if (_cfg.walkAwayRelock)
            Slider(
              min: -90,
              max: -70,
              divisions: 20,
              value: _cfg.walkAwayLockRssiDbm.toDouble().clamp(-90, -70),
              label: _dist(_cfg.walkAwayLockRssiDbm),
              onChanged: (v) => _update(_cfg.copyWith(walkAwayLockRssiDbm: v.round())),
            ),

          const SizedBox(height: 14),
          if (_cfg.enabled && _gate.allowed)
            OutlinedButton.icon(
              onPressed: () {
                widget.onForceArmTest();
                Navigator.pop(context);
              },
              icon: const Icon(Icons.science_outlined, size: 18),
              label: const Text('Arm Immediately (Driveway Test Only)'),
            ),
        ],
      ),
    );
  }
}
