import shutil, subprocess, tempfile, unittest
from pathlib import Path
ROOT = Path(__file__).resolve().parents[2]
B = ROOT / 'Console/Features/Onboarding'
class GenesisTests(unittest.TestCase):
    def test_policy(self):
        swift = shutil.which('swiftc')
        if not swift: self.skipTest('Swift unavailable')
        with tempfile.TemporaryDirectory() as tmp:
            exe = Path(tmp) / 'genesis'
            subprocess.run([swift, '-swift-version', '5', str(B/'SpiderGenesisPolicy.swift'), str(ROOT/'ci/tests/spider_genesis_driver.swift'), '-o', str(exe)], check=True, timeout=60)
            self.assertIn('PASS: 16 Genesis policy scenarios', subprocess.check_output([str(exe)], text=True, timeout=10))
    def test_launch_and_confirmation_boundary(self):
        onboard = (B/'WalletOnboardingView.swift').read_text()
        app = (ROOT/'Console/ConsoleApp.swift').read_text()
        genesis = (B/'SpiderGenesisView.swift').read_text()
        self.assertIn('guard termsAccepted', onboard)
        self.assertIn('access.savePhrase(generated)', onboard)
        plan = (B/'SpyderEnrollmentRequest.swift').read_text()
        stage = onboard.split('private func finishLocalSetup()', 1)[1].split('private var completion:', 1)[0]
        self.assertLess(stage.index('try setupPlan.stageDraft('), stage.index('connectIdentity()'))
        setup_owner = 'defaults.object(forKey: WalletSessionPolicy.pendingSetupKey) as? String == account'
        staging = plan.split('func stageDraft(', 1)[1].split('static func pendingMatches(', 1)[0]
        self.assertLess(staging.index(setup_owner), staging.index('try preserveDraft('))
        finish = onboard.split('private func continueSetup()', 1)[1].split('private func connectIdentity()', 1)[0]
        commit = finish.index('enrollment = try setupPlan.commit(ticket: ticket')
        self.assertLess(finish.index('guard let binding = currentPreparedBinding'), commit)
        self.assertLess(finish.index('access.activeWalletID == binding.accountID'), commit)
        self.assertLess(commit, finish.index('access.finishSetup()'))
        writes = plan.split('func commit(', 1)[1].split('final class SpyderEnrollmentRequest', 1)[0]
        pending = writes.index('defaults.set(account, forKey: SpiderGenesisPolicy.pendingKey)')
        deferred = writes.index('forKey: SpiderGenesisPolicy.deferredKey)', pending)
        self.assertLess(writes.index('try preserveDraft('), pending)
        self.assertLess(writes.index(setup_owner), writes.index('try preserveDraft('))
        self.assertIn('case .register, .restore:', writes[pending:deferred])
        self.assertIn('connect = linked && defaults.string(forKey: SpiderGenesisPolicy.termsKey) == SpiderGenesisPolicy.legalVersion', writes[pending:deferred])
        self.assertRegex(writes[pending:deferred], r'case \.local, \.resume:\s+connect = false')
        self.assertIn('defaults.set(connect ? "" : account,', writes[pending:deferred])
        self.assertLess(deferred, writes.index('guard connect else { return nil }'))
        self.assertLess(writes.index('SpiderGenesisPolicy.legalVersion'), writes.index('return SpyderEnrollmentRequest('))
        self.assertIn('genesisPending == ticket.rootAccountID', app)
        self.assertIn('genesisPending.isEmpty && !SpiderGenesisPolicy.registrationPending() ? walletAccess.identityTicket : nil', app)
        pending_op = genesis.index('UserDefaults.standard.set(try JSONEncoder().encode(SpiderGenesisPolicy.Pending')
        self.assertLess(genesis.index('guard write, approved'), genesis.index('try await approval.evaluatePolicy(.deviceOwnerAuthentication'))
        self.assertLess(genesis.index('guard allowed else'), genesis.index('try PersonalIdentityStore.signNetworkSetup('))
        self.assertLess(genesis.index('try PersonalIdentityStore.signNetworkSetup('), pending_op)
        self.assertLess(pending_op, genesis.index('try await network.submit'))
        self.assertLess(genesis.index('try await SpyderMessengerStartup.activate'), genesis.index('completed = 6'))
        self.assertIn('own.id == session.identityID, own.username == verifiedName', genesis)
        self.assertIn('guard access.isCurrentIdentity(ticket, active: phase != .background)', genesis)
        self.assertIn('previous.waiting(stage:', genesis)
        self.assertIn('phase == .background', (ROOT/'Console/ConsoleApp.swift').read_text())
    def test_recovery_and_legal_routes(self):
        recovery = (B/'SpiderRecoveryPhraseView.swift').read_text()
        settings = (ROOT/'Console/Features/SpyderID/SpyderUnifiedIdentityView.swift').read_text()
        self.assertIn('WalletVault.revealForSigning(id: ticket.rootAccountID', recovery)
        self.assertIn('challenge.verifies(answers, words: words)', recovery)
        self.assertNotIn('UIPasteboard', recovery)
        self.assertIn('let ticket = revealedTicket, access.isCurrentIdentity(ticket, active: phase == .active)', recovery)
        self.assertIn('revealedTicket = nil', recovery)
        self.assertIn('words = []; challenge = nil', recovery)
        self.assertIn('SpiderRecoveryPhraseView()', settings)
        self.assertIn('SpiderLegalView(document: .terms)', settings)
        self.assertIn('SpiderLegalView(document: .privacy)', settings)
        self.assertNotIn('NavigationLink("Подключённые аккаунты")', settings)
