#!/usr/bin/env python3
"""Behaviour tests: run every pack's Berry scripts in the real upstream Berry
interpreter against simulated WiCAN bindings (tools/berry_sim/prelude.be) and
assert on the recorded calls. Driven by each pack's vehicle.json, so a new pack is
tested automatically.

Setup:   tools/berry_sim/build_berry.sh        (builds pinned Berry v1.1.0, gitignored)
Run:     python3 tools/test_berry_behaviour.py
Override the interpreter with BERRY_BIN=/path/to/berry.

What is asserted (see AGENTS.md section 2):
  * interlocked scripts transmit when the ECM is asleep / engine+speed read 0, and
    transmit NOTHING (fail closed) for engine running, moving, negative response
    or unreadable / truncated / foreign replies, in several reply formats;
  * every ON frame of an `X_ON` / `X_OFF` pair ends with the OFF frame;
  * worst-case simulated runtime (sleeps + rx timeouts + 1 s per unanswered uds)
    stays within 8.5 s;
  * placeholder/unsupported scripts and veh_info / veh_health_check / probes
    (unarmed) never actuate; veh_info logs the pack JSON;
  * only the manifest's allowed CAN ids (plus OBD 0x7E0) are used.
"""
import json
import os
import re
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

REPO = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(Path(__file__).resolve().parent))
import verify_berry_scripts as lint  # noqa: E402

BERRY_DIR = REPO / "berry_scripts"
PRELUDE = REPO / "tools" / "berry_sim" / "prelude.be"
BUDGET_MS = lint.MAX_SLEEP_BUDGET_MS
DEFAULT_RX_MS = 1000  # assumed when a receive is called without a timeout
ACTUATING = ("can_tx", "obd_isotp_tx", "dtc_clear")
HEX_RE = re.compile(r"^[0-9A-Fa-f]{16}$")


def berry_bin() -> Path:
    env = os.environ.get("BERRY_BIN")
    p = Path(env) if env else REPO / "tools" / "berry_sim" / ".build" / "berry"
    if not p.exists():
        raise RuntimeError(
            f"Berry interpreter not found at {p}. Run tools/berry_sim/build_berry.sh "
            "(or set BERRY_BIN)."
        )
    return p


class RunResult:
    def __init__(self, events, stdout, stderr, rc):
        self.events, self.stdout, self.stderr, self.rc = events, stdout, stderr, rc

    def calls(self, *names):
        return [e for e in self.events if e[0] in names]

    @property
    def can_tx(self):
        return self.calls("can_tx")

    @property
    def actuations(self):
        """can_tx / raw ISO-TP / DTC clears, plus every diagnostic request that is
        not a pure read (e.g. 2F output control over uds_ext on a Honda)."""
        acts = self.calls(*ACTUATING)
        for e in self.events:
            req = e[3] if e[0] in ("uds", "uds_ext") else e[1] if e[0] == "obd_request" else None
            if e[0] in ("uds", "uds_ext", "obd_request"):
                data = lint._request_bytes(req) if isinstance(req, str) else None
                if data is None or data[0] not in lint.READ_SERVICES:
                    acts.append(e)
        return acts

    @property
    def logs(self):
        return [e[1] for e in self.calls("log")]

    def runtime_ms(self) -> int:
        """Worst-case runtime implied by the recorded calls."""
        total = 0
        for e in self.events:
            if e[0] == "sleep_ms":
                total += e[1]
            elif e[0] in ("obd_isotp_rx", "can_rx"):
                total += e[1] if isinstance(e[1], int) else DEFAULT_RX_MS
            elif e[0] == "obd_request":
                total += e[2] if isinstance(e[2], int) else DEFAULT_RX_MS
            elif e[0] in ("uds", "uds_ext") and e[4] is None:
                total += lint.UDS_TIMEOUT_MS
        return total


def run_script(source: str, scenario: dict | None = None, timeout=30) -> RunResult:
    scenario = scenario or {}
    blob = json.dumps(scenario).replace("\\", "\\\\").replace("'", "\\'")
    prelude = PRELUDE.read_text(encoding="utf-8").replace("@@SCENARIO@@", blob)
    with tempfile.TemporaryDirectory() as d:
        path = Path(d) / "case.be"
        path.write_text(prelude + "\n" + source, encoding="utf-8")
        proc = subprocess.run(
            [str(berry_bin()), str(path)], capture_output=True, text=True, timeout=timeout
        )
    events = [
        json.loads(line[2:]) for line in proc.stdout.splitlines() if line.startswith("@@")
    ]
    return RunResult(events, proc.stdout, proc.stderr, proc.returncode)


