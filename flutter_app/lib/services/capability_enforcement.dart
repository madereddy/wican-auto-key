// SPDX-License-Identifier: MPL-2.0
//
// Pure functions that decide what the app may offer / run for a vehicle, from
// its pack manifest (VehicleCapabilities) and the cached `veh_info` identity.
// No I/O, no Flutter: everything here is unit tested.
import '../models/pack_identity.dart';
import '../models/vehicle_capabilities.dart';
import '../models/vehicle_profile.dart';

enum ScriptAccess {
  /// Run normally.
  available,

  /// Run, but the script has not been confirmed on a real car yet.
  availableUnverified,

  /// Never run; [ScriptGate.reason] says why.
  blocked,
}

class ScriptGate {
  final ScriptAccess access;
  final String reason;

  const ScriptGate(this.access, [this.reason = '']);

  bool get allowed => access != ScriptAccess.blocked;
  bool get unverified => access == ScriptAccess.availableUnverified;
}

String identityMismatchMessage(VehicleCapabilities caps, PackIdentity id) =>
    'This WiCAN has scripts for "${id.detectedPack ?? 'another vehicle'}" but this car is '
    'set up as ${caps.displayName}. Commands are blocked until they match.';

/// May [script] be run for a vehicle with [caps] / [identity]?
///
/// * unknown pack / `placeholder` / `unsupported` -> blocked
/// * identity mismatch -> every actuation script blocked (read-only
///   `veh_health_check` / `veh_info` still allowed, so the user can diagnose)
/// * `unverified` -> allowed with an "unverified on this car" hint
/// * scripts outside the contract (probe scripts) are allowed only on a known,
///   non-telemetry-only pack with a matching identity.
/// Like [gateScript], for the bring-up wizard. A read-only probe that the
/// pack's bring-up plan names ([readOnlyProbes], e.g. `veh_probe_obd`) may also
/// run on a telemetry-only pack, but only once `veh_info` has confirmed this
/// WiCAN carries this pack: the probe name alone proves nothing about what a
/// different pack's script of the same name would do.
ScriptGate gateBringupScript(
  String script,
  VehicleCapabilities caps,
  PackIdentity identity, {
  Set<String> readOnlyProbes = const {},
}) {
  if (readOnlyProbes.contains(script) && !caps.isContractScript(script)) {
    if (caps.isFallback) return gateScript(script, caps, identity);
    if (identity.state != PackIdentityState.match) {
      return const ScriptGate(
        ScriptAccess.blocked,
        'Run the identity check (veh_info) first: probes only run once this WiCAN is confirmed to carry this car\'s scripts.',
      );
    }
    return const ScriptGate(ScriptAccess.available);
  }
  return gateScript(script, caps, identity);
}

ScriptGate gateScript(String script, VehicleCapabilities caps, PackIdentity identity) {
  final readOnly = kReadOnlyScripts.contains(script);
  if (identity.isMismatch && !readOnly) {
    return ScriptGate(ScriptAccess.blocked, identityMismatchMessage(caps, identity));
  }
  if (caps.isFallback) {
    return ScriptGate(
      ScriptAccess.blocked,
      '${caps.displayName}: this vehicle has no supported script pack, so only live data is available.',
    );
  }
  if (!caps.isContractScript(script)) {
    return caps.tier == SupportTier.telemetryOnly
        ? const ScriptGate(ScriptAccess.blocked, 'Not available on this car yet (telemetry only).')
        : const ScriptGate(ScriptAccess.available);
  }
  final cap = caps.capabilityOf(script);
  switch (cap.status) {
    case CapabilityStatus.verified:
      return const ScriptGate(ScriptAccess.available);
    case CapabilityStatus.unverified:
      return ScriptGate(ScriptAccess.availableUnverified, cap.notes);
    case CapabilityStatus.placeholder:
      return const ScriptGate(
        ScriptAccess.blocked,
        'Not available yet: this car\'s script is a placeholder and does nothing.',
      );
    case CapabilityStatus.unsupported:
      return const ScriptGate(ScriptAccess.blocked, 'Not supported on this car.');
  }
}

// ---------------------------------------------------------------- walk-up

enum WalkUpDecision {
  allowed,
  blockedNoPack,
  blockedScriptNotReady,
  blockedIdentityMismatch,

  /// `veh_unlock_safe` is only `unverified`: needs the per-car driveway-test confirmation.
  needsDrivewayConfirmation,
}

class WalkUpGate {
  final WalkUpDecision decision;
  final String reason;

  const WalkUpGate(this.decision, [this.reason = '']);

  bool get allowed => decision == WalkUpDecision.allowed;
  bool get needsDrivewayConfirmation =>
      decision == WalkUpDecision.needsDrivewayConfirmation;
}

