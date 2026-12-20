#!/usr/bin/env python3
"""
Honda i-HDS (J2534) / WiCAN CAN Monitor log parser for 29-bit diagnostics.

Honda talks to its modules on 29-bit ids: requests 0x18DA<target>F1, replies
0x18DAF1<target> (tester F1). Capture i-HDS "Unit Output Control" (door lock,
unlock, tailgate, lights, horn) through WiCAN PRO's J2534 driver, or record a
CAN Monitor trace, then run this to get:

  * every request / reply pair, with UDS service names and negative-response codes,
  * which modules were addressed (and whether the linter would allow them),
  * the `allowed_uds_ext_ids` entries for vehicle.json,
  * ready-to-review Berry `uds_ext(...)` lines for the actuating requests.

Two input shapes are understood (auto-detected per file, or forced):
  --iso15765  J2534 ISO15765 messages: 4-byte id then the UDS payload, no PCI
              e.g. `18 DA 40 F1 2F 12 34 03 01`
  --raw-can   raw 8-byte CAN frames WITH ISO-TP PCI, e.g. a CAN Monitor CSV
              e.g. `18DA40F1, 8, 05 2F 12 34 03 01 00 00` (multi-frame is reassembled)
Lines may carry timestamps, TX/RX labels or commas; anything else is ignored.

The real WiCAN J2534 log layout has not been seen yet: if this prints nothing
for your capture, send the first lines of the log and the parser gets adjusted.

Usage:
    python3 tools/parse_hds_log.py --self-test
    python3 tools/parse_hds_log.py path/to/capture.log [--raw-can | --iso15765]
"""
import argparse
import re
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import verify_berry_scripts as lint  # noqa: E402

SERVICES = {
    0x01: "OBD current data", 0x03: "OBD stored DTCs", 0x07: "OBD pending DTCs", 0x09: "OBD vehicle info",
    0x10: "DiagnosticSessionControl", 0x11: "ECUReset", 0x14: "ClearDTCs", 0x19: "ReadDTCInformation",
    0x22: "ReadDataByIdentifier", 0x27: "SecurityAccess", 0x28: "CommunicationControl",
    0x2E: "WriteDataByIdentifier", 0x2F: "InputOutputControlByIdentifier", 0x30: "IOControlByLocalId (KWP)",
    0x31: "RoutineControl", 0x3E: "TesterPresent", 0x85: "ControlDTCSetting",
}
NRC = {
    0x10: "generalReject", 0x11: "serviceNotSupported", 0x12: "subFunctionNotSupported",
    0x13: "incorrectMessageLength", 0x22: "conditionsNotCorrect", 0x24: "requestSequenceError",
    0x31: "requestOutOfRange", 0x33: "securityAccessDenied", 0x35: "invalidKey",
    0x78: "responsePending", 0x7E: "subFunctionNotSupportedInActiveSession",
    0x7F: "serviceNotSupportedInActiveSession",
}

ID_RE = re.compile(
    r"(?<![0-9A-Fa-f])(?:0x)?(18\s?D[AB]\s?[0-9A-Fa-f]{2}\s?[0-9A-Fa-f]{2})(?![0-9A-Fa-f])", re.I
)
BYTE_RE = re.compile(r"(?<![0-9A-Za-z])[0-9A-Fa-f]{2}(?![0-9A-Za-z])")

SAMPLE_ISO15765 = """
# i-HDS Unit Output Control: Door Lock (made-up bytes, layout example only)
12.001 TX 18 DA 40 F1 10 03
12.020 RX 18 DA F1 40 50 03 00 32 01 F4
12.100 TX 18 DA 40 F1 2F 50 12 03 01
12.130 RX 18 DA F1 40 6F 50 12 03 01
12.900 TX 18 DA 40 F1 2F 50 12 00
12.930 RX 18 DA F1 40 6F 50 12 00
13.500 TX 18 DA 40 F1 27 01
13.520 RX 18 DA F1 40 7F 27 33
14.000 TX 18 DA 30 F1 2F 01 01 03 01
"""

SAMPLE_RAW = """
time,id,dlc,data
1.000,18DA40F1,8,02 10 03 00 00 00 00 00
1.010,18DAF140,8,06 50 03 00 32 01 F4 00
1.100,18DA40F1,8,05 2F 50 12 03 01 00 00
1.120,18DAF140,8,05 6F 50 12 03 01 00 00
2.000,18DA60F1,8,03 22 F1 81 00 00 00 00
2.010,18DAF160,8,10 13 62 F1 81 33 38 38
2.011,18DA60F1,8,30 00 00 00 00 00 00 00
2.020,18DAF160,8,21 30 39 2D 54 39 30 2D
2.030,18DAF160,8,22 41 30 31 30 00 00 AA
"""


