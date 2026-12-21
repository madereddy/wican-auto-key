// SPDX-License-Identifier: MPL-2.0
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:wican_auto_key/models/pack_identity.dart';
import 'package:wican_auto_key/models/vehicle_capabilities.dart';
import 'package:wican_auto_key/models/vehicle_profile.dart';
import 'package:wican_auto_key/services/capability_enforcement.dart';
import 'package:wican_auto_key/services/capability_service.dart';

Map<String, dynamic> _manifest(
  String pack, {
  String tier = 'full',
  Map<String, String> status = const {},
  String fallback = 'unverified',
}) =>
    {
      'schema': 1,
      'pack': pack,
      'contract_version': 1,
      'display_name': 'Test $pack',
      'support_tier': tier,
      'allowed_can_tx_ids': ['0x750'],
      'interlocked_scripts': ['veh_unlock_safe', 'veh_trunk'],
      'capabilities': {
        for (final s in kContractScripts)
          s: {'status': status[s] ?? fallback, 'notes': 'n'},
      },
    };

VehicleCapabilities _caps(String pack,
        {String tier = 'full', Map<String, String> status = const {}, String fallback = 'unverified'}) =>
    VehicleCapabilities.fromJson(_manifest(pack, tier: tier, status: status, fallback: fallback));

VehicleProfile _vehicle({bool enabled = true, bool confirmed = false, String pack = 'p'}) =>
    VehicleProfile(
      id: 'v',
      name: 'Car',
      subtitle: '',
      bodyStyle: VehicleBodyStyle.sedan,
      trunkLabel: 'Trunk',
      bleDeviceId: 'AA:BB',
      berryPack: pack,
      drivewayTestConfirmed: confirmed,
      proximity: ProximityConfig(enabled: enabled, stage1WelcomeLights: true),
    );

PackIdentity _id(PackIdentityState s, {String? pack}) =>
    PackIdentity(state: s, detectedPack: pack, checkedAt: DateTime(2026));

