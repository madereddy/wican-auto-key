// SPDX-License-Identifier: MPL-2.0
//
// [WicanLink] over the real HTTP-over-BLE client.
import 'dart:typed_data';

import 'package:flutter_blue_plus/flutter_blue_plus.dart';

import '../protocol/wican_ble_http.dart';
import 'vehicle_command_runner.dart';
import 'walk_up_guard.dart';

class BleWicanLink implements WicanLink, WicanFileLink {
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

  @override
  Future<LinkResponse> post(String path, {required String contentType, List<int> body = const []}) async {
    final res = await client.request(
        method: 'POST', path: path, contentType: contentType, body: Uint8List.fromList(body));
    return LinkResponse(res.statusCode, res.bodyText, res.latency);
  }
}

/// The background guard's link: also measures the signal of the car it really
/// connected to.
class BleGuardLink extends BleWicanLink implements GuardLink {
  BleGuardLink(super.client);

  @override
  Future<int?> readRssi() async => client.connectedDevice?.readRssi(timeout: 3);

  @override
  Future<LinkResponse> runScript(String name) async {
    try {
      return await super.runScript(name);
    } on LinkAnswerLost catch (e) {
      final cause = e.cause;
      throw LinkAnswerLost(cause is WicanAnswerLostException ? cause.cause : cause);
    }
  }
}
