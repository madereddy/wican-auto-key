# WiCAN PRO v6 Berry Script Templates

All vehicle-specific CAN IDs, extended ISO-TP sub-ECU addressing, wake-up retries, and safety interlocks live on the **WiCAN PRO** itself as Berry (`.be`) scripts. The mobile app stays completely vehicle-agnostic and only calls `POST /api/scripts/run` with `{"name": "veh_*"}`.

## Platform Template Folders

| Folder | Example Vehicles Covered | Architecture Notes |
| :--- | :--- | :--- |
| **`toyota_2015_main_body/`** | 2012–2017 Toyota Camry, Corolla, RAV4, Prius, Scion FR-S | 500 kbps CAN, Main Body ECU `0x750` (sub-ECU `0x40`), Service `0x30` active tests, OBD-II RPM/Speed interlock on `0x7E0`/`0x7E8`. |
| **`honda_2015_micu/`** | 2012–2016 Honda Civic, Accord, CR-V | Pre-gateway Honda architecture; OBD-II telemetry on F-CAN (`0x7E0`/`0x7E8`), body controls on B-CAN / MICU (verify vehicle-specific frames before enabling). |
| **`honda_2025_cgw/`** | 2023–2025 Honda Civic, Accord, CR-V, Pilot | Central Gateway (CGW) isolates interior B-CAN from OBD-II; read-only telemetry works at OBD-II, active body controls may require extended UDS session or B-CAN tap. |
| **`toyota_2025_tnga/`** | 2023–2025 Toyota Camry, RAV4, Corolla, Tacoma | Modern TNGA platform with Central Gateway / Security Access on newer trims; verify diagnostic active-test access before deploying body controls. |

## Required WiCAN PRO v6 Settings
1. **Firmware:** `6.0.0-beta.19` or newer (avoid `beta.1`–`beta.9`).
2. **CAN Interface:** Normal mode (`500 kbps` standard OBD-II CAN).
3. **Scripts:** Under **Scripts → Settings**, turn **Enabled = ON**.
4. **Bluetooth LE:** Turn **Enabled = ON**, **Bonding = ON**, **SC Only = ON**, and replace the factory passkey (`123456`) with a private 6-digit PIN.
5. **Wi-Fi AP:** Replace the factory password (`@meatpi#`). Disconnect clients from WiCAN's Wi-Fi AP so BLE can advertise.
6. **Power Saving:** Disable Sleep so BLE remains reachable while parked; pause AutoPID polling below `13.0 V` so vehicle ECUs sleep cleanly. WiCAN's built-in `11.9 V` cutoff protects the 12V battery automatically.