void main() {
  group('manifest parsing', () {
    test('parses statuses, tier and sets', () {
      final c = VehicleCapabilities.tryParse(jsonEncode(_manifest('p', tier: 'partial', status: {'veh_lock': 'verified', 'veh_horn': 'placeholder'})))!;
      expect(c.tier, SupportTier.partial);
      expect(c.statusOf('veh_lock'), CapabilityStatus.verified);
      expect(c.statusOf('veh_horn'), CapabilityStatus.placeholder);
      expect(c.interlockedScripts, contains('veh_trunk'));
      expect(c.isFallback, isFalse);
    });

    test('bad JSON, wrong schema and unknown values fail closed', () {
      expect(VehicleCapabilities.tryParse('nope'), isNull);
      expect(VehicleCapabilities.tryParse('{"schema":2,"pack":"x"}'), isNull);
      final c = VehicleCapabilities.fromJson({
        'pack': 'x',
        'support_tier': 'wat',
        'capabilities': {'veh_lock': {'status': 'verifiedish'}},
      });
      expect(c.tier, SupportTier.telemetryOnly);
      expect(c.statusOf('veh_lock'), CapabilityStatus.unsupported);
      expect(c.statusOf('veh_missing'), CapabilityStatus.unsupported);
    });

    test('unknown pack is telemetry-only with everything unsupported', () {
      final catalog = CapabilityCatalog.fromSources([jsonEncode(_manifest('p'))]);
      final unknown = catalog.forPack('nope');
      expect(unknown.isFallback, isTrue);
      expect(unknown.tier, SupportTier.telemetryOnly);
      for (final s in kContractScripts) {
        expect(unknown.statusOf(s), CapabilityStatus.unsupported);
      }
      expect(catalog.forPack(null).isFallback, isTrue);
      expect(const CapabilityCatalog.empty().forPack('p').isFallback, isTrue);
    });

    test('bundled manifests match berry_scripts and cover every template pack', () {
      final sources = <String>[];
      for (final f in Directory('assets/packs').listSync().whereType<File>()) {
        final name = f.uri.pathSegments.last;
        if (!name.endsWith('.json')) continue;
        sources.add(f.readAsStringSync());
        final original = File('../berry_scripts/${name.replaceAll('.json', '')}/vehicle.json');
        expect(f.readAsStringSync(), original.readAsStringSync(), reason: '$name stale');
      }
      final catalog = CapabilityCatalog.fromSources(sources);
      for (final t in VehicleProfile.templateCatalog) {
        expect(catalog.forPack(t.berryPack).isFallback, isFalse, reason: t.berryPack);
      }
      final toyota = catalog.forPack('toyota_2015_main_body');
      expect(toyota.tier, SupportTier.full);
      expect(toyota.statusOf('veh_unlock_safe'), CapabilityStatus.unverified);
      expect(catalog.forPack('honda_2025_cgw').tier, SupportTier.telemetryOnly);
      expect(catalog.forPack('honda_2025_cgw').statusOf('veh_unlock_safe'), CapabilityStatus.placeholder);
    });
  });

  group('identity parsing', () {
    PackIdentity ev(int code, String body, {String pack = 'p'}) => PackIdentity.evaluate(
        statusCode: code, body: body, expectedPack: pack, expectedContract: 1, now: DateTime(2026));

    test('finds the JSON anywhere: plain, embedded and escaped', () {
      const line = '{"wican_auto_key_pack":"p","contract":1}';
      expect(ev(200, line).state, PackIdentityState.match);
      expect(ev(200, 'noise\n$line\nmore').state, PackIdentityState.match);
      expect(ev(200, jsonEncode({'ok': true, 'output': line})).state, PackIdentityState.match);
      expect(ev(200, jsonEncode({'ok': true, 'output': 'a\n$line'}), pack: 'p').detectedContract, 1);
    });

    test('mismatch on other pack or contract', () {
      final other = ev(200, jsonEncode({'output': '{"wican_auto_key_pack":"honda","contract":1}'}));
      expect(other.state, PackIdentityState.mismatch);
      expect(other.detectedPack, 'honda');
      expect(ev(200, '{"wican_auto_key_pack":"p","contract":2}').state, PackIdentityState.mismatch);
    });

    test('404 is missing; busy/auth/garbage are inconclusive, not cached verdicts', () {
      expect(ev(404, '{"error":"Script \'veh_info\' not installed"}').state, PackIdentityState.missing);
      expect(ev(409, 'busy').state, PackIdentityState.unknown);
      expect(ev(401, '').state, PackIdentityState.unknown);
      expect(ev(200, 'veh_info: mock ok').state, PackIdentityState.unknown);
    });

    test('cache policy and JSON roundtrip', () {
      final now = DateTime(2026, 6, 1);
      final fresh = PackIdentity(state: PackIdentityState.match, checkedAt: now);
      expect(fresh.needsCheck(now.add(const Duration(days: 1))), isFalse);
      expect(fresh.needsCheck(now.add(const Duration(days: 8))), isTrue);
      expect(PackIdentity.unknown.needsCheck(now), isTrue);
      final missing = PackIdentity(state: PackIdentityState.missing, checkedAt: now);
      expect(missing.needsCheck(now.add(const Duration(minutes: 11))), isTrue);
      final rt = PackIdentity.fromJson(jsonDecode(jsonEncode(fresh.toJson())));
      expect(rt.state, PackIdentityState.match);
      expect(rt.checkedAt, now);
      expect(PackIdentity.fromJson(null).state, PackIdentityState.unknown);
    });
  });

  group('gateScript', () {
    final caps = _caps('p', tier: 'partial', status: {
      'veh_lock': 'verified',
      'veh_lights': 'placeholder',
      'veh_horn': 'unsupported',
    });
    test('verified / unverified / placeholder / unsupported', () {
      expect(gateScript('veh_lock', caps, PackIdentity.unknown).access, ScriptAccess.available);
      expect(gateScript('veh_unlock', caps, PackIdentity.unknown).access, ScriptAccess.availableUnverified);
      expect(gateScript('veh_lights', caps, PackIdentity.unknown).allowed, isFalse);
      expect(gateScript('veh_horn', caps, PackIdentity.unknown).allowed, isFalse);
    });

    test('mismatch blocks actuation but not read-only scripts', () {
      final bad = _id(PackIdentityState.mismatch, pack: 'honda_2025_cgw');
      final g = gateScript('veh_lock', caps, bad);
      expect(g.allowed, isFalse);
      expect(g.reason, contains('honda_2025_cgw'));
      expect(gateScript('veh_health_check', caps, bad).allowed, isTrue);
      expect(gateScript('veh_info', caps, bad).allowed, isTrue);
    });

    test('missing identity still allows (gentle hint only)', () {
      expect(gateScript('veh_lock', caps, _id(PackIdentityState.missing)).allowed, isTrue);
    });

    test('unknown pack blocks everything; probe scripts only on non-telemetry packs', () {
      final unknown = VehicleCapabilities.unknown('zzz');
      for (final s in kContractScripts) {
        expect(gateScript(s, unknown, PackIdentity.unknown).allowed, isFalse);
      }
      expect(gateScript('veh_probe_api', caps, PackIdentity.unknown).allowed, isTrue);
      expect(gateScript('veh_probe_api', _caps('p', tier: 'telemetry_only', fallback: 'placeholder'), PackIdentity.unknown).allowed, isFalse);
    });
  });

  group('walk-up gate / effectiveProximityProfile', () {
    test('verified: allowed, profile unchanged apart from the guard script list', () {
      final c = _caps('p', status: {'veh_unlock_safe': 'verified'});
      final v = _vehicle();
      final eff = effectiveProximityProfile(v, c, PackIdentity.unknown);
      final want = Map<String, dynamic>.from(v.proximity.toJson());
      final got = Map<String, dynamic>.from(eff.proximity.toJson())..remove('guardScripts');
      expect(got, want);
      expect(eff.toJson()..remove('proximity'), v.toJson()..remove('proximity'));
      expect(v.proximity.guardScripts, isNull); // stored profile not mutated
    });

    test('unverified needs per-car driveway confirmation; stored intent is kept', () {
      final c = _caps('p');
      final v = _vehicle();
      final g = walkUpGate(v, c, PackIdentity.unknown);
      expect(g.needsDrivewayConfirmation, isTrue);
      final eff = effectiveProximityProfile(v, c, PackIdentity.unknown);
      expect(eff.proximity.enabled, isFalse);
      expect(v.proximity.enabled, isTrue); // not mutated
      final confirmed = _vehicle(confirmed: true);
      expect(effectiveProximityProfile(confirmed, c, PackIdentity.unknown).proximity.enabled, isTrue);
    });

    test('placeholder / unsupported / telemetry-only / unknown never allowed, even if confirmed', () {
      final v = _vehicle(confirmed: true);
      for (final st in ['placeholder', 'unsupported']) {
        final c = _caps('p', status: {'veh_unlock_safe': st});
        expect(walkUpGate(v, c, PackIdentity.unknown).allowed, isFalse, reason: st);
        expect(effectiveProximityProfile(v, c, PackIdentity.unknown).proximity.enabled, isFalse);
      }
      final tele = _caps('p', tier: 'telemetry_only', status: {'veh_unlock_safe': 'verified'});
      expect(walkUpGate(v, tele, PackIdentity.unknown).allowed, isFalse);
      expect(walkUpGate(v, VehicleCapabilities.unknown(), PackIdentity.unknown).decision, WalkUpDecision.blockedNoPack);
    });

    test('identity mismatch blocks even verified + confirmed', () {
      final c = _caps('p', fallback: 'verified');
      final v = _vehicle(confirmed: true);
      final bad = _id(PackIdentityState.mismatch, pack: 'honda_2025_cgw');
      expect(walkUpGate(v, c, bad).decision, WalkUpDecision.blockedIdentityMismatch);
      expect(effectiveProximityProfile(v, c, bad).proximity.enabled, isFalse);
      expect(walkUpGate(v, c, _id(PackIdentityState.missing)).allowed, isTrue);
    });

    test('welcome lights dropped when veh_lights cannot run; disabled profile untouched', () {
      final c = _caps('p', fallback: 'verified', status: {'veh_lights': 'placeholder'});
      final eff = effectiveProximityProfile(_vehicle(confirmed: true), c, PackIdentity.unknown);
      expect(eff.proximity.enabled, isTrue);
      expect(eff.proximity.stage1WelcomeLights, isFalse);
      final off = _vehicle(enabled: false);
      expect(effectiveProximityProfile(off, _caps('p'), PackIdentity.unknown).proximity.enabled, isFalse);
    });
  });

  group('guard runnable scripts (placeholders skipped by the walk-up guard)', () {
    test('placeholder lock / panic / lights are left out; unlock stays', () {
      final c = _caps('p', fallback: 'verified', status: {
        'veh_lock': 'placeholder',
        'veh_panic': 'unsupported',
        'veh_lights': 'placeholder',
      });
      final v = _vehicle(confirmed: true);
      expect(guardRunnableScripts(v, c, PackIdentity.unknown), {'veh_unlock_safe'});
      final eff = effectiveProximityProfile(v, c, PackIdentity.unknown);
      expect(eff.proximity.guardMayRun('veh_unlock_safe'), isTrue);
      for (final s in ['veh_lock', 'veh_panic', 'veh_lights', 'veh_trunk', 'veh_horn']) {
        expect(eff.proximity.guardMayRun(s), isFalse, reason: s);
      }
    });

    test('verified / unverified scripts are runnable', () {
      final c = _caps('p', status: {'veh_unlock_safe': 'verified', 'veh_lock': 'verified'});
      expect(
        guardRunnableScripts(_vehicle(), c, PackIdentity.unknown),
        {'veh_unlock_safe', 'veh_lock', 'veh_panic', 'veh_lights'},
      );
    });

    test('nothing at all when walk-up is not allowed or the car is off', () {
      final v = _vehicle(confirmed: true);
      final bad = _id(PackIdentityState.mismatch, pack: 'honda_2025_cgw');
      expect(guardRunnableScripts(v, _caps('p', fallback: 'verified'), bad), isEmpty);
      expect(guardRunnableScripts(v, VehicleCapabilities.unknown(), PackIdentity.unknown), isEmpty);
      expect(guardRunnableScripts(_vehicle(), _caps('p'), PackIdentity.unknown), isEmpty); // not confirmed
      final off = effectiveProximityProfile(
          _vehicle(enabled: false), _caps('p', fallback: 'verified'), PackIdentity.unknown);
      expect(off.proximity.guardScripts, isEmpty);
    });

    test('a profile without the list (older build) runs nothing: fails closed', () {
      expect(const ProximityConfig(enabled: true).guardMayRun('veh_lock'), isFalse);
      final legacy = ProximityConfig.fromJson({'enabled': true});
      expect(legacy.guardScripts, isNull);
      expect(legacy.guardMayRun('veh_unlock_safe'), isFalse);
    });

    test('the list survives the JSON trip to the guard; stored profiles leave it out', () {
      final eff = effectiveProximityProfile(
          _vehicle(confirmed: true), _caps('p', fallback: 'verified', status: {'veh_panic': 'placeholder'}),
          PackIdentity.unknown);
      final back = VehicleProfile.fromJson(jsonDecode(jsonEncode(eff.toJson())) as Map<String, dynamic>);
      expect(back.proximity.guardScripts, {'veh_unlock_safe', 'veh_lock', 'veh_lights'});
      expect(_vehicle().proximity.toJson().containsKey('guardScripts'), isFalse);
    });

    test('bundled packs: Corolla runs everything; telemetry-only packs run nothing', () {
      final corolla = VehicleCapabilities.tryParse(
          File('assets/packs/toyota_2015_main_body.json').readAsStringSync())!;
      expect(
        guardRunnableScripts(_vehicle(confirmed: true, pack: 'toyota_2015_main_body'), corolla,
            PackIdentity.unknown),
        {'veh_unlock_safe', 'veh_lock', 'veh_panic', 'veh_lights'},
      );
      for (final pack in ['honda_2025_cgw', 'honda_2015_micu', 'toyota_2025_tnga']) {
        final c = VehicleCapabilities.tryParse(File('assets/packs/$pack.json').readAsStringSync())!;
        expect(guardRunnableScripts(_vehicle(confirmed: true, pack: pack), c, PackIdentity.unknown),
            isEmpty, reason: pack);
      }
    });
  });

  group('quick controls plan', () {
    final all = _vehicle().quickActionCatalog;
    test('panic unavailable -> hidden and SOS note requested', () {
      final c = _caps('p', status: {'veh_panic': 'placeholder', 'veh_lights': 'placeholder'});
      final plan = planQuickActions([all['lock']!, all['lights']!, all['panic']!], c, PackIdentity.unknown);
      expect(plan.actions.map((a) => a.action.id), ['lock', 'lights']);
      expect(plan.actions.last.gate.allowed, isFalse); // shown disabled
      expect(plan.showPanicSosNote, isTrue);
      expect(plan.anyUnverified, isTrue);
      expect(kPanicSosNote, contains('Emergency SOS'));
    });

    test('panic available -> shown, no note; all verified -> no unverified hint', () {
      final plan = planQuickActions([all['panic']!], _caps('p', fallback: 'verified'), PackIdentity.unknown);
      expect(plan.actions.length, 1);
      expect(plan.showPanicSosNote, isFalse);
      expect(plan.anyUnverified, isFalse);
    });
  });

  group('VehicleProfile pack persistence / migration', () {
    test('roundtrip keeps pack, confirmation and identity', () {
      final v = _vehicle(confirmed: true).copyWith(packIdentity: _id(PackIdentityState.match, pack: 'p'));
      final rt = VehicleProfile.fromJson(jsonDecode(jsonEncode(v.toJson())) as Map<String, dynamic>);
      expect(rt.berryPack, 'p');
      expect(rt.drivewayTestConfirmed, isTrue);
      expect(rt.packIdentity.state, PackIdentityState.match);
    });

    test('legacy Corolla profile: pack inferred, unconfirmed, walk-up intent preserved', () {
      final legacy = <String, dynamic>{
        'id': 'toyota_corolla_2015',
        'name': '2015 Toyota Corolla',
        'subtitle': 'Toyota Main Body 0x750 • 500 kbps',
        'proximity': {'enabled': true},
        'bleDeviceId': 'AA:BB',
      };
      final v = VehicleProfile.fromJson(legacy);
      expect(v.berryPack, 'toyota_2015_main_body');
      expect(v.drivewayTestConfirmed, isFalse);
      expect(v.proximity.enabled, isTrue);
      expect(v.packIdentity.state, PackIdentityState.unknown);
    });

    test('inference: timestamped template id, subtitle, and custom -> null', () {
      expect(VehicleProfile.inferBerryPack(id: 'honda_pilot_2025_1700000000'), 'honda_2025_cgw');
      expect(VehicleProfile.inferBerryPack(id: 'veh_1', subtitle: 'Honda MICU / B-CAN Template'), 'honda_2015_micu');
      expect(VehicleProfile.inferBerryPack(id: 'veh_1', subtitle: 'WiCAN PRO • Berry Scripts'), isNull);
    });

    test('changing WiCAN or pack resets identity; pack change resets confirmation', () {
      final v = _vehicle(confirmed: true).copyWith(packIdentity: _id(PackIdentityState.match, pack: 'p'));
      expect(v.copyWith(name: 'x').packIdentity.state, PackIdentityState.match);
      expect(v.copyWith(bleDeviceId: 'CC:DD').packIdentity.state, PackIdentityState.unknown);
      final other = v.copyWith(berryPack: 'q');
      expect(other.packIdentity.state, PackIdentityState.unknown);
      expect(other.drivewayTestConfirmed, isFalse);
    });

    test('templates instantiate with their pack', () {
      for (final t in VehicleProfile.templateCatalog) {
        expect(t.instantiate().berryPack, t.berryPack);
      }
    });
  });
}