# ---------------------------------------------------------------- scenarios --
def uds(**by_req):
    """uds scenario: keys like r0C / r0D -> {'reply': str} or {'nrc': int}."""
    m = {"r0C": "01 0C", "r0D": "01 0D"}
    return {"uds": {m[k]: v for k, v in by_req.items()}}


RPM0 = {"reply": "41 0C 00 00"}
SPD0 = {"reply": "41 0D 00"}

# ECM asleep (parked, ignition off) and ECM awake-but-stationary: actuation allowed.
PROCEED = {
    "ecm_asleep": {},
    "awake_rpm0_speed0": uds(r0C=RPM0, r0D=SPD0),
    "awake_rpm0_speed0_nospaces_lower": uds(
        r0C={"reply": "410c0000"}, r0D={"reply": "410d00"}
    ),
    "rpm0_then_speed_asleep": uds(r0C=RPM0),
}

# Anything else must fail closed.
BLOCKED = {
    "idling_spaced": uds(r0C={"reply": "41 0C 0B B8"}),
    "idling_nospaces": uds(r0C={"reply": "410C0BB8"}),
    "idling_lowercase": uds(r0C={"reply": "41 0c 0b b8"}),
    "idling_with_can_header": uds(r0C={"reply": "7E8 04 41 0C 0B B8"}),
    "idling_colons_newlines": uds(r0C={"reply": "7E8:04:41:0C:\r\n0B:B8"}),
    "rpm_lowest_nonzero": uds(r0C={"reply": "41 0C 00 01"}),
    "moving": uds(r0C=RPM0, r0D={"reply": "41 0D 32"}),
    "moving_slow_1kmh": uds(r0C=RPM0, r0D={"reply": "41 0D 01"}),
    "moving_rpm_unanswered": uds(r0D={"reply": "41 0D 32"}),
    "nrc_on_rpm": uds(r0C={"nrc": 0x22}),
    "nrc_on_rpm_zero_code": uds(r0C={"nrc": 0}),
    "nrc_on_speed": uds(r0C=RPM0, r0D={"nrc": 0x31}),
    "garbage_rpm": uds(r0C={"reply": "ZZ ZZ"}),
    "no_data_text_rpm": uds(r0C={"reply": "NO DATA"}),
    "truncated_rpm": uds(r0C={"reply": "41 0C"}),
    "truncated_rpm_one_byte": uds(r0C={"reply": "41 0C 0B"}),
    "negative_response_frame_rpm": uds(r0C={"reply": "7F 01 12"}),
    "wrong_pid_rpm": uds(r0C={"reply": "41 0D 00"}),
    "empty_reply_rpm": uds(r0C={"reply": ""}),
    "whitespace_reply_rpm": uds(r0C={"reply": " \r\n"}),
    "empty_reply_speed": uds(r0C=RPM0, r0D={"reply": ""}),
    "garbage_speed": uds(r0C=RPM0, r0D={"reply": "??"}),
    "truncated_speed": uds(r0C=RPM0, r0D={"reply": "41 0D"}),
    "negative_response_frame_speed": uds(r0C=RPM0, r0D={"reply": "7F 01 12"}),
}

# Scripts that call is_safe_to_actuate_dual(tx29, rx29) also ask on 29-bit ids.
# A 'uds_ext' section answers ONLY the 29-bit requests (see prelude.be), so these
# model a car that speaks OBD on one addressing and is silent on the other.
OBD_29_TX, OBD_29_RX = 0x18DA10F1, 0x18DAF110


def uds29(base: dict | None = None, **by_req):
    m = {"r0C": "01 0C", "r0D": "01 0D"}
    sc = dict(base or {"uds": {}})
    sc["uds_ext"] = {m[k]: v for k, v in by_req.items()}
    return sc


DUAL_PROCEED = {
    "both_asleep": uds29(),
    "only_11bit_answers_zero": uds29(uds(r0C=RPM0, r0D=SPD0)),
    "only_29bit_answers_zero": uds29(r0C=RPM0, r0D=SPD0),
    "both_answer_zero": uds29(uds(r0C=RPM0, r0D=SPD0), r0C=RPM0, r0D=SPD0),
}

