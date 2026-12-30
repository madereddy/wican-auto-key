// SPDX-License-Identifier: MPL-2.0
//
// The app's foreground run path for one car, without any UI:
//   gate -> connect -> identity check -> gate again -> run -> classify ->
//   record lock state -> release the BLE link ~250 ms later.
//
// The dashboard and the bring-up wizard both run scripts through this class,
// so the order of these steps (and the safety rules in AGENTS.md §2.3 / §2.7)
// lives in one place and is tested against the simulated car's recorded
// answers (test/vehicle_command_runner_test.dart). No Flutter imports: the BLE
// client is behind [WicanLink] (BleWicanLink in ble_wican_link.dart).
import 'dart:async';

import '../models/pack_identity.dart';
import '../models/vehicle_capabilities.dart';
import '../models/vehicle_profile.dart';
import '../protocol/wican_connect_error.dart';
import 'capability_enforcement.dart';
import 'script_run_result.dart';
import 'walk_away_relock.dart';

/// One HTTP answer from the WiCAN.
class LinkResponse {
  final int statusCode;
  final String bodyText;
  final Duration latency;

  const LinkResponse(this.statusCode, this.bodyText, [this.latency = Duration.zero]);

  bool get isOk => statusCode >= 200 && statusCode < 300;
}

/// Thrown by [WicanLink.runScript] when the request reached the WiCAN but no
/// usable answer came back: the script may have run.
class LinkAnswerLost implements Exception {
  final Object cause;
  const LinkAnswerLost(this.cause);
  @override
  String toString() => '$cause';
}

/// The BLE link to a WiCAN PRO, as the runner needs it.
abstract class WicanLink {
  bool get isConnected;

  /// Connected, and to [bleDeviceId] (any WiCAN when it is null).
  bool isConnectedTo(String? bleDeviceId);
  Future<void> connect(String bleDeviceId);
  Future<void> disconnect();
  Future<LinkResponse> runScript(String name);
  Future<double?> readBatteryVoltage();

  /// `GET` of one of the WiCAN's status pages (read-only).
  Future<LinkResponse> getPage(String path);
}

/// The link as the script installer needs it: read and write WiCAN files.
abstract class WicanFileLink {
  Future<LinkResponse> getPage(String path);
  Future<LinkResponse> post(String path, {required String contentType, List<int> body});
}

/// What the runner needs from the screen that owns it. Getters are read again
/// at every step, so an identity verdict stored mid-run is seen by the second
/// gate.
abstract class CommandHost {
  /// The car on screen. A command reads it once, at its start.
  VehicleProfile get vehicle;

  /// That car later in the command (with a stored identity), or null once it
  /// was removed.
  VehicleProfile? vehicleById(String id);
  VehicleCapabilities capsFor(VehicleProfile v);
  bool get autoDisconnect;

  /// True while a screen that polls telemetry (Drive / Sensors) is open: the
  /// link is then kept after a run.
  bool get keepLinkOpen;

  /// Asks for Bluetooth permission (and explains a refusal itself).
  Future<bool> ensurePermissions();

  /// Stops live telemetry polling and completes once no sensor read holds the
  /// link; returns whether it was polling.
  Future<bool> pauseTelemetry();
  void resumeTelemetry();

  /// Store [verdict] on that vehicle and re-sync the walk-up guard (a
  /// mismatch must pause walk-up at once).
  Future<void> onPackIdentity(String vehicleId, PackIdentity verdict);

  /// A lock / unlock went out: record "last command sent" and arm / cancel
  /// walk-away relock.
  void onLockCommanded(String vehicleId, bool locked);

  void onBusyChanged(bool busy, String? actionId);
  void log(String line);
}

enum CommandStatus {
  /// The script ran; see [CommandOutcome.run].
  ran,

  /// Another command is running.
  busy,

  /// No WiCAN paired for this car.
  needsPairing,

  /// Bluetooth permission refused (the host already said so).
  noPermission,

