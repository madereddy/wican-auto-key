// SPDX-License-Identifier: MPL-2.0
//
// Practice mode: a pretend Corolla driven by the app's real command and
// walk-up logic (services/practice/practice_session.dart). It never touches
// Bluetooth, the saved cars or the background guard, and says "practice" on
// screen the whole time.
import 'dart:async';

import 'package:flutter/material.dart';

import '../../models/vehicle_capabilities.dart';
import '../../services/practice/practice_session.dart';
import '../../services/proximity_engine.dart';
import '../../services/signal_distance.dart';
import '../../services/trouble_codes.dart';
import '../sheets/activity_sheet.dart' show ActivityRow;
import '../sheets/health_scan_sheet.dart';
import '../theme/app_theme.dart';
import '../widgets/car3d/car_model.dart';
import '../widgets/car3d/car_openings.dart';
import '../widgets/home_controls.dart';
import '../widgets/vehicle_silhouette.dart';

class PracticeScreen extends StatefulWidget {
  final VehicleCapabilities caps;
  final bool metric;

  /// Real time between two samples of the guard (2 s of practice time each).
  final Duration tickEvery;

  const PracticeScreen({
    super.key,
    required this.caps,
    this.metric = false,
    this.tickEvery = const Duration(milliseconds: 200),
  });

  @override
  State<PracticeScreen> createState() => _PracticeScreenState();
}

class _PracticeScreenState extends State<PracticeScreen> {
  late final PracticeSession _s = PracticeSession(
    caps: widget.caps,
    onChanged: () {
      if (mounted) setState(_onSession);
    },
  );
  late final Timer _timer = Timer.periodic(widget.tickEvery, (_) => _s.tick());
  Timer? _flashOff;
  Timer? _messageOff;
  int _flashesSeen = 0;
  String? _message;
  bool _flashing = false;
  HealthScanLog _health = const HealthScanLog();

  @override
  void initState() {
    super.initState();
    _timer; // start sampling
  }

  @override
  void dispose() {
    _timer.cancel();
    _flashOff?.cancel();
    _messageOff?.cancel();
    _s.close();
    super.dispose();
  }

  void _onSession() {
    if (_s.message != null) {
      _message = _s.message;
      _s.message = null;
      _messageOff?.cancel();
      _messageOff = Timer(const Duration(seconds: 4), () {
        if (mounted) setState(() => _message = null);
      });
    }
    if (_s.flashes != _flashesSeen) {
      _flashesSeen = _s.flashes;
      _flashing = true;
      _flashOff?.cancel();
      _flashOff = Timer(const Duration(milliseconds: 650), () {
        if (mounted) setState(() => _flashing = false);
      });
    }
  }

  String get _guardState => switch (_s.guardState) {
        ProximityState.disarmed => 'Off',
        ProximityState.cooldownWaitingAway => 'Waiting for you to walk away',
        ProximityState.armedAway => 'Ready',
        ProximityState.approaching => 'You are at the door',
      };

  String get _distanceText {
    final ft = _s.distanceFeet;
    if (ft > PracticeSession.rangeFeet) return 'Out of range';
    return approxDistance(approxDbm(ft), metric: widget.metric);
  }