DUAL_BLOCKED = {
    "idling_29bit_only": uds29(r0C={"reply": "41 0C 0B B8"}),
    "idling_29bit_only_11bit_zero": uds29(uds(r0C=RPM0, r0D=SPD0), r0C={"reply": "41 0C 0B B8"}),
    "moving_29bit_only": uds29(r0C=RPM0, r0D={"reply": "41 0D 32"}),
    "nrc_29bit_rpm": uds29(r0C={"nrc": 0x22}),
    "garbage_29bit_speed": uds29(r0C=RPM0, r0D={"reply": "??"}),
    "idling_11bit_only": uds29(uds(r0C={"reply": "41 0C 0B B8"})),
    "moving_11bit_only": uds29(uds(r0C=RPM0, r0D={"reply": "41 0D 05"})),
}

# Body-ECU replies on 0x758 must never crash a script that already transmitted.
BODY_REPLIES = {
    "body_none": None,
    "body_positive": "70 11 00 40",
    "body_negative": "7F 30 11",
    "body_odd": "XYZ",
}


# ---------------------------------------------------------------- assertions --
def on_off_pairs(src: str):
    """[(prefix, ON hex, OFF hex)] from `var X_ON = '...'` / `var X_OFF = '...'`."""
    on = dict(re.findall(r"^var\s+(\w+?)_ON\s*=\s*'([0-9A-Fa-f]+)'", src, re.M))
    off = dict(re.findall(r"^var\s+(\w+?)_OFF\s*=\s*'([0-9A-Fa-f]+)'", src, re.M))
    return [(k, on[k].upper(), off[k].upper()) for k in on if k in off]


def check_actuation_run(res: RunResult, src: str, allowed_ids: set[int], label: str) -> list[str]:
    """Properties that must hold for every run, whatever the scenario."""
    errs = []
    if res.rc != 0:
        errs.append(f"{label}: interpreter error rc={res.rc}: {res.stderr.strip()[:300]}")
        return errs
    for e in res.can_tx:
        if e[1] not in allowed_ids:
            errs.append(f"{label}: can_tx to {hex(e[1])} not in {sorted(map(hex, allowed_ids))}")
        if e[2] is not False:
            errs.append(f"{label}: can_tx must use 11-bit ids (ext=false), got {e[2]!r}")
        if not isinstance(e[3], str) or not HEX_RE.match(e[3]):
            errs.append(f"{label}: can_tx payload {e[3]!r} is not 8 hex bytes")
    for e in res.calls("obd_claim"):
        if e[1] not in allowed_ids:
            errs.append(f"{label}: obd_claim tx {hex(e[1])} not in allowed ids")
    for e in res.calls("uds", "uds_ext"):
        if e[1] not in (0x7E0, OBD_29_TX) and e[1] not in allowed_ids:
            errs.append(f"{label}: uds tx {hex(e[1])} is neither 0x7E0 nor an allowed id")
    if res.calls("obd_isotp_tx", "dtc_clear"):
        errs.append(f"{label}: obd_isotp_tx / dtc_clear are not allowed in contract scripts")
    sent = [e[3].upper() for e in res.can_tx]
    for prefix, on, off in on_off_pairs(src):
        seq = [f for f in sent if f in (on, off)]
        if on in seq and seq[-1] != off:
            errs.append(f"{label}: {prefix}_ON was sent but the last {prefix} frame is not {prefix}_OFF")
    m_rel = re.search(r"^var\s+RELEASE\s*=\s*'([0-9A-Fa-f]+)'", src, re.M)
    if m_rel and sent and sent[-1] != m_rel.group(1).upper():
        errs.append(f"{label}: last frame sent is not the RELEASE frame")
    if res.runtime_ms() > BUDGET_MS:
        errs.append(f"{label}: simulated worst-case runtime {res.runtime_ms()} ms > {BUDGET_MS} ms")
    return errs


def check_refused_tx(src: str) -> list[str]:
    """WiCAN refused every CAN frame (CAN Interface off or listen-only): the script
    must log BLOCKED, or the app would show "sent" / "Locked" for nothing."""
    if not run_script(src).can_tx:
        return []  # this script does not actuate over can_tx
    res = run_script(src, {"can_tx_refused": True})
    if res.rc != 0:
        return [f"can_tx refused: interpreter error: {res.stderr.strip()[:300]}"]
    if not any(line.startswith("BLOCKED") for line in res.logs):
        return [f"can_tx refused: no BLOCKED line, logged {res.logs}"]
    return []


