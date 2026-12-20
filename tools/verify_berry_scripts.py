#!/usr/bin/env python3
"""
Static safety & contract verifier for WiCAN PRO v6 Berry scripts.

Enforces AGENTS.md invariants for EVERY pack under berry_scripts/:
1. Each pack has a valid `vehicle.json` manifest (schema 1; pack == folder name;
   one capability entry per contract script and no others).
2. Every pack implements all contract scripts (incl. read-only `veh_info`).
3. Balanced Berry blocks (def/if/while/for matched with end).
4. Estimated WORST-CASE runtime of each script stays safely under WiCAN PRO's
   default 10,000 ms runtime budget (<= 8,500 ms). The estimate counts
   sleep_ms(), receive timeouts (obd_isotp_rx / can_rx / obd_rx), uds() /
   uds_ext() requests at UDS_TIMEOUT_MS each (the ECM is normally asleep when parked,
   so every OBD query times out), simple `while i < N` loop multipliers, and
   the cost of calls to helper functions defined in the same script.
5. CAN transmit allowlist comes from the manifest (`allowed_can_tx_ids`), but a
   manifest can NEVER allow an id below 0x700 (AGENTS.md: never transmit to
   0x000-0x6FF powertrain/ABS/airbag/steering ids) and every `can_tx(` must use
   a literal id from that list.
   NOTE: a future pack that taps B-CAN directly (ids below 0x700) needs a
   reviewed change to this linter, not just a manifest edit.
6. Interlocks: `veh_unlock_safe` and `veh_trunk` ALWAYS need the OBD RPM (01 0C) /
   Speed (01 0D) gate + is_safe_to_actuate(), whatever the manifest says. The
   only exemption is a script whose status is `placeholder`/`unsupported` AND
   which contains no can_tx( / uds( at all. Scripts listed in the manifest's
   `interlocked_scripts` get the same checks, and any extra script (e.g. a probe)
   that calls can_tx( must be listed there.
7. `placeholder`/`unsupported` scripts never contain can_tx(.
8. `veh_info` is read-only (no can_tx(, no uds() and embeds this pack's id and
   contract_version.
9. `veh_probe_body.be`, when present, ships with ARMED = false.
10. If flutter_app/assets/packs exists, it must be an exact copy of the
    manifests (run tools/sync_pack_manifests.py).
11. Folders whose name starts with `_` (`_lib`, `_template`) are not packs and are
    skipped. Shared helper regions (`# >>> lib:<name>` ... `# <<< lib:<name>`) must
    match berry_scripts/_lib/<name>.be exactly (tools/build_berry_packs.py --check).
    A helper region does not count as "this script calls uds(" when deciding if a
    placeholder script is really inert, because the helper is only definitions.
"""
import json
import re
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import build_berry_packs  # noqa: E402

CONTRACT_SCRIPTS = [
    "veh_lock",
    "veh_unlock",
    "veh_unlock_safe",
    "veh_trunk",
    "veh_lights",
    "veh_horn",
    "veh_panic",
    "veh_health_check",
    "veh_info",
]
REQUIRED_CONTRACT = [f"{n}.be" for n in CONTRACT_SCRIPTS]

# Scripts that physically actuate the car (everything in the contract except the
# two read-only ones).
ACTUATION_SCRIPTS = [
    n for n in CONTRACT_SCRIPTS if n not in ("veh_health_check", "veh_info")
]
# Always interlocked, regardless of what the manifest says.
ALWAYS_INTERLOCKED = ("veh_unlock_safe", "veh_trunk")

SCHEMA_VERSION = 1
SUPPORT_TIERS = ("full", "partial", "telemetry_only")
STATUSES = ("verified", "unverified", "placeholder", "unsupported")
INACTIVE_STATUSES = ("placeholder", "unsupported")
MIN_CAN_TX_ID = 0x700  # never transmit to 0x000-0x6FF
MAX_CAN_TX_ID = 0x7FF

MAX_SLEEP_BUDGET_MS = 8500  # Leaves safe headroom under default 10,000 ms Berry budget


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
    # uds() and uds_ext() (29-bit ids, e.g. Honda 0x18DAxxF1) share the same timeout.
    (re.compile(r"\buds(?:_ext)?\("), UDS_TIMEOUT_MS),
]


def _strip_comment(raw: str) -> str:
    return raw.split("#", 1)[0].strip()


