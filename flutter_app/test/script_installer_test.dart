// SPDX-License-Identifier: MPL-2.0
//
// Installing scripts from the phone, through the real command runner and the
// real HTTP-over-BLE client, against a WiCAN faked at the Bluetooth plugin:
// it decodes the frames the way docs.meatpi.com describes (body counters,
// announced length, LAST) and keeps files.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart' show Guid;
// ignore: depend_on_referenced_packages
import 'package:flutter_blue_plus_platform_interface/flutter_blue_plus_platform_interface.dart' as fbp;
import 'package:flutter_test/flutter_test.dart';
import 'package:wican_auto_key/models/pack_identity.dart';
import 'package:wican_auto_key/models/vehicle_capabilities.dart';
import 'package:wican_auto_key/models/vehicle_profile.dart';
import 'package:wican_auto_key/protocol/wican_ble_http.dart';
import 'package:wican_auto_key/services/ble_wican_link.dart';
import 'package:wican_auto_key/services/script_installer.dart';
import 'package:wican_auto_key/services/vehicle_command_runner.dart';
import 'package:wican_auto_key/ui/sheets/install_scripts_sheet.dart';
import 'package:wican_auto_key/ui/theme/app_theme.dart';

const corolla = 'toyota_2015_main_body';
PackScripts bundled(String pack) =>
    PackScripts.tryParse(File('assets/pack_scripts/$pack.json').readAsStringSync())!;

final class FakeWican extends fbp.FlutterBluePlusPlatform {
  final _conn = StreamController<fbp.BmConnectionStateResponse>.broadcast();
  final _disc = StreamController<fbp.BmDiscoverServicesResult>.broadcast();
  final _mtu = StreamController<fbp.BmMtuChangedResponse>.broadcast();
  final _rx = StreamController<fbp.BmCharacteristicData>.broadcast();
  final _written = StreamController<fbp.BmCharacteristicData>.broadcast();
  final _desc = StreamController<fbp.BmDescriptorData>.broadcast();
  final _codec = WicanBleFrameCodec();

  final files = <String, String>{};
  final requests = <String>[];
  bool enabled = true;
  bool linkUp = false;
  int maxBodyFrames = 0;

  /// Scripts this firmware cannot compile.
  String? refuses;

  /// The link drops once this many uploads were stored.
  int? dropAfterUploads;
  int uploads = 0;

  /// The upload of this script is stored damaged.
  String? corrupts;
  int? answerAllWith;

  /// The link drops this many times while the app is still setting it up.
  int dropsInSetup = 0;
  int connects = 0;
  void Function()? onSetupDrop;

  Map<String, dynamic>? _head;
  final _body = <int>[];
  int _frames = 0;

  void reset() {
    files.clear();
    requests.clear();
    enabled = true;
    maxBodyFrames = uploads = dropsInSetup = connects = 0;
    onSetupDrop = null;
    refuses = corrupts = null;
    dropAfterUploads = answerAllWith = null;
  }

  @override
  Stream<fbp.BmConnectionStateResponse> get onConnectionStateChanged => _conn.stream;
  @override
  Stream<fbp.BmDiscoverServicesResult> get onDiscoveredServices => _disc.stream;
  @override
  Stream<fbp.BmDescriptorData> get onDescriptorWritten => _desc.stream;
  @override
  Stream<fbp.BmMtuChangedResponse> get onMtuChanged => _mtu.stream;
  @override
  Stream<fbp.BmCharacteristicData> get onCharacteristicReceived => _rx.stream;
  @override
  Stream<fbp.BmCharacteristicData> get onCharacteristicWritten => _written.stream;

  @override
  Future<fbp.BmBluetoothAdapterState> getAdapterState(fbp.BmBluetoothAdapterStateRequest request) async =>
      fbp.BmBluetoothAdapterState(adapterState: fbp.BmAdapterStateEnum.on);

  void _state(fbp.DeviceIdentifier id, bool up) {
    linkUp = up;
    _codec.reset();
    _head = null;
    _conn.add(fbp.BmConnectionStateResponse(
      remoteId: id,
      connectionState: up ? fbp.BmConnectionStateEnum.connected : fbp.BmConnectionStateEnum.disconnected,
      disconnectReasonCode: null,
      disconnectReasonString: null,
    ));
  }

  @override
  Future<bool> connect(fbp.BmConnectRequest request) async {
    connects++;
    _state(request.remoteId, true);
    _mtu.add(fbp.BmMtuChangedResponse(remoteId: request.remoteId, mtu: 517));
    return true;
  }

