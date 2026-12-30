import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_blue_plus/flutter_blue_plus.dart';

import 'wican_connect_error.dart';

/// WiCAN PRO v6 BLE GATT UUIDs (Bluetooth Base UUID 0000xxxx-0000-1000-8000-00805F9B34FB)
class WicanBleUuids {
  static final Guid service = Guid('0000fff0-0000-1000-8000-00805f9b34fb');
  static final Guid httpOut = Guid('0000fff3-0000-1000-8000-00805f9b34fb'); // notify / indicate
  static final Guid httpIn = Guid('0000fff4-0000-1000-8000-00805f9b34fb'); // write
}

/// WiCAN PRO HTTP-over-BLE Protocol v2 frame types
class WicanFrameType {
  static const int req = 1; // app -> device (JSON head)
  static const int reqBody = 2; // app -> device
  static const int rsp = 3; // device -> app (JSON head)
  static const int rspBody = 4; // device -> app
  static const int abort = 5; // app -> device
  static const int credit = 6; // bidirectional (uint32 LE cumulative bytes)
}

class WicanBleFrame {
  final int type;
  final int flags;
  final int seq;
  final Uint8List payload;

  const WicanBleFrame({
    required this.type,
    required this.flags,
    required this.seq,
    required this.payload,
  });

  bool get isLast => (flags & 0x01) != 0;
  int get counter => (flags >> 4) & 0x0F;
}

/// Pure-Dart binary codec for WiCAN PRO v6 HTTP-over-BLE (Protocol v2).
/// Kept independent of flutter_blue_plus so framing logic is unit-testable.
class WicanBleFrameCodec {
  static const int magic = 0x57; // 'W'
  static const int version = 0x02;
  static const int headerLen = 8;
  static const int maxFramePayload = 4096;

  static Uint8List encodeFrame({
    required int type,
    required int flags,
    required int seq,
    required Uint8List payload,
  }) {
    final frame = Uint8List(headerLen + payload.length);
    final bd = ByteData.sublistView(frame);
    bd.setUint8(0, magic);
    bd.setUint8(1, version);
    bd.setUint8(2, type);
    bd.setUint8(3, flags);
    bd.setUint16(4, seq, Endian.little);
    bd.setUint16(6, payload.length, Endian.little);
    if (payload.isNotEmpty) {
      frame.setRange(headerLen, headerLen + payload.length, payload);
    }
    return frame;
  }

  static Uint8List encodeCreditPayload(int totalAcceptedBytes) {
    final payload = Uint8List(4);
    ByteData.sublistView(payload).setUint32(0, totalAcceptedBytes, Endian.little);
    return payload;
  }

  /// Stateful stream reassembler (a single BLE PDU may split or coalesce frames).
  final List<int> _buffer = [];

  void reset() => _buffer.clear();

  List<WicanBleFrame> addChunk(List<int> chunk) {
    if (chunk.isEmpty) return const [];
    _buffer.addAll(chunk);
    final decoded = <WicanBleFrame>[];

    while (_buffer.length >= headerLen) {
      if (_buffer[0] != magic || _buffer[1] != version) {
        _skipToNextMagic();
        continue;
      }

      final headerBytes = Uint8List.fromList(_buffer.sublist(0, headerLen));
      final bd = ByteData.sublistView(headerBytes);
      final type = bd.getUint8(2);
      final flags = bd.getUint8(3);
      final seq = bd.getUint16(4, Endian.little);
      final len = bd.getUint16(6, Endian.little);

      // The spec caps a frame payload at 4096 bytes. A bigger len is a false
      // sync on a stray "W 0x02" (or a hostile peer): waiting for up to 64 KB
      // would stall every later frame until the request times out. Resync.
      if (len > maxFramePayload) {
        _buffer.removeAt(0);
        _skipToNextMagic();
        continue;
      }

      if (_buffer.length < headerLen + len) {
        break; // wait for next BLE PDU
      }

      final payload = Uint8List.fromList(
        _buffer.sublist(headerLen, headerLen + len),
      );
      _buffer.removeRange(0, headerLen + len);
      decoded.add(WicanBleFrame(type: type, flags: flags, seq: seq, payload: payload));
    }

    return decoded;
  }

