# AGENTS.md — WiCAN Auto-Key Coding Agent Guide

This file provides architecture, invariants, safety rules, and workflows for AI coding agents and human contributors working continuously on `wican-auto-key`.

---

## 1. Mission & Core Architecture

**Primary Goal:** Local-only, zero-cloud proximity auto-unlock and vehicle remote for a **2015 Toyota Corolla LE** (designed primarily for safe hands-free dark-parking-lot vehicle access), architected to be **100% reusable across multiple vehicles** (starting with a **2025 Honda Pilot**).

### Two-Layer Separation of Concerns
1. **On-Device Berry Scripts (`berry_scripts/<vehicle>/`)** live on each car's **MeatPi WiCAN PRO (v6 firmware)**.
   - All vehicle-specific CAN IDs, extended ISO-TP sub-ECU bytes (`0x40` on Toyota `0x750`), UDS sessions, wake-up double-taps, horn/light timing, and OBD RPM/Speed safety gates live **strictly in Berry scripts**.
   - Every vehicle MUST implement the **Standard Berry Script Contract** (exact names without `.be`):
     - `veh_lock` — Lock all doors
     - `veh_unlock` — Unlock all doors (manual remote tap)
     - `veh_unlock_safe` — Dark-lot walk-up auto-unlock (OBD RPM/speed gate + welcome lights + driver-door-only unlock when captured)
     - `veh_trunk` — Pop trunk / power tailgate (OBD RPM/speed gate; requires long-press in UI)
     - `veh_lights` — Exterior welcome illumination (released cleanly within Berry runtime budget; keep it ~1 s, the walk-up unlock waits for it)
     - `veh_horn` — Momentary 300 ms chirp (atomic ON + OFF on WiCAN PRO)
     - `veh_panic` — Emergency deterrent (5 atomic horn + headlight cycles, ends OFF)
     - `veh_health_check` — Read-only OBD Mode 03 / Mode 07 DTC scan
     - `veh_info` — Read-only identity: logs `{"wican_auto_key_pack":"<pack>","contract":1}` (no `can_tx`/`uds(`)
   - Every pack also ships a **`vehicle.json` capability manifest** (schema 1): `support_tier` (`full`/`partial`/`telemetry_only`), `allowed_can_tx_ids`, `interlocked_scripts`, and a per-script status `verified` (proven on a real car) / `unverified` (real frames, not yet confirmed) / `placeholder` (does nothing) / `unsupported`. Never mark a script `verified` without `verified_by`/`verified_on`. `tools/sync_pack_manifests.py` copies manifests into `flutter_app/assets/packs/` and the scripts into `flutter_app/assets/pack_scripts/` (CI fails if stale): run it after every script or manifest change.
2. **Cross-Platform Flutter App (`flutter_app/`)** talks to any vehicle's WiCAN PRO over **HTTP-over-BLE** (`POST /api/scripts/run` with `{"name": "veh_*"}`).
   - **NEVER hardcode vehicle-specific CAN IDs or hex payloads in Flutter/Dart.** Add new vehicles via `VehicleProfile` and new `berry_scripts/<vehicle>/` folders.

---

## 2. Non-Negotiable Safety & Security Invariants

Do **NOT** weaken, bypass, or remove any of these invariants during refactors or feature additions:

1. **Dark-Lot Personal Safety:**
   - Default doorstep threshold stays tight (`-62 dBm`, ~3–6 ft) so doors never unlock from across a parking lot.
   - `ProximityEngine` MUST require a full **away-cooldown** (default 90 s at `<= -86 dBm` or unseen) before arming, and **multi-sample confirmation** (3-sample moving average + 3 consecutive hits) to reject RF reflection spikes.
   - Enabling proximity while standing near the car MUST start in `cooldownWaitingAway` (never fire immediately).
   - Keep **Tap-to-Confirm Mode** and **Hold-for-Panic (`veh_panic`)** first-class features.
   - Keep **Lock Me In** (one-tap lock offered after every unlock: home `LockMeInCard`, Android notification button, iOS `WICAN_LOCK_ME_IN` notification) and **Walk-Away Relock** first-class. `WalkAwayRelockGuard` (Dart) and the relock watch in `WicanIosProximityBridge.swift` must stay in step: arm only after an unlock actually succeeded, watch at most `walkAwayRelockWindowSeconds` (180 s), fire on the same 3-sample average + `requiredConfirmSamples` consecutive hits at a fade threshold clamped >= 8 dB below `unlockRssiDbm` (default -78 dBm, still inside BLE range so the lock can be delivered), fire once per unlock, cancel on any lock, never voltage-gate a lock, and warn ("may still be UNLOCKED") when the lock could not be delivered.
   - **Multi-Car Walk-Up Guard:** the guard watches EVERY paired car that has proximity enabled (household case: Corolla selected, she walks up to the Pilot). All safety state is **per vehicle id** and never shared: away-cooldown/away clock, `ProximityEngine`, `WalkAwayRelockGuard`, armed flag, RSSI windows, relock watch. A newly enabled car, or one whose WiCAN id changed, starts in away-cooldown (a NEW engine) without disturbing other cars. Android: `MultiVehicleProximityRouter` (pure Dart, `lib/services/multi_vehicle_proximity_router.dart`) owns routing/matching (by bonded address, else the stable `WiC_` name) over ONE shared FFF0 scan (budget invariant unchanged; `lowLatency` while ANY car is armed/approaching). Samples are fed to NO engine while our own GATT link to ANY WiCAN is open (radio and scan are shared); scripts stay on one serial queue. iOS: one `WicanVehicleLink` per car (pending connect per paired WiCAN; state restoration re-attaches each), the UIKit background-task window is ref-counted across cars. Only `ProximityCoordinator.syncVehicles(List<VehicleProfile>)` talks to the background guard; always pass the WHOLE list. Every background event (`script_triggered`, `proximity_status`, `lock_commanded`) carries `vehicleId`.
   - **Android Quick Settings tiles** (Lock car / Unlock car / Car panic, `android/app/src/main/kotlin/.../tiles/CarActionTileService.kt`) never talk to the car: they send flutter_foreground_task's own notification-button broadcast (`onNotificationButtonPressed` + `intentData` = `tile_lock`/`tile_unlock`/`tile_panic`), so the walk-up guard's handler, car rules, serial queue and link release apply unchanged. Unlock calls `unlockAndRun` (phone must be unlocked); Panic needs a second tap within 4 s; with the guard not running a tile only opens the app. `test/quick_tiles_test.dart` checks the Kotlin, manifest, Dart ids and the plugin source agree: re-check it when upgrading flutter_foreground_task.
   - **Unlock from the lock screen needs the phone unlocked:** the Android guard runs an Unlock button / tile press only when `WicanDeviceLock.isDeviceLocked()` (local plugin `flutter_app/packages/wican_device_lock`, `KeyguardManager.isDeviceLocked`, registered in the background isolate too) returns `false`; `true` or unknown (`null`) refuses it with a notification and sends nothing (`mayRunButtonPress`, `test/unlock_button_lock_screen_test.dart`). Lock me in and Panic stay available from the lock screen. iOS: the notification Unlock action has `.authenticationRequired`. Hands-free walk-up is unaffected (it is phone-possession by design).
   - **Which car do payload-less buttons/intents act on?** Android notification buttons and Quick Settings tiles (Lock car = *Lock me in*): *Lock me in* = most recently unlocked car still believed unlocked; *Unlock* = car with the newest pending tap-to-confirm request (valid 120 s), else strongest recently seen; *Panic* = strongest car seen in the last 30 s, else most recently unlocked, else most recently seen. iOS notifications put the car in `userInfo["vehicleId"]` (an unknown id does nothing, it never falls back to another car); iOS App Intents / Action Button use `resolveTargetLink`: freshest strongest RSSI, else the only live link, else (several live) the selected car, else the selected car (`selectedVehicleId` is passed in `configureProximity`).