  @override
  Future<bool> disconnect(fbp.BmDisconnectRequest request) async {
    if (!linkUp) return false;
    _state(request.remoteId, false);
    return true;
  }

  @override
  Future<bool> setNotifyValue(fbp.BmSetNotifyValueRequest request) async => false; // no CCCD to wait for

  fbp.BmBluetoothCharacteristic _char(fbp.DeviceIdentifier id, Guid uuid) => fbp.BmBluetoothCharacteristic(
        remoteId: id,
        primaryServiceUuid: null,
        serviceUuid: WicanBleUuids.service,
        characteristicUuid: uuid,
        instanceId: 0,
        descriptors: [],
        properties: fbp.BmCharacteristicProperties(
          broadcast: false,
          read: false,
          writeWithoutResponse: true,
          write: true,
          notify: true,
          indicate: true,
          authenticatedSignedWrites: false,
          extendedProperties: false,
          notifyEncryptionRequired: false,
          indicateEncryptionRequired: false,
        ),
      );

  @override
  Future<bool> discoverServices(fbp.BmDiscoverServicesRequest request) async {
    final id = request.remoteId;
    if (dropsInSetup > 0) {
      dropsInSetup--;
      _state(id, false);
      onSetupDrop?.call();
      return true;
    }
    _disc.add(fbp.BmDiscoverServicesResult(
      remoteId: id,
      services: [
        fbp.BmBluetoothService(
          remoteId: id,
          primaryServiceUuid: null,
          serviceUuid: WicanBleUuids.service,
          characteristics: [_char(id, WicanBleUuids.httpOut), _char(id, WicanBleUuids.httpIn)],
        ),
      ],
      success: true,
      errorCode: 0,
      errorString: '',
    ));
    return true;
  }

  fbp.BmCharacteristicData _data(fbp.DeviceIdentifier id, Guid uuid, List<int> value) => fbp.BmCharacteristicData(
        remoteId: id,
        primaryServiceUuid: null,
        serviceUuid: WicanBleUuids.service,
        characteristicUuid: uuid,
        instanceId: 0,
        value: value,
        success: true,
        errorCode: 0,
        errorString: '',
      );

  @override
  Future<bool> writeCharacteristic(fbp.BmWriteCharacteristicRequest request) async {
    expect(request.value.length, lessThanOrEqualTo(490));
    expect(request.writeType, fbp.BmWriteType.withResponse, reason: 'uploads rely on acknowledged writes');
    _written.add(_data(request.remoteId, request.characteristicUuid, request.value));
    for (final f in _codec.addChunk(request.value)) {
      _frame(request.remoteId, f);
    }
    return true;
  }

  void _frame(fbp.DeviceIdentifier id, WicanBleFrame f) {
    if (f.type == WicanFrameType.req) {
      _head = jsonDecode(utf8.decode(f.payload)) as Map<String, dynamic>;
      _body.clear();
      _frames = 0;
      if (((_head!['len'] as int?) ?? 0) == 0) _answer(id, f.seq);
    } else if (f.type == WicanFrameType.reqBody) {
      expect(f.counter, _frames % 16, reason: 'the WiCAN answers 400 hole');
      expect(f.payload.length, lessThanOrEqualTo(4096));
      _frames++;
      maxBodyFrames = max(maxBodyFrames, _frames);
      _body.addAll(f.payload);
      if (f.isLast) {
        expect(_body.length, _head!['len'], reason: 'the WiCAN answers 400 short');
        _answer(id, f.seq);
      }
    }
  }

  void _answer(fbp.DeviceIdentifier id, int seq) {
    final method = _head!['m'] as String, path = _head!['p'] as String;
    requests.add('$method $path');
    final (status, body) = answerAllWith != null ? (answerAllWith!, '{}') : _route(method, Uri.parse(path));
    if (dropAfterUploads != null && uploads >= dropAfterUploads!) {
      dropAfterUploads = null;
      _state(id, false);
      return;
    }
    final bytes = utf8.encode(body);
    void send(int type, int flags, List<int> payload) => _rx.add(_data(id, WicanBleUuids.httpOut,
        WicanBleFrameCodec.encodeFrame(type: type, flags: flags, seq: seq, payload: Uint8List.fromList(payload))));
    send(WicanFrameType.rsp, 0, utf8.encode(jsonEncode({'s': status, 'ct': '', 'len': bytes.length})));
    var n = 0;
    for (var i = 0; i < bytes.length; i += 482) {
      send(WicanFrameType.rspBody, (n++ & 15) << 4, bytes.sublist(i, min(i + 482, bytes.length)));
    }
    send(WicanFrameType.rspBody, ((n & 15) << 4) | 1, const []);
  }

