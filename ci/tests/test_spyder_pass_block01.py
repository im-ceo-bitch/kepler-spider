"""Pass Block 01 contracts. These do not establish iOS runtime/crash resolution."""
from pathlib import Path
import unittest
ROOT = Path(__file__).resolve().parents[2]
BASE = 'Console/Features/SpyderID/'
def read(p): return (ROOT/p).read_text()
class PassBlock01(unittest.TestCase):
    def test_existing_bound_pass_is_read_only_and_checks_owner(self):
        s = read(BASE+'SpyderPersonalSetup.swift').split('private func openBoundPass',1)[1].split('/// Compatibility only:',1)[0]
        for fragment in ['authenticate(context: context)', 'allowCreate: false', 'accounts.contains(binding.accountID)', 'certificate.identityID == binding.identityID', 'owner == binding.identityID', 'try Task.checkCancellation()', 'SpyderIDRepository.load(key: key)']:
            self.assertIn(fragment,s)
        for fragment in ['withWallet(', '.enroll(', '.initialize(', '.persist(', '.bindOwner(']: self.assertNotIn(fragment,s)
        self.assertLess(s.index('authenticate(context: context)'),s.index('SpyderIDRepository.key'))
        self.assertLess(s.index('owner == binding.identityID'),s.index('SpyderIDRepository.load'))
    def test_session_published_after_context_is_invalidated(self):
        s = read(BASE+'SpyderIDStore.swift').split('guard token == generation, !Task.isCancelled else { return }',1)[1]
        self.assertLess(s.index('auth.invalidate(); context = nil'),s.index('unlocked = true'))
        v = read(BASE+'SpyderIDVisualPreview.swift')
        self.assertIn('ZStack {\n            if store.unlocked {',v)
        self.assertNotIn('store.reload()',v)
        self.assertIn('.onDisappear {\n            unlockJob?.cancel(); unlockJob = nil\n            if !tabRoot || !store.unlocked { store.lock() }', v)
        reset = v.split('private func reset() {', 1)[1].split('}', 1)[0]
        self.assertLess(reset.index('unlockJob?.cancel()'), reset.index('store.lock()'))
        self.assertIn('if phase == .background { reset() }', v)
        self.assertIn('.onChange(of: wallet.unlocked) { _, open in if !open { reset() } }', v)
        self.assertIn('SIDPage {',v)
        self.assertIn('PassProviderCards(checking:',v)
        self.assertIn('locked\n',v)
    def test_local_intelligence_and_real_composer(self):
        view = read(BASE+'SpyderVaultChatView.swift')
        self.assertIn('import NativeComposerKit',view)
        self.assertIn('NativeComposerHost(focused: focused)',view)
        self.assertIn('c.accent = WalletTheme.accent',view)
        self.assertIn('c.privateInput = true',view)
        # Block 03 replaces the disabled microphone with a local-only callback.
        self.assertIn('c.builtInRecording = false',view)
        self.assertIn('await voice.start(locale: locale)',view)
        self.assertIn('privateInput: configuration.privateInput',read('Packages/NativeComposerKit/Sources/NativeComposerKit/Composer.swift'))
        self.assertIn('package: NativeComposerKit',read('project.yml'))
        self.assertNotIn('URLSession',read(BASE+'SpyderIDAssistant.swift'))
        self.assertNotIn('SIDAssistant.suggest',read(BASE+'SpyderIDVisualPreview.swift'))
    def test_backup_verification_not_misrepresented(self):
        v=read(BASE+'SpyderIDBackupView.swift')
        self.assertIn('try await store.authorizeSensitiveAccess()',v)
        self.assertLess(v.index('guard actual == expected'),v.index('try store.markPasskeysBackedUp'))
        self.assertIn('a recovery test has not been performed',v)
        self.assertIn('SIDVaultRoute.cloud',read(BASE+'SpyderPassDataView.swift'))
        self.assertIn('Spyder-ID-backup.spyderid',v)
