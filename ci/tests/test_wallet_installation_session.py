import shutil, subprocess, tempfile, unittest
from pathlib import Path
ROOT = Path(__file__).resolve().parents[2]
class WalletInstallationSessionTests(unittest.TestCase):
    def test_installation_policy(self):
        swift = shutil.which('swiftc')
        if not swift: self.skipTest('Swift unavailable')
        with tempfile.TemporaryDirectory() as tmp:
            binary = Path(tmp) / 'session'
            subprocess.run([swift, '-swift-version', '5', str(ROOT / 'Console/Security/WalletSessionPolicy.swift'), str(ROOT / 'ci/tests/wallet_installation_session_driver.swift'), '-o', str(binary)], check=True, timeout=60)
            self.assertIn('PASS: 9 installation-session scenarios', subprocess.check_output([str(binary)], text=True, timeout=10))
    def test_explicit_recovery_boundary(self):
        vault = (ROOT / 'Console/Security/WalletVault.swift').read_text()
        init = vault.split('final class WalletAccess', 1)[1].split('func refreshRecoveryOptions', 1)[0]
        self.assertIn('WalletSessionPolicy.authorizedIDs', init)
        self.assertIn('if hasWallet { persistAccounts() }', init)
        restore = vault.split('func restoreStoredAccount', 1)[1].split('private func activateAccount', 1)[0]
        self.assertLess(restore.index('WalletVault.revealForSigning'), restore.index('activateAccount(id'))
        self.assertIn('recoveryAttempt == attempt', restore)
        self.assertIn('guard sessionReady else { return }', vault)
        self.assertIn('!WalletVault.exists(id: WalletVault.legacyID)', vault)
        self.assertNotIn('SecItemDelete', vault)
    def test_app_and_qr_boundaries(self):
        app = (ROOT / 'Console/ConsoleApp.swift').read_text()
        onboarding = (ROOT / 'Console/Features/Onboarding/WalletOnboardingView.swift').read_text()
        qr = (ROOT / 'Console/Security/WalletQRTransfer.swift').read_text()
        views = (ROOT / 'Console/Features/Onboarding/WalletQRRecoveryViews.swift').read_text()
        self.assertIn('!walletAccess.hasWallet || walletAccess.finishingSetup', app)
        self.assertIn('walletAccess.sessionReady, walletAccess.unlocked', app)
        for label in ('Создать новый кошелёк', 'Восстановить из Keychain', 'Восстановить по QR-коду', 'Восстановить Spyder ID · 24 слова'):
            self.assertIn(label, onboarding)
        for text in ('AES.GCM.seal', 'AES.GCM.open', 'response.requestHash == request.digest', 'consumed = true'):
            self.assertIn(text, qr)
        self.assertIn('WalletVault.revealForSigning', views)
        self.assertIn('value == .background { reset() }', views)
        self.assertNotIn('URLSession', qr)
