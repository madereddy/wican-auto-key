#!/usr/bin/env python3
"""Checks that berry_scripts/_template stays a valid starting point: a pack created
from it passes the linter, and (when Berry is built) the behaviour tests."""
import json
import shutil
import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import new_pack  # noqa: E402
import verify_berry_scripts as lint  # noqa: E402

REPO = Path(__file__).resolve().parent.parent


class NewPackTests(unittest.TestCase):
    def setUp(self):
        self.tmp = Path(tempfile.mkdtemp())
        self.addCleanup(shutil.rmtree, self.tmp, ignore_errors=True)
        self.berry = self.tmp / "berry_scripts"
        for name in ("_lib", "_template"):
            shutil.copytree(REPO / "berry_scripts" / name, self.berry / name)

    def test_new_pack_passes_linter_and_starts_telemetry_only(self):
        dest = new_pack.create_pack(self.berry, "acme_2020_test", "Acme", "Roadster", "2019-2021")
        self.assertEqual(lint.verify_repo(self.berry, None, verbose=False), [])
        m = json.loads((dest / "vehicle.json").read_text())
        self.assertEqual(m["pack"], "acme_2020_test")
        self.assertEqual(m["support_tier"], "telemetry_only")
        self.assertEqual(m["allowed_can_tx_ids"], [])
        for name in lint.ACTUATION_SCRIPTS:
            self.assertEqual(m["capabilities"][name]["status"], "placeholder", name)
        self.assertIn('"wican_auto_key_pack":"acme_2020_test"', (dest / "veh_info.be").read_text())
        for f in dest.iterdir():
            self.assertNotIn("<PACK_ID>", f.read_text(), f.name)

    def test_template_itself_is_not_a_pack(self):
        # _lib and _template are skipped as packs (so "no packs" is the only complaint)
        self.assertEqual(lint.verify_repo(self.berry, None, verbose=False),
                         ["No vehicle directories found under berry_scripts/"])
        self.assertEqual(lint.build_berry_packs.check_or_build(self.berry), [])

    def test_bad_ids_and_duplicates_rejected(self):
        for bad in ("Acme", "acme", "acme-2020", "2020_acme", "acme__x"):
            with self.assertRaises(SystemExit):
                new_pack.create_pack(self.berry, bad)
        new_pack.create_pack(self.berry, "acme_2020_test")
        with self.assertRaises(SystemExit):
            new_pack.create_pack(self.berry, "acme_2020_test")

    def test_generated_region_drift_is_detected(self):
        new_pack.create_pack(self.berry, "acme_2020_test")
        f = self.berry / "acme_2020_test" / "veh_trunk.be"
        f.write_text(f.read_text().replace("return false", "return true", 1))
        failures = lint.verify_repo(self.berry, None, verbose=False)
        self.assertTrue(any("out of date" in x for x in failures), failures)


if __name__ == "__main__":
    unittest.main()
