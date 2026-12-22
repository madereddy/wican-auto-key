// SPDX-License-Identifier: MPL-2.0
//
// [WicanLink] over the real HTTP-over-BLE client.
import 'package:flutter_blue_plus/flutter_blue_plus.dart';

import '../protocol/wican_ble_http.dart';
import 'vehicle_command_runner.dart';

class BleWicanLink implements WicanLink {
  final WicanBleHttpClient client;

  BleWicanLink(this.client);

  @override
  bool get isConnected => client.isConnected;

  @override
  bool isConnectedTo(String? bleDeviceId) =>
      client.isConnected &&
      (bleDeviceId == null ||
          client.connectedDevice?.remoteId.str.toUpperCase() == bleDeviceId.toUpperCase());

  @override
  Future<void> connect(String bleDeviceId) => client.connect(BluetoothDevice.fromId(bleDeviceId));

  @override
  Future<void> disconnect() => client.disconnect();

  @override
  Future<LinkResponse> runScript(String name) async {
    try {
      final res = await client.runBerryScript(name);
      return LinkResponse(res.statusCode, res.bodyText, res.latency);
    } on WicanAnswerLostException catch (e) {
      throw LinkAnswerLost(e);
    }
  }

  @override
  Future<double?> readBatteryVoltage() => client.readBatteryVoltage();

  @override
  Future<LinkResponse> getPage(String path) async {
    final res = await client.get(path);
    return LinkResponse(res.statusCode, res.bodyText, res.latency);
  }
}
