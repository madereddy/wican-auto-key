# Contributing to WiCAN Auto-Key

Contributions are welcome—especially verified vehicle Berry script profiles, AutoPID sensor presets, iOS CoreBluetooth improvements, and UI polish.

## License (MPL-2.0)
This project is licensed under the **Mozilla Public License 2.0 (`MPL-2.0`)**.
- All contributions submitted via Pull Request are licensed under `MPL-2.0`.
- Include the SPDX header (`// SPDX-License-Identifier: MPL-2.0` or `# SPDX-License-Identifier: MPL-2.0`) at the top of any new source files.
- Never commit personal secrets, WiCAN App Tokens, home LAN IPs, BLE MAC addresses, or real VINs.

## Adding a car

WiCAN Auto-Key keeps the mobile app **vehicle-agnostic**: all CAN/UDS logic lives in Berry scripts on the WiCAN PRO, in a *pack* under `berry_scripts/<pack_id>/`.

1. **Start from the template.** `python3 tools/new_pack.py honda_2020_bcan --make Honda --model Accord --years 2018-2022` copies `berry_scripts/_template/`, fills in the ids, regenerates the shared interlock and runs the linter. The new pack is `telemetry_only` with every actuation script a placeholder. (Pack ids are `<make>_<years>_<platform>`, lowercase.)
2. **Follow the bring-up order in the new pack's `README.md`:** read-only probing, interlock check with the engine idling, OEM alarm check, only then actuation.
3. **Describe what is true in `vehicle.json`** (see "Honesty rules") and list every CAN id you transmit on in `allowed_can_tx_ids` (`0x700`–`0x7FF` only).
4. **Run all checks** (below).
5. **To ship the pack in the app**, run `python3 tools/sync_pack_manifests.py` (copies the manifest into `flutter_app/assets/packs/` and the scripts into `flutter_app/assets/pack_scripts/`; run it again after every script change) and add a `VehicleTemplate` for it in `flutter_app/lib/models/vehicle_profile.dart` (copy an existing one; its `pack` id must equal the folder name). Then run the Flutter checks. A pack without a `VehicleTemplate` is still usable by Home Assistant or a laptop, just not selectable in the app. Never add `_template` or `_lib` to the app.

The nine contract scripts are `veh_lock`, `veh_unlock`, `veh_unlock_safe`, `veh_trunk`, `veh_lights`, `veh_horn`, `veh_panic`, `veh_health_check`, `veh_info`. Optional extras (`veh_probe_*`) that transmit must be listed in `interlocked_scripts`.

### Compatibility tiers

`full` (every actuation script has real frames), `partial` (some), `telemetry_only` (none; OBD data and DTC scans only). Many 2020+ cars have a secure gateway between the OBD port and the body networks and may only ever be `telemetry_only` through the OBD port; that is a perfectly good, honest pack. Details in `berry_scripts/README.md`.

### Honesty rules for statuses

People rely on this app to get into a car in the dark. A capability status is a safety claim.

- `placeholder` / `unsupported`: the script only logs. No `can_tx(` and no `uds(` of its own.
- `unverified`: real frames, but you (or the source) have not seen them work on that car with this WiCAN. Say in `notes` where the frame came from.
- `verified`: only if **you ran it on a real car** and can show it. Required in the manifest: `verified_by`, `verified_on`, `firmware` (WiCAN firmware version). Required in the PR:
  - the **driveway test** from `SAFETY_AND_CALIBRATION.md` (Phase 2: locks/unlocks, OEM alarm stays silent, lights/horn end OFF), with the car, model year and trim;
  - a **CAN Monitor trace** (Save CSV) of the request frames and the ECU replies for each verified script;
  - for `veh_unlock_safe` / `veh_trunk`: the log of the **engine-idling run** that shows `BLOCKED: engine running` and no frame sent.
- `support_tier` must not overstate the scripts (the linter enforces the obvious cases). Do not copy a status from another car.

### Safety rules that cannot be bypassed

These are enforced by the linter and tests; a PR that weakens them will not be merged (details: `AGENTS.md` section 2).

- `veh_unlock_safe` and `veh_trunk` **always** carry the OBD RPM/speed interlock and fail closed (no unreadable reply, no negative response, engine running or moving means no frame). Use the shared helper region; do not hand-roll a second copy.
- Never transmit to ids `0x000`–`0x6FF` (powertrain, ABS, airbag, steering). A manifest cannot allow them.
- Every script that turns lights/horn ON must turn them OFF inside the Berry budget: estimated worst case **<= 8.5 s** of the default 10 s.
- Probes ship disarmed (`ARMED = false`).
- No secrets (App Tokens, Wi-Fi/BLE passkeys, VINs, MACs) in the repo.
- Do not change the Flutter proximity safety invariants as part of adding a car.

### Shared helper code is generated

`compact_hex`, `obd_pid_value` and `is_safe_to_actuate` live once, in `berry_scripts/_lib/obd_interlock.be`, and are inlined into each script between `# >>> lib:obd_interlock` / `# <<< lib:obd_interlock` markers (uploaded scripts must stay standalone files). **Never edit between the markers.** Change the lib, then run `python3 tools/build_berry_packs.py`.

### Running all checks locally

```bash
python3 tools/verify_berry_scripts.py            # contract, manifests, budget, interlock text checks, lib freshness
python3 tools/build_berry_packs.py --check       # generated regions up to date (also run by the linter)
python3 tools/test_verify_berry_scripts.py       # linter unit tests
python3 tools/test_new_pack.py                   # template -> new pack stays valid
python3 tools/sync_pack_manifests.py --check     # app copies of the manifests
tools/berry_sim/build_berry.sh                   # once: builds the pinned upstream Berry (needs git, make, cc)
python3 tools/test_berry_behaviour.py            # runs every script in a real Berry interpreter
python3 tools/verify_ha_yaml.py && python3 tools/parse_techstream_log.py --self-test
cd flutter_app && flutter pub get && flutter analyze && flutter test   # only if you touched the app
```

The behaviour tests are generic per pack (driven by `vehicle.json`): they check that interlocked scripts transmit when the ECM is asleep and fail closed for a running engine, motion, negative responses and garbled replies; that lights/horn end OFF; the 8.5 s budget; that placeholders and read-only scripts transmit nothing; and that only allowed CAN ids are used. If your frames are not "all-zero control bytes = off", name them `var X_ON` / `var X_OFF` so the test can tell.
