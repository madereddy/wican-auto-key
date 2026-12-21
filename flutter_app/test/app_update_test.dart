// SPDX-License-Identifier: MPL-2.0
//
// Installing a new build over the old one must work and keep the user's data
// (README "Updating the app"). Nothing compiles the Gradle file, the CI
// workflow and the storage keys together, so this test checks they agree.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:wican_auto_key/services/storage_service.dart';

const gradleFile = 'android/app/build.gradle.kts';
const ciFile = '../.github/workflows/ci.yml';
const guardFile = 'lib/services/proximity_foreground_service.dart';

String read(String path) => File(path).readAsStringSync();

String pluginFile(String package, String relative) {
  final config = jsonDecode(read('.dart_tool/package_config.json')) as Map<String, dynamic>;
  final pkg = (config['packages'] as List)
      .cast<Map<String, dynamic>>()
      .firstWhere((p) => p['name'] == package);
  final root = Uri.parse(pkg['rootUri'] as String);
  final dir = root.isAbsolute ? root.toFilePath() : File('.dart_tool/${pkg['rootUri']}').absolute.path;
  return read('$dir/$relative');
}

void main() {
  group('Android APK can update the installed app', () {
    test('release builds use the release key when one is configured', () {
      final g = read(gradleFile);
      expect(g, contains('rootProject.file("key.properties")'));
      for (final env in [
        'WICAN_UPLOAD_KEYSTORE',
        'WICAN_UPLOAD_KEYSTORE_PASSWORD',
        'WICAN_UPLOAD_KEY_ALIAS',
        'WICAN_UPLOAD_KEY_PASSWORD',
      ]) {
        expect(g, contains('"$env"'), reason: '$env is what CI passes');
      }
      expect(g, contains('signingConfigs.getByName("release")'));
      // The debug key is only a warned fallback, never the unconditional one.
      expect(g, isNot(contains('signingConfig = signingConfigs.getByName("debug")\n')));
      expect(g, contains('logger.warn('));
    });

    test('versionCode never goes down between builds', () {
      final g = read(gradleFile);
      expect(g, contains('"git", "rev-list", "--count", "HEAD"'));
      expect(g, contains('versionCode = maxOf(flutter.versionCode, gitCommitCount ?: 0)'));
    });

    test('CI counts every commit and signs with the secrets', () {
      final ci = read(ciFile);
      final job = ci.substring(ci.indexOf('build-android-apk:'));
      expect(job, contains('fetch-depth: 0'), reason: 'a shallow clone counts 1 commit');
      for (final secret in [
        'WICAN_UPLOAD_KEYSTORE_BASE64',
        'WICAN_UPLOAD_KEYSTORE_PASSWORD',
        'WICAN_UPLOAD_KEY_ALIAS',
        'WICAN_UPLOAD_KEY_PASSWORD',
      ]) {
        expect(job, contains('secrets.$secret'));
      }
      expect(job, contains('WICAN_UPLOAD_KEYSTORE=\$RUNNER_TEMP/upload-keystore.jks'));
    });

    test('keystores and key.properties are never committed', () {
      final ignore = read('../.gitignore').split('\n').map((l) => l.trim()).toSet();
      expect(ignore, containsAll(['*.jks', '*.keystore', 'key.properties']));
    });
  });

  test('the walk-up guard restarts after an update (re-check on plugin upgrade)', () {
    expect(read(guardFile), contains('autoRunOnMyPackageReplaced: true'));
    final manifest = pluginFile('flutter_foreground_task', 'android/src/main/AndroidManifest.xml');
    expect(manifest, contains('android.intent.action.MY_PACKAGE_REPLACED'));
    final receiver = pluginFile(
      'flutter_foreground_task',
      'android/src/main/kotlin/com/pravera/flutter_foreground_task/service/RebootReceiver.kt',
    );
    expect(receiver, contains('ACTION_MY_PACKAGE_REPLACED && options.autoRunOnMyPackageReplaced'));
  });

  test('cars saved by the first build still load after an update', () async {
    // Exactly what the first release wrote (VehicleProfile.toJson at 05a1321).
    // Renaming 'wican_vehicles_v1' or failing to read this loses every car.
    SharedPreferences.setMockInitialValues({
      'wican_vehicles_v1': jsonEncode([
        {
          'id': 'toyota_corolla_2015',
          'name': '2015 Toyota Corolla LE',
          'subtitle': 'Main Body ECU 0x750',
          'bodyStyle': 'sedan',
          'paintColor': 'classicSilver',
          'trunkLabel': 'Trunk',
          'supportsFactoryOilTemp': false,
          'bleDeviceId': 'AA:BB:CC:DD:EE:FF',
          'bleDeviceName': 'WiC_123456',
          'proximity': {
            'enabled': true,
            'unlockRssiDbm': -60,
            'stage1WelcomeLights': false,
            'welcomeLightsRssiDbm': -74,
            'awayRssiDbm': -86,
            'awayCooldownSeconds': 120,
            'requiredConfirmSamples': 4,
            'enableVoltageInterlock': true,
            'runningVoltageCutoff': 13.4,
            'requireTapConfirmation': true,
            'unlockScriptName': 'veh_unlock_safe',
            'welcomeLightsScriptName': 'veh_lights',
          },
          'securityHardened': true,
        },
      ]),
      'wican_selected_vehicle_idx_v1': 0,
    });
    final storage = StorageService();
    final cars = await storage.loadVehicles();
    expect(cars, hasLength(1));
    final car = cars.single;
    expect(car.id, 'toyota_corolla_2015');
    expect(car.bleDeviceId, 'AA:BB:CC:DD:EE:FF');
    expect(car.securityHardened, isTrue);
    expect(car.berryPack, 'toyota_2015_main_body');
    expect(car.proximity.unlockRssiDbm, -60);
    expect(car.proximity.awayCooldownSeconds, 120);
    expect(car.proximity.requiredConfirmSamples, 4);
    expect(car.proximity.requireTapConfirmation, isTrue);
    // Settings added since keep their safe defaults.
    expect(car.proximity.walkAwayRelock, isTrue);
    expect(car.proximity.lockMeInPrompt, isTrue);
    expect(car.proximity.guardScripts, isNull, reason: 'the guard runs nothing until the app re-syncs');
    expect(car.drivewayTestConfirmed, isFalse);
    expect(await storage.loadSelectedIndex(cars.length), 0);
  });
}
