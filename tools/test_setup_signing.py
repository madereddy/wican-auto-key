#!/usr/bin/env python3
# SPDX-License-Identifier: MPL-2.0
"""Tests setup_signing.py with a fake gh (and the real keytool when present)."""
import base64
import contextlib
import io
import os
import subprocess
import tempfile
import unittest
from pathlib import Path
from unittest import mock

import setup_signing as s


@unittest.skipIf(os.name == "nt", "the fake gh is a shell script")
class SetupSigning(unittest.TestCase):
    def setUp(self):
        t = tempfile.TemporaryDirectory()
        self.addCleanup(t.cleanup)
        self.tmp = Path(t.name).resolve()
        self.root, self.sent, bin_ = self.tmp / "repo", self.tmp / "sent", self.tmp / "bin"
        for d in (self.root / "flutter_app/android", self.sent, bin_):
            d.mkdir(parents=True)
        gh = bin_ / "gh"
        gh.write_text(f'#!/bin/sh\necho "$*" >> {self.tmp}/args\n[ "$1" = secret ] && cat > {self.sent}/$3\nexit 0\n')
        gh.chmod(0o755)
        self.props = self.root / "flutter_app/android/key.properties"
        self.key = self.tmp / "home.jks"
        for p in (mock.patch.object(s, "ROOT", self.root),
                  mock.patch.dict(os.environ, {"PATH": f"{bin_}:{os.environ['PATH']}"})):
            p.start()
            self.addCleanup(p.stop)

    def run_it(self, *args):
        out = io.StringIO()
        with contextlib.redirect_stdout(out), contextlib.redirect_stderr(out):
            code = s.main(["--keystore", str(self.key), *args])
        return code, out.getvalue()

    @unittest.skipUnless(s.find_keytool(), "no keytool")
    def test_creates_uploads_and_never_replaces(self):
        code, out = self.run_it()
        self.assertEqual(code, 0, out)
        props = s.read_props(self.props)
        self.assertEqual((self.sent / "WICAN_UPLOAD_KEYSTORE_PASSWORD").read_text(), props["storePassword"])
        self.assertEqual((self.sent / "WICAN_UPLOAD_KEY_PASSWORD").read_text(), props["keyPassword"])
        self.assertEqual((self.sent / "WICAN_UPLOAD_KEY_ALIAS").read_text(), "wican")
        self.assertEqual(base64.b64decode((self.sent / "WICAN_UPLOAD_KEYSTORE_BASE64").read_text()),
                         self.key.read_bytes())
        # The password opens the key, and never shows in output or arguments.
        subprocess.run([s.find_keytool(), "-list", "-keystore", str(self.key), "-alias", "wican",
                        "-storepass", props["storePassword"]], check=True, capture_output=True)
        self.assertNotIn(props["storePassword"], out + (self.tmp / "args").read_text())
        for f in (self.key, self.props):
            self.assertEqual(f.stat().st_mode & 0o077, 0, f)
        before = self.key.read_bytes(), self.props.read_text()
        self.assertEqual(self.run_it()[0], 0)
        self.assertEqual(before, (self.key.read_bytes(), self.props.read_text()))

    def test_an_orphan_keystore_is_left_alone(self):
        self.key.write_bytes(b"precious")
        code, out = self.run_it()
        self.assertEqual(code, 1)
        self.assertIn("left alone", out)
        self.assertEqual(self.key.read_bytes(), b"precious")
        self.assertFalse(self.props.exists())

    def test_missing_keystore_and_key_inside_the_repo_are_refused(self):
        self.props.write_text(f"storeFile={self.key}\nstorePassword=a\nkeyAlias=b\nkeyPassword=c\n")
        self.assertEqual(self.run_it()[0], 1)
        self.key = self.root / "k.jks"
        self.assertEqual(self.run_it()[0], 1)
        self.assertFalse(self.key.exists())
        self.assertEqual(list(self.sent.iterdir()), [])


if __name__ == "__main__":
    unittest.main()
