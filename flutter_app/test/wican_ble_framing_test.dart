import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:wican_auto_key/protocol/wican_ble_http.dart';

void main() {
  group('WicanBleFrameCodec (Protocol v2)', () {
    test('Encodes 8-byte little-endian header with magic 0x57 and version 0x02', () {
      final payload = Uint8List.fromList(utf8.encode('{"m":"GET","p":"/api/info"}'));
      final encoded = WicanBleFrameCodec.encodeFrame(
        type: WicanFrameType.req,
        flags: 0x01,
        seq: 0x0102,
        payload: payload,
      );

      expect(encoded[0], 0x57); // 'W'
      expect(encoded[1], 0x02); // version 2
      expect(encoded[2], WicanFrameType.req);
      expect(encoded[3], 0x01);
      expect(encoded[4], 0x02); // seq LSB
      expect(encoded[5], 0x01); // seq MSB
      expect(encoded[6], payload.length & 0xFF);
      expect(encoded[7], (payload.length >> 8) & 0xFF);
    });

    test('Encodes iOS-required CREDIT payload as uint32 little-endian', () {
      final credit = WicanBleFrameCodec.encodeCreditPayload(0x00001000); // 4096 bytes
      expect(credit.length, 4);
      expect(credit, Uint8List.fromList([0x00, 0x10, 0x00, 0x00]));
    });

    test('Resyncs cleanly past leading garbage bytes before magic 0x57 0x02', () {
      final codec = WicanBleFrameCodec();
      final valid = WicanBleFrameCodec.encodeFrame(
        type: WicanFrameType.rsp,
        flags: 0x00,
        seq: 12,
        payload: Uint8List.fromList(utf8.encode('{"s":200}')),
      );
      final noisy = Uint8List.fromList([0xFF, 0x00, 0x57, 0x99, ...valid]);
      final frames = codec.addChunk(noisy);

      expect(frames.length, 1);
      expect(frames.first.seq, 12);
      expect(frames.first.type, WicanFrameType.rsp);
      expect(utf8.decode(frames.first.payload), '{"s":200}');
    });

    test('Reassembles frames split across arbitrary BLE MTU chunks', () {
      final codec = WicanBleFrameCodec();
      final body = Uint8List.fromList(utf8.encode('{"status":"ok","vbatt":12.6}'));
      final f1 = WicanBleFrameCodec.encodeFrame(
        type: WicanFrameType.rsp,
        flags: 0x00,
        seq: 7,
        payload: Uint8List.fromList(utf8.encode('{"s":200}')),
      );
      final f2 = WicanBleFrameCodec.encodeFrame(
        type: WicanFrameType.rspBody,
        flags: 0x31, // counter=3, LAST=1
        seq: 7,
        payload: body,
      );

      final combined = Uint8List.fromList([...f1, ...f2]);
      final out = <WicanBleFrame>[];
      for (var i = 0; i < combined.length; i += 5) {
        final end = (i + 5 < combined.length) ? i + 5 : combined.length;
        out.addAll(codec.addChunk(combined.sublist(i, end)));
      }

      expect(out.length, 2);
      expect(out[0].type, WicanFrameType.rsp);
      expect(out[0].seq, 7);
      expect(out[1].type, WicanFrameType.rspBody);
      expect(out[1].counter, 3);
      expect(out[1].isLast, isTrue);
      expect(utf8.decode(out[1].payload), '{"status":"ok","vbatt":12.6}');
    });

    test('Extracts battery voltage across common WiCAN status JSON keys', () {
      // WiCAN PRO v6 GET /api/battery format (docs.meatpi.com)
      expect(WicanBleHttpClient.extractVoltageFromJson({'voltage': 13.5}), 13.5);
      expect(WicanBleHttpClient.extractVoltageFromJson({'voltage': null}), isNull);
      expect(WicanBleHttpClient.extractVoltageFromJson({'batt_voltage': 12.6}), 12.6);
      expect(WicanBleHttpClient.extractVoltageFromJson({'vbatt': '13.8V'}), 13.8);
      expect(WicanBleHttpClient.extractVoltageFromJson({'vbat': '12.4 V'}), 12.4);
      expect(WicanBleHttpClient.extractVoltageFromJson({'other': 1}), isNull);
    });
  });

  group('Hardening against a bad or hostile peer', () {
    Uint8List frame(int type, int flags, int seq, String payload) => WicanBleFrameCodec.encodeFrame(
          type: type,
          flags: flags,
          seq: seq,
          payload: Uint8List.fromList(utf8.encode(payload)),
        );

    test('A len over the 4096-byte spec maximum is a false sync, not a stall', () {
      final codec = WicanBleFrameCodec();
      // "W 0x02" + len 0xFFFF would otherwise make the decoder wait for 64 KB.
      final bogus = [0x57, 0x02, 0x04, 0x00, 0x01, 0x00, 0xFF, 0xFF];
      final frames = codec.addChunk([...bogus, ...frame(WicanFrameType.rspBody, 0x01, 1, '{"ok":true}')]);
      expect(frames.length, 1);
      expect(frames.single.type, WicanFrameType.rspBody);
      expect(utf8.decode(frames.single.payload), '{"ok":true}');
    });

    test('A long garbage run is skipped in one pass and the frame still decodes', () {
      final codec = WicanBleFrameCodec();
      final garbage = List<int>.generate(20000, (i) => i.isEven ? 0x57 : 0x00);
      final frames = codec.addChunk([...garbage, ...frame(WicanFrameType.rsp, 0, 3, '{"s":200}')]);
      expect(frames.length, 1);
      expect(frames.single.seq, 3);
    });

    WicanBleHttpClient client() => WicanBleHttpClient(useNotifications: false, maxResponseBytes: 64);

    test('A normal answer still completes', () async {
      final c = client();
      final f = c.debugBeginRequest(5);
      c.debugFeed(frame(WicanFrameType.rsp, 0, 5, '{"s":200,"ct":"application/json","len":11}'));
      c.debugFeed(frame(WicanFrameType.rspBody, 0x00, 5, '{"ok":true}'));
      c.debugFeed(frame(WicanFrameType.rspBody, 0x11, 5, ''));
      final res = await f;
      expect(res.statusCode, 200);
      expect(res.bodyText, '{"ok":true}');
    });

    test('A body before the head fails instead of reading as an answer', () async {
      final c = client();
      final f = c.debugBeginRequest(5);
      c.debugFeed(frame(WicanFrameType.rspBody, 0x01, 5, '{"ok":true,"output":"done"}'));
      await expectLater(f, throwsA(isA<FormatException>()));
    });

    test('A second head cannot swap the status of the exchange', () async {
      final c = client();
      final f = c.debugBeginRequest(5);
      c.debugFeed(frame(WicanFrameType.rsp, 0, 5, '{"s":500}'));
      c.debugFeed(frame(WicanFrameType.rsp, 0, 5, '{"s":200}'));
      await expectLater(f, throwsA(isA<FormatException>()));
    });

    test('LAST with fewer bytes than the head announced is a truncated answer', () async {
      final c = client();
      final f = c.debugBeginRequest(5);
      c.debugFeed(frame(WicanFrameType.rsp, 0, 5, '{"s":200,"len":40}'));
      c.debugFeed(frame(WicanFrameType.rspBody, 0x01, 5, '{"ok":true}'));
      await expectLater(f, throwsA(isA<StateError>()));
    });

    test('Streaming answers (len -1) and tunnel errors (no len) still complete', () async {
      final c = client();
      var f = c.debugBeginRequest(5);
      c.debugFeed(frame(WicanFrameType.rsp, 0, 5, '{"s":200,"len":-1}'));
      c.debugFeed(frame(WicanFrameType.rspBody, 0x01, 5, 'abc'));
      expect((await f).bodyText, 'abc');

      f = c.debugBeginRequest(6);
      c.debugFeed(frame(WicanFrameType.rsp, 0, 6, '{"s":429,"err":"busy"}'));
      c.debugFeed(frame(WicanFrameType.rspBody, 0x01, 6, ''));
      expect((await f).statusCode, 429);
    });

    test('A body over the size cap fails instead of growing without limit', () async {
      final c = client();
      final f = c.debugBeginRequest(5);
      c.debugFeed(frame(WicanFrameType.rsp, 0, 5, '{"s":200,"len":-1}'));
      c.debugFeed(frame(WicanFrameType.rspBody, 0x00, 5, 'x' * 60));
      c.debugFeed(frame(WicanFrameType.rspBody, 0x11, 5, 'x' * 10));
      await expectLater(f, throwsA(isA<StateError>()));
    });

    test('Frames of another seq are ignored', () async {
      final c = client();
      final f = c.debugBeginRequest(5);
      c.debugFeed(frame(WicanFrameType.rsp, 0, 4, '{"s":200}'));
      c.debugFeed(frame(WicanFrameType.rspBody, 0x01, 4, 'stale'));
      c.debugFeed(frame(WicanFrameType.rsp, 0, 5, '{"s":404}'));
      c.debugFeed(frame(WicanFrameType.rspBody, 0x01, 5, ''));
      expect((await f).statusCode, 404);
    });
  });
}
