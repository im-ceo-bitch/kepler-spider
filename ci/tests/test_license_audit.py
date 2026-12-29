"""Audit the frozen release inputs even on Apple runners without a Cargo cache."""
import importlib.util
import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch


spec = importlib.util.spec_from_file_location("spyder_license_audit", Path(__file__).parents[1]/"license_audit.py")
audit = importlib.util.module_from_spec(spec)
spec.loader.exec_module(audit)


class LicenseAudit(unittest.TestCase):
    def test_release_and_server_profiles_are_distinct(self):
        result = audit.verify()
        self.assertEqual(set(result["iOS"]["copyleft"]),
                         {"libsignal-protocol", "libsignal-core", "signal-crypto", "spqr", "hpke-rs", "hpke-rs-crypto"})
        self.assertEqual(result["Linux"]["copyleft"], [])
        self.assertGreater(result["Linux"]["normal"], 0)
        self.assertGreater(result["iOS"]["build_only"], 0)
        self.assertIn("base256emoji", result["iOS"]["missing"])

    def test_notice_integrity_and_source_pins(self):
        data = json.loads((audit.DOCS/"components.json").read_bytes())
        main = {r["name"]: r for r in data["rust"] if r["name"].startswith("libsignal")}
        for row in main.values():
            self.assertEqual(row["scopes"], {"iOS": "normal"})
            self.assertTrue(row["source"].endswith("#7475974889ab4fd18fb5adde205f05e4ac924953"))
            self.assertIn("repository/LICENSE", row["texts"])
        self.assertTrue(all(len(row["checksum"]) == 64 for row in data["rust"]
                            if row["source"].startswith("registry+")))
        self.assertNotIn("openmls", [r["name"] for r in data["rust"]])
        for row in data["rust"] + data["other"]:
            self.assertLessEqual(set(row["texts"].values()), data["texts"].keys())
        supplied = json.loads((audit.DOCS/"external.json").read_bytes())
        for digest, body in supplied["texts"].items():
            self.assertEqual(audit.sha(body.encode()), digest)

    def test_mismatch_rejected_without_modifying_released_files(self):
        with tempfile.TemporaryDirectory() as temp:
            out = Path(temp)
            for name in [*audit.REPORTS, "external.json", "review.json"]:
                (out/name).write_bytes((audit.DOCS/name).read_bytes())
            with patch.object(audit, "DOCS", out):
                (out/"NOTICES.txt").write_text("discarded")
                with self.assertRaisesRegex(ValueError, "drift"):
                    audit.verify()

    def test_proc_macro_and_duplicate_lines(self):
        self.assertEqual(audit.tree_rows("item v0.2.0 (proc-macro)\nitem v0.2.0 (*)\n"), {("item", "0.2.0")})
        for text in ("", "missing version", "tool v1\n╰── another v1.0.0"):
            with self.assertRaises(ValueError):
                audit.tree_rows(text)

    def test_cargo_graph_not_inferred_from_lockfile(self):
        sample = {"rust": [dict(name="a", version="1", license="MIT", source="registry+https",
                                scopes={"iOS":"normal","Linux":"normal"}, texts={}),
                           dict(name="a", version="1", license="MIT", source="git+https",
                                scopes={"iOS":"normal"}, texts={})]}
        with self.assertRaisesRegex(ValueError, "Duplicate"):
            audit.findings(sample)
        sample["rust"].pop()
        sample["rust"][0]["license"] = None
        with self.assertRaisesRegex(ValueError, "Unlicensed"):
            audit.findings(sample)