  /// Drops bytes up to the next possible frame start (spec: "skips forward
  /// byte by byte to the next 0x57"), in one removal instead of one per byte.
  void _skipToNextMagic() {
    final next = _buffer.indexOf(magic, 1);
    _buffer.removeRange(0, next < 0 ? _buffer.length : next);
  }
}

/// The whole request reached the WiCAN, but no complete answer came back
/// (timeout, link loss, or a broken answer). The WiCAN may have acted on it:
/// for an unlock, the car may now be OPEN. Never treat this like "not sent".
class WicanAnswerLostException implements Exception {
  final String request;
  final Object cause;

  const WicanAnswerLostException(this.request, this.cause);

  @override
  String toString() => 'No answer from the WiCAN to $request after it was sent ($cause)';
}

class WicanHttpResponse {
  final int statusCode;
  final String contentType;
  final Uint8List bodyBytes;
  final Duration latency;

  const WicanHttpResponse({
    required this.statusCode,
    required this.contentType,
    required this.bodyBytes,
    required this.latency,
  });

  bool get isOk => statusCode >= 200 && statusCode < 300;
  String get bodyText => utf8.decode(bodyBytes, allowMalformed: true);
  dynamic get jsonBody => jsonDecode(bodyText);
}

/// What live telemetry needs from the client.
abstract class TelemetryReader {
  bool get isConnected;
  Future<WicanHttpResponse> get(String path);
  Future<double?> readBatteryVoltage();

  /// Gives up on the current request, so that the next one can start. Returns
  /// at once when there is none.
  Future<void> abortRequest();
}

class _RequestCancelled extends StateError {
  _RequestCancelled() : super('Request cancelled for a more important one');
}

class WicanBleHttpClient implements TelemetryReader {
  final void Function(String message)? onLog;
  final bool useNotifications;
  final WicanBleFrameCodec _codec = WicanBleFrameCodec();

  BluetoothDevice? _device;
  BluetoothCharacteristic? _httpOutChar;
  BluetoothCharacteristic? _httpInChar;
  StreamSubscription<List<int>>? _rxSub;
  StreamSubscription<BluetoothConnectionState>? _connSub;

  int _nextSeq = 1;
  bool _inFlight = false;

  /// Completes when the current [request] has let go of the link.
  Completer<void>? _requestDone;

  /// Largest response body this client accepts. The app only reads small
  /// JSON answers (a script run is at most 4 KB); a peer that streams more is
  /// cut off instead of growing the buffer without limit.
  final int maxResponseBytes;

  int? _activeSeq;
  int? _rspStatus;
  int _rspAdvertisedLen = -1;
  String _rspContentType = '';
  int _expectedBodyCounter = 0;
  int _creditedBytes = 0;
  final BytesBuilder _rspBodyBuilder = BytesBuilder(copy: false);
  Completer<WicanHttpResponse>? _pendingCompleter;
  Stopwatch? _pendingStopwatch;

  WicanBleHttpClient({
    this.onLog,
    bool? useNotifications,
    this.maxResponseBytes = 1024 * 1024,
  }) : useNotifications = useNotifications ?? Platform.isIOS;

  /// Test seam: start a request's bookkeeping without a BLE link, so the
  /// response state machine ([debugFeed]) can be unit-tested.
  Future<WicanHttpResponse> debugBeginRequest(int seq) {
    _resetResponseState(seq);
    return _pendingCompleter!.future;
  }

  /// Test seam: feed raw FFF3 bytes as if they had been notified.
  void debugFeed(List<int> chunk) => _onRawChunk(chunk);

  @override
  bool get isConnected =>
      _device != null && _httpOutChar != null && _httpInChar != null;
  BluetoothDevice? get connectedDevice => _device;

  void _log(String msg) => onLog?.call(msg);