def _frames(lines):
    """Yields (lineno, can_id:int, data:list[int]) for every line with a 29-bit id."""
    for lineno, raw in enumerate(lines, 1):
        line = raw.strip()
        if not line or line.startswith("#"):
            continue
        m = ID_RE.search(line)
        if not m:
            continue
        can_id = int(re.sub(r"\s", "", m.group(1)), 16)
        rest = line[m.end():]
        # A lone DLC column ("8") before the data is not a data byte.
        rest = re.sub(r"^[\s,;:]*\d\s*[,;]", " ", rest)
        data = [int(b, 16) for b in BYTE_RE.findall(rest)]
        if data:
            yield lineno, can_id, data


def _reassemble(frames):
    """Raw ISO-TP frames -> (lineno, id, payload). Flow-control frames are dropped."""
    pending: dict[int, tuple[int, int, list[int]]] = {}
    for lineno, can_id, data in frames:
        pci = data[0] >> 4
        if pci == 0:
            n = data[0] & 0x0F
            yield lineno, can_id, data[1:1 + n]
        elif pci == 1 and len(data) >= 2:
            total = ((data[0] & 0x0F) << 8) | data[1]
            pending[can_id] = (lineno, total, data[2:])
        elif pci == 2 and can_id in pending:
            start, total, buf = pending[can_id]
            buf = buf + data[1:]
            if len(buf) >= total:
                del pending[can_id]
                yield start, can_id, buf[:total]
            else:
                pending[can_id] = (start, total, buf)
        # pci 3 = flow control: tester bookkeeping, not a message


def parse(lines, mode="auto"):
    frames = list(_frames(lines))
    if mode == "auto":
        mode = "raw" if frames and all(len(d) == 8 for _, _, d in frames) else "iso15765"
    msgs = list(_reassemble(frames)) if mode == "raw" else frames
    events = []
    for lineno, can_id, payload in msgs:
        if not payload:
            continue
        hi = (can_id >> 16) & 0xFF
        a, b = (can_id >> 8) & 0xFF, can_id & 0xFF
        if hi == 0xDA and b == 0xF1:
            kind, module = "req", a
        elif hi == 0xDB and b == 0xF1:
            kind, module = "req_functional", a
        elif hi == 0xDA and a == 0xF1:
            kind, module = "rsp", b
        else:
            continue
        events.append({"line": lineno, "id": can_id, "kind": kind, "module": module, "payload": payload})
    return mode, events


def hexs(bs):
    return " ".join(f"{x:02X}" for x in bs)


def describe(ev):
    p = ev["payload"]
    svc = p[0]
    if ev["kind"] == "rsp":
        if svc == 0x7F and len(p) >= 3:
            return f"NEGATIVE to {SERVICES.get(p[1], hex(p[1]))}: NRC 0x{p[2]:02X} {NRC.get(p[2], '')}".rstrip()
        req = svc - 0x40
        text = "".join(chr(x) for x in p[3:] if 0x20 <= x < 0x7F) if svc == 0x62 else ""
        return f"POSITIVE {SERVICES.get(req, hex(req))}" + (f'  "{text}"' if text else "")
    name = SERVICES.get(svc, f"service 0x{svc:02X}")
    if svc in lint.FORBIDDEN_SERVICE_NAMES:
        name += "  [never allowed in pack scripts]"
    elif svc in lint.READ_SERVICES:
        name += "  [read]"
    elif svc in lint.ACTUATION_SERVICES:
        name += "  [ACTUATES]"
    return name


def report(events) -> dict:
    """Returns a summary dict (also used by the self-test)."""
    modules: dict[int, dict] = {}
    actuating: list[tuple[int, list[int]]] = []
    forbidden: list[tuple[int, list[int]]] = []
    for ev in events:
        m = modules.setdefault(ev["module"], {"requests": 0, "positive": 0, "negative": 0})
        if ev["kind"] == "rsp":
            m["negative" if ev["payload"][0] == 0x7F else "positive"] += 1
            continue
        m["requests"] += 1
        svc = ev["payload"][0]
        key = (ev["module"], ev["payload"])
        if svc in lint.FORBIDDEN_SERVICE_NAMES and key not in forbidden:
            forbidden.append(key)
        elif svc in lint.ACTUATION_SERVICES and ev["kind"] == "req" and key not in actuating:
            actuating.append(key)
    allowed, blocked = [], []
    for mod in sorted({m for m, _ in actuating}):
        req_id = lint.UDS29_PHYS_BASE | (mod << 8)
        problem = lint.uds29_id_problem(req_id)
        (blocked if problem else allowed).append((req_id, problem))
    return {"modules": modules, "actuating": actuating, "forbidden": forbidden,
            "allowed_ids": allowed, "blocked_ids": blocked}


