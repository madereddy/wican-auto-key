// SPDX-License-Identifier: MPL-2.0
//
// The app's real run path (VehicleCommandRunner: gate -> connect -> identity
// -> gate -> run -> classify -> record lock state -> release the link) driven
// by the WiCAN answers recorded from the simulated car
// (test/fixtures/sim_car_runs.json, tools/gen_sim_car_fixtures.py) and the
// real pack manifests in assets/packs/.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:wican_auto_key/models/pack_identity.dart';
import 'package:wican_auto_key/models/vehicle_capabilities.dart';
import 'package:wican_auto_key/models/vehicle_profile.dart';
import 'package:wican_auto_key/services/bringup/bringup_plan.dart';
import 'package:wican_auto_key/services/script_run_result.dart';
import 'package:wican_auto_key/services/vehicle_command_runner.dart';

final Map<String, dynamic> recorded =
    jsonDecode(File('test/fixtures/sim_car_runs.json').readAsStringSync()) as Map<String, dynamic>;

LinkResponse rec(String key) {
  final j = recorded[key] as Map<String, dynamic>;
  return LinkResponse(j['status'] as int, j['body'] as String, const Duration(milliseconds: 40));
}

VehicleCapabilities manifest(String pack) =>
    VehicleCapabilities.tryParse(File('assets/packs/$pack.json').readAsStringSync())!;

const corolla = 'toyota_2015_main_body';
const pilot = 'honda_2025_cgw';

/// A WiCAN that answers from the recordings and logs every call in order.
class FakeLink implements WicanLink {
  final Map<String, LinkResponse> answers;
  final List<String> calls;
  Object? connectError;
  double? volts = 12.45;
  String? _connectedTo;
  String? connectedId;
  void Function()? onConnect;
  void Function()? onRun;

  /// Scripts whose request goes out but whose answer is lost.
  final Set<String> answerLost = {};

  FakeLink(this.answers, this.calls);

  @override
  bool get isConnected => _connectedTo != null;

  @override
  bool isConnectedTo(String? id) => _connectedTo != null && (id == null || id == _connectedTo);

  @override
  Future<void> connect(String id) async {
    calls.add('connect');
    if (connectError != null) throw connectError!;
    _connectedTo = connectedId = id;
    onConnect?.call();
  }

  @override
  Future<void> disconnect() async {
    calls.add('disconnect');
    _connectedTo = null;
  }

  @override
  Future<LinkResponse> runScript(String name) async {
    expect(isConnected, isTrue, reason: '$name sent without a link');
    calls.add('run $name');
    onRun?.call();
    if (answerLost.contains(name)) throw const LinkAnswerLost('timed out');
    return answers[name] ?? const LinkResponse(404, '{"error":"not installed"}');
  }

  @override
  Future<double?> readBatteryVoltage() async {
    calls.add('battery');
    return volts;
  }

  final Map<String, LinkResponse> pages = {};

  @override
  Future<LinkResponse> getPage(String path) async {
    expect(isConnected, isTrue, reason: '$path read without a link');
    calls.add('get $path');
    return pages[path] ?? (throw StateError('no answer'));
  }
}

class FakeHost implements CommandHost {
  VehicleProfile _vehicle;
  final VehicleCapabilities caps;
  final List<String> calls;
  @override
  bool autoDisconnect = true;
  @override
  bool keepLinkOpen = false;
  bool permission = true;
  bool polling = false;
  final List<bool> lockCommands = [];
  final List<String> logs = [];
  final List<bool> busyChanges = [];

  /// The car now on screen, when it changed during a command.
  VehicleProfile? other;
  bool removed = false;
  final commandCars = <String>[];

  /// When set, a sensor read still holds the link until it completes.
  Completer<void>? pauseGate;

  FakeHost(this._vehicle, this.caps, this.calls);

