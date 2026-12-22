import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wican_auto_key/models/vehicle_profile.dart';
import 'package:wican_auto_key/ui/widgets/car3d/car_model.dart';
import 'package:wican_auto_key/ui/widgets/car3d/car_openings.dart';
import 'package:wican_auto_key/ui/widgets/car3d/car_renderer.dart';
import 'package:wican_auto_key/ui/widgets/car3d/car_showroom.dart';
import 'package:wican_auto_key/ui/widgets/home_controls.dart';
import 'package:wican_auto_key/ui/widgets/vehicle_silhouette.dart';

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

  test('doors, hood and trunk swing outward on every shape', () {
    ({double x0, double z}) box(CarMesh m) {
      double hi(double Function(Vec3) f) => m.positions.map(f).reduce((a, b) => a > b ? a : b);
      return (
        x0: -hi((p) => -p.x),
        z: hi((p) => p.z.abs()),
      );
    }

    double hoodTop(CarMesh m, CarShape s) => m.positions
        .where((p) => p.x > s.length * (s.windshieldBase - 0.5) + 0.3)
        .map((p) => p.y)
        .reduce((a, b) => a > b ? a : b);

    for (final s in CarShape.catalog.values) {
      final shut = s.build();
      final b = box(shut);
      expect(identical(s.build(const CarOpenings()), shut), isTrue);

      final doors = s.build(const CarOpenings(doors: 1));
      expect(box(doors).z, greaterThan(b.z + 0.4), reason: '${s.key} doors');
      // Both sides open, not just one.
      expect(doors.positions.map((p) => p.z).reduce((a, b) => a < b ? a : b), lessThan(-b.z - 0.4));

      final hood = s.build(const CarOpenings(hood: 1));
      expect(hoodTop(hood, s), greaterThan(hoodTop(shut, s) + 0.3), reason: '${s.key} hood');
      expect(box(hood).z, closeTo(b.z, 0.01));

      final open = s.build(const CarOpenings(trunk: 1));
      final trunk = box(open);
      double tailTop(CarMesh m) => m.positions
          .where((p) => p.x < -s.length * 0.38)
          .map((p) => p.y)
          .reduce((a, b) => a > b ? a : b);
      if (s.style == VehicleBodyStyle.sedan) {
        expect(tailTop(open), greaterThan(tailTop(shut) + 0.2), reason: '${s.key} trunk goes up');
      } else {
        expect(trunk.x0, lessThan(b.x0 - 0.3), reason: '${s.key} gate swings out behind');
      }

      for (final o in const [CarOpenings(doors: 0.5), CarOpenings(doors: 1, hood: 1, trunk: 1)]) {
        final m = s.build(o);
        expect(m.indices.length, m.triangleCount * 3);
        expect(m.depthBias.length, m.triangleCount);
        expect(m.normals.length, m.positions.length);
        expect(m.indices.every((i) => i >= 0 && i < m.positions.length), isTrue);
        expect(m.positions.every((p) => p.x.isFinite && p.y.isFinite && p.z.isFinite), isTrue);
        expect(m.positions.every((p) => p.y > -0.001), isTrue, reason: '${s.key} through the floor');
      }
    }
  });

  CarRenderPainter painterOf(WidgetTester t) => t
      .widgetList<CustomPaint>(find.byType(CustomPaint))
      .map((w) => w.painter)
      .whereType<CarRenderPainter>()
      .single;

  testWidgets('Showroom turns by itself and opens doors, hood and trunk', (t) async {
    await t.pumpWidget(MaterialApp(home: CarShowroomScreen(vehicle: VehicleProfile.defaults().first)));
    final yaw = painterOf(t).camera.yaw;
    for (var i = 0; i < 10; i++) {
      await t.pump(const Duration(milliseconds: 100));
    }
    expect(painterOf(t).camera.yaw, greaterThan(yaw + 0.1), reason: 'turntable');

    for (final id in ['doors', 'hood', 'trunk']) {
      await t.tap(find.byKey(ValueKey('open_$id')));
      await t.pump();
      await t.pump(const Duration(milliseconds: 300));
      expect(painterOf(t).openings.isClosed, isFalse);
      await t.pump(const Duration(milliseconds: 800));
    }
    expect(painterOf(t).openings, const CarOpenings(doors: 1, hood: 1, trunk: 1));
    await t.tap(find.byKey(const ValueKey('open_doors')));
    await t.pump();
    await t.pump(const Duration(milliseconds: 800));
    expect(painterOf(t).openings, const CarOpenings(hood: 1, trunk: 1));
  });

  testWidgets('Dragging the home car turns it; the edges still swipe to the next car', (t) async {
    final pages = PageController();
    addTearDown(pages.dispose);
    await t.pumpWidget(MaterialApp(
      home: PageView(
        controller: pages,
        children: [
          for (final style in [VehicleBodyStyle.sedan, VehicleBodyStyle.suv])
            VehicleHeroStage(
              bodyStyle: style,
              connected: false,
              proximityArmed: false,
              flashLights: false,
              dragZone: 0.64,
            ),
        ],
      ),
    ));
    final yaw = painterOf(t).camera.yaw;
    await t.drag(find.byKey(const ValueKey('hero_drag_zone')), const Offset(-150, 0));
    await t.pumpAndSettle();
    expect(painterOf(t).camera.yaw, greaterThan(yaw + 1));
    expect(pages.page, 0);

    await t.dragFrom(const Offset(780, 100), const Offset(-600, 0));
    await t.pumpAndSettle();
    expect(pages.page, 1);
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
