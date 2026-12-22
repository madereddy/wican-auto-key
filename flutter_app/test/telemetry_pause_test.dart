// SPDX-License-Identifier: MPL-2.0
//
// A Lock / Panic tap must never fail because a sensor read holds the link.
import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:wican_auto_key/protocol/wican_ble_http.dart';
import 'package:wican_auto_key/services/telemetry_service.dart';

WicanHttpResponse _ok(Map<String, dynamic> body) => WicanHttpResponse(
      statusCode: 200,
      contentType: 'application/json',
      bodyBytes: Uint8List.fromList(utf8.encode(jsonEncode(body))),
      latency: Duration.zero,
    );

class FakeReader implements TelemetryReader {
  final requests = <String>[];
  Completer<WicanHttpResponse>? pending;
  int aborts = 0;

  @override
  bool get isConnected => true;

  @override
  Future<WicanHttpResponse> get(String path) {
    if (pending != null) throw StateError('Another request is already in flight.');
    requests.add(path);
    final c = pending = Completer<WicanHttpResponse>();
    return c.future.whenComplete(() => pending = null);
  }

  @override
  Future<double?> readBatteryVoltage() async {
    try {
      await get('/api/battery');
    } catch (_) {}
    return null;
  }

  @override
  Future<void> abortRequest() async {
    aborts += 1;
    pending?.completeError(StateError('cancelled'));
  }
}

void main() {
  late FakeReader reader;
  late TelemetryService service;
  const never = Duration(hours: 1);
  const wait = Duration(milliseconds: 60);

  setUp(() {
    reader = FakeReader();
    service = TelemetryService(client: reader);
  });
  tearDown(() => service.dispose());

  test('waits for a read that is nearly done, without aborting it', () async {
    service.startLivePolling(interval: never);
    var paused = false;
    final p = service.pause(wait: const Duration(seconds: 1)).then((was) {
      paused = true;
      return was;
    });
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(paused, isFalse);
    reader.pending!.complete(_ok({'RPM': 800}));
    expect(await p, isTrue);
    expect(reader.aborts, 0);
    expect(service.isPolling, isFalse);
    expect(reader.requests, ['/api/autopid/data'], reason: 'battery and /api/autopid were still to come');
  });

  test('aborts a read that does not finish', () async {
    service.startLivePolling(interval: never);
    expect(await service.pause(wait: wait), isTrue);
    expect(reader.aborts, 1);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(reader.pending, isNull);
    expect(reader.requests, hasLength(1));
  });

  test('a read left over from a closed Drive screen is cleared too', () async {
    service.startLivePolling(interval: never);
    service.stop();
    expect(await service.pause(wait: wait), isFalse, reason: 'it was not polling any more');
    expect(reader.pending, isNull);
  });

  test('idle: returns at once', () async {
    expect(await service.pause(), isFalse);
    expect(reader.aborts, 0);
  });

  test('the simulator is not a live read', () async {
    service.startSimulation(interval: never);
    expect(await service.pause(), isFalse);
    expect(service.isSimulating, isTrue);
    expect(service.isPolling, isTrue);
  });

  test('a result that arrives after stop is not shown', () async {
    final seen = <Object>[];
    service.stream.listen(seen.add);
    service.startLivePolling(interval: never);
    service.stop();
    reader.pending!.complete(_ok({'RPM': 800}));
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(seen, isEmpty);
    expect(service.latest, isNull);
  });

  test('stop and start with an old read pending: never two reads at once', () async {
    final logs = <String>[];
    service = TelemetryService(client: reader, onLog: logs.add);
    service.startLivePolling(interval: never);
    service.stop();
    service.startLivePolling(interval: const Duration(milliseconds: 10));
    await Future<void>.delayed(const Duration(milliseconds: 40));
    expect(reader.requests, hasLength(1));
    reader.pending!.complete(_ok({}));
    await Future<void>.delayed(const Duration(milliseconds: 40));
    expect(reader.requests, ['/api/autopid/data', '/api/autopid/data']);
    expect(logs, isEmpty);
  });

  group('WicanBleHttpClient.abortRequest', () {
    test('fails the request and ignores its late answer', () async {
      final client = WicanBleHttpClient(useNotifications: false);
      final request = client.debugBeginRequest(7);
      final failed = expectLater(request, throwsA(isA<StateError>()));
      await client.abortRequest();
      await failed;
      client.debugFeed(WicanBleFrameCodec.encodeFrame(
        type: WicanFrameType.rsp,
        flags: 1,
        seq: 7,
        payload: Uint8List.fromList(utf8.encode('{"s":200,"len":0}')),
      ));
      final next = client.debugBeginRequest(8);
      client.debugFeed(WicanBleFrameCodec.encodeFrame(
        type: WicanFrameType.rsp,
        flags: 1,
        seq: 8,
        payload: Uint8List.fromList(utf8.encode('{"s":204,"len":0}')),
      ));
      expect((await next).statusCode, 204);
    });

    test('does nothing when idle', () => WicanBleHttpClient(useNotifications: false).abortRequest());
  });
}
