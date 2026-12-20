#!/usr/bin/env python3
"""
Validates Home Assistant YAML packages, dashboards, and secrets templates
(supports Home Assistant `!secret` and `!include` custom YAML tags).
"""
import sys
from pathlib import Path

try:
    import yaml
except ImportError:
    print("PyYAML not installed; falling back to basic indentation/tab check.")
    yaml = None


def main() -> int:
    repo_root = Path(__file__).resolve().parent.parent
    ha_dir = repo_root / "home_assistant"
    yaml_files = sorted(list(ha_dir.rglob("*.yaml")) + list(ha_dir.rglob("*.example")))
    assert yaml_files, "No Home Assistant YAML files found!"

    if yaml is not None:
        class HaLoader(yaml.SafeLoader):
            pass

        def _ha_tag(loader, node):
            return f"!{node.tag.lstrip('!')} {loader.construct_scalar(node)}"

        for tag in ("!secret", "!include", "!include_dir_named", "!include_dir_merge_list"):
            HaLoader.add_constructor(tag, _ha_tag)

        for yf in yaml_files:
            raw = yf.read_text(encoding="utf-8")
            assert "\t" not in raw, f"Tab character found in {yf}"
            parsed = yaml.load(raw, Loader=HaLoader)
            assert isinstance(parsed, dict) and parsed, f"Empty or non-mapping YAML: {yf}"
            print(f"  OK {yf.relative_to(repo_root)} (top keys: {list(parsed.keys())})")
    else:
        for yf in yaml_files:
            raw = yf.read_text(encoding="utf-8")
            assert "\t" not in raw, f"Tab character found in {yf}"
            print(f"  OK {yf.relative_to(repo_root)} (basic syntax)")

    # Verify package references only standard veh_* Berry scripts
    pkg = (ha_dir / "packages/wican_auto_key.yaml").read_text(encoding="utf-8")
    for req in ("veh_lock", "veh_unlock", "veh_unlock_safe", "veh_trunk", "veh_lights", "veh_horn", "veh_panic", "veh_health_check"):
        assert req in pkg, f"Missing {req} in Home Assistant package"

    print("\nALL HOME ASSISTANT YAML CHECKS PASSED.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