def check_interlock(src: str, allowed_ids: set[int], armed: bool = False) -> list[str]:
    errs = []
    if armed:
        src = re.sub(r"^var\s+ARMED\s*=\s*false\b", "var ARMED = true", src, flags=re.M)
    for name, sc in PROCEED.items():
        res = run_script(src, sc)
        errs += check_actuation_run(res, src, allowed_ids, f"proceed:{name}")
        if res.rc == 0 and not res.actuations:
            errs.append(f"proceed:{name}: expected body-ECU frames but nothing was transmitted")
    for name, sc in BLOCKED.items():
        res = run_script(src, sc)
        if res.rc != 0:
            errs.append(f"blocked:{name}: interpreter error: {res.stderr.strip()[:300]}")
        elif res.actuations:
            errs.append(f"blocked:{name}: FAIL OPEN - transmitted {res.actuations[:2]}")
    if "is_safe_to_actuate_dual(" in lint._strip_lib_regions(src):
        for name, sc in DUAL_PROCEED.items():
            res = run_script(src, sc)
            errs += check_actuation_run(res, src, allowed_ids, f"proceed:{name}")
            if res.rc == 0 and not res.actuations:
                errs.append(f"proceed:{name}: expected actuation but nothing was sent")
        for name, sc in DUAL_BLOCKED.items():
            res = run_script(src, sc)
            if res.rc != 0:
                errs.append(f"blocked:{name}: interpreter error: {res.stderr.strip()[:300]}")
            elif res.actuations:
                errs.append(f"blocked:{name}: FAIL OPEN - transmitted {res.actuations[:2]}")
    for name, reply in BODY_REPLIES.items():
        sc = {"rx": reply}
        res = run_script(src, sc)
        errs += check_actuation_run(res, src, allowed_ids, f"body:{name}")
    return errs


# ------------------------------------------------------------------- tests --
def discover():
    packs = []
    for d in sorted(p for p in BERRY_DIR.iterdir() if p.is_dir() and not p.name.startswith("_")):
        manifest = json.loads((d / "vehicle.json").read_text(encoding="utf-8"))
        packs.append((d, manifest))
    return packs


def allowed_ids_of(manifest) -> set[int]:
    return {int(x, 16) for x in manifest["allowed_can_tx_ids"] + manifest.get("allowed_uds_ext_ids", [])}


def make_script_test(pack_dir: Path, manifest: dict, script: str):
    name = script[:-3]
    caps = manifest["capabilities"]
    status = (caps.get(name) or {}).get("status")
    interlocked = set(manifest["interlocked_scripts"]) | set(lint.ALWAYS_INTERLOCKED)
    allowed = allowed_ids_of(manifest)
    src = (pack_dir / script).read_text(encoding="utf-8")

    def test(self):
        errs: list[str] = []
        if status in lint.INACTIVE_STATUSES:
            # placeholder / unsupported: inert whatever the car says
            for sname, sc in {"asleep": {}, "idle": BLOCKED["idling_spaced"], **{
                    k: v for k, v in PROCEED.items() if k != "ecm_asleep"}}.items():
                res = run_script(src, sc)
                if res.rc != 0:
                    errs.append(f"{sname}: interpreter error: {res.stderr.strip()[:300]}")
                elif res.actuations:
                    errs.append(f"{sname}: placeholder script actuated: {res.actuations[:2]}")
        elif name == "veh_info":
            res = run_script(src)
            errs += check_actuation_run(res, src, allowed, "veh_info")
            if res.actuations or res.calls("uds", "uds_ext", "obd_claim"):
                errs.append("veh_info must not touch the vehicle")
            want = {"wican_auto_key_pack": pack_dir.name, "contract": manifest["contract_version"]}
            found = []
            for line in res.logs:
                try:
                    found.append(json.loads(line))
                except ValueError:
                    pass
            if want not in found:
                errs.append(f"veh_info did not log {json.dumps(want)}; logged {res.logs}")
        elif name in interlocked:
            armed_probe = name not in lint.CONTRACT_SCRIPTS and re.search(r"^var\s+ARMED\b", src, re.M)
            if armed_probe:
                # shipped state: ARMED=false transmits nothing, whatever the car says
                for sname, sc in {**PROCEED, **BLOCKED}.items():
                    res = run_script(src, sc)
                    if res.rc != 0:
                        errs.append(f"unarmed:{sname}: interpreter error: {res.stderr.strip()[:300]}")
                    elif res.actuations or res.calls("obd_claim"):
                        errs.append(f"unarmed:{sname}: ARMED=false but script touched the vehicle")
            errs += check_interlock(src, allowed, armed=bool(armed_probe))
        elif name in ("veh_health_check",) or (name not in lint.CONTRACT_SCRIPTS and not re.search(r"\bcan_tx\(", src)):
            # read-only scripts (health check, probe_api, ...)
            for sname, sc in {"asleep": {}, "idle": BLOCKED["idling_spaced"],
                              "nrc": BLOCKED["nrc_on_rpm"], "garbage": BLOCKED["garbage_rpm"]}.items():
                res = run_script(src, sc)
                if res.rc != 0:
                    errs.append(f"{sname}: interpreter error: {res.stderr.strip()[:300]}")
                elif res.actuations or res.calls("obd_claim"):
                    errs.append(f"{sname}: read-only script transmitted {res.actuations[:2]}")
                elif res.runtime_ms() > BUDGET_MS:
                    errs.append(f"{sname}: runtime {res.runtime_ms()} ms > {BUDGET_MS}")
        else:
            # lock / unlock / lights / horn / panic: no interlock, but pairs + ids + budget
            for bname, reply in BODY_REPLIES.items():
                res = run_script(src, {"rx": reply})
                errs += check_actuation_run(res, src, allowed, f"{bname}")
                if res.rc == 0 and not res.actuations:
                    errs.append(f"{bname}: active script transmitted nothing")
            if name in ("veh_lights", "veh_horn", "veh_panic") and not on_off_pairs(src):
                # No named X_ON / X_OFF pair: fall back to "the last frame for every
                # output (first 4 bytes) has all-zero control bytes", i.e. released.
                # A pack whose OFF encoding is not zero must define X_ON / X_OFF vars.
                res = run_script(src)
                last = {}
                for e in res.can_tx:
                    last[e[3][:8].upper()] = e[3][8:]
                for header, payload in last.items():
                    if payload.strip("0") != "":
                        errs.append(
                            f"{name}: last frame for output {header} is {payload} (not released). "
                            "Name ON/OFF frames `var X_ON` / `var X_OFF` if OFF is not all-zero."
                        )
        if name in lint.ACTUATION_SCRIPTS and status not in lint.INACTIVE_STATUSES:
            errs += check_refused_tx(src)
        if errs:
            self.fail("\n  " + "\n  ".join(errs))

    test.__name__ = f"test_{pack_dir.name}__{name}"
    return test


