// SPDX-License-Identifier: MPL-2.0
//
// Installs a car's Berry scripts on its WiCAN from the phone, the way
// tools/provision_wican.py does from a computer:
//   compare -> (user confirms) -> compile all -> upload -> read back.
//
// Safety: nothing is uploaded until every script compiled; `veh_info` goes
// last, so another car's identity keeps commands blocked until the rest is in
// place; [ScriptInstaller.beforeFirstWrite] must switch walk-up off first.
// No script is run here except the read-only `veh_info`, at the end.
//
// Pure Dart (test/script_installer_test.dart).
import 'dart:convert';

import '../models/pack_identity.dart';
import '../models/vehicle_profile.dart';
import 'vehicle_command_runner.dart';

/// The scripts bundled for one pack (`assets/pack_scripts/<pack>.json`, made
/// by tools/sync_pack_manifests.py).
class PackScripts {
  final String pack;
  final Map<String, String> scripts;

  const PackScripts(this.pack, this.scripts);

  static String assetFor(String pack) => 'assets/pack_scripts/$pack.json';

  static final _name = RegExp(r'^veh_[a-z0-9_]{1,36}$');

  static PackScripts? tryParse(String source) {
    try {
      final j = jsonDecode(source) as Map<String, dynamic>;
      final scripts = (j['scripts'] as Map).cast<String, String>();
      final ok = scripts.containsKey('veh_info') &&
          scripts.entries.every((e) => _name.hasMatch(e.key) && e.value.trim().isNotEmpty);
      return ok ? PackScripts(j['pack'] as String, Map.of(scripts)) : null;
    } catch (_) {
      return null;
    }
  }
}

enum ScriptState { missing, different, same }

/// What an install would do to the WiCAN that was compared.
class InstallPlan {
  final String vehicleId;
  final String? bleDeviceId;
  final PackScripts bundle;
  final Map<String, ScriptState> states;

  /// The pack the WiCAN carries now, when it is another car's.
  final String? otherPack;

  /// Berry scripting is switched off on the WiCAN (the factory setting).
  final bool scriptingOff;

  const InstallPlan({
    required this.vehicleId,
    required this.bleDeviceId,
    required this.bundle,
    required this.states,
    this.otherPack,
    this.scriptingOff = false,
  });

  /// `veh_info` last: see the file header.
  List<String> get toWrite {
    final names = states.keys.where((n) => states[n] != ScriptState.same).toList()..sort();
    if (names.remove('veh_info')) names.add('veh_info');
    return names;
  }

  bool get upToDate => toWrite.isEmpty;
}

class InstallResult {
  final bool ok;
  final int written;
  final String message;
  const InstallResult(this.ok, this.written, this.message);
}

/// A problem already worded for the user.
class _Stop implements Exception {
  final String message;
  const _Stop(this.message);
}

class ScriptInstaller {
  final VehicleCommandRunner runner;
  final WicanFileLink files;

  /// Called once, before anything is written: walk-up off, driveway test to be
  /// redone, cached identity dropped. If it throws, nothing is written.
  final Future<void> Function(String vehicleId) beforeFirstWrite;

  const ScriptInstaller({required this.runner, required this.files, required this.beforeFirstWrite});

  static String _file(String name) => '/data/scripts/$name.be';

  /// Reads the WiCAN's scripts and compares them with [bundle]. Writes nothing.
  Future<({InstallPlan? plan, String? error})> compare(PackScripts bundle) async {
    InstallPlan? plan;
    final out = await runner.withLink('compare_scripts', (car) async {
      if (car.berryPack != bundle.pack) return _notThisCar;
      try {
        plan = await _compare(car, bundle);
        return const CommandOutcome(CommandStatus.ran);
      } on _Stop catch (e) {
        return CommandOutcome(CommandStatus.error, reason: e.message);
      } catch (e) {
        runner.host.log('compare scripts: $e');
        return const CommandOutcome(CommandStatus.error,
            reason: 'The connection was lost while reading. Nothing was changed. Move closer and try again.');
      }
    });
    return out.ran ? (plan: plan, error: null) : (plan: null, error: out.reason);
  }

  static const _notThisCar = CommandOutcome(CommandStatus.notRun,
      reason: 'The selected car or its WiCAN changed. Compare again.');