  /// A gate refused the script; nothing was sent.
  notRun,

  /// Connecting or the request threw.
  error,
}

class CommandOutcome {
  final CommandStatus status;
  final String reason;
  final LinkResponse? response;
  final ScriptRunResult? run;

  /// The lock state recorded after this run, or null when none was.
  final bool? lockRecorded;

  const CommandOutcome(this.status, {this.reason = '', this.response, this.run, this.lockRecorded});

  bool get ran => status == CommandStatus.ran;
}

class VehicleCommandRunner {
  final WicanLink link;
  final CommandHost host;

  /// Gap between the answer and the disconnect (AGENTS.md §2.7: ~250 ms).
  final Duration releaseDelay;
  final Future<void> Function(Duration) _sleep;

  VehicleCommandRunner({
    required this.link,
    required this.host,
    this.releaseDelay = const Duration(milliseconds: 250),
    Future<void> Function(Duration)? sleep,
  }) : _sleep = sleep ?? Future<void>.delayed;

  bool _busy = false;
  bool get busy => _busy;

  bool get connectedToVehicle => link.isConnectedTo(host.vehicle.bleDeviceId);

  /// Runs [script] for the current vehicle.
  ///
  /// [bringupProbes] switches to the bring-up wizard's rules: the plan's
  /// read-only probes may run on a telemetry-only pack once `veh_info` matched
  /// ([gateBringupScript]), and the identity is checked before anything but
  /// `veh_info` itself.
  Future<CommandOutcome> run(String script, {String? actionId, Set<String>? bringupProbes}) async {
    final bringup = bringupProbes != null;
    ScriptGate gate(VehicleProfile v) => bringup
        ? gateBringupScript(script, host.capsFor(v), v.packIdentity, readOnlyProbes: bringupProbes)
        : gateScript(script, host.capsFor(v), v.packIdentity);

    if (_busy) return const CommandOutcome(CommandStatus.busy, reason: 'Another command is running. Try again in a moment.');
    // This command belongs to this car, whatever the screen shows later.
    final started = host.vehicle;
    if (!bringup) {
      // Refuse early what no identity check could allow (placeholder, unknown pack).
      final pre = gate(started);
      if (!pre.allowed) return CommandOutcome(CommandStatus.notRun, reason: pre.reason);
    }

    return _withLink(started, actionId ?? script, () async {
      final identityFirst = bringup ? script != 'veh_info' : !kReadOnlyScripts.contains(script);
      if (identityFirst && (host.vehicleById(started.id)?.packIdentity.needsCheck(DateTime.now()) ?? false)) {
        // First actuation after (re)pairing: prove the WiCAN carries this car's
        // scripts BEFORE sending anything to it. Cached afterwards.
        await _checkIdentity(started);
      }
      final car = host.vehicleById(started.id);
      if (car == null) return const CommandOutcome(CommandStatus.notRun, reason: 'Not sent: this car was removed.');
      final g = gate(car);
      if (!g.allowed) return CommandOutcome(CommandStatus.notRun, reason: g.reason);

      LinkResponse? res;
      ScriptRunResult run;
      try {
        res = await link.runScript(script);
        if (script == 'veh_info') await _storeIdentity(car, res);
        // HTTP 200 also when the script declined (BLOCKED): read its log.
        run = ScriptRunResult.fromResponse(res.statusCode, res.bodyText);
      } on LinkAnswerLost catch (e) {
        // Sent, answer lost: an unlock may have opened the car.
        run = ScriptRunResult.answerLost('$e');
      }
      if (!run.done) host.log('$script: ${run.kind.name}: ${run.reason}');

      final locked = lockStateAfterRun(
        isLockScript: WalkAwayRelockGuard.isLockScript(script),
        isUnlockScript: WalkAwayRelockGuard.isUnlockScript(script, car.proximity),
        result: run,
      );
      if (locked != null) host.onLockCommanded(car.id, locked);
      return CommandOutcome(CommandStatus.ran, response: res, run: run, lockRecorded: locked);
    });
  }