def _strip_lib_regions(src: str) -> str:
    return re.sub(
        r"^# >>> lib:(\w+)\b.*?^# <<< lib:\1\s*$", "", src, flags=re.S | re.M
    )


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


def _parse_can_id(text) -> int | None:
    if isinstance(text, str) and re.fullmatch(r"0x[0-9A-Fa-f]{1,3}", text):
        return int(text, 16)
    return None


def validate_manifest(pack: str, vdir: Path) -> tuple[dict | None, list[str]]:
    """Loads and validates `<pack>/vehicle.json`. Returns (manifest|None, errors)."""
    errors: list[str] = []
    path = vdir / "vehicle.json"
    if not path.exists():
        return None, [f"{pack}: missing vehicle.json capability manifest"]
    try:
        m = json.loads(path.read_text(encoding="utf-8"))
    except json.JSONDecodeError as e:
        return None, [f"{pack}/vehicle.json: invalid JSON ({e})"]
    if not isinstance(m, dict):
        return None, [f"{pack}/vehicle.json: top level must be an object"]

    if m.get("schema") != SCHEMA_VERSION:
        errors.append(f"{pack}/vehicle.json: schema must be {SCHEMA_VERSION}")
    if m.get("pack") != pack:
        errors.append(f"{pack}/vehicle.json: pack {m.get('pack')!r} != folder name {pack!r}")
    cv = m.get("contract_version")
    if not isinstance(cv, int) or isinstance(cv, bool) or cv < 1:
        errors.append(f"{pack}/vehicle.json: contract_version must be an integer >= 1")
    if not isinstance(m.get("display_name"), str) or not m.get("display_name"):
        errors.append(f"{pack}/vehicle.json: display_name must be a non-empty string")
    vehicles = m.get("vehicles")
    if not isinstance(vehicles, list) or not vehicles or not all(
        isinstance(v, dict) and isinstance(v.get("make"), str) and isinstance(v.get("model"), str)
        for v in vehicles
    ):
        errors.append(f"{pack}/vehicle.json: vehicles must be a non-empty list of {{make, model, years}}")
    tier = m.get("support_tier")
    if tier not in SUPPORT_TIERS:
        errors.append(f"{pack}/vehicle.json: support_tier must be one of {SUPPORT_TIERS}")

    ids = m.get("allowed_can_tx_ids")
    if not isinstance(ids, list):
        errors.append(f"{pack}/vehicle.json: allowed_can_tx_ids must be a list")
    else:
        for raw in ids:
            val = _parse_can_id(raw)
            if val is None:
                errors.append(f"{pack}/vehicle.json: bad CAN id {raw!r} (use '0x7E0' style)")
            elif not (MIN_CAN_TX_ID <= val <= MAX_CAN_TX_ID):
                errors.append(
                    f"{pack}/vehicle.json: CAN id {raw} not allowed "
                    f"(only {hex(MIN_CAN_TX_ID)}-{hex(MAX_CAN_TX_ID)} diagnostic ids; never 0x000-0x6FF)"
                )

    inter = m.get("interlocked_scripts")
    if not isinstance(inter, list) or not all(isinstance(x, str) for x in inter):
        errors.append(f"{pack}/vehicle.json: interlocked_scripts must be a list of script names")
        inter = []

    caps = m.get("capabilities")
    if not isinstance(caps, dict):
        errors.append(f"{pack}/vehicle.json: capabilities must be an object")
    else:
        for name in CONTRACT_SCRIPTS:
            if name not in caps:
                errors.append(f"{pack}/vehicle.json: missing capability entry for {name}")
        for name in caps:
            if name not in CONTRACT_SCRIPTS:
                errors.append(f"{pack}/vehicle.json: capability {name!r} is not a contract script")
        for name, entry in caps.items():
            if not isinstance(entry, dict) or entry.get("status") not in STATUSES:
                errors.append(f"{pack}/vehicle.json: {name}.status must be one of {STATUSES}")
                continue
            if entry["status"] == "verified" and not (entry.get("verified_by") and entry.get("verified_on")):
                errors.append(f"{pack}/vehicle.json: {name} is 'verified' but has no verified_by/verified_on")
            if not isinstance(entry.get("notes", ""), str):
                errors.append(f"{pack}/vehicle.json: {name}.notes must be a string")
        # Tier must be honest about what the scripts can do.
        if tier in SUPPORT_TIERS and not errors:
            active = [
                n for n in ACTUATION_SCRIPTS if caps[n]["status"] in ("verified", "unverified")
            ]
            if tier == "telemetry_only" and active:
                errors.append(
                    f"{pack}/vehicle.json: telemetry_only pack has active actuation scripts: {active}"
                )
            if tier == "full" and len(active) != len(ACTUATION_SCRIPTS):
                errors.append(
                    f"{pack}/vehicle.json: tier 'full' needs every actuation script available; "
                    f"inactive: {[n for n in ACTUATION_SCRIPTS if n not in active]}"
                )
            if tier == "partial" and not active:
                errors.append(f"{pack}/vehicle.json: tier 'partial' has no available actuation script")
    return m, errors


