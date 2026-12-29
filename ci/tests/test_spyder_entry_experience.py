"""Portable checks of the actual Swift enrollment policies, without Apple SDKs or network calls."""
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[2]
CONSOLE = ROOT / "Console"
ONBOARD = CONSOLE / "Features/Onboarding"
CORE = ROOT / "Packages/SpyderCore/Sources/SpyderCore/IdentityNetworkOperation.swift"


class EntryExperienceTests(unittest.TestCase):
    @unittest.skipUnless(shutil.which("swiftc"), "Swift compiler unavailable")
    def test_production_enrollment_policies(self):
        sources = [
            CONSOLE / "Security/WalletSessionPolicy.swift",
            ONBOARD / "SpiderGenesisPolicy.swift",
            CONSOLE / "Features/SpyderID/SpyderIdentityProfilePolicy.swift",
            ONBOARD / "SpyderEnrollmentRequest.swift",
            ROOT / "ci/tests/spyder_entry_experience_driver.swift",
        ]
        for version in ("5", "6"):
            with self.subTest(swift=version), tempfile.TemporaryDirectory() as folder:
                temp = Path(folder)
                flags = ["swiftc", "-swift-version", version, "-warnings-as-errors", "-parse-as-library"]
                # Only the production name validator's module is needed, not the Apple app target.
                core = temp / "SpyderCore.o"
                subprocess.run([*flags, "-module-name", "SpyderCore", "-emit-module",
                                "-emit-module-path", temp / "SpyderCore.swiftmodule",
                                "-emit-object", CORE, "-o", core],
                               cwd=temp, check=True, timeout=60)
                driver = temp / "entry"
                subprocess.run([*flags, "-I", temp, *sources, core, "-o", driver],
                               cwd=temp, check=True, timeout=90)
                result = subprocess.check_output([driver], cwd=temp, text=True, timeout=15)
                self.assertIn("PASS entry plans, draft preservation, one-shot handoff and recovery ownership", result)

    def test_alternatives_are_read_only_and_checked(self):
        source = (ONBOARD / "SpiderGenesisView.swift").read_text()
        choices = source.split("private func alternatives(", 1)[1].split("private func nameConflict(", 1)[0]
        for guard in ("isCurrent", "generation == request.run", "label == request.name",
                      'result.stage == "device_active"', "result.active_name == nil",
                      "availableNames.count < 2", "profile.domain = name"):
            self.assertIn(guard, choices)
        self.assertLess(choices.index("result.name_available == true"), choices.index("availableNames.append(name)"))
        for write in ("run(write:", "network.submit", "signNetworkSetup", "saveProfile("):
            self.assertNotIn(write, choices)
        self.assertLess(source.index("guard prepared.name_available == true"), source.index("try PersonalIdentityStore.signNetworkSetup("))
        self.assertIn("approvalStep.permits(next, after: previousSubmission)", source)
        self.assertLess(source.index("previousSubmission = next"), source.index("try await network.submit"))

    def test_recovery_is_an_optional_post_conversation_action(self):
        source = (CONSOLE / "Features/Chats/SpyderCandidateChatsRoot.swift").read_text()
        owner = source.split("private func recoveryOwner(", 1)[1].split("private var inbox:", 1)[0]
        for guard in ("!contactsOnly", "phase == .active", "query.isEmpty", "ready",
                      "!SpiderGenesisPolicy.registrationPending()", "message.verified",
                      "message.queued != true", "message.recipient_id == ticket.identityID",
                      "message.sender_id == ticket.identityID", "message.delivered_at != nil", "message.read_at != nil"):
            self.assertIn(guard, owner)
        reminder = source.split("private struct SpyderChatRecoveryReminder:", 1)[1].split("private struct SpyderCandidateDirectoryView:", 1)[0]
        self.assertIn("!confirmed, !dismissed", reminder)
        self.assertIn("recoveryKey(account: ticket.rootAccountID)", reminder)
        self.assertIn("Button(action: open)", reminder)
        self.assertIn("dismissed = true", reminder)
        for forbidden in ("WalletVault", "UIPasteboard", "revealForSigning", ".onAppear"):
            self.assertNotIn(forbidden, reminder)
