# First-Time Garage Setup Runbook (~20 Minutes)

Follow this sequence to flash, lock down, provision, and calibrate a **MeatPi WiCAN PRO (v6)** with **WiCAN Auto-Key**.

---

## Step 1: Before the WiCAN Arrives (No Hardware Needed)

**On your computer**
- [ ] Create the signing key: `python3 tools/setup_signing.py` (needs Java or Android Studio, and `gh auth login`). Back up the two files it names. Do this **before the first install**: an app signed with another key can't be updated later without uninstalling it.
- [ ] Get the signed APK: on the phone, open the repository's **Releases** page on GitHub and download the `.apk` from the newest alpha. No new release after a merge means a check failed or the signing secrets are missing (see the CI run). (Or build it: `cd flutter_app && flutter build apk --release`.)
- [ ] Optional: rehearse the computer upload against a simulated Corolla (needs git, make and a C compiler; Step 3 only needs the phone):
  ```bash
  tools/berry_sim/build_berry.sh
  python3 tools/mock_wican_server.py --port 18080 --token demo123 --sim-car toyota_2015_main_body &
  python3 tools/provision_wican.py --host http://127.0.0.1:18080 --token demo123 --vehicle toyota_2015_main_body --backup --deploy-scripts --verify
  ```
  It should end with *All 13 scripts verified*. Stop the server with `kill %1`.
