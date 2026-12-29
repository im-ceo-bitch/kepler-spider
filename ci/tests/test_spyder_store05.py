import re
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
APP = ROOT / "Console"
CORE = ROOT / "Packages/SpyderCore/Sources/SpyderCore"


class StoreChecks(unittest.TestCase):
    @unittest.skipUnless(shutil.which("swiftc"), "Swift toolchain required")
    def test_case_rules(self):
        with tempfile.TemporaryDirectory() as d:
            for v in ("5", "6"):
                exe = Path(d) / ("policy" + v)
                subprocess.run(["swiftc", "-j", "1", "-swift-version", v, "-warnings-as-errors",
                                CORE/"ServiceCase.swift", APP/"Security/SpyderCaseLedger.swift", APP/"Security/SpyderOperator.swift",
                                Path(__file__).with_name("spyder_case_ledger05_driver.swift"), "-o", exe],
                               check=True, timeout=80)
                self.assertIn("PASS case policy", subprocess.check_output([exe], text=True, timeout=8))

    def test_prompt_has_explicit_review(self):
        text = (APP/"Features/SpyderID/SpyderVaultChatView.swift").read_text()
        calls = re.findall(r"^\s*sendCloud\((.*)\)$", text, re.M)
        self.assertEqual(len(calls), 2)
        self.assertTrue(all("reviewed: true" in call for call in calls))
        self.assertIn("guard reviewed else { return }", text)
        self.assertIn("reviewSession == store.passSession", text)
        self.assertIn("offerClassification = false", text)
        self.assertIn("guard offerClassification", text)
        self.assertNotIn("sendCloud(", text.split("private func submit(", 1)[1].split("private func sendCloud", 1)[0])
        self.assertIn("pass.review.local", text)
        self.assertIn("pass.review.capture", text)

    def test_case_boundaries(self):
        code = (APP/"Security/SpyderCaseService.swift").read_text()
        self.assertLess(code.index("try save(ledger, at: location(ticket))"), code.index("try await SpyderCaseTransport.send("))
        self.assertIn("completionHandler(nil)", code)
        self.assertIn("isExcludedFromBackup = true", code)
        self.assertIn(".completeFileProtection", code)
        self.assertIn("applicationState == .active", code)
        self.assertNotIn("UserDefaults", code)
        self.assertIn('if action == "delete"', code.split("let packet: [String:String]", 1)[1].split("WalletVault.revealForSigning", 1)[0])
        identity = (CORE/"LocalIdentityStore.swift").read_text()
        self.assertIn('guard request.action == "delete"', identity)
        self.assertIn('guard request.action == "report" || request.action == "status"', identity)
        ui = (APP/"Features/Settings/SpyderAccountRequests.swift").read_text()
        self.assertIn("confirmationDialog(", ui)
        self.assertIn("owner == ticket, current", ui)
        self.assertEqual(ui.count("SpyderCaseService.delete("), 1)
        self.assertNotIn("SecItemDelete", ui)
        self.assertNotIn("WalletVault.", ui)


class FirstMessageObservations(unittest.TestCase):
    @staticmethod
    def evaluate(text):
        from importlib.util import spec_from_file_location, module_from_spec
        from io import StringIO
        spec = spec_from_file_location("observations", ROOT/"ci/measure_first_message.py")
        module = module_from_spec(spec)
        spec.loader.exec_module(module)
        return module.score(StringIO("trial,actions,received_ms,assisted\n" + text))

    def test_timeouts_and_help_are_counted(self):
        observations = "".join(f"{i},3,60000,0\n" for i in range(1, 10))
        result = self.evaluate(observations + "10,,,0\n")
        self.assertTrue(result["first_message_target_met"])
        self.assertEqual(result["reached_chats_in_three"], 9)
        self.assertEqual(result["delivered"], 9)
        result = self.evaluate(observations.replace(",60000,0", ",60000,1", 1) + "10,5,60001,0\n")
        self.assertEqual(result["unassisted_within_minute"], 8)
        self.assertFalse(result["first_message_target_met"])
        self.assertEqual(result["delivered"], 10)

    def test_incomplete_or_identifying_values_rejected(self):
        rows = "".join(f"{i},3,31000,0\n" for i in range(1, 10))
        for last in ["", "1,3,1000,0", "10,3,0,0", "10,,3000,0", "id.spyder,2,4000,0", "10,2,4000,0,unwanted"]:
            with self.assertRaises(ValueError):
                self.evaluate(rows + last)
