"""Spyder Platform block 07: runtime session boundary and storage compatibility.

Swift driver executes production value types when swiftc is available. The
remaining checks validate source wiring and pinned legacy storage/engine files.
They are not an end-to-end delivery, vault or device test.
"""
import hashlib, json, shutil, subprocess, tempfile, unittest
from pathlib import Path
ROOT = Path(__file__).resolve().parents[2]
D = ROOT / "docs/universal-identity"
def read(path): return (ROOT / path).read_text()

class PreservationBlock07(unittest.TestCase):
    def test_runtime_policy(self):
        swift = shutil.which("swiftc")
        if not swift: self.skipTest("Swift unavailable")
        with tempfile.TemporaryDirectory() as tmp:
            for version in ("5", "6"):
                exe = Path(tmp) / "preservation"
                subprocess.run([swift, "-swift-version", version, "-warnings-as-errors",
                                str(ROOT / "Console/Security/WalletSessionPolicy.swift"),
                                str(ROOT / "Console/ChatLive/SpyderMessengerSessionPolicy.swift"),
                                str(ROOT / "Console/Features/SpyderID/SpyderPersonalBinding.swift"),
                                str(ROOT / "ci/tests/spyder_preservation_block07_driver.swift"),
                                "-o", str(exe)], check=True, timeout=60,
                               cwd=ROOT)
                self.assertIn("PASS runtime ownership", subprocess.check_output([str(exe)], text=True, timeout=10))

    def test_start_attempt_and_synchronous_teardown(self):
        app = read("Console/ConsoleApp.swift")
        store = read("Console/ChatLive/SpyderChatService.swift")
        for x in ("desiredCandidateTicket", ".onChange(of: authorizedCandidateTicket)",
                  "spyderChat.synchronizeCandidateSession(nil)", "beginCandidateStartup(ticket: ticket, authorized:",
                  "wallet?.isCurrentIdentity(ticket, active: true)", "spyderChat.ownsCandidateStartup(ticket, attempt: attempt)",
                  "active: current", "resumeCandidateStartup(ticket: ticket, attempt: attempt)",
                  "finishCandidateStartup(ticket: ticket, attempt: attempt"):
            self.assertIn(x, app)
        self.assertNotIn("if let provider = SpyderMessengerCandidateRegistry.provider", app)
        sync = store.split("func synchronizeCandidateSession(",1)[1].split("func ownsCandidateStartup",1)[0]
        for x in ("candidateLease.synchronize(ticket)", "candidateAuthorization = nil",
                  "SpyderMessengerCandidateRegistry.lock()", "clearDecryptedCache()"):
            self.assertIn(x, sync)
        finish = store.split("func finishCandidateStartup(",1)[1].split("private var decryptionAllowed",1)[0]
        self.assertLess(finish.index("guard ownsCandidateStartup"), finish.index("SpyderMessengerCandidateRegistry.lock()"))
        refresh = store.split("private func refreshCandidate()",1)[1]
        self.assertLess(refresh.index("profile.id == expectedOwner"), refresh.index("activePersonaID = profile.id"))
        self.assertIn("SpyderMessengerCandidateRegistry.provider === backend", refresh)

    def test_view_uses_exact_session_and_old_callbacks_cannot_adopt(self):
        root = read("Console/Features/Chats/SpyderCandidateChatsRoot.swift")
        detail = read("Console/Features/Chats/ChatDetailView.swift")
        media = read("Console/Features/Chats/SpyderChatMediaView.swift")
        store = read("Console/ChatLive/SpyderChatService.swift")
        self.assertIn("chat.isCandidateReady(for: access.identityTicket)", root)
        self.assertIn("runtimeEpoch: chat.candidateMessageEpoch", root)
        self.assertIn(".id(chat.candidateMessageEpoch)", root)
        self.assertIn("runtimeEpoch == chat.candidateMessageEpoch", detail)
        self.assertNotIn("let epoch = chat.candidateMessageEpoch", detail)
        self.assertIn("currentRuntime, draftRestored, !sending, let epoch = runtimeEpoch", detail)
        self.assertIn("visibleIDs: ids.union(events), requiredEpoch: epoch", detail)
        self.assertIn("clientID: media.clientID, requiredEpoch: runtimeEpoch", media)
        self.assertIn("downloadNativeAttachment(message: message, peer: peer, requiredEpoch: runtimeEpoch)", media)
        for fn in ("func markRead(", "func updateTyping(", "func sendAttachment(", "func downloadNativeAttachment("):
            body = store.split(fn,1)[1].split("\n    func ",1)[0]
            self.assertRegex(body, r"requiredEpoch == (epoch|cacheEpoch)")
        self.assertIn("if !usesCandidateEvents { decryptionAllowed = true }", store)

    def test_pass_requires_local_auth_and_live_wallet_epoch(self):
        store = read("Console/Features/SpyderID/SpyderIDStore.swift")
        view = read("Console/Features/SpyderID/SpyderIDVisualPreview.swift")
        root = read("Console/Features/Onboarding/SpyderIdentityOnlyRootView.swift")
        for x in ("walletEpochLease.matches(walletEpochReader?())", "walletEpochLease.begin(epoch)",
                  "SpyderPersonalSetup.shared.openForPass(accounts: accounts, context: auth)",
                  "walletEpochLease.adopt(initial: epoch, accepted: acceptedEpoch)",
                  "walletEpochLease.clear(); walletEpochReader = nil",
                  "guard let key, authorizedVault", "self.authorizedVault, self.generation"):
            self.assertIn(x, store)
        self.assertLess(store.index("guard accept(result.1)"), store.index("walletEpochLease.adopt(initial:"))
        self.assertLess(store.index("walletEpochLease.adopt(initial:"), store.index("key = result.0"))
        self.assertIn("if store.authorizedVault", view)
        self.assertLess(view.index("guard wallet.canPublishPass"), view.index("wallet.refreshIdentityBinding()"))
        self.assertIn("passStore.invalidateWalletSession(epoch: epoch)", root)
        self.assertIn("if !passStore.matchesWalletEpoch(epoch) { passRequest = nil }", root)
        self.assertIn("guard phase == .active else { return }", root)
        self.assertIn("if value == .active { openChat(); openPassShortcut(); routeExternalInvite() }", root)

    def test_preserved_engine_and_vault_storage(self):
        baseline = json.loads((D / "block07-preserved-sha256.json").read_text())
        self.assertGreater(len(baseline), 50)
        for name, expected in baseline.items():
            self.assertEqual(hashlib.sha256((ROOT / name).read_bytes()).hexdigest(), expected, name)
        startup = read("modules/spyder-communication/apple/SpyderMessengerStartup.swift")
        self.assertIn("database.path + \"-wal\"", startup)
        self.assertIn("requireExisting: databaseExists", startup)
        self.assertIn("allowCreate: !databaseExists", startup)
        self.assertNotIn("removeItem", startup)

    def test_no_new_network_or_financial_claims(self):
        app = read("Console/Features/Onboarding/SpyderIdentityOnlyRootView.swift")
        for title in ('"Чаты"', '"Контакты"', '"Spider Pass"', '"Spider ID"'):
            self.assertIn(title, app)
        for title in ('WalletTab.calls', 'WalletTab.wallet', 'WalletTab.pay', 'groupChat'):
            self.assertNotIn(title, app)
        import plistlib
        plist = plistlib.loads((ROOT/"Config/Console-Info.plist").read_bytes())
        for key in ("SpyderReviewedNativeDeviceAuth", "SpyderReviewedNativeSignature"):
            self.assertIs(plist[key], False)

if __name__ == "__main__": unittest.main()
