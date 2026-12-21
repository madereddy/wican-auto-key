#!/usr/bin/env python3
"""End-to-end tests against the simulated car (tools/sim_car.py).

Every test talks to tools/mock_wican_server.py over real HTTP, and the mock
runs the REAL pack scripts in the Berry simulator against a car whose state
the scripts change. Covers: provision_wican.py deploying a pack, the safety
interlocks seen from outside (engine running / moving -> nothing happens to the
car), lock/trunk/lights/horn/panic effects, the OEM-alarm question, the lock-
state probe, one-script-at-a-time (409), auth, and the Home Assistant package's
rest_command calls.

Needs the simulator (tools/berry_sim/build_berry.sh) and PyYAML for the Home
Assistant tests. Run: python3 tools/test_sim_car.py
"""
import json
import re
import subprocess
import sys
import unittest
import urllib.error
import urllib.request
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
import mock_wican_server as mock  # noqa: E402
import verify_berry_scripts as lint  # noqa: E402

REPO = HERE.parent
COROLLA = "toyota_2015_main_body"
PILOT = "honda_2025_cgw"


class Car:
    """A mock WiCAN with a simulated car behind it, on a free local port."""

    def __init__(self, pack, preload=True, token=""):
        self.state = mock.make_state(token=token, sim_car=pack, preload=preload)
        self.server = mock.start_server(self.state)
        self.base = f"http://127.0.0.1:{self.server.server_address[1]}"
        self.token = token

    def close(self):
        self.server.shutdown()
        self.server.server_close()

    def call(self, method, path, obj=None, auth=None):
        headers = {"Content-Type": "application/json"}
        auth = auth if auth is not None else (f"Bearer {self.token}" if self.token else "")
        if auth:
            headers["Authorization"] = auth
        data = json.dumps(obj).encode() if obj is not None else None
        req = urllib.request.Request(self.base + path, method=method, data=data, headers=headers)
        try:
            with urllib.request.urlopen(req, timeout=60) as r:
                return r.status, json.loads(r.read() or b"{}")
        except urllib.error.HTTPError as e:
            return e.code, json.loads(e.read() or b"{}")

    def run(self, name):
        code, body = self.call("POST", "/api/scripts/run", {"name": name})
        return code, body.get("output", ""), body

    def set(self, **kw):
        code, body = self.call("POST", "/sim/state", kw)
        assert code == 200, body
        return body

    def fob(self, action):
        assert self.call("POST", "/sim/fob", {"action": action})[0] == 200

    def car(self):
        return self.call("GET", "/sim/state")[1]

    def events(self, since_run=0):
        return [e["kind"] for e in self.car()["events"] if e["run"] > since_run]


class SimCarTestCase(unittest.TestCase):
    pack = COROLLA

    def setUp(self):
        self.c = Car(self.pack)
        self.addCleanup(self.c.close)


