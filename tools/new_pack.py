#!/usr/bin/env python3
"""Creates a new vehicle pack from berry_scripts/_template/.

    python3 tools/new_pack.py honda_2020_xyz --make Honda --model Accord --years 2018-2022 \
        --display-name "Honda Accord 2018-2022 (B-CAN via OBD)"

Copies the starter pack, replaces `<PACK_ID>` / the manifest placeholders, regenerates
the shared-lib regions and runs the Berry linter on the result. The new pack starts as
`telemetry_only` with every actuation script a placeholder. It is NOT added to the app:
see CONTRIBUTING.md ("Adding a car") for tools/sync_pack_manifests.py and the
VehicleTemplate step.
"""
import argparse
import json
import re
import shutil
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import build_berry_packs  # noqa: E402
import verify_berry_scripts as lint  # noqa: E402

REPO = Path(__file__).resolve().parent.parent
PACK_ID_RE = re.compile(r"^[a-z][a-z0-9]*(_[a-z0-9]+)+$")


def create_pack(berry_dir: Path, pack_id: str, make="<Make>", model="<Model>",
                years="<years>", display_name=None) -> Path:
    if not PACK_ID_RE.match(pack_id):
        raise SystemExit(
            f"pack id {pack_id!r} must look like <make>_<years>_<platform>, e.g. honda_2020_bcan "
            "(lowercase letters, digits, underscores)"
        )
    template = berry_dir / "_template"
    dest = berry_dir / pack_id
    if dest.exists():
        raise SystemExit(f"{dest} already exists")
    shutil.copytree(template, dest, ignore=shutil.ignore_patterns("__pycache__"))
    for path in dest.iterdir():
        if path.suffix in (".be", ".md"):
            path.write_text(path.read_text(encoding="utf-8").replace("<PACK_ID>", pack_id),
                            encoding="utf-8")
    manifest_path = dest / "vehicle.json"
    m = json.loads(manifest_path.read_text(encoding="utf-8"))
    m["pack"] = pack_id
    m["display_name"] = display_name or f"{make} {model} {years}".strip()
    m["vehicles"] = [{"make": make, "model": model, "years": years}]
    manifest_path.write_text(json.dumps(m, indent=2) + "\n", encoding="utf-8")
    build_berry_packs.check_or_build(berry_dir, write=True)
    return dest


def main(argv=None) -> int:
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    ap.add_argument("pack_id")
    ap.add_argument("--make", default="<Make>")
    ap.add_argument("--model", default="<Model>")
    ap.add_argument("--years", default="<years>")
    ap.add_argument("--display-name")
    args = ap.parse_args(argv)
    berry_dir = REPO / "berry_scripts"
    dest = create_pack(berry_dir, args.pack_id, args.make, args.model, args.years, args.display_name)
    print(f"Created {dest.relative_to(REPO)}")
    failures = lint.verify_repo(berry_dir, None, verbose=False)
    if failures:
        print("Linter problems:", file=sys.stderr)
        for f in failures:
            print(f"  - {f}", file=sys.stderr)
        return 1
    print("Linter OK. Next: follow berry_scripts/%s/README.md and CONTRIBUTING.md." % args.pack_id)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
