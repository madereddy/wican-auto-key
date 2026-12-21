// SPDX-License-Identifier: MPL-2.0
//
// Android Quick Settings tiles (android/app/src/main/kotlin/.../tiles/
// CarActionTileService.kt) press the walk-up guard's notification buttons by
// sending flutter_foreground_task's own broadcast. Nothing compiles these
// strings together, so this test checks that the Kotlin, the manifest, the
// Dart handler and the plugin source still agree.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:wican_auto_key/services/multi_vehicle_proximity_router.dart';
import 'package:wican_auto_key/services/proximity_foreground_service.dart';

const tileKt = 'android/app/src/main/kotlin/com/local/wican/wican_auto_key/tiles/CarActionTileService.kt';
const manifestXml = 'android/app/src/main/AndroidManifest.xml';

String kt() => File(tileKt).readAsStringSync();

/// The body of `class <name> : CarActionTileService() { ... }`.
String tileClass(String name) {
  final m = RegExp('class $name : CarActionTileService\\(\\) \\{([^}]*)\\}').firstMatch(kt());
  expect(m, isNotNull, reason: '$name missing from $tileKt');
  return m!.group(1)!;
}

String? ktConst(String source, String name) =>
    RegExp('$name = "([^"]*)"').firstMatch(source)?.group(1);

String pluginForegroundService() {
  final config = jsonDecode(File('.dart_tool/package_config.json').readAsStringSync()) as Map<String, dynamic>;
  final pkg = (config['packages'] as List)
      .cast<Map<String, dynamic>>()
      .firstWhere((p) => p['name'] == 'flutter_foreground_task');
  final root = Uri.parse(pkg['rootUri'] as String);
  final dir = root.isAbsolute ? root.toFilePath() : File('.dart_tool/${pkg['rootUri']}').absolute.path;
  return File('$dir/android/src/main/kotlin/com/pravera/flutter_foreground_task/service/ForegroundService.kt')
      .readAsStringSync();
}

void main() {
  test('every tile and notification id maps to the right button', () {
    expect(notificationButtonKindFor(kTileBtnLock), NotificationButtonKind.lockMeIn);
    expect(notificationButtonKindFor(kNotifBtnLockMeIn), NotificationButtonKind.lockMeIn);
    expect(notificationButtonKindFor(kTileBtnUnlock), NotificationButtonKind.unlock);
    expect(notificationButtonKindFor(kNotifBtnUnlock), NotificationButtonKind.unlock);
    expect(notificationButtonKindFor(kTileBtnPanic), NotificationButtonKind.panic);
    expect(notificationButtonKindFor(kNotifBtnPanic), NotificationButtonKind.panic);
    expect(notificationButtonKindFor('veh_unlock'), isNull);
    expect(notificationButtonKindFor(''), isNull);
  });

  test('Kotlin tiles send the ids the Dart handler knows', () {
    expect(ktConst(tileClass('LockTileService'), 'buttonId'), kTileBtnLock);
    expect(ktConst(tileClass('UnlockTileService'), 'buttonId'), kTileBtnUnlock);
    expect(ktConst(tileClass('PanicTileService'), 'buttonId'), kTileBtnPanic);
  });

  test('Unlock needs the phone unlocked; Panic needs two taps; Lock needs neither', () {
    expect(tileClass('UnlockTileService'), contains('needsDeviceUnlock = true'));
    expect(tileClass('UnlockTileService'), isNot(contains('confirmPrompt')));
    expect(tileClass('PanicTileService'), contains('confirmPrompt = "'));
    expect(tileClass('LockTileService'), isNot(contains('needsDeviceUnlock')));
    expect(tileClass('LockTileService'), isNot(contains('confirmPrompt')));
    // The base class honours both, and the tile never opens a link itself.
    final src = kt();
    expect(src, contains('if (needsDeviceUnlock && isLocked)'));
    expect(src, contains('unlockAndRun { press() }'));
    expect(src, contains('if (prompt != null && now > armedUntil)'));
    expect(src, isNot(contains('Bluetooth')));
  });

  test('the broadcast matches flutter_foreground_task\'s notification-button contract', () {
    final plugin = pluginForegroundService();
    final src = kt();
    expect(ktConst(plugin, 'ACTION_NOTIFICATION_BUTTON_PRESSED'), ktConst(src, 'ACTION_BUTTON_PRESSED'));
    expect(ktConst(plugin, 'INTENT_DATA_NAME'), ktConst(src, 'EXTRA_BUTTON_ID'));
    // The plugin's receiver forwards (action, data) to the Dart task handler,
    // and only for intents addressed to this package (the tile sets it).
    expect(plugin, contains('task?.invokeMethod(action, data)'));
    expect(plugin, contains('if (iPackageName != cPackageName)'));
    expect(src, contains('.setPackage(packageName)'));
    expect(plugin, contains('class ForegroundService'));
    expect(ktConst(src, 'GUARD_SERVICE_CLASS'), 'com.pravera.flutter_foreground_task.service.ForegroundService');
  });

  test('manifest declares each tile bound to the system only', () {
    final manifest = File(manifestXml).readAsStringSync();
    for (final cls in ['LockTileService', 'UnlockTileService', 'PanicTileService']) {
      final m = RegExp('<service\\s+android:name="\\.tiles\\.$cls"(.*?)</service>', dotAll: true).firstMatch(manifest);
      expect(m, isNotNull, reason: '$cls not declared');
      final body = m!.group(1)!;
      expect(body, contains('android:permission="android.permission.BIND_QUICK_SETTINGS_TILE"'));
      expect(body, contains('android.service.quicksettings.action.QS_TILE'));
    }
  });
}
