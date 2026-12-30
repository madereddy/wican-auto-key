#!/usr/bin/env python3
"""Copies berry_scripts/<pack>/vehicle.json into flutter_app/assets/packs/<pack>.json,
and the pack's veh_*.be scripts into flutter_app/assets/pack_scripts/<pack>.json.

The Flutter app bundles the manifests so it knows, offline, what each pack can do,
and the scripts so it can install them on a WiCAN (Setup > Install Scripts).
CI fails if the copies are stale: re-run this tool after editing any vehicle.json
or script.   Use --check to only verify.
"""
import json
import shutil
import sys
from pathlib import Path


def sync(repo_root: Path, check_only: bool = False) -> list[str]:
    berry = repo_root / "berry_scripts"
    dest = repo_root / "flutter_app" / "assets" / "packs"
    problems: list[str] = []
    wanted = {}
    for manifest in sorted(berry.glob("*/vehicle.json")):
        if manifest.parent.name.startswith("_"):
            continue  # _template / _lib are not packs and must never ship in the app
        wanted[f"{manifest.parent.name}.json"] = manifest
    if not check_only:
        dest.mkdir(parents=True, exist_ok=True)
    for name, src in wanted.items():
        target = dest / name
        if not target.exists() or target.read_bytes() != src.read_bytes():
            problems.append(name)
            if not check_only:
                shutil.copyfile(src, target)
    if dest.exists():
        for stale in sorted(dest.glob("*.json")):
            if stale.name not in wanted:
                problems.append(f"{stale.name} (stale)")
                if not check_only:
                    stale.unlink()
    return problems


def sync_scripts(repo_root: Path, check_only: bool = False) -> list[str]:
    berry = repo_root / "berry_scripts"
    dest = repo_root / "flutter_app" / "assets" / "pack_scripts"
    problems: list[str] = []
    wanted = {}
    for manifest in sorted(berry.glob("*/vehicle.json")):
        pack = manifest.parent.name
        if not pack.startswith("_"):
            # read_text turns CRLF checkouts into the LF text that gets uploaded.
            scripts = {f.stem: f.read_text(encoding="utf-8") for f in sorted(manifest.parent.glob("veh_*.be"))}
            wanted[f"{pack}.json"] = {"pack": pack, "scripts": scripts}
    if not check_only:
        dest.mkdir(parents=True, exist_ok=True)
    for name, bundle in wanted.items():
        target = dest / name
        try:
            same = json.loads(target.read_text(encoding="utf-8")) == bundle
        except (OSError, ValueError):
            same = False
        if not same:
            problems.append(f"pack_scripts/{name}")
            if not check_only:
                target.write_bytes((json.dumps(bundle, indent=1, ensure_ascii=False) + "\n").encode("utf-8"))
    for stale in sorted(dest.glob("*.json")):
        if stale.name not in wanted:
            problems.append(f"pack_scripts/{stale.name} (stale)")
            if not check_only:
                stale.unlink()
    return problems


def main() -> int:
    check_only = "--check" in sys.argv[1:]
    root = Path(__file__).resolve().parent.parent
    changed = sync(root, check_only) + sync_scripts(root, check_only)
    if check_only:
        if changed:
            print("Out of sync: " + ", ".join(changed), file=sys.stderr)
            return 1
        print("Pack manifests and scripts in sync.")
        return 0
    print("Updated: " + ", ".join(changed) if changed else "Already in sync.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
