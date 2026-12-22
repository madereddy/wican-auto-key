import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wican_auto_key/models/vehicle_profile.dart';
import 'package:wican_auto_key/ui/widgets/car3d/car_model.dart';
import 'package:wican_auto_key/ui/widgets/car3d/car_renderer.dart';
import 'package:wican_auto_key/ui/widgets/car3d/car_showroom.dart';
import 'package:wican_auto_key/ui/widgets/home_controls.dart';

void main() {
  test('every built-in template has its own 3D shape with matching body style', () {
    for (final tpl in VehicleProfile.templateCatalog) {
      final v = tpl.instantiate();
      final shape = CarShape.forVehicle(v);
      expect(shape.key, tpl.templateId, reason: tpl.name);
      expect(shape.style, tpl.bodyStyle, reason: tpl.name);
    }
  });

  test('custom vehicles fall back by name, then body style', () {
    final renamed = VehicleProfile(
      id: 'custom_1',
      name: 'Our 2025 Honda Pilot',
      subtitle: '',
      bodyStyle: VehicleBodyStyle.suv,
      trunkLabel: 'Tailgate',
    );
    expect(CarShape.forVehicle(renamed).key, 'honda_pilot_2025');
    final unknown = VehicleProfile(
      id: 'custom_2',
      name: 'Shop Truck',
      subtitle: '',
      bodyStyle: VehicleBodyStyle.truck,
      trunkLabel: 'Tailgate',
    );
    expect(CarShape.forVehicle(unknown).style, VehicleBodyStyle.truck);
  });

  test('meshes are well formed for every shape', () {
    for (final shape in CarShape.catalog.values) {
      final mesh = shape.build();
      expect(mesh.indices.length, mesh.triangleCount * 3);
      expect(mesh.depthBias.length, mesh.triangleCount);
      expect(mesh.normals.length, mesh.positions.length);
      expect(mesh.triangleCount, greaterThan(1000));
      for (final i in mesh.indices) {
        expect(i, inInclusiveRange(0, mesh.positions.length - 1));
      }
      for (final p in mesh.positions) {
        expect(p.y, greaterThanOrEqualTo(-0.001));
        // Roof rails may sit up to ~1.5 cm proud of the roof shell.
        expect(p.y, lessThanOrEqualTo(shape.height + (shape.roofRails ? 0.02 : 0.001)));
        expect(p.x.abs(), lessThanOrEqualTo(shape.length / 2 + 0.05));
      }
    }
  });

  test('windshield and rear window are glass, the roof is paint', () {
    for (final s in CarShape.catalog.values) {
      final m = s.build();
      Set<CarMaterial> along(double from, double to) => {
            for (var t = 0; t < m.triangleCount; t++)
              if (() {
                final c = (m.positions[m.indices[t * 3]] +
                        m.positions[m.indices[t * 3 + 1]] +
                        m.positions[m.indices[t * 3 + 2]]) *
                    (1 / 3);
                final u = c.x / s.length + 0.5;
                return u > from && u < to && c.z.abs() < s.width * 0.24 && c.y > s.height * 0.75;
              }())
                m.materials[t],
          };
      expect(along(s.roofFront, s.windshieldBase), {CarMaterial.glass}, reason: '${s.key} windshield');
      expect(along(s.rearGlassBase, s.roofRear), {CarMaterial.glass}, reason: '${s.key} rear window');
      expect(along(s.roofRear, s.roofFront), {CarMaterial.paint}, reason: '${s.key} roof');
    }
  });

  testWidgets('Car3DView paints every model at several camera angles', (tester) async {
    for (final shape in CarShape.catalog.values) {
      for (final yaw in [0.0, 0.62, 3.14]) {
        await tester.pumpWidget(MaterialApp(
          home: SizedBox(
            width: 400,
            height: 220,
            child: Car3DView(
              shape: shape,
              paintColor: VehiclePaintColor.barcelonaRed,
              camera: CarCamera(yaw: yaw),
              headlightsOn: true,
            ),
          ),
        ));
      }
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets('Showroom previews and applies a new paint finish', (tester) async {
    final vehicle = VehicleProfile.defaults().first;
    VehiclePaintColor? applied;
    await tester.pumpWidget(MaterialApp(
      home: CarShowroomScreen(
        vehicle: vehicle,
        autoRotate: false,
        onPaintChanged: (p) => applied = p,
      ),
    ));
    expect(find.text('2015 Toyota Corolla'), findsOneWidget);
    expect(find.text('WHEELBASE'), findsOneWidget);

    // Orbit drag must not throw.
    await tester.drag(find.byKey(const ValueKey('showroom_car')), const Offset(-120, 20));
    await tester.pump(const Duration(milliseconds: 500));

    await tester.tap(find.byTooltip('Blueprint Blue'));
    await tester.pump();
    await tester.tap(find.text('Apply Blueprint Blue'));
    await tester.pump();
    expect(applied, VehiclePaintColor.blueprintBlue);
  });

  testWidgets('Hold-to-confirm buttons fire only after the ring fills', (tester) async {
    var fired = 0;
    var hints = 0;
    await tester.pumpWidget(MaterialApp(
      home: Center(
        child: HoldActionButton(
          icon: Icons.campaign_outlined,
          label: 'Panic',
          requireHold: true,
          onActivate: () => fired++,
          onHoldHint: () => hints++,
        ),
      ),
    ));

    // A quick tap only shows the hint.
    await tester.tap(find.byType(HoldActionButton));
    await tester.pump(const Duration(milliseconds: 400));
    expect(fired, 0);
    expect(hints, 1);

    // A full hold fires once.
    final gesture = await tester.startGesture(tester.getCenter(find.byIcon(Icons.campaign_outlined)));
    await tester.pump(const Duration(milliseconds: 150)); // press timeout
    await tester.pump(const Duration(milliseconds: 500));
    expect(fired, 0, reason: 'ring not full yet');
    await tester.pump(const Duration(milliseconds: 500));
    expect(fired, 1);
    await gesture.up();
    await tester.pump(const Duration(milliseconds: 1000));
    expect(fired, 1);
  });

  testWidgets('status cards fit their rail at every font size', (t) async {
    for (final scale in [0.85, 1.0, 1.3, 1.5, 2.0]) {
      await t.pumpWidget(MaterialApp(
        home: MediaQuery(
          data: MediaQueryData(textScaler: TextScaler.linear(scale)),
          child: Builder(
            builder: (context) => Center(
              child: SizedBox(
                height: StatusCard.railHeight(context),
                child: const StatusCard(icon: Icons.lock, title: 'Doors', value: '12.5 V', caption: 'Healthy'),
              ),
            ),
          ),
        ),
      ));
      expect(t.takeException(), isNull, reason: 'font scale $scale');
    }
  });

  test('signal bars line up with the walk-up thresholds', () {
    expect(SignalBars.barsFor(null), 0);
    expect(SignalBars.barsFor(-60), 4);
    expect(SignalBars.barsFor(-62), 4);
    expect(SignalBars.barsFor(-75), 2);
    expect(SignalBars.barsFor(-90), 0);
  });
}
