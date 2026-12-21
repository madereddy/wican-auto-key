import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';
import 'package:flutter_foreground_task/flutter_foreground_task.dart';

import 'services/proximity_foreground_service.dart';
import 'ui/screens/vehicle_dashboard_screen.dart';
import 'ui/theme/app_theme.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  if (Platform.isIOS) {
    // Required for iOS CoreBluetooth State Preservation & Restoration
    FlutterBluePlus.setOptions(restoreState: true);
  }
  if (Platform.isAndroid) {
    FlutterForegroundTask.initCommunicationPort();
    ProximityServiceController.init();
  }
  runApp(const WicanAutoKeyApp());
}

class WicanAutoKeyApp extends StatelessWidget {
  const WicanAutoKeyApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'WiCAN Auto-Key',
      // Android Recents card colour, matching the app icon's dark canvas.
      color: AppColors.canvas,
      debugShowCheckedModeBanner: false,
      theme: buildAppTheme(),
      home: const VehicleDashboardScreen(),
    );
  }
}