def print_report(events, mode, name):
    print(f"Decoded {len(events)} 29-bit diagnostic messages from {name} ({mode} input):\n")
    for ev in events:
        arrow = {"req": "TX", "req_functional": "TX*", "rsp": "RX"}[ev["kind"]]
        print(f"  L{ev['line']:>5} {arrow:<3} 0x{ev['id']:08X}  {hexs(ev['payload']):<30} {describe(ev)}")
    s = report(events)
    print("\nModules seen:")
    for mod, c in sorted(s["modules"].items()):
        tag = lint.PROTECTED_29BIT_TARGETS.get(mod, "")
        print(f"  0x{mod:02X}  requests={c['requests']} positive={c['positive']} negative={c['negative']}"
              + (f"  (protected: {tag})" if tag else ""))
    if s["forbidden"]:
        print("\nNever allowed in pack scripts (the linter rejects these; a human review decides what next):")
        for mod, p in s["forbidden"]:
            print(f"  0x{mod:02X}: {hexs(p)}  ({lint.FORBIDDEN_SERVICE_NAMES[p[0]]})")
    if s["blocked_ids"]:
        print("\nActuating requests to modules no pack may list (protected):")
        for req_id, problem in s["blocked_ids"]:
            print(f"  0x{req_id:08X}: {problem}")
    if s["allowed_ids"]:
        print('\nvehicle.json  "allowed_uds_ext_ids": [' +
              ", ".join(f'"0x{r:08X}"' for r, _ in s["allowed_ids"]) + "]")
        print("\nBerry lines for the actuating requests (review each against what the car did):")
        ok = {r for r, _ in s["allowed_ids"]}
        for mod, p in s["actuating"]:
            req_id = lint.UDS29_PHYS_BASE | (mod << 8)
            if req_id in ok:
                print(f"  uds_ext(0x{req_id:08X}, 0x{0x18DAF100 | mod:08X}, '{hexs(p)}')")
        print("\nNote: uds_ext() is one request at a time. If the module drops the extended session")
        print("between requests, hold it with obd_claim(tx, rx, true) + obd_request(...) instead.")
    return s


def self_test() -> int:
    mode, ev = parse(SAMPLE_ISO15765.splitlines())
    assert mode == "iso15765", mode
    assert len(ev) == 9, len(ev)
    s = report(ev)
    assert [hexs(p) for _, p in s["actuating"]] == ["10 03", "2F 50 12 03 01", "2F 50 12 00", "2F 01 01 03 01"], s
    assert [(m, hexs(p)) for m, p in s["forbidden"]] == [(0x40, "27 01")], s["forbidden"]
    assert [r for r, _ in s["allowed_ids"]] == [0x18DA40F1], s["allowed_ids"]
    assert [r for r, _ in s["blocked_ids"]] == [0x18DA30F1], s["blocked_ids"]
    assert "securityAccessDenied" in describe(ev[7]), describe(ev[7])

    mode, ev = parse(SAMPLE_RAW.splitlines())
    assert mode == "raw", mode
    payloads = [hexs(e["payload"]) for e in ev]
    assert payloads[:4] == ["10 03", "50 03 00 32 01 F4", "2F 50 12 03 01", "6F 50 12 03 01"], payloads
    part = ev[-1]
    assert part["kind"] == "rsp" and part["module"] == 0x60, part
    assert '"38809-T90-A010' in describe(part), describe(part)
    print("parse_hds_log.py --self-test PASSED (ISO15765 + raw ISO-TP reassembly).")
    return 0


def main() -> int:
    ap = argparse.ArgumentParser(description="Parse Honda 29-bit diagnostic captures (i-HDS / CAN Monitor)")
    ap.add_argument("logfile", nargs="?")
    ap.add_argument("--self-test", action="store_true")
    g = ap.add_mutually_exclusive_group()
    g.add_argument("--raw-can", action="store_true", help="frames carry ISO-TP PCI (CAN Monitor)")
    g.add_argument("--iso15765", action="store_true", help="J2534 ISO15765 messages without PCI")
    args = ap.parse_args()
    if args.self_test:
        return self_test()
    if not args.logfile:
        ap.print_help()
        return 1
    path = Path(args.logfile)
    mode = "raw" if args.raw_can else "iso15765" if args.iso15765 else "auto"
    mode, events = parse(path.read_text(encoding="utf-8", errors="replace").splitlines(), mode)
    if not events:
        print("No 29-bit 0x18DAxxF1 / 0x18DAF1xx diagnostic frames found. Send the first lines of the log.")
        return 0
    print_report(events, mode, path.name)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
