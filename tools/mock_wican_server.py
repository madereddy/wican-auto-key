#!/usr/bin/env python3
"""
Zero-dependency offline mock of a MeatPi WiCAN PRO v6 (6.0.0-beta.19+) HTTP API.

Routes follow docs.meatpi.com (WiCAN PRO > Reference > HTTP API): battery
voltage lives at GET /api/battery (NOT /api/status), scripts are files under
/data/scripts uploaded with POST /api/fs/upload, /api/scripts/check compiles,
and /api/scripts/run is synchronous (409 while another script runs).

Allows end-to-end testing of `tools/provision_wican.py`, curl scripts, and API
workflows right from your laptop without the WiCAN PRO or car handy.

Usage:
    python3 tools/mock_wican_server.py --port 18080 --token test-token

Simulated car (runs the REAL uploaded Berry scripts, see tools/sim_car.py;
needs the simulator: tools/berry_sim/build_berry.sh):
    python3 tools/mock_wican_server.py --sim-car toyota_2015_main_body --preload
  Test-only control routes (not part of WiCAN's API, same auth):
    GET  /sim/state                       the car: doors, trunk, lights, alarm, events
    POST /sim/state {"power": "idling"}   asleep | awake | idling | moving, doors, alarm_*, obd_11bit
    POST /sim/fob   {"action": "lock"}    key fob lock / unlock (arms / disarms the alarm)
"""
import re
import argparse
import threading
import base64
import json
import math
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import urlparse


class MockWicanState:
    def __init__(self, token: str = "", basic_user: str = "admin", basic_pass: str = "", car=None):
        self.token = token
        self.car = car  # tools/sim_car.SimCar, or None for canned script output
        self.run_lock = threading.Lock()
        self.basic_user = basic_user
        self.basic_pass = basic_pass
        self.started_at = time.time()
        self.scripts: dict[str, str] = {
            "hello": "log('hello from mock wican pro v6')\n",
        }
        # Fields the tools read, set up the way SETUP_RUNBOOK.md asks for.
        self.sleep = {"enabled": True, "sleep_v": 12.2, "wake_v": 13.2, "critical_v": 11.9}
        self.ble = {"enabled": True, "passkey_factory": False}
        self.run_history: list[str] = []
        self.battery_voltage = 12.64
        self.autopid_config: dict = {
            "vehicle": "2015 Toyota Sedan (Mock)",
            "protocol": "ISO15765-4 CAN 11/500",
            "enabled": True,
            "pause_voltage": 13.0,
            "rows": [],
        }

    def check_auth(self, auth_header: str | None) -> bool:
        if not self.token and not self.basic_pass:
            return True
        if not auth_header:
            return False
        if self.token and auth_header == f"Bearer {self.token}":
            return True
        if self.basic_pass and auth_header.startswith("Basic "):
            expected = base64.b64encode(
                f"{self.basic_user}:{self.basic_pass}".encode("utf-8")
            ).decode("ascii")
            return auth_header == f"Basic {expected}"
        return False