  /// Reads the 12 V battery over the same link lifecycle as [run].
  Future<({double? volts, CommandOutcome outcome})> readBattery() async {
    if (_busy) {
      return (volts: null, outcome: const CommandOutcome(CommandStatus.busy, reason: 'Another command is running. Try again in a moment.'));
    }
    double? volts;
    final outcome = await _withLink(host.vehicle, 'battery', () async {
      volts = await link.readBatteryVoltage();
      return const CommandOutcome(CommandStatus.ran);
    });
    return (volts: volts, outcome: outcome);
  }

  /// Reads WiCAN status [paths] (the ready check) over the same link lifecycle
  /// as [run]. One page that fails is left out; a lost link ends the reading.
  /// The pack identity is checked on the way when it is due.
  Future<({Map<String, LinkResponse> pages, CommandOutcome outcome})> readPages(List<String> paths) async {
    if (_busy) {
      return (
        pages: const <String, LinkResponse>{},
        outcome: const CommandOutcome(CommandStatus.busy, reason: 'Another command is running. Try again in a moment.'),
      );
    }
    final pages = <String, LinkResponse>{};
    final car = host.vehicle;
    final outcome = await _withLink(car, 'ready_check', () async {
      if (car.packIdentity.needsCheck(DateTime.now())) await _checkIdentity(car);
      for (final p in paths) {
        if (!link.isConnected) break;
        try {
          pages[p] = await link.getPage(p);
        } catch (e) {
          host.log('GET $p failed: $e');
        }
      }
      return pages.isEmpty
          ? const CommandOutcome(CommandStatus.error, reason: 'The WiCAN did not answer. Move closer and try again.')
          : const CommandOutcome(CommandStatus.ran);
    });
    return (pages: pages, outcome: outcome);
  }

  /// Lends the link to [body] with the same lifecycle as [run]. For installing
  /// scripts (script_installer.dart); scripts themselves only run through [run].
  Future<CommandOutcome> withLink(
      String actionId, Future<CommandOutcome> Function(VehicleProfile car) body) async {
    if (_busy) return const CommandOutcome(CommandStatus.busy, reason: 'Another command is running. Try again in a moment.');
    final car = host.vehicle;
    return _withLink(car, actionId, () => body(car));
  }

  /// Runs `veh_info` (read-only) and stores a conclusive verdict. Needs a live
  /// link; does nothing on unknown packs. Inconclusive answers are not stored.
  Future<void> checkPackIdentity() => _checkIdentity(host.vehicle);

  Future<void> _checkIdentity(VehicleProfile car) async {
    if (car.berryPack == null || host.capsFor(car).isFallback || !link.isConnected) return;
    try {
      await _storeIdentity(car, await link.runScript('veh_info'));
    } catch (e) {
      host.log('veh_info check failed: $e');
    }
  }

  Future<void> _storeIdentity(VehicleProfile car, LinkResponse res) async {
    final pack = car.berryPack;
    final caps = host.capsFor(car);
    if (pack == null || caps.isFallback) return;
    final verdict = PackIdentity.evaluate(
      statusCode: res.statusCode,
      body: res.bodyText,
      expectedPack: pack,
      expectedContract: caps.contractVersion,
    );
    if (verdict.state == PackIdentityState.unknown) {
      host.log('veh_info inconclusive (HTTP ${res.statusCode})');
      return;
    }
    host.log('veh_info: ${verdict.state.name} (${verdict.detectedPack ?? 'n/a'})');
    await host.onPackIdentity(car.id, verdict);
  }

