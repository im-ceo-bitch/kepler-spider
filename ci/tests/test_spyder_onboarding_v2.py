"""Block 01 executable Foundation tests and integration guards. Not iOS UI tests."""
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]

class OnboardingV2Tests(unittest.TestCase):
    def test_recovery_and_lock_policy(self):
        swift = shutil.which('swiftc')
        if not swift:
            self.skipTest('Swift compiler unavailable')
        sources = ['Console/Features/Onboarding/RecoveryInputModel.swift',
                   'Console/Security/WalletAppLockPreference.swift',
                   'ci/tests/spyder_onboarding_v2_driver.swift']
        with tempfile.TemporaryDirectory() as tmp:
            binary = Path(tmp) / 'onboarding'
            subprocess.run([swift, '-swift-version', '5', *[str(ROOT / p) for p in sources], '-o', str(binary)], check=True, timeout=60)
            result = subprocess.run([str(binary)], capture_output=True, text=True, timeout=15)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertIn('PASS onboarding 2.0', result.stdout)

    def test_production_integration_keeps_auth_boundaries(self):
        vault = (ROOT / 'Console/Security/WalletVault.swift').read_text()
        onboarding = (ROOT / 'Console/Features/Onboarding/WalletOnboardingView.swift').read_text()
        home = (ROOT / 'Console/Features/Wallet/WalletHomeView.swift').read_text()
        app = (ROOT / 'Console/ConsoleApp.swift').read_text()
        self.assertIn('kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly, .userPresence', vault)
        self.assertIn('BIP39.validate(normalized)', vault)
        self.assertIn('context.evaluatePolicy(.deviceOwnerAuthentication', vault)
        self.assertIn('guard self.unlockGate.finish(attempt)', vault)
        self.assertIn('recovery.paste(text)', onboarding)
        self.assertIn('WalletVault.canonicalPhrase(phrase)', onboarding)
        self.assertIn('guard testPhraseOnly, let phrase = recovery.completePhrase, isValidImport', onboarding)
        self.assertIn('guard !cloudBusy, testPhraseOnly else', onboarding)
        self.assertIn('guard cloudAttempt == attempt', onboarding)
        self.assertIn('SecureField("", text: Binding', onboarding)
        self.assertEqual(onboarding.count('UIPasteboard.general.string'), 1)
        self.assertNotIn('UserDefaults.standard.set', onboarding)
        self.assertIn('walletAccess.suspendForBackground()', app)
        self.assertIn('walletAccess.resumeAfterBackground()', app)
        addresses_task = home.split('.task(id: chains.addresses)', 1)[1].split('.alert(', 1)[0]
        self.assertNotIn('chains.activate()', addresses_task)
        self.assertIn('Button { chains.activate() }', home)

    def test_navigation_and_demo_have_matching_order(self):
        root = (ROOT / 'Console/WalletRootView.swift').read_text()
        demo = (ROOT / 'Console/Features/Onboarding/SpyderReviewDemoView.swift').read_text()
        order = [root.index('.tag(WalletTab.'+tab+')') for tab in ('wallet', 'chats', 'vault', 'identity')]
        self.assertEqual(order, sorted(order))
        self.assertIn('SpyderIDVisualPreview(tabRoot: true, quickRequest: passRequest, onRootAvailability:', root)
        self.assertIn('demoPage { chat }', demo)
        self.assertIn('demoPage { vault }', demo)
        self.assertIn('demoPage { identity }', demo)
        self.assertNotIn('WalletVault', demo)

if __name__ == '__main__': unittest.main()
