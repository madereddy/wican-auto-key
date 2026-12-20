#!/usr/bin/env python3
"""
One-command WiCAN PRO v6 provisioning, backup, and Berry script deployer.

Saves you from manually copy-pasting all 8 Berry scripts when you get home:
- Runs the Berry static safety linter before touching the device.
- Backs up existing WiCAN PRO info, AutoPID config, and scripts into `secrets/`.
- Uploads all 8 `veh_*.be` scripts for the chosen vehicle (`toyota_2015_main_body`, `honda_2015_micu`, `honda_2025_cgw`, or `toyota_2025_tnga`).
- Supports `--dry-run` (offline verification) and `--token` / `--password` for v6 beta.19+ auth.

Examples:
    # Verify offline right now (no hardware needed):
    python3 tools/provision_wican.py --vehicle toyota_2015_main_body --dry-run

    # Deploy at home over WiCAN Wi-Fi AP or LAN IP:
    python3 tools/provision_wican.py --host http://192.168.0.10 --token YOUR_APP_TOKEN --vehicle toyota_2015_main_body --backup --deploy-scripts --verify
"""
import argparse
import base64
import json
import subprocess
import sys
import urllib.error
import urllib.request
from datetime import datetime
from pathlib import Path


class WicanHttpClient:
    def __init__(self, base_url: str, token: str = "", user: str = "admin", password: str = "", timeout: float = 8.0):
        self.base_url = base_url.rstrip("/")
        self.token = token
        self.user = user
        self.password = password
        self.timeout = timeout

    def _headers(self, content_type: str | None = None) -> dict[str, str]:
        h = {"Accept": "application/json"}
        if content_type:
            h["Content-Type"] = content_type
        if self.token:
            h["Authorization"] = f"Bearer {self.token}"
        elif self.password:
            raw = base64.b64encode(f"{self.user}:{self.password}".encode("utf-8")).decode("ascii")
            h["Authorization"] = f"Basic {raw}"
        return h

    def request(self, method: str, path: str, body: bytes | None = None, content_type: str | None = None) -> tuple[int, str]:
        url = f"{self.base_url}{path}"
        req = urllib.request.Request(url, data=body, headers=self._headers(content_type), method=method)
        try:
            with urllib.request.urlopen(req, timeout=self.timeout) as resp:
                return resp.status, resp.read().decode("utf-8", errors="replace")
        except urllib.error.HTTPError as e:
            return e.code, e.read().decode("utf-8", errors="replace")


def upload_berry_script(client: WicanHttpClient, name: str, source: str) -> tuple[bool, str]:
    """Tries standard WiCAN v6 script save routes gracefully across beta builds."""
    attempts = [
        ("POST", "/api/scripts", json.dumps({"name": name, "source": source}).encode("utf-8"), "application/json"),
        ("PUT", f"/api/scripts/{name}", json.dumps({"name": name, "source": source}).encode("utf-8"), "application/json"),
        ("POST", "/api/scripts/save", json.dumps({"name": name, "code": source}).encode("utf-8"), "application/json"),
    ]
    last_err = ""
    for method, path, body, ctype in attempts:
        status, text = client.request(method, path, body=body, content_type=ctype)
        if 200 <= status < 300:
            return True, f"{method} {path} -> HTTP {status}"
        if status == 401:
            return False, "HTTP 401 Unauthorized — pass --token <AppToken> (WiCAN v6 beta.19+)"
        last_err = f"{method} {path} -> HTTP {status}: {text[:120]}"
    return False, last_err


