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
    def test_messenger_only_boundary(self):
        app = (ROOT / 'Console/ConsoleApp.swift').read_text()
        onboarding = (ROOT / 'Console/Features/Onboarding/WalletOnboardingView.swift').read_text()
        local = (ROOT / 'Console/Features/Onboarding/SpyderIdentityOnlyRootView.swift').read_text()
        startup = (ROOT / 'modules/spyder-communication/apple/SpyderMessengerStartup.swift').read_text()
        self.assertIn('WalletSessionPolicy.route(hasWallet: walletAccess.hasWallet,', app)
        self.assertIn('case .unlock: WalletUnlockView()', app)
        self.assertIn('SpyderIdentityOnlyRootView(externalInvite: $externalInvite)', app)
        self.assertIn('genesisPending == ticket.rootAccountID', app)
        self.assertIn('case .invalid:', app)
        self.assertIn('SpiderGenesisPolicy.destination(pending: genesisPending, deferred: genesisDeferred, authorizedAccount:', app)
        self.assertIn('case .localHome, .registeredHome:', app)
        self.assertIn('WalletOnboardingView(enrollment: $enrollment)', app)
        self.assertIn('SpiderGenesisView(ticket: ticket, enrollment: enrollment).id(ticket)', app)
        self.assertIn('@State private var enrollment: SpyderEnrollmentRequest?', app)
        lock = app.split('.onChange(of: walletAccess.unlocked)', 1)[1].split('.onChange(of: scenePhase)', 1)[0]
        background = app.split('.onChange(of: scenePhase)', 1)[1]
        self.assertLess(lock.index('if !unlocked'), lock.index('enrollment?.cancel(); enrollment = nil'))
        self.assertLess(background.index('if phase == .background'), background.index('enrollment?.cancel(); enrollment = nil'))
        self.assertIn('guard let invite = SpyderIdentityInvite.parse(url.absoluteString)', app)
        self.assertIn('SpyderMessengerStartup.activate', app)
        self.assertIn('step = .chooseName', onboarding)
        self.assertIn('request(.localCreate)', onboarding)
        self.assertIn('request(.recoveryWords)', onboarding)
        self.assertIn('recovery.reset(count: 24); step = .importWallet', onboarding)
        self.assertIn('recovery.count == 24', onboarding)
        self.assertNotIn('Создать новый кошелёк', onboarding)
        self.assertNotIn('WalletRootView()', local)
        self.assertNotIn('financialServiceReady', app)
        self.assertIn('ticket.rootAccountID', startup)
        self.assertNotIn('wallet.activeWalletID', startup)
        self.assertEqual(local.count('.tabItem'), 4)
        order = [local.index('.tag(WalletTab.'+tab+')') for tab in ('chats', 'contacts', 'vault', 'identity')]
        self.assertEqual(order, sorted(order))
        for path in ('Console/Features/Wallet', 'Console/WalletCore', 'Console/SpyderPay', 'Packages/WalletCore', 'Packages/SpyderPayKit'):
            self.assertFalse((ROOT/path).exists(), path)