def verify_pack(pack: str, vdir: Path, manifest: dict) -> tuple[list[str], list[str]]:
    """Checks every script of one pack against its manifest. Returns (failures, report lines)."""
    failures: list[str] = []
    report: list[str] = []
    caps = manifest.get("capabilities") if isinstance(manifest.get("capabilities"), dict) else {}
    allowed_ids = {
        v for v in (_parse_can_id(x) for x in manifest.get("allowed_can_tx_ids") or [])
        if v is not None and MIN_CAN_TX_ID <= v <= MAX_CAN_TX_ID
    }
    interlocked = set(manifest.get("interlocked_scripts") or [])
    extras = sorted(p.name for p in vdir.glob("veh_*.be") if p.name not in REQUIRED_CONTRACT)

    for req in REQUIRED_CONTRACT + extras:
        name = req[:-3]
        script_path = vdir / req
        if not script_path.exists():
            failures.append(f"{pack}: missing required contract script {req}")
            continue
        src = script_path.read_text(encoding="utf-8")
        code = "\n".join(_strip_comment(l) for l in src.splitlines())
        where = f"{pack}/{req}"

        for err in check_balanced_blocks(src):
            failures.append(f"{where}: {err}")

        runtime_ms = estimate_runtime_ms(src)
        if runtime_ms > MAX_SLEEP_BUDGET_MS:
            failures.append(
                f"{where}: estimated worst-case runtime {runtime_ms}ms "
                f"exceeds safe default budget ({MAX_SLEEP_BUDGET_MS}ms)"
            )

        has_can_tx = "can_tx(" in code
        # Generated helper regions only define functions; judge "inert" on the rest.
        own_code = "\n".join(_strip_comment(l) for l in _strip_lib_regions(src).splitlines())
        has_uds = bool(re.search(r"\buds(?:_ext)?\(", own_code))

        # --- CAN transmit allowlist (from the manifest, floor enforced here) ---
        for m_call in re.finditer(r"can_tx\(\s*([^,)]*)", code):
            arg = m_call.group(1).strip()
            can_id = _parse_can_id(arg)
            if can_id is None:
                failures.append(f"{where}: can_tx() must use a literal CAN id, found {arg!r}")
            elif can_id < MIN_CAN_TX_ID:
                failures.append(
                    f"{where}: CAN id {hex(can_id)} is below 0x700 "
                    "(never transmit to powertrain/ABS/airbag/steering ids)"
                )
            elif can_id not in allowed_ids:
                failures.append(
                    f"{where}: CAN id {hex(can_id)} not in manifest allowed_can_tx_ids "
                    f"{sorted(hex(i) for i in allowed_ids)}"
                )

        status = (caps.get(name) or {}).get("status") if isinstance(caps.get(name), dict) else None

        # --- placeholder / unsupported never transmit ---
        if status in INACTIVE_STATUSES and has_can_tx:
            failures.append(f"{where}: status '{status}' but script contains can_tx(")

        # --- read-only identity script ---
        if name == "veh_info":
            if has_can_tx or has_uds:
                failures.append(f"{where}: veh_info must be read-only (no can_tx( / uds())")
            m_pack = re.search(r'"wican_auto_key_pack"\s*:\s*"([^"]*)"', src)
            m_con = re.search(r'"contract"\s*:\s*(\d+)', src)
            if not m_pack or m_pack.group(1) != pack:
                failures.append(f"{where}: must embed \"wican_auto_key_pack\":\"{pack}\"")
            if not m_con or int(m_con.group(1)) != manifest.get("contract_version"):
                failures.append(
                    f"{where}: must embed \"contract\":{manifest.get('contract_version')} "
                    "(same as manifest contract_version)"
                )

        # --- interlocks ---
        needs_interlock = name in interlocked or name in ALWAYS_INTERLOCKED
        if name in ALWAYS_INTERLOCKED and name not in interlocked:
            failures.append(f"{pack}/vehicle.json: {name} must be listed in interlocked_scripts")
        if name not in CONTRACT_SCRIPTS and has_can_tx and name not in interlocked:
            failures.append(
                f"{where}: extra script transmits CAN frames, so it must be in interlocked_scripts"
            )
            needs_interlock = True
        if needs_interlock:
            exempt = status in INACTIVE_STATUSES and not has_can_tx and not has_uds
            if status in INACTIVE_STATUSES and (has_can_tx or has_uds):
                failures.append(
                    f"{where}: status '{status}' scripts that skip the interlock must contain "
                    "no can_tx( / uds( at all"
                )
            elif not exempt:
                if "01 0C" not in src or "01 0D" not in src:
                    failures.append(
                        f"{where}: missing OBD RPM (01 0C) or Speed (01 0D) safety interlock"
                    )
                if "is_safe_to_actuate" not in src:
                    failures.append(f"{where}: missing is_safe_to_actuate() gate")

        if req == "veh_probe_body.be":
            if not re.search(r"^var\s+ARMED\s*=\s*false\b", src, re.M):
                failures.append(f"{where}: bit probe must ship with ARMED = false")

        report.append(f"  OK {req:<20} (est worst-case runtime={runtime_ms}ms)")
    return failures, report