class BehaviourTests(unittest.TestCase):
    pass


for _dir, _manifest in discover():
    for _p in sorted(_dir.glob("*.be")):
        _t = make_script_test(_dir, _manifest, _p.name)
        setattr(BehaviourTests, _t.__name__, _t)


def run_horn_check(src):
    res = run_script(src)
    return [f"{h}: not released" for h, pl in
            {e[3][:8]: e[3][8:] for e in res.can_tx}.items() if pl.strip("0")]


class DriverDoorProbeTests(unittest.TestCase):
    """veh_probe_driver_door tries exactly one published frame, nothing else."""

    FRAME = "4005301100200000"
    ALL_DOORS = "4005301100400000"

    def run_probe(self, scenario=None):
        src = (BERRY_DIR / "toyota_2015_main_body" / "veh_probe_driver_door.be").read_text(encoding="utf-8")
        res = run_script(src, scenario)
        self.assertEqual(res.rc, 0, res.stderr)
        self.assertLessEqual(res.runtime_ms(), BUDGET_MS)
        return res

    def test_sends_once_when_the_body_ecu_answers(self):
        res = self.run_probe({"rx": "58 02 70 11"})
        self.assertEqual([(e[1], e[3]) for e in res.can_tx], [(0x750, self.FRAME)])
        self.assertTrue(res.logs[-1].startswith("veh_probe_driver_door: sent"), res.logs)

    def test_repeats_once_when_nothing_answers(self):
        res = self.run_probe()
        self.assertEqual([e[3] for e in res.can_tx], [self.FRAME] * 2)

    def test_refusal_is_reported_and_not_repeated(self):
        res = self.run_probe({"rx": "58 03 7F 30 12"})
        self.assertEqual(len(res.can_tx), 1)
        self.assertTrue(any("NEGATIVE" in l for l in res.logs), res.logs)

    def test_blocks_when_wican_cannot_transmit(self):
        res = self.run_probe({"can_tx_refused": True})
        self.assertTrue(res.logs[-1].startswith("BLOCKED"), res.logs)

    def test_walk_up_opens_only_the_driver_door_the_way_the_probe_does(self):
        src = (BERRY_DIR / "toyota_2015_main_body" / "veh_unlock_safe.be").read_text(encoding="utf-8")
        for scenario, times in (({"rx": "40 02 70 11"}, 1), ({"rx": "40 03 7F 30 12"}, 1), (None, 2)):
            with self.subTest(scenario=scenario):
                sent = [e[3] for e in run_script(src, scenario).can_tx]
                self.assertEqual([f for f in sent if f.startswith("40053011")], [self.FRAME] * times)
                self.assertNotIn(self.ALL_DOORS, sent)

    def test_walk_up_unlocks_at_once_when_the_body_ecu_is_awake(self):
        src = (BERRY_DIR / "toyota_2015_main_body" / "veh_unlock_safe.be").read_text(encoding="utf-8")
        on, off = "4005301500400000", "4005301500000000"
        awake = run_script(src, {"rx": "40 02 70 15"})
        self.assertEqual([e[3] for e in awake.can_tx], [on, self.FRAME, off])
        first_unlock = next(i for i, e in enumerate(awake.events) if e[0] == "can_tx" and e[3] == self.FRAME)
        self.assertFalse([e for e in awake.events[:first_unlock] if e[0] == "sleep_ms"])
        # Asleep: a second wake-up frame before the unlock, as before.
        asleep = run_script(src)
        self.assertEqual([e[3] for e in asleep.can_tx], [on, on, self.FRAME, self.FRAME, off])

    def test_welcome_lights_do_not_hold_up_the_walk_up_unlock(self):
        src = (BERRY_DIR / "toyota_2015_main_body" / "veh_lights.be").read_text(encoding="utf-8")
        self.assertLessEqual(run_script(src).runtime_ms(), 1500)

    def test_lock_and_unlock_log_the_reply(self):
        for name in ("veh_lock", "veh_unlock"):
            src = (BERRY_DIR / "toyota_2015_main_body" / f"{name}.be").read_text(encoding="utf-8")
            res = run_script(src, {"rx": "40 02 70 11"})
            self.assertEqual(len(res.can_tx), 2)
            self.assertEqual(sum("POSITIVE: 40 02 70 11" in l for l in res.logs), 2, res.logs)