def main() -> int:
    parser = argparse.ArgumentParser(description="Provision WiCAN PRO v6 with Berry scripts & backup")
    parser.add_argument("--host", default="http://192.168.0.10", help="WiCAN PRO base URL")
    parser.add_argument("--token", default="", help="WiCAN v6 App Token (Bearer auth)")
    parser.add_argument("--user", default="admin", help="Basic auth username (if not using token)")
    parser.add_argument("--password", default="", help="Basic auth password (if not using token)")
    parser.add_argument("--vehicle", default="toyota_2015_main_body", choices=["toyota_2015_main_body", "honda_2015_micu", "honda_2025_cgw", "toyota_2025_tnga"])
    parser.add_argument("--backup", action="store_true", help="Save WiCAN backup snapshot under secrets/")
    parser.add_argument("--deploy-scripts", action="store_true", help="Upload all 8 Berry scripts for the vehicle")
    parser.add_argument("--verify", action="store_true", help="Verify /api/info, /api/status, and installed scripts")
    parser.add_argument("--dry-run", action="store_true", help="Validate scripts & print plan without network calls")
    args = parser.parse_args()

    repo_root = Path(__file__).resolve().parent.parent
    linter = repo_root / "tools" / "verify_berry_scripts.py"

    print("==> Step 1: Running Berry safety & contract linter...")
    r = subprocess.run([sys.executable, str(linter)], capture_output=True, text=True)
    if r.returncode != 0:
        print(r.stdout)
        print(r.stderr, file=sys.stderr)
        return 1
    print("    Berry contract & OBD interlock linter PASSED.")

    vehicle_dir = repo_root / "berry_scripts" / args.vehicle
    scripts = sorted(vehicle_dir.glob("*.be"))
    print(f"==> Found {len(scripts)} Berry scripts for '{args.vehicle}': {[s.stem for s in scripts]}")

    if args.dry_run:
        print("==> Dry-run complete. No network calls made.")
        return 0

    client = WicanHttpClient(args.host, token=args.token, user=args.user, password=args.password)

    # Connectivity & firmware check
    print(f"==> Step 2: Reaching WiCAN PRO at {args.host}...")
    status, info_raw = client.request("GET", "/api/info")
    if status == 401:
        print("ERROR: HTTP 401 Unauthorized. Create an App Token in WiCAN Web UI (Settings > Web server > App tokens) and pass --token.", file=sys.stderr)
        return 1
    if not (200 <= status < 300):
        print(f"ERROR: GET /api/info failed (HTTP {status}): {info_raw}", file=sys.stderr)
        return 1
    print(f"    Connected: {info_raw.strip()[:200]}")

    if args.backup:
        secrets_dir = repo_root / "secrets"
        secrets_dir.mkdir(exist_ok=True)
        ts = datetime.now().strftime("%Y%m%d_%H%M%S")
        backup = {"timestamp": ts, "host": args.host, "endpoints": {}}
        for ep in ["/api/info", "/api/status", "/api/scripts", "/api/autopid", "/api/autopid/config"]:
            sc, body = client.request("GET", ep)
            try:
                backup["endpoints"][ep] = {"status": sc, "json": json.loads(body)}
            except json.JSONDecodeError:
                backup["endpoints"][ep] = {"status": sc, "raw": body}
        out_path = secrets_dir / f"wican_backup_{ts}.json"
        out_path.write_text(json.dumps(backup, indent=2), encoding="utf-8")
        print(f"==> Backup saved to {out_path} (gitignored).")

    if args.deploy_scripts:
        print(f"==> Step 3: Uploading {len(scripts)} Berry scripts...")
        for sp in scripts:
            ok, detail = upload_berry_script(client, sp.stem, sp.read_text(encoding="utf-8"))
            if not ok:
                print(f"  [FAIL] {sp.stem}: {detail}", file=sys.stderr)
                return 1
            print(f"  [OK]   {sp.stem:<18} ({detail})")

    if args.verify or args.deploy_scripts:
        print("==> Step 4: Verifying installed scripts & device status...")
        sc_stat, stat_body = client.request("GET", "/api/status")
        sc_scr, scr_body = client.request("GET", "/api/scripts")
        print(f"    /api/status  (HTTP {sc_stat}): {stat_body.strip()[:160]}")
        print(f"    /api/scripts (HTTP {sc_scr}): {scr_body.strip()[:240]}")

        expected_names = {s.stem for s in scripts}
        missing = [n for n in sorted(expected_names) if n not in scr_body]
        if missing:
            print(f"WARNING: Scripts not listed in /api/scripts response: {missing}", file=sys.stderr)
            return 1
        print("    All 8 contract scripts verified on WiCAN PRO!")

    return 0


if __name__ == "__main__":
    raise SystemExit(main())