class CorollaTests(SimCarTestCase):
    def test_walk_up_unlock_with_the_car_asleep(self):
        code, out, body = self.c.run("veh_unlock_safe")
        self.assertEqual(code, 200)
        self.assertTrue(body["ok"])
        car = self.c.car()
        self.assertEqual(car["doors"], "unlocked")
        self.assertFalse(car["lights_on"], "welcome lights must end OFF")
        self.assertEqual(self.c.events(), ["lights_on", "doors_unlocked", "lights_off", "ran"])
        self.assertIn("welcome lights + unlock complete", out)
        self.assertLessEqual(body["runtime_ms"], lint.MAX_SLEEP_BUDGET_MS)

    def test_engine_running_or_moving_leaves_the_car_alone(self):
        for power in ("idling", "moving"):
            for script in ("veh_unlock_safe", "veh_trunk", "veh_probe_lockstate"):
                with self.subTest(power=power, script=script):
                    self.c.set(power=power, doors="locked", trunk_open=False)
                    before = self.c.car()["runs"]
                    code, out, _ = self.c.run(script)
                    # WiCAN answers 200: the SCRIPT declined. Only its log says so.
                    self.assertEqual(code, 200)
                    self.assertRegex(out, r"(?m)^BLOCKED: ")
                    car = self.c.car()
                    self.assertEqual((car["doors"], car["trunk_open"], car["lights_on"]), ("locked", False, False))
                    self.assertEqual(self.c.events(before), ["ran"], "nothing reached the body ECU")

    def test_phone_side_voltage_tells_idling_from_parked(self):
        # The app's second interlock reads GET /api/battery (>= 13.4 V = running).
        for power, running in (("asleep", False), ("awake", False), ("idling", True), ("moving", True)):
            self.c.set(power=power)
            self.assertEqual(self.c.call("GET", "/api/battery")[1]["voltage"] >= 13.4, running, power)

    def test_trunk_opens_parked_with_the_ignition_on(self):
        self.c.set(power="awake")
        self.c.run("veh_trunk")
        self.assertTrue(self.c.car()["trunk_open"])

    def test_lock_and_unlock_follow_the_commands(self):
        self.c.set(doors="unlocked")
        self.c.run("veh_lock")
        self.assertEqual(self.c.car()["doors"], "locked")
        self.c.run("veh_unlock")
        self.assertEqual(self.c.car()["doors"], "unlocked")

    def test_lights_horn_and_panic_end_off(self):
        for script in ("veh_lights", "veh_horn", "veh_panic"):
            with self.subTest(script=script):
                before = self.c.car()["runs"]
                code, _, body = self.c.run(script)
                self.assertEqual(code, 200)
                self.assertTrue(body["ok"], body)
                car = self.c.car()
                self.assertFalse(car["lights_on"])
                self.assertFalse(car["horn_on"])
                if script == "veh_panic":
                    self.assertEqual(self.c.events(before).count("horn"), 5)
                if script == "veh_horn":
                    self.assertEqual(self.c.events(before).count("horn"), 1)

    def test_alarm_question_is_visible_end_to_end(self):
        # SAFETY_AND_CALIBRATION.md Phase 2: if unlocking over 0x750 sets off the
        # armed alarm, walk-up is not safe. Model a car that does.
        self.c.set(alarm_on_can_unlock=True)
        self.c.fob("lock")
        self.c.run("veh_unlock")
        self.assertTrue(self.c.car()["alarm_sounding"])
        self.c.run("veh_lock")
        self.assertFalse(self.c.car()["alarm_sounding"])
        # The fob unlock disarms first, so it stays quiet.
        self.c.fob("lock")
        self.c.fob("unlock")
        self.c.run("veh_unlock")
        self.assertFalse(self.c.car()["alarm_sounding"])

    def test_lock_state_probe_sees_the_locks(self):
        outs = []
        for action in ("lock", "unlock", "lock"):
            self.c.fob(action)
            code, out, _ = self.c.run("veh_probe_lockstate")
            self.assertEqual(code, 200)
            outs.append(out)
        lid = [re.search(r"(?m)^lockprobe 21 05: (\w+)$", o).group(1) for o in outs]
        self.assertEqual(lid[0], lid[2])
        self.assertNotEqual(lid[0], lid[1])
        self.assertIn("next START = 0x31", outs[0])

    def test_unarmed_body_probe_and_read_only_scripts_change_nothing(self):
        self.c.set(power="awake")
        for script in ("veh_probe_body", "veh_probe_api", "veh_health_check", "veh_info"):
            with self.subTest(script=script):
                before = self.c.car()["runs"]
                self.c.run(script)
                self.assertEqual(self.c.events(before), ["ran"])
        self.assertEqual(self.c.car()["doors"], "locked")

    def test_identity_and_health_output(self):
        self.assertIn('"wican_auto_key_pack":"toyota_2015_main_body"', self.c.run("veh_info")[1].replace(" ", ""))
        self.c.set(power="awake")
        self.assertIn("43 00", self.c.run("veh_health_check")[1])

    def test_one_script_at_a_time(self):
        self.c.state.run_lock.acquire()
        try:
            code, _, _ = self.c.run("veh_lock")
        finally:
            self.c.state.run_lock.release()
        self.assertEqual(code, 409)
        self.assertEqual(self.c.car()["runs"], 0)

    def test_unknown_script_is_404(self):
        self.assertEqual(self.c.run("veh_nope")[0], 404)

    def test_control_routes_reject_bad_state(self):
        self.assertEqual(self.c.call("POST", "/sim/state", {"power": "flying"})[0], 400)
        self.assertEqual(self.c.call("POST", "/sim/state", {"runs": 5})[0], 400)
        self.assertEqual(self.c.call("POST", "/sim/fob", {"action": "start"})[0], 400)


class PilotTests(SimCarTestCase):
    pack = PILOT

    def test_placeholders_never_touch_the_car(self):
        for power in ("asleep", "awake", "idling"):
            self.c.set(power=power)
            for script in lint.CONTRACT_SCRIPTS:
                with self.subTest(power=power, script=script):
                    before = self.c.car()["runs"]
                    code, _, body = self.c.run(script)
                    self.assertEqual(code, 200)
                    self.assertTrue(body["ok"], body)
                    self.assertEqual(self.c.events(before), ["ran"])

    def test_obd_probe_reports_a_29bit_only_engine_computer(self):
        self.c.set(power="idling", obd_11bit=False)
        out = self.c.run("veh_probe_obd")[1]
        self.assertIn("ONLY 29-bit answers", out)
        self.c.set(obd_11bit=True)
        self.assertIn("11-bit OBD answers", self.c.run("veh_probe_obd")[1])

    def test_lock_state_probe_ships_unconfigured(self):
        self.assertIn("not configured", self.c.run("veh_probe_lockstate")[1])


