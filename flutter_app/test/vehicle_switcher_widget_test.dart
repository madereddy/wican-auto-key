import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wican_auto_key/models/vehicle_profile.dart';
import 'package:wican_auto_key/ui/sheets/vehicle_switcher_sheet.dart';

void main() {
  // The editor grew a pack picker; give it a phone-height surface.
  void tallScreen(WidgetTester tester) {
    tester.view.physicalSize = const Size(800, 1600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
  }

  testWidgets('VehicleEditorDialog edits vehicle name, paint color, and preserves BLE pairing',
      (tester) async {
    tallScreen(tester);
    final original = VehicleProfile.defaults().first.copyWith(
      bleDeviceId: 'AA:BB:CC:DD:EE:FF',
      bleDeviceName: 'WiC_Primary',
      securityHardened: true,
    );
    VehicleProfile? saved;

    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.dark(useMaterial3: true),
        home: Scaffold(
          body: Builder(
            builder: (ctx) => ElevatedButton(
              onPressed: () => showVehicleEditorDialog(
                context: ctx,
                existing: original,
                onSave: (v) => saved = v,
              ),
              child: const Text('Open Editor'),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('Open Editor'));
    await tester.pumpAndSettle();

    expect(find.text('Edit 2015 Toyota Corolla'), findsOneWidget);

    // Change name and select Blueprint Blue swatch
    await tester.enterText(find.byType(TextField).first, 'My 2015 Sedan');
    await tester.ensureVisible(find.byTooltip('Blueprint Blue'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Blueprint Blue'));
    await tester.pump();
    expect(find.text('Paint Finish: Blueprint Blue'), findsOneWidget);

    await tester.ensureVisible(find.text('Save Changes'));
    await tester.tap(find.text('Save Changes'));
    await tester.pumpAndSettle();

    expect(saved, isNotNull);
    expect(saved!.name, 'My 2015 Sedan');
    expect(saved!.paintColor, VehiclePaintColor.blueprintBlue);
    // Crucial invariant: editing appearance must never erase BLE pairing or security status
    expect(saved!.bleDeviceId, 'AA:BB:CC:DD:EE:FF');
    expect(saved!.securityHardened, isTrue);
    expect(saved!.berryPack, original.berryPack, reason: 'pack kept unless changed');
  });

  testWidgets('custom vehicle can pick its Berry script pack', (tester) async {
    tallScreen(tester);
    VehicleProfile? saved;
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.dark(useMaterial3: true),
        home: Scaffold(
          body: Builder(
            builder: (ctx) => ElevatedButton(
              onPressed: () => showVehicleEditorDialog(
                context: ctx,
                onSave: (v) => saved = v,
              ),
              child: const Text('Open Editor'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open Editor'));
    await tester.pumpAndSettle();

    await tester.enterText(find.byType(TextField).first, 'My Daily');
    await tester.tap(find.byKey(const ValueKey('berry_pack_dropdown')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('toyota_2015_main_body').last);
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Add'));
    await tester.tap(find.text('Add'));
    await tester.pumpAndSettle();

    expect(saved, isNotNull);
    expect(saved!.berryPack, 'toyota_2015_main_body');
    expect(saved!.drivewayTestConfirmed, isFalse);
  });

  testWidgets('removing a car takes the overflow menu and a confirmation', (tester) async {
    tallScreen(tester);
    final cars = VehicleProfile.defaults();
    final removed = <int>[];
    final selected = <int>[];

    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (ctx) => ElevatedButton(
            onPressed: () => showVehicleSwitcherSheet(
              context: ctx,
              vehicles: cars,
              selectedIndex: 0,
              onSelect: selected.add,
              onAddVehicle: (_) {},
              onEditVehicle: (_, _) {},
              onDeleteVehicle: removed.add,
            ),
            child: const Text('Open'),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();

    final second = cars[1].name;
    await tester.tap(find.byTooltip('More for $second'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Remove'));
    await tester.pumpAndSettle();
    expect(find.text('Remove $second?'), findsOneWidget);

    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(removed, isEmpty);

    await tester.tap(find.byTooltip('More for $second'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Remove'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Remove'));
    await tester.pumpAndSettle();
    expect(removed, [1]);
    expect(selected, isEmpty);
  });
}
