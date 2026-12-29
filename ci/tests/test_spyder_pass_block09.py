from pathlib import Path
import unittest
ROOT = Path(__file__).resolve().parents[2]
B = 'Console/Features/SpyderID/'
def read(p): return (ROOT/p).read_text()
class NativeEntryTests(unittest.TestCase):
    def test_provider_gate_is_scoped_to_the_assistant(self):
        root=read(B+'SpyderIDVisualPreview.swift'); chat=read(B+'SpyderVaultChatView.swift'); settings=read(B+'SpyderPassChatGPTSettings.swift')
        self.assertIn('PassProviderCards(checking: store.passConnectionChecking',chat)
        self.assertIn('PassChatGPTSettingsView(connectionOnly: setupConnection)',chat)
        self.assertNotIn('PassProviderCards(',root)
        self.assertNotIn('store.refreshPassConnection()',root)
        self.assertIn('if store.authorizedVault',root)
        self.assertIn('SIDPage { vault }',root)
        self.assertIn('case .chat: SpyderVaultChatView()',root)
        for entry in ('pass.open', 'pass.add', 'pass.intelligence'):
            self.assertIn('accessibilityIdentifier("' + entry + '")', root)
        self.assertIn('if store.passVerifiedModel != nil {\n                NativeComposerHost',chat)
        self.assertIn('store.passVerifiedModel != nil, phase == .active',chat)
        self.assertIn('model=try await account.signIn()',settings)
        self.assertIn('if connectionOnly { dismiss() }',settings)
        self.assertNotIn('Claude',settings)
        self.assertNotIn('Connection is not available in this version yet.',settings)
        self.assertIn('pass.intelligence.connect',settings)
    def test_library_and_background(self):
        app=read('Console/ConsoleApp.swift'); root=read(B+'SpyderIDVisualPreview.swift'); wallet=read('Console/Security/WalletVault.swift')
        self.assertNotIn('if scenePhase != .active {\n                    Color("SpyderLaunchCanvas")',app)
        self.assertIn('private var obscured: Bool { recording }',root)
        self.assertIn('if phase == .background { reset() }',root)
        navigation=read('Console/Features/Onboarding/SpyderIdentityOnlyRootView.swift')
        self.assertIn('passRouter.take()',navigation)
        self.assertIn('passRequest = request; selected = .vault',navigation)
        self.assertIn('if value == .background { passStore.lock() }',navigation)
        self.assertIn('WalletAppLockPreference.launchEnabled()',wallet)
        self.assertIn('SpyderMessengerCandidateRegistry.lock()',app)
        self.assertIn('spyderChat.clearDecryptedCache()',app)
        self.assertIn('kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly, .userPresence',read('Shared/SpyderID/SpyderIDRepository.swift'))
        self.assertIn('try await SpyderIDRepository.authenticate()',read(B+'SpyderIDStore.swift'))
if __name__=='__main__': unittest.main()
