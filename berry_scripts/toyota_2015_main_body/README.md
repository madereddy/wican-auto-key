# 2012–2017 Toyota Main Body ECU (`0x750`, Sub-ECU `0x40`)

Reference Berry scripts for pre-TNGA Toyota models sharing the `0x750` / `0x758` Main Body ECU diagnostic address (including 2015 Camry, 2015 Corolla, 2015 RAV4, and Prius platforms). **The 2015 Corolla LE is the primary target of this project.**

Always bench-verify each frame on your exact vehicle using Techstream J2534 or WiCAN CAN Monitor (`tools/parse_techstream_log.py`) before enabling daily proximity unlock.

## What is and isn't verified yet

| Item | Status |
| :--- | :--- |
| Berry API names (`can_tx`, `uds`, `obd_claim`, `obd_isotp_rx`, `obd_release`, `emit`) | **Unverified.** Berry rejects unknown names at compile time, so one wrong name stops that whole script. Step 1 checks this. |
| `uds()` reply format (spaces, header, NRC) | **Unverified.** The RPM/Speed interlock now normalises the reply and **fails closed** on anything it can't read. Step 1 logs the real format. |
| Lock / unlock frames (`30 11 00 80` / `30 11 00 40`) | Community-known for this platform; confirm on the car. |
| Driver-door-only unlock frame | **Not captured.** `veh_unlock_safe` unlocks all doors until it is. |
| Trunk (`30 11 00 00 80`), headlights (`30 15 …`), horn (`30 06 …`) frames | **Unverified guesses.** |
| Body ECU response with ignition OFF / CAN asleep | **Unknown.** Scripts double-send to cover bus wake-up. |
| How long an active test stays on without a keep-alive | **Unknown.** It affects `LIGHTS_HOLD_MS`. |
| OEM alarm when unlocking over `0x750` while armed | **Unknown.** It's the critical step in `SAFETY_AND_CALIBRATION.md`. |

## Corolla bring-up order

Do these in order and stop at the first failure. Windows down, key fob in your pocket, car in Park.

1. **API probe (read-only).** Deploy with `python3 tools/provision_wican.py --vehicle toyota_2015_main_body --deploy-scripts --verify`, then run `veh_probe_api` twice from the app's Scripts sheet or WiCAN's web UI:
   - (a) about 10 minutes after locking the car with the fob (ECM asleep);
   - (b) with the engine idling.

   Every API line should say `present`. Run (b) should show the RPM reply format, and run (a) should show no reply.
2. **Interlock check, engine idling.** Run `veh_trunk`. The log must say `BLOCKED: engine running`, and the trunk must stay shut. Then run `veh_unlock_safe` while idling: it must also block.
3. **Phone-side 12 V check.** Run `python3 tools/ble_ping_test.py --path /api/status` once with the engine off and once idling. Confirm the JSON has one of `batt_voltage` / `vbatt` / `battery_voltage` / `voltage` / `vbat`. If not, the app's 13.4 V interlock silently does nothing, so report the real key name.
4. **Lock / unlock, car awake** (just closed the door): `veh_lock`, then `veh_unlock`.
5. **Lock / unlock, car asleep** (about 10 minutes after locking with the fob): `veh_unlock`. If the first press does nothing and a second works, the bus wake-up needs a longer gap.
6. **OEM alarm check.** Follow Phase 2 step 4 in [`SAFETY_AND_CALIBRATION.md`](../../SAFETY_AND_CALIBRATION.md). If the alarm sounds, stop: walk-up unlock is not safe to enable yet.
7. **Lights timing.** Run `veh_lights` in the dark with the stalk OFF and AUTO. Time how long the lights actually stay on. If they go off before `LIGHTS_HOLD_MS`, the ECU drops the active test on its own and a keep-alive is needed.
8. **Driver-door-only unlock.** Capture with Techstream (`Main Body → Active Test`), convert with `python3 tools/parse_techstream_log.py <log>`, and put the frame in `UNLOCK_FRAME` in `veh_unlock_safe.be`.
9. **Driveway walk-up.** Do Phase 3 calibration in `SAFETY_AND_CALIBRATION.md`. Then test both phones: walk out of range, wait at least 90 s, and walk back.

Paste the logs from steps 1, 3, 5 and 7 into an issue or a chat with your coding agent; they decide the remaining script changes.

## Runtime budget

`tools/verify_berry_scripts.py` estimates worst-case runtime, assuming each `uds()` query times out after 1 s (the normal parked case). `veh_unlock_safe` is about 8.35 s against the 8.5 s limit, so `LIGHTS_HOLD_MS` is 4000. Once step 1 shows the real `uds()` timeout, `UDS_TIMEOUT_MS` in the linter can be tightened and the lights hold lengthened.
