#!/usr/bin/env python3
"""
One-command WiCAN PRO v6 provisioning, backup, and Berry script deployer.

Saves you from manually copy-pasting all 8 Berry scripts when you get home:
- Runs the Berry static safety linter before touching the device.
- Backs up existing WiCAN PRO info, AutoPID config, and scripts into `secrets/`.
- Compiles (POST /api/scripts/check) and uploads all `veh_*.be` scripts for the chosen vehicle (`toyota_2015_main_body`, `honda_2015_micu`, `honda_2025_cgw`, or `toyota_2025_tnga`).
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


def check_berry_script(client: WicanHttpClient, source: str) -> tuple[bool, str]:
    """Compiles a script on the device without running it (POST /api/scripts/check).

    Catches Berry syntax errors AND unknown binding names (a bare name that was
    never set is a compile error in Berry) before anything is uploaded.
    """
    status, text = client.request(
        "POST", "/api/scripts/check",
        body=json.dumps({"src": source}).encode("utf-8"),
        content_type="application/json",
    )
    if status == 401:
        return False, "HTTP 401 Unauthorized — pass --token <AppToken> (or the admin password)"
    if not (200 <= status < 300):
        return False, f"POST /api/scripts/check -> HTTP {status}: {text[:200]}"
    try:
        result = json.loads(text)
    except json.JSONDecodeError:
        return False, f"unexpected check reply: {text[:200]}"
    if result.get("ok") is True:
        return True, "compiles"
    return False, f"compile error: {text[:300]}"


def upload_berry_script(client: WicanHttpClient, name: str, source: str) -> tuple[bool, str]:
    """Stores a script as /data/scripts/<name>.be via the documented file route.

    Scripts are plain files: POST /api/fs/upload?path=/data/scripts/<name>.be
    with the raw source as the body (docs.meatpi.com: HTTP API > Data > Scripts).
    """
    path = f"/api/fs/upload?path=/data/scripts/{name}.be"
    status, text = client.request("POST", path, body=source.encode("utf-8"),
                                  content_type="application/octet-stream")
    if 200 <= status < 300:
        return True, f"POST {path} -> HTTP {status}"
    if status == 401:
        return False, "HTTP 401 Unauthorized — pass --token <AppToken> (or the admin password)"
    if status == 503:
        return False, "HTTP 503 — another file transfer is running; retry in a moment"
    return False, f"POST {path} -> HTTP {status}: {text[:160]}"


def main() -> int:
    parser = argparse.ArgumentParser(description="Provision WiCAN PRO v6 with Berry scripts & backup")
    parser.add_argument("--host", default="http://192.168.0.10", help="WiCAN PRO base URL")
    parser.add_argument("--token", default="", help="WiCAN v6 App Token (Bearer auth)")
    parser.add_argument("--user", default="admin", help="Basic auth username (if not using token)")
    parser.add_argument("--password", default="", help="Basic auth password (if not using token)")
    parser.add_argument("--vehicle", default="toyota_2015_main_body", choices=["toyota_2015_main_body", "honda_2015_micu", "honda_2025_cgw", "toyota_2025_tnga"])
    parser.add_argument("--backup", action="store_true", help="Save WiCAN backup snapshot under secrets/")
    parser.add_argument("--deploy-scripts", action="store_true", help="Upload all veh_*.be Berry scripts for the vehicle")
    parser.add_argument("--verify", action="store_true", help="Verify /api/info, /api/battery, and installed scripts")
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
        for ep in ["/api/info", "/api/status", "/api/battery", "/api/scripts", "/api/autopid", "/api/autopid/config"]:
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
        sc_mkdir, mkdir_body = client.request("POST", "/api/fs/mkdir?path=/data/scripts")
        if not (200 <= sc_mkdir < 300):
            print(f"    (mkdir /data/scripts -> HTTP {sc_mkdir}: {mkdir_body.strip()[:120]}; continuing)")
        for sp in scripts:
            ok, detail = check_berry_script(client, sp.read_text(encoding="utf-8"))
            if not ok:
                print(f"  [FAIL] {sp.stem}: {detail}", file=sys.stderr)
                return 1
            ok, detail = upload_berry_script(client, sp.stem, sp.read_text(encoding="utf-8"))
            if not ok:
                print(f"  [FAIL] {sp.stem}: {detail}", file=sys.stderr)
                return 1
            print(f"  [OK]   {sp.stem:<18} ({detail})")

    if args.verify or args.deploy_scripts:
        print("==> Step 4: Verifying installed scripts & device status...")
        sc_bat, bat_body = client.request("GET", "/api/battery")
        sc_scr, scr_body = client.request("GET", "/api/scripts")
        print(f"    /api/battery (HTTP {sc_bat}): {bat_body.strip()[:160]}")
        print(f"    /api/scripts (HTTP {sc_scr}): {scr_body.strip()[:240]}")
        try:
            scr_json = json.loads(scr_body)
            if scr_json.get("enabled") is False:
                print("WARNING: script engine is OFF — Scripts > Settings > Enabled, then Submit.", file=sys.stderr)
            print(f"    Script runtime budget: {scr_json.get('max_runtime_ms')} ms")
        except (json.JSONDecodeError, AttributeError):
            pass

        expected_names = {s.stem for s in scripts}
        missing = [n for n in sorted(expected_names) if n not in scr_body]
        if missing:
            print(f"WARNING: Scripts not listed in /api/scripts response: {missing}", file=sys.stderr)
            return 1
        print(f"    All {len(expected_names)} scripts verified on WiCAN PRO!")

    return 0


if __name__ == "__main__":
    raise SystemExit(main())
