// SPDX-License-Identifier: MPL-2.0
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../models/pack_identity.dart';
import '../../models/vehicle_capabilities.dart';
import '../../models/vehicle_profile.dart';
import '../../services/capability_enforcement.dart';
import '../theme/app_theme.dart';
import '../widgets/sheet_chrome.dart';

/// Scripts that need a deliberate hold, like their quick controls: the trunk
/// and panic (contract), plus any non-contract script whose effect the app
/// cannot know (bring-up probes).
const Set<String> kHoldToRunScripts = {'veh_trunk', 'veh_panic'};

const String kAllUnverifiedNote =
    'Not proven on a real car yet. Try each one in a safe place first.';

/// How one row of the Controls sheet presents a script.
class ControlEntry {
  final String script;
  final String label;
  final String hint;
  final IconData icon;

  /// Quick-control id (drives the spinner on the home bar), or null.
  final String? actionId;

  const ControlEntry(this.script, this.label, this.hint, this.icon, [this.actionId]);
}

List<ControlEntry> contractControlEntries(VehicleProfile vehicle) => [
      const ControlEntry('veh_lock', 'Lock', 'All doors', Icons.lock_outline_rounded, 'lock'),
      const ControlEntry('veh_unlock', 'Unlock', 'All doors', Icons.lock_open_rounded, 'unlock'),
      const ControlEntry('veh_unlock_safe', 'Walk-up unlock',
          'What the walk-up guard runs: engine-off check, welcome lights', Icons.directions_walk_rounded),
      ControlEntry('veh_trunk', vehicle.trunkLabel, 'Engine-off check · hold to open',
          Icons.directions_car_filled_outlined, 'trunk'),
      const ControlEntry('veh_lights', 'Welcome lights', 'Exterior lights, then off',
          Icons.wb_sunny_outlined, 'lights'),
      const ControlEntry('veh_horn', 'Horn', 'One short chirp', Icons.volume_up_outlined, 'horn'),
      const ControlEntry('veh_panic', 'Panic', 'Horn + lights cycles · hold to start',
          Icons.campaign_outlined, 'panic'),
      const ControlEntry('veh_health_check', 'Health scan', 'Read trouble codes (read-only)',
          Icons.health_and_safety_outlined, 'dtc_scan'),
      const ControlEntry('veh_info', 'Identify scripts', 'Which car the WiCAN scripts are for (read-only)',
          Icons.fingerprint_rounded),
    ];

/// Tesla-style Controls sheet: every contract command for this car with its
/// honest status. Every row goes through [gateScript], so a placeholder or
/// unsupported script is shown as unavailable and never offered; the trunk,
/// panic and unknown extra scripts need a hold, like on the home bar.
///
/// [installedScripts] is what the WiCAN listed (`GET /api/scripts`); empty
/// when unknown (not connected), so nothing is flagged as missing.
Future<void> showBerryScriptsSheet({
  required BuildContext context,
  required VehicleProfile vehicle,
  required VehicleCapabilities caps,
  required PackIdentity identity,
  required bool connected,
  required bool busy,
  required List<String> installedScripts,
  required void Function(String script, String label, String? actionId) onRunScript,
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    builder: (ctx) => DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.78,
      maxChildSize: 0.94,
      builder: (ctx, scroll) => ControlsSheetBody(
        scrollController: scroll,
        vehicle: vehicle,
        caps: caps,
        identity: identity,
        connected: connected,
        busy: busy,
        installedScripts: installedScripts,
        onRun: (script, label, actionId) {
          Navigator.pop(ctx);
          onRunScript(script, label, actionId);
        },
      ),
    ),
  );
}

class ControlsSheetBody extends StatelessWidget {
  final ScrollController? scrollController;
  final VehicleProfile vehicle;
  final VehicleCapabilities caps;
  final PackIdentity identity;
  final bool connected;
  final bool busy;
  final List<String> installedScripts;
  final void Function(String script, String label, String? actionId) onRun;

  const ControlsSheetBody({
    super.key,
    this.scrollController,
    required this.vehicle,
    required this.caps,
    required this.identity,
    required this.connected,
    required this.busy,
    required this.installedScripts,
    required this.onRun,
  });

