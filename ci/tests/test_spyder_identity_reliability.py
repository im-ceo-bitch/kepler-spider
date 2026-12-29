"""Static wiring checks, plus executable production policies when Swift is installed."""
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
ONBOARD = ROOT / "Console/Features/Onboarding"
ID = ROOT / "Console/Features/SpyderID"


class IdentityReliability(unittest.TestCase):
    def test_both_pending_readers_validate_before_removal_or_submit(self):
        for path in (ONBOARD / "SpiderGenesisView.swift", ID / "SpyderNetworkIdentityPanel.swift"):
            with self.subTest(view=path.name):
                source = path.read_text()
                read = source.index("SpiderGenesisPolicy.Pending.read(")
                proof = source.index("confirmedRevocation:", read)
                remove = source.index("removeObject(forKey: key)", proof)
                recheck = source.index("UserDefaults.standard.object(forKey: key) == nil", remove)
                persist = source.index("encode(SpiderGenesisPolicy.Pending(", recheck)
                self.assertLess(persist, source.index("try await network.submit"))
                self.assertIn("$0.key == target && $0.revoked_at != nil", source[proof:remove])

    def test_no_recovery_commit_after_rejected_input_or_during_capture(self):
        entry = (ONBOARD / "WalletOnboardingView.swift").read_text()
        self.assertIn("recovery.candidate(hasInputIssue: importIssue != nil, requiredCount: 24)", entry)
        restore = entry.split("private var importFlow:", 1)[1].split("private func pastePhrase", 1)[0]
        guard = restore.index("let phrase = importPhrase, isValidImport")
        submit_guard = restore[:guard].rsplit("guard ", 1)[1]
        for condition in ("step == .importWallet", "termsAccepted", "scenePhase == .active",
                          "!UIScreen.main.isCaptured", "!checkingRecovery"):
            self.assertIn(condition, submit_guard)
        preflight = restore.index("canImportRoot(phrase)", guard)
        self.assertLess(preflight, restore.index("access.savePhrase(phrase)"))
        check = restore.split("private func checkRecovery(", 1)[1]
        verified = check.index("try await SpyderRecoveryPreflight.verify(")
        self.assertLess(verified, check.index("try SpyderPersonalBinding.read() == binding"))
        self.assertLess(verified, check.index("access.restoreStoredAccount(id)"))
        self.assertLess(check.index("!UIScreen.main.isCaptured, !capturing", verified), check.index("access.savePhrase(phrase)"))
        self.assertLess(check.index("try PersonalIdentity.identityID(phrase) == importedID", verified), check.index("access.savePhrase(phrase)"))
        self.assertIn("binding.accountID != id", entry)
        self.assertIn("try PersonalIdentity.identityID(phrase) == binding.identityID", restore)
        reveal = (ONBOARD / "SpiderRecoveryPhraseView.swift").read_text()
        self.assertIn("if UIScreen.main.isCaptured { clear() }", reveal)
        self.assertIn("!UIScreen.main.isCaptured", reveal.split("private func reveal()", 1)[1].split("Task.detached", 1)[0])
        self.assertIn("!UIScreen.main.isCaptured", reveal.split("Task.detached", 1)[1].split("words = result", 1)[0])

    def test_history_requires_explicit_review_and_opt_in(self):
        source = (ID / "SpyderVaultChatView.swift").read_text()
        self.assertIn("reviewContext = []; includeHistory = false", source)
        self.assertIn("Text(verbatim: reviewContext[index])", source)
        self.assertIn("let context = includeHistory ? reviewContext : []", source)
        self.assertIn("reviewed: true, reviewedContext: context", source)
        transmission = source.split("private func sendCloud(", 1)[1].split("client.startAsk", 1)[0]
        self.assertIn("PassCloudPrivacy.approvedContext(reviewedContext, reviewed: reviewed,", transmission)
        self.assertIn("capture: candidate != nil, secrets: secrets", transmission)
        self.assertNotIn("turns.suffix", transmission)
        self.assertIn("context.allSatisfy", transmission)
        self.assertIn("store.authorizedVault", transmission)

    def test_photo_processing_actor_and_revalidation(self):
        store = (ID / "SpyderIdentityAvatarStore.swift").read_text()
        self.assertIn("private actor PhotoProcessor", store)
        self.assertIn("try await processor.encode(original)", store)
        for path in (ONBOARD / "SpyderFirstProfileView.swift", ONBOARD / "SpiderGenesisView.swift"):
            source = path.read_text()
            for forbidden in ("PhotosPicker", "loadTransferable(", "SpyderIdentityAvatarStore.preparePhoto(",
                              "SpyderIdentityAvatarStore.save("):
                self.assertNotIn(forbidden, source, path.name)
        # The optional profile editor now owns all avatar writes. Revalidate at
        # both suspension points, then check the baseline before the save.
        editor = (ID / "SpyderUnifiedIdentityView.swift").read_text()
        select = editor.index("try await item.loadTransferable(")
        process = editor.index("try await SpyderIdentityAvatarStore.preparePhoto(", select)
        stage = editor.index("stagedPhoto = prepared", process)
        for boundary in (editor[select:process], editor[process:stage]):
            for check in ("generation == token", "current", "!Task.isCancelled"):
                self.assertIn(check, boundary)
        save = editor.split("private func savePhoto(", 1)[1]
        self.assertLess(save.index("guard current"), save.index("SpyderIdentityAvatarStore.save("))
        self.assertIn("expected: storedPhoto, replacement: replacement", save)

    @unittest.skipUnless(shutil.which("swiftc"), "Swift compiler unavailable")
    def test_runtime_policies(self):
        files = [ONBOARD / "SpiderGenesisPolicy.swift", ONBOARD / "RecoveryInputModel.swift",
                 ID / "SpyderIdentityProfilePolicy.swift", ROOT / "ci/tests/identity_reliability_driver.swift"]
        with tempfile.TemporaryDirectory() as tmp:
            binary = Path(tmp) / "identity-reliability"
            for version in ("5", "6"):
                subprocess.run(["swiftc", "-swift-version", version, "-warnings-as-errors", *files, "-o", binary],
                               check=True, timeout=90)
                result = subprocess.check_output([binary], text=True, timeout=15)
                self.assertIn("PASS pending operation and recovery input policies", result)
