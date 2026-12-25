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
        personalization = onboard.split('private var personalization:', 1)[1].split('private func connectIdentity()', 1)[0]
        self.assertLess(personalization.index('UserDefaults.standard.set(binding.accountID, forKey: SpiderGenesisPolicy.pendingKey)'), personalization.index('access.finishSetup(); onComplete?()'))
        self.assertLess(personalization.index('UserDefaults.standard.set(binding.accountID, forKey: SpiderGenesisPolicy.deferredKey)'), personalization.index('access.finishSetup(); onComplete?()'))
        self.assertIn('genesisPending == ticket.rootAccountID', app)
        self.assertIn('genesisPending.isEmpty && !SpiderGenesisPolicy.registrationPending() ? walletAccess.identityTicket : nil', app)
        self.assertLess(genesis.index('UserDefaults.standard.set(try JSONEncoder().encode(SpiderGenesisPolicy.Pending'), genesis.index('try await network.submit'))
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
