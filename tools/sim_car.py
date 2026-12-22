#!/usr/bin/env python3
"""A simulated car for end-to-end tests: runs the REAL pack scripts.

`SimCar.run(name, source)` executes a Berry script in the pinned upstream
interpreter (tools/berry_sim, the same simulator as test_berry_behaviour.py),
answering its OBD / UDS / body-ECU requests from the car's current state, and
then applies the frames the script actually transmitted to that state: doors,
trunk, lights, horn, alarm. `tools/mock_wican_server.py --sim-car <pack>`
serves it over WiCAN's HTTP API so provision_wican.py, Home Assistant and the
app's own logic can be tested against a "car" with no hardware.

What the car does with a frame is modelled from the pack's own frame layout,
which is itself UNVERIFIED on real cars (see the pack READMEs). The simulator
proves the app and the scripts agree with each other; it proves nothing about
the real car.

States (`power`):
  asleep  ignition off, ECM asleep: OBD gets no answer (the interlock proceeds)
  awake   ignition on / just parked: RPM 0, speed 0
  idling  engine running in Park: RPM 750, ~14.1 V
  moving  driving: RPM 1800, speed 40 km/h
"""
from __future__ import annotations

import re
import sys
from dataclasses import dataclass, field
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import test_berry_behaviour as sim  # noqa: E402

POWER_STATES = ("asleep", "awake", "idling", "moving")
DOOR_STATES = ("locked", "driver_unlocked", "unlocked")
VOLTS = {"asleep": 12.45, "awake": 12.6, "idling": 14.1, "moving": 14.2}
OBD = {
    # state: (RPM reply, speed reply); None = no answer (ECM asleep)
    "asleep": (None, None),
    "awake": ("41 0C 00 00", "41 0D 00"),
    "idling": ("41 0C 0B B8", "41 0D 00"),     # 0x0BB8 / 4 = 750 rpm
    "moving": ("41 0C 1C 20", "41 0D 28"),     # 1800 rpm, 40 km/h
}
MAX_RUNTIME_MS = 10_000  # WiCAN PRO's default script budget
MAX_OUTPUT = 4096        # a run returns at most 4 KB of log output

# Corolla body-ECU data the simulator reports to KWP 21 reads. INVENTED for
# the simulator (the real car's LIDs are unknown): LID 05 byte 4 bit 7 follows
# the locks, LID 0A carries a counter, LID 10 never changes.
SIM_LOCK_LID = 0x05


@dataclass
class SimEvent:
    run: int
    kind: str
    detail: str = ""

    def to_json(self):
        return {"run": self.run, "kind": self.kind, "detail": self.detail}