class LockStateProbeTests(unittest.TestCase):
    """veh_probe_lockstate only ever reads, on both cars."""

    def test_corolla_probe_sends_only_kwp_reads_to_0x750(self):
        src = (BERRY_DIR / "toyota_2015_main_body" / "veh_probe_lockstate.be").read_text(encoding="utf-8")
        res = run_script(src, {"rx_by_tx": {"4002210500000000": "58 05 61 05 80 12 00"}})
        self.assertEqual(res.rc, 0, res.stderr)
        self.assertEqual(len(res.can_tx), 48)
        for e in res.can_tx:
            self.assertEqual(e[1], 0x750)
            self.assertRegex(e[3], r"^400221[0-9A-F]{2}00000000$", "only KWP 21 (read) requests")
        self.assertIn("lockprobe 21 05: 58056105801200", res.logs)
        self.assertLessEqual(res.runtime_ms(), BUDGET_MS)

    def test_corolla_probe_declines_the_rest_of_a_long_reply(self):
        src = (BERRY_DIR / "toyota_2015_main_body" / "veh_probe_lockstate.be").read_text(encoding="utf-8")
        res = run_script(src, {"rx_by_tx": {"4002210500000000": "58 10 14 61 05 80 12 00"}})
        self.assertEqual(res.rc, 0, res.stderr)
        self.assertEqual([e[3] for e in res.can_tx if e[3][2:4] != "02"], ["4032000000000000"])
        self.assertIn("lockprobe 21 05: 5810146105801200", res.logs)

    def test_corolla_probe_reads_a_two_frame_reply_whole(self):
        # As the 2015 Corolla answers: 40 10 08 61 09 41 4B 4C, then the rest.
        src = (BERRY_DIR / "toyota_2015_main_body" / "veh_probe_lockstate.be").read_text(encoding="utf-8")
        res = run_script(src, {"rx_by_tx": {
            "4002210900000000": "40 10 08 61 09 41 4B 4C",
            "4030000000000000": "40 21 11 22 33 00 00 00"}})
        self.assertEqual(res.rc, 0, res.stderr)
        self.assertEqual([e[3] for e in res.can_tx if e[3][2:4] != "02"], ["4030000000000000"])
        self.assertIn("lockprobe 21 09: 4010086109414B4C112233000000", res.logs)

    def test_the_five_corolla_probes_cover_every_range_once(self):
        lids = []
        for p in sorted((BERRY_DIR / "toyota_2015_main_body").glob("veh_probe_lockstate*.be")):
            lids += [int(e[3][6:8], 16) for e in run_script(p.read_text(encoding="utf-8")).can_tx]
        self.assertEqual(sorted(lids), list(range(0x01, 0xF1)))

    def test_corolla_probe_stops_when_wican_cannot_transmit(self):
        src = (BERRY_DIR / "toyota_2015_main_body" / "veh_probe_lockstate.be").read_text(encoding="utf-8")
        res = run_script(src, {"can_tx_refused": True})
        self.assertTrue(res.logs[-1].startswith("BLOCKED"), res.logs)

    def test_configured_honda_probe_is_read_only(self):
        src = (BERRY_DIR / "honda_2025_cgw" / "veh_probe_lockstate.be").read_text(encoding="utf-8")
        src = src.replace("var BODY_TX = 0 ", "var BODY_TX = 0x18DA40F1 ").replace(
            "# read_did('22 xxxx')", "read_did('22 B0 01')\n# read_did('22 xxxx')")
        res = run_script(src, {"uds": {"22 B0 01": {"reply": "62 B0 01 01"}}})
        self.assertEqual(res.rc, 0, res.stderr)
        self.assertEqual(res.actuations, [])
        self.assertEqual({(e[1], e[2]) for e in res.calls("uds_ext")}, {(0x18DA40F1, 0x18DAF140)})
        self.assertIn("lockprobe 22 B001: 62 B0 01 01", res.logs)