def make_handler(state: MockWicanState):
    class Handler(BaseHTTPRequestHandler):
        def log_message(self, fmt, *args):
            # Keep quiet unless verbose needed
            pass

        def _send_json(self, code: int, obj):
            raw = json.dumps(obj, indent=2).encode("utf-8")
            self.send_response(code)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(raw)))
            self.end_headers()
            self.wfile.write(raw)

        def _require_auth(self) -> bool:
            if not state.check_auth(self.headers.get("Authorization")):
                self._send_json(401, {"error": "Unauthorized (v6 beta.19+ requires App Token or Basic auth)"})
                return False
            return True

        def _read_body(self) -> bytes:
            length = int(self.headers.get("Content-Length", "0"))
            return self.rfile.read(length) if length > 0 else b""

        def do_GET(self):
            if not self._require_auth():
                return
            path = urlparse(self.path).path

            if path == "/api/info":
                self._send_json(200, {
                    "device": "WiCAN-PRO",
                    "firmware": "6.0.0-beta.19-mock",
                    "ble_http": True,
                    "scripts_enabled": True,
                    "uptime_s": int(time.time() - state.started_at),
                })
                return

            if path == "/api/status":
                # Real /api/status carries sleep/radio bits but NO battery voltage.
                self._send_json(200, {
                    "bits": {"awake": True, "sleep": False, "ble_enabled": True,
                             "ble_connected": False, "wake_voltage_ok": True},
                    "uptime": "00:00:42",
                    "version": "v6.00p-mock",
                })
                return

            if path == "/api/battery":
                volts = state.car.battery_voltage() if state.car else state.battery_voltage
                self._send_json(200, {"voltage": volts})
                return

            if path == "/api/can":
                ready = state.car.can_ready if state.car else True
                self._send_json(200, {"enabled": ready, "running": ready, "silent": False,
                                      "baud_auto": False, "baud_kbps": 500})
                return

            if path == "/api/sleep":
                self._send_json(200, state.sleep)
                return

            if path == "/api/ble":
                self._send_json(200, state.ble)
                return

            if path == "/sim/state" and state.car:
                self._send_json(200, state.car.state())
                return

            if path == "/api/scripts":
                self._send_json(200, {
                    "scripts": [{"name": k, "size": len(v)} for k, v in sorted(state.scripts.items())],
                    "dir": "/data/scripts",
                    "busy": False,
                    "enabled": True,
                    "max_runtime_ms": 10000,
                })
                return

            if path.startswith("/api/scripts/"):
                name = path.split("/api/scripts/", 1)[1].strip("/")
                if name in state.scripts:
                    self._send_json(200, {"name": name, "source": state.scripts[name]})
                else:
                    self._send_json(404, {"error": f"Script '{name}' not found"})
                return

            if path == "/api/autopid":
                self._send_json(200, {
                    "enabled": True,
                    "paused": False,
                    "state": "running",
                })
                return

            if path == "/api/autopid/config":
                self._send_json(200, state.autopid_config)
                return

            if path == "/api/autopid/data":
                t = time.time() - state.started_at
                self._send_json(200, {
                    "RPM": round(820.0 + abs(math.sin(t * 0.4)) * 1800.0, 1),
                    "Speed": round(abs(math.sin(t * 0.25)) * 88.0, 1),
                    "CoolantTemp": 90.5,
                    "CVT_Fluid_Temp": 41.2,
                    "IntakeAirTemp": 28.0,
                    "EngineLoad": 31.5,
                    "ThrottlePos": 21.0,
                    "STFT_B1": 0.8,
                    "LTFT_B1": 1.6,
                    "FuelLevel": 72.0,
                })
                return

            self._send_json(404, {"error": f"Unknown endpoint {path}"})

        def do_POST(self):
            if not self._require_auth():
                return
            path = urlparse(self.path).path
            body = self._read_body()
            try:
                payload = json.loads(body.decode("utf-8")) if body else {}
            except json.JSONDecodeError:
                payload = {"raw": body.decode("utf-8", errors="replace")}

            if path == "/api/scripts/check":
                src = payload.get("src", "") if isinstance(payload, dict) else ""
                # Crude stand-in for the Berry compiler: block balance only.
                opens = sum(1 for ln in src.splitlines()
                            if ln.split("#", 1)[0].strip().split(" ", 1)[0] in ("def", "if", "while", "for"))
                ends = sum(1 for ln in src.splitlines() if ln.split("#", 1)[0].strip().startswith("end"))
                if opens != ends:
                    self._send_json(200, {"ok": False, "error": "syntax_error: unbalanced blocks"})
                else:
                    self._send_json(200, {"ok": True})
                return

            if path == "/api/fs/mkdir":
                self._send_json(200, {"ok": True})
                return

            if path == "/api/fs/upload":
                from urllib.parse import parse_qs
                target = parse_qs(urlparse(self.path).query).get("path", [""])[0]
                if not target.startswith("/data/scripts/") or not target.endswith(".be"):
                    self._send_json(400, {"error": "mock only stores /data/scripts/<name>.be"})
                    return
                name = target[len("/data/scripts/"):-3]
                state.scripts[name] = body.decode("utf-8", errors="replace")
                self._send_json(200, {"ok": True, "size": len(body), "path": target})
                return

            if path == "/api/scripts/run":
                name = payload.get("name", "")
                if name not in state.scripts:
                    self._send_json(404, {"error": f"Script '{name}' not installed"})
                    return
                if state.car is not None:
                    # Synchronous like WiCAN; one script at a time (409 while busy).
                    if not state.run_lock.acquire(blocking=False):
                        self._send_json(409, {"error": "busy: another script is running"})
                        return
                    try:
                        state.run_history.append(name)
                        code, body = state.car.run(name, state.scripts[name])
                    finally:
                        state.run_lock.release()
                    self._send_json(code, body)
                    return
                state.run_history.append(name)
                output = f"{name}: mock ok"
                if name == "veh_info":
                    # Realistic: the run output is the script's log() lines, one per line.
                    lines = re.findall(r"^\s*log\('((?:[^'\\]|\\.)*)'\)", state.scripts[name], re.M)
                    output = "\n".join(lines) or output
                self._send_json(200, {"ok": True, "name": name, "output": output})
                return

            if path in ("/sim/state", "/sim/fob") and state.car is not None:
                try:
                    if path == "/sim/fob":
                        state.car.fob(str(payload.get("action", "")))
                    else:
                        state.car.set(**payload)
                except (ValueError, TypeError) as e:
                    self._send_json(400, {"error": str(e)})
                    return
                self._send_json(200, state.car.state())
                return

            if path in ("/api/scripts", "/api/scripts/save"):
                name = payload.get("name", "").strip()
                source = payload.get("source") or payload.get("code") or payload.get("content") or ""
                if not name:
                    self._send_json(400, {"error": "Missing script name"})
                    return
                state.scripts[name] = source
                self._send_json(200, {"ok": True, "name": name, "bytes": len(source)})
                return

            if path == "/api/autopid/config":
                state.autopid_config = payload
                self._send_json(200, {"ok": True})
                return

            self._send_json(404, {"error": f"Unknown POST endpoint {path}"})

        def do_PUT(self):
            if not self._require_auth():
                return
            path = urlparse(self.path).path
            body = self._read_body()
            if path.startswith("/api/scripts/"):
                name = path.split("/api/scripts/", 1)[1].strip("/")
                text = body.decode("utf-8", errors="replace")
                try:
                    parsed = json.loads(text)
                    if isinstance(parsed, dict):
                        text = parsed.get("source") or parsed.get("code") or parsed.get("content") or text
                except json.JSONDecodeError:
                    pass
                state.scripts[name] = text
                self._send_json(200, {"ok": True, "name": name, "bytes": len(text)})
                return
            self._send_json(404, {"error": f"Unknown PUT endpoint {path}"})

    return Handler


