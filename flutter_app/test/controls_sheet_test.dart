// SPDX-License-Identifier: MPL-2.0
//
// The Controls sheet (home → Controls) and the Sensors screen without data.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wican_auto_key/models/telemetry_models.dart';
import 'package:wican_auto_key/models/pack_identity.dart';
import 'package:wican_auto_key/models/vehicle_capabilities.dart';
import 'package:wican_auto_key/models/vehicle_profile.dart';
import 'package:wican_auto_key/ui/sheets/berry_scripts_sheet.dart';
import 'package:wican_auto_key/ui/tabs/sensors_matrix_tab.dart';
import 'package:wican_auto_key/ui/theme/app_theme.dart';

VehicleCapabilities _caps({String tier = 'full', Map<String, String> status = const {}}) =>
    VehicleCapabilities.fromJson({
      'schema': 1,
      'pack': 'p',
      'contract_version': 1,
      'display_name': 'Test pack',
      'support_tier': tier,
      'allowed_can_tx_ids': ['0x750'],
      'interlocked_scripts': ['veh_unlock_safe', 'veh_trunk'],
      'capabilities': {
        for (final s in kContractScripts) s: {'status': status[s] ?? 'unverified', 'notes': 'n'},
      },
    });

VehicleProfile _car({bool paired = true}) => VehicleProfile(
      id: 'v',
      name: 'Car',
      subtitle: '',
      bodyStyle: VehicleBodyStyle.sedan,
      trunkLabel: 'Trunk',
      berryPack: 'p',
      bleDeviceId: paired ? 'AA:BB' : null,
    );

Future<List<String>> _pump(
  WidgetTester t, {
  VehicleCapabilities? caps,
  PackIdentity identity = PackIdentity.unknown,
  VehicleProfile? car,
  List<String> installed = const [],
  bool busy = false,
}) async {
  final ran = <String>[];
  t.view.physicalSize = const Size(800, 2400);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  await t.pumpWidget(MaterialApp(
    theme: buildAppTheme(),
    home: Scaffold(
      body: ControlsSheetBody(
        vehicle: car ?? _car(),
        caps: caps ?? _caps(),
        identity: identity,
        connected: installed.isNotEmpty,
        busy: busy,
        installedScripts: installed,
        onRun: (script, label, actionId) => ran.add(script),
      ),
    ),
  ));
  return ran;
}

/// Advances frame by frame (one long pump would be a single animation tick).
Future<void> _hold(WidgetTester t, Duration d) async {
  for (var ms = 0; ms < d.inMilliseconds; ms += 50) {
    await t.pump(const Duration(milliseconds: 50));
  }
}

void main() {
  testWidgets('placeholder and unsupported scripts are shown but never offered', (t) async {
    await _pump(t, caps: _caps(status: {'veh_horn': 'placeholder', 'veh_panic': 'unsupported'}));
    expect(find.byKey(const ValueKey('run_veh_horn')), findsNothing);
    expect(find.byKey(const ValueKey('run_veh_panic')), findsNothing);
    expect(find.byKey(const ValueKey('run_veh_lock')), findsOneWidget);
    expect(find.text('NOT AVAILABLE'), findsNWidgets(2));
  });

  testWidgets('one "not proven" line replaces the chip while every command is unverified', (t) async {
    await _pump(t);
    expect(find.text(kAllUnverifiedNote), findsOneWidget);
    expect(find.text('UNVERIFIED'), findsNothing);

    // One proven command: the rows must tell them apart again.
    await _pump(t, caps: _caps(status: {'veh_lock': 'verified'}));
    expect(find.text(kAllUnverifiedNote), findsNothing);
    expect(find.text('VERIFIED'), findsOneWidget);
    expect(find.text('UNVERIFIED'), findsNWidgets(6));
  });

  testWidgets('an unknown pack offers no command at all', (t) async {
    await _pump(t, caps: VehicleCapabilities.unknown('mystery'));
    for (final s in kContractScripts) {
      expect(find.byKey(ValueKey('run_$s')), findsNothing, reason: s);
    }
  });

  testWidgets('an identity mismatch blocks actuation but keeps read-only scripts', (t) async {
    await _pump(t, identity: const PackIdentity(state: PackIdentityState.mismatch, detectedPack: 'other'));
    expect(find.byKey(const ValueKey('run_veh_unlock')), findsNothing);
    expect(find.byKey(const ValueKey('run_veh_health_check')), findsOneWidget);
    expect(find.byKey(const ValueKey('run_veh_info')), findsOneWidget);
  });

  testWidgets('lock runs on a tap', (t) async {
    final ran = await _pump(t);
    await t.tap(find.byKey(const ValueKey('run_veh_lock')));
    await t.pump();
    expect(ran, ['veh_lock']);
  });

  testWidgets('trunk and panic need a full hold; an early release sends nothing', (t) async {
    final ran = await _pump(t);
    for (final s in ['veh_trunk', 'veh_panic']) {
      final button = find.byKey(ValueKey('run_$s'));
      await t.tap(button);
      await t.pumpAndSettle();
      expect(ran, isEmpty, reason: '$s fired on a tap');

      final g = await t.startGesture(t.getCenter(button));
      await _hold(t, const Duration(milliseconds: 500));
      await g.up();
      await t.pumpAndSettle();
      expect(ran, isEmpty, reason: '$s fired on an early release');

      final g2 = await t.startGesture(t.getCenter(button));
      await _hold(t, const Duration(milliseconds: 1300));
      await g2.up();
      await t.pumpAndSettle();
      expect(ran, [s]);
      ran.clear();
    }
  });

  testWidgets('extra WiCAN scripts need a hold; a missing contract script is flagged', (t) async {
    final ran = await _pump(t, installed: ['veh_lock', 'veh_probe_obd']);
    expect(find.text('veh_probe_obd'), findsOneWidget);
    await t.tap(find.byKey(const ValueKey('run_veh_probe_obd')));
    await t.pumpAndSettle();
    expect(ran, isEmpty);
    expect(find.text('Not installed on the WiCAN'), findsWidgets);
  });

  testWidgets('nothing runs before the WiCAN is paired, or while busy', (t) async {
    var ran = await _pump(t, car: _car(paired: false));
    await t.tap(find.byKey(const ValueKey('run_veh_lock')));
    await t.pump();
    expect(ran, isEmpty);
    ran = await _pump(t, busy: true);
    await t.tap(find.byKey(const ValueKey('run_veh_lock')));
    await t.pump();
    expect(ran, isEmpty);
  });

  testWidgets('Sensors screen opens with no live data (regression: sorted a const list)', (t) async {
    await t.pumpWidget(MaterialApp(
      theme: buildAppTheme(),
      home: Scaffold(
        body: SensorsMatrixTab(
          snapshot: null,
          units: UnitSystem.imperial,
          connected: false,
          isSimulating: false,
          busy: false,
          healthSummary: null,
          onOpenHealth: () {},
          onRunHealthScan: () {},
          onToggleSimulation: () {},
        ),
      ),
    ));
    expect(t.takeException(), isNull);
    expect(find.text('Live OBD-II Sensors'), findsOneWidget);
  });
}
