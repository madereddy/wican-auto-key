#!/usr/bin/env python3
"""Inlines shared Berry helpers (berry_scripts/_lib/*.be) into every pack script.

WiCAN scripts are uploaded as standalone files, so shared code is copied at build
time. A script opts in with a marker pair:

    # >>> lib:obd_interlock (generated from berry_scripts/_lib/obd_interlock.be — do not edit)
    ...generated, never edit by hand...
    # <<< lib:obd_interlock

Usage:
    python3 tools/build_berry_packs.py           # rewrite out-of-date regions
    python3 tools/build_berry_packs.py --check   # exit 1 if any script is stale
"""
import re
import sys
from pathlib import Path

REPO = Path(__file__).resolve().parent.parent
BERRY_DIR = REPO / "berry_scripts"
LIB_DIR = BERRY_DIR / "_lib"

OPEN_RE = re.compile(r"^# >>> lib:([A-Za-z0-9_]+)\b.*$")
CLOSE_RE = re.compile(r"^# <<< lib:([A-Za-z0-9_]+)\s*$")


def open_marker(name: str) -> str:
    return f"# >>> lib:{name} (generated from berry_scripts/_lib/{name}.be — do not edit)"


def close_marker(name: str) -> str:
    return f"# <<< lib:{name}"


def render(src: str, lib_dir: Path, where: str) -> tuple[str, list[str]]:
    """Returns (new_source, errors). Replaces each marker region with the lib text."""
    errors: list[str] = []
    out: list[str] = []
    lines = src.split("\n")
    i = 0
    while i < len(lines):
        line = lines[i]
        m_open = OPEN_RE.match(line)
        if not m_open:
            if CLOSE_RE.match(line):
                errors.append(f"{where}:{i + 1}: stray '# <<<' marker without an opening marker")
            out.append(line)
            i += 1
            continue
        name = m_open.group(1)
        j = i + 1
        while j < len(lines) and not CLOSE_RE.match(lines[j]) and not OPEN_RE.match(lines[j]):
            j += 1
        if j >= len(lines) or not CLOSE_RE.match(lines[j]) or CLOSE_RE.match(lines[j]).group(1) != name:
            errors.append(f"{where}:{i + 1}: lib:{name} region is not closed with '# <<< lib:{name}'")
            out.extend(lines[i:])
            return "\n".join(out), errors
        lib_path = lib_dir / f"{name}.be"
        if not lib_path.exists():
            errors.append(f"{where}:{i + 1}: unknown lib {name!r} (no {lib_path.relative_to(lib_dir.parent)})")
            out.extend(lines[i:j + 1])
        else:
            out.append(open_marker(name))
            out.extend(lib_path.read_text(encoding="utf-8").rstrip("\n").split("\n"))
            out.append(close_marker(name))
        i = j + 1
    return "\n".join(out), errors


def pack_scripts(berry_dir: Path):
    # Packs plus the starter pack; `_lib` itself is the source, never a target.
    for pack in sorted(p for p in berry_dir.iterdir() if p.is_dir() and p.name != "_lib"):
        yield from sorted(pack.glob("*.be"))


def check_or_build(berry_dir: Path = BERRY_DIR, write: bool = False) -> list[str]:
    """Returns problems. With write=True stale regions are rewritten (and not reported)."""
    problems: list[str] = []
    lib_dir = berry_dir / "_lib"
    for path in pack_scripts(berry_dir):
        src = path.read_text(encoding="utf-8")
        if "lib:" not in src:
            continue
        rel = f"{path.parent.name}/{path.name}"
        new, errs = render(src, lib_dir, rel)
        problems.extend(errs)
        if errs or new == src:
            continue
        if write:
            path.write_text(new, encoding="utf-8")
            print(f"updated {rel}")
        else:
            problems.append(
                f"{rel}: generated lib region is out of date — run python3 tools/build_berry_packs.py"
            )
    return problems


def main(argv: list[str]) -> int:
    check = "--check" in argv
    problems = check_or_build(write=not check)
    if problems:
        print("BERRY LIB BUILD PROBLEMS:", file=sys.stderr)
        for p in problems:
            print(f"  - {p}", file=sys.stderr)
        return 1
    print("Berry shared-lib regions are up to date." if check else "Berry packs built.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
