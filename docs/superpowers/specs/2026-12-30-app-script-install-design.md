# Install the Berry scripts from the phone app

**Status:** approved in conversation, 2026-12-30.

**Why:** the first car test needed a computer only to upload the scripts. WiCAN PRO
serves its whole HTTP API to a paired phone (HTTP over BLE), file upload included,
without an admin password.

## Behaviour
Setup → **Install Scripts** (also offered by the ready check when scripts are missing):
1. **Compare:** read each script on the WiCAN; mark it new, different or up to date.
2. **Confirm:** show that list. Say so when the WiCAN holds another car's scripts.
3. **Install:** compile every script on the WiCAN (`/api/scripts/check`) before the first upload.
4. **Verify:** read each file back. A stopped install says it is incomplete; running it again finishes it.

## Rules
- Installing runs no script except the read-only `veh_info`, at the end.
- `veh_info` is written last, so another car's identity keeps commands blocked until the rest is in place.
- Before the first write: walk-up off, driveway test to be redone, cached identity dropped.
- Scripts are bundled in `flutter_app/assets/pack_scripts/` by `tools/sync_pack_manifests.py`; CI fails when stale.
- No WiCAN setting is changed. Same link lifecycle as every command (`VehicleCommandRunner`).

## Approaches considered
- **Over Bluetooth (chosen):** no password, no network switching, works at the car.
- **Over Wi-Fi:** needs the admin password on the phone and joining the WiCAN's network.
- **Download from GitHub:** needs internet at the car and may not match the app version.

## Not included
Choosing single scripts, deleting leftover scripts, changing settings, the native iOS bridge.
`provision_wican.py` stays as the fallback.
