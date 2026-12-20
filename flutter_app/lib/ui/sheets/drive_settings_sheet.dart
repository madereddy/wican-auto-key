import 'package:flutter/material.dart';

import '../../models/drive_settings.dart';
import '../../models/telemetry_models.dart';

Future<void> showDriveSettingsSheet({
  required BuildContext context,
  required DriveSettings settings,
  required ValueChanged<DriveSettings> onChanged,
}) {
  return showModalBottomSheet<void>(
    context: context,
    backgroundColor: const Color(0xFF141518),
    isScrollControlled: true,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
    ),
    builder: (ctx) => _DriveSettingsSheetBody(
      initial: settings,
      onChanged: onChanged,
    ),
  );
}

class _DriveSettingsSheetBody extends StatefulWidget {
  final DriveSettings initial;
  final ValueChanged<DriveSettings> onChanged;

  const _DriveSettingsSheetBody({
    required this.initial,
    required this.onChanged,
  });

  @override
  State<_DriveSettingsSheetBody> createState() => _DriveSettingsSheetBodyState();
}

class _DriveSettingsSheetBodyState extends State<_DriveSettingsSheetBody> {
  late DriveSettings _s;

  @override
  void initState() {
    super.initState();
    _s = widget.initial;
  }

  void _update(DriveSettings next) {
    setState(() => _s = next);
    widget.onChanged(next);
  }

  String _fmtTemp(double c) {
    final v = TelemetryUnits.convertValue(c, '°C', _s.units).round();
    final u = _s.units == UnitSystem.imperial ? '°F' : '°C';
    return '$v$u';
  }

  @override
  Widget build(BuildContext context) {
    return DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.82,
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
          const Text(
            'Cockpit & Alert Settings',
            style: TextStyle(fontSize: 18, fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: 14),

          // Display Units
          Row(
            children: [
              const Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('Display Units', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w500)),
                    Text('Temperature, speed & pressure',
                        style: TextStyle(fontSize: 12, color: Colors.white54)),
                  ],
                ),
              ),
              SegmentedButton<UnitSystem>(
                segments: const [
                  ButtonSegment(value: UnitSystem.imperial, label: Text('°F / MPH')),
                  ButtonSegment(value: UnitSystem.metric, label: Text('°C / KMH')),
                ],
                selected: {_s.units},
                onSelectionChanged: (sel) => _update(_s.copyWith(units: sel.first)),
              ),
            ],
          ),

          const Divider(height: 24),

          SwitchListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            title: const Text('Keep Screen Awake in Drive Mode'),
            subtitle: const Text(
              'Prevents display sleep while mounted on the dash',
              style: TextStyle(fontSize: 12, color: Colors.white54),
            ),
            value: _s.keepScreenAwakeInDrive,
            onChanged: (v) => _update(_s.copyWith(keepScreenAwakeInDrive: v)),
          ),

          SwitchListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            title: const Text('Auto-Switch to Drive on Engine Start'),
            subtitle: const Text(
              'Opens Drive Cockpit when RPM > 400 and returns home when parked',
              style: TextStyle(fontSize: 12, color: Colors.white54),
            ),
            value: _s.autoSwitchToDriveOnStart,
            onChanged: (v) => _update(_s.copyWith(autoSwitchToDriveOnStart: v)),
          ),

          SwitchListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            title: const Text('Audible Thermal Alert Chime'),
            subtitle: const Text(
              'Plays system alert chime when coolant, CVT, or oil crosses ceiling',
              style: TextStyle(fontSize: 12, color: Colors.white54),
            ),
            value: _s.enableAlertChime,
            onChanged: (v) => _update(_s.copyWith(enableAlertChime: v)),
          ),

          SwitchListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            title: const Text('Alert Haptic Vibration'),
            subtitle: const Text(
              'Tactile pulse on thermal or alternator warnings (30s cooldown)',
              style: TextStyle(fontSize: 12, color: Colors.white54),
            ),
            value: _s.enableAlertHaptics,
            onChanged: (v) => _update(_s.copyWith(enableAlertHaptics: v)),
          ),

          const Divider(height: 24),

          const Text(
            'CUSTOM THERMAL ALERT CEILINGS',
            style: TextStyle(
              fontSize: 11,
              letterSpacing: 1.4,
              color: Colors.white38,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 12),

          Text(
            'Coolant Critical Alert: ${_fmtTemp(_s.coolantCriticalC)} (Warn ${_fmtTemp(_s.coolantCautionC)})',
            style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w500),
          ),
          Slider(
            min: 98,
            max: 115,
            divisions: 17,
            value: _s.coolantCriticalC.clamp(98, 115),
            label: _fmtTemp(_s.coolantCriticalC),
            onChanged: (v) => _update(
              _s.copyWith(
                coolantCriticalC: v,
                coolantCautionC: (v - 6.0).clamp(90, 110),
              ),
            ),
          ),

          const SizedBox(height: 6),

          Text(
            'CVT Fluid Critical Alert: ${_fmtTemp(_s.cvtCriticalC)} (Warn ${_fmtTemp(_s.cvtCautionC)})',
            style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w500),
          ),
          Slider(
            min: 100,
            max: 130,
            divisions: 30,
            value: _s.cvtCriticalC.clamp(100, 130),
            label: _fmtTemp(_s.cvtCriticalC),
            onChanged: (v) => _update(
              _s.copyWith(
                cvtCriticalC: v,
                cvtCautionC: (v - 10.0).clamp(90, 120),
              ),
            ),
          ),

          const SizedBox(height: 6),

          Text(
            'Oil Temp Critical Alert: ${_fmtTemp(_s.oilCriticalC)} (Warn ${_fmtTemp(_s.oilCautionC)})',
            style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w500),
          ),
          Slider(
            min: 118,
            max: 145,
            divisions: 27,
            value: _s.oilCriticalC.clamp(118, 145),
            label: _fmtTemp(_s.oilCriticalC),
            onChanged: (v) => _update(
              _s.copyWith(
                oilCriticalC: v,
                oilCautionC: (v - 8.0).clamp(110, 135),
              ),
            ),
          ),

          const SizedBox(height: 10),
          Align(
            alignment: Alignment.centerRight,
            child: TextButton(
              onPressed: () => _update(
                _s.copyWith(
                  coolantCautionC: 101.0,
                  coolantCriticalC: 107.0,
                  cvtCautionC: 105.0,
                  cvtCriticalC: 115.0,
                  oilCautionC: 124.0,
                  oilCriticalC: 132.0,
                ),
              ),
              child: const Text('Reset Threshold Defaults'),
            ),
          ),
        ],
      ),
    );
  }
}