  /// Opens the link, or throws with NO link left behind: a half-open one
  /// (e.g. pairing refused) would keep the WiCAN invisible to every phone and
  /// off Wi-Fi, while [isConnected] says false and nobody releases it.
  ///
  /// A link that drops while it is being set up is opened once more: nothing
  /// has been sent yet, so no command can run twice. Not when the
  /// WiCAN refused, after a slow failure (car out of range) or a [disconnect] meanwhile.
  Future<void> connect(BluetoothDevice device) async {
    final attempt = ++_connectAttempt;
    await _close();
    final watch = Stopwatch()..start();
    try {
      await _openOrClose(device);
    } catch (e) {
      final retry = _droppedInSetup && e is! WicanPairingException && watch.elapsed < _retryWithin;
      if (!retry || attempt != _connectAttempt) rethrow;
      _log('Connection dropped during setup ($e). Trying once more...');
      await Future<void>.delayed(const Duration(milliseconds: 400));
      if (attempt != _connectAttempt) rethrow;
      await _openOrClose(device);
    }
  }

  static const Duration _retryWithin = Duration(seconds: 8);

  /// Goes up with every [connect] and [disconnect]: an older connect must not
  /// reopen the link.
  int _connectAttempt = 0;
  bool _droppedInSetup = false;

  Future<void> _openOrClose(BluetoothDevice device) async {
    try {
      await _open(device);
    } catch (_) {
      // Read before closing: a WiCAN that refused is still connected here.
      _droppedInSetup = device.isDisconnected;
      _device = device; // cleared by a link loss or never set: drop it anyway
      await _close();
      rethrow;
    }
  }

  Future<void> _open(BluetoothDevice device) async {
    _device = device;
    _codec.reset();

    final label =
        device.platformName.isNotEmpty ? device.platformName : device.remoteId.str;
    _log('Connecting to $label...');

    // Android accepts explicit MTU=517; iOS CoreBluetooth negotiates MTU automatically.
    await device.connect(
      autoConnect: false,
      mtu: Platform.isAndroid ? 517 : null,
      timeout: const Duration(seconds: 15),
    );

    // Android requires explicit createBond(); iOS prompts for passkey automatically
    // on first encrypted GATT access (FFF3/FFF4).
    var newlyBonded = false;
    if (Platform.isAndroid) {
      final bondState = await device.bondState.first;
      if (bondState != BluetoothBondState.bonded) {
        _log('Not bonded — calling createBond()...');
        try {
          await device.createBond();
          await device.bondState
              .firstWhere((s) => s == BluetoothBondState.bonded)
              .timeout(const Duration(seconds: 30));
        } catch (e) {
          throw WicanPairingException(e);
        }
        newlyBonded = true;
        _log('Bonded successfully.');
      }
    }

    var found = await _discoverHttpChars(device);

    // Android GATT cache refresh right after initial bond
    if (!found && Platform.isAndroid && newlyBonded) {
      _log('Refreshing GATT services after initial bond...');
      await device.disconnect();
      await Future.delayed(const Duration(milliseconds: 600));
      await device.connect(
        autoConnect: false,
        mtu: 517,
        timeout: const Duration(seconds: 15),
      );
      found = await _discoverHttpChars(device);
    }

    if (!found) {
      throw StateError(
        'HTTP-over-BLE characteristics (FFF3/FFF4) not found. '
        'Verify WiCAN PRO is running v6 firmware with BLE enabled.',
      );
    }

    // Watch for link loss only once the final link is up. Subscribing earlier
    // meant the deliberate disconnect during the post-bond GATT refresh ran
    // _cleanupRefs() (nulling _device), so the first command after pairing
    // failed with "Not connected".
    _device = device;
    _connSub = device.connectionState.listen((state) {
      if (state == BluetoothConnectionState.disconnected) {
        _log('BLE link disconnected.');
        _failPending(StateError('BLE link disconnected'));
        _cleanupRefs();
      }
    });

    _rxSub = _httpOutChar!.onValueReceived.listen(_onRawChunk);
    await _httpOutChar!.setNotifyValue(
      true,
      forceIndications: Platform.isAndroid && !useNotifications,
    );

    _log('Ready (MTU=${device.mtuNow}, mode=${useNotifications ? "notify+credit" : "indications"}).');
  }

