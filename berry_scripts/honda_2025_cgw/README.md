# 2023–2025 Honda (Central Gateway): 2025 Pilot bring-up

Covers the 4th-generation **Honda Pilot** (2023–2025, Honda model code T90) first, plus the Civic, Accord and CR-V of the same years.

**Status: telemetry only.** Every actuation script (`veh_lock` … `veh_panic`) is still a log-only placeholder. The app hides them and never offers walk-up unlock for this pack. Read on for why, and for how to get the frames.

## Can the Pilot do what the Corolla does?

Probably yes, but not with anything published today. The Corolla works because its Main Body ECU answers community-known KWP active-test frames on 11-bit id `0x750` (sub-ECU `0x40`). No equivalent public frame set exists for the 2023–2025 Pilot:

- **No public lock/unlock frames.** No open-source project, DBC or forum post gives door-lock, light, horn or tailgate commands for this platform. That includes opendbc/openpilot, the most thorough public Honda CAN work. Any "Pilot unlock frame" found online should be treated as unverified until it is captured on the car.
- **Honda diagnostics use 29-bit ids.** Requests go to `0x18DA<target>F1` and replies come from `0x18DAF1<target>` (tester address `F1`). The opendbc fingerprint data for this car (`HONDA_PILOT_4G`) shows the forward camera at `0x18DAB5F1` (part `8S102-T90-…`) and the radar at `0x18DAB0F1` (`8S302-T90-…`). It also lists PGM-FI at `0x18DA10F1` and the meter at `0x18DA60F1`. WiCAN's own Honda Clarity profile reads the meter on `0x18DA60F1` through the OBD port. **The body control module's address is not public.** `veh_probe_ecus` finds it.
- **Honda reaches body outputs through HDS "Unit Output Control".** Honda's HDS scan tool can drive the door-lock outputs as a function test. That is the Pilot's equivalent of Techstream's *Active Test*, but the services, session and any security access it uses on this car are undocumented.
- **The platform is newer than the Corolla's.** opendbc files the 2023+ Pilot, Accord and CR-V under its Honda "Bosch CAN FD" platform family (the "Bosch-C" camera harness). What matters here is only what the OBD port and the gateway let through. The probes below test exactly that.

### The safe path to real frames: capture HDS on your own car

This is the Pilot's version of the Corolla's Techstream route:

1. Honda sells short-term i-HDS access on its service-information site (techinfo.honda.com). Honda documents support for J2534 pass-thru devices there.
2. WiCAN PRO is itself a J2534 pass-thru device. Install MeatPi's J2534 driver and run i-HDS: *Body Electrical → (body control module) → Unit Output Control → Door lock / Door unlock*. Repeat for the driver-door-only unlock, the tailgate, exterior lights and the horn if HDS lists them.
3. The WiCAN J2534 driver log records every frame HDS sent and every reply. It includes the session change and any security-access exchange.

Run `python3 tools/parse_hds_log.py <capture.log>`. It lists every request and reply, flags anything the linter will refuse, and prints the `allowed_uds_ext_ids` entry and `uds_ext(...)` lines to review. Then paste the log and that output into an issue or a chat with your coding agent. They decide what goes into `veh_*.be`. Do not try to work out or bypass security access yourself. If HDS needs it, the captured exchange shows what the car expects, and that is a decision for the reviewed linter change below.

## What blocks writing actuation scripts today

| Item | Status |
| :--- | :--- |
| Body control module 29-bit address | **Unknown.** Find it with `veh_probe_ecus`. |
| Lock / unlock / driver-door-only / tailgate / lights / horn requests | **Unknown.** Capture them from i-HDS (above). |
| Session and security access the body module needs for output control | **Unknown.** Shown in the i-HDS capture. |
| Does the engine computer answer OBD RPM/speed on 11-bit `0x7E0`/`0x7E8`? | **Unknown.** `veh_probe_obd` checks it. The 11-bit-only `is_safe_to_actuate()` would **fail open** on a car that answers only on 29-bit ids, so Pilot scripts must use the dual entry point either way. |
| Linter support | **Ready.** A manifest may list the body module's 29-bit request id in `allowed_uds_ext_ids` (never a protected module such as engine, EPS, ABS, SRS, gateway). Only `10 01/03`, `2F`, `30`, `31` may actuate; security access, writes and resets are never allowed. See AGENTS.md §2. |
| Engine/speed interlock | **Ready.** Interlocked Pilot scripts call `is_safe_to_actuate_dual(0x18DA10F1, 0x18DAF110)`, which asks on 11-bit and 29-bit and blocks if either reports the engine running, the car moving, or an unreadable reply. Behaviour tests cover a car that answers only on one addressing. |
| Two-step unlock behaviour | Documented in the 2023 owner's manual: the first fob press unlocks only the driver's door (and fuel door), and a second press unlocks the rest. The car can therefore do driver-door-only natively, which is what `veh_unlock_safe` wants. |