  (int, String) _route(String method, Uri uri) {
    final file = uri.queryParameters['path'] ?? '';
    final name = file.replaceFirst('/data/scripts/', '').replaceFirst(RegExp(r'\.be$'), '');
    switch ('$method ${uri.path}') {
      case 'GET /api/scripts':
        return (200, jsonEncode({
          'enabled': enabled,
          'scripts': [for (final e in files.entries) {'name': e.key, 'size': utf8.encode(e.value).length}],
        }));
      case 'GET /api/fs/download':
        return files.containsKey(name) ? (200, files[name]!) : (404, '{"error":"not found"}');
      case 'POST /api/fs/mkdir':
        return (400, '{"error":"exists"}');
      case 'POST /api/fs/upload':
        uploads++;
        final text = utf8.decode(_body);
        files[name] = name == corrupts ? text.substring(0, text.length - 3) : text;
        return (200, '{"ok":true}');
      case 'POST /api/scripts/check':
        final src = (jsonDecode(utf8.decode(_body)) as Map)['src'] as String;
        final bad = refuses != null && src == bundled(corolla).scripts[refuses];
        return (200, bad ? '{"ok":false,"error":"syntax_error"}' : '{"ok":true}');
      case 'POST /api/scripts/run':
        final run = (jsonDecode(utf8.decode(_body)) as Map)['name'] as String;
        final report = PackIdentity.parseReport(files[run] ?? '');
        return (200, jsonEncode({
          'ok': true,
          'output': '{"wican_auto_key_pack":"${report?.pack}","contract":${report?.contract}}',
        }));
    }
    return (404, '{}');
  }
}

class Rig {
  VehicleProfile car = VehicleProfile(
    id: 'car',
    name: 'Corolla',
    subtitle: '',
    bodyStyle: VehicleBodyStyle.sedan,
    trunkLabel: 'Trunk',
    bleDeviceId: 'AA:BB:CC:DD:EE:FF',
    berryPack: corolla,
  );
  final FakeWican wican;
  final log = <String>[];

  /// What was on the WiCAN when walk-up was switched off.
  Map<String, String>? atDistrust;
  bool distrustFails = false;
  late final VehicleCommandRunner runner;
  late final ScriptInstaller installer;

  Rig(this.wican) {
    final link = BleWicanLink(WicanBleHttpClient());
    runner = VehicleCommandRunner(
      link: link,
      sleep: (_) async {},
      host: CallbackCommandHost(
        vehicleOf: () => car,
        vehicleByIdOf: (id) => id == car.id ? car : null,
        capsOf: (v) => VehicleCapabilities.tryParse(File('assets/packs/${v.berryPack}.json').readAsStringSync())!,
        autoDisconnectOf: () => true,
        keepLinkOpenOf: () => false,
        askPermissions: () async => true,
        pauseTelemetryFn: () async => false,
        resumeTelemetryFn: () {},
        storeIdentity: (_, v) async => car = car.copyWith(packIdentity: v),
        lockCommanded: (_, _) => fail('installing never locks or unlocks'),
        busyChanged: (_, _) {},
        logFn: log.add,
      ),
    );
    installer = ScriptInstaller(
      runner: runner,
      files: link,
      beforeFirstWrite: (id) async {
        expect(id, 'car');
        if (distrustFails) throw StateError('storage');
        atDistrust = Map.of(wican.files);
      },
    );
  }

  Future<InstallPlan> plan() async {
    final r = await installer.compare(bundled(corolla));
    expect(r.error, isNull, reason: '$log ${wican.requests}');
    return r.plan!;
  }
}