@dataclass
class SimCar:
    pack: str
    power: str = "asleep"
    doors: str = "locked"           # locked | driver_unlocked | unlocked
    trunk_open: bool = False
    lights_on: bool = False
    horn_on: bool = False
    alarm_armed: bool = True        # armed by the fob lock
    alarm_sounding: bool = False
    # Unknown on the real Corolla (SAFETY_AND_CALIBRATION.md Phase 2): does an
    # unlock over the diagnostic bus set the armed alarm off?
    alarm_on_can_unlock: bool = False
    # Honda: does the engine computer answer OBD on 11-bit ids at all?
    obd_11bit: bool = True
    # The body ECU answers active tests with a negative response (7F 30 22,
    # conditions not correct) and does nothing.
    body_refuses: bool = False
    # WiCAN's own CAN Interface may transmit (on, Normal, fixed 500 kbit/s).
    can_ready: bool = True
    runs: int = 0
    events: list[SimEvent] = field(default_factory=list)
    counter: int = 0

    # ------------------------------------------------------------- state --
    def battery_voltage(self) -> float:
        return VOLTS[self.power]

    def set(self, **kw) -> None:
        for k, v in kw.items():
            if k == "power" and v not in POWER_STATES:
                raise ValueError(f"power must be one of {POWER_STATES}")
            if k == "doors" and v not in DOOR_STATES:
                raise ValueError(f"doors must be one of {DOOR_STATES}")
            if k not in self.state():
                raise ValueError(f"unknown car field {k!r}")
            if k in ("runs", "events"):
                raise ValueError(f"{k} is read-only")
            setattr(self, k, v)

    def fob(self, action: str) -> None:
        """The key fob: lock arms the alarm, unlock disarms it and stops it."""
        if action == "lock":
            self.doors, self.alarm_armed = "locked", True
        elif action == "unlock":
            self.doors, self.alarm_armed, self.alarm_sounding = "unlocked", False, False
        else:
            raise ValueError("fob action must be lock or unlock")
        self.events.append(SimEvent(self.runs, f"fob_{action}"))

    def state(self) -> dict:
        return {
            "pack": self.pack, "power": self.power, "doors": self.doors,
            "trunk_open": self.trunk_open, "lights_on": self.lights_on, "horn_on": self.horn_on,
            "alarm_armed": self.alarm_armed, "alarm_sounding": self.alarm_sounding,
            "alarm_on_can_unlock": self.alarm_on_can_unlock, "obd_11bit": self.obd_11bit,
            "body_refuses": self.body_refuses, "can_ready": self.can_ready,
            "battery_voltage": self.battery_voltage(), "runs": self.runs,
            "events": [e.to_json() for e in self.events],
        }

    # ---------------------------------------------------------- scenario --
    def scenario(self) -> dict:
        """What the car answers during the next run (Berry simulator format)."""
        rpm, speed = OBD[self.power]
        obd = {}
        if rpm is not None:
            obd = {"01 0C": {"reply": rpm}, "01 0D": {"reply": speed},
                   "03": {"reply": "43 00"}, "07": {"reply": "47 00"}}
        sc: dict = {"can_tx_refused": not self.can_ready, "uds": dict(obd) if self.obd_11bit else {}, "uds_ext": dict(obd)}
        if self.pack.startswith("toyota_"):
            self.counter = (self.counter + 1) & 0xFF
            by_tx = {f"400221{lid:02X}00000000": None for lid in range(256)}
            lock = "80" if self.doors == "locked" else "00"
            by_tx[f"400221{SIM_LOCK_LID:02X}00000000"] = f"58 05 61 {SIM_LOCK_LID:02X} {lock} 12 00"
            by_tx["4002210A00000000"] = f"58 04 61 0A {self.counter:02X} 00"
            by_tx["4002211000000000"] = "58 04 61 10 AA 55"
            sc["rx_by_tx"] = by_tx
            # reply to any active test
            sc["rx"] = "58 03 7F 30 22" if self.body_refuses else "58 02 70 11"
        return sc

    # -------------------------------------------------------------- runs --
    def run(self, name: str, source: str) -> tuple[int, dict]:
        """Runs one script. Returns (HTTP status, JSON body) like WiCAN."""
        self.runs += 1
        res = sim.run_script(source, self.scenario())
        if res.rc != 0:
            err = (res.stderr.strip() or res.stdout.strip().splitlines()[-1:] or ["error"])
            err = _wican_error(err if isinstance(err, str) else err[0])
            self.events.append(SimEvent(self.runs, "script_error", f"{name}: {err[:200]}"))
            return 200, {"ok": False, "name": name, "output": "\n".join(res.logs), "error": err[:300]}
        if res.runtime_ms() > MAX_RUNTIME_MS:
            self.events.append(SimEvent(self.runs, "budget_exceeded", name))
            return 200, {"ok": False, "name": name, "output": "\n".join(res.logs),
                         "error": f"runtime budget exceeded ({res.runtime_ms()} ms)"}
        for e in res.can_tx:
            self._apply_frame(e[1], e[3])
        for e in res.actuations:
            if e[0] in ("uds", "uds_ext", "obd_request"):
                self.events.append(SimEvent(self.runs, "diag_actuation", f"{e[0]} {e[1]:#x} {e[3]}"))
        self.events.append(SimEvent(self.runs, "ran", name))
        return 200, {"ok": True, "name": name, "output": "\n".join(res.logs)[:MAX_OUTPUT],
                     "runtime_ms": res.runtime_ms(), "frames": len(res.can_tx)}

    def _apply_frame(self, can_id: int, hexstr: str) -> None:
        if not self.pack.startswith("toyota_") or can_id != 0x750:
            self.events.append(SimEvent(self.runs, "unmodelled_frame", f"{can_id:#x} {hexstr}"))
            return
        b = bytes.fromhex(hexstr)
        if len(b) < 4 or b[0] != 0x40:
            self.events.append(SimEvent(self.runs, "unmodelled_frame", hexstr))
            return
        service, lid = b[2], b[3]
        if service == 0x21:
            return  # read: no effect on the car
        if service != 0x30:
            self.events.append(SimEvent(self.runs, "unmodelled_frame", hexstr))
            return
        if self.body_refuses:
            self.events.append(SimEvent(self.runs, "body_refused", hexstr))
            return
        c1 = b[5] if len(b) > 5 else 0
        c2 = b[6] if len(b) > 6 else 0
        if lid == 0x11:
            if c1 & 0x80:
                self._doors("locked")
            if c1 & 0x40:
                self._doors("unlocked")
            elif c1 & 0x20 and self.doors == "locked":
                self._doors("driver_unlocked")  # published for a Prius Plug-in
            if c2 & 0x80 and not self.trunk_open:
                self.trunk_open = True
                self.events.append(SimEvent(self.runs, "trunk_opened"))
            other = (c1 & ~0xE0) | ((c2 & ~0x80) << 8)
            if other:
                self.events.append(SimEvent(self.runs, "unknown_body_bit", hexstr))
        elif lid == 0x15:
            on = bool(c1 & 0x40)
            if on != self.lights_on:
                self.lights_on = on
                self.events.append(SimEvent(self.runs, "lights_on" if on else "lights_off"))
        elif lid == 0x06:
            on = bool(c1 & 0x20)
            if on and not self.horn_on:
                self.events.append(SimEvent(self.runs, "horn"))
            self.horn_on = on
        else:
            self.events.append(SimEvent(self.runs, "unmodelled_frame", hexstr))

    def _doors(self, to: str) -> None:
        if self.doors == to:
            return
        self.doors = to
        kind = "driver_door_unlocked" if to == "driver_unlocked" else f"doors_{to}"
        self.events.append(SimEvent(self.runs, kind))
        if to != "locked" and self.alarm_armed and self.alarm_on_can_unlock:
            self.alarm_sounding = True
            self.events.append(SimEvent(self.runs, "alarm_sounding"))
        if to == "locked":
            self.alarm_sounding = False


def _wican_error(msg: str) -> str:
    """'<tmp>/case.be:142: ...' -> 'string:<line in the script>: ...' (WiCAN's form)."""
    offset = (sim.PRELUDE.read_text(encoding="utf-8") + "\n").count("\n")
    return re.sub(r"\S*case\.be:(\d+)", lambda m: f"string:{int(m.group(1)) - offset}", msg)


def load_pack_scripts(pack: str) -> dict[str, str]:
    d = sim.BERRY_DIR / pack
    if not d.is_dir() or pack.startswith("_"):
        raise ValueError(f"unknown pack {pack!r}")
    return {p.stem: p.read_text(encoding="utf-8") for p in sorted(d.glob("veh_*.be"))}