- [ ] Download the newest WiCAN PRO `.bin` from [meatpiHQ/wican-fw releases](https://github.com/meatpiHQ/wican-fw/releases): the WiCAN's own Wi-Fi has no internet.
- [ ] Check that this computer or your phone can join a **WPA3** Wi-Fi network: the WiCAN's first setup accepts nothing older.

**In your password manager** (never in this repository)
- [ ] Wi-Fi password for the WiCAN (8–63 characters), admin password (8–64), and a 6-digit Bluetooth PIN that is not `123456`. Only Home Assistant needs an App Token as well.

**On each phone**
- [ ] Install the signed APK. Add your cars (**Vehicles → Add from Vehicle Presets**), delete the ones you don't own, and set nicknames and paint.
- [ ] Try **Setup → Practice Mode** (pretend car) and **Drive Cockpit → Demo**.
- [ ] **Setup → Backup & Restore → Save a backup.**
- [ ] **Android, a few days before the WiCAN arrives: try the background guard.** Open **Setup → Walk-up health**, fix any phone setting it marks, and tap **Start trial**. Nothing is sent to any car. Restart the phone once and swipe the app away once; the screen must still say *Running now*.
  - To test walking up too, tap **Pick a stand-in**: a plugged-in Bluetooth device near your front door, or a parked car that still sends Bluetooth Low Energy signals 10 minutes after it was switched off (many don't).
  - It passes after 48 hours with no gap over 5 minutes, unless Bluetooth was off. With a stand-in, also look for five homecomings logged as *Would have unlocked*, and none when you had not been away.

**Optional**
- [ ] Home Assistant: do Step 7 parts 1–3 now, except the App Token.
- [ ] Read [`SAFETY_AND_CALIBRATION.md`](SAFETY_AND_CALIBRATION.md) and your car's `berry_scripts/<pack>/README.md`. The driveway test needs the car, the key fob and about 30 minutes in daylight.

Everything from here on needs the WiCAN **plugged into the car**: it gets no power from USB-C.

---

## Step 2: WiCAN PRO v6 Firmware & Security Lockdown (5 min)
Based on MeatPi's own pages: [Security update](https://docs.meatpi.com/wican-pro/getting-started/security-update/), [Bluetooth LE](https://docs.meatpi.com/wican-pro/connectivity/bluetooth/), [Sleep and wake](https://docs.meatpi.com/wican-pro/power/sleep-and-wake/).

1. Plug the WiCAN PRO into the car's OBD-II port (USB-C does not power it) and look at its LED:
   - **Red, green, blue in turn** = waiting for first setup (new, factory reset, or updated from `v4.x`, which does not keep its settings). **No Wi-Fi network shows up yet; that is normal.**
     1. Hold the button for **5 seconds** until the LED turns sky blue, then let go.
     2. Join `WiCAN_…` with the password `@meatpi#` and open `http://192.168.0.10`. During setup it takes one device at a time and needs WPA3.
     3. Choose a new **Wi-Fi password** and an **admin password**, write both down, press **Continue**.
     4. Press the button **once, briefly** to store them (LED green, then it restarts). Setup closes after 10 minutes and stores nothing if you miss this.
     5. Join its Wi-Fi again with the new password and log in with the admin password.
   - **Steady cyan** = it already has its own Wi-Fi password and is on your network. Set the admin password if the page asks.
   - **No red/green/blue and no admin password?** It is probably on firmware older than `beta.19`: do step 2 first, then this step.
2. Confirm firmware is **`6.0.0-beta.19` or newer** (**System → Firmware update**; releases at `meatpiHQ/wican-fw`). After an update, look at the LED again.
3. **Settings:**
   - **Settings → WiFi:** Check `@meatpi#` is gone (keep **AP + Station** if using Home Assistant on home Wi-Fi).
   - **Settings → Bluetooth LE:** Turn **Enabled = ON**, **Bonding = ON**, **SC Only = ON**, and replace factory passkey `123456` with a private 6-digit PIN (WiCAN keeps Bluetooth off until you do). Write it down: the page does not show it again.
   - **App Token:** not needed for the phone or the upload. The page only lists and revokes tokens; for Home Assistant see [`home_assistant/README.md`](home_assistant/README.md).
   - **Power Saving:** Keep **Sleep = ON**, set **Sleep voltage ≈ `12.2 V`** and **Sleep after = 30 min** (the maximum). Don't keep the default `13.1 V`, or the voltage Quick Setup proposes: both are above a resting battery, so the WiCAN would sleep soon after you park and walk-up would stop. MeatPi advises turning sleep off only on a bench supply. Enter the same voltage in the app (12V card → *WiCAN sleep voltage*).
   - **Automate → Settings:** Pause AutoPID polling below `13.0 V` so vehicle modules sleep cleanly.
   - **Scripts → Settings:** Turn **Enabled = ON**; CAN interface set to **Normal mode, 500 kbps**.

---

## Step 3: Install the Scripts (2 min)
**From the phone:** pair first (Step 4, parts 1–3), then **Setup → Install Scripts → Compare with the WiCAN**, check the list and tap **Install**. Stay near the car until it says the scripts are installed and checked. This turns walk-up off until the driveway test is done again.

**Or from a computer** on the WiCAN's Wi-Fi, which also saves a backup of its state. Use the admin password. Pick your matching platform folder (`toyota_2015_main_body`, `honda_2015_micu`, `honda_2025_cgw`, or `toyota_2025_tnga`):
```bash
python3 tools/provision_wican.py \
  --host http://192.168.0.10 \
  --password 'YOUR_ADMIN_PASSWORD' \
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
2. **Open pairing:** press the WiCAN's button briefly (LED breathes blue). A new phone can pair for **5 minutes**, and pairing closes after each phone, so press it again for the second one. After three failed tries in a row WiCAN makes you wait; unplugging it ends the wait.
3. Add your vehicle from **Vehicles → Add from Vehicle Presets** (or custom), pair using your private 6-digit BLE PIN, and check off the security checklist.
4. Verify **Lock**, **Unlock**, **Lights**, and **Hold Trunk** (confirm `veh_trunk` blocks while idling in Park).
5. **OEM Armed-Alarm Check:** Lock **from the app** (after a fob lock a 2015 Corolla ignores the app's Unlock), wait 60 s, run `veh_unlock_safe`, and open the driver's door from outside. Confirm that it unlocked and the factory alarm stayed silent.
6. Run **Sensors & Health → Scan DTCs** (`veh_health_check`) and confirm zero new fault codes.
7. *(Optional — Driver-Door-Only Unlock):* On the Corolla, first run `veh_probe_driver_door` (pack README step 7). If it doesn't open only the driver door, capture **Main Body → Active Test → Driver Door Unlock** via Techstream J2534 and decode with:
   ```bash
   python3 tools/parse_techstream_log.py capture.log
   ```

---

## Step 5: Enable Live Sensors (AutoPID) (3 min)
1. With ignition ON, open WiCAN Web UI → **Automate → Parameters → Scan PIDs**.
2. Turn on **Automate → Settings → Enabled** and **Poll standard PIDs**, tick the rows to read (WiCAN calls them `EngineRPM`, `VehicleSpeed`, `EngineCoolantTemp`, …; `berry_scripts/toyota_2015_main_body/autopid_toyota_2015_reference.json` lists the PIDs) and click **Apply Configuration**.
3. For Toyota ATF/CVT temperature, test Custom PID `2182` (`7E0`/`7E8`) on a cold start and confirm it matches ambient temperature before saving.

---

## Step 6: Purse / Pocket RSSI Calibration (5 min)
1. Pair each driver's phone (WiCAN remembers up to **3 phones**; open pairing again for each one) and tap **Disable Android Battery Optimization** inside **Walk-Up Unlock**.
2. Stand right at the driver's door handle with the phone inside a purse or pocket → **Walk-Up Unlock → Measure Live → Set Here** (typically `-58` to `-66 dBm`).
3. Lock the car from the app, walk out of BLE range for **2 minutes** (> 90 s away-cooldown), then walk back to the door handle without touching the screen to confirm smooth automatic unlock.

---

## Step 7: Connect to Home Assistant (Optional, 5 min)
1. In HACS, install **`jay-oswald/ha-wican`** (newer than `2.0.0-beta3` for `6.0.0-beta.19+` auth support).
2. Copy `home_assistant/packages/wican_auto_key.yaml` to `/config/packages/` and copy `home_assistant/secrets.yaml.example` values into `/config/secrets.yaml`.
3. Paste `home_assistant/dashboards/wican_vehicles_lovelace.yaml` into a manual Lovelace dashboard card.
