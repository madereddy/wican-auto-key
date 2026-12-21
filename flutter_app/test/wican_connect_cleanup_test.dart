// SPDX-License-Identifier: MPL-2.0
//
// A connect that fails half way must not leave the Bluetooth link open: the
// WiCAN accepts one phone at a time and stops advertising while one holds it.
import 'dart:async';

import 'package:flutter_blue_plus/flutter_blue_plus.dart';
// ignore: depend_on_referenced_packages
import 'package:flutter_blue_plus_platform_interface/flutter_blue_plus_platform_interface.dart' as fbp;
import 'package:flutter_test/flutter_test.dart';
import 'package:wican_auto_key/protocol/wican_ble_http.dart';

/// Connects fine, then service discovery fails the way [discovery] says.
final class FakeBle extends fbp.FlutterBluePlusPlatform {
  final _conn = StreamController<fbp.BmConnectionStateResponse>.broadcast();
  final _disc = StreamController<fbp.BmDiscoverServicesResult>.broadcast();
  bool linkUp = false;
  int disconnects = 0;
  bool discoverySucceeds = false;

  void _state(fbp.DeviceIdentifier id, bool up) {
    linkUp = up;
    _conn.add(fbp.BmConnectionStateResponse(
      remoteId: id,
      connectionState: up ? fbp.BmConnectionStateEnum.connected : fbp.BmConnectionStateEnum.disconnected,
      disconnectReasonCode: null,
      disconnectReasonString: null,
    ));
  }

  @override
  Stream<fbp.BmConnectionStateResponse> get onConnectionStateChanged => _conn.stream;
  @override
  Stream<fbp.BmDiscoverServicesResult> get onDiscoveredServices => _disc.stream;

  @override
  Future<fbp.BmBluetoothAdapterState> getAdapterState(fbp.BmBluetoothAdapterStateRequest request) async =>
      fbp.BmBluetoothAdapterState(adapterState: fbp.BmAdapterStateEnum.on);

  @override
  Future<bool> connect(fbp.BmConnectRequest request) async {
    _state(request.remoteId, true);
    return true;
  }

  @override
  Future<bool> disconnect(fbp.BmDisconnectRequest request) async {
    disconnects++;
    if (!linkUp) return false;
    _state(request.remoteId, false);
    return true;
  }

  @override
  Future<bool> discoverServices(fbp.BmDiscoverServicesRequest request) async {
    _disc.add(fbp.BmDiscoverServicesResult(
      remoteId: request.remoteId,
      services: const [],
      success: discoverySucceeds,
      errorCode: discoverySucceeds ? 0 : 5,
      errorString: discoverySucceeds ? '' : 'GATT_INSUFFICIENT_AUTHENTICATION',
    ));
    return true;
  }
}

void main() {
  final ble = FakeBle();
  setUpAll(() => fbp.FlutterBluePlusPlatform.instance = ble);

  for (final succeeds in [false, true]) {
    test(succeeds ? 'FFF3/FFF4 missing: link released' : 'discovery refused: link released', () async {
      ble
        ..disconnects = 0
        ..discoverySucceeds = succeeds;
      final client = WicanBleHttpClient();
      await expectLater(client.connect(BluetoothDevice.fromId('AA:BB:CC:DD:EE:FF')), throwsA(anything));
      expect(ble.linkUp, isFalse, reason: 'the WiCAN would stay invisible to every phone');
      expect(ble.disconnects, 1);
      expect(client.isConnected, isFalse);
    });
  }
}
