# Home Assistant Integration Package (`wican-auto-key`)

Integrates WiCAN PRO v6-equipped vehicles into Home Assistant using two complementary pieces:

1. **Telemetry & Drive History (`jay-oswald/ha-wican` via HACS):**
   - Uses WiCAN PRO v6's native local HTTP webhook push—**no MQTT broker needed**.
   - Automatically creates entities for **12V battery voltage**, **coolant temp**, **CVT fluid temp**, **fuel level**, **RPM**, and pulls microSD drive logs back into Home Assistant when the car returns to your driveway.
   - **Important (`6.0.0-beta.19+`):** Make sure you install a version of `ha-wican` **newer than `2.0.0-beta3`** (enable pre-releases in HACS if needed). Set the admin password on WiCAN's web page first; `ha-wican` asks for it once, obtains its own key, and registers the webhook automatically.

2. **Active Vehicle Controls (`packages/wican_auto_key.yaml`):**
   - Exposes **Lock**, **Unlock**, **Dark-Lot Safe Unlock**, **Trunk / Tailgate**, **Welcome Lights**, **Horn Chirp**, **Emergency Panic**, and **DTC Health Scan** directly in Home Assistant via `rest_command` calling WiCAN PRO v6's `POST /api/scripts/run` endpoint.
   - Uses `Authorization: Bearer !secret wican_primary_auth_header` (required on `6.0.0-beta.19+`—the WiCAN's web page only lists and revokes App Tokens, so create one with the admin password: `curl -u admin -H "Content-Type: application/json" -d '{"name":"Home Assistant"}' http://<wican>/api/auth/token`. It is shown once).
   - `POST /api/scripts/run` is synchronous (it answers when the script ends), so `rest_command` waits up to 15 s, past WiCAN's 10 s script budget.
   - **Blocked runs are reported, not treated as sent.** WiCAN answers HTTP 200 even when a script declined: the car-side RPM/speed interlock logs `BLOCKED: engine running (RPM=750)`, an inactive script logs `veh_lock: placeholder ...`, and a body ECU that answered with an error logs `NEGATIVE`. Every button goes through `script.wican_<car>_run_checked`, which reads the log the same way the phone app does and:
     - shows a persistent notification (*"Primary vehicle: Trunk blocked — The car-side safety check stopped it: engine running (RPM=750). Nothing was sent."*), cleared by the next successful command;
     - fires the event `wican_auto_key_script_result` with `vehicle`, `script`, `kind` (`done` / `blocked` / `refused` / `failed`), `reason` and `status` for your own automations;
     - returns the same result to a caller that asks for a response (`response_variable:`).
   - Needs Home Assistant **2024.1 or newer** (service responses from `rest_command`).

   Push a blocked run to your phone:
   ```yaml
   automation:
     - alias: "WiCAN: tell my phone when a car command did not go through"
       trigger:
         - platform: event
           event_type: wican_auto_key_script_result
       condition:
         - condition: template
           value_template: "{{ trigger.event.data.kind != 'done' }}"
       action:
         - service: notify.mobile_app_your_phone
           data:
             title: "{{ trigger.event.data.script }} {{ trigger.event.data.kind }}"
             message: "{{ trigger.event.data.reason }}"
   ```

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