  @override
  Widget build(BuildContext context) {
    final paired = vehicle.bleDeviceId != null;
    final known = installedScripts.toSet();
    final entries = contractControlEntries(vehicle);
    final extras = installedScripts
        .where((s) => !kContractScripts.contains(s))
        .toList()
      ..sort();

    // One line for the whole sheet instead of the same chip on every row. As
    // soon as some commands are proven, the chips come back to tell them apart.
    final usable = [
      for (final e in entries)
        if (!kReadOnlyScripts.contains(e.script) && gateScript(e.script, caps, identity).allowed)
          caps.statusOf(e.script),
    ];
    final allUnverified = usable.isNotEmpty && usable.every((s) => s == CapabilityStatus.unverified);

    final String subtitle;
    if (!paired) {
      subtitle = 'Pair this car\'s WiCAN PRO to send commands.';
    } else if (caps.isFallback) {
      subtitle = '${caps.displayName}: live data only, no commands yet.';
    } else {
      subtitle = '${caps.displayName} · ${_tierLabel(caps.tier)}';
    }

    return ListView(
      controller: scrollController,
      padding: const EdgeInsets.fromLTRB(20, 14, 20, 28),
      children: [
        SheetHeader(title: 'Controls', subtitle: subtitle),
        if (identity.isMismatch) ...[
          const SizedBox(height: 12),
          _Notice(text: identityMismatchMessage(caps, identity), color: AppColors.danger),
        ],
        if (caps.ownerNote.isNotEmpty) ...[
          const SizedBox(height: 12),
          _Notice(text: caps.ownerNote, color: AppColors.amber),
        ],
        if (allUnverified) ...[
          const SizedBox(height: 12),
          const _Notice(text: kAllUnverifiedNote, color: AppColors.amber),
        ],
        const SizedBox(height: 14),
        _Group(children: [
          for (final e in entries)
            _ControlRow(
              entry: e,
              gate: gateScript(e.script, caps, identity),
              status: caps.capabilityOf(e.script).status,
              hideUnverified: allUnverified,
              missingOnWican: known.isNotEmpty && !known.contains(e.script),
              enabled: paired && !busy,
              requireHold: kHoldToRunScripts.contains(e.script),
              onRun: () => onRun(e.script, e.label, e.actionId),
            ),
        ]),
        if (extras.isNotEmpty) ...[
          const _SectionLabel('Other scripts on this WiCAN'),
          _Group(children: [
            for (final s in extras)
              _ControlRow(
                entry: ControlEntry(s, s, 'Not part of the standard set · hold to run', Icons.code_rounded),
                gate: gateScript(s, caps, identity),
                status: null,
                monoTitle: true,
                missingOnWican: false,
                enabled: paired && !busy,
                requireHold: true,
                onRun: () => onRun(s, s, null),
              ),
          ]),
        ],
        const SizedBox(height: 14),
        Text(
          connected
              ? (known.isEmpty
                  ? 'The WiCAN did not list its scripts.'
                  : '${known.length} scripts installed on the WiCAN.')
              : 'Commands connect over Bluetooth on demand and release the link right after.',
          textAlign: TextAlign.center,
          style: const TextStyle(fontSize: 11.5, color: AppColors.textTertiary),
        ),
      ],
    );
  }

  static String _tierLabel(SupportTier t) => switch (t) {
        SupportTier.full => 'full support',
        SupportTier.partial => 'partial support',
        SupportTier.telemetryOnly => 'live data only',
      };
}

class _SectionLabel extends StatelessWidget {
  final String text;
  const _SectionLabel(this.text);

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(6, 18, 6, 8),
        child: Text(
          text.toUpperCase(),
          style: const TextStyle(
            fontSize: 11,
            letterSpacing: 1.2,
            fontWeight: FontWeight.w600,
            color: AppColors.textTertiary,
          ),
        ),
      );
}

class _Group extends StatelessWidget {
  final List<Widget> children;
  const _Group({required this.children});

  @override
  Widget build(BuildContext context) {
    final rows = <Widget>[];
    for (var i = 0; i < children.length; i++) {
      if (i > 0) rows.add(const Divider(height: 1, indent: 62, color: AppColors.hairline));
      rows.add(children[i]);
    }
    return DecoratedBox(
      decoration: BoxDecoration(
        color: AppColors.surfaceRaised,
        borderRadius: BorderRadius.circular(AppRadii.card),
        border: Border.all(color: AppColors.hairline),
      ),
      child: Column(children: rows),
    );
  }
}

class _Notice extends StatelessWidget {
  final String text;
  final Color color;
  const _Notice({required this.text, required this.color});

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.all(12),
        decoration: glassCardDecoration(tint: color, radius: 14),
        child: Text(text, style: TextStyle(fontSize: 12, color: color)),
      );
}

class _ControlRow extends StatelessWidget {
  final ControlEntry entry;
  final ScriptGate gate;
  final CapabilityStatus? status;
  final bool missingOnWican;
  final bool enabled;
  final bool requireHold;
  final bool monoTitle;

  /// The sheet already said that every command here is unverified.
  final bool hideUnverified;
  final VoidCallback onRun;

  const _ControlRow({
    required this.entry,
    required this.gate,
    required this.status,
    required this.missingOnWican,
    required this.enabled,
    required this.requireHold,
    required this.onRun,
    this.monoTitle = false,
    this.hideUnverified = false,
  });

