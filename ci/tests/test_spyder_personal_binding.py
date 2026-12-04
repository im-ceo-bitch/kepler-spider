from pathlib import Path
import shutil, subprocess, tempfile, unittest
ROOT = Path(__file__).resolve().parents[2]
class PersonalBindingTests(unittest.TestCase):
    def test_root_binding_policy(self):
        compiler = shutil.which('swiftc')
        if not compiler: self.skipTest('Swift compiler unavailable')
        with tempfile.TemporaryDirectory() as tmp:
            binary = Path(tmp) / 'binding'
            subprocess.run([compiler, '-swift-version', '5', str(ROOT/'Console/Features/SpyderID/SpyderPersonalBinding.swift'), str(ROOT/'ci/tests/spyder_personal_binding_driver.swift'), '-o', str(binary)], check=True, timeout=60)
            result = subprocess.run([str(binary)], capture_output=True, text=True, timeout=15)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertIn('PASS Spyder personal binding', result.stdout)
    def test_single_setup_and_root_backup(self):
        read = lambda path: (ROOT/path).read_text()
        base = 'Console/Features/SpyderID/'
        setup = read(base+'SpyderPersonalSetup.swift')
        onboard = read('Console/Features/Onboarding/WalletOnboardingView.swift')
        store = read(base+'SpyderIDStore.swift')
        vault = read(base+'SpyderIDVisualPreview.swift')
        repo = read('Shared/SpyderID/SpyderIDRepository.swift')
        self.assertIn('if identityEligible { connectIdentity() }', onboard)
        self.assertNotIn('Подключить Spyder ID', onboard)
        self.assertNotIn('Создать локальный сейф', vault)
        self.assertIn('bindOwner(binding.identityID, key: key)', setup)
        self.assertIn('owner != nil, !SpyderIDRepository.hasVault()', setup)
        self.assertIn('guard existing == identity', repo)
        self.assertIn('SpyderSeedRecovery.withWallet(binding.accountID)', store)
        self.assertNotIn('wallet.activeWalletID', read(base+'SpyderSeedBackupView.swift'))