  void _openHealth() {
    showHealthScanSheet(
      context: context,
      vehicleName: _s.vehicle.displayName,
      log: _health,
      onScan: () async {
        final scan = await _s.healthScan();
        if (scan != null) _health = _health.add(scan);
        return (log: _health, error: scan == null ? 'Another practice command is running. Try again.' : null);
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final v = _s.vehicle;
    final busy = _s.runner.busy;
    return Scaffold(
      appBar: AppBar(
        backgroundColor: AppColors.canvas,
        surfaceTintColor: Colors.transparent,
        title: const Text('Practice Mode', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w600)),
      ),
      body: SafeArea(
        child: Column(
          children: [
            Container(
              width: double.infinity,
              color: AppColors.amber,
              padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 8),
              child: const Text(
                'Practice: this is a pretend car. Nothing is sent to a real one.',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: Colors.black),
              ),
            ),
            Expanded(
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 620),
                  child: ListView(
                    padding: const EdgeInsets.only(bottom: 28),
                    children: [
                      SizedBox(
                        height: 210,
                        child: Stack(children: [
                          Padding(
                            padding: const EdgeInsets.only(top: 14),
                            child: VehicleHeroStage(
                              shape: CarShape.forVehicle(v),
                              bodyStyle: v.bodyStyle,
                              paintColor: v.paintColor,
                              connected: _s.link.isConnected,
                              proximityArmed: _s.guardState == ProximityState.armedAway,
                              flashLights: _flashing,
                              openings: CarOpenings(trunk: _s.car.trunkOpen ? 1 : 0),
                              height: 190,
                            ),
                          ),
                          Positioned(
                            top: 6,
                            left: 40,
                            right: 40,
                            child: IgnorePointer(
                              child: Center(child: StatusToastPill(message: _message, ok: _s.messageOk)),
                            ),
                          ),
                        ]),
                      ),
                      Text(
                        '${_s.car.locked ? 'Locked' : 'Unlocked'}'
                        '${_s.car.trunkOpen ? ' · Trunk open' : ''}'
                        ' · Engine ${_s.car.engineOn ? 'on' : 'off'}',
                        key: const Key('practice_state'),
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w500,
                          color: _s.car.locked ? AppColors.textPrimary : AppColors.amber,
                        ),
                      ),
                      if (_s.car.trunkOpen)
                        Center(
                          child: TextButton(
                            key: const Key('practice_close_trunk'),
                            onPressed: () => setState(() => _s.car.trunkOpen = false),
                            child: const Text('Close the trunk by hand'),
                          ),
                        ),
                      const SizedBox(height: 18),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                        children: [
                          for (final a in v.resolveQuickActions(const ['lock', 'unlock', 'trunk', 'horn', 'panic']))
                            HoldActionButton(
                              key: ValueKey('practice_${a.id}'),
                              icon: a.icon,
                              label: a.label,
                              size: 56,
                              enabled: !busy,
                              running: _s.runningActionId == a.id,
                              requireHold: a.requireLongPress,
                              destructive: a.id == 'panic',
                              onActivate: () => _s.run(a.scriptName, a.label, actionId: a.id),
                              onHoldHint: () => setState(() => _message = 'Hold ${a.label} until the ring fills'),
                            ),
                        ],
                      ),
                      const SizedBox(height: 24),
                      _walkUpCard(),
                      _engineAndHealth(),
                      if (!_s.activity.isEmpty)
                        Padding(
                          padding: const EdgeInsets.fromLTRB(22, 4, 22, 0),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              const Text('What happened', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
                              for (final e in _s.activity.entries.take(8)) ActivityRow(entry: e),
                            ],
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _walkUpCard() {
    return MenuGroup(
      title: 'Walk-up unlock',
      children: [
        SwitchListTile(
          key: const Key('practice_walkup'),
          title: Text(_guardState, key: const Key('practice_guard')),
          subtitle: Text(_s.guardLine, style: const TextStyle(fontSize: 12.5, color: AppColors.textSecondary)),
          value: _s.walkUpOn,
          onChanged: _s.setWalkUp,
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('Your distance from the car: $_distanceText', style: const TextStyle(fontSize: 14)),
              Slider(
                key: const Key('practice_distance'),
                min: PracticeSession.doorFeet,
                max: PracticeSession.farFeet,
                value: _s.distanceFeet.clamp(PracticeSession.doorFeet, PracticeSession.farFeet),
                onChanged: _s.setDistance,
              ),
              Row(children: [
                Expanded(
                  child: OutlinedButton(
                    key: const Key('practice_away'),
                    onPressed: () => _s.walkTo(PracticeSession.farFeet),
                    child: const Text('Walk away'),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: FilledButton(
                    key: const Key('practice_approach'),
                    onPressed: () => _s.walkTo(PracticeSession.doorFeet),
                    child: const Text('Walk to the car'),
                  ),
                ),
              ]),
              const SizedBox(height: 10),
              const Text(
                'Try it: walk away, wait until it says Ready, then walk back. It needs 90 seconds away; '
                'practice time runs 10 times faster. Walk away again after it unlocks and it relocks.',
                style: TextStyle(fontSize: 12.5, height: 1.4, color: AppColors.textSecondary),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _engineAndHealth() {
    return MenuGroup(
      title: 'The pretend car',
      children: [
        SwitchListTile(
          key: const Key('practice_engine'),
          title: const Text('Engine running'),
          subtitle: const Text('Walk-up and trunk are refused while it runs',
              style: TextStyle(fontSize: 12.5, color: AppColors.textSecondary)),
          value: _s.car.engineOn,
          onChanged: _s.setEngine,
        ),
        MenuRow(
          icon: Icons.health_and_safety_outlined,
          title: 'Check Engine',
          subtitle: 'Read a made-up trouble code',
          onTap: _openHealth,
        ),
      ],
    );
  }
}
