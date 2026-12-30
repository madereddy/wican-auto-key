# 2012–2017 Toyota Main Body ECU (`0x750`, Sub-ECU `0x40`)

Reference Berry scripts for pre-TNGA Toyota models sharing the `0x750` / `0x758` Main Body ECU diagnostic address (including 2015 Camry, 2015 Corolla, 2015 RAV4, and Prius platforms). **The 2015 Corolla LE is the primary target of this project.**

Always bench-verify each frame on your exact vehicle before enabling daily proximity unlock. **No Techstream?** Run `veh_probe_driver_door` (step 7), then if needed the gated `veh_probe_body` bit probe (step 8a) with a WiCAN CAN Monitor trace running.

## What is and isn't verified yet

| Item | Status |
| :--- | :--- |
| Berry API names (`can_tx`, `can_rx`, `uds`, `emit`, `sleep_ms`, `log`) | **Documented** in the WiCAN PRO Scripts reference (docs.meatpi.com). Provisioning compiles every script on the device (`POST /api/scripts/check`) before upload. |
| `uds()` reply format | **Documented:** positive answer as spaced hex without header (`41 0C 0B B8`), or `nil` with `uds_nrc` set: `< 0` no answer (ECM asleep), `>= 0` negative response. The interlock treats a negative response as unreadable and **fails closed**. Step 1 still logs the real reply. |
| `can_tx` needs the CAN interface in **Normal** mode with a proven bit rate | **Documented.** See *Required WiCAN settings* below. Read in the 6.0.0-beta.19 source: at a fixed bit rate WiCAN may talk after 0.3 s of silence, so a sleeping car is fine; `can_tx` returns `false` when it may not. Every script then logs `BLOCKED: nothing sent …` and the app never shows it as sent. `true` means the frame was queued, not that the car heard it. |
| Reading the body ECU's `0x758` replies | Uses `can_rx` (raw frames). `obd_isotp_rx` can't see them: they lead with the `0x58` address byte and WiCAN's ISO-TP receiver for scripts only knows normal addressing (beta.19 source). Not yet confirmed on the car. |
| Lock / unlock frames (`30 11 00 80` / `30 11 00 40`) | **Worked on a 2015 Corolla** (owner test, 2026-12-30). No CAN trace yet, so the manifest stays `unverified`. |
| Unlocking after a **key-fob lock** | **Does not work** on that Corolla: `30 11 00 40` and `30 11 00 20` do nothing until the car is unlocked with the fob, and an app lock on top does not help. The trunk frame still works. The driver-door frame was even answered `70` (accepted) without moving a door. Always lock with `veh_lock`. |
| Driver-door-only unlock frame (`30 11 00 20`) | **Worked on a 2015 Corolla** after an app lock (owner test, 2026-12-30); [published for a Prius Plug-in](https://priuschat.com/goto/post?id=1756198). `veh_unlock_safe` uses it. Untested on other cars and after a night asleep. |
| Trunk frame (`30 11 00 00 80`) | **Worked on a 2015 Corolla**, engine off (owner test, 2026-12-30). Published as the hatch frame in the same Prius post. |
| Headlights (`30 15 …`), horn (`30 06 …`) frames | **Unverified guesses.** |
| Body ECU response with ignition OFF / CAN asleep | Unlock worked 5 minutes after an app lock (2015 Corolla). Longer waits and overnight: **unknown.** |
| How long an active test stays on without a keep-alive | **Unknown.** It affects `LIGHTS_HOLD_MS`. |
| OEM alarm when unlocking over `0x750` while armed | That 2015 Corolla did not sound an alarm in an open-window test, neither after an app lock nor after a fob lock, so it seems to have none. A car **with** an alarm: **unknown**, and an app lock may not arm it. It's the critical step in `SAFETY_AND_CALIBRATION.md`. |
| Real door lock state (which body-ECU data byte reports it) | **Unknown.** Not in the bytes read from identifiers `0x01`–`0x30` on a 2015 Corolla. The app shows the last command it sent. Keep looking with step 8b. |

## Corolla bring-up order

Do these in order and stop at the first failure. Windows down, key fob in your pocket, car in Park.

1. **API probe (read-only).** Deploy with `python3 tools/provision_wican.py --vehicle toyota_2015_main_body --deploy-scripts --verify`, then run `veh_probe_api` twice from the app's Scripts sheet or WiCAN's web UI:
   - (a) about 10 minutes after locking the car (ECM asleep);
   - (b) with the engine idling.

   Every API line should say `present`. Run (b) should show the RPM reply format, and run (a) should show no reply.
2. **Interlock check, engine idling.** Run `veh_trunk`. The log must say `BLOCKED: engine running`, and the trunk must stay shut. Then run `veh_unlock_safe` while idling: it must also block.
3. **Phone-side 12 V check.** Run `python3 tools/ble_ping_test.py --path /api/battery` once with the engine off and once idling. WiCAN PRO answers `{"voltage": 12.6}`; idling should read about 13.8–14.4 V, which the app's 13.4 V interlock blocks. (`/api/status` has no voltage field.)
4. **Lock / unlock, car awake** (unlock with the fob first, just closed the door): `veh_lock`, then `veh_unlock`.
5. **Lock / unlock, car asleep** (about 10 minutes after locking with `veh_lock`, **not** the fob, and once after a whole night): `veh_unlock`. If the first press does nothing and a second works, the bus wake-up needs a longer gap.
6. **OEM alarm check.** Follow Phase 2 step 4 in [`SAFETY_AND_CALIBRATION.md`](../../SAFETY_AND_CALIBRATION.md). If the alarm sounds, stop: walk-up unlock is not safe to enable yet.
7. **Driver-door-only unlock, published frame.** Lock all doors with `veh_lock` (not the fob), stand at the driver door and run `veh_probe_driver_door`. Try every handle:
   - Only the driver door opened: lock the car, wait about 10 minutes and run it again (walk-up happens with the car asleep). If it works both times, skip step 8a: `veh_unlock_safe.be` already uses this frame.
   - Anything else (all doors, no door, `NEGATIVE` in the log): keep walk-up off and use step 8a.
8. **Lights timing.** Run `veh_lights` in the dark with the stalk OFF and AUTO. Time how long the lights actually stay on. If they go off before `LIGHTS_HOLD_MS`, the ECU drops the active test on its own and a keep-alive is needed.
8a. **Search for the driver-door bit (only if step 7 failed; no Techstream needed).** Use the gated bit probe `veh_probe_body.be`:
   - In WiCAN's web UI start **CAN Monitor → Trace** (filter `0x750`/`0x758`) so you keep the raw replies; use **Save CSV** afterwards.
   - Edit `veh_probe_body.be`: `ARMED = true`, `BYTE = 1`, `BIT = 0`. Upload it (`provision_wican.py --deploy-scripts`) and run it while you stand at the driver door with the fob. Note what the car did and the `0x758` reply in the log (`70 …` = accepted, `7F 30 xx` = refused).
   - Repeat for `BIT` 0–4 of `BYTE = 1` (5 is the step 7 frame; 6 and 7 are the known unlock-all/lock-all), then `BYTE = 2`, `BIT` 0–7. One bit per run fits the default 10 s budget; to sweep several per run, raise **Scripts → max runtime** and `COUNT` (about 2.7 s per bit).
   - Put the bit that unlocks only the driver door into `UNLOCK_FRAME` in `veh_unlock_safe.be`, and the one that pops the trunk into `veh_trunk.be`. Then set `ARMED = false` again and re-upload.
   - If you later get Techstream (Toyota TIS subscription), WiCAN PRO is itself a J2534 PassThru device: install MeatPi's J2534 driver, run *Main Body → Active Test → Door Lock*, and the driver log in `C:\Users\Public\Documents\WiCAN\` records every frame; `tools/parse_techstream_log.py` converts it.
8b. **Real lock state (read-only reads, no Techstream needed).** `veh_probe_lockstate.be` sends KWP `21 <LID>` (ReadDataByLocalIdentifier) to `0x750` for 48 local identifiers (`0x01`–`0x30`; `veh_probe_lockstate_31`, `_61`, `_91` and `_c1` read the next ranges) and logs every positive reply as `lockprobe 21 <LID>: <hex>`. It never sends an output-control (`30`) frame, but because it transmits on `0x750` it keeps the RPM/speed gate. Worst case about 8.3 s each.
   - Run it three times, engine off, standing at the car: doors locked with the **fob**, then unlocked with the fob, then locked again. The app's **Bring-Up Checklist** runs all five ranges for each of the three reads and compares them for you.
   - A byte that matches in both locked runs and differs in the unlocked run follows the lock state. Bytes that differ between the two locked runs are counters or sensors and are ignored.
   - Unverified on the car: which LIDs exist. A reply of up to 11 bytes is read whole; of a longer one only the first 3 data bytes are shown (the script declines the rest). Keep a **CAN Monitor** trace of `0x758` running to see full replies. While the trace runs, also watch for a broadcast frame that changes with the locks: a passive frame would be even better than polling.
   - Repeat the three reads once to confirm a candidate, then share the report. The app keeps showing "last command sent" until a confirmed byte is wired in.
9. **Driveway walk-up.** Do Phase 3 calibration in `SAFETY_AND_CALIBRATION.md`. Then test both phones: walk out of range, wait at least 90 s, and walk back.

Paste the logs from steps 1, 3, 5, 7, 8 and 8b into an issue or a chat with your coding agent; they decide the remaining script changes.

## Required WiCAN settings

Out of the box several of these are off. `python3 tools/provision_wican.py --verify` reads the CAN, sleep and Bluetooth settings and warns about wrong ones:

- **CAN interface: ON, Normal mode, bit rate fixed at 500 kbit/s.** Not Automatic: in Automatic WiCAN sends nothing until it hears traffic, and a parked Corolla's bus is quiet, so `can_tx` never goes out. Listen-only also blocks `can_tx`.
- **Scripts: enabled.** Default runtime budget 10 s is fine; leave **Exclusive bus** on.
- **BLE passkey changed from 123456.** With the factory passkey WiCAN keeps BLE off and answers every request 401.
- **Sleep.** WiCAN's radios are off while it sleeps, so walk-up can't work then. Defaults sleep below 13.1 V after 5 min, i.e. soon after you park. For walk-up, set the sleep voltage near **12.2 V** with the longest delay, 30 min (it still sleeps below 11.9 V for 5 min to protect the battery). Don't accept the voltage Quick Setup proposes: it is above resting, so walk-up would stop soon after parking. MeatPi advises disabling sleep only on a bench supply. Measure the awake current draw with the car parked before relying on this daily. Enter the sleep voltage you chose in the app too (tap the 12V card, then *WiCAN sleep voltage*) so its battery countdown matches.
- **One phone at a time.** While a phone is connected over BLE, WiCAN suspends its Wi-Fi and is invisible to other phones.

## Runtime budget

`tools/verify_berry_scripts.py` estimates worst-case runtime, assuming each `uds()` query times out after 1 s (the normal parked case). `veh_unlock_safe` is about 8.35 s against the 8.5 s limit, so `LIGHTS_HOLD_MS` is 4000. Once step 1 shows the real `uds()` timeout, `UDS_TIMEOUT_MS` in the linter can be tightened and the lights hold lengthened.

## Capability manifest

`vehicle.json` lists every script as `unverified` until a driveway test on a real car sets it to `verified` (with `verified_by`/`verified_on`). The app only allows walk-up unlock for `unverified` scripts after the owner confirms the driveway test. Run `python3 tools/sync_pack_manifests.py` after editing it.
