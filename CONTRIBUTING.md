# Contributing to WiCAN Auto-Key

Contributions are welcome—especially verified vehicle Berry script profiles, AutoPID sensor presets, iOS CoreBluetooth improvements, and UI polish.

## License (MPL-2.0)
This project is licensed under the **Mozilla Public License 2.0 (`MPL-2.0`)**.
- All contributions submitted via Pull Request are licensed under `MPL-2.0`.
- Include the SPDX header (`// SPDX-License-Identifier: MPL-2.0` or `# SPDX-License-Identifier: MPL-2.0`) at the top of any new source files.
- Never commit personal secrets, WiCAN App Tokens, home LAN IPs, BLE MAC addresses, or real VINs.

## Adding Support for a New Vehicle Platform
WiCAN Auto-Key keeps the mobile app **100% vehicle-agnostic** by isolating all CAN/UDS logic inside WiCAN PRO Berry scripts.

1. Create a folder under `berry_scripts/<platform_or_model>/` implementing all **8 required contract scripts**:
   - `veh_lock.be`
   - `veh_unlock.be`
   - `veh_unlock_safe.be` (must include an OBD RPM/Speed interlock where supported)
   - `veh_trunk.be` (must include an OBD RPM/Speed interlock where supported)
   - `veh_lights.be`
   - `veh_horn.be` (must always end with HORN OFF inside the script)
   - `veh_panic.be` (must always end with HORN OFF & LIGHTS OFF)
   - `veh_health_check.be` (read-only Mode 03 / Mode 07 DTC scan)
2. Ensure total `sleep_ms(...)` per script stays safely under WiCAN PRO's default **10-second** runtime budget (`<= 8500 ms`), and never transmit to safety-critical powertrain/ABS/airbag broadcast IDs.
3. Optionally add a preset entry to `VehicleProfile.templateCatalog()` in `flutter_app/lib/models/vehicle_profile.dart` and an `autopid_*_reference.json` file.
4. Run all verification checks locally before opening a PR:
   ```bash
   python3 tools/verify_berry_scripts.py
   python3 tools/verify_ha_yaml.py
   python3 tools/parse_techstream_log.py --self-test
   cd flutter_app && flutter pub get && flutter analyze && flutter test
   ```
