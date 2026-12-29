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
        start = onboarding.split("private var universalWelcome:", 1)[1].split("private func canCreateNewID()", 1)[0]
        for forbidden in ("24 слов", ".disabled(!termsAccepted)", ".browser(", "request(.localCreate)", "access.savePhrase"):
            self.assertNotIn(forbidden, start)
        self.assertLess(start.index("guard canCreateNewID()"), start.index("step = .chooseName"))
        self.assertIn("beginRecovery()", start)
        recovery = onboarding.split("private func beginRecovery()", 1)[1].split("private var recoveryChoices:", 1)[0]
        self.assertLess(recovery.index("entryIntent = .existing"), recovery.index("step = .securityRecovery"))
        self.assertIn("setupPlan = .restore", recovery)
        self.assertIn('username = ""', recovery)
        view = (ONBOARD / "SpyderUniversalAuthView.swift").read_text()
        self.assertLess(view.index("class SpyderBrowserAuthModel"), view.index("#if SPYDER_MESSENGER_V2"))
        transport = (ROOT / "Console/Security/SpyderUniversalAuthTransport.swift").read_text()
        self.assertNotIn("SPYDER_MESSENGER_V2", transport)

    def test_explicit_consent_and_no_local_creation_on_existing_login(self):
        onboarding = (ONBOARD / "WalletOnboardingView.swift").read_text()
        policy = (ONBOARD / "SpyderEntryPolicy.swift").read_text()
        self.assertIn("if case .localCreate = action { return self == .create }", policy)
        self.assertIn("guard entryIntent.permits(action)", onboarding)
        request = onboarding.split("private func request(", 1)[1].split("private func perform(", 1)[0]
        self.assertIn("action == .localCreate || !termsAccepted", request)
        self.assertIn("consentAction = action; consentReturn = step; step = .consent", request)
        consent = onboarding.split("private var consentPage:", 1)[1].split("private func request(", 1)[0]
        self.assertIn("step == .consent, scenePhase == .active", consent)
        self.assertIn("entryIntent.permits(action), !access.hasWallet", consent)
        self.assertLess(consent.index("acceptedTerms = SpiderGenesisPolicy.legalVersion"), consent.index("perform(action)"))
        self.assertIn("consentAction = nil; step = consentReturn", consent)
        existing = onboarding.split("private var recoveryChoices:", 1)[1].split("private var legalLinks:", 1)[0]
        self.assertIn("request(.recoveryWords)", existing)
        self.assertIn("request(.storedKey)", existing)
        self.assertNotIn(".localCreate", existing)
        perform = onboarding.split("private func perform(", 1)[1].split("private var welcome:", 1)[0]
        self.assertIn("guard termsAccepted, !access.hasWallet, scenePhase == .active, entryIntent.permits(action)", perform)
        self.assertLess(perform.index("guard canCreateNewID()"), perform.index("create()"))
        self.assertIn("case .restore, .resume: return", perform)
        self.assertIn("access.recoverableWalletIDs.isEmpty", onboarding)
        self.assertIn("try SpyderPersonalBinding.read() == nil", onboarding)
        self.assertIn("!SpyderIDRepository.hasVault()", onboarding)
        self.assertIn("!SpyderIDRepository.hasLegacyVault()", onboarding)

    def test_profile_not_published_and_existing_records_preserved(self):
        profile = (ONBOARD / "SpyderFirstProfileView.swift").read_text()
        form = profile.split("struct SpyderFirstProfileView:", 1)[1].split("struct SpyderLocalProfileSummary:", 1)[0]
        self.assertEqual(form.count("TextField("), 1)
        self.assertIn("IdentityNetworkOperation.label(input)", form)
        self.assertLess(form.index("try? SpyderSetupPlan.creation("), form.index("onContinue(plan)"))
        self.assertIn(".disabled(label == nil)", form)
        self.assertIn("proceed(localOnly: true)", form)
        self.assertIn("if !voiceOver { focused = true }", form)
        onboarding = (ONBOARD / "WalletOnboardingView.swift").read_text()
        prepared = onboarding.split("private var currentPreparedBinding:", 1)[1].split("private func continueSetup()", 1)[0]
        for required in ("access.identitySessionEpoch == epoch", "access.identityBinding == binding",
                         "(try? SpyderPersonalBinding.read()) == binding", "access.finishingSetup, access.unlocked"):
            self.assertIn(required, prepared)
        plan = (ONBOARD / "SpyderEnrollmentRequest.swift").read_text()
        draft = plan.split("private func preserveDraft(", 1)[1].split("func commit(", 1)[0]
        matches = plan.split("static func pendingMatches(", 1)[1].split("private func preserveDraft(", 1)[0]
        self.assertIn("guard let pending = raw as? String else { return false }", matches)
        self.assertIn("pending.isEmpty || pending == account", matches)
        self.assertIn("guard Self.pendingMatches(account, defaults: defaults)", draft)
        self.assertIn("saved.domain.isEmpty || saved.domain == name", draft)
        self.assertIn("var draft = saved", draft)
        self.assertIn("draft.domain = name", draft)
        self.assertIn("saveGenesis(account: account, expected: saved", draft)
        for forbidden in ("URLSession", "network.submit", "WalletVault", "registerIdentity", "savePhrase(",
                          "store.create(", "SpyderIdentityAvatarStore.save", "draft.bio =", "draft.name ="):
            self.assertNotIn(forbidden, profile + plan)

    def test_cloudflare_gate_and_bundle_unchanged(self):
        p = plistlib.loads((ROOT / "Config/Console-Info.plist").read_bytes())
        self.assertEqual(p["SpyderReviewedBrowserAuthMethods"], [])
        self.assertFalse(p["SpyderReviewedNativeDeviceAuth"])
        self.assertIn("PRODUCT_BUNDLE_IDENTIFIER: com.spyder.wallet", (ROOT / "project.yml").read_text())
        self.assertNotIn("com.spyder.root", (ONBOARD / "SpyderEntryPolicy.swift").read_text())