def _pack_manifests(berry_dir: Path):
    return [p for p in berry_dir.glob("*/vehicle.json") if not p.parent.name.startswith("_")]


def check_assets_in_sync(berry_dir: Path, assets_dir: Path) -> list[str]:
    """The Flutter app bundles copies of the manifests; they must match exactly."""
    failures: list[str] = []
    for pack in sorted(p.parent.name for p in _pack_manifests(berry_dir)):
        copy = assets_dir / f"{pack}.json"
        src = berry_dir / pack / "vehicle.json"
        if not copy.exists():
            failures.append(f"{assets_dir.name}/{pack}.json missing - run tools/sync_pack_manifests.py")
        elif copy.read_bytes() != src.read_bytes():
            failures.append(f"{assets_dir.name}/{pack}.json is stale - run tools/sync_pack_manifests.py")
    packs = {p.parent.name for p in _pack_manifests(berry_dir)}
    for f in sorted(assets_dir.glob("*.json")):
        if f.stem not in packs:
            failures.append(f"{assets_dir.name}/{f.name} has no matching pack - run tools/sync_pack_manifests.py")
    return failures


def verify_repo(berry_dir: Path, assets_dir: Path | None = None, verbose: bool = True) -> list[str]:
    failures: list[str] = []
    vehicle_dirs = sorted(
        p for p in berry_dir.iterdir() if p.is_dir() and not p.name.startswith("_")
    )
    if not vehicle_dirs:
        return ["No vehicle directories found under berry_scripts/"]
    for vdir in vehicle_dirs:
        if verbose:
            print(f"Checking vehicle contract: {vdir.name}")
        manifest, errs = validate_manifest(vdir.name, vdir)
        failures.extend(errs)
        if manifest is None:
            continue
        pack_failures, report = verify_pack(vdir.name, vdir, manifest)
        failures.extend(pack_failures)
        if verbose:
            print("\n".join(report))
    failures.extend(build_berry_packs.check_or_build(berry_dir, write=False))
    if assets_dir is not None and assets_dir.exists():
        failures.extend(check_assets_in_sync(berry_dir, assets_dir))
    return failures


def main() -> int:
    repo_root = Path(__file__).resolve().parent.parent
    berry_dir = repo_root / "berry_scripts"
    if not berry_dir.exists():
        print("ERROR: berry_scripts directory not found", file=sys.stderr)
        return 1
    failures = verify_repo(berry_dir, repo_root / "flutter_app" / "assets" / "packs")
    if failures:
        print("\nBERRY VERIFICATION FAILED:", file=sys.stderr)
        for f in failures:
            print(f"  - {f}", file=sys.stderr)
        return 1

    print("\nALL BERRY SCRIPT CONTRACT & SAFETY CHECKS PASSED.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
