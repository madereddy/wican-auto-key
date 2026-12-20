#!/usr/bin/env python3
"""Regenerates flutter_app/test/fixtures/bringup_probe_outputs.json.

The bring-up wizard (flutter_app/lib/services/bringup/bringup_plan.dart) reads
probe output text. Its Dart tests use the REAL output of the pack scripts, run
in the Berry simulator against scripted car replies, so a change to a script's
log lines cannot silently break the wizard's rules.

Usage:
    python3 tools/gen_bringup_fixtures.py          # rewrite the fixture file
    python3 tools/gen_bringup_fixtures.py --check  # exit 1 if it is stale (CI)
Needs the simulator: tools/berry_sim/build_berry.sh
"""
import json
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import test_berry_behaviour as t  # noqa: E402

REPO = Path(__file__).resolve().parent.parent
OUT = REPO / "flutter_app" / "test" / "fixtures" / "bringup_probe_outputs.json"
B = REPO / "berry_scripts"

IDLE = {"01 0C": {"reply": "41 0C 0B B8"}, "01 0D": {"reply": "41 0D 00"}}
PART = {"22 F1 81": {"reply": "62 F1 81 33 38 38 30 39 2D 54 39 30 2D 41 30 31 30 00 00"}}

CASES = {
    "honda_obd_idling": ("honda_2025_cgw/veh_probe_obd.be", {"uds": IDLE}),
    "honda_obd_asleep": ("honda_2025_cgw/veh_probe_obd.be", {}),
    "honda_obd_29bit_only_idling": ("honda_2025_cgw/veh_probe_obd.be", {"uds": {}, "uds_ext": IDLE}),
    "honda_ecus_found": ("honda_2025_cgw/veh_probe_ecus.be", {"uds": PART}),
    "honda_ecus_refused": ("honda_2025_cgw/veh_probe_ecus.be", {"uds": {"22 F1 81": {"nrc": 0x31}}}),
    "honda_ecus_none": ("honda_2025_cgw/veh_probe_ecus.be", {}),
    "honda_health_awake": ("honda_2025_cgw/veh_health_check.be",
                           {"uds": {"03": {"reply": "43 00"}, "07": {"reply": "47 00"}}}),
    "honda_info": ("honda_2025_cgw/veh_info.be", {}),
    "corolla_api_asleep": ("toyota_2015_main_body/veh_probe_api.be", {}),
    "corolla_api_idling": ("toyota_2015_main_body/veh_probe_api.be", {"uds": IDLE}),
    "corolla_trunk_idling": ("toyota_2015_main_body/veh_trunk.be", {"uds": IDLE}),
    "corolla_trunk_asleep": ("toyota_2015_main_body/veh_trunk.be", {}),
    "corolla_unlock_safe_idling": ("toyota_2015_main_body/veh_unlock_safe.be", {"uds": IDLE}),
    "corolla_health_asleep": ("toyota_2015_main_body/veh_health_check.be", {}),
    "corolla_health_awake": ("toyota_2015_main_body/veh_health_check.be",
                             {"uds": {"03": {"reply": "43 00"}, "07": {"reply": "47 00"}}}),
    "corolla_info": ("toyota_2015_main_body/veh_info.be", {}),
}


def generate() -> str:
    out = {}
    for key, (script, scenario) in CASES.items():
        res = t.run_script((B / script).read_text(encoding="utf-8"), scenario)
        if res.rc != 0:
            raise SystemExit(f"{key}: interpreter error: {res.stderr.strip()[:300]}")
        out[key] = "\n".join(res.logs)
    return json.dumps(out, indent=2, ensure_ascii=False) + "\n"


def main(argv) -> int:
    text = generate()
    if "--check" in argv:
        if not OUT.exists() or OUT.read_text(encoding="utf-8") != text:
            print(f"{OUT.relative_to(REPO)} is stale - run python3 tools/gen_bringup_fixtures.py", file=sys.stderr)
            return 1
        print("Bring-up fixtures up to date.")
        return 0
    OUT.write_text(text, encoding="utf-8")
    print(f"wrote {OUT.relative_to(REPO)}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
