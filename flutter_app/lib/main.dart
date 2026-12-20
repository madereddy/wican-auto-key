import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';
import 'package:flutter_foreground_task/flutter_foreground_task.dart';

import 'services/proximity_foreground_service.dart';
import 'ui/screens/vehicle_dashboard_screen.dart';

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
      debugShowCheckedModeBanner: false,
      theme: ThemeData.dark(useMaterial3: true).copyWith(
        scaffoldBackgroundColor: const Color(0xFF000000),
        colorScheme: const ColorScheme.dark(
          primary: Colors.white,
          secondary: Color(0xFF38BDF8),
          surface: Color(0xFF141518),
        ),
        dividerColor: const Color(0xFF23252A),
      ),
      home: const VehicleDashboardScreen(),
    );
  }
}
