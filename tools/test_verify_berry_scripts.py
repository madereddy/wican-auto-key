#!/usr/bin/env python3
"""Unit tests for tools/verify_berry_scripts.py (run: python3 tools/test_verify_berry_scripts.py).

Each test builds a tiny throw-away pack folder and checks the linter accepts the good
one and rejects the unsafe variants.
"""
import json
import shutil
import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import verify_berry_scripts as v  # noqa: E402

PACK = "test_pack"
INTERLOCKED_SRC = """
def is_safe_to_actuate()
  var rpm = uds(0x7E0, 0x7E8, '01 0C')
  var spd = uds(0x7E0, 0x7E8, '01 0D')
  return rpm != nil && spd != nil
end
if is_safe_to_actuate()
  can_tx(0x750, false, '4005301100400000')
end
"""


def cap(status):
    return {"status": status, "notes": "", "verified_by": None, "verified_on": None, "firmware": None}


def good_manifest():
    caps = {n: cap("unverified") for n in v.CONTRACT_SCRIPTS}
    return {
        "schema": 1, "pack": PACK, "contract_version": 1, "display_name": "Test",
        "vehicles": [{"make": "T", "model": "M", "years": "2015"}],
        "support_tier": "full", "allowed_can_tx_ids": ["0x750"],
        "interlocked_scripts": ["veh_unlock_safe", "veh_trunk"], "capabilities": caps,
    }


def good_scripts(pack=PACK):
    s = {n: "can_tx(0x750, false, '4005301100800000')\n" for n in v.CONTRACT_SCRIPTS}
    s["veh_unlock_safe"] = INTERLOCKED_SRC
    s["veh_trunk"] = INTERLOCKED_SRC
    s["veh_health_check"] = "log('ok')\n"
    s["veh_info"] = f"log('{{\"wican_auto_key_pack\":\"{pack}\",\"contract\":1}}')\n"
    return s


