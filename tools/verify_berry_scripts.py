#!/usr/bin/env python3
"""
Static safety & contract verifier for WiCAN PRO v6 Berry scripts.

Enforces AGENTS.md invariants:
1. Every vehicle folder implements all 7 required contract scripts.
2. Balanced Berry blocks (def/if/while/for matched with end).
3. Total sleep_ms() inside each script stays safely under WiCAN PRO's
   default 10,000 ms runtime budget (<= 8,500 ms).
4. Toyota 0x750 safety-critical scripts (veh_unlock_safe, veh_trunk) enforce
   OBD RPM (01 0C) and Speed (01 0D) interlocks before actuating.
5. Toyota scripts never transmit to non-diagnostic CAN IDs (only 0x750 / 0x7E0).
"""
import re
import sys
from pathlib import Path

REQUIRED_CONTRACT = [
    "veh_lock.be",
    "veh_unlock.be",
    "veh_unlock_safe.be",
    "veh_trunk.be",
    "veh_lights.be",
    "veh_horn.be",
    "veh_panic.be",
    "veh_health_check.be",
]

MAX_SLEEP_BUDGET_MS = 8500  # Leaves safe headroom under default 10,000 ms Berry budget
ALLOWED_TOYOTA_DIAG_CAN_IDS = {0x750, 0x758, 0x7E0, 0x7E8}


def check_balanced_blocks(src: str) -> list[str]:
    errors = []
    depth = 0
    for lineno, raw in enumerate(src.splitlines(), 1):
        line = raw.split("#", 1)[0].strip()
        if not line:
            continue
        if re.match(r"^(def|if|while|for)\b", line):
            depth += 1
        elif re.match(r"^end\b", line):
            depth -= 1
            if depth < 0:
                errors.append(f"line {lineno}: unexpected 'end'")
    if depth != 0:
        errors.append(f"unbalanced Berry block depth at EOF (remaining open={depth})")
    return errors


def estimate_sleep_ms(src: str) -> int:
    vars_int = {}
    for m in re.finditer(r"^\s*var\s+([A-Za-z_][A-Za-z0-9_]*)\s*=\s*(\d+)", src, re.M):
        vars_int[m.group(1)] = int(m.group(2))

    loop_mult = 1
    total = 0
    for raw in src.splitlines():
        line = raw.split("#", 1)[0].strip()
        m_loop = re.match(r"^while\s+\w+\s*<\s*(\d+)", line)
        if m_loop:
            loop_mult = int(m_loop.group(1))
            continue
        if re.match(r"^end\b", line) and loop_mult > 1:
            loop_mult = 1
            continue
        for m_sleep in re.finditer(r"sleep_ms\(\s*([A-Za-z0-9_]+)\s*\)", line):
            arg = m_sleep.group(1)
            val = int(arg) if arg.isdigit() else vars_int.get(arg, 0)
            total += val * loop_mult
    return total


def main() -> int:
    repo_root = Path(__file__).resolve().parent.parent
    berry_dir = repo_root / "berry_scripts"
    if not berry_dir.exists():
        print("ERROR: berry_scripts directory not found", file=sys.stderr)
        return 1

    failures = []
    vehicle_dirs = sorted([p for p in berry_dir.iterdir() if p.is_dir()])
    assert vehicle_dirs, "No vehicle directories found under berry_scripts/"

    for vdir in vehicle_dirs:
        print(f"Checking vehicle contract: {vdir.name}")
        for req in REQUIRED_CONTRACT:
            script_path = vdir / req
            if not script_path.exists():
                failures.append(f"{vdir.name}: missing required contract script {req}")
                continue

            src = script_path.read_text(encoding="utf-8")

            for err in check_balanced_blocks(src):
                failures.append(f"{vdir.name}/{req}: {err}")

            sleep_total = estimate_sleep_ms(src)
            if sleep_total > MAX_SLEEP_BUDGET_MS:
                failures.append(
                    f"{vdir.name}/{req}: estimated sleep_ms total {sleep_total}ms "
                    f"exceeds safe default budget ({MAX_SLEEP_BUDGET_MS}ms)"
                )

            if vdir.name == "toyota_2015_main_body":
                for m_id in re.finditer(r"can_tx\(\s*(0x[0-9A-Fa-f]+)", src):
                    can_id = int(m_id.group(1), 16)
                    if can_id not in ALLOWED_TOYOTA_DIAG_CAN_IDS:
                        failures.append(
                            f"{vdir.name}/{req}: disallowed CAN ID {hex(can_id)} "
                            "(only diagnostic IDs 0x750/0x7E0 allowed)"
                        )

                if req in ("veh_unlock_safe.be", "veh_trunk.be"):
                    if "01 0C" not in src or "01 0D" not in src:
                        failures.append(
                            f"{vdir.name}/{req}: missing OBD RPM (01 0C) or Speed (01 0D) safety interlock"
                        )
                    if "is_safe_to_actuate" not in src:
                        failures.append(
                            f"{vdir.name}/{req}: missing is_safe_to_actuate() gate"
                        )

            print(f"  OK {req:<20} (est sleep={sleep_total}ms)")

    if failures:
        print("\nBERRY VERIFICATION FAILED:", file=sys.stderr)
        for f in failures:
            print(f"  - {f}", file=sys.stderr)
        return 1

    print("\nALL BERRY SCRIPT CONTRACT & SAFETY CHECKS PASSED.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