/// Walk-up auto-unlock rules:
/// * `verified` unlock script -> allowed
/// * `unverified` -> only after the user confirmed the driveway test for this car
/// * `placeholder` / `unsupported` / telemetry-only / unknown pack -> never
/// * identity mismatch -> never
WalkUpGate walkUpGate(
  VehicleProfile vehicle,
  VehicleCapabilities caps,
  PackIdentity identity,
) {
  if (identity.isMismatch) {
    return WalkUpGate(WalkUpDecision.blockedIdentityMismatch, identityMismatchMessage(caps, identity));
  }
  if (caps.isFallback) {
    return const WalkUpGate(
      WalkUpDecision.blockedNoPack,
      'Walk-up unlock needs a supported script pack for this car.',
    );
  }
  if (caps.tier == SupportTier.telemetryOnly) {
    return WalkUpGate(
      WalkUpDecision.blockedScriptNotReady,
      'Walk-up unlock is not available on ${caps.displayName} yet (live data only).',
    );
  }
  final script = vehicle.proximity.unlockScriptName;
  switch (caps.statusOf(script)) {
    case CapabilityStatus.verified:
      return const WalkUpGate(WalkUpDecision.allowed);
    case CapabilityStatus.unverified:
      return vehicle.drivewayTestConfirmed
          ? const WalkUpGate(WalkUpDecision.allowed)
          : const WalkUpGate(
              WalkUpDecision.needsDrivewayConfirmation,
              'Walk-up unlock has not been verified on this car yet. Complete the driveway test '
              '(SAFETY_AND_CALIBRATION.md), then confirm it here.',
            );
    case CapabilityStatus.placeholder:
    case CapabilityStatus.unsupported:
      return WalkUpGate(
        WalkUpDecision.blockedScriptNotReady,
        'Walk-up unlock is not available on this car: $script does not work here yet.',
      );
  }
}

/// Which scripts may the background guard run for [vehicle]? Nothing unless
/// walk-up is allowed; then the unlock script plus every one of `veh_lock`,
/// `veh_panic` and the welcome-lights script that [gateScript] allows. A
/// `placeholder` / `unsupported` script is left out, so the guard never opens
/// a link (or claims it sent something) for a script that does nothing.
Set<String> guardRunnableScripts(
  VehicleProfile vehicle,
  VehicleCapabilities caps,
  PackIdentity identity,
) {
  if (!walkUpGate(vehicle, caps, identity).allowed) return const {};
  final cfg = vehicle.proximity;
  return {
    cfg.unlockScriptName,
    for (final s in {'veh_lock', 'veh_panic', cfg.welcomeLightsScriptName})
      if (gateScript(s, caps, identity).allowed) s,
  };
}

/// The profile to hand to the proximity coordinator: identical to [vehicle]
/// except `proximity.enabled` is forced off when walk-up is not allowed (the
/// stored profile keeps the user's intent, so it resumes once confirmed/fixed),
/// stage-1 welcome lights are dropped when `veh_lights` cannot run, and
/// `proximity.guardScripts` lists what the background guard may run
/// ([guardRunnableScripts]).
VehicleProfile effectiveProximityProfile(
  VehicleProfile vehicle,
  VehicleCapabilities caps,
  PackIdentity identity,
) {
  var cfg = vehicle.proximity;
  if (cfg.enabled && !walkUpGate(vehicle, caps, identity).allowed) {
    cfg = cfg.copyWith(enabled: false);
  }
  if (cfg.stage1WelcomeLights &&
      !gateScript(cfg.welcomeLightsScriptName, caps, identity).allowed) {
    cfg = cfg.copyWith(stage1WelcomeLights: false);
  }
  final guard = cfg.enabled ? guardRunnableScripts(vehicle, caps, identity) : const <String>{};
  cfg = cfg.copyWith(guardScripts: guard);
  return vehicle.copyWith(proximity: cfg);
}

// ------------------------------------------------------------- quick controls

class QuickActionState {
  final VehicleQuickAction action;
  final ScriptGate gate;

  const QuickActionState(this.action, this.gate);
}

class QuickActionPlan {
  final List<QuickActionState> actions;

  /// Panic cannot run on this car: show a note pointing at the phone's own
  /// Emergency SOS instead of a button that does nothing.
  final bool showPanicSosNote;

  /// At least one shown action is `unverified` (one small hint, not per button).
  final bool anyUnverified;

  const QuickActionPlan(this.actions, this.showPanicSosNote, this.anyUnverified);
}

QuickActionPlan planQuickActions(
  List<VehicleQuickAction> actions,
  VehicleCapabilities caps,
  PackIdentity identity,
) {
  final out = <QuickActionState>[];
  for (final a in actions) {
    final gate = gateScript(a.scriptName, caps, identity);
    if (a.scriptName == 'veh_panic' && !gate.allowed) continue; // never a dead panic button
    out.add(QuickActionState(a, gate));
  }
  return QuickActionPlan(
    out,
    !gateScript('veh_panic', caps, identity).allowed,
    out.any((s) => s.gate.unverified),
  );
}

const String kPanicSosNote =
    'Panic isn\'t available on this car. In an emergency use your phone\'s built-in Emergency SOS.';
