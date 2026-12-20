import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wican_auto_key/models/vehicle_profile.dart';
import 'package:wican_auto_key/ui/widgets/vehicle_silhouette.dart';

void main() {
  testWidgets('VehicleHeroStage renders Sedan, SUV, and Truck silhouettes without error',
      (tester) async {
    for (final style in VehicleBodyStyle.values) {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: VehicleHeroStage(
              bodyStyle: style,
              connected: true,
              proximityArmed: true,
              flashLights: true,
            ),
          ),
        ),
      );
      expect(find.byType(VehicleHeroStage), findsOneWidget);
      expect(find.byType(CustomPaint), findsWidgets);
    }
  });
}
