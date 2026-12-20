# Home Assistant Integration Package (`wican-auto-key`)

Integrates WiCAN PRO v6-equipped vehicles into Home Assistant using two complementary pieces:

1. **Telemetry & Drive History (`jay-oswald/ha-wican` via HACS):**
   - Uses WiCAN PRO v6's native local HTTP webhook push—**no MQTT broker needed**.
   - Automatically creates entities for **12V battery voltage**, **coolant temp**, **CVT fluid temp**, **fuel level**, **RPM**, and pulls microSD drive logs back into Home Assistant when the car returns to your driveway.
   - **Important (`6.0.0-beta.19+`):** Make sure you install a version of `ha-wican` **newer than `2.0.0-beta3`** (enable pre-releases in HACS if needed). Set the admin password on WiCAN's web page first; `ha-wican` asks for it once, obtains its own key, and registers the webhook automatically.

2. **Active Vehicle Controls (`packages/wican_auto_key.yaml`):**
   - Exposes **Lock**, **Unlock**, **Dark-Lot Safe Unlock**, **Trunk / Tailgate**, **Welcome Lights**, **Horn Chirp**, **Emergency Panic**, and **DTC Health Scan** directly in Home Assistant via `rest_command` calling WiCAN PRO v6's `POST /api/scripts/run` endpoint.
   - Uses `Authorization: Bearer !secret wican_primary_auth_header` (required on `6.0.0-beta.19+`—create a dedicated App Token under WiCAN Web UI → **All Settings → Web server → App tokens**).
   - Passes `"async": true` on multi-second scripts (`veh_unlock_safe`, `veh_lights`, `veh_panic`) so Home Assistant never blocks waiting for `sleep_ms(...)` to finish.

---

## Installation (5 Minutes)

### Step 1: Enable Home Assistant Packages (if not already enabled)
In your Home Assistant `configuration.yaml`:
```yaml
homeassistant:
  packages: !include_dir_named packages
```

### Step 2: Copy Package & Add Secrets
1. Copy `home_assistant/packages/wican_auto_key.yaml` into `/config/packages/wican_auto_key.yaml`.
2. Add the entries from `home_assistant/secrets.yaml.example` into your `/config/secrets.yaml` (using your WiCAN's static DHCP IP or `http://wican_<id>.local` and the App Token created on WiCAN PRO).
3. Update the `entity_id` names inside the automations in `wican_auto_key.yaml` to match the exact battery sensor entity created by `ha-wican` (for example `sensor.wican_primary_battery_voltage`).
4. Run **Developer Tools → YAML → Check Configuration**, then restart Home Assistant.

### Step 3: Add the Lovelace Dashboard Card
1. Open your Home Assistant dashboard → **Edit Dashboard → Add Card → Manual**.
2. Paste `home_assistant/dashboards/wican_vehicles_lovelace.yaml` (uses built-in HA `vertical-stack`, `entities`, and `grid` cards—zero HACS frontend dependencies required).
3. Swap the example `sensor.wican_primary_*` entity IDs with your discovered `ha-wican` entities.

---

## Home Wi-Fi Coexistence Tip
- WiCAN PRO shares a single 2.4 GHz radio between Wi-Fi and BLE. Keep WiCAN set to **AP + Station** (with a DHCP reservation on your home router so its IP never changes).
- Because the Flutter app has **Auto-disconnect after command** enabled by default, pulling into the driveway hands the radio straight back to your home Wi-Fi within seconds so Home Assistant webhooks and REST controls work reliably.
