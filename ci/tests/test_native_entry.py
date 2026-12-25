"""Source-level invariants; executable iOS tests live in Tests/SpyderNativeEntryTests.swift."""
import plistlib
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
ONBOARD = ROOT / "Console/Features/Onboarding"

class NativeEntry(unittest.TestCase):
    def test_welcome_and_browser_are_not_messenger_conditional(self):
        onboarding = (ONBOARD / "WalletOnboardingView.swift").read_text()
        self.assertNotIn("SPYDER_MESSENGER_V2", onboarding)
        self.assertIn("if isAddingAccount { welcome } else { universalWelcome }", onboarding)
        start = onboarding.split("private var universalWelcome:", 1)[1].split("private var authenticationChoices:", 1)[0]
        self.assertNotIn("24 слов", start)
        self.assertNotIn(".disabled(!termsAccepted)", start)
        self.assertIn("entryIntent = .existing; step = .authentication", start)
        view = (ONBOARD / "SpyderUniversalAuthView.swift").read_text()
        self.assertLess(view.index("class SpyderBrowserAuthModel"), view.index("#if SPYDER_MESSENGER_V2"))
        transport = (ROOT / "Console/Security/SpyderUniversalAuthTransport.swift").read_text()
        self.assertNotIn("SPYDER_MESSENGER_V2", transport)

    def test_explicit_consent_and_no_local_creation_on_existing_login(self):
        onboarding = (ONBOARD / "WalletOnboardingView.swift").read_text()
        policy = (ONBOARD / "SpyderEntryPolicy.swift").read_text()
        self.assertIn("if case .localCreate = action { return self == .create }", policy)
        self.assertIn("guard entryIntent.permits(action)", onboarding)
        self.assertIn("acceptedTerms = SpiderGenesisPolicy.legalVersion", onboarding)
        self.assertIn("consentAction = nil; step = consentReturn", onboarding)
        self.assertIn("access.recoverableWalletIDs.isEmpty", onboarding)
        self.assertIn("try SpyderPersonalBinding.read() == nil", onboarding)
        self.assertIn("!SpyderIDRepository.hasVault()", onboarding)
        self.assertIn("!SpyderIDRepository.hasLegacyVault()", onboarding)

    def test_profile_not_published_and_existing_records_preserved(self):
        profile = (ONBOARD / "SpyderFirstProfileView.swift").read_text()
        for required in ("access.identitySessionEpoch == epoch", "access.identityBinding == binding",
                         "try? SpyderPersonalBinding.read()", "expected: baseline", "expected: oldPhoto",
                         "store.create(slug: \"personal\"", "existing.contains(where:",
                         "current, loaded, validName", "if finish, current { onComplete() }"):
            self.assertIn(required, profile)
        for forbidden in ("URLSession", "network.submit", "WalletVault", "registerIdentity", "savePhrase("):
            self.assertNotIn(forbidden, profile)
        self.assertIn("private var currentPreparedBinding", (ONBOARD / "WalletOnboardingView.swift").read_text())

    def test_cloudflare_gate_and_bundle_unchanged(self):
        p = plistlib.loads((ROOT / "Config/Console-Info.plist").read_bytes())
        self.assertEqual(p["SpyderReviewedBrowserAuthMethods"], [])
        self.assertFalse(p["SpyderReviewedNativeDeviceAuth"])
        self.assertIn("PRODUCT_BUNDLE_IDENTIFIER: com.spyder.wallet", (ROOT / "project.yml").read_text())
        self.assertNotIn("com.spyder.root", (ONBOARD / "SpyderEntryPolicy.swift").read_text())