class ProvisioningTests(unittest.TestCase):
    def test_provision_wican_deploys_and_verifies_every_pack(self):
        for pack in (COROLLA, PILOT):
            with self.subTest(pack=pack):
                c = Car(pack, preload=False, token="test-token")
                try:
                    r = subprocess.run(
                        [sys.executable, str(HERE / "provision_wican.py"), "--host", c.base,
                         "--token", "test-token", "--vehicle", pack, "--deploy-scripts", "--verify"],
                        capture_output=True, text=True, timeout=180)
                    self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
                    for p in (REPO / "berry_scripts" / pack).glob("*.be"):
                        self.assertEqual(c.state.scripts.get(p.stem), p.read_text(encoding="utf-8"), p.name)
                    out = c.run("veh_info")[1].replace(" ", "")
                    self.assertIn(f'"wican_auto_key_pack":"{pack}"', out)
                finally:
                    c.close()

    def test_auth_is_required_when_a_token_is_set(self):
        c = Car(COROLLA, token="secret-token")
        try:
            self.assertEqual(c.call("POST", "/api/scripts/run", {"name": "veh_lock"}, auth="Bearer wrong")[0], 401)
            self.assertEqual(c.call("GET", "/sim/state", auth="Bearer wrong")[0], 401)
            self.assertEqual(c.car()["runs"], 0)
        finally:
            c.close()


def _load_ha(path):
    import yaml

    class Loader(yaml.SafeLoader):
        pass

    for tag in ("!secret", "!include"):
        Loader.add_constructor(tag, lambda loader, node, t=tag: (t, loader.construct_scalar(node)))
    return yaml.load(path.read_text(encoding="utf-8"), Loader=Loader)


def _walk(node):
    if isinstance(node, dict):
        yield node
        for v in node.values():
            yield from _walk(v)
    elif isinstance(node, list):
        for v in node:
            yield from _walk(v)


try:
    import yaml  # noqa: F401
    HAVE_YAML = True
except ImportError:
    HAVE_YAML = False


@unittest.skipUnless(HAVE_YAML, "PyYAML not installed (CI installs it)")
class HomeAssistantTests(unittest.TestCase):
    """Fires every rest_command call in the HA package at a simulated car."""

    @classmethod
    def setUpClass(cls):
        ha = REPO / "home_assistant"
        cls.pkg = _load_ha(ha / "packages" / "wican_auto_key.yaml")
        cls.secrets = _load_ha(ha / "secrets.yaml.example")
        cls.dash = _load_ha(ha / "dashboards" / "wican_vehicles_lovelace.yaml")

    def calls(self):
        out = []
        for d in _walk(self.pkg):
            svc = d.get("service", "")
            if isinstance(svc, str) and svc.startswith("rest_command."):
                out.append((svc.split(".", 1)[1], (d.get("data") or {}).get("script_name")))
        return out

    def test_every_rest_command_runs_a_real_script_on_the_car(self):
        calls = self.calls()
        self.assertGreaterEqual(len(calls), 8)
        commands = self.pkg["rest_command"]
        for pack in (COROLLA, PILOT):
            for cmd_name, script in calls:
                with self.subTest(pack=pack, command=cmd_name, script=script):
                    self.assertIn(script, lint.CONTRACT_SCRIPTS)
                    cmd = commands[cmd_name]
                    url_tag, url_key = cmd["url"]
                    auth_tag, auth_key = cmd["headers"]["Authorization"]
                    self.assertEqual((url_tag, auth_tag), ("!secret", "!secret"))
                    path = urllib.request.urlparse(self.secrets[url_key]).path
                    auth = self.secrets[auth_key]
                    payload = json.loads(cmd["payload"].replace("{{ script_name }}", script))
                    self.assertEqual(cmd["method"], "POST")
                    self.assertGreater(cmd["timeout"], 10, "the run is synchronous: wait past the 10 s budget")
                    c = Car(pack, token=auth.split(" ", 1)[1])
                    try:
                        code, body = c.call("POST", path, payload, auth=auth)
                        self.assertEqual(code, 200, body)
                        self.assertTrue(body["ok"], body)
                        self.assertEqual(c.state.run_history, [script])
                    finally:
                        c.close()

    def test_dashboard_buttons_call_scripts_the_package_defines(self):
        scripts = set(self.pkg["script"])
        used = {d["service"].split(".", 1)[1] for d in _walk(self.dash)
                if isinstance(d.get("service"), str) and d["service"].startswith("script.")}
        self.assertTrue(used)
        self.assertLessEqual(used, scripts)


if __name__ == "__main__":
    unittest.main(verbosity=1)
