import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';

import '../../models/vehicle_profile.dart';
import '../../protocol/wican_connect_error.dart';
import '../../services/signal_distance.dart';
import '../widgets/sheet_chrome.dart';

Future<void> showBluetoothPairingSheet({
  required BuildContext context,
  required VehicleProfile vehicle,
  required bool busy,
  required bool autoDisconnect,
  required VoidCallback onRescan,
  required ValueChanged<bool> onAutoDisconnectChanged,
  required ValueChanged<bool> onSecurityHardenedChanged,
  required Future<void> Function(BluetoothDevice device, int rssi) onAssignDevice,
  required VoidCallback onUnassignDevice,
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    builder: (ctx) => _BluetoothPairingSheetBody(
      vehicle: vehicle,
      busy: busy,
      autoDisconnect: autoDisconnect,
      onRescan: onRescan,
      onAutoDisconnectChanged: onAutoDisconnectChanged,
      onSecurityHardenedChanged: onSecurityHardenedChanged,
      onAssignDevice: onAssignDevice,
      onUnassignDevice: onUnassignDevice,
    ),
  );
}

class _BluetoothPairingSheetBody extends StatefulWidget {
  final VehicleProfile vehicle;
  final bool busy;
  final bool autoDisconnect;
  final VoidCallback onRescan;
  final ValueChanged<bool> onAutoDisconnectChanged;
  final ValueChanged<bool> onSecurityHardenedChanged;
  final Future<void> Function(BluetoothDevice device, int rssi) onAssignDevice;
  final VoidCallback onUnassignDevice;

  const _BluetoothPairingSheetBody({
    required this.vehicle,
    required this.busy,
    required this.autoDisconnect,
    required this.onRescan,
    required this.onAutoDisconnectChanged,
    required this.onSecurityHardenedChanged,
    required this.onAssignDevice,
    required this.onUnassignDevice,
  });

  @override
  State<_BluetoothPairingSheetBody> createState() => _BluetoothPairingSheetBodyState();
}

class _BluetoothPairingSheetBodyState extends State<_BluetoothPairingSheetBody> {
  late bool _autoDisconnect;
  late bool _securityHardened;

  @override
  void initState() {
    super.initState();
    _autoDisconnect = widget.autoDisconnect;
    _securityHardened = widget.vehicle.securityHardened;
  }

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 14, 20, 24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SheetHeader(
              title: 'WiCAN Adapter',
              subtitle: widget.vehicle.displayName,
              trailing: StreamBuilder<bool>(
                  stream: FlutterBluePlus.isScanning,
                  initialData: FlutterBluePlus.isScanningNow,
                  builder: (ctx, snap) {
                    final scanning = snap.data ?? false;
                    return TextButton(
                      onPressed: scanning ? null : widget.onRescan,
                      child: Text(scanning ? 'Scanning…' : 'Rescan'),
                    );
                  },
                ),
            ),
            const SizedBox(height: 6),
            SwitchListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              title: const Text('Auto-disconnect after command'),
              subtitle: const Text(
                'Releases the 2.4 GHz radio back to WiCAN Wi-Fi immediately',
                style: TextStyle(fontSize: 12, color: Colors.white54),
              ),
              value: _autoDisconnect,
              onChanged: (v) {
                setState(() => _autoDisconnect = v);
                widget.onAutoDisconnectChanged(v);
              },
            ),
            CheckboxListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              title: const Text('Changed factory BLE PIN & AP password'),
              subtitle: const Text(
                'Confirm you replaced default 123456 & @meatpi# on WiCAN PRO',
                style: TextStyle(fontSize: 12, color: Colors.white54),
              ),
              value: _securityHardened,
              onChanged: (v) {
                final val = v ?? false;
                setState(() => _securityHardened = val);
                widget.onSecurityHardenedChanged(val);
              },
            ),
            if (widget.vehicle.bleDeviceId != null)
              Align(
                alignment: Alignment.centerRight,
                child: TextButton(
                  onPressed: () {
                    Navigator.pop(context);
                    widget.onUnassignDevice();
                  },
                  child: const Text(
                    'Unpair Saved Adapter',
                    style: TextStyle(color: Colors.redAccent, fontSize: 12),
                  ),
                ),
              ),
            if (widget.vehicle.bleDeviceId == null)
              const Padding(
                padding: EdgeInsets.only(bottom: 8),
                child: Text(
                  'New phone? $kOpenPairingHint',
                  style: TextStyle(fontSize: 12, color: Colors.white70),
                ),
              ),
            if (Platform.isIOS)
              const Padding(
                padding: EdgeInsets.only(bottom: 8),
                child: Text(
                  'iPhone Note: After WiCAN firmware updates, use iOS Settings → Bluetooth → Forget This Device so iOS refreshes FFF3/FFF4.',
                  style: TextStyle(fontSize: 11, color: Colors.white54),
                ),
              ),
            const Divider(),
            StreamBuilder<List<ScanResult>>(
              stream: FlutterBluePlus.scanResults,
              initialData: const [],
              builder: (ctx, snap) {
                final results = List<ScanResult>.from(snap.data ?? const [])
                  ..sort((a, b) => b.rssi.compareTo(a.rssi));
                if (results.isEmpty) {
                  return const Padding(
                    padding: EdgeInsets.symmetric(vertical: 20),
                    child: Center(
                      child: Text(
                        'Scanning for WiCAN PRO (FFF0)...\nDisconnect from WiCAN Wi-Fi AP so BLE can advertise.',
                        textAlign: TextAlign.center,
                        style: TextStyle(color: Colors.white54, fontSize: 13),
                      ),
                    ),
                  );
                }
                return ConstrainedBox(
                  constraints: const BoxConstraints(maxHeight: 260),
                  child: ListView.builder(
                    shrinkWrap: true,
                    itemCount: results.length,
                    itemBuilder: (ctx, idx) {
                      final r = results[idx];
                      final name = r.advertisementData.advName.isNotEmpty
                          ? r.advertisementData.advName
                          : (r.device.platformName.isNotEmpty
                              ? r.device.platformName
                              : 'WiCAN PRO');
                      return ListTile(
                        contentPadding: EdgeInsets.zero,
                        leading: const Icon(Icons.bluetooth, color: Color(0xFF38BDF8)),
                        title: Text(name),
                        subtitle: Text('${approxDistance(r.rssi)} · ${r.device.remoteId.str}'),
                        trailing: FilledButton(
                          onPressed: widget.busy
                              ? null
                              : () async {
                                  Navigator.pop(context);
                                  await widget.onAssignDevice(r.device, r.rssi);
                                },
                          child: const Text('Assign'),
                        ),
                      );
                    },
                  ),
                );
              },
            ),
          ],
        ),
      ),
    );
  }
}
