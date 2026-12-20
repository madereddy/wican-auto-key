import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';
import 'package:flutter_foreground_task/flutter_foreground_task.dart';

import '../../models/vehicle_profile.dart';
import '../../protocol/wican_ble_http.dart';
import '../../services/capability_enforcement.dart';

/// Dedicated Walk-Up Safety & Purse RSSI Calibration sheet (Android + iOS).
Future<void> showSafetyProximitySheet({
  required BuildContext context,
  required VehicleProfile vehicle,
  required WalkUpGate walkUpGate,
  required VoidCallback onConfirmDrivewayTest,
  required ValueChanged<ProximityConfig> onSaveConfig,
  required VoidCallback onForceArmTest,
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
    ),
  );
}

class _SafetyProximityContent extends StatefulWidget {
  final VehicleProfile vehicle;
  final WalkUpGate walkUpGate;
  final VoidCallback onConfirmDrivewayTest;
  final ValueChanged<ProximityConfig> onSaveConfig;
  final VoidCallback onForceArmTest;

  const _SafetyProximityContent({
    required this.vehicle,
    required this.walkUpGate,
    required this.onConfirmDrivewayTest,
    required this.onSaveConfig,
    required this.onForceArmTest,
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
          Center(
            child: Container(
              width: 36,
              height: 4,
              decoration: BoxDecoration(
                color: Colors.white24,
                borderRadius: BorderRadius.circular(2),
              ),
            ),
          ),
          const SizedBox(height: 14),
          Row(
            children: [
              const Icon(Icons.shield_outlined, color: Color(0xFF22C55E)),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Walk-Up Safety • ${widget.vehicle.name}',
                  style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w600),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          const Text(
            'Designed for dark parking lots: unlocks only at close door-handle range after a full walk-away cooldown.',
            style: TextStyle(fontSize: 12, color: Colors.white60),
          ),
          const SizedBox(height: 14),

          if (!paired)
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: const Color.fromRGBO(245, 158, 11, 0.14),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: const Color.fromRGBO(245, 158, 11, 0.4)),
              ),
              child: const Text(
                'Pair this vehicle to its WiCAN PRO first before enabling walk-up auto-unlock.',
                style: TextStyle(fontSize: 12, color: Color(0xFFFCD34D)),
              ),
            ),

          if (!_gate.allowed)
            Container(
              margin: const EdgeInsets.only(bottom: 10),
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: const Color.fromRGBO(245, 158, 11, 0.14),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: const Color.fromRGBO(245, 158, 11, 0.4)),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    _gate.reason,
                    style: const TextStyle(fontSize: 12, color: Color(0xFFFCD34D)),
                  ),
                  if (_gate.needsDrivewayConfirmation)
                    Align(
                      alignment: Alignment.centerRight,
                      child: TextButton(
                        onPressed: () {
                          widget.onConfirmDrivewayTest();
                          setState(() => _gate = const WalkUpGate(WalkUpDecision.allowed));
                        },
                        child: const Text('I completed the driveway test'),
                      ),
                    ),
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
                      ? 'iOS CoreBluetooth State Restoration active (${_cfg.unlockScriptName})'
                      : 'Android Foreground BLE guard active (${_cfg.unlockScriptName})')
                  : 'Off — manual remote buttons only',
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
                        'Purse / Pocket RSSI Calibration',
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
                  'Stand right next to the driver door handle with the phone inside a purse or pocket, tap Measure Live, then lock in the reading.',
                  style: TextStyle(fontSize: 12, color: Colors.white54),
                ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        _liveRssi != null
                            ? 'Live Signal: $_liveRssi dBm'
                            : (_calibrating
                                ? 'Listening for WiCAN PRO...'
                                : 'Current Doorstep: ${_cfg.unlockRssiDbm} dBm'),
                        style: TextStyle(
                          fontFamily: 'monospace',
                          fontSize: 14,
                          color: _liveRssi != null
                              ? const Color(0xFF38BDF8)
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
            'Doorstep Unlock Range: ${_cfg.unlockRssiDbm} dBm (Tighter = Safer)',
            style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w500),
          ),
          Slider(
            min: -78,
            max: -48,
            divisions: 30,
            value: _cfg.unlockRssiDbm.toDouble().clamp(-78, -48),
            label: '${_cfg.unlockRssiDbm} dBm',
            onChanged: (v) => _update(_cfg.copyWith(unlockRssiDbm: v.round())),
          ),
          const Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text('~12 ft (-78)', style: TextStyle(fontSize: 11, color: Colors.white38)),
              Text('~4 ft (-62)', style: TextStyle(fontSize: 11, color: Color(0xFF22C55E))),
              Text('At glass (-48)', style: TextStyle(fontSize: 11, color: Colors.white38)),
            ],
          ),

          const SizedBox(height: 16),

          Text(
            'Away Cooldown Before Re-Arming: ${_cfg.awayCooldownSeconds}s',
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
            title: const Text('Stage 1 Welcome Lights (~10–15 ft)'),
            subtitle: Text(
              'Illuminates area around car at ${_cfg.welcomeLightsRssiDbm} dBm before doors unlock',
              style: const TextStyle(fontSize: 12, color: Colors.white54),
            ),
            value: _cfg.stage1WelcomeLights,
            onChanged: (v) => _update(_cfg.copyWith(stage1WelcomeLights: v)),
          ),

          SwitchListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            title: const Text('Require Tap-to-Confirm on Lock Screen'),
            subtitle: const Text(
              'Posts an "Unlock Now" notification button instead of silent purse unlock',
              style: TextStyle(fontSize: 12, color: Colors.white54),
            ),
            value: _cfg.requireTapConfirmation,
            onChanged: (v) => _update(_cfg.copyWith(requireTapConfirmation: v)),
          ),

          SwitchListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            title: const Text('Engine-Running Voltage Interlock'),
            subtitle: Text(
              'Refuses auto-unlock if 12V reads ≥ ${_cfg.runningVoltageCutoff.toStringAsFixed(1)} V (engine running)',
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
              'the signal fades below ${_cfg.walkAwayLockRssiDbm} dBm (you turned back). '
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
              label: '${_cfg.walkAwayLockRssiDbm} dBm',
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