  @override
  VehicleProfile get vehicle => other ?? _vehicle;
  @override
  VehicleProfile? vehicleById(String id) => id == _vehicle.id
      ? (removed ? null : _vehicle)
      : (id == other?.id ? other : null);
  @override
  VehicleCapabilities capsFor(VehicleProfile v) => v.id == _vehicle.id ? caps : manifest(pilot);
  @override
  Future<bool> ensurePermissions() async => permission;
  @override
  Future<bool> pauseTelemetry() async {
    calls.add('pause telemetry');
    await pauseGate?.future;
    final was = polling;
    polling = false;
    return was;
  }

  @override
  void resumeTelemetry() {
    calls.add('resume telemetry');
    polling = true;
  }

  @override
  Future<void> onPackIdentity(String vehicleId, PackIdentity verdict) async {
    commandCars.add(vehicleId);
    calls.add('identity ${verdict.state.name}');
    _vehicle = _vehicle.copyWith(packIdentity: verdict);
  }

  @override
  void onLockCommanded(String vehicleId, bool locked) {
    commandCars.add(vehicleId);
    calls.add('lock state ${locked ? 'locked' : 'unlocked'}');
    lockCommands.add(locked);
  }

  @override
  void onBusyChanged(bool busy, String? actionId) => busyChanges.add(busy);
  @override
  void log(String line) => logs.add(line);
}

class Rig {
  final calls = <String>[];
  late final FakeLink link;
  late final FakeHost host;
  late final VehicleCommandRunner runner;
  final sleeps = <Duration>[];

  Rig(String pack, Map<String, String> answerKeys,
      {PackIdentity identity = PackIdentity.unknown, String? bleDeviceId = 'AA:BB'}) {
    link = FakeLink({for (final e in answerKeys.entries) e.key: rec(e.value)}, calls);
    host = FakeHost(
      VehicleProfile(
        id: 'car',
        name: 'Car',
        subtitle: '',
        bodyStyle: VehicleBodyStyle.sedan,
        trunkLabel: 'Trunk',
        bleDeviceId: bleDeviceId,
        berryPack: pack,
        packIdentity: identity,
      ),
      manifest(pack),
      calls,
    );
    runner = VehicleCommandRunner(
      link: link,
      host: host,
      sleep: (d) async {
        sleeps.add(d);
        calls.add('wait ${d.inMilliseconds} ms');
      },
    );
  }
}

PackIdentity matched(String pack) =>
    PackIdentity(state: PackIdentityState.match, detectedPack: pack, detectedContract: 1, checkedAt: DateTime.now());

