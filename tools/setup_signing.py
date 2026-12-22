#!/usr/bin/env python3
# SPDX-License-Identifier: MPL-2.0
"""Creates the Android signing key once and stores it as GitHub Actions secrets.

Run it on your own computer, from a clone of this repository:

    python3 tools/setup_signing.py

1. Creates ~/wican-upload-keystore.jks with a random password (needs `keytool`,
   which comes with Java or Android Studio).
2. Writes flutter_app/android/key.properties (gitignored) for local builds.
3. Sends the four WICAN_UPLOAD_* secrets to GitHub (needs the `gh` command,
   signed in with `gh auth login`).

It never replaces an existing key: run it again to only repeat step 3. The key
and its password are never printed and never committed.
"""
from __future__ import annotations

import argparse
import base64
import os
import secrets
import shutil
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
ALIAS = "wican"


class SetupError(Exception):
    pass


def find_keytool() -> str | None:
    exe = "keytool.exe" if os.name == "nt" else "keytool"
    homes = [
        os.environ.get("JAVA_HOME"),
        "/Applications/Android Studio.app/Contents/jbr/Contents/Home",
        "/opt/android-studio/jbr",
        str(Path.home() / "android-studio/jbr"),
        os.path.join(os.environ.get("ProgramFiles", r"C:\Program Files"), "Android", "Android Studio", "jbr"),
    ]
    for home in homes:
        if home and (Path(home) / "bin" / exe).is_file():
            return str(Path(home) / "bin" / exe)
    return shutil.which("keytool")


def write_private(path: Path, text: str) -> None:
    """Creates [path] readable by this user only; never overwrites."""
    fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
    with os.fdopen(fd, "w", encoding="utf-8") as f:
        f.write(text)


def read_props(path: Path) -> dict[str, str]:
    pairs = (l.split("=", 1) for l in path.read_text(encoding="utf-8").splitlines()
             if "=" in l and not l.lstrip().startswith("#"))
    return {k.strip(): v.strip() for k, v in pairs}


def ensure_key(props_path: Path, keystore: Path) -> dict[str, str]:
    if props_path.exists():
        props = read_props(props_path)
        missing = [k for k in ("storeFile", "storePassword", "keyAlias", "keyPassword") if not props.get(k)]
        if missing:
            raise SetupError(f"{props_path} has no {', '.join(missing)}.")
        store = Path(props["storeFile"])
        store = store if store.is_absolute() else props_path.parent / store
        if not store.is_file():
            raise SetupError(f"{props_path} names {store}, which does not exist. Restore it from your backup.")
        print(f"Using the existing key {store}")
        return {**props, "storeFile": str(store)}
    if keystore.exists():
        raise SetupError(
            f"{keystore} exists, but {props_path} does not. This may be the key your installed app uses, so it was "
            "left alone. Write key.properties for it (README, 'Updating the app'), or pass --keystore with a new path.")
    keytool = find_keytool()
    if not keytool:
        raise SetupError("keytool was not found. Install Android Studio or Java (for example https://adoptium.net).")
    password = secrets.token_hex(24)
    run = subprocess.run(
        [keytool, "-genkeypair", "-keystore", str(keystore), "-storetype", "PKCS12", "-keyalg", "RSA",
         "-keysize", "2048", "-validity", "10000", "-alias", ALIAS, "-dname", "CN=WiCAN Auto-Key",
         "-storepass:env", "WICAN_NEW_PASSWORD", "-keypass:env", "WICAN_NEW_PASSWORD"],
        env={**os.environ, "WICAN_NEW_PASSWORD": password}, capture_output=True, text=True)
    if run.returncode != 0 or not keystore.is_file():
        raise SetupError(f"keytool failed: {(run.stderr or run.stdout).strip()}")
    os.chmod(keystore, 0o600)
    props = {"storeFile": keystore.as_posix(), "storePassword": password,
             "keyAlias": ALIAS, "keyPassword": password}
    write_private(props_path, "".join(f"{k}={v}\n" for k, v in props.items()))
    print(f"Created {keystore}\nCreated {props_path}")
    return props


def upload(props: dict[str, str]) -> None:
    gh = shutil.which("gh")
    if not gh:
        raise SetupError("The key is ready, but GitHub's `gh` command was not found. Install it from "
                         "https://cli.github.com, run `gh auth login`, then run this script again.")
    if subprocess.run([gh, "auth", "status"], cwd=ROOT, capture_output=True).returncode != 0:
        raise SetupError("The key is ready, but `gh` is not signed in. Run `gh auth login`, then this script again.")
    values = {
        "WICAN_UPLOAD_KEYSTORE_BASE64": base64.b64encode(Path(props["storeFile"]).read_bytes()).decode(),
        "WICAN_UPLOAD_KEYSTORE_PASSWORD": props["storePassword"],
        "WICAN_UPLOAD_KEY_ALIAS": props["keyAlias"],
        "WICAN_UPLOAD_KEY_PASSWORD": props["keyPassword"],
    }
    for name, value in values.items():
        # On stdin, so no value shows up in the process list or shell history.
        run = subprocess.run([gh, "secret", "set", name], input=value, cwd=ROOT, capture_output=True, text=True)
        if run.returncode != 0:
            raise SetupError(f"GitHub refused {name}: {run.stderr.strip()}")
        print(f"Saved GitHub secret {name}")


def main(argv: list[str] | None = None) -> int:
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("--keystore", type=Path, default=Path.home() / "wican-upload-keystore.jks")
    p.add_argument("--no-github", action="store_true", help="only create the key on this computer")
    a = p.parse_args(argv)
    props_path = ROOT / "flutter_app/android/key.properties"
    keystore = a.keystore.expanduser().resolve()
    try:
        if ROOT in keystore.parents:
            raise SetupError("Keep the keystore outside the repository.")
        props = ensure_key(props_path, keystore)
        if not a.no_github:
            upload(props)
    except SetupError as e:
        print(f"\nStopped: {e}", file=sys.stderr)
        return 1
    print(f"\nDone. Now back up these two files (password manager or USB stick):\n  {props['storeFile']}\n"
          f"  {props_path}\nIf they are lost, the installed app can never be updated without uninstalling it.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