  /// Opens the link for one command and always gives it back: telemetry is
  /// paused first, and the link is released [releaseDelay] after the command
  /// whatever happened (answer, refusal, gate, error), unless the user turned
  /// auto-disconnect off or Drive / Sensors keeps it for telemetry.
  Future<CommandOutcome> _withLink(
      VehicleProfile car, String actionId, Future<CommandOutcome> Function() body) async {
    final deviceId = car.bleDeviceId;
    if (deviceId == null) {
      return const CommandOutcome(CommandStatus.needsPairing,
          reason: 'Pair the WiCAN PRO first (Home → WiCAN Adapter).');
    }
    if (!link.isConnectedTo(deviceId) && !await host.ensurePermissions()) {
      return const CommandOutcome(CommandStatus.noPermission, reason: 'Bluetooth permission is needed.');
    }
    if (_busy) return const CommandOutcome(CommandStatus.busy, reason: 'Another command is running. Try again in a moment.');

    _busy = true;
    host.onBusyChanged(true, actionId);
    var wasPolling = false;
    try {
      wasPolling = await host.pauseTelemetry();
      if (!link.isConnectedTo(deviceId)) {
        try {
          await link.connect(deviceId);
        } catch (e) {
          host.log('$actionId: connect failed: $e');
          return CommandOutcome(CommandStatus.error, reason: 'Not sent. ${describeConnectError(e)}');
        }
      }
      return await body();
    } catch (e) {
      host.log('$actionId error: $e');
      return CommandOutcome(CommandStatus.error, reason: 'Failed: $e');
    } finally {
      try {
        if (host.autoDisconnect && !host.keepLinkOpen && link.isConnected) {
          await _sleep(releaseDelay);
          await link.disconnect();
        }
      } catch (e) {
        host.log('disconnect failed: $e');
      }
      _busy = false;
      host.onBusyChanged(false, null);
      if (wasPolling && connectedToVehicle) host.resumeTelemetry();
    }
  }
}

/// [CommandHost] from closures, for a screen that keeps its state itself.
class CallbackCommandHost implements CommandHost {
  final VehicleProfile Function() vehicleOf;
  final VehicleProfile? Function(String id) vehicleByIdOf;
  final VehicleCapabilities Function(VehicleProfile v) capsOf;
  final bool Function() autoDisconnectOf;
  final bool Function() keepLinkOpenOf;
  final Future<bool> Function() askPermissions;
  final Future<bool> Function() pauseTelemetryFn;
  final void Function() resumeTelemetryFn;
  final Future<void> Function(String vehicleId, PackIdentity verdict) storeIdentity;
  final void Function(String vehicleId, bool locked) lockCommanded;
  final void Function(bool busy, String? actionId) busyChanged;
  final void Function(String line) logFn;

  CallbackCommandHost({
    required this.vehicleOf,
    required this.vehicleByIdOf,
    required this.capsOf,
    required this.autoDisconnectOf,
    required this.keepLinkOpenOf,
    required this.askPermissions,
    required this.pauseTelemetryFn,
    required this.resumeTelemetryFn,
    required this.storeIdentity,
    required this.lockCommanded,
    required this.busyChanged,
    required this.logFn,
  });

  @override
  VehicleProfile get vehicle => vehicleOf();
  @override
  VehicleProfile? vehicleById(String id) => vehicleByIdOf(id);
  @override
  VehicleCapabilities capsFor(VehicleProfile v) => capsOf(v);
  @override
  bool get autoDisconnect => autoDisconnectOf();
  @override
  bool get keepLinkOpen => keepLinkOpenOf();
  @override
  Future<bool> ensurePermissions() => askPermissions();
  @override
  Future<bool> pauseTelemetry() => pauseTelemetryFn();
  @override
  void resumeTelemetry() => resumeTelemetryFn();
  @override
  Future<void> onPackIdentity(String vehicleId, PackIdentity verdict) => storeIdentity(vehicleId, verdict);
  @override
  void onLockCommanded(String vehicleId, bool locked) => lockCommanded(vehicleId, locked);
  @override
  void onBusyChanged(bool busy, String? actionId) => busyChanged(busy, actionId);
  @override
  void log(String line) => logFn(line);
}