def make_state(token: str = "", sim_car: str | None = None, preload: bool = False) -> MockWicanState:
    car = None
    if sim_car:
        from sim_car import SimCar, load_pack_scripts  # needs the Berry simulator
        car = SimCar(pack=sim_car)
    state = MockWicanState(token=token, car=car)
    if preload:
        if not sim_car:
            raise ValueError("--preload needs --sim-car <pack>")
        state.scripts.update(load_pack_scripts(sim_car))
    return state


def start_server(state: MockWicanState, host: str = "127.0.0.1", port: int = 0) -> ThreadingHTTPServer:
    """Starts the mock in a daemon thread (port 0 = any free port); for tests."""
    server = ThreadingHTTPServer((host, port), make_handler(state))
    threading.Thread(target=server.serve_forever, daemon=True).start()
    return server


def main():
    parser = argparse.ArgumentParser(description="Offline Mock WiCAN PRO v6 HTTP server")
    parser.add_argument("--host", default="127.0.0.1")
    parser.add_argument("--port", type=int, default=18080)
    parser.add_argument("--token", default="", help="Optional Bearer token to require (mimics v6 beta.19+)")
    parser.add_argument("--sim-car", metavar="PACK", help="Run uploaded scripts against a simulated car (tools/sim_car.py)")
    parser.add_argument("--preload", action="store_true", help="With --sim-car: install the pack's veh_*.be scripts at start")
    args = parser.parse_args()

    state = make_state(args.token, args.sim_car, args.preload)
    server = ThreadingHTTPServer((args.host, args.port), make_handler(state))
    car = f", simulated car {args.sim_car}" if args.sim_car else ""
    print(f"Mock WiCAN PRO v6 listening on http://{args.host}:{args.port} (auth={'Bearer' if args.token else 'open'}{car})")
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass
    finally:
        server.server_close()


if __name__ == "__main__":
    main()
