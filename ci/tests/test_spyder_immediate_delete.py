"""Exercise the actual mobile operator, ledger, retry and receipt policies."""
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
APP = ROOT / "Console"
SERVICE = APP / "Security/SpyderCaseService.swift"
UI = APP / "Features/Settings/SpyderAccountRequests.swift"
LEGAL = APP / "Features/Onboarding/SpiderLegalView.swift"
OPERATOR = APP / "Security/SpyderOperator.swift"


class ImmediateDelete(unittest.TestCase):
    @unittest.skipUnless(shutil.which("swiftc"), "Swift toolchain required")
    def test_signed_profile_and_retry_contract(self):
        with tempfile.TemporaryDirectory() as directory:
            for version in ("5", "6"):
                driver = Path(directory) / ("immediate" + version)
                subprocess.run(["swiftc", "-swift-version", version, "-warnings-as-errors", "-j", "1",
                                ROOT/"Packages/SpyderCore/Sources/SpyderCore/ServiceCase.swift",
                                APP/"Security/SpyderCaseLedger.swift", OPERATOR, SERVICE,
                                Path(__file__).with_name("spyder_immediate_delete_driver.swift"), "-o", driver],
                               timeout=100, check=True)
                self.assertIn("PASS immediate deletion", subprocess.check_output([driver], text=True, timeout=15))

    @unittest.skipUnless(shutil.which("swiftc"), "Swift toolchain required")
    def test_consent_and_support_use_the_current_ui_language_without_service_keys(self):
        # Compile the application's non-UI legal model with the real language
        # helper. The registration domain belongs to this temporary process.
        document = LEGAL.read_text().split("struct SpiderLegalView:", 1)[0].replace("import SwiftUI", "import Foundation")
        shared = (ROOT/"Shared/SpyderID/SpyderIDModels.swift").read_text()
        with tempfile.TemporaryDirectory() as directory:
            standalone = Path(directory)/"main.swift"
            driver = Path(directory)/"legal"
            standalone.write_text(document + "\n" + shared[shared.index("private let spyderUzbekBundle:"):] + """
let language = CommandLine.arguments[1]
UserDefaults.standard.setVolatileDomain(["spyder.wallet.language":language], forName: UserDefaults.argumentDomain)
print(SpiderLegalDocument.terms.address?.absoluteString ?? "")
print(SpiderLegalDocument.privacy.address?.absoluteString ?? "")
print(SpiderLegalDocument.supportAddress?.absoluteString ?? "")
let privacy = SpiderLegalDocument.privacy.details.joined()
precondition(privacy.contains("HMAC") && privacy.contains("APNs") && privacy.contains("Cloudflare"))
precondition(SpyderOperator.origin == nil && !SpyderOperator.immediate)
""")
            subprocess.run(["swiftc", "-j", "1", ROOT/"Packages/SpyderCore/Sources/SpyderCore/ServiceCase.swift",
                            OPERATOR, LEGAL.parent/"SpiderGenesisPolicy.swift", standalone, "-o", driver],
                            timeout=100, check=True)
            for lang, expected in [("ru-RU", "ru"), ("uz_Latn", "uz"), ("en", "en"), ("fr", "en")]:
                data = subprocess.check_output([driver, lang], timeout=12, text=True)
                self.assertEqual(data.splitlines(), ["https://messenger.spyder.ac/" + expected + "/" + page
                                                    for page in ("terms", "privacy", "support")])

    @unittest.skipUnless(shutil.which("swiftc"), "Swift toolchain required")
    def test_ios_syntax_for_messenger_and_legacy(self):
        for flags in ([], ["-D", "SPYDER_MESSENGER_V2"]):
            subprocess.run(["swiftc", "-frontend", "-parse", *flags, SERVICE, OPERATOR, UI, LEGAL],
                           check=True, timeout=25)

    def test_destructive_action_requires_a_fresh_authenticated_ticket(self):
        code = SERVICE.read_text()
        self.assertIn("case 503: throw SpyderCaseError.unavailable", code)
        self.assertIn("c.timeoutIntervalForRequest = 38", code)
        self.assertIn("c.timeoutIntervalForResource = 42", code)
        self.assertLess(code.index("evaluatePolicy(.deviceOwnerAuthentication"), code.index("WalletVault.revealForSigning"))
        self.assertLess(code.index("try save(ledger, at: location(ticket))"), code.index("try await SpyderCaseTransport.send"))
        self.assertIn("let id = lookup ?? reuse ?? UUID()", code)
        self.assertIn("SpyderDeletionPolicy.validate(receipt", code)
        ui = UI.read_text()
        self.assertIn("role: .destructive", ui)
        self.assertIn("guard owner == ticket, current", ui)
        self.assertIn("SpyderDeletionPolicy.canSubmit(latest", ui)
        self.assertEqual(ui.count("run(ticket, submit: true)"), 1)
        self.assertIn("account.request.help", ui)
        self.assertIn("account.request.progress", ui)
        self.assertIn("SpiderLegalDocument.supportAddress", ui)
        legal = LEGAL.read_text()
        if 'legalVersion = "pilot-' in (LEGAL.parent/"SpiderGenesisPolicy.swift").read_text():
            self.assertIn("internal testing terms", legal)
        self.assertIn('language: sidText("ru", "en", "uz")', legal)
        for name in ("APNs", "HMAC"):
            self.assertGreaterEqual(legal.count(name), 3)
        for operation in ("SecItemDelete", "removeItem(", "WalletVault.delete"):
            self.assertNotIn(operation, ui + code)