void main() {
  test('nothing is sent until the sensor read has let go of the link', () async {
    final r = Rig(corolla, {'veh_lock': 'lock_idling'}, identity: matched(corolla));
    r.host.pauseGate = Completer<void>();
    final done = r.runner.run('veh_lock');
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(r.calls, ['pause telemetry']);
    expect((await r.runner.run('veh_lock')).status, CommandStatus.busy, reason: 'one command at a time');
    r.host.pauseGate!.complete();
    expect((await done).ran, isTrue);
  });

  group('The car on screen changes during a command:', () {
    final second = VehicleProfile(
      id: 'second',
      name: 'Second',
      subtitle: '',
      bodyStyle: VehicleBodyStyle.suv,
      trunkLabel: 'Tailgate',
      bleDeviceId: 'CC:DD',
      berryPack: pilot,
    );

    test('while connecting: script, gate, identity and lock state stay with the first car', () async {
      final r = Rig(corolla, {'veh_info': 'info', 'veh_lock': 'lock_idling'});
      r.link.onConnect = () => r.host.other = second;
      final out = await r.runner.run('veh_lock');
      expect(out.ran, isTrue);
      expect(r.link.connectedId, 'AA:BB');
      expect(r.host.lockCommands, [true]);
      expect(r.host.commandCars, ['car', 'car']);
    });

    test('while the script runs: the lock state is the first car\'s', () async {
      final r = Rig(corolla, {'veh_lock': 'lock_idling'}, identity: matched(corolla));
      r.link.onRun = () => r.host.other = second;
      await r.runner.run('veh_lock');
      expect(r.host.commandCars, ['car']);
    });

    test('the first car is removed before sending: nothing is sent', () async {
      final r = Rig(corolla, {'veh_lock': 'lock_idling'}, identity: matched(corolla));
      r.link.onConnect = () {
        r.host.removed = true;
        r.host.other = second;
      };
      final out = await r.runner.run('veh_lock');
      expect(out.status, CommandStatus.notRun);
      expect(r.calls.where((c) => c.contains('veh_')), isEmpty);
    });
  });

  test('a pause that fails does not leave the runner busy', () async {
    final r = Rig(corolla, {'veh_lock': 'lock_idling'}, identity: matched(corolla));
    r.host.pauseGate = Completer<void>()
      ..future.ignore()
      ..completeError(StateError('x'));
    await r.runner.run('veh_lock');
    r.host.pauseGate = null;
    expect(r.runner.busy, isFalse);
    expect((await r.runner.run('veh_lock')).ran, isTrue);
  });

  group('Sent, but the answer was lost', () {
    test('an unlock counts as a possible unlock: Lock me in + relock, never "sent"', () async {
      final r = Rig(corolla, {'veh_unlock_safe': 'unlock_safe_asleep'}, identity: matched(corolla));
      r.link.answerLost.add('veh_unlock_safe');
      final out = await r.runner.run('veh_unlock_safe');
      expect(out.ran, isTrue);
      expect(out.response, isNull);
      expect(out.run!.kind, ScriptRunKind.unconfirmed);
      expect(out.run!.done, isFalse);
      expect(out.run!.summary('Unlock'), contains('may have acted'));
      expect(out.lockRecorded, isFalse);
      expect(r.host.lockCommands, [false]);
      expect(r.calls.last, 'disconnect');
    });

    test('a lock does not count as locked', () async {
      final r = Rig(corolla, {'veh_lock': 'lock_idling'}, identity: matched(corolla));
      r.link.answerLost.add('veh_lock');
      final out = await r.runner.run('veh_lock');
      expect(out.run!.kind, ScriptRunKind.unconfirmed);
      expect(out.lockRecorded, isNull);
      expect(r.host.lockCommands, isEmpty);
      expect(r.calls.last, 'disconnect');
    });
  });

  group('Corolla, first command after pairing', () {
    test('walk-up unlock: identity proved first, then sent, recorded, link released 250 ms later', () async {
      final r = Rig(corolla, {'veh_info': 'info', 'veh_unlock_safe': 'unlock_safe_asleep'});
      final out = await r.runner.run('veh_unlock_safe');
      expect(out.ran, isTrue);
      expect(out.run!.kind, ScriptRunKind.done);
      expect(out.lockRecorded, isFalse);
      expect(r.calls, [
        'pause telemetry',
        'connect',
        'run veh_info',
        'identity match',
        'run veh_unlock_safe',
        'lock state unlocked',
        'wait 250 ms',
        'disconnect',
      ]);
      expect(r.host.busyChanges, [true, false]);
      expect(r.runner.busy, isFalse);
    });

    test('a WiCAN carrying another car\'s scripts gets nothing sent', () async {
      final r = Rig(corolla, {'veh_info': 'pilot_info', 'veh_lock': 'lock_idling'});
      final out = await r.runner.run('veh_lock');
      expect(out.status, CommandStatus.notRun);
      expect(out.reason, contains('honda_2025_cgw'));
      expect(r.calls, isNot(contains('run veh_lock')));
      expect(r.host.vehicle.packIdentity.isMismatch, isTrue);
      expect(r.host.lockCommands, isEmpty);
      expect(r.calls.last, 'disconnect');
    });

    test('a read-only health check skips the identity check', () async {
      final r = Rig(corolla, {'veh_health_check': 'health_awake'});
      final out = await r.runner.run('veh_health_check');
      expect(out.run!.done, isTrue);
      expect(r.calls, isNot(contains('run veh_info')));
      expect(r.host.lockCommands, isEmpty);
    });
  });

  group('Corolla, identity already confirmed', () {
    test('engine running: walk-up unlock BLOCKED records nothing and releases the link', () async {
      final r = Rig(corolla, {'veh_unlock_safe': 'unlock_safe_idling'}, identity: matched(corolla));
      final out = await r.runner.run('veh_unlock_safe');
      expect(out.run!.kind, ScriptRunKind.blocked);
      expect(out.lockRecorded, isNull);
      expect(r.host.lockCommands, isEmpty);
      expect(r.host.logs.join('\n'), contains('engine running'));
      expect(r.calls, ['pause telemetry', 'connect', 'run veh_unlock_safe', 'wait 250 ms', 'disconnect']);
    });

    test('lock is never interlocked: sent with the engine idling, recorded locked', () async {
      final r = Rig(corolla, {'veh_lock': 'lock_idling'}, identity: matched(corolla));
      final out = await r.runner.run('veh_lock');
      expect(out.run!.done, isTrue);
      expect(r.host.lockCommands, [true]);
    });

    test('a body-ECU refusal of the walk-up unlock still counts as unlocked (frames went out)', () async {
      final r = Rig(corolla, {'veh_unlock_safe': 'unlock_safe_body_refuses'}, identity: matched(corolla));
      final out = await r.runner.run('veh_unlock_safe');
      expect(out.run!.kind, ScriptRunKind.refused);
      expect(r.host.lockCommands, [false]);
    });

    test('script not installed (404): nothing recorded, link still released', () async {
      final r = Rig(corolla, {'veh_lock': 'not_installed'}, identity: matched(corolla));
      final out = await r.runner.run('veh_lock');
      expect(out.run!.kind, ScriptRunKind.failed);
      expect(r.host.lockCommands, isEmpty);
      expect(r.calls.sublist(r.calls.length - 2), ['wait 250 ms', 'disconnect']);
    });

    test('WiCAN busy (409): nothing recorded, link released', () async {
      final r = Rig(corolla, {'veh_lock': 'busy'}, identity: matched(corolla));
      final out = await r.runner.run('veh_lock');
      expect(out.run!.kind, ScriptRunKind.failed);
      expect(r.host.lockCommands, isEmpty);
      expect(r.calls.last, 'disconnect');
    });

    test('connect throws: error outcome, busy cleared, nothing sent', () async {
      final r = Rig(corolla, {'veh_lock': 'lock_idling'}, identity: matched(corolla));
      r.link.connectError = StateError('GATT 133');
      final out = await r.runner.run('veh_lock');
      expect(out.status, CommandStatus.error);
      expect(out.reason, startsWith('Not sent.'));
      expect(out.reason, contains('GATT 133'));
      expect(r.runner.busy, isFalse);
      expect(r.host.busyChanges, [true, false]);
      expect(r.calls.where((c) => c.startsWith('run ')), isEmpty);
    });

    test('Drive / Sensors open: link kept and telemetry resumed', () async {
      final r = Rig(corolla, {'veh_lock': 'lock_idling'}, identity: matched(corolla));
      r.host
        ..keepLinkOpen = true
        ..polling = true;
      await r.runner.run('veh_lock');
      expect(r.calls, isNot(contains('disconnect')));
      expect(r.calls.last, 'resume telemetry');
    });

    test('auto-disconnect off: link kept', () async {
      final r = Rig(corolla, {'veh_lock': 'lock_idling'}, identity: matched(corolla));
      r.host.autoDisconnect = false;
      await r.runner.run('veh_lock');
      expect(r.calls, isNot(contains('disconnect')));
    });

    test('a second command while one runs is refused, not queued', () async {
      final r = Rig(corolla, {'veh_lock': 'lock_idling'}, identity: matched(corolla));
      final first = r.runner.run('veh_lock');
      final second = await r.runner.run('veh_unlock_safe');
      expect(second.status, CommandStatus.busy);
      expect((await first).run!.done, isTrue);
      expect(r.calls.where((c) => c.startsWith('run ')), ['run veh_lock']);
    });

    test('not paired / no permission: nothing opened', () async {
      final unpaired = Rig(corolla, {}, identity: matched(corolla), bleDeviceId: null);
      expect((await unpaired.runner.run('veh_lock')).status, CommandStatus.needsPairing);
      expect(unpaired.calls, isEmpty);

      final denied = Rig(corolla, {}, identity: matched(corolla));
      denied.host.permission = false;
      expect((await denied.runner.run('veh_lock')).status, CommandStatus.noPermission);
      expect(denied.calls, isEmpty);
    });
  });

  group('Pilot (telemetry-only pack)', () {
    test('placeholder lock is refused before the WiCAN is even opened', () async {
      final r = Rig(pilot, {'veh_lock': 'pilot_lock'}, identity: matched(pilot));
      final out = await r.runner.run('veh_lock');
      expect(out.status, CommandStatus.notRun);
      expect(r.calls, isEmpty);
    });

    test('bring-up probe: refused on the normal path, runs after veh_info on the bring-up path', () async {
      final probes = bringupPlanFor(pilot).readOnlyProbeScripts;
      expect(probes, contains('veh_probe_obd'));

      final normal = Rig(pilot, {'veh_info': 'pilot_info'});
      expect((await normal.runner.run('veh_probe_obd')).status, CommandStatus.notRun);
      expect(normal.calls, isEmpty);

      final r = Rig(pilot, {'veh_info': 'pilot_info'});
      r.link.answers['veh_probe_obd'] = const LinkResponse(200, '{"ok":true,"output":"probe output"}');
      final out = await r.runner.run('veh_probe_obd', bringupProbes: probes);
      expect(out.ran, isTrue);
      expect(r.calls, [
        'pause telemetry',
        'connect',
        'run veh_info',
        'identity match',
        'run veh_probe_obd',
        'wait 250 ms',
        'disconnect',
      ]);
    });

    test('bring-up probe against a Corolla WiCAN: refused after the identity check', () async {
      final probes = bringupPlanFor(pilot).readOnlyProbeScripts;
      final r = Rig(pilot, {'veh_info': 'info'});
      final out = await r.runner.run('veh_probe_obd', bringupProbes: probes);
      expect(out.status, CommandStatus.notRun);
      expect(r.calls, isNot(contains('run veh_probe_obd')));
      expect(r.host.vehicle.packIdentity.isMismatch, isTrue);
    });

    test('bring-up veh_info refreshes the stored identity from its own run', () async {
      final r = Rig(pilot, {'veh_info': 'pilot_info'});
      await r.runner.run('veh_info', bringupProbes: const {});
      expect(r.calls.where((c) => c == 'run veh_info').length, 1);
      expect(r.host.vehicle.packIdentity.state, PackIdentityState.match);
    });
  });

  test('battery read uses the same link lifecycle', () async {
    final r = Rig(corolla, {});
    final read = await r.runner.readBattery();
    expect(read.volts, 12.45);
    expect(r.calls, ['pause telemetry', 'connect', 'battery', 'wait 250 ms', 'disconnect']);
  });

  group('Ready check pages', () {
    test('same link lifecycle; a page that fails is left out; nothing else is run', () async {
      final r = Rig(corolla, {'veh_info': 'info'}, identity: matched(corolla));
      r.link.pages['/api/can'] = const LinkResponse(200, '{}');
      final read = await r.runner.readPages(['/api/can', '/api/sleep']);
      expect(read.outcome.ran, isTrue);
      expect(read.pages.keys, ['/api/can']);
      expect(r.calls,
          ['pause telemetry', 'connect', 'get /api/can', 'get /api/sleep', 'wait 250 ms', 'disconnect']);
    });

    test('no answer at all is an error, and the link is still released', () async {
      final r = Rig(corolla, {}, identity: matched(corolla));
      final read = await r.runner.readPages(['/api/can']);
      expect(read.outcome.status, CommandStatus.error);
      expect(r.calls.last, 'disconnect');
    });
  });
}
