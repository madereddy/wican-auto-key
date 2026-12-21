# First-Time Garage Setup Runbook (~20 Minutes)

Follow this sequence to flash, lock down, provision, and calibrate a **MeatPi WiCAN PRO (v6)** with **WiCAN Auto-Key**.

---

## Step 1: Build & Test Locally (No Hardware Required)
```bash
chmod +x tools/init_repo.sh
./tools/init_repo.sh wican-auto-key --public
```
- **Before the first install on a phone**, create the release signing key and `flutter_app/android/key.properties` (README → *Updating the app*), and back the keystore up. An APK signed with any other key can never update that install without wiping it.
- Build the Android release APK (`cd flutter_app && flutter build apk --release`) and test **Drive Cockpit → Demo** immediately.
- Test the provisioning script offline against the included mock server:
  ```bash
  python3 tools/mock_wican_server.py --port 18080 --token demo123 &
  python3 tools/provision_wican.py --host http://127.0.0.1:18080 --token demo123 --vehicle toyota_2015_main_body --backup --deploy-scripts --verify
  ```

---

## Step 2: WiCAN PRO v6 Firmware & Security Lockdown (5 min)
1. Power the WiCAN PRO (OBD-II port or USB-C) and connect to its Wi-Fi AP (`http://192.168.0.10`).
2. Confirm firmware is **`6.0.0-beta.19` or newer** (`meatpiHQ/wican-fw`). Note: upgrading from `v4.x` resets config due to the new partition layout.
3. **Lock down factory defaults immediately:**
   - **Settings → WiFi:** Replace `@meatpi#` with a strong custom AP password (keep **AP + Station** if using Home Assistant on home Wi-Fi).
   - **Settings → Bluetooth LE:** Turn **Enabled = ON**, **Bonding = ON**, **SC Only = ON**, and replace factory passkey `123456` with a private 6-digit PIN.
   - **Settings → Web server → App tokens:** Generate an App Token (required on `6.0.0-beta.19+`).
   - **Power Saving:** Turn **Sleep = OFF** (relies on WiCAN's `11.9 V` hard floor); under **Automate → Settings**, pause AutoPID polling below `13.0 V` so vehicle modules sleep cleanly.
   - **Scripts → Settings:** Turn **Enabled = ON**; CAN interface set to **Normal mode, 500 kbps**.

---

## Step 3: One-Command Berry Script Upload & Backup (2 min)
Pick your matching platform folder (`toyota_2015_main_body`, `honda_2015_micu`, `honda_2025_cgw`, or `toyota_2025_tnga`):
```bash
python3 tools/provision_wican.py \
  --host http://192.168.0.10 \
  --token YOUR_APP_TOKEN \
  --vehicle toyota_2015_main_body \
  --backup \
  --deploy-scripts \
  --verify
```

---

## Step 4: Driveway Verification & OEM Alarm Check (5 min)
With the vehicle parked, parking brake set, and driver's window rolled down:

> **Easiest:** open **Home → Setup → Bring-Up Checklist** in the app. It runs these checks (and the pack README's probes) in order, reads each result, locks anything that can move the car once a safety check fails, and gives you one report to paste into an issue or chat. 2023–2025 Honda/Pilot owners: the checklist is read-only and ends with the i-HDS capture (`python3 tools/parse_hds_log.py capture.log`).

1. **Disconnect your laptop from WiCAN's Wi-Fi AP** so BLE starts advertising (`FFF0`).
2. Add your vehicle from **Vehicles → Add from Vehicle Presets** (or custom), pair using your private 6-digit BLE PIN, and check off the security checklist.
3. Verify **Lock**, **Unlock**, **Lights**, and **Hold Trunk** (confirm `veh_trunk` blocks while idling in Park).
4. **OEM Armed-Alarm Check:** Lock with the factory key fob, wait 60 s until the security LED blinks slowly, run `veh_unlock_safe`, and open the driver's door from outside—confirm the factory alarm stays silent.
5. Run **Sensors & Health → Scan DTCs** (`veh_health_check`) and confirm zero new fault codes.
6. *(Optional — Driver-Door-Only Unlock):* Capture **Main Body → Active Test → Driver Door Unlock** via Techstream J2534 and decode with:
   ```bash
   python3 tools/parse_techstream_log.py capture.log
   ```

---

## Step 5: Enable Live Sensors (AutoPID) (3 min)
1. With ignition ON, open WiCAN Web UI → **Automate → Parameters → Scan PIDs**.
2. Enable the standard PIDs listed in `berry_scripts/toyota_2015_main_body/autopid_toyota_2015_reference.json` and click **Apply Configuration**.
3. For Toyota ATF/CVT temperature, test Custom PID `2182` (`7E0`/`7E8`) on a cold start and confirm it matches ambient temperature before saving.

---

## Step 6: Purse / Pocket RSSI Calibration (5 min)
1. Pair each driver's phone (WiCAN supports up to **3 bonded phones**) and tap **Disable Android Battery Optimization** inside **Walk-Up Unlock**.
2. Stand right at the driver's door handle with the phone inside a purse or pocket → **Walk-Up Unlock → Measure Live → Set Here** (typically `-58` to `-66 dBm`).
3. Lock the car, walk out of BLE range for **2 minutes** (> 90 s away-cooldown), then walk back to the door handle without touching the screen to confirm smooth automatic unlock.

---

## Step 7: Connect to Home Assistant (Optional, 5 min)
1. In HACS, install **`jay-oswald/ha-wican`** (newer than `2.0.0-beta3` for `6.0.0-beta.19+` auth support).
2. Copy `home_assistant/packages/wican_auto_key.yaml` to `/config/packages/` and copy `home_assistant/secrets.yaml.example` values into `/config/secrets.yaml`.
3. Paste `home_assistant/dashboards/wican_vehicles_lovelace.yaml` into a manual Lovelace dashboard card.
