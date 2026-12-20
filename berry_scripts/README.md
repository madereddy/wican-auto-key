# WiCAN PRO v6 Berry Script Templates

All vehicle-specific CAN IDs, extended ISO-TP sub-ECU addressing, wake-up retries, and safety interlocks live on the **WiCAN PRO** itself as Berry (`.be`) scripts. The mobile app stays completely vehicle-agnostic and only calls `POST /api/scripts/run` with `{"name": "veh_*"}`.

## Platform Template Folders

| Folder | Example Vehicles Covered | Architecture Notes |
| :--- | :--- | :--- |
| **`toyota_2015_main_body/`** | 2012–2017 Toyota Camry, Corolla, RAV4, Prius, Scion FR-S | 500 kbps CAN, Main Body ECU `0x750` (sub-ECU `0x40`), Service `0x30` active tests, OBD-II RPM/Speed interlock on `0x7E0`/`0x7E8`. |
| **`honda_2015_micu/`** | 2012–2016 Honda Civic, Accord, CR-V | Pre-gateway Honda architecture; OBD-II telemetry on F-CAN (`0x7E0`/`0x7E8`), body controls on B-CAN / MICU (verify vehicle-specific frames before enabling). |
| **`honda_2025_cgw/`** | 2023–2025 Honda Civic, Accord, CR-V, Pilot | Central Gateway (CGW) isolates interior B-CAN from OBD-II; read-only telemetry works at OBD-II, active body controls may require extended UDS session or B-CAN tap. |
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

## Required WiCAN PRO v6 Settings
1. **Firmware:** `6.0.0-beta.19` or newer (avoid `beta.1`–`beta.9`).
2. **CAN Interface:** Normal mode (`500 kbps` standard OBD-II CAN).
3. **Scripts:** Under **Scripts → Settings**, turn **Enabled = ON**.
4. **Bluetooth LE:** Turn **Enabled = ON**, **Bonding = ON**, **SC Only = ON**, and replace the factory passkey (`123456`) with a private 6-digit PIN.
5. **Wi-Fi AP:** Replace the factory password (`@meatpi#`). Disconnect clients from WiCAN's Wi-Fi AP so BLE can advertise.
6. **Power Saving:** Disable Sleep so BLE remains reachable while parked; pause AutoPID polling below `13.0 V` so vehicle ECUs sleep cleanly. WiCAN's built-in `11.9 V` cutoff protects the 12V battery automatically.