  Future<InstallPlan> _compare(VehicleProfile car, PackScripts bundle) async {
    final page = _json(_ok(await files.getPage('/api/scripts'), 'list its scripts'));
    final list = page?['scripts'];
    if (page == null || list is! List) {
      throw const _Stop('The WiCAN did not list its scripts. Its firmware may be too old.');
    }
    final sizes = <String, num?>{
      for (final s in list)
        if (s is Map && s['name'] is String)
          s['name'] as String: s['size'] is num ? s['size'] as num : null
        else if (s is String)
          s: null,
    };

    String? otherPack;
    final states = <String, ScriptState>{};
    for (final e in bundle.scripts.entries) {
      if (!sizes.containsKey(e.key)) {
        states[e.key] = ScriptState.missing;
        continue;
      }
      final size = sizes[e.key];
      final isInfo = e.key == 'veh_info'; // always read: it says whose scripts these are
      if (!isInfo && size != null && size != utf8.encode(e.value).length) {
        states[e.key] = ScriptState.different;
        continue;
      }
      final installed = await _read(e.key);
      states[e.key] = installed == null
          ? ScriptState.missing
          : installed == e.value
              ? ScriptState.same
              : ScriptState.different;
      if (isInfo && installed != null) {
        final found = PackIdentity.parseReport(installed)?.pack;
        if (found != bundle.pack) otherPack = found;
      }
    }
    return InstallPlan(
      vehicleId: car.id,
      bleDeviceId: car.bleDeviceId,
      bundle: bundle,
      states: states,
      otherPack: otherPack,
      scriptingOff: page['enabled'] == false,
    );
  }

  /// Carries out [plan]. [onProgress] gets the scripts finished so far.
  Future<InstallResult> install(InstallPlan plan, {void Function(int done, int total)? onProgress}) async {
    final names = plan.toWrite;
    var written = 0;
    var touched = false; // an upload was started
    final out = await runner.withLink('install_scripts', (car) async {
      if (car.id != plan.vehicleId || car.bleDeviceId != plan.bleDeviceId || car.berryPack != plan.bundle.pack) {
        return _notThisCar;
      }
      try {
        for (final n in names) {
          await _compile(n, plan.bundle.scripts[n]!);
        }
        await beforeFirstWrite(car.id);
        // Fails when the folder exists on some firmware; an upload would tell.
        await files.post('/api/fs/mkdir?path=/data/scripts', contentType: '');
        for (final n in names) {
          onProgress?.call(written, names.length);
          final source = plan.bundle.scripts[n]!;
          touched = true;
          _ok(
              await files.post('/api/fs/upload?path=${_file(n)}',
                  contentType: 'application/octet-stream', body: utf8.encode(source)),
              'store $n');
          if (await _read(n) != source) throw _Stop('$n did not arrive intact.');
          written++;
        }
        onProgress?.call(written, names.length);
      } on _Stop catch (e) {
        return CommandOutcome(CommandStatus.error, reason: e.message);
      } catch (e) {
        runner.host.log('install scripts: $e');
        return const CommandOutcome(CommandStatus.error, reason: 'The connection was lost.');
      }
      if (!plan.scriptingOff) await runner.checkPackIdentity();
      return const CommandOutcome(CommandStatus.ran);
    });
    if (out.ran) {
      return InstallResult(true, written, written == 1 ? '1 script installed and checked.' : '$written scripts installed and checked.');
    }
    return InstallResult(
        false,
        written,
        touched
            ? '${out.reason} The install is incomplete ($written of ${names.length} done). '
                'Stay near the car and install again to finish it.'
            : '${out.reason} No script was changed.');
  }

  /// The WiCAN compiles [source] without running or storing it.
  Future<void> _compile(String name, String source) async {
    final res = await files.post('/api/scripts/check',
        contentType: 'application/json', body: utf8.encode(jsonEncode({'src': source})));
    final reply = _json(_ok(res, 'check $name'));
    if (reply?['ok'] != true) {
      runner.host.log('$name: ${res.bodyText}');
      throw _Stop('This WiCAN cannot run $name. Update its firmware and try again.');
    }
  }

  /// A stored script's text, or null when it is not there.
  Future<String?> _read(String name) async {
    final res = await files.getPage('/api/fs/download?path=${_file(name)}');
    if (res.statusCode == 404) return null;
    return _ok(res, 'read $name').bodyText;
  }

  static LinkResponse _ok(LinkResponse r, String what) {
    if (r.isOk) return r;
    throw _Stop(switch (r.statusCode) {
      401 || 403 => 'The WiCAN refused. Set your own Bluetooth passkey on it (not 123456) and pair again.',
      409 || 503 => 'The WiCAN is busy. Try again in a moment.',
      _ => 'The WiCAN could not $what (HTTP ${r.statusCode}).',
    });
  }

  static Map<String, dynamic>? _json(LinkResponse r) {
    try {
      final j = jsonDecode(r.bodyText);
      return j is Map<String, dynamic> ? j : null;
    } catch (_) {
      return null;
    }
  }
}