## Pilot bring-up order (read-only so far)

Do these in order, with the car in Park and the key fob in your pocket. Nothing here actuates anything.

0. **WiCAN settings.** CAN interface ON, **Normal** mode, bit rate fixed at **500 kbit/s**, and Scripts enabled. These are the same as the Corolla's (see `../toyota_2015_main_body/README.md`, *Required WiCAN settings*). Then deploy:
   `python3 tools/provision_wican.py --vehicle honda_2025_cgw --deploy-scripts --verify`.
1. **`veh_probe_obd`: run it twice.**
   - (a) Run it with the engine idling. The log must show an RPM reply on **11-bit 0x7E0**, and the verdict line says which addressing answered.
   - (b) Run it about 10 minutes after locking the car, when it should show no answers.
   - If run (a) prints `ONLY 29-bit answers`, that's fine for the Pilot scripts (they use `is_safe_to_actuate_dual`), but never reuse an 11-bit-only Toyota-style script on this car.
2. **`veh_health_check`** with the ignition on. This is a read-only DTC scan that confirms OBD works through the gateway.
3. **`veh_probe_ecus`: find the body module.**
   - Turn the ignition ON (engine off) and start **CAN Monitor → Trace** in WiCAN's web UI, then run the probe.
   - The functional request makes every reachable module answer on `0x18DAF1xx`, and those replies show up in the trace.
   - Then step `START` through the addresses the trace showed. Six addresses per run fit the 10 s budget.
   - Look up each part number's prefix in a Honda parts catalog to find the body control module.
4. **i-HDS capture.** Follow *The safe path to real frames* above. Also open the body module's **Data List** (door lock status) while capturing: `parse_hds_log.py` lists every `22` read i-HDS made.
4a. **Real lock state: `veh_probe_lockstate` (read-only).** It ships unconfigured and does nothing. Set `BODY_TX` to the body module's address from step 3, and add one `read_did('22 xxxx')` line per data ID from the Data List capture (at most 7 per script, 1 s each if silent). Re-upload. Run it three times: locked with the fob, unlocked with the fob, locked again. The app's **Bring-Up Checklist** compares the three and names the byte that follows the locks. It only sends `22` (ReadDataByIdentifier) requests.
5. **Hand off.** Paste the logs from steps 1, 3, 4 and 4a. Only then do the placeholders get replaced:
   - `veh_unlock_safe` and `veh_trunk` keep the RPM/speed interlock, as on every pack.
   - The manifest moves from `telemetry_only` to `full` with `unverified` statuses.
   - The driveway test in `SAFETY_AND_CALIBRATION.md` comes before any walk-up use.

## Scripts in this pack

| Script | What it does |
| :--- | :--- |
| `veh_info` | Read-only pack identity (contract script). |
| `veh_health_check` | Read-only Mode 03/07 DTC scan on `0x7E0`/`0x7E8`. |
| `veh_probe_obd` | Read-only. Asks for RPM/speed on both 11-bit `0x7E0` and 29-bit `0x18DA10F1`, and logs which one answers. Worst case about 4 s. |
| `veh_probe_ecus` | Read-only. Sends `22 F1 81` (software/part number) once as a functional request, then to 6 directed 29-bit addresses. Worst case about 7 s. |
| `veh_probe_lockstate` | Read-only. Reads the body module's door-lock data IDs (`22`) once you have set `BODY_TX` and the DIDs; ships unconfigured (does nothing). |
| `veh_lock` … `veh_panic` | Placeholders. They log only and send nothing. |

## Capability manifest

`vehicle.json` stays `telemetry_only`, with every actuation script a `placeholder`. Change statuses (and `support_tier`) only together with real, interlocked scripts. Then run `python3 tools/sync_pack_manifests.py`.

## Sources

- opendbc Honda platform and fingerprints (`opendbc/car/honda/values.py`, `fingerprints.py`): `HONDA_PILOT_4G` "Honda Pilot 2023-25", Bosch CAN FD platform config, and the ECU addresses above.
- openpilot wiki, *Honda Bosch-C*: the 2023+ Accord, Pilot and CR-V need the new Bosch-C harness.
- WiCAN `vehicle_profiles.json`, *Honda: Clarity-2018*: Honda 29-bit reads at the OBD port (`ATSP7`, `ATSHDA60F1`).
- WiCAN PRO Scripts reference (docs.meatpi.com): `uds_ext(tx, rx, hexreq)` for 29-bit ids.
- Honda 2023 Pilot owner's manual, *Door Locks*: the two-step remote unlock.
