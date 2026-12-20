#!/usr/bin/env python3
"""
Static safety & contract verifier for WiCAN PRO v6 Berry scripts.

Enforces AGENTS.md invariants:
1. Every vehicle folder implements all 7 required contract scripts.
2. Balanced Berry blocks (def/if/while/for matched with end).
3. Estimated WORST-CASE runtime of each script stays safely under WiCAN PRO's
   default 10,000 ms runtime budget (<= 8,500 ms). The estimate counts
   sleep_ms(), receive timeouts (obd_isotp_rx / can_rx / obd_rx), uds()
   requests at UDS_TIMEOUT_MS each (the ECM is normally asleep when parked,
   so every OBD query times out), simple `while i < N` loop multipliers, and
   the cost of calls to helper functions defined in the same script.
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


# Worst-case wait assumed for one uds() request that gets no reply.
# Assumption until measured on hardware: tighten once the WiCAN PRO v6
# Berry uds() timeout is confirmed in the car.
UDS_TIMEOUT_MS = 1000

_WAIT_PATTERNS = [
    (re.compile(r"\bsleep_ms\(\s*([A-Za-z0-9_]+)\s*\)"), None),
    (re.compile(r"\b(?:obd_isotp_rx|can_rx|obd_rx)\(\s*([A-Za-z0-9_]+)\s*\)"), None),
    (re.compile(r"\buds\("), UDS_TIMEOUT_MS),
]


def _strip_comment(raw: str) -> str:
    return raw.split("#", 1)[0].strip()


def _int_vars(src: str) -> dict[str, int]:
    return {
        m.group(1): int(m.group(2))
        for m in re.finditer(r"^\s*var\s+([A-Za-z_][A-Za-z0-9_]*)\s*=\s*(\d+)", src, re.M)
    }


def _split_functions(src: str) -> tuple[dict[str, list[str]], list[str]]:
    """Returns ({function_name: body_lines}, top_level_lines)."""
    funcs: dict[str, list[str]] = {}
    top: list[str] = []
    current: str | None = None
    depth = 0
    for raw in src.splitlines():
        line = _strip_comment(raw)
        if not line:
            continue
        if current is None:
            m_def = re.match(r"^def\s+([A-Za-z_][A-Za-z0-9_]*)", line)
            if m_def:
                current = m_def.group(1)
                funcs[current] = []
                depth = 1
                continue
            top.append(line)
            continue
        if re.match(r"^(def|if|while|for)\b", line):
            depth += 1
        elif re.match(r"^end\b", line):
            depth -= 1
            if depth == 0:
                current = None
                continue
        funcs[current].append(line)
    return funcs, top


def _line_wait_ms(line: str, vars_int: dict[str, int]) -> int:
    total = 0
    for pattern, fixed in _WAIT_PATTERNS:
        for m in pattern.finditer(line):
            if fixed is not None:
                total += fixed
                continue
            arg = m.group(1)
            total += int(arg) if arg.isdigit() else vars_int.get(arg, 0)
    return total


def _block_cost(lines: list[str], vars_int, func_costs: dict[str, int]) -> int:
    total = 0
    loop_stack: list[int] = []
    mult = 1
    for line in lines:
        if re.match(r"^end\b", line):
            if loop_stack:
                mult //= loop_stack.pop()
            continue
        # Waits/calls on this line (including inside if/while conditions)
        cost = _line_wait_ms(line, vars_int)
        for name, fcost in func_costs.items():
            cost += fcost * len(re.findall(rf"\b{re.escape(name)}\s*\(", line))
        total += cost * mult
        m_loop = re.match(r"^while\s+\w+\s*<\s*(\d+)", line)
        if m_loop:
            loop_stack.append(int(m_loop.group(1)))
            mult *= loop_stack[-1]
        elif re.match(r"^(def|if|for|while)\b", line):
            loop_stack.append(1)
    return total


def estimate_runtime_ms(src: str) -> int:
    """Conservative worst-case runtime estimate for one Berry script."""
    vars_int = _int_vars(src)
    funcs, top = _split_functions(src)
    func_costs: dict[str, int] = {}
    # Resolve helper costs (helpers may call earlier helpers; iterate to a fixpoint).
    for _ in range(len(funcs) + 1):
        func_costs = {
            name: _block_cost(body, vars_int, {k: v for k, v in func_costs.items() if k != name})
            for name, body in funcs.items()
        }
    return _block_cost(top, vars_int, func_costs)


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
        extras = sorted(
            p.name for p in vdir.glob("veh_*.be") if p.name not in REQUIRED_CONTRACT
        )
        for req in list(REQUIRED_CONTRACT) + extras:
            script_path = vdir / req
            if not script_path.exists():
                failures.append(f"{vdir.name}: missing required contract script {req}")
                continue

            src = script_path.read_text(encoding="utf-8")

            for err in check_balanced_blocks(src):
                failures.append(f"{vdir.name}/{req}: {err}")

            runtime_ms = estimate_runtime_ms(src)
            if runtime_ms > MAX_SLEEP_BUDGET_MS:
                failures.append(
                    f"{vdir.name}/{req}: estimated worst-case runtime {runtime_ms}ms "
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

                if req == "veh_probe_body.be":
                    if not re.search(r"^var\s+ARMED\s*=\s*false\b", src, re.M):
                        failures.append(
                            f"{vdir.name}/{req}: bit probe must ship with ARMED = false"
                        )
                if req in ("veh_unlock_safe.be", "veh_trunk.be", "veh_probe_body.be"):
                    if "01 0C" not in src or "01 0D" not in src:
                        failures.append(
                            f"{vdir.name}/{req}: missing OBD RPM (01 0C) or Speed (01 0D) safety interlock"
                        )
                    if "is_safe_to_actuate" not in src:
                        failures.append(
                            f"{vdir.name}/{req}: missing is_safe_to_actuate() gate"
                        )

            print(f"  OK {req:<20} (est worst-case runtime={runtime_ms}ms)")

    if failures:
        print("\nBERRY VERIFICATION FAILED:", file=sys.stderr)
        for f in failures:
            print(f"  - {f}", file=sys.stderr)
        return 1

    print("\nALL BERRY SCRIPT CONTRACT & SAFETY CHECKS PASSED.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
