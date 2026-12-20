#!/usr/bin/env python3
"""
Toyota Techstream J2534 & WiCAN CAN Monitor Log Parser for Main Body ECU (0x750 / 0x758).

Extracts Toyota Service 0x30 (InputOutputControlByLocalIdentifier) active-test frames,
matches positive 0x70 / negative 0x7F responses on 0x758, and prints ready-to-paste
Berry `can_tx(0x750, false, "...")` lines (especially for capturing Driver-Door-Only Unlock).

Usage:
    python3 tools/parse_techstream_log.py --self-test
    python3 tools/parse_techstream_log.py path/to/techstream_capture.log
"""
import argparse
import re
import sys
from pathlib import Path

KNOWN_LIDS = {
    "11": "Door Lock / Trunk Control",
    "06": "Horn / Security Buzzer",
    "15": "Exterior Headlights / Taillights",
    "12": "Power Windows / Mirrors",
}

NRC_CODES = {
    "11": "serviceNotSupported",
    "12": "subFunctionNotSupported",
    "13": "incorrectMessageLengthOrInvalidFormat",
    "22": "conditionsNotCorrect (check ignition/speed/door state)",
    "31": "requestOutOfRange",
    "33": "securityAccessDenied",
    "78": "responsePending",
}

SAMPLE_LOG = """
# Sample Techstream J2534 + WiCAN CAN Monitor capture (2015 Toyota Main Body 0x750)
00 00 07 50 40 05 30 11 00 40 00 00
00 00 07 58 40 02 70 11 00 00 00 00
750 40 05 30 11 00 20 00 00
758 40 02 70 11 00 00 00 00
750 40 05 30 15 00 40 00 00
758 40 03 7F 30 22 00 00 00
"""


def parse_lines(lines: list[str]) -> list[dict]:
    events = []
    # Matches either 4-byte J2534 header `00 00 07 50 ...` or standard `750 ...` / `0x750 ...`
    hex_tok = re.compile(r"\b[0-9A-Fa-f]{2}\b")

    for lineno, raw in enumerate(lines, 1):
        line = raw.strip()
        if not line or line.startswith("#"):
            continue

        # Detect J2534 4-byte header 00 00 07 50 / 00 00 07 58
        m_j = re.search(r"\b00\s+00\s+07\s+(50|58)\s+((?:[0-9A-Fa-f]{2}\s*){2,8})", line)
        if m_j:
            can_id = f"7{m_j.group(1)}"
            data = [b.upper() for b in hex_tok.findall(m_j.group(2))][:8]
        else:
            m_std = re.search(r"\b(?:0x)?(750|758)\b[\s:]+((?:[0-9A-Fa-f]{2}\s*){2,8})", line, re.I)
            if not m_std:
                continue
            can_id = m_std.group(1).upper()
            data = [b.upper() for b in hex_tok.findall(m_std.group(2))][:8]

        if len(data) < 4:
            continue

        sub_ecu = data[0]
        pci_len = int(data[1], 16)
        service = data[2]
        padded8 = "".join((data + ["00"] * 8)[:8])

        info = {
            "line": lineno,
            "id": can_id,
            "sub_ecu": sub_ecu,
            "pci_len": pci_len,
            "service": service,
            "bytes": data,
            "hex8": padded8,
            "summary": "",
        }

        if can_id == "750" and service == "30" and len(data) >= 4:
            lid = data[3]
            desc = KNOWN_LIDS.get(lid, f"Local ID 0x{lid}")
            info["summary"] = f"TX ActiveTest 0x30 LID=0x{lid} ({desc}) -> can_tx(0x750, false, '{padded8}')"
        elif can_id == "758" and service == "70" and len(data) >= 4:
            lid = data[3]
            info["summary"] = f"RX POSITIVE 0x70 for LID=0x{lid}"
        elif can_id == "758" and service == "7F" and len(data) >= 5:
            nrc = data[4]
            info["summary"] = f"RX NEGATIVE 0x7F svc=0x{data[3]} NRC=0x{nrc} ({NRC_CODES.get(nrc, 'unknown')})"
        else:
            info["summary"] = f"{'TX' if can_id == '750' else 'RX'} svc=0x{service} raw={padded8}"

        events.append(info)
    return events


def main() -> int:
    parser = argparse.ArgumentParser(description="Parse Toyota 0x750/0x758 active-test logs")
    parser.add_argument("logfile", nargs="?", help="Path to Techstream J2534 or WiCAN CAN Monitor log")
    parser.add_argument("--self-test", action="store_true", help="Run built-in parser self-test")
    args = parser.parse_args()

    if args.self_test:
        events = parse_lines(SAMPLE_LOG.splitlines())
        assert len(events) == 6, f"Expected 6 events, got {len(events)}"
        assert events[0]["hex8"] == "4005301100400000"
        assert "POSITIVE" in events[1]["summary"]
        assert events[2]["hex8"] == "4005301100200000"
        assert "NEGATIVE" in events[5]["summary"] and "conditionsNotCorrect" in events[5]["summary"]
        print("parse_techstream_log.py --self-test PASSED (6/6 frames decoded).")
        return 0

    if not args.logfile:
        parser.print_help()
        return 1

    path = Path(args.logfile)
    events = parse_lines(path.read_text(encoding="utf-8", errors="replace").splitlines())
    if not events:
        print("No 0x750 / 0x758 Main Body frames found in log.")
        return 0

    print(f"Decoded {len(events)} Toyota Main Body frames from {path.name}:\n")
    for ev in events:
        print(f"  L{ev['line']:>4} | 0x{ev['id']} | {ev['summary']}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
