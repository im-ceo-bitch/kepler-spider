"""Block 03: executable binding policy + source integration contracts."""
from pathlib import Path
import shutil, subprocess, tempfile, unittest
ROOT = Path(__file__).resolve().parents[2]
BASE = 'Console/Features/SpyderID/'
def read(p): return (ROOT/p).read_text()
class PassAccountTests(unittest.TestCase):
    def test_publication_policy(self):
        swift = shutil.which('swiftc')
        if not swift: self.skipTest('Swift unavailable')
        with tempfile.TemporaryDirectory() as tmp:
            for version in ('5', '6'):
                binary = Path(tmp)/'test'
                subprocess.run([swift, '-swift-version', version, '-warnings-as-errors', str(ROOT/(BASE+'SpyderPersonalBinding.swift')), str(ROOT/'ci/tests/spyder_pass_account_driver.swift'), '-o', str(binary)], check=True, timeout=60)
                result = subprocess.check_output([str(binary)], text=True, timeout=10)
                self.assertIn('PASS: 4608 Pass account publication scenarios', result)
    def test_prepublication_gate_and_stable_owner(self):
        store=read(BASE+'SpyderIDStore.swift'); view=read(BASE+'SpyderIDVisualPreview.swift'); wallet=read('Console/Security/WalletVault.swift')
        self.assertLess(store.index('guard accept(result.1)'),store.index('key = result.0'))
        self.assertLess(store.index('guard accept(result.1)'),store.index('unlocked = true'))
        self.assertIn('wallet.canPublishPass(ticket, binding: binding, foreground:', view)
        self.assertIn('if store.unlocked && store.binding != binding { reset() }', view)
        policy=wallet.split('func passOpenTicket()',1)[1].split('func finishIdentityOnlySetup()',1)[0]
        self.assertIn('try SpyderPersonalBinding.read()',policy)
        self.assertNotIn('activeWalletID',policy)
    def test_backup_file_callback_checks(self):
        seed=read(BASE+'SpyderSeedBackupView.swift')
        self.assertLess(seed.index('exportSession == store.passSession'),seed.index('try store.markPasskeysBackedUp'))
        self.assertLess(seed.index('guard actual == expected'),seed.index('try store.markPasskeysBackedUp'))
        self.assertIn('importSession == store.passSession',seed)
        self.assertIn('A recovery test has not been performed',seed)
        self.assertIn('onChange(of: store.passSession)',seed)
        self.assertNotIn('wallet.activeWalletID',seed)
        portable=read(BASE+'SpyderPassTransferView.swift').split('private func prepare()',1)[1]
        self.assertIn('session == store.passSession',portable)
    def test_shortcuts_in_both_service_modes(self):
        local=read('Console/Features/Onboarding/SpyderIdentityOnlyRootView.swift')
        self.assertIn('guard access.sessionReady, access.unlocked, let request = passRouter.take()',local)
        self.assertIn('quickRequest: passRequest, store: passStore',local)
        self.assertIn('passRequest = request; selected = .vault',local)
        self.assertIn('passRequest = nil; passStore.lock()',local)
