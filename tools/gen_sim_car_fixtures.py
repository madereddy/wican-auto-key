#!/usr/bin/env python3
"""Records real WiCAN answers from the simulated car for the app's Dart tests.

Drives tools/mock_wican_server.py --sim-car over HTTP (the REAL pack scripts in
the Berry simulator) through a list of scenarios and writes, per scenario, the
exact HTTP status + body WiCAN returned, the /api/battery body, and what the
car actually did. flutter_app/test/sim_car_e2e_test.dart then checks that the
app's reading of each answer (lib/services/script_run_result.dart, the 12 V
interlock, the lock state it records) matches what happened to the car.

Usage:
    python3 tools/gen_sim_car_fixtures.py          # rewrite the fixture
    python3 tools/gen_sim_car_fixtures.py --check  # exit 1 if stale (CI)
Needs the simulator: tools/berry_sim/build_berry.sh
"""
import json
import sys
import urllib.error
import urllib.request
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
import mock_wican_server as mock  # noqa: E402

REPO = HERE.parent
OUT = REPO / "flutter_app" / "test" / "fixtures" / "sim_car_runs.json"
COROLLA = "toyota_2015_main_body"
PILOT = "honda_2025_cgw"
CAR_KEYS = ("power", "doors", "trunk_open", "lights_on", "horn_on", "alarm_sounding")

# (key, pack, car settings before the run, script). Settings may include
# "fob": "lock"/"unlock" (pressed first) and "replace_script": source.
SCENARIOS = [
    ("unlock_safe_asleep", COROLLA, {"power": "asleep"}, "veh_unlock_safe"),
    ("unlock_safe_awake", COROLLA, {"power": "awake"}, "veh_unlock_safe"),
    ("unlock_safe_idling", COROLLA, {"power": "idling"}, "veh_unlock_safe"),
    ("unlock_safe_moving", COROLLA, {"power": "moving"}, "veh_unlock_safe"),
    ("unlock_safe_body_refuses", COROLLA, {"power": "asleep", "body_refuses": True}, "veh_unlock_safe"),
    ("trunk_awake", COROLLA, {"power": "awake"}, "veh_trunk"),
    ("trunk_idling", COROLLA, {"power": "idling"}, "veh_trunk"),
    ("trunk_body_refuses", COROLLA, {"power": "awake", "body_refuses": True}, "veh_trunk"),
    ("unlock_awake", COROLLA, {"power": "awake"}, "veh_unlock"),
    ("unlock_idling", COROLLA, {"power": "idling"}, "veh_unlock"),
    ("driver_door_probe", COROLLA, {"power": "awake"}, "veh_probe_driver_door"),
    ("driver_door_probe_idling", COROLLA, {"power": "idling"}, "veh_probe_driver_door"),
    ("lock_unlocked", COROLLA, {"power": "awake", "doors": "unlocked"}, "veh_lock"),
    ("lock_idling", COROLLA, {"power": "idling", "doors": "unlocked"}, "veh_lock"),
    # WiCAN's CAN Interface off / listen-only: every frame is refused.
    ("lock_can_off", COROLLA, {"can_ready": False, "doors": "unlocked"}, "veh_lock"),
    ("unlock_can_off", COROLLA, {"can_ready": False}, "veh_unlock"),
    ("unlock_safe_can_off", COROLLA, {"can_ready": False}, "veh_unlock_safe"),
    ("panic_can_off", COROLLA, {"can_ready": False}, "veh_panic"),
    ("lights_asleep", COROLLA, {"power": "asleep"}, "veh_lights"),
    ("horn_asleep", COROLLA, {"power": "asleep"}, "veh_horn"),
    ("panic_asleep", COROLLA, {"power": "asleep"}, "veh_panic"),
    ("health_awake", COROLLA, {"power": "awake"}, "veh_health_check"),
    ("info", COROLLA, {}, "veh_info"),
    ("not_installed", COROLLA, {}, "veh_does_not_exist"),
    ("script_error", COROLLA, {"replace_script": "log('start')\nno_such_function(1)\n"}, "veh_lock"),
    ("pilot_unlock_safe_idling", PILOT, {"power": "idling"}, "veh_unlock_safe"),
    ("pilot_lock", PILOT, {"power": "awake", "doors": "unlocked"}, "veh_lock"),
    ("pilot_info", PILOT, {}, "veh_info"),
]


def _call(base, method, path, obj=None):
    data = json.dumps(obj).encode() if obj is not None else None
    req = urllib.request.Request(base + path, method=method, data=data,
                                 headers={"Content-Type": "application/json"})
    try:
        with urllib.request.urlopen(req, timeout=60) as r:
            return r.status, r.read().decode()
    except urllib.error.HTTPError as e:
        return e.code, e.read().decode()


def record_one(pack, settings, script):
    state = mock.make_state(sim_car=pack, preload=True)
    server = mock.start_server(state)
    base = f"http://127.0.0.1:{server.server_address[1]}"
    try:
        settings = dict(settings)
        if "fob" in settings:
            _call(base, "POST", "/sim/fob", {"action": settings.pop("fob")})
        if "replace_script" in settings:
            state.scripts[script] = settings.pop("replace_script")
        if settings:
            code, body = _call(base, "POST", "/sim/state", settings)
            assert code == 200, body
        before = json.loads(_call(base, "GET", "/sim/state")[1])
        _, battery = _call(base, "GET", "/api/battery")
        status, body = _call(base, "POST", "/api/scripts/run", {"name": script})
        after = json.loads(_call(base, "GET", "/sim/state")[1])
    finally:
        server.shutdown()
        server.server_close()
    return {
        "pack": pack,
        "script": script,
        "car_before": {k: before[k] for k in CAR_KEYS},
        "battery_body": battery,
        "status": status,
        "body": body,
        "car_after": {k: after[k] for k in CAR_KEYS},
        "car_events": [e["kind"] for e in after["events"] if e["kind"] != "ran"],
    }


def record_busy():
    """A second run while one is in progress: WiCAN answers 409."""
    state = mock.make_state(sim_car=COROLLA, preload=True)
    server = mock.start_server(state)
    base = f"http://127.0.0.1:{server.server_address[1]}"
    try:
        state.run_lock.acquire()
        try:
            status, body = _call(base, "POST", "/api/scripts/run", {"name": "veh_lock"})
        finally:
            state.run_lock.release()
        after = json.loads(_call(base, "GET", "/sim/state")[1])
    finally:
        server.shutdown()
        server.server_close()
    car = {k: after[k] for k in CAR_KEYS}
    return {"pack": COROLLA, "script": "veh_lock", "car_before": car, "battery_body": '{"voltage": 12.45}',
            "status": status, "body": body, "car_after": car, "car_events": []}


def generate() -> str:
    out = {key: record_one(pack, settings, script) for key, pack, settings, script in SCENARIOS}
    out["busy"] = record_busy()
    return json.dumps(out, indent=2, ensure_ascii=False, sort_keys=True) + "\n"


def main(argv) -> int:
    text = generate()
    if "--check" in argv:
        if not OUT.exists() or OUT.read_text(encoding="utf-8") != text:
            print(f"{OUT.relative_to(REPO)} is stale - run python3 tools/gen_sim_car_fixtures.py", file=sys.stderr)
            return 1
        print("Simulated-car fixtures up to date.")
        return 0
    OUT.write_text(text, encoding="utf-8")
    print(f"wrote {OUT.relative_to(REPO)} ({text.count(chr(10))} lines)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
