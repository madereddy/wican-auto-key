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
   reviewed change to this linter, not just a manifest edit. Raw 29-bit
   can_tx is not allowed at all.
5b. Diagnostic services (uds( / uds_ext( / obd_request( requests). READ services
   (01 02 03 06 07 09 0A 19 22 3E) are allowed to any id. Anything else
   ACTUATES and must (a) be one of 10 (session 01/03 only), 2F, 30, 31, and
   (b) go to a literal id from the manifest: `allowed_can_tx_ids` for 11-bit
   uds(, `allowed_uds_ext_ids` for 29-bit uds_ext(. `allowed_uds_ext_ids` may
   only list physical 0x18DA<target>F1 requests and never a protected module
   (engine, transmission, shift-by-wire, VSA/ABS, brake booster, EPS, SRS,
   radar, camera, gateway). Security access (27), writes (2E), resets (11),
   DTC clears (04/14), communication control (28), DTC setting (85) and
   download/upload (34-37) are never allowed in pack scripts. A script that
   actuates through diagnostics counts as transmitting for rules 6 and 7.
6. Interlocks: `veh_unlock_safe` and `veh_trunk` ALWAYS need the OBD RPM (01 0C) /
   Speed (01 0D) gate + is_safe_to_actuate(), whatever the manifest says. The
   only exemption is a script whose status is `placeholder`/`unsupported` AND
   which contains no can_tx( / uds( at all. Scripts listed in the manifest's
   `interlocked_scripts` get the same checks, and any extra script (e.g. a probe)
   that calls can_tx( must be listed there.
7. `placeholder`/`unsupported` scripts never contain can_tx(, and log
   `<name>: placeholder ...` / `<name>: unsupported ...` (the app reads it).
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

# --- Diagnostic-service policy (rule 5b) -------------------------------------
READ_SERVICES = {0x01, 0x02, 0x03, 0x06, 0x07, 0x09, 0x0A, 0x19, 0x22, 0x3E}
ACTUATION_SERVICES = {0x10, 0x2F, 0x30, 0x31}
ALLOWED_SESSIONS = {0x01, 0x03}  # default / extended; never 0x02 programming
FORBIDDEN_SERVICE_NAMES = {
    0x04: "clear OBD DTCs", 0x11: "ECU reset", 0x14: "clear DTCs",
    0x27: "security access", 0x28: "communication control", 0x2E: "write data",
    0x34: "request download", 0x35: "request upload", 0x36: "transfer data",
    0x37: "transfer exit", 0x3D: "write memory", 0x85: "control DTC setting",
}
# Honda-style 29-bit physical request ids: 0x18DA<target>F1 (tester F1).
UDS29_PHYS_BASE = 0x18DA00F1
OBD_ENGINE_29_TX = 0x18DA10F1  # ISO 15765-4 29-bit OBD engine address (read-only use)
PROTECTED_29BIT_TARGETS = {
    0x0B: "shift-by-wire", 0x10: "engine / PGM-FI", 0x1E: "transmission",
    0x28: "VSA / ABS", 0x2B: "electric brake booster", 0x30: "EPS steering",
    0x53: "SRS airbags", 0xB0: "radar", 0xB5: "camera", 0xEF: "gateway",
}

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
    (re.compile(r"\b(?:obd_isotp_rx|obd_rx)\(\s*([A-Za-z0-9_]+)\s*\)"), None),
    # can_rx(id, timeout_ms[, ext])
    (re.compile(r"\bcan_rx\(\s*[^,()]+,\s*([A-Za-z0-9_]+)\s*[,)]"), None),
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


def _parse_uds29_id(text) -> int | None:
    """'0x18DA40F1' -> int, only for physical 0x18DA<target>F1 request ids."""
    if isinstance(text, str) and re.fullmatch(r"0x18[Dd][Aa][0-9A-Fa-f]{2}[Ff]1", text):
        return int(text, 16)
    return None


def uds29_id_problem(val: int) -> str | None:
    target = (val >> 8) & 0xFF
    if target == 0xF1:
        return "target F1 is the tester itself"
    if target in PROTECTED_29BIT_TARGETS:
        return f"target 0x{target:02X} is a protected module ({PROTECTED_29BIT_TARGETS[target]})"
    return None


def _mask_strings(code: str) -> str:
    """Same length as code, with the inside of every string literal blanked."""
    out, in_str = [], None
    for c in code:
        if in_str:
            out.append(c if c == in_str else " ")
            if c == in_str:
                in_str = None
        else:
            if c in "'\"":
                in_str = c
            out.append(c)
    return "".join(out)


def _call_args(code: str, func: str):
    """Yields the top-level argument strings of every `func(` call in code
    (not inside string literals, not the `def func(` header)."""
    masked = _mask_strings(code)
    for m in re.finditer(rf"(?<![A-Za-z0-9_.]){re.escape(func)}\(", masked):
        if re.search(r"\bdef\s+$", masked[:m.start()]):
            continue
        i, depth, cur, args = m.end(), 1, "", []
        while i < len(code) and depth:
            c, mc = code[i], masked[i]
            if mc == "(":
                depth += 1
            elif mc == ")":
                depth -= 1
                if not depth:
                    break
            elif mc == "," and depth == 1:
                args.append(cur.strip())
                cur = ""
                i += 1
                continue
            cur += c
            i += 1
        args.append(cur.strip())
        yield args


def _literal(arg: str):
    m = re.fullmatch(r"'([^']*)'|\"([^\"]*)\"", arg)
    if m:
        return m.group(1) if m.group(1) is not None else m.group(2)
    if re.fullmatch(r"0x[0-9A-Fa-f]+|\d+", arg):
        return int(arg, 0)
    return None


def _possible_values(arg: str, code: str, depth: int = 0) -> list | None:
    """Every value `arg` can take: a literal, a `var X = literal`, or a parameter
    of a helper whose call sites all pass resolvable values. None if unknown."""
    lit = _literal(arg)
    if lit is not None:
        return [lit]
    if not re.fullmatch(r"[A-Za-z_]\w*", arg) or depth > 3:
        return None
    m_var = re.search(rf"^\s*var\s+{arg}\s*=\s*(.+?)\s*$", code, re.M)
    if m_var:
        lit = _literal(m_var.group(1))
        return [lit] if lit is not None else None
    values = []
    found = False
    for m_def in re.finditer(r"^\s*def\s+(\w+)\s*\(([^)]*)\)", code, re.M):
        params = [x.strip() for x in m_def.group(2).split(",")]
        if arg not in params:
            continue
        found = True
        k = params.index(arg)
        for call in _call_args(code, m_def.group(1)):
            if k >= len(call):
                return None
            vals = _possible_values(call[k], code, depth + 1)
            if vals is None:
                return None
            values += vals
    return values if found and values else None


def _request_bytes(req: str) -> list[int] | None:
    h = re.sub(r"[\s:]", "", req)
    if not h or len(h) % 2 or not re.fullmatch(r"[0-9A-Fa-f]+", h):
        return None
    return [int(h[i:i + 2], 16) for i in range(0, len(h), 2)]


def check_diag_requests(own_code: str, can_ids: set[int], uds29_ids: set[int]) -> tuple[list[str], bool]:
    """Rule 5b. Returns (problems, actuates)."""
    problems: list[str] = []
    actuates = False
    calls = [("uds", a) for a in _call_args(own_code, "uds")]
    calls += [("uds_ext", a) for a in _call_args(own_code, "uds_ext")]
    calls += [("obd_request", a) for a in _call_args(own_code, "obd_request")]
    for func, args in calls:
        if func != "obd_request" and len(args) < 3:
            problems.append(f"{func}() needs (tx, rx, request)")
            continue
        req_arg = args[2] if func != "obd_request" else args[0]
        reqs = _possible_values(req_arg, own_code)
        datas = [_request_bytes(r) if isinstance(r, str) else None for r in (reqs or [None])]
        if any(d is None for d in datas):
            problems.append(
                f"{func}() request {req_arg!r} must be a literal hex string (or a var / helper parameter "
                "that only ever holds one)"
            )
            continue
        for data in datas:
            svc = data[0]
            if svc in READ_SERVICES:
                continue
            if svc in FORBIDDEN_SERVICE_NAMES:
                problems.append(
                    f"{func}() service 0x{svc:02X} ({FORBIDDEN_SERVICE_NAMES[svc]}) is never allowed in pack scripts"
                )
                continue
            if svc not in ACTUATION_SERVICES:
                problems.append(f"{func}() service 0x{svc:02X} is not an allowed diagnostic service")
                continue
            if svc == 0x10 and (len(data) < 2 or data[1] & 0x7F not in ALLOWED_SESSIONS):
                problems.append(f"{func}() session control may only select default (01) or extended (03)")
                continue
            actuates = True
            if func == "obd_request":
                continue  # its target is the obd_claim() id, checked below
            txs = _possible_values(args[0], own_code) or [None]
            rxs = _possible_values(args[1], own_code) or [None]
            allowed = uds29_ids if func == "uds_ext" else can_ids
            key = "allowed_uds_ext_ids" if func == "uds_ext" else "allowed_can_tx_ids"
            for tx in txs:
                if not isinstance(tx, int) or tx not in allowed:
                    problems.append(
                        f"{func}() actuating request to {args[0]} is not in manifest {key} "
                        f"{sorted(hex(i) for i in allowed)}"
                    )
                elif func == "uds_ext" and any(rx != (0x18DAF100 | ((tx >> 8) & 0xFF)) for rx in rxs):
                    problems.append(f"uds_ext() reply id {args[1]} does not match request {args[0]}")
    for args in _call_args(own_code, "obd_claim"):
        ext = len(args) > 2 and args[2] == "true"
        allowed = uds29_ids if ext else can_ids
        for tx in _possible_values(args[0], own_code) or [None]:
            if not isinstance(tx, int) or tx not in allowed:
                key = "allowed_uds_ext_ids" if ext else "allowed_can_tx_ids"
                problems.append(f"obd_claim() target {args[0]} is not in manifest {key}")
    return problems, actuates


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
    if not isinstance(m.get("owner_note", ""), str):
        errors.append(f"{pack}/vehicle.json: owner_note must be a string")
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

    ext_ids = m.get("allowed_uds_ext_ids", [])
    if not isinstance(ext_ids, list):
        errors.append(f"{pack}/vehicle.json: allowed_uds_ext_ids must be a list")
    else:
        for raw in ext_ids:
            val = _parse_uds29_id(raw)
            if val is None:
                errors.append(
                    f"{pack}/vehicle.json: bad 29-bit id {raw!r} "
                    "(only physical requests '0x18DA<target>F1')"
                )
            elif uds29_id_problem(val):
                errors.append(f"{pack}/vehicle.json: 29-bit id {raw} not allowed: {uds29_id_problem(val)}")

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
    uds29_ids = {
        v for v in (_parse_uds29_id(x) for x in manifest.get("allowed_uds_ext_ids") or [])
        if v is not None and not uds29_id_problem(v)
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
        diag_problems, diag_actuates = check_diag_requests(own_code, allowed_ids, uds29_ids)
        failures.extend(f"{where}: {p}" for p in diag_problems)
        # "Transmits" for the placeholder / extra-script / interlock rules below.
        actuates = has_can_tx or diag_actuates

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
        if status in INACTIVE_STATUSES and actuates:
            failures.append(f"{where}: status '{status}' but script actuates (can_tx( or an actuating diagnostic request)")
        # --- ...and say so in their output: WiCAN answers HTTP 200 either way, so
        # the app reads `<name>: placeholder` / `<name>: unsupported` to know
        # nothing happened (lib/services/script_run_result.dart).
        if status in INACTIVE_STATUSES and not re.search(
                rf"log\(\s*'{re.escape(name)}: (placeholder|unsupported)\b", src):
            failures.append(f"{where}: status '{status}' script must log '{name}: {status} ...' "
                            "so the app can tell it did nothing")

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
        if name not in CONTRACT_SCRIPTS and actuates and name not in interlocked:
            failures.append(
                f"{where}: extra script actuates (CAN frames or diagnostic control), "
                "so it must be in interlocked_scripts"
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