2. **Capability manifests can never opt out of safety** (`tools/verify_berry_scripts.py`, applied to EVERY pack): `veh_unlock_safe` and `veh_trunk` always need the RPM/Speed interlock + `is_safe_to_actuate` (only an inert `placeholder`/`unsupported` script with no `can_tx(`/`uds(` is exempt); `placeholder`/`unsupported` scripts never contain `can_tx(`; `allowed_can_tx_ids` may only list `0x700`–`0x7FF` (a future B-CAN-tap pack needs a reviewed linter change, not just a manifest edit); raw 29-bit `can_tx` is never allowed; `veh_info` is read-only and must match the manifest's pack id/contract.
   - **Diagnostic-service policy** (same linter, rule 5b): `uds(`/`uds_ext(`/`obd_request(` requests must be literal (or a var / helper parameter that only holds literals). Read services (`01 02 03 06 07 09 0A 19 22 3E`) may go anywhere. Anything else actuates: only `10 01`/`10 03`, `2F`, `30`, `31`, and only to an id in `allowed_can_tx_ids` (11-bit) or `allowed_uds_ext_ids` (29-bit `0x18DA<target>F1`, never a protected module: engine, transmission, shift-by-wire, VSA/ABS, brake booster, EPS, SRS, radar, camera, gateway). Security access (`27`), writes (`2E`), resets, DTC clears, comm control, DTC setting and download/upload are never allowed. Diagnostic actuation counts as transmitting for the placeholder/extra-script/interlock rules, and `test_berry_behaviour.py` counts it as an actuation.
   - **Interlock entry points** (`_lib/obd_interlock.be`): `is_safe_to_actuate()` (11-bit `0x7E0` only, Toyota) and `is_safe_to_actuate_dual(tx29, rx29)` (11-bit AND 29-bit, e.g. `0x18DA10F1`/`0x18DAF110`) for cars that may answer OBD only on 29-bit ids; an 11-bit-only gate fails open on such a car.
   - **App enforcement** (`lib/services/capability_enforcement.dart`, pure + tested): `placeholder`/`unsupported` scripts are never offered or run; walk-up auto-unlock is allowed only when `veh_unlock_safe` is `verified`, or `unverified` AND the user confirmed the driveway test for that car (`VehicleProfile.drivewayTestConfirmed`); never on telemetry-only/unknown packs or after a `veh_info` identity mismatch. The dashboard MUST map every vehicle through `effectiveProximityProfile(...)` (not the raw profile) in `_syncProximity()` before `ProximityCoordinator.syncVehicles`. If `veh_panic` is unavailable, show the Emergency SOS note instead of a dead panic button.
   - **The Android guard only runs what the app listed:** `effectiveProximityProfile` also fills `proximity.guardScripts` (`guardRunnableScripts`: nothing unless walk-up is allowed; then the unlock script plus whichever of `veh_lock`, `veh_panic` and the welcome-lights script `gateScript` allows). The guard checks `guardMayRun` in `_enqueueScript`, before any BLE link: a placeholder/unsupported script is skipped with `guardSkipNotice` (Panic points at Emergency SOS; a skipped walk-away relock warns "may still be UNLOCKED"), never reported as sent. A missing list (stored profile, older build) runs nothing until the app re-syncs. Stored and shared profiles never carry the list. iOS ignores it so far (no Swift change). Tests: `test/guard_skip_placeholder_test.dart`, `test/vehicle_capabilities_test.dart`.
3. **Defense-in-Depth Moving/Running Interlocks:**
   - **Phone side:** Check 12V battery voltage via `GET /api/battery` (`{"voltage": 12.6}`; `/api/status` has no voltage) and abort auto-unlock if `>= 13.4 V` (alternator charging / engine running).
   - **WiCAN Berry side:** `veh_unlock_safe.be` and `veh_trunk.be` MUST check OBD-II RPM (`01 0C`) and Speed (`01 0D`) on `0x7E0`/`0x7E8` and abort if `RPM > 0` or `Speed > 0`.
   - **A declined run still answers HTTP 200.** Only `log()` lines reach the run output (`emit()` does not), so the interlock logs `BLOCKED: <reason>` and placeholder/unsupported scripts log `<name>: placeholder|unsupported ...` (linter rule 7). The app MUST classify every run with `ScriptRunResult.fromResponse` (`lib/services/script_run_result.dart`; Swift twin `WicanScriptRun` in `WicanBleFrameCodec.swift`) and record lock state only via `lockStateAfterRun`: a lock counts only when `done`; an unlock when `done` or `refused` (a `NEGATIVE` body-ECU answer: frames went out); a `blocked`/`failed` run never shows "sent", never records a lock state, never arms walk-away relock. **Answer lost after sending** (`unconfirmed`): when the whole request was written and then the answer timed out, the link dropped or the answer was broken (`WicanAnswerLostException` → `LinkAnswerLost`; Swift NSError code `WicanScriptRun.answerLostErrorCode` = 13), the WiCAN may have acted. An unconfirmed unlock IS recorded as an unlock (Lock Me In + walk-away relock) and never shows "sent"; an unconfirmed lock is NOT recorded as locked. A failure before the last frame was written stays `failed`. A 2xx answer that is not a JSON object with an `output` string (empty, cut off, plain text) is also `unconfirmed`, never `done` (a plain-text `BLOCKED` line still reads as blocked); the Swift twin and the HA `wican_run` template apply the same rule. Background `script_triggered` events carry the recorded `lockState`; the dashboard mirrors it and never re-derives it.
   - **`can_tx` can refuse:** it returns `false` when WiCAN may not transmit (CAN Interface off, listen-only, Automatic bit rate). Every actuating script MUST check it and log a line starting `BLOCKED` when its command never went out, never "sent" (`check_refused_tx` in `tools/test_berry_behaviour.py`; `*_can_off` recordings). `true` only means queued. Read Toyota `0x758` replies with `can_rx(0x758, ms)`: `obd_isotp_rx` drops them (leading `0x58` address byte), and the simulator models that.
   - **Foreground run path:** the dashboard and the bring-up wizard run every script through `VehicleCommandRunner` (`lib/services/vehicle_command_runner.dart`, pure Dart behind `WicanLink`/`CommandHost`): pre-gate, connect, `veh_info` identity check before the first actuation, gate again, run, classify, record lock state, and ALWAYS release the link `~250 ms` after the command (answer, 404/409, gate refusal or error) unless auto-disconnect is off or Drive/Sensors keeps it. Don't add a second run path in a screen. `test/vehicle_command_runner_test.dart` drives it with the sim-car recordings.
4. **Shared Berry helpers are generated; behaviour tests must pass:**
   - `compact_hex`, `obd_pid_value`, `is_safe_to_actuate` exist once, in `berry_scripts/_lib/obd_interlock.be`, and are inlined between `# >>> lib:obd_interlock` / `# <<< lib:obd_interlock` markers by `tools/build_berry_packs.py`. NEVER edit a generated region by hand (edit the lib, then rebuild); never hand-roll another copy of the interlock. Uploaded scripts stay standalone (WiCAN does not document importing user modules).
   - `tools/test_berry_behaviour.py` must pass for every pack: interlocked scripts fail closed (engine running, moving, NRC, unreadable reply send no frame) and transmit when the ECM is asleep; lights/horn end OFF; worst-case runtime <= 8.5 s; placeholders and read-only scripts never actuate. If a scenario fails, fix the script, never weaken the test. Folders starting with `_` are not packs and never ship in the app.