class LinterTests(unittest.TestCase):
    def setUp(self):
        self.tmp = Path(tempfile.mkdtemp())
        self.addCleanup(shutil.rmtree, self.tmp, ignore_errors=True)

    def build(self, manifest=None, scripts=None, extras=None):
        d = self.tmp / PACK
        d.mkdir()
        if manifest is not None:
            (d / "vehicle.json").write_text(json.dumps(manifest))
        for name, src in (scripts or good_scripts()).items():
            (d / f"{name}.be").write_text(src)
        for name, src in (extras or {}).items():
            (d / f"{name}.be").write_text(src)
        return v.verify_repo(self.tmp, verbose=False)

    def assertFails(self, failures, needle):
        self.assertTrue(any(needle in f for f in failures), f"{needle!r} not in {failures}")

    def test_good_pack_passes(self):
        self.assertEqual(self.build(good_manifest()), [])

    def test_missing_manifest(self):
        self.assertFails(self.build(None), "missing vehicle.json")

    def test_pack_name_must_match_folder(self):
        m = good_manifest(); m["pack"] = "other"
        self.assertFails(self.build(m), "folder name")

    def test_capability_set_must_match_contract(self):
        m = good_manifest(); del m["capabilities"]["veh_horn"]
        self.assertFails(self.build(m), "missing capability entry for veh_horn")
        self.setUp()
        m = good_manifest(); m["capabilities"]["veh_bogus"] = cap("unverified")
        self.assertFails(self.build(m), "not a contract script")

    def test_verified_needs_provenance(self):
        m = good_manifest(); m["capabilities"]["veh_lock"] = cap("verified")
        self.assertFails(self.build(m), "verified_by")

    def test_disallowed_can_id(self):
        s = good_scripts(); s["veh_lock"] = "can_tx(0x758, false, '00')\n"
        self.assertFails(self.build(good_manifest(), s), "not in manifest allowed_can_tx_ids")

    def test_manifest_cannot_allow_low_ids(self):
        m = good_manifest(); m["allowed_can_tx_ids"] = ["0x750", "0x2C1"]
        s = good_scripts(); s["veh_lock"] = "can_tx(0x2C1, false, '00')\n"
        f = self.build(m, s)
        self.assertFails(f, "not allowed")
        self.assertFails(f, "below 0x700")

    def test_non_literal_can_id_rejected(self):
        s = good_scripts(); s["veh_lock"] = "var ID = 0x750\ncan_tx(ID, false, '00')\n"
        self.assertFails(self.build(good_manifest(), s), "literal CAN id")

    def test_interlock_missing(self):
        s = good_scripts(); s["veh_trunk"] = "can_tx(0x750, false, '4005301100800000')\n"
        f = self.build(good_manifest(), s)
        self.assertFails(f, "veh_trunk.be: missing OBD RPM")
        self.assertFails(f, "is_safe_to_actuate")

    def test_manifest_cannot_drop_always_interlocked(self):
        m = good_manifest(); m["interlocked_scripts"] = []
        self.assertFails(self.build(m), "must be listed in interlocked_scripts")

    def test_placeholder_with_can_tx_rejected(self):
        m = good_manifest(); m["capabilities"]["veh_lock"] = cap("placeholder"); m["support_tier"] = "partial"
        self.assertFails(self.build(m), "status 'placeholder' but script actuates")

    def test_placeholder_interlocked_script_must_not_actuate_at_all(self):
        m = good_manifest(); m["capabilities"]["veh_trunk"] = cap("placeholder"); m["support_tier"] = "partial"
        s = good_scripts(); s["veh_trunk"] = "var r = uds(0x7E0, 0x7E8, '2F 01 02 03')\n"
        self.assertFails(self.build(m, s), "no can_tx( / uds( at all")

    def test_placeholder_interlocked_script_exempt_when_inert(self):
        m = good_manifest(); m["capabilities"]["veh_trunk"] = cap("placeholder"); m["support_tier"] = "partial"
        s = good_scripts(); s["veh_trunk"] = "log('veh_trunk: placeholder — nothing yet')\n"
        self.assertEqual(self.build(m, s), [])

    def test_inactive_script_must_say_so_in_its_output(self):
        # WiCAN answers 200 either way; the app reads '<name>: placeholder'.
        m = good_manifest(); m["capabilities"]["veh_horn"] = cap("placeholder"); m["support_tier"] = "partial"
        s = good_scripts(); s["veh_horn"] = "log('nothing to do here')\n"
        self.assertFails(self.build(m, s), "must log 'veh_horn: placeholder")
        self.setUp()
        m["capabilities"]["veh_horn"] = cap("unsupported")
        s["veh_horn"] = "log('veh_horn: unsupported on this car')\n"
        self.assertEqual(self.build(m, s), [])

    def test_telemetry_only_cannot_have_active_actuation(self):
        m = good_manifest(); m["support_tier"] = "telemetry_only"
        self.assertFails(self.build(m), "telemetry_only pack has active actuation")

    def test_veh_info_must_match_pack_and_be_read_only(self):
        s = good_scripts(); s["veh_info"] = good_scripts("wrong")["veh_info"]
        self.assertFails(self.build(good_manifest(), s), "wican_auto_key_pack")
        self.setUp()
        s = good_scripts(); s["veh_info"] += "can_tx(0x750, false, '00')\n"
        self.assertFails(self.build(good_manifest(), s), "veh_info must be read-only")
        self.setUp()
        s = good_scripts(); s["veh_info"] = s["veh_info"].replace('"contract":1', '"contract":2')
        self.assertFails(self.build(good_manifest(), s), '"contract":1')

    def test_extra_script_with_can_tx_must_be_interlocked(self):
        f = self.build(good_manifest(), extras={"veh_probe_body": "var ARMED = false\n" + INTERLOCKED_SRC})
        self.assertFails(f, "must be in interlocked_scripts")

    def test_uds_ext_counts_against_runtime_budget(self):
        # 29-bit requests (Honda 0x18DAxxF1) time out just like 11-bit ones.
        src = "var i = 0\nwhile i < 9\n  uds_ext(0x18DA40F1, 0x18DAF140, '22 F1 81')\n  i += 1\nend\n"
        self.assertEqual(v.estimate_runtime_ms(src), 9 * v.UDS_TIMEOUT_MS)
        self.assertFails(self.build(good_manifest(), extras={"veh_probe_x": src}), "exceeds safe default budget")

    # --- rule 5b: diagnostic services and 29-bit body modules -----------------
    HONDA_UNLOCK = (
        "def is_safe_to_actuate_dual(tx, rx)\n"
        "  var rpm = uds(0x7E0, 0x7E8, '01 0C')\n"
        "  var spd = uds(0x7E0, 0x7E8, '01 0D')\n"
        "  var r29 = uds_ext(tx, rx, '01 0C')\n"
        "  return rpm != nil && spd != nil && r29 != nil\n"
        "end\n"
        "var UNLOCK = '2F 12 34 03 01'\n"
        "if is_safe_to_actuate_dual(0x18DA10F1, 0x18DAF110)\n"
        "  uds_ext(0x18DA40F1, 0x18DAF140, '10 03')\n"
        "  uds_ext(0x18DA40F1, 0x18DAF140, UNLOCK)\n"
        "end\n"
    )

    def honda(self, ids=("0x18DA40F1",), **script_overrides):
        m = good_manifest()
        m["allowed_uds_ext_ids"] = list(ids)
        s = good_scripts()
        s["veh_unlock_safe"] = self.HONDA_UNLOCK
        s.update(script_overrides)
        return m, s

    def test_29bit_body_actuation_to_listed_id_passes(self):
        m, s = self.honda()
        self.assertEqual(self.build(m, s), [])

    def test_29bit_actuation_to_unlisted_id_rejected(self):
        m, s = self.honda(ids=())
        self.assertFails(self.build(m, s), "not in manifest allowed_uds_ext_ids")

    def test_manifest_cannot_list_protected_or_functional_29bit_ids(self):
        for bad, needle in (("0x18DA10F1", "engine"), ("0x18DA30F1", "EPS"), ("0x18DA53F1", "SRS"),
                            ("0x18DAEFF1", "gateway"), ("0x18DB33F1", "physical"), ("0x750", "physical")):
            with self.subTest(bad=bad):
                shutil.rmtree(self.tmp / PACK, ignore_errors=True)
                m, s = self.honda(ids=(bad,))
                self.assertFails(self.build(m, s), needle)

    def test_forbidden_services_rejected(self):
        for req, needle in (("27 01", "security access"), ("2E F1 90 00", "write data"),
                            ("11 01", "ECU reset"), ("14 FF FF FF", "clear DTCs"),
                            ("10 02", "default (01) or extended (03)"), ("85 02", "control DTC setting"),
                            ("23 00", "not an allowed diagnostic service")):
            with self.subTest(req=req):
                shutil.rmtree(self.tmp / PACK, ignore_errors=True)
                m, s = self.honda()
                s["veh_unlock_safe"] = self.HONDA_UNLOCK.replace("'10 03'", f"'{req}'")
                self.assertFails(self.build(m, s), needle)

    def test_request_must_be_resolvable(self):
        m, s = self.honda()
        s["veh_unlock_safe"] = self.HONDA_UNLOCK.replace("var UNLOCK = '2F 12 34 03 01'", "var UNLOCK = make()")
        self.assertFails(self.build(m, s), "must be a literal hex string")

    def test_helper_parameter_requests_are_followed(self):
        m, s = self.honda()
        s["veh_lock"] = ("def send(req)\n  uds_ext(0x18DA40F1, 0x18DAF140, req)\nend\n"
                         "send('2F 12 34 03 02')\nsend('27 01')\n")
        self.assertFails(self.build(m, s), "security access")

    def test_placeholder_with_diag_actuation_rejected(self):
        m, s = self.honda()
        m["capabilities"]["veh_lock"] = cap("placeholder")
        m["support_tier"] = "partial"
        s["veh_lock"] = "uds_ext(0x18DA40F1, 0x18DAF140, '2F 12 34 03 02')\n"
        self.assertFails(self.build(m, s), "status 'placeholder' but script actuates")

    def test_extra_script_with_diag_actuation_must_be_interlocked(self):
        m, s = self.honda()
        f = self.build(m, s, extras={"veh_probe_x": "uds_ext(0x18DA40F1, 0x18DAF140, '31 01 12 34')\n"})
        self.assertFails(f, "must be in interlocked_scripts")

    def test_read_only_probe_may_compute_ids(self):
        m, s = self.honda()
        probe = ("var a = 0x40\nuds_ext(0x18DA00F1 | (a << 8), 0x18DAF100 | a, '22 F1 81')\n"
                 "log('uds_ext(0x18DA40F1, 0x18DAF140, 27 01) in a string is not a call')\n")
        self.assertEqual(self.build(m, s, extras={"veh_probe_x": probe}), [])

    def test_11bit_uds_actuation_needs_allowed_can_id(self):
        m, s = self.honda()
        s["veh_lock"] = "uds(0x7E0, 0x7E8, '2F 01 02 03')\n"
        self.assertFails(self.build(m, s), "not in manifest allowed_can_tx_ids")

    def test_29bit_claim_needs_allowed_id(self):
        m, s = self.honda()
        s["veh_lock"] = "obd_claim(0x18DA30F1, 0x18DAF130, true)\nobd_request('2F 12 34 03 02')\nobd_release()\n"
        self.assertFails(self.build(m, s), "obd_claim() target 0x18DA30F1 is not in manifest allowed_uds_ext_ids")

    def test_raw_29bit_can_tx_rejected(self):
        m, s = self.honda()
        s["veh_lock"] = "can_tx(0x18DA40F1, true, '0322F18100000000')\n"
        self.assertFails(self.build(m, s), "literal CAN id")

    def test_probe_must_ship_disarmed(self):
        m = good_manifest(); m["interlocked_scripts"].append("veh_probe_body")
        f = self.build(m, extras={"veh_probe_body": "var ARMED = true\n" + INTERLOCKED_SRC})
        self.assertFails(f, "ARMED = false")

    def test_asset_copies_must_be_in_sync(self):
        self.assertEqual(self.build(good_manifest()), [])
        assets = self.tmp.parent / (self.tmp.name + "_assets")
        assets.mkdir()
        self.addCleanup(shutil.rmtree, assets, ignore_errors=True)
        self.assertTrue(v.check_assets_in_sync(self.tmp, assets))  # missing
        shutil.copyfile(self.tmp / PACK / "vehicle.json", assets / f"{PACK}.json")
        self.assertEqual(v.check_assets_in_sync(self.tmp, assets), [])
        (assets / f"{PACK}.json").write_text("{}")
        self.assertFails(v.check_assets_in_sync(self.tmp, assets), "stale")

    def test_underscore_folders_are_not_packs(self):
        self.assertEqual(self.build(good_manifest()), [])
        junk = self.tmp / "_template"
        junk.mkdir()
        (junk / "veh_lock.be").write_text("can_tx(0x100, false, '00')\n")
        (junk / "vehicle.json").write_text("not json")
        self.assertEqual(v.verify_repo(self.tmp, verbose=False), [])

    def test_stale_or_broken_lib_region_is_rejected(self):
        lib = self.tmp / "_lib"
        lib.mkdir()
        (lib / "obd_interlock.be").write_text("# helper v2\n")
        s = good_scripts()
        s["veh_trunk"] = "# >>> lib:obd_interlock (x)\n# helper v1\n# <<< lib:obd_interlock\n" + INTERLOCKED_SRC
        self.assertFails(self.build(good_manifest(), s), "out of date")
        self.setUp()
        (self.tmp / "_lib").mkdir()
        s["veh_trunk"] = "# >>> lib:obd_interlock\n" + INTERLOCKED_SRC
        self.assertFails(self.build(good_manifest(), s), "not closed")
        self.setUp()
        (self.tmp / "_lib").mkdir()
        s["veh_trunk"] = "# >>> lib:nope\n# <<< lib:nope\n" + INTERLOCKED_SRC
        self.assertFails(self.build(good_manifest(), s), "unknown lib")

    def test_lib_region_uds_does_not_make_placeholder_active(self):
        lib = self.tmp / "_lib"
        lib.mkdir()
        (lib / "obd_interlock.be").write_text("def h()\n  return uds(0x7E0, 0x7E8, '01 0C')\nend\n")
        m = good_manifest()
        m["capabilities"]["veh_trunk"] = cap("placeholder")
        m["support_tier"] = "partial"
        s = good_scripts()
        s["veh_trunk"] = ("# >>> lib:obd_interlock (generated from berry_scripts/_lib/obd_interlock.be — do not edit)\ndef h()\n  return uds(0x7E0, 0x7E8, '01 0C')\nend\n"
                          "# <<< lib:obd_interlock\nlog('veh_trunk: placeholder')\n")
        self.assertEqual(self.build(m, s), [])

    def test_repo_as_checked_in_passes(self):
        root = Path(__file__).resolve().parent.parent
        self.assertEqual(
            v.verify_repo(root / "berry_scripts", root / "flutter_app" / "assets" / "packs", verbose=False), [])


if __name__ == "__main__":
    unittest.main()
