// SPDX-License-Identifier: MPL-2.0
//
// Nicknames: two cars of the same model ("2015 Toyota Corolla") stay apart on
// the home screen, in the switcher and in walk-up notifications.
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wican_auto_key/models/vehicle_profile.dart';
import 'package:wican_auto_key/services/ios_proximity_bridge.dart';
import 'package:wican_auto_key/services/proximity_foreground_service.dart';
import 'package:wican_auto_key/services/vehicle_share_codec.dart';
import 'package:wican_auto_key/ui/sheets/vehicle_switcher_sheet.dart';

VehicleProfile _corolla({String id = 'c1', String? nickname}) =>
    VehicleProfile.templateCatalog[1].instantiate(customId: id).copyWith(nickname: nickname);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('VehicleProfile.nickname', () {
    test('displayName is the nickname, else the model', () {
      expect(_corolla().displayName, '2015 Toyota Corolla');
      final mine = _corolla(nickname: "Sarah's Corolla");
      expect(mine.displayName, "Sarah's Corolla");
      expect(mine.name, '2015 Toyota Corolla', reason: 'the model is kept');
    });

    test('blank, padded and over-long nicknames are cleaned', () {
      expect(_corolla(nickname: '   ').nickname, isNull);
      expect(_corolla(nickname: '  Work \n Car ').nickname, 'Work Car');
      expect(_corolla(nickname: 'x' * 80).nickname!.length, VehicleProfile.maxNicknameLength);
    });

    test('copyWith keeps, replaces and clears it; other edits keep it', () {
      final a = _corolla(nickname: 'Blue');
      expect(a.copyWith(paintColor: VehiclePaintColor.superWhite).nickname, 'Blue');
      expect(a.copyWith(nickname: 'Red').nickname, 'Red');
      expect(a.copyWith(clearNickname: true).nickname, isNull);
      expect(a.copyWith(nickname: '').nickname, isNull);
    });

    test('persists through toJson / fromJson; older profiles have none', () {
      final a = _corolla(nickname: 'Blue');
      expect(VehicleProfile.fromJson(a.toJson()).nickname, 'Blue');
      final old = _corolla().toJson();
      expect(old.containsKey('nickname'), isFalse);
      expect(VehicleProfile.fromJson(old).nickname, isNull);
    });
  });

  test('a shared setup carries the nickname, cleaned on import', () {
    final p = VehicleShareCodec.decode(VehicleShareCodec.encode(_corolla(nickname: 'Blue'))).profile;
    expect(p.nickname, 'Blue');
    expect(p.name, '2015 Toyota Corolla');
    final none = VehicleShareCodec.decode(VehicleShareCodec.encode(_corolla())).profile;
    expect(none.nickname, isNull);
  });

  test('walk-up guard notices name the car by its nickname', () {
    final n = guardSkipNotice(_corolla(nickname: 'Blue'), 'veh_lock');
    expect('${n.title} ${n.text}', contains('Blue'));
  });

  test('iOS gets the nickname as the notification name, the rest unchanged', () async {
    final calls = <MethodCall>[];
    const channel = MethodChannel('test/ios_nick');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (c) async {
      calls.add(c);
      return true;
    });
    await IosProximityBridge(methodChannel: channel)
        .configure([_corolla(id: 'a', nickname: 'Blue'), _corolla(id: 'b')]);
    final sent = jsonDecode((calls.single.arguments as Map)['vehiclesJson'] as String) as List;
    expect(sent.map((v) => v['name']), ['Blue', '2015 Toyota Corolla']);
    expect(sent.map((v) => v['id']), ['a', 'b']);
  });

  group('switcher', () {
    Future<void> openEditor(WidgetTester t, VehicleProfile car, void Function(VehicleProfile) onSave) async {
      t.view.physicalSize = const Size(800, 1600);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      await t.pumpWidget(MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (ctx) => ElevatedButton(
              onPressed: () => showVehicleEditorDialog(context: ctx, existing: car, onSave: onSave),
              child: const Text('Open'),
            ),
          ),
        ),
      ));
      await t.tap(find.text('Open'));
      await t.pumpAndSettle();
    }

    testWidgets('the editor sets and clears a nickname without touching the model', (t) async {
      VehicleProfile? saved;
      await openEditor(t, _corolla(), (v) => saved = v);
      await t.enterText(find.byKey(const ValueKey('nickname_field')), "  Sarah's Corolla ");
      await t.ensureVisible(find.text('Save Changes'));
      await t.tap(find.text('Save Changes'));
      await t.pumpAndSettle();
      expect(saved!.nickname, "Sarah's Corolla");
      expect(saved!.name, '2015 Toyota Corolla');

      await openEditor(t, saved!, (v) => saved = v);
      await t.enterText(find.byKey(const ValueKey('nickname_field')), '');
      await t.ensureVisible(find.text('Save Changes'));
      await t.tap(find.text('Save Changes'));
      await t.pumpAndSettle();
      expect(saved!.nickname, isNull);
    });

    testWidgets('two cars of one model show their nicknames, with the model below', (t) async {
      await t.pumpWidget(MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (ctx) => ElevatedButton(
              onPressed: () => showVehicleSwitcherSheet(
                context: ctx,
                vehicles: [_corolla(id: 'a', nickname: 'Blue'), _corolla(id: 'b', nickname: 'Red')],
                selectedIndex: 0,
                onSelect: (_) {},
                onAddVehicle: (_) {},
                onEditVehicle: (_, _) {},
                onDeleteVehicle: (_) {},
              ),
              child: const Text('Open'),
            ),
          ),
        ),
      ));
      await t.tap(find.text('Open'));
      await t.pumpAndSettle();
      expect(find.text('Blue'), findsOneWidget);
      expect(find.text('Red'), findsOneWidget);
      expect(find.text('2015 Toyota Corolla · Unpaired'), findsNWidgets(2));
    });

    testWidgets('adding a second car of the same model offers a nickname', (t) async {
      t.view.physicalSize = const Size(800, 2400);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      final added = <VehicleProfile>[];
      await t.pumpWidget(MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (ctx) => ElevatedButton(
              onPressed: () => showVehicleSwitcherSheet(
                context: ctx,
                vehicles: [_corolla(id: 'a')],
                selectedIndex: 0,
                onSelect: (_) {},
                onAddVehicle: added.add,
                onEditVehicle: (_, _) {},
                onDeleteVehicle: (_) {},
              ),
              child: const Text('Open'),
            ),
          ),
        ),
      ));
      await t.tap(find.text('Open'));
      await t.pumpAndSettle();
      await t.tap(find.text('Add from Vehicle Presets'));
      await t.pumpAndSettle();
      await t.tap(find.text('2015 Toyota Corolla').last);
      await t.pumpAndSettle();
      expect(find.text('Nickname this car?'), findsOneWidget);
      await t.enterText(find.byKey(const ValueKey('nickname_prompt_field')), 'Work Car');
      await t.tap(find.text('Save'));
      await t.pumpAndSettle();
      expect(added.single.nickname, 'Work Car');
      expect(added.single.name, '2015 Toyota Corolla');
      expect(added.single.id, isNot('a'));
    });
  });
}