5. **Berry Runtime Budget Safety:**
   - WiCAN PRO's default Berry runtime budget is **10 seconds** (configurable up to 120 s). Any script that turns ON an active test (horn, headlights) MUST turn it OFF well inside the configured budget. `tools/verify_berry_scripts.py` enforces an estimated **worst-case** runtime of `<= 8.5 s` per script, counting `sleep_ms`, receive timeouts (`obd_isotp_rx`/`can_rx`/`obd_rx`), each `uds()` call as a 1 s timeout (the ECM is asleep when parked), loops, and helper-function calls.
6. **CAN Bus Safety:**
   - Confine Corolla active-test commands strictly to Main Body ECU `0x750` (sub-ECU `0x40`, Service `0x30`). Never transmit to powertrain/ABS/airbag/steering broadcast IDs (`0x000`–`0x6FF`).
   - `veh_probe_body.be` (body-ECU bit probe for finding frames without Techstream) MUST ship with `ARMED = false` and keep the RPM/speed gate; the linter enforces both.
   - `veh_probe_driver_door.be` sends the driver-door-only frame (`30 11 00 20`), interlocked; the owner confirmed it on a 2015 Corolla (2026-12-30). It counts as an unlock (Lock Me In + relock; Dart and Swift `isUnlockScript`). `veh_unlock_safe` sends the same frame and must never open the other doors; like the probe it repeats only when nothing answered (a second driver-door unlock may open every door on some cars).
   - **Fob lock:** after a KEY-FOB lock that Corolla ignores every unlock frame (it may still answer `70`) until a fob unlock. The manifest's optional `owner_note` says so; the Controls and Walk-Up sheets show it.
7. **Security & Secrets Hygiene:**
   - Never commit WiCAN v6 App Tokens, custom Wi-Fi passwords, private BLE passkeys, keystores, or `.env` files.
   - Keep the in-app reminder banner active until the user confirms factory BLE PIN (`123456`) and AP password (`@meatpi#`) were replaced.
   - On every connect the dashboard also reads the WiCAN's own Bluetooth security (`GET /api/ble`: 401 / `passkey_factory`, `secured`, `pairing_window_s`; `GET /api/settings/ble_manager`: `sc_only`, `bonding`) via `evaluateBleSecurity` (`lib/services/ble_security_check.dart`). A confirmed weakness keeps the banner up even when the checklist is ticked. Only named fields are read: the settings body may hold the passkey and is never logged, stored or shown.
   - `WicanBleHttpClient.connect` opens a link that dropped during setup once more (nothing was sent yet; not when the WiCAN refused while connected, after a failure slower than 8 s, or a `disconnect` meanwhile). Never retry once a request was written.
   - Always disconnect BLE shortly (~250 ms) after completing a command so WiCAN's shared 2.4 GHz radio returns to Wi-Fi/advertising.
     - **iOS walk-up exception:** while proximity is *enabled* on iPhone, `WicanIosProximityBridge` deliberately keeps an idle link (or a pending `connect`) to the WiCAN — it is the only background wake source iOS offers and the only way to prove the user left range. With proximity *disabled*, iOS releases the link ~250 ms after each command like everywhere else.
8. **iOS Away Proof (`WicanIosProximityBridge.swift`):**
   - The guard arms ONLY when a pending connect completes `>= awayCooldownSeconds` after the last disconnect (phone was genuinely out of BLE range). Never arm from a timer, and never let a self-initiated disconnect count as "away" (they are always followed by an immediate re-connect).
   - Enabling proximity, changing the paired WiCAN, a normal (non-restoration) launch and a Bluetooth power cycle MUST restart the away clock.
   - Disabling proximity MUST be persisted natively (`ProximityCoordinator` sends `enabled: false` via `configureProximity`) so CoreBluetooth State Restoration cannot silently re-arm it.
   - `UnlockCarSafelyIntent` MUST require device authentication (`authenticationPolicy = .requiresAuthentication` on iOS 17+, `isProtectedDataAvailable` guard on iOS 16).
9. **Android Link-RSSI Doorstep Proof (`lib/services/link_rssi_confirm.dart`):** the router may match an advert by its `WiC_` name alone (WiCAN rotates its private address), and a name is spoofable plain text (it is also the Wi-Fi SSID). So a hands-free walk-up unlock (`RouterActionKind.unlock`, `confirmLinkProximity: true`) reads RSSI 3 times on the bonded GATT link to the car it connected to and sends nothing unless >= 2 usable readings average at or above `unlockRssiDbm` (`confirmDoorstepOnLink`, fails closed). This is the same rule iOS already applies (link `readRSSI`). Button / tile presses, relock and lock are not gated. Tests: `test/link_rssi_confirm_test.dart`.
10. **HTTP-over-BLE response hardening (Dart `WicanBleHttpClient` + Swift `WicanVehicleLink`, keep in step):** a frame `len` above 4096 is a false sync (resync, never wait for it); an `RSP_BODY` before the `RSP` head, a second head, a body over 1 MiB, or `LAST` with fewer bytes than the head's `len` (WiCAN's stalled-download close) fails the request instead of reading as an answer.
11. **Android Scan Budget (`proximity_foreground_service.dart`):** Android 7+ silently drops scans from apps that call `startScan` more than 5 times per 30 s. Keep ONE long-running FFF0-filtered scan (`continuousUpdates: true`) sampled every 2 s (armed cars faster, see below), restart it at most once per 8 s, and never feed the engine samples while our own GATT link is open (WiCAN stops advertising while connected).
    - **Quick windows:** an armed car's fresh advert closes its window once it is 0.5 s old (`MultiVehicleProximityRouter.quickWindow`, the iOS `rssiSampleInterval`), so 3 confirmations take ~1.5 s, not 6 s. The 3-sample average, 3 hits and link-RSSI proof are unchanged. A quick tick never reports a car unseen and needs no settling time after a script; away-cooldown and walk-away relock keep the 2 s pace.
