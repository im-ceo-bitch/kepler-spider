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
            result = subprocess.check_output([str(binary)], text=True, timeout=10)
            self.assertIn('PASS: 9 installation-session scenarios', result)
            self.assertIn('PASS: 17 pending-setup and launch-route scenarios', result)
            self.assertIn('PASS: 42 optional financial-service scenarios', result)
            self.assertIn('PASS: 8 stable identity-session scenarios', result)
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
        self.assertIn('enabled: appLockEnabled || finishingSetup', init)
        activate = vault.split('private func activateAccount', 1)[1].split('func setAppLockEnabled', 1)[0]
        self.assertLess(activate.index('pendingSetupKey'), activate.index('persistAuthorizedAccounts()'))
        finish = vault.split('func finishSetup()', 1)[1].split('func suspendForBackground', 1)[0]
        self.assertIn('guard hasWallet, unlocked else { return }', finish)
        self.assertLess(finish.index('persistAccounts()'), finish.index('removeObject'))
    def test_app_and_qr_boundaries(self):
        app = (ROOT / 'Console/ConsoleApp.swift').read_text()
        onboarding = (ROOT / 'Console/Features/Onboarding/WalletOnboardingView.swift').read_text()
        qr = (ROOT / 'Console/Security/WalletQRTransfer.swift').read_text()
        views = (ROOT / 'Console/Features/Onboarding/WalletQRRecoveryViews.swift').read_text()
        self.assertIn('WalletSessionPolicy.route(hasWallet: walletAccess.hasWallet,', app)
        self.assertIn('case .unlock: WalletUnlockView()', app)
        self.assertIn('walletAccess.financialServiceReady, walletAccess.unlocked', app)
        for label in ('Создать Spyder ID', 'Создать новый кошелёк', 'Восстановить из Keychain', 'Восстановить по QR-коду', 'Восстановить Spyder ID · 24 слова'):
            self.assertIn(label, onboarding)
        for text in ('AES.GCM.seal', 'AES.GCM.open', 'response.requestHash == request.digest', 'consumed = true'):
            self.assertIn(text, qr)
        self.assertIn('WalletVault.revealForSigning', views)
        self.assertIn('value == .background { reset() }', views)
        self.assertNotIn('URLSession', qr)
        self.assertIn('access.finishingSetup, access.unlocked, step == .start', onboarding)
        self.assertIn('Регистрация в сети не подтверждена', onboarding)
        self.assertIn('SpyderMessengerStartup.activate', app)

    def test_optional_services_and_stable_identity(self):
        app = (ROOT / 'Console/ConsoleApp.swift').read_text()
        vault = (ROOT / 'Console/Security/WalletVault.swift').read_text()
        onboarding = (ROOT / 'Console/Features/Onboarding/WalletOnboardingView.swift').read_text()
        local = (ROOT / 'Console/Features/Onboarding/SpyderIdentityOnlyRootView.swift').read_text()
        startup = (ROOT / 'modules/spyder-communication/apple/SpyderMessengerStartup.swift').read_text()
        self.assertIn('else { SpyderIdentityOnlyRootView() }', app)
        self.assertIn('if !isAddingAccount, identityConnected, access.financialServiceEnabled', onboarding)
        self.assertIn('access.finishIdentityOnlySetup()', onboarding)
        self.assertIn('SpyderIDVisualPreview(tabRoot: true, quickRequest: passRequest, store: passStore)', local)
        self.assertIn('SpyderUnifiedIdentityView()', local)
        self.assertNotIn('WalletRootView()', local)
        self.assertNotIn('ChatsHomeView(', local)
        self.assertNotIn('URLSession', local)
        self.assertIn('context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "Activate Spyder Wallet")', vault)
        self.assertIn('epoch == identitySessionEpoch', vault)
        self.assertIn('identitySessionEpoch = UUID(); cancelFinancialActivation()', vault)
        self.assertIn('ticket.rootAccountID', startup)
        self.assertNotIn('wallet.activeWalletID', startup)
        switch = app.split('.onChange(of: walletAccess.activeWalletID)', 1)[1].split('.onChange(of: walletAccess.financialServiceReady)', 1)[0]
        self.assertNotIn('SpyderMessengerCandidateRegistry.lock()', switch)
        for label in ('market', 'transfers', 'spd'):
            task = app.split('.task(id: "'+label+'-',1)[1].split('\n            }',1)[0]
            self.assertIn('financialServiceReady', task)
        order = [local.index('.tag(WalletTab.'+tab+')') for tab in ('wallet', 'chats', 'vault', 'identity')]
        self.assertEqual(order, sorted(order))
