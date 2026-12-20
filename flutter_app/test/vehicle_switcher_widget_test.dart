import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wican_auto_key/models/vehicle_profile.dart';
import 'package:wican_auto_key/ui/sheets/vehicle_switcher_sheet.dart';

void main() {
  testWidgets('VehicleEditorDialog edits vehicle name, paint color, and preserves BLE pairing',
      (tester) async {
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
    await tester.tap(find.byTooltip('Blueprint Blue'));
    await tester.pump();
    expect(find.text('Paint Finish: Blueprint Blue'), findsOneWidget);

    await tester.tap(find.text('Save Changes'));
    await tester.pumpAndSettle();

    expect(saved, isNotNull);
    expect(saved!.name, 'My 2015 Sedan');
    expect(saved!.paintColor, VehiclePaintColor.blueprintBlue);
    // Crucial invariant: editing appearance must never erase BLE pairing or security status
    expect(saved!.bleDeviceId, 'AA:BB:CC:DD:EE:FF');
    expect(saved!.securityHardened, isTrue);
  });
}