12. **Only observed absence counts as away (Dart):** silence counts only while a scan is really running (`_scanIsLive`; Android can end a scan late and silently), and adverts are never dropped for looking older (the phone's clock can be set back). `ProximityEngine` adds up away time from real samples, at most `maxAwayStep` (10 s) per sample, so a clock jump, a paused guard or a radio that was off never counts. A connected WiCAN stops advertising, which looks like "gone": on every sample the Android guard asks for all GATT-connected devices (`FlutterBluePlus.systemDevices`, links of ANY app or isolate), and `HeldLinkTracker` pauses sampling for every car while any WiCAN is connected or the answer fails. A car whose link was held for 30 s goes back to away-cooldown (`markAtCar`): the phone was at that car.
13. **The guard is one plugin-free unit:** every decision is in `WalkUpGuard` (`lib/services/walk_up_guard.dart`) behind `GuardRadio` / `GuardLink` / `GuardStore` / `GuardNotifier`; `proximity_foreground_service.dart` only wires the plugins. `test/walk_up_guard_test.dart` runs whole days and asserts the exact scripts sent: add a day there for every guard change. A failing notification, link or storage call must never end the script queue or the sampling.
14. **The walk-up trial never connects or sends:** `GuardTrial` runs the real engine against a stand-in device and only logs. It runs only while no car's walk-up is on (`trialMayRun`), its notification has no buttons, and it must never get a link or script name (`test/guard_trial_test.dart` checks the source).
15. **One car per command:** a foreground command reads `CommandHost.vehicle` once; gate, identity and lock state use that car's id (`vehicleById`, `capsFor`). The dashboard refuses switching, adding, importing and removing cars while busy (`_refuseWhileBusy`). Commands go ahead of sensor reads: `pauseTelemetry()` waits up to 1 s for a read, then aborts it (`TelemetryService.pause`, `WicanBleHttpClient.abortRequest`).

---

## 3. WiCAN PRO v6 Protocol & Platform Rules

### HTTP-over-BLE (Protocol v2 — `lib/protocol/wican_ble_http.dart`)
- **GATT UUIDs:** Service `0000fff0-...`, Out (notify/indicate) `0000fff3-...`, In (write) `0000fff4-...`.
- **Binary Framing:** 8-byte little-endian header: `magic=0x57 ('W')`, `ver=0x02`, `type` (`1=REQ, 2=REQ_BODY, 3=RSP, 4=RSP_BODY, 5=ABORT, 6=CREDIT`), `flags` (`bit0=LAST`, `bits4..7=counter mod 16`), `seq (uint16 LE)`, `len (uint16 LE)`.
- **Android vs. iOS Flow Control (CRITICAL):**
  - **Android:** Uses ATT-acknowledged indications (`forceIndications: true`) + `createBond()` + `mtu: 517`.
  - **iOS:** CoreBluetooth automatically selects **notifications** when both notify & indicate are offered. Therefore, iOS **MUST** run with `useNotifications: true` and send `CREDIT` frames (type `6`, `uint32 LE` cumulative bytes) every `4096` bytes during downloads, or WiCAN stalls after 16 KB and closes the stream after 30 s.
  - **iOS Connect Guards:** NEVER call `device.createBond()` or pass an explicit `mtu:` request on iOS (CoreBluetooth manages MTU and triggers the passkey prompt automatically on first encrypted GATT access).
- **Dependency Pinning:** Keep `flutter_blue_plus: 1.36.8` pinned (final pure BSD-3-Clause release; `2.0+` changed licensing and API signatures). This pin also holds `wakelock_plus` at `1.8.0`. `flutter_foreground_task` is on `11.x` (requires Flutter `>= 3.44`; CI pins the Flutter version).

### Platform Differences (Android vs. iPhone)
| Area | Android | iPhone (iOS) |
| :--- | :--- | :--- |
| **Background Proximity** | `flutter_foreground_task` (`connectedDevice` FGS) runs ONE continuous FFF0-filtered scan shared by all paired cars (`lowLatency` when any car is armed, `balanced` in cooldown) sampled every 2 s and routed per car by `MultiVehicleProximityRouter` | CoreBluetooth coalesces duplicate adverts in background (`AllowDuplicates` ignored) & throttles scans. Pure-Dart `flutter_blue_plus` listeners suspend. Needs **native Swift `CBCentralManager` + State Restoration** (one `WicanVehicleLink` + pending connect per paired car) (`UIBackgroundModes: bluetooth-central`) and pending-connect / `readRSSI()` or **App Intents / Control Center / Action Button** triggers. |
| **Device ID** | Hardware MAC address | Per-app, per-device random UUID (`CBPeripheral.identifier`) — cannot share paired IDs across phones. |
| **GATT Cache** | Reconnect after initial `createBond()` if `FFF3`/`FFF4` missing | Aggressively cached by iOS; after WiCAN firmware updates, user must **Forget This Device** in iOS Bluetooth Settings. |
| **Distribution** | Direct APK / `flutter run` | Free Apple ID expires every **7 days**. Use paid Apple Developer Program + **TestFlight** (90-day OTA builds) for reliable daily spouse use. |

---

## 4. Repository Map

```text
wican-auto-key/
├── AGENTS.md                                # You are here
├── README.md                                # Project overview & quick start
├── SAFETY_AND_CALIBRATION.md                # Driveway test, OEM alarm check & purse calibration
├── CONTRIBUTING.md                          # How to add a car, status honesty rules, evidence for `verified`
├── berry_scripts/
│   ├── _lib/obd_interlock.be                # SINGLE SOURCE of the shared OBD RPM/speed interlock helpers
│   ├── _template/                           # copy-ready starter pack (telemetry_only, all placeholders)
│   ├── README.md                            # WiCAN PRO v6 settings & Berry install guide
│   ├── <pack>/vehicle.json                  # Capability manifest + veh_info.be in every pack
│   ├── toyota_2015_main_body/                     # 2015 Corolla 0x750 scripts (with OBD RPM/speed interlocks)
│   └── honda_2025_cgw/                          # 2025 Pilot contract templates & CGW/B-CAN notes
├── .github/workflows/ci.yml                 # Automated Berry linter + Flutter analyze & test CI
├── IOS_SETUP.md                             # Xcode, Background Modes, App Intents & TestFlight guide
├── flutter_app/
│   ├── pubspec.yaml
│   ├── android/app/src/main/AndroidManifest.xml
│   ├── android/app/src/main/kotlin/.../tiles/CarActionTileService.kt # Quick Settings Lock/Unlock/Panic tiles
│   ├── packages/wican_device_lock/          # Local Android plugin: is the phone locked? (lock-screen Unlock) + low-12 V notification
│   ├── ios/
│   │   ├── Runner/
│   │   │   ├── AppDelegate.swift            # MethodChannel + EventChannel + Notification Actions
│   │   │   ├── WicanBleFrameCodec.swift     # Native Swift Protocol v2 + CREDIT codec
│   │   │   ├── WicanIosProximityBridge.swift# CoreBluetooth State Restoration + readRSSI() guard
│   │   │   ├── WicanAppIntents.swift        # Action Button, Lock Screen, Control Center & Siri
│   │   │   └── Info.plist.snippet.xml       # Required iOS Bluetooth & Background Mode keys
│   │   └── RunnerTests/
│   │       └── WicanBleFrameCodecTests.swift# Swift XCTests for Protocol v2 & CREDIT framing
│   ├── lib/
│   │   ├── main.dart
│   │   ├── models/vehicle_profile.dart
│   │   ├── protocol/wican_ble_http.dart     # Protocol v2 codec + cross-platform BLE client
│   │   ├── services/
│   │   │   ├── storage_service.dart
│   │   │   ├── capability_enforcement.dart  # Pure gates: script/walk-up/quick-control/panic rules
│   │   │   ├── capability_service.dart      # Loads bundled assets/packs manifests
│   │   │   ├── proximity_engine.dart        # Pure-Dart deterministic safety state machine
│   │   │   ├── walk_away_relock.dart        # Pure-Dart relock-after-unlock watcher
│   │   │   ├── battery_drain_tracker.dart   # Pure 12 V log + resting level / drain rate / days to WiCAN sleep
│   │   │   ├── background_battery_warning.dart # Pure: when the Android guard posts the low-12 V notification
│   │   │   ├── app_backup.dart              # Pure codec + restore plan + BackupService (section 18)
│   │   │   ├── activity_log.dart            # Pure: per-car history + the guard's activity buffer (section 17)
│   │   │   ├── walk_up_explainer.dart       # Pure: why a walk-up did not unlock
│   │   │   ├── signal_distance.dart         # Pure: dBm -> "about 4 ft" (text only, never a decision)
│   │   │   ├── ready_check.dart             # Pure: "Is my WiCAN ready?" rules (twin of settings_problems)
│   │   │   ├── script_installer.dart        # Pure: compare / install the pack's scripts over BLE (section 19)
│   │   │   ├── trouble_codes.dart           # Pure: veh_health_check output -> codes in plain words + scan log
│   │   │   ├── practice/practice_session.dart # Pure: pretend car behind the real runner, router and gates
│   │   │   ├── vehicle_command_runner.dart  # Foreground run path: gate/connect/identity/run/lock state/release (no UI)
│   │   │   ├── ble_wican_link.dart          # WicanLink over the real BLE client
│   │   │   ├── multi_vehicle_proximity_router.dart # Pure-Dart per-car routing for the multi-car Android guard
│   │   │   ├── walk_up_guard.dart           # The Android guard's decisions, plugin-free (simulated days in tests)
│   │   │   ├── proximity_foreground_service.dart # Android connectedDevice FGS: wires the plugins to WalkUpGuard
│   │   │   ├── held_link_tracker.dart       # Pure: a held BLE link pauses sampling / means "at the car"
│   │   │   ├── guard_health.dart            # Pure: 7-day record of whether the guard stayed alive
│   │   │   ├── guard_trial.dart             # Pure: walk-up trial against a stand-in, never sends
│   │   │   ├── ios_proximity_bridge.dart    # Dart MethodChannel/EventChannel wrapper for iOS
│   │   │   └── proximity_coordinator.dart   # Unified Android + iOS proximity router
│   │   └── ui/
│   │       ├── screens/vehicle_dashboard_screen.dart
│   │       ├── sheets/                      # Vehicle switcher, BLE pairing, Safety/Calibration, Scripts, Diagnostics
│   │       └── widgets/vehicle_silhouette.dart
│   └── test/
│       ├── proximity_engine_test.dart
│       ├── proximity_coordinator_test.dart
│       ├── multi_vehicle_proximity_router_test.dart
│       ├── storage_service_test.dart
│       ├── vehicle_profile_test.dart
│       ├── vehicle_silhouette_widget_test.dart
│       └── wican_ble_framing_test.dart
└── tools/
    ├── build_berry_packs.py                 # Inlines berry_scripts/_lib into scripts (--check in linter + CI)
    ├── test_berry_behaviour.py              # Runs every script in real Berry vs simulated WiCAN bindings
    ├── berry_sim/                           # prelude.be (WiCAN binding fakes) + build_berry.sh (pinned Berry v1.1.0)
    ├── setup_signing.py                     # Owner's computer only: signing key + GitHub secrets, never overwrites (+ test_setup_signing.py)
    ├── new_pack.py                          # Creates a pack from _template/ (+ test_new_pack.py)
    ├── sync_pack_manifests.py               # Copies berry_scripts/*/vehicle.json -> flutter_app/assets/packs/
    ├── parse_hds_log.py                     # Honda 29-bit i-HDS / CAN Monitor capture parser (+ --self-test)
    ├── gen_bringup_fixtures.py              # Real probe output -> flutter_app/test/fixtures (--check in CI)
    ├── sim_car.py                           # Simulated car: real scripts in the Berry sim change doors/trunk/lights/alarm
    ├── test_sim_car.py                      # End-to-end: mock WiCAN --sim-car + provision_wican + HA package
    ├── gen_sim_car_fixtures.py              # Recorded sim-car answers -> flutter_app/test/fixtures/sim_car_runs.json (--check in CI)
    ├── test_verify_berry_scripts.py         # Linter unit tests (fixture packs that must fail)
    ├── verify_berry_scripts.py              # Static safety & contract linter for Berry scripts
    ├── ble_ping_test.py                     # Laptop Python Bleak tester for WiCAN HTTP-over-BLE
    ├── gen_app_icons.py                     # Draws the app logo (Pillow): Android/iOS launcher icons, black splash screens, status-bar icon (ic_stat_wican), in-app assets/branding (test/app_branding_test.dart)
    └── init_repo.sh                 # Git init + Flutter scaffold + tests + gh private push
```

---

## 5. Development & Verification Commands

Run these checks before committing any change:

```bash
# 1. Berry script safety & contract linter (checks per-pack vehicle.json manifests, 9-script contract incl. veh_info, 10s budget, OBD interlocks)
python3 tools/verify_berry_scripts.py
python3 tools/build_berry_packs.py --check      # generated lib regions up to date
python3 tools/test_verify_berry_scripts.py && python3 tools/test_new_pack.py
python3 tools/sync_pack_manifests.py --check
tools/berry_sim/build_berry.sh                  # once: pinned upstream Berry into tools/berry_sim/.build (gitignored)
python3 tools/test_berry_behaviour.py           # behaviour tests in a real Berry interpreter
python3 tools/gen_bringup_fixtures.py --check && python3 tools/gen_sim_car_fixtures.py --check
python3 tools/test_sim_car.py                   # end-to-end against the simulated car (needs PyYAML for the HA part)

# 2. Flutter analyze + full Dart test suite (6 test files covering safety engine, coordinator, storage, framing, widgets)
cd flutter_app
flutter pub get
flutter analyze
flutter test
# Screenshots of every screen (phone unpaired/paired, tablet) as PNGs; plain `flutter test` only checks they open:
flutter test test/app_screens_test.dart --dart-define=SCREENSHOT_DIR=/tmp/shots

# 2. Laptop BLE sanity test (requires: pip install bleak)
python3 tools/ble_ping_test.py --path /api/info
python3 tools/ble_ping_test.py --run-script veh_lights
```

**When generating platform folders (`flutter create .`):**
- Always preserve `flutter_app/android/app/src/main/AndroidManifest.xml` (contains Android 12+ `neverForLocation` BLE flags and Android 14+ `FOREGROUND_SERVICE_CONNECTED_DEVICE` service declaration).
- For iOS, merge `flutter_app/ios/Runner/Info.plist.snippet.xml` into `flutter_app/ios/Runner/Info.plist` after running `flutter create . --platforms=ios`.

---

## 6. Current Roadmap / Next Milestones

1. **Corolla Driveway Verification (Hardware):**
   - Capture exact 2015 Corolla LE `0x750` frames via WiCAN PRO J2534 + Toyota Techstream (especially **Driver-Door-Only Unlock** for `veh_unlock_safe.be`).
   - Confirm OEM armed alarm stays silent when unlocking over `0x750`, and verify `veh_trunk.be` blocks while engine is idling.
2. **iOS Device Bring-Up & TestFlight (macOS / Xcode):**
   - Follow `IOS_SETUP.md` to generate the Xcode workspace, wire our Swift files into `Runner` & `RunnerTests`, run `xcodebuild test`, and push a 90-day TestFlight build to the iPhone.
3. **2025 Honda Pilot Bring-Up:**
   - No public lock/unlock frames exist for the 2023–2025 Pilot; Honda diagnostics are 29-bit (`0x18DA<target>F1`). Run the read-only `veh_probe_obd` (does the car answer 11-bit OBD? if not, the shared interlock would fail open) and `veh_probe_ecus` (find the body module), then capture i-HDS *Unit Output Control* over WiCAN J2534 (`berry_scripts/honda_2025_cgw/README.md`). Then `tools/parse_hds_log.py` turns the capture into `allowed_uds_ext_ids` + `uds_ext(...)` lines; interlocked scripts use `is_safe_to_actuate_dual(0x18DA10F1, 0x18DAF110)`.
4. **Optional Automated Testing / CI:**
   - Add a GitHub Actions workflow (`.github/workflows/flutter_test.yml`) to run `flutter analyze` and `flutter test` on every push.

---

## 7. Live Telemetry & Driving Cockpit Architecture (`v0.4.0+`)

- **Data Source:** Polls WiCAN PRO v6 `GET /api/autopid/data` every ~1.2 s while the `Drive` or `Sensors` tab is open (and checks `GET /api/autopid` + `GET /api/battery` every 5th cycle for pause reasons and 12V battery fallback).
- **WiCAN's own names** (`EngineRPM`, `VehicleSpeed`, … from `/api/autopid/std_table`) are matched first; a loose match never replaces them. The pause reason is under `stats` in `GET /api/autopid` (`autopidPauseReasonOf`).
- **Zero Hardcoded Vehicle Sensor Assumptions:** `TelemetryParser` normalizes common OBD-II / AutoPID keys into canonical sensors (`coolant_temp_c`, `oil_temp_c`, `cvt_temp_c`, `rpm`, `speed_kmh`, etc.) and automatically exposes any unknown/custom AutoPID keys under `SensorCategory.custom`.
- **2015 Toyota Corolla `2ZR-FE` Oil Temp Note:** Do NOT synthesize fake oil temperatures on the 2015 Corolla; `oil_temp_c` stays `null` (rendered as `N/A`) unless the car actually publishes PID `01 5C` or a custom oil temp parameter.
- **BLE Radio Courtesy:** Active telemetry polling automatically pauses before firing Berry scripts (`veh_*`) and stops when leaving the `Drive`/`Sensors` tabs so WiCAN PRO's shared 2.4 GHz radio returns cleanly to Wi-Fi/standby.

---

## 8. Tesla-Authentic UI & Drive Automation (`v0.5.0+`)

- **No Bottom Navigation Bar:** Follow the authentic Tesla mobile app pattern—pure `#000000` single-scroll home screen with swipeable multi-vehicle hero stage (`PageView`), customizable 4-or-5 monochrome Quick Controls (long-press to customize), and clean full-width vertical menu rows. On wide/landscape screens (`>= 720px`), switch to Tesla 4.62's split layout (left menu + right hero stage).
- **Drive Cockpit (`DriveCockpitTab`):** Automatically enables `ScreenWakelockService` (`wakelock_plus`) while mounted, switches into a zero-scroll 2-column **Landscape Dash** layout when `maxWidth >= 680`, embeds the **`AccelTimer`** (0–60 mph / 0–100 km/h), and chimes/vibrates via `ThermalAlertNotifier` against custom `DriveSettings` ceilings (30 s per-alert cooldown + mute button).
- **Auto-Switch on Engine Start (`EngineModeDetector`):** Automatically opens `DriveCockpit` after 2 consecutive running readings (`RPM > 400` or `>= 13.5 V`) and returns to the Tesla Home screen after 10 seconds at `0 RPM` / `< 13.0 V`.

---

## 9. Offline Preparation & First-Time Garage Setup Automation Tools (`v0.6.0+`)

- **`tools/provision_wican.py`**: Runs `verify_berry_scripts.py`, backs up WiCAN PRO state into gitignored `secrets/`, uploads all `veh_*.be` scripts using WiCAN v6 Bearer App Token / Basic auth, and verifies installation.
- `provision_wican.py --verify` also reads `/api/can`, `/api/sleep`, `/api/ble` and warns (`settings_problems`, pure) about settings that would break the car test; it never changes a setting.
- **`tools/mock_wican_server.py`**: Zero-dependency local mock of WiCAN PRO `6.0.0-beta.19` HTTP API for offline end-to-end testing without hardware.
- **`tools/parse_techstream_log.py`**: Parses Toyota Techstream J2534 (`00 00 07 50 ...`) and WiCAN CAN Monitor logs into verified `can_tx(0x750, false, ...)` Berry lines (`--self-test` verified in CI).
- **`tools/parse_hds_log.py`**: Parses Honda i-HDS J2534 (ISO15765) and raw CAN Monitor (ISO-TP reassembled) 29-bit captures into request/reply pairs, flags forbidden/protected traffic, and prints `allowed_uds_ext_ids` + `uds_ext(...)` lines for review (`--self-test` in CI). The real WiCAN J2534 log layout is still unconfirmed.
- **`SETUP_RUNBOOK.md`**: Step-by-step 20-minute arrival guide from firmware flash to purse calibration.

---

## 10. Home Assistant Package & Vehicle Appearance (`v0.7.0+`)

- **`home_assistant/packages/wican_auto_key.yaml`**: Drop-in HA package wiring all 8 standardized `veh_*` Berry scripts via `rest_command` (Bearer App Token auth via `!secret`; `POST /api/scripts/run` is synchronous, so the timeout exceeds the script budget) + low-12V battery and nighttime driveway welcome-lights automations. Pair with `jay-oswald/ha-wican` (> `2.0.0-beta3`) via HACS for local webhook telemetry (zero MQTT required).
- **HA reads every run's answer too:** only `script.wican_<car>_run_checked` calls a `rest_command` (with `response_variable: run` + `continue_on_error`); its `wican_run` template mirrors `ScriptRunResult` (404/409/401/other HTTP/`ok: false` failed, `BLOCKED` blocked, `veh_x: placeholder|unsupported` failed, `NEGATIVE` refused, a 2xx without the JSON `output` log `unconfirmed`). Non-`done` runs raise a persistent notification (never "sent"); every run fires `wican_auto_key_script_result`. `tools/test_sim_car.py` renders that template (Jinja2) against every `sim_car_runs.json` recording and live sim runs: when the app's rules change, change both.
- **`home_assistant/dashboards/wican_vehicles_lovelace.yaml`**: Built-in Lovelace card (no custom frontend plugins required).
- **Vehicle Editing & Paint Colors**: `showVehicleEditorDialog()` in `vehicle_switcher_sheet.dart` edits name, subtitle, body style, trunk label, and 6 metallic paint finishes while preserving `bleDeviceId`, `proximity`, and `securityHardened` invariants (covered by `vehicle_switcher_widget_test.dart`).
- **Nicknames** (`VehicleProfile.nickname`, cleaned by `cleanNickname`: trimmed, max 32 chars, blank = none): `displayName` (nickname, else the model `name`) is what every screen, the Android guard's notifications and the iOS payload's `name` (notifications only) show; the model stays in `name` (3D shape lookup, header subtitle). Adding a preset whose model is already in the list offers a nickname. The bring-up report always uses the model name, never the nickname (it is pasted into issues). Covered by `test/vehicle_nickname_test.dart`.
- **CI Verification**: `tools/verify_ha_yaml.py` validates all HA YAML files on every push in `.github/workflows/ci.yml`.

---

## 11. Tesla / Rivian Visual System & 3D Vehicles (`v0.8.0+`)

- **Design tokens:** `lib/ui/theme/app_theme.dart` (`AppColors`, `AppRadii`, `glassCardDecoration`, `buildAppTheme()`). Sheets inherit their surface/shape from the theme — don't hard-code sheet colours again.
- **Home:** `AmbientBackdrop` (time-of-day sky, status-tinted horizon glow), parallax multi-vehicle `PageView`, Rivian-style status rail (`StatusCard`: Doors / 12V / Walk-Up / Signal / Engine), grouped `MenuGroup` rows, floating `StatusToastPill` (auto-hides after 4 s).
- **Lock state is "last command sent", never a sensor:** `_lockedState` only changes after a successful `veh_lock` / `veh_unlock` / `veh_unlock_safe`. Don't present it as door feedback.
- **Controls sheet (`berry_scripts_sheet.dart`):** every row goes through `gateScript` (placeholder/unsupported/unknown-pack/identity-mismatch rows show *Not available* with no run button); `veh_trunk`, `veh_panic` and any non-contract script on the WiCAN need a full hold (`RunPillButton`), like the home bar. While every usable command is still `unverified`, one notice at the top replaces the chip on each row; the chips return as soon as statuses differ. Covered by `test/controls_sheet_test.dart`.
- **Every screen opens cleanly** (`test/app_screens_test.dart`): opens the real dashboard's home, sheets, Drive, Sensors, switcher and bring-up wizard (phone unpaired/paired, tablet) and fails on any error. Add a new screen or sheet there. It also runs on a 360x640 phone at 1.5x font size: sheets must scroll, and fixed heights must grow with the font (`StatusCard.railHeight`). With `--dart-define=SCREENSHOT_DIR=<dir>` it also writes PNGs (SDK Roboto + Material Icons); they are for looking at, never golden files.
- **Sheets:** start with `SheetHeader` / `SheetGrabber` (`lib/ui/widgets/sheet_chrome.dart`); accents come from `AppColors`, selected chips/segments are white-on-black (theme).
- **Removing a car** takes the switcher's overflow menu and a confirmation, keeps the car on screen selected, and clears that car's battery log and bring-up session.
- **Hold-to-confirm:** `HoldActionButton` fires `requireLongPress` actions (trunk, panic) only when the ring completes (~0.9 s); an early release sends nothing. Don't wrap quick controls in an ancestor `onLongPress` (it would win the gesture arena and cancel the hold).
- **3D vehicles (`lib/ui/widgets/car3d/`):** dependency-free software renderer (`Canvas.drawVertices`, depth-sorted, Gouraud-shaded). `CarShape.catalog` holds one procedurally lofted shape per built-in template, built from published exterior dimensions (simplified studio models, not OEM CAD); `CarShape.forVehicle()` falls back by name, then body style. Windshield and rear window are glass, roof and pillars paint (tested). Each shape also carries styling cues (`GrilleStyle`, Honda `chromeWing`, `roofRails`, `archCladding`) plus mirrors and a plate recess. `CarShowroomScreen` provides orbit/pinch/turntable, light preview and paint apply. Covered by `test/car3d_test.dart`.
- **Opening doors, hood and trunk (`car_openings.dart`):** `shape.build(CarOpenings(...))` swings panels cut out of the shell on `CarHinge`s and adds inner skins, rims, cabin, engine bay and load space; `CarOpenings.closed` returns the plain cached mesh. Showroom buttons only pose the model and send nothing. **The real car gives no door, hood or trunk feedback, so never pose the home-screen car from a sent command**; only the practice car (known state) does. Imported `.glb` models are one solid piece: the buttons are hidden.
- **Turning the home car:** a sideways drag in the middle of the hero stage (`dragZone`, 0.64 of the width with several cars, else all of it) turns it; the outer edges still swipe the `PageView`, and the page dots are tappable.
- **Real licensed models (optional):** drop a `.glb` into `flutter_app/assets/models/` and register it in `models.json` (see that folder's README). `gltf_loader.dart` (pure Dart, glTF 2.0 binary; no textures/Draco) orients, grounds, scales to the template's real length, maps material names to paint/glass/tire/chrome/lights, and decimates to `maxTriangles`. `CarModelRepository` + `VehicleCar3D` fall back to the procedural model when a file is missing or broken. Always fill `attribution`/`license` (shown in the showroom) and never commit a model whose license forbids redistribution. Covered by `test/gltf_loader_test.dart`.

## 12. Vehicle Setup Sharing (`lib/services/vehicle_share_codec.dart`)

- `wak1:` + base64url(gzip(JSON)) payload, also as `wicanautokey://import?p=…` deep link (Android intent-filter; iOS `CFBundleURLTypes` in `Info.plist.snippet.xml`; handled via `app_links` in the dashboard).
- Carries the nickname (`nick`, cleaned on import like a typed one). MUST NEVER include `bleDeviceId`, `bleDeviceName`, `lastRssi`, `lastVoltage`, `securityHardened` or any secret. Import ALWAYS forces `proximity.enabled = false`, clamps thresholds (>= 3 confirm samples, >= 60 s cooldown), validates script names as `veh_*`, and always goes through the preview/confirm dialog (never auto-import). No camera-scanning plugin (ML Kit is proprietary) — rely on the system camera + deep link. Covered by `test/vehicle_share_test.dart`.

## 13. Bring-Up Wizard (`lib/services/bringup/`, `lib/ui/screens/bringup_wizard_screen.dart`)

- Home → Setup → **Bring-Up Checklist**: the pack README's first-time-at-the-car steps, in order, per car. `bringupPlanFor(pack)` (pure Dart) holds the steps and the rules that read each probe's output; `BringupSession` (saved per vehicle id via `StorageService`) holds results, observations and notes; `buildBringupReport` makes the markdown report (copy / share). Keep plans in step with `berry_scripts/<pack>/README.md`.
- **Safety:** a step's condition (e.g. "Engine idling in Park") must be confirmed before EVERY run and is never remembered; once a `stopOnFail` step fails (interlock check, alarm, idling RPM/12 V), every later `actuates` step is locked. A yes/no "No" always fails a step, and never upgrades a failed rule. A step that runs an actuation contract script MUST be `actuates: true` with a condition (tested against the repo's scripts).
- **Gating:** wizard runs go through `gateBringupScript`: read-only probes named by the plan (`readOnlyProbe: true`, e.g. `veh_probe_obd`) may run on a telemetry-only pack ONLY after `veh_info` matched; everything else gets the normal `gateScript`. The identity step refreshes the cached `PackIdentity` like the automatic check; lock/unlock steps record the lock state like any other run. BLE link released ~250 ms after each run.
- **Report privacy:** the report never includes `bleDeviceId`, `bleDeviceName`, RSSI or secrets.
- **Real lock state (`veh_probe_lockstate`, both packs):** read-only reads (Toyota KWP `21 <LID>` on `0x750`, gated by the interlock because it uses `can_tx`; Honda `22 <DID>` via `uds_ext`, unconfigured until `BODY_TX` + DIDs come from bring-up). The wizard runs it locked / unlocked / locked again; the third step's `compareRule` (`compareWith` the first two) uses `diffLockProbe`: a byte equal in both locked reads and different unlocked is a candidate, bytes that changed between the locked reads are noise. Until a candidate is confirmed and wired in, `_lockedState` stays "last command sent".
- **Fixtures:** `test/fixtures/bringup_probe_outputs.json` is the REAL output of the pack scripts in the Berry simulator (`tools/gen_bringup_fixtures.py`; CI `--check`). When a probe's log text changes, regenerate it and fix the rule, never hand-edit the fixture.

## 14. Simulated Car End-to-End Tests (`tools/sim_car.py`)

- `mock_wican_server.py --sim-car <pack> [--preload]` runs uploaded scripts in the Berry simulator against a `SimCar` (power `asleep`/`awake`/`idling`/`moving`, doors, trunk, lights, horn, alarm, `alarm_on_can_unlock`, `obd_11bit`, `body_refuses`) and applies the frames the script really sent. Test-only routes `GET/POST /sim/state`, `POST /sim/fob` (same auth); `/api/battery` follows the car; one run at a time (409).
- Frame effects are modelled from the pack's own (unverified) layout, and the Corolla lock-state data the sim reports is invented: the simulator proves the app, scripts, provisioning and Home Assistant agree with each other, never that the real car behaves this way.
- `tools/test_sim_car.py` (CI): provision_wican deploys every pack; engine running/moving leaves the car untouched; lights/horn/panic end off; the alarm question; lock-state probe; placeholders inert; auth; every HA `rest_command` call runs a real script. `tools/gen_sim_car_fixtures.py` records real answers + what the car did into `flutter_app/test/fixtures/sim_car_runs.json`; `test/sim_car_e2e_test.dart` checks the app's reading of each one. When a script's output changes, regenerate (never hand-edit) and fix the app if a test fails.

## 15. 12 V Drain Tracker (`lib/services/battery_drain_tracker.dart`)

- Walk-up keeps the WiCAN awake while parked (sleep voltage ~12.2 V), which costs battery. Every 12 V reading the app already gets is logged per vehicle id (`StorageService.loadBatteryLog`): on connect, live telemetry (never simulated data), bring-up battery checks, and the Android walk-up guard's voltage interlock. The guard buffers its readings in `kStoreBatteryReadings` (it may run while the app is closed); the dashboard moves them into the log at start-up and on every guard event. Never add BLE traffic just to read the battery.
- `analyzeBattery` (pure, `test/battery_drain_tracker_test.dart`): >= 13.2 V is charging (not a rest reading); the parked period starts after the last charging reading; readings in the first 2 h after the engine stopped (surface charge) are left out of the drain rate; a rate needs >= 3 readings over >= 6 h. Levels at rest: good >= 12.45, fair >= 12.3, low below, critical < 12.0. Warn on low/critical, a drain >= 0.15 V/day, or WiCAN sleep expected within 3 days. The 12V status card opens `battery_health_sheet.dart`; the dashboard toasts once when the selected car's report turns into a warning.
- **WiCAN sleep voltage is per car** (`VehicleProfile.wicanSleepVolts`, default 12.2 V, clamped 11.9–13.5 V: the WiCAN always sleeps below 11.9 V). It is only the app's copy of the WiCAN's own setting (battery sheet → *WiCAN sleep voltage*); the app never writes it to the WiCAN. `analyzeBattery` gets it via `BatteryThresholds(wicanSleep: …)`: the countdown runs to it, "walk-up asleep" is judged against it, and a healthy battery resting below it (e.g. left at the 13.1 V default) gets a note to lower it. Persisted with the vehicle and carried in shared setups (`sleepV`, clamped on import).
- **Warning while the app is closed (Android):** after the guard's voltage interlock buffers a reading, it calls `_warnIfBatteryLow` (unawaited, serialized; never delays the unlock and never adds BLE traffic): stored log (`loadBatteryLog(id, fresh: true)`, the guard isolate must re-read prefs) + this car's buffered readings → `analyzeBattery` with the car's sleep voltage → `decideBackgroundBatteryWarning` (`lib/services/background_battery_warning.dart`, pure): warn on `report.warn`, not again for the same severity within 20 h (critical > low > draining/sleep soon; worse shows at once), memo kept while charging, cleared once healthy (`kStoreBatteryWarned`). Posted as its OWN notification (`WicanAlerts.showBatteryWarning`, channel `wican_battery`, in the local `wican_device_lock` plugin), never in place of the guard notification and its Lock me in button; not remembered when notifications are off. Tests: `test/background_battery_warning_test.dart`.
- iOS does not feed walk-up readings into the log or warn yet (no Swift change).


## 16. App Updates (`android/app/build.gradle.kts`, README "Updating the app")

- Android installs an APK over the old one only with the **same signing key** and a **versionCode that is not lower**; otherwise the user must uninstall and loses every car, calibration and battery log. Never go back to unconditional debug signing: release builds use `android/key.properties` or the `WICAN_UPLOAD_*` environment variables (CI: repository secrets), and fall back to the debug key only with a warning. Never commit a keystore, `key.properties` or a key password.
- `versionCode = max(pubspec build number, git commit count)`, so laptop and CI builds of `main` only go up. CI's APK job needs `fetch-depth: 0`. Each push to `main` publishes a GitHub pre-release `v<pubspec version>-alpha.<versionCode>` with the APK (`publish-alpha` in `ci.yml`), only when all checks passed and the APK has the real signing key. iOS/TestFlight builds pass `--build-number=$(git rev-list --count HEAD)`.
- Saved data must survive updates: never rename a `StorageService` key or a guard store key without reading the old one; new JSON fields get safe defaults (`fromJson` of the first build's data is tested). Saved cars are read one by one (`parseVehicleList`): an unreadable car costs only itself, the original text stays under `wican_vehicles_damaged_v1`, and after a failed read `saveVehicles` writes nothing.
- The Android guard restarts after an update (`autoRunOnMyPackageReplaced: true`, like `autoRunOnBoot`) from its stored config; every car starts in away-cooldown. Re-check the plugin's `RebootReceiver` when upgrading flutter_foreground_task.
- Tests: `test/app_update_test.dart`.

## 17. Activity, Ready Check, Trouble Codes, Practice Mode

- **Activity** (`activity_log.dart`, per vehicle id, 200 entries / 60 days): every run is recorded through `activityForRun` / `activityNotSent`. Titles say "Unlock **sent**", never "unlocked": the car gives no door feedback. Entries hold plain text only, never BLE ids, raw errors or script output. The Android guard buffers entries in `kStoreActivity` (it may run while the app is closed); the dashboard drains them at start-up, on resume, on every guard event and when the sheet opens. `ActivityLog.add` ignores exact repeats, so draining twice is harmless. `WalkUpExplainer` only observes the engine's evaluations; it must never influence an unlock. iOS records only what happens while the app runs.
- **Ready check** (`ready_check.dart`): reads `/api/can`, `/api/sleep`, `/api/ble`, `/api/scripts` through `VehicleCommandRunner.readPages`. It changes nothing on the WiCAN. Its rules are the twin of `settings_problems` in `tools/provision_wican.py`: change both. A page that could not be read is `unknown` and never counts as ready. The reported sleep voltage is copied into `VehicleProfile.wicanSleepVolts`.
- **Trouble codes** (`trouble_codes.dart`): a refused, cut or garbled answer is never "No trouble codes". Maker-specific codes get no guessed meaning. When the text `veh_health_check` prints changes, regenerate the fixtures and fix `parseHealthScan`.
- **Walk-up health** (`walk_up_health_sheet.dart`, Android only; `guard_health.dart`): the guard saves its record at most once a minute while it runs, and the screen shows running time, gaps, restarts and Bluetooth-off time for the last 24 h, the phone settings that can stop the guard, and the trial. Keys: `kStoreGuardHealth`, `kStoreGuardStoppedAt`, `kStoreGuardTrial`, `kStoreGuardTrialLog`. It is a record, never an input to an unlock.
- **Practice mode** (`practice/`, `practice_screen.dart`): MUST stay sealed off: no Bluetooth, plugin, `StorageService` or `ProximityCoordinator` import (tested), nothing saved, and the "pretend car" bar always visible. It runs the real runner, router and gates, so `test/practice_session_test.dart` checks its pretend answers against the sim-car recordings.
- **Distances, not dBm, in the UI:** use `approxDistance`. Show dBm only next to a live measurement during calibration. All thresholds and decisions stay in dBm.
- Removing a car also clears its activity and scans. Tests: `activity_log_test`, `walk_up_explainer_test`, `ready_check_test`, `trouble_codes_test`, `practice_session_test`.

## 18. Backup & Restore (`lib/services/app_backup.dart`, `backup_sheet.dart`)

- One JSON file (`kind: wican-auto-key-backup`, `v: 1`) with cars, drive settings and per-car history (battery, activity, scans, bring-up). Cars go through `VehicleShareCodec.toPayloadMap` / `profileFromMap`, so section 12's rules hold: no BLE ids/names or secrets, values clamped, walk-up OFF, driveway test and identity to be redone. Vehicle ids are kept so history matches. New per-car data must be added to `CarHistory`.
- `RestorePlan` never replaces a car that is paired on this phone, and drops only untouched starter cars. Restoring merges history (twice = once) and runs only after the preview is confirmed.
- Tests: `test/app_backup_test.dart`.

## 19. Install Scripts From the Phone (`lib/services/script_installer.dart`, `install_scripts_sheet.dart`)

- The phone twin of `provision_wican.py --deploy-scripts`: compare, show the list, compile ALL scripts (`/api/scripts/check`), upload, read each file back. It uses `VehicleCommandRunner.withLink`, so the link lifecycle and busy rules are those of every command. It writes only `/data/scripts/veh_*.be`, never a WiCAN setting, and runs no script but `veh_info`.
- **Order matters:** `beforeFirstWrite` (dashboard `_distrustScripts`) turns walk-up off, clears the driveway test and the cached identity BEFORE the first upload, and a failure there writes nothing. `veh_info` is uploaded last, so another car's identity blocks commands until the install is complete.
- A stopped install is reported as incomplete, never as installed; comparing and installing again writes only what is left. Another car's scripts are named before they are replaced.
- `WicanBleHttpClient._cleanupRefs` must cancel its listeners: the plugin's streams outlive a dropped link, and a leftover listener hands the next connection every frame twice (*Duplicate RSP head*).
- Tests: `test/script_installer_test.dart` runs the real client and runner against a WiCAN faked at the Bluetooth plugin (body counters, multi-frame uploads, link loss).
