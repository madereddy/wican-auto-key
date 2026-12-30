#!/usr/bin/env python3
"""End-to-end tests against the simulated car (tools/sim_car.py).

Every test talks to tools/mock_wican_server.py over real HTTP, and the mock
runs the REAL pack scripts in the Berry simulator against a car whose state
the scripts change. Covers: provision_wican.py deploying a pack, the safety
interlocks seen from outside (engine running / moving -> nothing happens to the
car), lock/trunk/lights/horn/panic effects, the OEM-alarm question, the lock-
state probe, one-script-at-a-time (409), auth, and the Home Assistant package's
rest_command calls and how its checked runner reads each answer.

Needs the simulator (tools/berry_sim/build_berry.sh), and PyYAML + Jinja2 for the
Home Assistant tests (they render the package's own templates). Run: python3 tools/test_sim_car.py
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
        self.assertEqual(car["doors"], "driver_unlocked", "the other doors stay locked")
        self.assertFalse(car["lights_on"], "welcome lights must end OFF")
        self.assertEqual(self.c.events(), ["lights_on", "driver_door_unlocked", "lights_off", "ran"])
        self.assertIn("welcome lights + unlock complete", out)
        self.assertLessEqual(body["runtime_ms"], lint.MAX_SLEEP_BUDGET_MS)

    def test_engine_running_or_moving_leaves_the_car_alone(self):
        for power in ("idling", "moving"):
            for script in ("veh_unlock_safe", "veh_trunk", "veh_probe_lockstate", "veh_probe_driver_door"):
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

    def test_driver_door_probe_opens_only_the_driver_door(self):
        # As seen on a real 2015 Corolla after an app lock.
        self.c.run("veh_probe_driver_door")
        self.assertEqual(self.c.car()["doors"], "driver_unlocked")
        self.assertEqual(self.c.events(), ["driver_door_unlocked", "ran"])
        self.c.run("veh_lock")
        self.assertEqual(self.c.car()["doors"], "locked")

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

    def _verify(self, host):
        return subprocess.run([sys.executable, str(HERE / "provision_wican.py"), "--host", host,
                               "--vehicle", COROLLA, "--verify"], capture_output=True, text=True, timeout=60)

    def test_verify_flags_settings_that_would_break_the_car_test(self):
        c = Car(COROLLA)
        try:
            r = self._verify(c.base)
            self.assertEqual(r.returncode, 0, r.stderr)
            self.assertNotIn("WARNING", r.stderr)
            c.call("POST", "/sim/state", {"can_ready": False})
            c.state.sleep["sleep_v"] = 13.1
            c.state.ble["passkey_factory"] = True
            err = self._verify(c.base).stderr
            for want in ("CAN Interface is OFF", "Sleep voltage is 13.1", "factory one"):
                self.assertIn(want, err)
        finally:
            c.close()

    def test_unreachable_wican_gives_a_plain_message(self):
        r = self._verify("http://127.0.0.1:9")
        self.assertEqual(r.returncode, 1)
        self.assertIn("could not reach the WiCAN", r.stderr)
        self.assertNotIn("Traceback", r.stderr)

    def test_settings_rules(self):
        import provision_wican as pw
        ok = ({"enabled": True, "silent": False, "baud_auto": False, "baud_kbps": 500},
              {"enabled": True, "sleep_v": 12.2}, {"enabled": True, "passkey_factory": False})
        self.assertEqual(pw.settings_problems(*ok), [])
        self.assertEqual(pw.settings_problems({}, {}, {}), [], "unknown fields are not judged")
        self.assertEqual(len(pw.settings_problems(None, None, None)), 3)
        for change in ({"silent": True}, {"baud_auto": True}, {"baud_kbps": 250}, {"state": "mismatch"}):
            self.assertEqual(len(pw.settings_problems({**ok[0], **change}, *ok[1:])), 1, change)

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
    import jinja2  # noqa: F401
    import yaml  # noqa: F401
    HAVE_YAML = True
except ImportError:
    HAVE_YAML = False


@unittest.skipUnless(HAVE_YAML, "PyYAML / Jinja2 not installed (CI installs both)")
class HomeAssistantTests(unittest.TestCase):
    """Fires every rest_command call in the HA package at a simulated car."""

    @classmethod
    def setUpClass(cls):
        ha = REPO / "home_assistant"
        cls.pkg = _load_ha(ha / "packages" / "wican_auto_key.yaml")
        cls.secrets = _load_ha(ha / "secrets.yaml.example")
        cls.dash = _load_ha(ha / "dashboards" / "wican_vehicles_lovelace.yaml")

    def calls(self):
        """(rest_command name, script) for every command the package's scripts send."""
        out = []
        for d in _walk(self.pkg.get("script", {})):
            svc = d.get("service", "")
            m = re.fullmatch(r"script\.wican_(\w+)_run_checked", svc) if isinstance(svc, str) else None
            if m:
                out.append((f"wican_{m.group(1)}_run_script", (d.get("data") or {}).get("script_name")))
        return out

    def checkers(self):
        return {k: v for k, v in self.pkg["script"].items() if re.fullmatch(r"wican_\w+_run_checked", k)}

    def classify(self, checker, run):
        """Render the checker's own `wican_run` template like Home Assistant would."""
        from jinja2.sandbox import ImmutableSandboxedEnvironment
        tmpl = None
        for step in self.pkg["script"][checker]["sequence"]:
            if "wican_run" in (step.get("variables") or {}):
                tmpl = step["variables"]["wican_run"]
        self.assertIsNotNone(tmpl, checker)
        ctx = {} if run is None else {"run": run}
        return json.loads(ImmutableSandboxedEnvironment().from_string(tmpl).render(**ctx))

    @staticmethod
    def ha_response(status, body):
        """What rest_command hands back: JSON bodies are parsed (WiCAN sends application/json)."""
        try:
            content = json.loads(body) if isinstance(body, str) else body
        except ValueError:
            content = body
        return {"status": status, "content": content}

    def test_only_the_checked_runner_talks_to_the_wican(self):
        checkers = self.checkers()
        self.assertEqual(set(checkers), {"wican_primary_run_checked", "wican_secondary_run_checked"})
        for name, d in ((n, d) for n, sc in self.pkg["script"].items() for d in _walk(sc)):
            svc = d.get("service", "")
            if isinstance(svc, str) and svc.startswith("rest_command."):
                self.assertIn(name, checkers, f"{name} calls the WiCAN without reading the answer")
                self.assertEqual(d.get("response_variable"), "run", name)
                self.assertTrue(d.get("continue_on_error"), name)
        for d in _walk(self.pkg.get("automation", [])):
            svc = d.get("service", "")
            self.assertFalse(isinstance(svc, str) and svc.startswith("rest_command."),
                             "automations must go through a vehicle_* / checked script")
        for name, sc in self.pkg["script"].items():
            if name.startswith("vehicle_"):
                svcs = [d.get("service") for d in _walk(sc) if d.get("service")]
                self.assertEqual(len(svcs), 1, name)
                self.assertRegex(svcs[0], r"^script\.wican_\w+_run_checked$", name)

    def test_checked_runner_reads_every_recorded_answer_like_the_app(self):
        # Same kinds test/sim_car_e2e_test.dart expects from ScriptRunResult.
        expected = {
            "driver_door_probe": "done", "driver_door_probe_idling": "blocked",
            "busy": "failed", "health_awake": "done", "horn_asleep": "done", "info": "done",
            "lights_asleep": "done", "lock_idling": "done", "lock_unlocked": "done",
            "not_installed": "failed", "panic_asleep": "done", "pilot_info": "done",
            "pilot_lock": "failed", "pilot_unlock_safe_idling": "failed", "script_error": "failed",
            "trunk_awake": "done", "trunk_body_refuses": "refused", "trunk_idling": "blocked",
            "unlock_awake": "done", "unlock_idling": "done", "unlock_safe_asleep": "done",
            "unlock_safe_awake": "done", "unlock_safe_body_refuses": "refused",
            "unlock_safe_idling": "blocked", "unlock_safe_moving": "blocked",
            "lock_can_off": "blocked", "unlock_can_off": "blocked",
            "unlock_safe_can_off": "blocked", "panic_can_off": "blocked",
        }
        runs = json.loads((REPO / "flutter_app/test/fixtures/sim_car_runs.json").read_text(encoding="utf-8"))
        self.assertEqual(set(runs), set(expected), "new recording: add its expected kind here")
        for checker in self.checkers():
            for key, rec in runs.items():
                with self.subTest(checker=checker, run=key):
                    got = self.classify(checker, self.ha_response(rec["status"], rec["body"]))
                    self.assertEqual(got["kind"], expected[key], got)
                    self.assertEqual(got["status"], rec["status"])
                    if got["kind"] == "blocked":
                        if key.endswith("_can_off"):
                            self.assertIn("not transmit on CAN", got["reason"])
                        else:
                            self.assertTrue(got["reason"].startswith("engine running"), got)
                        self.assertEqual(rec["car_after"], rec["car_before"])
                    if got["kind"] == "refused":
                        self.assertIn("body_refused", rec["car_events"])
                    if got["kind"] == "done":
                        self.assertEqual(got["reason"], "")
                    else:
                        self.assertTrue(got["reason"], got)
            lock = runs["pilot_lock"]
            self.assertIn("placeholder", self.classify(checker, self.ha_response(lock["status"], lock["body"]))["reason"])
            self.assertIn("busy", self.classify(checker, self.ha_response(409, runs["busy"]["body"]))["reason"])

    def test_checked_runner_handles_no_answer_and_odd_bodies(self):
        for checker in self.checkers():
            with self.subTest(checker=checker):
                none = self.classify(checker, None)
                self.assertEqual((none["kind"], none["status"]), ("failed", None))
                self.assertIn("did not answer", none["reason"])
                self.assertEqual(self.classify(checker, {"status": 401, "content": "no"})["kind"], "failed")
                self.assertIn("App Token", self.classify(checker, {"status": 401, "content": "no"})["reason"])
                self.assertEqual(self.classify(checker, {"status": 500, "content": ""})["reason"], "HTTP 500")
                # A text (non-JSON) body is read as the log, like the app does.
                self.assertEqual(self.classify(checker, {"status": 200, "content": "BLOCKED: moving"}),
                                 {"kind": "blocked", "reason": "moving", "status": 200})
                # A 2xx answer without its JSON output log cannot prove the run:
                # never "done" (an unlock may have opened the car).
                for odd in ({"ok": True}, "", "veh_lock: sent"):
                    self.assertEqual(self.classify(checker, {"status": 200, "content": odd})["kind"],
                                     "unconfirmed", odd)
                self.assertEqual(
                    self.classify(checker, {"status": 200, "content": {"ok": True, "output": ""}})["kind"], "done")
                # Not every "veh_x: ..." line is a placeholder notice.
                ok = {"status": 200, "content": {"ok": True, "output": "veh_lock: sent\nveh_lock: placeholders cleared"}}
                self.assertEqual(self.classify(checker, ok)["kind"], "done")

    def test_checked_runner_on_the_simulated_car(self):
        """Live: the real scripts' answers, read by the package's own template."""
        cases = [
            (COROLLA, {"power": "asleep"}, "veh_lock", "done"),
            (COROLLA, {"power": "idling"}, "veh_unlock_safe", "blocked"),
            (COROLLA, {"power": "moving"}, "veh_trunk", "blocked"),
            (PILOT, {}, "veh_lock", "failed"),
            (COROLLA, {}, "veh_nope", "failed"),
        ]
        for pack, state, script, kind in cases:
            with self.subTest(pack=pack, state=state, script=script):
                c = Car(pack)
                try:
                    if state:
                        c.set(**state)
                    before = c.car()
                    code, body = c.call("POST", "/api/scripts/run", {"name": script})
                    got = self.classify("wican_primary_run_checked", self.ha_response(code, body))
                    self.assertEqual(got["kind"], kind, (code, body))
                    if kind != "done":
                        self.assertEqual(c.car()["doors"], before["doors"], "a declined run moved the doors")
                finally:
                    c.close()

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