  @override
  Widget build(BuildContext context) {
    final allowed = gate.allowed;
    final readOnly = kReadOnlyScripts.contains(entry.script);
    final String detail;
    if (!allowed) {
      detail = gate.reason;
    } else if (missingOnWican) {
      detail = 'Not installed on the WiCAN';
    } else {
      detail = entry.hint;
    }
    final tint = entry.script == 'veh_panic' && allowed ? AppColors.danger : Colors.white;

    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 10, 10, 10),
      child: Row(
        children: [
          Container(
            width: 36,
            height: 36,
            decoration: BoxDecoration(
              color: tint.withValues(alpha: allowed ? 0.10 : 0.04),
              borderRadius: BorderRadius.circular(11),
            ),
            child: Icon(
              entry.icon,
              size: 19,
              color: allowed
                  ? (entry.script == 'veh_panic' ? const Color(0xFFFF9EA1) : Colors.white70)
                  : AppColors.textTertiary,
            ),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Flexible(
                      child: Text(
                        entry.label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w500,
                          fontFamily: monoTitle ? 'monospace' : null,
                          color: allowed ? AppColors.textPrimary : AppColors.textSecondary,
                        ),
                      ),
                    ),
                    if (!(hideUnverified && gate.unverified && !readOnly)) ...[
                      const SizedBox(width: 8),
                      StatusChip.forScript(status: status, gate: gate, readOnly: readOnly),
                    ],
                  ],
                ),
                const SizedBox(height: 2),
                Text(
                  detail,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 11.5,
                    color: missingOnWican && allowed ? AppColors.amber : AppColors.textTertiary,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          if (allowed)
            RunPillButton(
              key: ValueKey('run_${entry.script}'),
              label: requireHold ? 'Hold' : 'Run',
              requireHold: requireHold,
              destructive: entry.script == 'veh_panic',
              enabled: enabled,
              onRun: onRun,
            ),
        ],
      ),
    );
  }
}

/// Verified / Unverified / Read-only / Not available.
class StatusChip extends StatelessWidget {
  final String text;
  final Color color;
  const StatusChip({super.key, required this.text, required this.color});

  factory StatusChip.forScript({
    required CapabilityStatus? status,
    required ScriptGate gate,
    required bool readOnly,
  }) {
    if (!gate.allowed) {
      return const StatusChip(text: 'Not available', color: AppColors.textTertiary);
    }
    if (readOnly) return const StatusChip(text: 'Read-only', color: AppColors.link);
    if (status == CapabilityStatus.verified) {
      return const StatusChip(text: 'Verified', color: AppColors.armed);
    }
    if (gate.unverified) return const StatusChip(text: 'Unverified', color: AppColors.amber);
    return const StatusChip(text: 'Custom', color: AppColors.textSecondary);
  }

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.12),
          borderRadius: BorderRadius.circular(6),
        ),
        child: Text(
          text.toUpperCase(),
          style: TextStyle(fontSize: 9.5, letterSpacing: 0.6, fontWeight: FontWeight.w700, color: color),
        ),
      );
}

/// Small pill run button. With [requireHold] the pill fills while held and
/// fires only when full (~0.9 s); an early release sends nothing.
class RunPillButton extends StatefulWidget {
  final String label;
  final bool requireHold;
  final bool destructive;
  final bool enabled;
  final VoidCallback onRun;
  final Duration holdDuration;

  const RunPillButton({
    super.key,
    required this.label,
    required this.onRun,
    this.requireHold = false,
    this.destructive = false,
    this.enabled = true,
    this.holdDuration = const Duration(milliseconds: 900),
  });

  @override
  State<RunPillButton> createState() => _RunPillButtonState();
}

class _RunPillButtonState extends State<RunPillButton> with SingleTickerProviderStateMixin {
  late final AnimationController _hold = AnimationController(vsync: this, duration: widget.holdDuration)
    ..addStatusListener((s) {
      if (s == AnimationStatus.completed && _holding) {
        _holding = false;
        HapticFeedback.heavyImpact();
        widget.onRun();
      }
    });
  bool _holding = false;

  @override
  void dispose() {
    _hold.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final on = widget.enabled;
    final accent = widget.destructive ? AppColors.danger : Colors.white;
    final fg = !on ? AppColors.textTertiary : (widget.destructive ? const Color(0xFFFF9EA1) : Colors.white);
    return Semantics(
      button: true,
      enabled: on,
      label: widget.requireHold ? 'Hold to run' : 'Run',
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: on && !widget.requireHold ? widget.onRun : null,
        onTapDown: on && widget.requireHold
            ? (_) {
                _holding = true;
                HapticFeedback.selectionClick();
                _hold.forward(from: 0);
              }
            : null,
        onTapUp: on && widget.requireHold ? (_) => _cancel() : null,
        onTapCancel: on && widget.requireHold ? _cancel : null,
        child: AnimatedBuilder(
          animation: _hold,
          builder: (_, _) => Container(
            width: 64,
            height: 32,
            clipBehavior: Clip.antiAlias,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(AppRadii.pill),
              color: Colors.white.withValues(alpha: on ? 0.08 : 0.03),
              border: Border.all(
                color: widget.destructive && on
                    ? AppColors.danger.withValues(alpha: 0.45)
                    : Colors.white.withValues(alpha: on ? 0.14 : 0.05),
              ),
            ),
            child: Stack(
              children: [
                FractionallySizedBox(
                  widthFactor: _hold.value,
                  heightFactor: 1,
                  child: ColoredBox(color: accent.withValues(alpha: 0.28)),
                ),
                Center(
                  child: Text(
                    widget.label,
                    style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: fg),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  void _cancel() {
    if (!_holding) return;
    _holding = false;
    _hold.reverse();
  }
}