  Future<bool> _discoverHttpChars(BluetoothDevice device) async {
    final services = await device.discoverServices();
    for (final svc in services) {
      if (svc.uuid == WicanBleUuids.service) {
        for (final c in svc.characteristics) {
          if (c.uuid == WicanBleUuids.httpOut) _httpOutChar = c;
          if (c.uuid == WicanBleUuids.httpIn) _httpInChar = c;
        }
      }
    }
    return _httpOutChar != null && _httpInChar != null;
  }

  /// Lets go of the current request within about [wait]: cancels it, or drops
  /// a link so stalled that not even that gets through.
  Future<void> freeLink({Duration wait = const Duration(seconds: 1)}) async {
    try {
      await abortRequest().timeout(wait);
    } on TimeoutException {
      _log('The link is stalled: dropping it.');
      await disconnect(queue: false).timeout(wait, onTimeout: () {});
    }
  }

  /// [queue] false: do not wait for a Bluetooth operation still under way.
  Future<void> disconnect({bool queue = true}) {
    _connectAttempt++;
    return _close(queue: queue);
  }

  Future<void> _close({bool queue = true}) async {
    _failPending(StateError('Disconnected by client'));
    await _rxSub?.cancel();
    await _connSub?.cancel();
    final dev = _device;
    _cleanupRefs();
    if (dev != null) {
      try {
        await dev.disconnect(queue: queue);
      } catch (_) {}
    }
  }

  void _cleanupRefs() {
    // The plugin's streams outlive the link: a listener left behind after a
    // link loss would hand the next connection every frame twice.
    unawaited(_rxSub?.cancel());
    unawaited(_connSub?.cancel());
    _rxSub = null;
    _connSub = null;
    _httpOutChar = null;
    _httpInChar = null;
    _device = null;
    _codec.reset();
    _inFlight = false;
  }

  Future<WicanHttpResponse> request({
    required String method,
    required String path,
    String contentType = '',
    Uint8List? body,
    Duration timeout = const Duration(seconds: 15),
  }) async {
    if (!isConnected) {
      throw StateError('Not connected to WiCAN PRO.');
    }
    if (!path.startsWith('/api/')) {
      throw ArgumentError('WiCAN HTTP-over-BLE paths must start with /api/');
    }
    if (_inFlight) {
      throw StateError('Another HTTP-over-BLE request is already in flight.');
    }

    _inFlight = true;
    final done = _requestDone = Completer<void>();
    final seq = _nextSeq;
    _nextSeq = (_nextSeq % 65535) + 1;

    _resetResponseState(seq);
    final answer = _pendingCompleter!.future;

    // True once the last frame of the request was written: from then on the
    // WiCAN may have acted, whatever happens to the answer.
    var sent = false;
    try {
      final bodyBytes = body ?? Uint8List(0);
      final reqHead = jsonEncode({
        'm': method.toUpperCase(),
        'p': path,
        if (contentType.isNotEmpty) 'ct': contentType,
        if (bodyBytes.isNotEmpty) 'len': bodyBytes.length,
      });

      _log('TX [seq=$seq] $method $path (${bodyBytes.length}B)');
      await _writeFrame(
        type: WicanFrameType.req,
        flags: 0,
        seq: seq,
        payload: Uint8List.fromList(utf8.encode(reqHead)),
      );

      if (bodyBytes.isNotEmpty) {
        var offset = 0;
        var counter = 0;
        while (offset < bodyBytes.length) {
          final end = min(offset + WicanBleFrameCodec.maxFramePayload, bodyBytes.length);
          final isLast = end == bodyBytes.length;
          final flags = ((counter & 0x0F) << 4) | (isLast ? 0x01 : 0x00);
          await _writeFrame(
            type: WicanFrameType.reqBody,
            flags: flags,
            seq: seq,
            payload: Uint8List.sublistView(bodyBytes, offset, end),
          );
          offset = end;
          counter = (counter + 1) & 0x0F;
        }
      }

      sent = true;
      return await answer.timeout(
        timeout,
        onTimeout: () async {
          await _sendAbort(seq);
          throw TimeoutException('WiCAN BLE request timed out: $method $path');
        },
      );
    } catch (e) {
      // Still holding the link: no other request can mix with this frame.
      if (e is _RequestCancelled && identical(_requestDone, done)) await _sendAbort(seq);
      if (sent && e is! WicanAnswerLostException) throw WicanAnswerLostException('$method $path', e);
      rethrow;
    } finally {
      done.complete();
      // After a disconnect a new request may already own this state.
      if (identical(_requestDone, done)) {
        _requestDone = null;
        _inFlight = false;
        _activeSeq = null;
        _pendingCompleter = null;
        _pendingStopwatch = null;
      }
    }
  }

