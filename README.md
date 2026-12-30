# WiCAN Auto-Key (Multi-Vehicle Walk-Up BLE Remote & OBD-II Cockpit)

[![License: MPL-2.0](https://img.shields.io/badge/License-MPL_2.0-brightgreen.svg)](LICENSE)

A local-only, zero-cloud Flutter remote, proximity walk-up auto-unlock guard, and live OBD-II driving cockpit for the **MeatPi WiCAN PRO (v6 firmware)**—designed around a minimalist Tesla-inspired matte-obsidian interface and a standardized **Berry Script Contract**.

Includes starter vehicle templates for both **2015-era** and **2025-era** vehicles (2015 Camry, Corolla, RAV4, Civic, Accord; 2025 Civic, Accord, CR-V, Pilot, Camry, RAV4, Tacoma) plus custom vehicle creation.

---

## Key Features

### 1. Safety-First Walk-Up Auto-Unlock (Dark Parking Lots)
- **Tight Close-Range Trigger (`-62 dBm` default, ~3–6 ft):** Prevents early unlocking from across a parking lot. Includes a live **Purse / Pocket RSSI Calibration** tool to measure signal strength right at the driver's door handle.
- **Multi-Sample Confirmation:** 3-sample moving average + 3 consecutive hits reject RF reflection spikes.
- **Away-Cooldown Hysteresis (90 s default):** Auto-unlock only arms after the phone has been out of range (`<= -86 dBm` or unseen) for at least 90 seconds.
- **Welcome Lights & Driver-Door-Only Ready:** `veh_unlock_safe.be` turns on exterior headlights and supports optional 2-stage approach lighting (`-74 dBm` lights -> `-62 dBm` unlock) plus driver-door-only frames.
- **Defense-in-Depth Moving/Running Interlocks:** Phone checks 12V battery voltage (`>= 13.4 V` blocks unlock) AND WiCAN PRO Berry scripts check OBD-II RPM (`01 0C`) and Speed (`01 0D`) directly on the bus before actuating.
- **Two Trust Modes + Emergency Panic:** Switch between silent **Hands-Free Mode** and lock-screen **Tap-to-Confirm Mode**, with a quick **Panic** control (`veh_panic.be`) in the app and notification shade. The notification's **Unlock** asks you to unlock your phone first (Lock me in and Panic work from the lock screen).
- **12V drain tracker:** walk-up keeps the WiCAN awake while parked, so the app logs every 12 V reading it gets and shows the resting voltage, how fast it falls while parked, and roughly how many days until the WiCAN sleeps (tap the 12V card). It warns before the battery gets low.
- **Android Quick Settings tiles:** add *Lock car*, *Unlock car* and *Car panic* to the quick settings panel (edit the panel, drag them in). They work while the walk-up guard is on and pick the car the same way as the notification buttons. *Unlock car* asks you to unlock the phone first, and *Car panic* needs a second tap.
- **Encrypted Bonded BLE (`LE Secure Connections`):** Uses WiCAN PRO's `sc_only` bonding and disconnects ~250 ms after each command to return the radio to Wi-Fi/advertising.

- **Activity:** every lock, unlock and walk-up with its time, and the reason when one did not happen ("The engine was running", "You only got to about 6 ft").
- **Is my WiCAN ready?** One tap reads the CAN, sleep, Bluetooth and script settings and says what to change.
- **Install Scripts:** puts your car's scripts on its WiCAN over Bluetooth, no computer needed. It shows what would change first and checks every file afterwards.
- **Walk-up health (Android):** shows whether the background guard stayed alive on your phone, and runs a trial of it before the WiCAN arrives. The trial sends nothing to any car.
- **Practice Mode:** a pretend Corolla to lock, unlock and walk up to, before the WiCAN arrives. Nothing is sent to a real car.
- **Backup & Restore:** one file with your cars, calibration, settings and history, for a new phone or a reinstall. It holds no PIN, password or pairing.
- **Check Engine:** trouble codes in plain words, with the scan date and earlier codes.

### 2. Live Driving Cockpit & OBD-II Sensors
- **Tesla-Authentic Single-Scroll Home Screen:** No bottom tab bar—drag the 3D car to turn it, swipe from the screen edges (or tap the dots) to change vehicles, open its doors, hood and trunk in the 3D studio, long-press the 3–5 icon monochrome Quick Controls bar to customize, and open full-screen **Drive Cockpit** or **Sensors & Health** views.
- **Sweeping Digital Tachometer + Speedometer Cluster:** Animated RPM arc with redline zone, tabular MPH / km/h readout, Engine Load & Throttle bars, and automatic **2-column Landscape Dash Mode** (`>= 680 px`) with screen keep-awake (`wakelock_plus`).
- **Thermal Monitor Trio (with Rolling 60-Point Sparklines):** Coolant Temp (`01 05`), Engine Oil Temp (`01 5C`, shows `N/A` cleanly on engines without a thermistor), and Trans/CVT Fluid Temp (with automatic `SVC WINDOW` indicator for 35–45 °C checks).
- **Custom Thermal Alert Chimes, 0–60 Timer & Auto-Drive:** Configurable caution/critical alert ceilings with chimes & haptics, automatic 0–60 mph / 0–100 km/h stopwatch, trip computer + CSV export, and optional auto-switch to Drive mode on engine start.
- **Built-In Drive Simulator (`Demo`):** Test the full cockpit, gauges, 0–60 timer, and CSV export immediately before plugging into a vehicle.

### 3. Standardized 8-Script Berry Contract (Multi-Vehicle)
All vehicle-specific CAN/UDS logic lives on the WiCAN PRO. Every platform template implements the same 8 script names:

| Script Name | Trigger | Purpose |
| :--- | :--- | :--- |
| `veh_lock` | Quick Control: Lock | Locks all doors |
| `veh_unlock` | Quick Control: Unlock | Unlocks all doors (manual remote tap) |
| `veh_unlock_safe` | **Walk-Up Auto-Unlock** | OBD RPM/Speed gate + welcome lights + safe unlock |
| `veh_trunk` | Quick Control: Trunk / Tailgate (hold) | OBD RPM/Speed gate + trunk/tailgate release |
| `veh_lights` | Quick Control: Lights / Stage 1 Approach | Exterior welcome lights pulse (inside 10 s default budget) |
| `veh_horn` | Quick Control: Horn | Atomic 300 ms horn chirp |
| `veh_panic` | Quick Control / Notification: Panic | Atomic 5-cycle horn + headlights deterrent |
| `veh_health_check` | Sensors & Health: Scan DTCs | Read-only Mode 03 & Mode 07 trouble code scan |

---

## Quick Start

**No WiCAN yet?** Start with [Step 1 of the setup runbook](SETUP_RUNBOOK.md#step-1-before-the-wican-arrives-no-hardware-needed): everything you can do before it arrives.

1. **Initialize & Push Repository (with Flutter tests + Berry/HA linters):**
   ```bash
   chmod +x tools/init_repo.sh
   ./tools/init_repo.sh wican-auto-key --public
   ```
2. **Test Offline Against the Built-In Mock WiCAN PRO v6 Server:**
   ```bash
   python3 tools/mock_wican_server.py --port 18080 --token demo123 &
   python3 tools/provision_wican.py --host http://127.0.0.1:18080 --token demo123 --vehicle toyota_2015_main_body --backup --deploy-scripts --verify
   ```
   Add `--sim-car toyota_2015_main_body` (after `tools/berry_sim/build_berry.sh` once) and uploaded scripts really run, against a simulated car: `curl -X POST localhost:18080/sim/state -H 'Authorization: Bearer demo123' -d '{"power":"idling"}'`, run `veh_unlock_safe`, and `GET /sim/state` shows the doors stayed locked. `python3 tools/test_sim_car.py` runs the end-to-end suite.
3. **Provision Your WiCAN PRO & Calibrate in the Driveway:** Follow [`SETUP_RUNBOOK.md`](SETUP_RUNBOOK.md) and [`SAFETY_AND_CALIBRATION.md`](SAFETY_AND_CALIBRATION.md).
4. **iPhone (iOS) Build & Home Assistant Setup:** See [`IOS_SETUP.md`](IOS_SETUP.md) and [`home_assistant/README.md`](home_assistant/README.md).

---

## Updating the app

**Download:** every merge to `main` that passes CI is published under [Releases](https://github.com/madereddy/wican-auto-key/releases) as an alpha pre-release such as `v0.5.0-alpha.78`, with the APK attached. The last number is the Android version code, so a higher number is always newer.

Android installs a new APK over the old one (keeping paired cars, calibration and the battery log) only when **both APKs are signed with the same key** and the new **version code is not lower**. Otherwise it says *App not installed* and the only way forward is to uninstall, which wipes the app's data.

**Version code:** `android/app/build.gradle.kts` uses the git commit count of the checkout, so every newer build from `main` gets a higher number whether it is built on a laptop or by CI. Build the APKs you install from `main` (a long-lived branch can count more commits than a later `main`). An explicit higher `flutter build apk --build-number=N` still wins. Change `version:` in `pubspec.yaml` to start a new version; CI adds `-alpha.<version code>` to it for the `versionName`.

**Signing key (do this once, before the first install on a phone):** run `python3 tools/setup_signing.py` on your own computer. It creates the key, writes `key.properties` and saves the GitHub secrets (needs Java or Android Studio, and `gh auth login` once). It never replaces an existing key. Back up the two files it names.

Or by hand:

```bash
keytool -genkey -v -keystore ~/wican-upload-keystore.jks -keyalg RSA -keysize 2048 -validity 10000 -alias wican
```

Then create `flutter_app/android/key.properties` (gitignored, never commit it or the `.jks`):

```properties
storeFile=/home/you/wican-upload-keystore.jks
storePassword=...
keyAlias=wican
keyPassword=...
```

A relative `storeFile` is relative to `flutter_app/android/`. **Back the keystore and its passwords up** (password manager): without them no later APK can update the installed app. Without a key, `flutter build apk --release` still works but signs with that computer's debug key and prints a warning; such an APK only updates a copy built on the same computer. If the copy already on the phone was built on your computer, point `key.properties` at that computer's `~/.android/debug.keystore` (`storePassword=android`, `keyAlias=androiddebugkey`, `keyPassword=android`) to keep updating it without uninstalling, and back that file up.

**CI-built APKs:** add repository secrets `WICAN_UPLOAD_KEYSTORE_BASE64` (`base64 -w0 wican-upload-keystore.jks`), `WICAN_UPLOAD_KEYSTORE_PASSWORD`, `WICAN_UPLOAD_KEY_ALIAS` and `WICAN_UPLOAD_KEY_PASSWORD`. Without them the CI job warns *Debug-signed APK*: each run gets a new throwaway key, so its APK cannot update anything and no release is published. The job log prints the APK's version code and certificate SHA-256; it must match the one before.

**Moving an installed copy to the release key (one time):** **Setup → Backup & Restore → Save a backup** (to somewhere other than the phone), uninstall, install the release-signed APK, **Restore from a file**, then pair each WiCAN again, repeat the driveway test from [`SAFETY_AND_CALIBRATION.md`](SAFETY_AND_CALIBRATION.md) and turn walk-up back on (a restore always leaves it off).

**After an update:** on Android the walk-up guard restarts by itself (as after a reboot); every car starts in away-cooldown, so it never unlocks at the door just because the app was updated. On iPhone, open the app once after each update (TestFlight); the launch restarts the away clock. TestFlight refuses a build number it has seen, so build with `flutter build ipa --build-number=$(git rev-list --count HEAD)`.

---

## License
Licensed under the **Mozilla Public License 2.0 (`MPL-2.0`)**. See [`LICENSE`](LICENSE) and [`CONTRIBUTING.md`](CONTRIBUTING.md).

## Sharing a car's setup with another phone

Vehicles sheet → QR icon on a vehicle → **Share setup** (QR code, "Share as text", Copy). On the other phone, scan the QR with the system camera (opens `wicanautokey://import?p=wak1:…`) or use **Import setup** and paste the text. The importer always shows a preview and waits for **Add vehicle**; it then prompts you to pair the WiCAN.

The payload carries only name, subtitle, body style, paint, trunk label, pack info and proximity thresholds. It never carries BLE ids/names, RSSI/voltage, the security-hardened flag or any secret, and walk-up auto-unlock always arrives **disabled** — pair and calibrate on the new phone first. Thresholds are clamped on import (e.g. 3+ confirm samples, unlock threshold no looser than -45 dBm).
