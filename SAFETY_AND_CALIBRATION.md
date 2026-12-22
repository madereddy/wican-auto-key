# Dark-Lot Safety & Purse RSSI Calibration Checklist

Run through this checklist **once in your driveway** before turning on hands-free walk-up unlock for daily use.

---

## Phase 1: Security Lockdown (Required Before Daily Use)
- [ ] **Change WiCAN PRO BLE Passkey:** Replace factory `123456` with a private 6-digit PIN under **Settings → Bluetooth LE**.
- [ ] **Change WiCAN PRO AP Password:** Replace factory `@meatpi#` with a strong custom passphrase.
- [ ] **Verify LE Secure Connections:** Confirm `Bonding = ON` and `SC Only = ON` in WiCAN PRO BLE settings.
- [ ] **Check Battery Protection:** Confirm **Sleep = ON** with **Sleep voltage ≈ `12.2 V`** and **Sleep after = 30 min**, so BLE stays reachable while parked but a weak battery is protected, and **AutoPID Pause Polling** is set around `13.0 V`. WiCAN also sleeps below **11.9 V** whatever the settings say.
- [ ] **Mark Security Checklist Complete** in the app's BLE Pairing sheet to clear the default-passkey warning banner.

---

## Phase 2: Bench-Verify Toyota `0x750` Commands
With the car parked in the driveway, windows rolled down, and engine OFF:
1. Connect via the app's **Pair WiCAN PRO** sheet.
2. Tap **Lock** (`veh_lock`) → verify all doors lock.
3. Tap **Unlock** (`veh_unlock`) → verify doors unlock.
4. **Factory Alarm Check (Critical):**
   - Lock the vehicle using the **OEM Toyota key fob** and wait **60 seconds** for the factory security indicator to start blinking slowly (armed).
   - Tap **Unlock** in the app (`veh_unlock`).
   - Open the driver's door from the outside.
   - **Verify:** Does the factory horn alarm stay silent? If the alarm sounds, use Techstream J2534 or CAN Monitor to inspect whether the Main Body ECU needs a specific disarm/unlock identifier before enabling daily walk-up unlock.
5. **Welcome Lights Check:** Tap **Lights** (`veh_lights`) with the headlight stalk in `OFF` and in `AUTO` to confirm which stalk position illuminates exterior lights cleanly in the dark.
6. **Driver-Door-Only Check (Recommended Upgrade):**
   - Lock all doors with the fob, run `veh_probe_driver_door` and try every handle. It sends a frame published for a related Toyota and is unverified on the Corolla.
   - If more than the driver door opens, or nothing does: in Toyota Techstream (`Main Body → Active Test → Door Lock / Unlock`), log the J2534 frames while triggering **Driver Door Unlock** vs **All Doors Unlock**.
   - Only once a frame is confirmed on your car, update `veh_unlock_safe.be` with it so approaching in a dark lot keeps passenger doors locked.

---

## Phase 3: Purse RSSI Calibration (Do This With the Driver's Actual Phone & Purse/Pocket)
Body blocking and purse liners (especially metallic clasps or RFID-blocking wallets) can attenuate 2.4 GHz BLE by **8–15 dBm**. Always calibrate with the phone placed where it is normally carried:

1. Open the app → tap **Walk-Up Safety & Proximity**.
2. Keep the car parked, ignition OFF, doors closed.
3. Stand **15 feet away** with the phone in a purse or pocket and read the live **RSSI Meter** (typically `-78` to `-88 dBm`).
4. Stand **10 feet away** (optional Stage 1 Welcome Lights distance) → note the RSSI (typically `-70` to `-76 dBm`).
5. Stand **right at the driver's door handle (2–4 feet)** with the phone in a purse or pocket → tap **"Set Doorstep Threshold Here"** (typically `-58` to `-66 dBm`).
6. Subtract `2 dBm` margin if it feels slightly sluggish, or raise by `2 dBm` if it unlocks too early.

---

## Phase 4: Android Background Reliability Setup (One-Time)
Android OEMs aggressively kill background BLE scanners unless exempted:
1. Allow **Nearby Devices** (`BLUETOOTH_SCAN` + `BLUETOOTH_CONNECT`) and **Notifications**.
2. Tap **Disable Battery Optimization** inside the app's **Walk-Up Safety** sheet (select *Unrestricted* for this app).
3. On Samsung / Pixel / OnePlus phones, verify the app is not placed in *Deep Sleeping Apps*.
4. Leave **Auto-Unlock Armed** switched ON — you'll see a quiet persistent notification (`WiCAN Auto-Key • Armed`) with quick **Unlock** and **Panic** buttons.

---

## Phase 5: Real-World Walk-Away & Walk-Up Dry Run
1. Lock the car and walk inside the house (out of BLE range) for **2 full minutes** (exceeding the 90-second away-cooldown).
2. Confirm the notification status reads **`Armed (Away)`**.
3. Walk back to the driver's door with the phone inside a purse or pocket without touching the screen.
4. Confirm:
   - *(If Stage 1 enabled)* Headlights turn on around ~10–15 ft.
   - Door unlocks within ~1.5–2 seconds of reaching the driver's door handle.
   - Phone disconnects BLE cleanly immediately after.
   - Walking away again does **not** re-trigger unlock.

## Phase 6: Lock Me In & Walk-Away Relock Check
Both are on by default (**Safety & Proximity** sheet → *"Lock Me In" Button After Unlock* and *Relock If I Walk Away*). Relock only runs while the walk-up guard is enabled, because it reuses the guard's Bluetooth scan / held link.
1. **Lock me in:** walk up until the doors unlock, get in and close the door. The home screen shows a big **Lock me in** card, and the notification (Android) / a lock-screen notification (iPhone) offers **Lock me in**. Tap it: doors lock and the prompt disappears.
2. **Turned back:** walk up until the doors unlock, then *don't* open the door: turn around and walk back toward the house at normal pace. Within ~10–40 ft the car should lock again and the notification should say so.
3. **No false relock at the door:** unlock, then stand at the driver's door for 30 s with the phone in the purse, turning and bending as you would loading bags. The car must stay unlocked. If it relocks, lower *walk-away relock threshold* (more negative, e.g. `-82 dBm`).
4. **Too late warning:** unlock, then run or drive the phone quickly out of range. If the lock could not be delivered, you get a **"may still be UNLOCKED"** notification. Lock it once you are back in range.
5. **Sitting in the car:** unlock, get in and sit for 3+ minutes without locking. Nothing should happen (the watch expires after the window; default 3 min).

Locking is the fail-safe direction: a false relock while you sit in the car just locks you in, and one at the door costs a tap on Unlock. Note the car's own crank can briefly drop the WiCAN link; on iPhone that may show the "may still be UNLOCKED" warning while you are already inside. Lock from the app to clear it.