  void _resetResponseState(int seq) {
    _activeSeq = seq;
    _rspStatus = null;
    _rspContentType = '';
    _rspAdvertisedLen = -1;
    _expectedBodyCounter = 0;
    _creditedBytes = 0;
    _rspBodyBuilder.clear();
    // It can fail while the request is still being written, before anyone
    // waits for it.
    _pendingCompleter = Completer<WicanHttpResponse>()..future.ignore();
    _pendingStopwatch = Stopwatch()..start();
  }

  @override
  Future<void> abortRequest() async {
    if (_pendingCompleter == null) return;
    _failPending(_RequestCancelled());
    _activeSeq = null; // a late answer belongs to nobody
    await _requestDone?.future;
  }

  @override
  Future<WicanHttpResponse> get(String path) => request(method: 'GET', path: path);

  Future<WicanHttpResponse> postJson(String path, Map<String, dynamic> payload) =>
      request(
        method: 'POST',
        path: path,
        contentType: 'application/json',
        body: Uint8List.fromList(utf8.encode(jsonEncode(payload))),
      );

  /// Runs a stored Berry script (`POST /api/scripts/run {"name": ...}`).
  ///
  /// Synchronous on WiCAN PRO v6: the response arrives when the script ends
  /// (its output, up to 4 KB). Only one script runs at a time; a second run
  /// is answered 409 (busy or scripting disabled).
  Future<WicanHttpResponse> runBerryScript(String scriptName) =>
      postJson('/api/scripts/run', {'name': scriptName});

  /// Reads the averaged 12V battery voltage from `GET /api/battery`
  /// (`{"voltage": 13.5}`; `null` before the first sample). Returns null on
  /// any error. Note: `/api/status` carries NO battery voltage.
  @override
  Future<double?> readBatteryVoltage() async {
    try {
      final res = await get('/api/battery');
      if (!res.isOk) return null;
      return extractVoltageFromJson(jsonDecode(res.bodyText));
    } catch (_) {
      return null;
    }
  }

  static double? extractVoltageFromJson(dynamic json) {
    if (json is! Map) return null;
    for (final key in const ['voltage', 'batt_voltage', 'vbatt', 'battery_voltage', 'vbat']) {
      final val = json[key];
      if (val is num) return val.toDouble();
      if (val is String) {
        final cleaned = val.replaceAll(RegExp(r'[^0-9.]'), '');
        final parsed = double.tryParse(cleaned);
        if (parsed != null) return parsed;
      }
    }
    return null;
  }

  Future<void> _writeFrame({
    required int type,
    required int flags,
    required int seq,
    required Uint8List payload,
  }) async {
    final frame = WicanBleFrameCodec.encodeFrame(
      type: type,
      flags: flags,
      seq: seq,
      payload: payload,
    );
    final mtu = _device?.mtuNow ?? 23;
    final maxChunk = max(20, min(490, mtu - 3));

    for (var offset = 0; offset < frame.length; offset += maxChunk) {
      final end = min(offset + maxChunk, frame.length);
      final chunk = Uint8List.sublistView(frame, offset, end);
      await _httpInChar!.write(chunk, withoutResponse: false);
    }
  }

