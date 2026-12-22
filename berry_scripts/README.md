# WiCAN PRO v6 Berry Script Templates

All vehicle-specific CAN IDs, extended ISO-TP sub-ECU addressing, wake-up retries, and safety interlocks live on the **WiCAN PRO** itself as Berry (`.be`) scripts. The mobile app stays completely vehicle-agnostic and only calls `POST /api/scripts/run` with `{"name": "veh_*"}`.

## Platform Template Folders

| Folder | Example Vehicles Covered | Architecture Notes |
| :--- | :--- | :--- |
| **`toyota_2015_main_body/`** | 2012–2017 Toyota Camry, Corolla, RAV4, Prius, Scion FR-S | 500 kbps CAN, Main Body ECU `0x750` (sub-ECU `0x40`), Service `0x30` active tests, OBD-II RPM/Speed interlock on `0x7E0`/`0x7E8`. |
| **`honda_2015_micu/`** | 2012–2016 Honda Civic, Accord, CR-V | Pre-gateway Honda architecture; OBD-II telemetry on F-CAN (`0x7E0`/`0x7E8`), body controls on B-CAN / MICU (verify vehicle-specific frames before enabling). |
| **`honda_2025_cgw/`** | 2023–2025 Honda Civic, Accord, CR-V, Pilot | Telemetry only. Honda diagnostics are 29-bit (`0x18DA<target>F1`); no public body frames exist. Read-only probes `veh_probe_obd` / `veh_probe_ecus` / `veh_probe_lockstate` plus an i-HDS capture are the bring-up path (see the pack README). |
| **`toyota_2025_tnga/`** | 2023–2025 Toyota Camry, RAV4, Corolla, Tacoma | Modern TNGA platform with Central Gateway / Security Access on newer trims; verify diagnostic active-test access before deploying body controls. |

## Pack manifest (`vehicle.json`) and `veh_info`

Every pack folder must contain `vehicle.json` (schema 1) and the nine contract scripts (`veh_lock`, `veh_unlock`, `veh_unlock_safe`, `veh_trunk`, `veh_lights`, `veh_horn`, `veh_panic`, `veh_health_check`, `veh_info`).

| Field | Meaning |
| :--- | :--- |
| `pack`, `contract_version` | Must equal the folder name / the numbers `veh_info.be` prints. |
| `support_tier` | `full`, `partial` or `telemetry_only`. The linter checks it is honest about the script statuses. |
| `allowed_can_tx_ids` | Every `can_tx(0x...)` must use a literal id from this list, and only `0x700`-`0x7FF` is accepted. |
| `interlocked_scripts` | Scripts that need the RPM/Speed gate. `veh_unlock_safe` and `veh_trunk` are always required. |
| `capabilities.<script>.status` | `verified` (confirmed on a real car; needs `verified_by` + `verified_on`), `unverified`, `placeholder` (logs only, no `can_tx(`), `unsupported`. |

After editing a manifest run `python3 tools/sync_pack_manifests.py` (the app bundles copies; CI fails if they drift). `veh_info` prints `{"wican_auto_key_pack":"<pack>","contract":1}`; the app runs it once after connecting and blocks actuation if the WiCAN carries a different pack. Existing installs without `veh_info` keep working (the app shows a hint).

## Shared helpers, and why they are copied into each script

WiCAN stores each script as one standalone file (`/data/scripts/<name>.be`). The firmware docs list only the built-in modules (`string`, `global`, ...) and say nothing about importing your own `.be` files, so we do **not** rely on it. Shared code lives in `berry_scripts/_lib/` (today `obd_interlock.be`: `compact_hex`, `obd_pid_value`, `is_safe_to_actuate`, the fail-closed RPM/speed gate) and `tools/build_berry_packs.py` inlines it between marker comments:

```
# >>> lib:obd_interlock (generated from berry_scripts/_lib/obd_interlock.be — do not edit)
...
# <<< lib:obd_interlock
```

Edit `_lib/obd_interlock.be`, run `python3 tools/build_berry_packs.py`, commit the regenerated scripts. `--check` (also run by the linter and CI) fails if any script is stale. Folders starting with `_` (`_lib`, `_template`) are not packs and are never bundled into the app.

## Compatibility tiers

`support_tier` in `vehicle.json` is a promise to the user, so it must be honest:

| Tier | What it means |
| :--- | :--- |
| `full` | Every actuation script (lock, unlock, safe unlock, trunk, lights, horn, panic) has real frames in the script. Some may still be `unverified`; check each capability. |
| `partial` | At least one actuation script has real frames; the rest are placeholders. |
| `telemetry_only` | Nothing can be actuated. You get OBD-II data and DTC scans over the OBD port. |

Many 2020+ cars put a **secure gateway** between the OBD-II port and the body networks (Honda Central Gateway, FCA SGW, newer Toyota/Nissan/VW/GM architectures), and manufacturer-authenticated diagnostics are required to command locks. For those cars `telemetry_only` may be the best a WiCAN on the OBD port can ever do; do not mark a capability `unverified` just because a frame exists on a different car. A pack that taps the body CAN directly (ids below `0x700`) is not allowed today; that needs a reviewed linter change.

## Testing scripts

`python3 tools/test_berry_behaviour.py` runs every script in the upstream Berry interpreter against simulated WiCAN bindings (`tools/berry_sim/`). Build the interpreter once with `tools/berry_sim/build_berry.sh`. A new pack is picked up automatically from its `vehicle.json`. See `CONTRIBUTING.md`.

## Required WiCAN PRO v6 Settings
1. **Firmware:** `6.0.0-beta.19` or newer (avoid `beta.1`–`beta.9`).
2. **CAN Interface:** Normal mode (`500 kbps` standard OBD-II CAN).
3. **Scripts:** Under **Scripts → Settings**, turn **Enabled = ON**.
4. **Bluetooth LE:** Turn **Enabled = ON**, **Bonding = ON**, **SC Only = ON**, and replace the factory passkey (`123456`) with a private 6-digit PIN.
5. **Wi-Fi AP:** Replace the factory password (`@meatpi#`). Disconnect clients from WiCAN's Wi-Fi AP so BLE can advertise.
6. **Power Saving:** Keep Sleep on with the sleep voltage near `12.2 V` and *Sleep after* at 30 min, so BLE remains reachable while parked; pause AutoPID polling below `13.0 V` so vehicle ECUs sleep cleanly. WiCAN also sleeps below `11.9 V` whatever the settings say.
