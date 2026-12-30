// SPDX-License-Identifier: MPL-2.0
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wican_auto_key/models/pack_identity.dart';
import 'package:wican_auto_key/models/vehicle_capabilities.dart';
import 'package:wican_auto_key/models/vehicle_profile.dart';
import 'package:wican_auto_key/services/capability_enforcement.dart';
import 'package:wican_auto_key/ui/sheets/berry_scripts_sheet.dart';
import 'package:wican_auto_key/ui/sheets/safety_proximity_sheet.dart';

void main() {
  final caps = VehicleCapabilities.tryParse(
      File('assets/packs/toyota_2015_main_body.json').readAsStringSync())!;
  final car = VehicleProfile(
    id: 'v1',
    name: 'Corolla',
    subtitle: '',
    bodyStyle: VehicleBodyStyle.sedan,
    trunkLabel: 'Trunk',
    berryPack: 'toyota_2015_main_body',
  );

  test('the Corolla pack warns about locking with the fob; no note is fine', () {
    expect(caps.ownerNote, allOf(contains('lock from this app'), contains('fob')));
    expect(VehicleCapabilities.unknown().ownerNote, isEmpty);
  });

  testWidgets('the Controls sheet shows it', (t) async {
    await t.pumpWidget(MaterialApp(
      home: Scaffold(
        body: ControlsSheetBody(
          vehicle: car,
          caps: caps,
          identity: PackIdentity.unknown,
          connected: false,
          busy: false,
          installedScripts: const [],
          onRun: (_, _, _) {},
        ),
      ),
    ));
    expect(find.text(caps.ownerNote), findsOneWidget);
  });

  testWidgets('the Walk-Up sheet shows it', (t) async {
    await t.pumpWidget(MaterialApp(
      home: Builder(
        builder: (c) => TextButton(
          onPressed: () => showSafetyProximitySheet(
            context: c,
            vehicle: car,
            walkUpGate: const WalkUpGate(WalkUpDecision.allowed),
            ownerNote: caps.ownerNote,
            onConfirmDrivewayTest: () {},
            onSaveConfig: (_) {},
            onForceArmTest: () {},
            onOpenChecklist: () {},
          ),
          child: const Text('open'),
        ),
      ),
    ));
    await t.tap(find.text('open'));
    await t.pumpAndSettle();
    expect(find.text(caps.ownerNote), findsOneWidget);
  });
}
