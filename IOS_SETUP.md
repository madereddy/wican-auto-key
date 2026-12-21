# iPhone (iOS) Build, App Intents & TestFlight Setup Guide

This project ships with complete native Swift CoreBluetooth State Restoration (`WicanIosProximityBridge.swift`), Protocol v2 `CREDIT`-flow codec (`WicanBleFrameCodec.swift`), and iOS 16+ **App Intents** (`WicanAppIntents.swift`) for the Action Button, Lock Screen, Control Center, and Siri.

---

## 1. Generate the Xcode Project (Preserving Custom Swift Files)
Run this once on macOS with Xcode 15+ and Flutter installed:

```bash
cd flutter_app
mkdir -p /tmp/wican_ios_backup/Runner /tmp/wican_ios_backup/RunnerTests
cp ios/Runner/*.swift /tmp/wican_ios_backup/Runner/
cp ios/Runner/Info.plist.snippet.xml /tmp/wican_ios_backup/Runner/
cp ios/RunnerTests/*.swift /tmp/wican_ios_backup/RunnerTests/

flutter create . --platforms=ios --org com.local.wican --project-name wican_auto_key

cp /tmp/wican_ios_backup/Runner/*.swift ios/Runner/
cp /tmp/wican_ios_backup/Runner/Info.plist.snippet.xml ios/Runner/
cp /tmp/wican_ios_backup/RunnerTests/*.swift ios/RunnerTests/
rm -rf /tmp/wican_ios_backup
```

## 2. Configure Xcode (`ios/Runner.xcworkspace`)
1. Open `flutter_app/ios/Runner.xcworkspace` in Xcode.
2. Add the 3 new Swift files to the **Runner** target (right-click `Runner` → *Add Files to "Runner"*):
   - `WicanBleFrameCodec.swift`
   - `WicanIosProximityBridge.swift`
   - `WicanAppIntents.swift`
3. Add `ios/RunnerTests/WicanBleFrameCodecTests.swift` and `ios/RunnerTests/WicanNativeConfigTests.swift` to the **RunnerTests** target.
4. Set **Minimum Deployments → iOS 16.0** (required for `AppIntents` / Action Button / Lock Screen shortcuts).
5. Merge the keys from `ios/Runner/Info.plist.snippet.xml` into `ios/Runner/Info.plist`:
   - `NSBluetoothAlwaysUsageDescription`
   - `UIBackgroundModes` → `bluetooth-central`
6. Under **Runner → Signing & Capabilities**, add **Background Modes** and check **Uses Bluetooth LE accessories**.

## 3. Run Both Test Suites on macOS
```bash
# Flutter + Dart unit/widget tests (includes mocked iOS MethodChannel routing tests)
cd flutter_app
flutter pub get
flutter test

# Native Swift Protocol v2 & CREDIT codec XCTests
xcodebuild test \
  -workspace ios/Runner.xcworkspace \
  -scheme Runner \
  -destination 'platform=iOS Simulator,name=iPhone 16'
```

## 4. Setting Up Eyes-Free Dark-Lot Shortcuts on iPhone
Once installed and paired to the vehicle's WiCAN PRO:
- **Action Button (iPhone 15 Pro / 16+):** *Settings → Action Button → Shortcut → WiCAN Auto-Key → Unlock Car Safely* (or *Car Emergency Panic*).
- **Lock Screen / Control Center (iOS 18+):** Add a Control Center / Lock Screen shortcut widget bound to **Unlock Car Safely** (`veh_unlock_safe`) or **Welcome Lights** (`veh_lights`).
- **Siri:** *"Hey Siri, unlock my car with WiCAN Auto-Key"*.

## 4b. How Walk-Up Auto-Unlock Works on iPhone (and Its Limits)
iOS gives apps no background timers, so the native guard is driven entirely by CoreBluetooth events:
- **Arming:** after you leave Bluetooth range of the car for at least the away cooldown (default 90 s), the next reconnect arms the guard. On iPhone "away" means *out of BLE range* (typically 20–60 m), which is stricter than Android's `-86 dBm` threshold.
- **Approach:** once armed and back in range, the phone stays connected and samples signal strength every 0.5 s. It unlocks (or posts Tap-to-Confirm) when the 3-sample average reaches the doorstep threshold on consecutive reads. Welcome lights fire once on the way in without interrupting the approach.
- **Lingering nearby:** if you stay in range for about 2 minutes without reaching the door (car parked by the house, for example), the guard disarms until you leave range again.
- **While near the car and not armed**, the iPhone holds an idle Bluetooth link to the WiCAN so it can tell when you walk away. A second phone cannot connect to the WiCAN during that time.
- **Do not force-quit the app** (swipe up in the app switcher): iOS will not relaunch a force-quit app for Bluetooth events, so walk-up stops until you open it again. Normal background suspension and reboots are fine.
- **Unlock Car Safely** (Siri, Action Button, Control Center) requires your iPhone to be unlocked. Lock, Welcome Lights and Panic still work from the Lock Screen.

## 5. Signing & Distribution (Avoid the 7-Day Free Apple ID Trap)
- **Free Apple ID sideloading:** Provisioning profiles expire every **7 days**, causing the app to silently refuse to launch until re-signed from a Mac. Do **not** rely on 7-day sideloading for a daily-driver car key.
- **Recommended (Apple Developer Program + TestFlight):** Archive in Xcode → Upload to **App Store Connect → TestFlight** → Invite the tester's Apple ID as an **Internal Tester**. TestFlight builds stay valid for **90 days**, update over-the-air with zero cables, and never require App Store public review.
- **Every TestFlight upload needs a new, higher build number** (App Store Connect rejects one it has seen). Build with `flutter build ipa --build-number=$(git rev-list --count HEAD)` from `main`, the same number the Android build uses. After installing an update, open the app once: the launch restarts the away clock (walk-up never arms from an update).

## 6. iOS Troubleshooting Reminders
- **After flashing a WiCAN PRO firmware update:** iOS caches GATT tables aggressively. If `FFF3`/`FFF4` stop responding, go to **iOS Settings → Bluetooth → (i) next to WiCAN → Forget This Device**, then re-pair inside the app.
- **Per-Phone UUIDs:** iOS assigns a random UUID to the WiCAN PRO per phone, so pair each iPhone directly inside the app rather than copying an Android MAC address.