void main() {
  final wican = FakeWican();
  final scripts = bundled(corolla).scripts;
  setUpAll(() => fbp.FlutterBluePlusPlatform.instance = wican);
  setUp(wican.reset);
  tearDown(() => expect(wican.linkUp, isFalse, reason: 'the link is always given back'));

  Iterable<String> uploaded() => wican.requests
      .where((r) => r.contains('/api/fs/upload'))
      .map((r) => RegExp(r'scripts/(\w+)\.be').firstMatch(r)!.group(1)!);
  Iterable<String> runs() => wican.requests.where((r) => r.contains('/api/scripts/run'));

  test('every bundled pack is complete, exact and named for its car', () {
    for (final f in Directory('assets/packs').listSync().whereType<File>()) {
      final pack = f.uri.pathSegments.last.replaceAll('.json', '');
      final b = bundled(pack);
      expect(b.pack, pack);
      expect(b.scripts.keys, containsAll(kContractScripts));
      expect(PackIdentity.parseReport(b.scripts['veh_info']!)?.pack, pack);
      final dir = Directory('../berry_scripts/$pack');
      for (final s in dir.listSync().whereType<File>().where((s) => s.path.endsWith('.be'))) {
        final name = s.uri.pathSegments.last.replaceAll('.be', '');
        expect(b.scripts[name], s.readAsStringSync().replaceAll('\r\n', '\n'), reason: '$pack/$name');
      }
    }
  });

  test('an empty WiCAN gets every script, byte for byte, veh_info last', () async {
    final r = Rig(wican);
    final plan = await r.plan();
    expect(plan.states.values, everyElement(ScriptState.missing));
    expect(uploaded(), isEmpty, reason: 'comparing writes nothing');

    final progress = <int>[];
    final res = await r.installer.install(plan, onProgress: (d, t) => progress.add(d));
    expect((res.ok, res.written), (true, scripts.length), reason: '${res.message} ${r.log}');
    expect(wican.files, scripts);
    expect(uploaded().last, 'veh_info');
    expect(progress, [for (var i = 0; i <= scripts.length; i++) i]);
    expect(r.atDistrust, isEmpty, reason: 'walk-up goes off before the first write');
    expect(runs(), hasLength(1), reason: 'only veh_info is run');
    expect(r.car.packIdentity.state, PackIdentityState.match);
    expect(wican.maxBodyFrames, greaterThan(1), reason: 'covers scripts over one 4096-byte frame');

    final again = await r.plan();
    expect(again.upToDate, isTrue);
  });

  test('only what differs is replaced', () async {
    final r = Rig(wican);
    wican.files.addAll(scripts);
    wican.files['veh_horn'] = 'log("short")';
    // Same length, so only reading it shows the edit.
    wican.files['veh_unlock_safe'] = scripts['veh_unlock_safe']!.replaceFirst('var', 'vAr');
    wican.files['mine'] = 'log(1)';
    final plan = await r.plan();
    expect(plan.toWrite, ['veh_horn', 'veh_unlock_safe']);
    expect((await r.installer.install(plan)).ok, isTrue);
    expect(wican.files, {...scripts, 'mine': 'log(1)'});
  });

  test('another car\'s scripts are named, and its identity goes last', () async {
    final r = Rig(wican);
    wican.files.addAll(bundled('honda_2025_cgw').scripts);
    final plan = await r.plan();
    expect(plan.otherPack, 'honda_2025_cgw');
    wican.dropAfterUploads = 3;
    final res = await r.installer.install(plan);
    expect((res.ok, res.written), (false, 2));
    expect(res.message, contains('incomplete'));
    expect(PackIdentity.parseReport(wican.files['veh_info']!)?.pack, 'honda_2025_cgw',
        reason: 'commands stay blocked by the identity check');

    // Installing again finishes the job.
    final rest = await r.plan();
    expect(rest.toWrite.length, lessThan(plan.toWrite.length));
    expect((await r.installer.install(rest)).ok, isTrue);
    expect(r.car.packIdentity.state, PackIdentityState.match);
  });

  test('a command works after the link dropped in the middle of another one', () async {
    final client = WicanBleHttpClient();
    final link = BleWicanLink(client);
    wican.dropAfterUploads = 0;
    await link.connect('AA:BB:CC:DD:EE:FF');
    await expectLater(client.get('/api/scripts'), throwsA(anything));
    for (var i = 0; i < 2; i++) {
      await link.connect('AA:BB:CC:DD:EE:FF');
      expect((await client.get('/api/scripts')).statusCode, 200, reason: 'every frame must arrive once');
    }
    await link.disconnect();
  });

  group('the link drops while it is being set up (nothing sent yet)', () {
    const id = 'AA:BB:CC:DD:EE:FF';

    test('once: the app connects again and the request goes out once', () async {
      final client = WicanBleHttpClient();
      final link = BleWicanLink(client);
      wican.dropsInSetup = 1;
      await link.connect(id);
      expect(wican.connects, 2);
      expect((await client.get('/api/scripts')).statusCode, 200);
      expect(wican.requests, ['GET /api/scripts']);
      await link.disconnect();
    });

    test('twice: it gives up, with no link left open', () async {
      final client = WicanBleHttpClient();
      wican.dropsInSetup = 5;
      await expectLater(BleWicanLink(client).connect(id), throwsA(anything));
      expect(wican.connects, 2);
      expect(client.isConnected, isFalse);
      expect(wican.requests, isEmpty);
    });

    test('no second try once the app itself has disconnected', () async {
      final client = WicanBleHttpClient();
      wican.dropsInSetup = 1;
      wican.onSetupDrop = () => unawaited(client.disconnect());
      await expectLater(BleWicanLink(client).connect(id), throwsA(anything));
      expect(wican.connects, 1);
    });
  });

  test('a script this firmware cannot compile stops everything before the first write', () async {
    final r = Rig(wican);
    final plan = await r.plan();
    wican.refuses = 'veh_unlock_safe';
    final res = await r.installer.install(plan);
    expect((res.ok, res.written), (false, 0));
    expect(res.message, allOf(contains('veh_unlock_safe'), contains('No script was changed')));
    expect(wican.files, isEmpty);
    expect(r.atDistrust, isNull);
  });

  test('nothing is written when walk-up could not be switched off', () async {
    final r = Rig(wican)..distrustFails = true;
    final res = await r.installer.install(await r.plan());
    expect(res.ok, isFalse);
    expect(uploaded(), isEmpty);
  });

  test('a script that arrived damaged is never reported as installed', () async {
    final r = Rig(wican);
    wican.corrupts = 'veh_lock';
    final res = await r.installer.install(await r.plan());
    expect(res.ok, isFalse);
    expect(res.message, allOf(contains('veh_lock'), contains('incomplete')));
    expect(uploaded().last, 'veh_lock');
  });

  test('a plan is only for the car and WiCAN it was made for', () async {
    final r = Rig(wican);
    final plan = await r.plan();
    r.car = r.car.copyWith(bleDeviceId: '11:22:33:44:55:66');
    expect((await r.installer.install(plan)).ok, isFalse);
    r.car = r.car.copyWith(bleDeviceId: plan.bleDeviceId, berryPack: 'honda_2025_cgw');
    expect((await r.installer.install(plan)).ok, isFalse);
    expect((await r.installer.compare(bundled(corolla))).error, isNotNull);
    expect(uploaded(), isEmpty);
  });

  test('a refusing WiCAN says what to do; scripting off is reported and runs nothing', () async {
    final r = Rig(wican);
    wican.answerAllWith = 401;
    expect((await r.installer.compare(bundled(corolla))).error, contains('passkey'));
    wican.answerAllWith = null;
    wican.enabled = false;
    final plan = await r.plan();
    expect(plan.scriptingOff, isTrue);
    expect((await r.installer.install(plan)).ok, isTrue);
    expect(runs(), isEmpty);
  });

  test('a broken bundle is refused', () {
    expect(PackScripts.tryParse('nope'), isNull);
    expect(PackScripts.tryParse('{"pack":"x","scripts":{"veh_lock":"log(1)"}}'), isNull);
    expect(PackScripts.tryParse('{"pack":"x","scripts":{"veh_info":"a","../x":"b"}}'), isNull);
  });

  testWidgets('sheet: compare, warn about another car, install, compare again', (t) async {
    t.view.physicalSize = const Size(720, 3200);
    t.view.devicePixelRatio = 2;
    addTearDown(t.view.reset);
    final plan = InstallPlan(
      vehicleId: 'car',
      bleDeviceId: 'AA',
      bundle: bundled(corolla),
      states: {for (final n in scripts.keys) n: n == 'veh_horn' ? ScriptState.same : ScriptState.different},
      otherPack: 'honda_2025_cgw',
      scriptingOff: true,
    );
    final gate = Completer<InstallResult>();
    await t.pumpWidget(MaterialApp(
      theme: buildAppTheme(),
      home: Scaffold(
        body: InstallScriptsSheetBody(
          vehicleName: 'Corolla',
          onCompare: () async => (plan: plan, error: null),
          onInstall: (p, onProgress) {
            onProgress(2, 12);
            return gate.future;
          },
        ),
      ),
    ));
    expect(find.byKey(const Key('install_run')), findsNothing, reason: 'never before the list was shown');
    await t.tap(find.byKey(const Key('install_compare')));
    await t.pumpAndSettle();
    expect(find.byKey(const Key('install_other_car')), findsOneWidget);
    expect(find.byKey(const Key('install_scripting_off')), findsOneWidget);
    expect(find.text('Up to date'), findsOneWidget);
    await t.tap(find.byKey(const Key('install_run')));
    await t.pump();
    expect(find.textContaining('2 of 12'), findsOneWidget);
    expect(find.byKey(const Key('install_run')), findsNothing);
    gate.complete(const InstallResult(true, 12, '12 scripts installed and checked.'));
    await t.pumpAndSettle();
    expect(find.byKey(const Key('install_result')), findsOneWidget);
    expect(find.text('Compare again'), findsOneWidget);
  });
}
