// SPDX-License-Identifier: MPL-2.0
//
// Unlock from the walk-up notification or the Quick Settings tile needs the
// phone unlocked (Android twin of the iOS action's .authenticationRequired).
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wican_auto_key/services/multi_vehicle_proximity_router.dart';
import 'package:wican_auto_key/services/proximity_foreground_service.dart';
import 'package:wican_device_lock/wican_device_lock.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('Unlock runs only on an unlocked phone; unknown counts as locked', () {
    const unlock = NotificationButtonKind.unlock;
    expect(mayRunButtonPress(unlock, deviceLocked: false), isTrue);
    expect(mayRunButtonPress(unlock, deviceLocked: true), isFalse);
    expect(mayRunButtonPress(unlock, deviceLocked: null), isFalse);
  });

  test('Lock me in and Panic work from the lock screen', () {
    for (final k in [NotificationButtonKind.lockMeIn, NotificationButtonKind.panic]) {
      expect(mayRunButtonPress(k, deviceLocked: true), isTrue);
      expect(mayRunButtonPress(k, deviceLocked: null), isTrue);
    }
  });

  test('both the notification button and the tile id are Unlock', () {
    expect(notificationButtonKindFor(kNotifBtnUnlock), NotificationButtonKind.unlock);
    expect(notificationButtonKindFor(kTileBtnUnlock), NotificationButtonKind.unlock);
  });

  group('WicanDeviceLock.isDeviceLocked', () {
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    tearDown(() => messenger.setMockMethodCallHandler(WicanDeviceLock.channel, null));

    test('passes the platform answer through', () async {
      for (final answer in [true, false]) {
        messenger.setMockMethodCallHandler(WicanDeviceLock.channel, (call) async {
          expect(call.method, 'isDeviceLocked');
          return answer;
        });
        expect(await WicanDeviceLock.isDeviceLocked(), answer);
      }
    });

    test('missing plugin or platform error is unknown (null), never "unlocked"', () async {
      expect(await WicanDeviceLock.isDeviceLocked(), isNull); // no handler: MissingPluginException
      messenger.setMockMethodCallHandler(
          WicanDeviceLock.channel, (call) async => throw PlatformException(code: 'unavailable'));
      expect(await WicanDeviceLock.isDeviceLocked(), isNull);
    });
  });
}