class StarterPackBehaviour(unittest.TestCase):
    """A pack created from berry_scripts/_template must be inert and pass the same tests."""

    def test_new_pack_from_template_is_inert(self):
        import new_pack
        import shutil
        with tempfile.TemporaryDirectory() as d:
            berry = Path(d) / "berry_scripts"
            for n in ("_lib", "_template"):
                shutil.copytree(BERRY_DIR / n, berry / n)
            pack = new_pack.create_pack(berry, "acme_2020_test")
            manifest = json.loads((pack / "vehicle.json").read_text())
            for script in sorted(pack.glob("*.be")):
                t = make_script_test(pack, manifest, script.name)
                with self.subTest(script=script.name):
                    t(self)


def dual_fixture(entry: str = "is_safe_to_actuate_dual(0x18DA10F1, 0x18DAF110)") -> str:
    """A minimal interlocked script built on the real shared lib."""
    import build_berry_packs as bbp
    lib = (BERRY_DIR / "_lib" / "obd_interlock.be").read_text(encoding="utf-8").rstrip("\n")
    return (
        "import string\n"
        f"{bbp.open_marker('obd_interlock')}\n{lib}\n{bbp.close_marker('obd_interlock')}\n"
        f"if !{entry}\n  emit('script', 'blocked', 'reason', 'engine_or_speed')\n  return\nend\n"
        "can_tx(0x750, false, '4005301100400000')\n"
    )


class DualInterlockLibTests(unittest.TestCase):
    """is_safe_to_actuate_dual(): 11-bit AND 29-bit OBD, fail closed on either."""

    def test_dual_interlock_passes_every_scenario(self):
        errs = check_interlock(dual_fixture(), {0x750})
        self.assertEqual(errs, [], "\n  " + "\n  ".join(errs))

    def test_dual_worst_case_is_four_requests(self):
        self.assertEqual(lint.estimate_runtime_ms(dual_fixture()), 4 * lint.UDS_TIMEOUT_MS)
        res = run_script(dual_fixture(), DUAL_PROCEED["both_asleep"])
        self.assertEqual(len(res.calls("uds")), 2)
        self.assertEqual(len(res.calls("uds_ext")), 2)
        self.assertTrue(all(e[1] == OBD_29_TX and e[2] == OBD_29_RX for e in res.calls("uds_ext")))

    def test_11bit_only_interlock_fails_open_on_29bit_only_car(self):
        # Why the dual entry point exists: the classic gate cannot see a car
        # that answers OBD only on 29-bit ids.
        res = run_script(dual_fixture("is_safe_to_actuate()"), DUAL_BLOCKED["idling_29bit_only"])
        self.assertTrue(res.actuations, "expected the 11-bit-only gate to (wrongly) proceed")

    def test_29bit_output_control_counts_as_actuation(self):
        # Otherwise a Honda script that skipped its interlock would look inert.
        src = dual_fixture().replace(
            "can_tx(0x750, false, '4005301100400000')", "uds_ext(0x18DA40F1, 0x18DAF140, '2F 12 34 03 01')")
        res = run_script(src, DUAL_PROCEED["both_asleep"])
        self.assertEqual([e[3] for e in res.actuations], ["2F 12 34 03 01"])
        self.assertEqual(check_interlock(src, {0x750, 0x18DA40F1}), [])
        ungated = src.replace("if !is_safe_to_actuate_dual(0x18DA10F1, 0x18DAF110)", "if false")
        errs = check_interlock(ungated, {0x750, 0x18DA40F1})
        self.assertTrue(any("FAIL OPEN" in e for e in errs), errs)

    def test_dropping_the_29bit_rpm_check_is_caught(self):
        mutated = dual_fixture().replace(
            "if !obd_rpm_ok('OBD RPM (29-bit)'", "if false && !obd_rpm_ok('OBD RPM (29-bit)'"
        )
        errs = check_interlock(mutated, {0x750})
        self.assertTrue(any("blocked:idling_29bit_only" in e for e in errs), errs)