  Future<void> _sendAbort(int seq) async {
    if (!isConnected) return;
    try {
      await _writeFrame(
        type: WicanFrameType.abort,
        flags: 0,
        seq: seq,
        payload: Uint8List(0),
      );
    } catch (_) {}
  }

  Future<void> _sendCredit(int seq, int totalAcceptedBytes) async {
    await _writeFrame(
      type: WicanFrameType.credit,
      flags: 0,
      seq: seq,
      payload: WicanBleFrameCodec.encodeCreditPayload(totalAcceptedBytes),
    );
  }

  void _onRawChunk(List<int> chunk) {
    for (final frame in _codec.addChunk(chunk)) {
      _handleFrame(frame);
    }
  }

  void _handleFrame(WicanBleFrame frame) {
    if (frame.seq != _activeSeq || _pendingCompleter == null) return;

    if (frame.type == WicanFrameType.rsp) {
      if (_rspStatus != null) {
        // One head per exchange: a second one could swap the status of a
        // body already received (e.g. turn an error into a 200).
        _failPending(const FormatException('Duplicate RSP head'));
        return;
      }
      try {
        final head = jsonDecode(utf8.decode(frame.payload)) as Map<String, dynamic>;
        _rspStatus = (head['s'] as num?)?.toInt() ?? 0;
        _rspContentType = (head['ct'] as String?) ?? '';
        _rspAdvertisedLen = (head['len'] as num?)?.toInt() ?? -1;
        _log('RX [seq=${frame.seq}] HTTP $_rspStatus');
      } catch (e) {
        _failPending(FormatException('Malformed RSP header: $e'));
        return;
      }
      // A response with no body may be signalled by LAST on the RSP head
      // itself; complete now instead of waiting for the request timeout.
      if (frame.isLast) {
        _completePending(Uint8List(0));
      }
      return;
    }

    if (frame.type == WicanFrameType.rspBody) {
      if (_rspStatus == null) {
        // A body with no head has no status: never let it read as an answer.
        _failPending(const FormatException('RSP_BODY before RSP head'));
        return;
      }
      if (frame.counter != _expectedBodyCounter) {
        _failPending(
          StateError('Frame counter gap: expected $_expectedBodyCounter, got ${frame.counter}'),
        );
        return;
      }
      _expectedBodyCounter = (_expectedBodyCounter + 1) & 0x0F;

      if (frame.payload.isNotEmpty) {
        if (_rspBodyBuilder.length + frame.payload.length > maxResponseBytes) {
          _failPending(StateError('Response body over $maxResponseBytes bytes'));
          return;
        }
        _rspBodyBuilder.add(frame.payload);
      }

      if (useNotifications && !frame.isLast) {
        final total = _rspBodyBuilder.length;
        if (total - _creditedBytes >= 4096) {
          _creditedBytes = total;
          unawaited(_sendCredit(frame.seq, total));
        }
      }

      if (frame.isLast) {
        final received = _rspBodyBuilder.length;
        if (_rspAdvertisedLen > 0 && received < _rspAdvertisedLen) {
          // WiCAN ends a stalled download with LAST and fewer bytes than the
          // head's len: a cut-off answer, not a complete one (it could have
          // lost the BLOCKED line of a script run).
          _failPending(StateError('Truncated response: $received of $_rspAdvertisedLen bytes'));
          return;
        }
        _completePending(_rspBodyBuilder.takeBytes());
      }
    }
  }

  void _completePending(Uint8List bytes) {
    final completer = _pendingCompleter;
    if (completer == null || completer.isCompleted) return;
    final elapsed = _pendingStopwatch?.elapsed ?? Duration.zero;
    _log('RX [seq=$_activeSeq] DONE (${bytes.length}B in ${elapsed.inMilliseconds} ms)');
    completer.complete(
      WicanHttpResponse(
        statusCode: _rspStatus ?? 0,
        contentType: _rspContentType,
        bodyBytes: bytes,
        latency: elapsed,
      ),
    );
  }

  void _failPending(Object error) {
    if (_pendingCompleter != null && !_pendingCompleter!.isCompleted) {
      _pendingCompleter!.completeError(error);
    }
  }
}
