# <PACK_ID> — starter pack

Created from `berry_scripts/_template/` (`python3 tools/new_pack.py <PACK_ID> ...`). Right now it is
`telemetry_only`: every actuation script is a **placeholder** that logs and transmits nothing, so the app
shows no lock/unlock for it and never auto-unlocks. Work down the list below, in order. Do not skip ahead.

## Bring-up order

1. **Read-only first.** With the car parked and a WiCAN PRO attached, look at the bus with the WiCAN **CAN
   Monitor** and run `veh_health_check` / `veh_info`. Nothing here transmits on the body bus. Confirm the
   bit rate, that OBD-II Mode 01 answers when the engine runs, and what the ECM does when the car sleeps
   (a parked car with the ECM asleep gives **no reply** — that is the normal "parked" signal the interlock uses).
2. **Find the frames without guessing.** Capture the body-control frames from a factory tool (e.g. a
   J2534 session or the car's own diagnostic tool) or from a published, reproducible source. Save the CAN
   Monitor CSV. `tools/parse_techstream_log.py` can turn Techstream-style logs into `can_tx(...)` lines.
   Never fuzz or replay unknown frames on a real car, and never transmit to ids below `0x700`.
3. **Interlock check with the engine idling — before any actuation frame is on the WiCAN.** Fill in
   `veh_unlock_safe.be` / `veh_trunk.be` (the interlock helpers are already inlined; only add your
   frames below them, keeping `is_safe_to_actuate()` before every `can_tx`). Start the engine in Park and
   run each script: it must log `BLOCKED: engine running` and move nothing. Then repeat at a
   standstill with the ignition ON (engine off), and with the car locked and asleep. Add every `can_tx`
   id to `allowed_can_tx_ids` (must be `0x700`–`0x7FF`).
4. **Alarm check.** Lock with the OEM fob, wait for the factory security light to arm (about 60 s), then run
   `veh_unlock`. The factory alarm must stay silent. If it sounds, do not enable walk-up unlock for this car.
   See `SAFETY_AND_CALIBRATION.md` Phase 2.
5. **Then the rest of the actuation:** lock, unlock, lights, horn, panic, trunk, one at a time, with the car
   in a safe place and a person watching. Every script that turns lights or the horn ON must turn them OFF
   itself, inside the 10 s Berry budget (the linter and the behaviour tests enforce an 8.5 s worst case).
   Name the frames `var LIGHTS_ON` / `var LIGHTS_OFF` (`HORN_ON` / `HORN_OFF`) so the tests can prove it.
6. **Declare honestly** in `vehicle.json` (below), then run all checks (`CONTRIBUTING.md`, "Running all checks").

## Statuses: placeholder → unverified → verified

Edit `capabilities.<script>.status` in `vehicle.json`:

| Status | Meaning | Rules |
| :--- | :--- | :--- |
| `placeholder` | Script only logs. | Must contain no `can_tx(`/`uds(` of its own. The app hides it. |
| `unsupported` | The car cannot do it. | Same as placeholder. |
| `unverified` | Real frames are in the script but nobody has confirmed them on a car (frames from a forum or log). | Use when you have not run it yourself on the car. Say where the frame came from in `notes`. |
| `verified` | Run on a real car and seen to work. | Needs `verified_by`, `verified_on` (date) and `firmware` (WiCAN firmware version), plus the evidence listed in `CONTRIBUTING.md`. |

Also update `support_tier` (`full`, `partial`, `telemetry_only`). The linter rejects a tier that overstates
the scripts. After any manifest change run `python3 tools/sync_pack_manifests.py` only if the pack should ship in
the app (it also needs a `VehicleTemplate`; see `CONTRIBUTING.md`).

## Files

| File | Notes |
| :--- | :--- |
| `vehicle.json` | Capability manifest (schema 1). Fill in `display_name`, `vehicles`, `allowed_can_tx_ids`. |
| `veh_unlock_safe.be`, `veh_trunk.be` | Contain a generated `lib:obd_interlock` region. Never edit between the markers; run `python3 tools/build_berry_packs.py` to refresh it. |
| `veh_info.be` | Prints this pack's id and contract number. Already correct; do not edit. |
| `veh_health_check.be` | Standard read-only OBD-II DTC scan; usually works unchanged. |