class HarnessSelfTests(unittest.TestCase):
    """Proves the tests above can actually fail (mutation checks)."""

    toyota = BERRY_DIR / "toyota_2015_main_body"

    def src(self, name):
        return (self.toyota / f"{name}.be").read_text(encoding="utf-8")

    def test_ungated_unlock_is_caught(self):
        mutated = self.src("veh_unlock_safe").replace("if !is_safe_to_actuate()", "if false")
        self.assertNotEqual(mutated, self.src("veh_unlock_safe"))
        errs = check_interlock(mutated, {0x750})
        self.assertTrue(any("FAIL OPEN" in e for e in errs), errs)

    def test_fail_open_on_nrc_is_caught(self):
        mutated = self.src("veh_trunk").replace("if uds_nrc >= 0", "if false")
        errs = check_interlock(mutated, {0x750})
        self.assertTrue(any("blocked:nrc_on_rpm" in e for e in errs), errs)

    def test_fail_open_on_garbage_is_caught(self):
        mutated = self.src("veh_trunk").replace(
            "if at < 0 || size(h) < at + size(positive_prefix) + nbytes * 2", "if false"
        )
        errs = check_interlock(mutated, {0x750})
        self.assertTrue(errs, "garbage replies must be detected as fail-open or crash")

    def test_light_left_on_is_caught(self):
        mutated = self.src("veh_lights").replace("\ncan_tx(0x750, false, LIGHTS_OFF)", "\nlog('x')")
        res = run_script(mutated)
        errs = check_actuation_run(res, mutated, {0x750}, "lights")
        self.assertTrue(any("LIGHTS_OFF" in e or "_OFF" in e for e in errs), errs)

    def test_horn_left_on_is_caught(self):
        mutated = self.src("veh_horn").replace("'4004300600000000'", "'4004300600200000'")
        self.assertNotEqual(mutated, self.src("veh_horn"))
        errs = run_horn_check(mutated)
        self.assertTrue(any("not released" in e for e in errs), errs)

    def test_budget_overrun_is_caught(self):
        mutated = self.src("veh_lights").replace("LIGHTS_HOLD_MS = 1000", "LIGHTS_HOLD_MS = 9000")
        res = run_script(mutated)
        errs = check_actuation_run(res, mutated, {0x750}, "lights")
        self.assertTrue(any("runtime" in e for e in errs), errs)

    def test_unchecked_can_tx_is_caught(self):
        mutated = self.src("veh_lock").replace("if sent", "if true")
        self.assertEqual(check_refused_tx(self.src("veh_lock")), [])
        self.assertTrue(check_refused_tx(mutated))

    def test_body_ecu_refusal_is_reported(self):
        for name in ("veh_unlock_safe", "veh_trunk"):
            res = run_script(self.src(name), {"rx": "58 03 7F 30 22 00 00 00"})
            self.assertTrue(any("NEGATIVE" in line for line in res.logs), res.logs)

    def test_disallowed_can_id_is_caught(self):
        mutated = self.src("veh_lock").replace("can_tx(0x750", "can_tx(0x7B0")
        res = run_script(mutated)
        errs = check_actuation_run(res, mutated, {0x750}, "lock")
        self.assertTrue(any("0x7b0" in e for e in errs), errs)

    def test_interpreter_error_is_reported(self):
        res = run_script("var x = nil\nx.boom()\n")
        self.assertNotEqual(res.rc, 0)

    def test_scenario_quoting_roundtrip(self):
        res = run_script("var r = uds(0x7E0, 0x7E8, 'a')\nlog(r)\n",
                         {"uds": {"a": {"reply": "it's \\ \"q\"\nline"}}})
        self.assertEqual(res.logs, ["it's \\ \"q\"\nline"])


if __name__ == "__main__":
    unittest.main(verbosity=1)
