import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wican_auto_key/models/vehicle_profile.dart';
import 'package:wican_auto_key/services/vehicle_share_codec.dart';
import 'package:wican_auto_key/ui/sheets/vehicle_share_sheet.dart';

VehicleProfile _source() => VehicleProfile.defaults().first.copyWith(
      paintColor: VehiclePaintColor.barcelonaRed,
      bleDeviceId: 'AA:BB:CC:DD:EE:FF',
      bleDeviceName: 'WiC_Secret',
      securityHardened: true,
      lastRssi: -50,
      lastVoltage: 12.6,
      proximity: const ProximityConfig(
        enabled: true,
        unlockRssiDbm: -66,
        awayCooldownSeconds: 120,
        requireTapConfirmation: true,
      ),
    );

String _decodeJson(String payload) {
  var b = payload.substring(VehicleShareCodec.prefix.length);
  b = b.padRight(b.length + (4 - b.length % 4) % 4, '=');
  return utf8.decode(gzip.decode(base64Url.decode(b)));
}

String _forge(Map<String, dynamic> m) =>
    '${VehicleShareCodec.prefix}${base64Url.encode(gzip.encode(utf8.encode(jsonEncode(m)))).replaceAll('=', '')}';

void main() {
  deepLinkTests();
  test('carries a custom vehicle\'s script pack; identity and driveway test start over', () {
    final src = _source().copyWith(
      name: 'My Daily',
      berryPack: 'toyota_2015_main_body',
      drivewayTestConfirmed: true,
    );
    final r = VehicleShareCodec.decode(VehicleShareCodec.encode(src)).profile;
    expect(r.berryPack, 'toyota_2015_main_body');
    expect(r.drivewayTestConfirmed, isFalse);
  });

  test('carries the WiCAN sleep voltage, clamped', () {
    final r = VehicleShareCodec.decode(VehicleShareCodec.encode(_source().copyWith(wicanSleepVolts: 12.4))).profile;
    expect(r.wicanSleepVolts, 12.4);
    expect(VehicleShareCodec.decode(_forge({'v': 1, 'name': 'X', 'sleepV': 3})).profile.wicanSleepVolts,
        VehicleProfile.minWicanSleepVolts);
    expect(VehicleShareCodec.decode(_forge({'v': 1, 'name': 'X', 'sleepV': 'x'})).profile.wicanSleepVolts,
        VehicleProfile.defaultWicanSleepVolts);
  });

  test('rejects a malformed pack name', () {
    final r = VehicleShareCodec.decode(_forge({'v': 1, 'name': 'X', 'pack': '../etc'})).profile;
    expect(r.berryPack, isNull);
  });

  test('round-trips appearance and proximity tuning', () {
    final src = _source();
    final r = VehicleShareCodec.decode(VehicleShareCodec.encode(src)).profile;
    expect(r.name, src.name);
    expect(r.subtitle, src.subtitle);
    expect(r.bodyStyle, src.bodyStyle);
    expect(r.paintColor, VehiclePaintColor.barcelonaRed);
    expect(r.trunkLabel, src.trunkLabel);
    expect(r.supportsFactoryOilTemp, src.supportsFactoryOilTemp);
    expect(r.proximity.unlockRssiDbm, -66);
    expect(r.proximity.awayCooldownSeconds, 120);
    expect(r.proximity.requireTapConfirmation, isTrue);
    expect(VehicleShareCodec.decode(VehicleShareCodec.encode(src)).berryPack, 'toyota_2015_main_body');
  });

  test('payload excludes device and secret fields', () {
    final json = _decodeJson(VehicleShareCodec.encode(_source()));
    for (final bad in [
      'bleDeviceId', 'bleDeviceName', 'lastRssi', 'lastVoltage', 'securityHardened',
      'AA:BB:CC:DD:EE:FF', 'WiC_Secret', 'token', 'password', 'passkey', 'pin',
    ]) {
      expect(json.toLowerCase().contains(bad.toLowerCase()), isFalse, reason: bad);
    }
    final r = VehicleShareCodec.decode(VehicleShareCodec.encode(_source())).profile;
    expect(r.bleDeviceId, isNull);
    expect(r.bleDeviceName, isNull);
    expect(r.securityHardened, isFalse);
  });

  test('import forces proximity disabled even if payload says enabled', () {
    final forged = _forge({
      'v': 1,
      'name': 'X',
      'prox': {'enabled': true, 'unlock': -60},
    });
    expect(VehicleShareCodec.decode(forged).profile.proximity.enabled, isFalse);
    expect(VehicleShareCodec.decode(VehicleShareCodec.encode(_source())).profile.proximity.enabled,
        isFalse);
  });

  test('generates a new id on collision and tolerates missing fields', () {
    final now = DateTime.fromMillisecondsSinceEpoch(1000);
    final p = VehicleShareCodec.decode(_forge({'v': 1}),
            existingIds: {'veh_1000'}, now: now)
        .profile;
    expect(p.id, isNot('veh_1000'));
    expect(p.name, 'Vehicle');
    expect(p.proximity.unlockRssiDbm, -62);
  });

  test('clamps unsafe thresholds and rejects bad script names', () {
    final p = VehicleShareCodec.decode(_forge({
      'v': 1,
      'prox': {'unlock': -10, 'samples': 1, 'cool': 1, 'unlockScript': 'rm -rf'},
    })).profile.proximity;
    expect(p.unlockRssiDbm, -45);
    expect(p.requiredConfirmSamples, 3);
    expect(p.awayCooldownSeconds, 60);
    expect(p.unlockScriptName, 'veh_unlock_safe');
  });

  test('rejects unknown version, malformed, and oversized payloads', () {
    void bad(String s) => expect(() => VehicleShareCodec.decode(s),
        throwsA(isA<VehicleShareException>()), reason: s);
    bad('wak2:abcd');
    bad(_forge({'v': 2}));
    bad('hello world');
    bad('');
    bad('wak1:!!!notbase64');
    bad('wak1:QUJD'); // valid base64, not gzip
    bad('${VehicleShareCodec.prefix}${'A' * 5000}');
    bad(_forge({'v': 1, 'name': 'x' * 20000}));
  });

  test('deep link round-trip', () {
    final link = VehicleShareCodec.toLink(_source());
    expect(link.startsWith('wicanautokey://import?p='), isTrue);
    expect(VehicleShareCodec.decode(link).profile.name, _source().name);
    expect(VehicleShareCodec.decode('Here you go: $link thanks').profile.name, _source().name);
  });

  testWidgets('import dialog previews then confirms; nothing added before confirm', (tester) async {
    VehicleProfile? added;
    await tester.pumpWidget(MaterialApp(
      theme: ThemeData.dark(useMaterial3: true),
      home: Scaffold(
        body: Builder(
          builder: (ctx) => ElevatedButton(
            onPressed: () => showImportSetupDialog(
              context: ctx,
              existingIds: const {},
              onImport: (v) => added = v,
            ),
            child: const Text('Open'),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();

    await tester.enterText(find.byType(TextField), 'garbage');
    await tester.tap(find.text('Preview'));
    await tester.pump();
    expect(find.byKey(const Key('import_error')), findsOneWidget);

    await tester.enterText(find.byType(TextField), VehicleShareCodec.encode(_source()));
    await tester.tap(find.text('Preview'));
    await tester.pump();
    expect(find.byKey(const Key('import_preview_name')), findsOneWidget);
    expect(find.textContaining('-66 dBm'), findsOneWidget);
    expect(find.textContaining('toyota_2015_main_body'), findsOneWidget);
    expect(added, isNull);

    await tester.tap(find.text('Add vehicle'));
    await tester.pumpAndSettle();
    expect(added, isNotNull);
    expect(added!.proximity.enabled, isFalse);
    expect(added!.bleDeviceId, isNull);
  });
}

void deepLinkTests() {
  group('deep link handling (dashboard-independent)', () {
    test('relock tuning round-trips and is clamped >= 8 dB below unlock', () {
      final p = VehicleShareCodec.decode(_forge({
        'v': 1,
        'prox': {'unlock': -66, 'relockRssi': -60, 'relockWin': 5000, 'relock': false},
      })).profile.proximity;
      expect(p.walkAwayLockRssiDbm, -74);
      expect(p.walkAwayRelockWindowSeconds, 600);
      expect(p.walkAwayRelock, isFalse);
    });
    test('link without payload or with wrong text is rejected', () {
      expect(() => VehicleShareCodec.decode('wicanautokey://import'),
          throwsA(isA<VehicleShareException>()));
      expect(() => VehicleShareCodec.decode('wicanautokey://import?p='),
          throwsA(isA<VehicleShareException>()));
    });
    test('link with unsupported version is rejected', () {
      expect(() => VehicleShareCodec.decode('wicanautokey://import?p=wak9:abc'),
          throwsA(isA<VehicleShareException>()));
    });
  });
}
