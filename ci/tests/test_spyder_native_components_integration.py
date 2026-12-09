"""Integration contracts; iOS rendering and gesture arbitration require device QA."""
from pathlib import Path
import unittest
ROOT = Path(__file__).resolve().parents[2]
def read(path): return (ROOT / path).read_text()
class NativeComponentsIntegration(unittest.TestCase):
    def test_packages_in_both_profiles(self):
        for filename in ('project.yml','project.pass-extensions.yml'):
            spec = read(filename)
            packages = ('NativeComposerKit','NavigationOverlayKit','NativeSplashKit')
            for package in packages:
                self.assertIn(f'{package}:\n    path: Packages/{package}', spec)
                self.assertIn(f'- package: {package}\n        product: {package}', spec)
            self.assertIn('PRODUCT_BUNDLE_IDENTIFIER: com.spyder.wallet', spec)
    def test_single_overlay_with_root_gate(self):
        root = read('Console/WalletRootView.swift')
        self.assertEqual(root.count('NavigationOverlay(isPresented:'), 1)
        for token in ('config.edgeSwipeEnabled = menuAvailable','walletPath.isEmpty','networkPath.isEmpty && chatsRootAvailable','case .vault: return passRootAvailable','case .identity: return identityRootAvailable','guard scenePhase == .active, presented == nil, !showingLinkInvite','fiat.page == .home','tabs.environment','if !available { menuPresented = false }'):
            self.assertIn(token, root)
        self.assertEqual(root.count('.tabItem { Label('),4)
        self.assertIn('else { Color.clear }', root)
        self.assertIn('path.isEmpty && editor == nil && !quickSheet && !store.busy',read('Console/Features/SpyderID/SpyderIDVisualPreview.swift'))
        self.assertIn('onRootAvailability?(!archived)',read('Console/Features/Chats/ChatsHomeView.swift'))
        self.assertIn('onRootAvailability?(false)',read('Console/Features/Settings/WalletSettingsView.swift'))
    def test_actual_logo_and_large_titles(self):
        brand = read('Console/Design/SpyderRootBrand.swift')
        self.assertIn('Image("SpyderLaunchLogo")', brand)
        self.assertIn('WalletTheme.accent',brand)
        self.assertIn('minWidth: 44, minHeight: 44',brand)
        header = brand.split('struct SpyderRootHeader: View {',1)[1].split('struct SpyderSpiderLogo:',1)[0]
        self.assertIn('HStack(alignment: .center, spacing: 6)',header)
        # Preserve current source design: brand mark precedes the title.
        self.assertLess(header.index('SpyderRootMark('),header.index('Text(verbatim: title)'))
        self.assertIn('.font(.largeTitle.bold())',header)
        self.assertIn('.lineLimit(1)',header)
        self.assertNotIn('VStack',header)
        for path, title in [('Console/WalletRootView.swift','Wallet'),('Console/Features/Chats/ChatsHomeView.swift','Chats'),('Console/Features/SpyderID/SpyderIDVisualPreview.swift','Spider Pass'),('Console/Features/Settings/WalletSettingsView.swift','Spider ID')]:
            source=read(path); self.assertIn(f'SpyderRootHeader(title: "{title}"',source)
            self.assertIn('navigationBarTitleDisplayMode(.inline)',source)
            self.assertNotIn('SpyderRootMark()',source)
        self.assertIn('SpyderRootHeader(title: "Spider Pass")',read('Console/Features/SpyderID/SpyderIDVisualPreview.swift'))
        self.assertIn('SpyderRootHeader(title: "Spider Pass")',read('Console/Features/SpyderID/SpyderVaultChatView.swift'))
    def test_private_input_uses_library_and_secure_fields_remain(self):
        field = read('Packages/NativeComposerKit/Sources/NativeComposerKit/PrivateField.swift')
        text = read('Packages/NativeComposerKit/Sources/NativeComposerKit/NativeText.swift')
        self.assertIn('NativeText(text:',field); self.assertIn('privateInput: true',field)
        self.assertIn('v.autocorrectionType = .no',text); self.assertIn('v.inlinePredictionType = .no',text)
        view = read('Console/Features/SpyderID/SpyderIDVisualPreview.swift')
        self.assertIn('NativePrivateField(sidText("Название", "Title")',view)
        self.assertIn('SecureField(sidText("Пароль", "Password")',view)
        self.assertIn('SecureField(sidText("Секретный текст", "Secret text")',view)
        self.assertIn('keyboardType: .URL',view)
        for path in ('Console/Features/SpyderID/SpyderPassTransferView.swift','Console/Features/SpyderID/SpyderPassStorageViews.swift'):
            self.assertIn('SpyderVaultSearchField(query: $query',read(path)); self.assertIn('SecureField(',read(path))
        self.assertIn('NativeComposerHost(focused: focused)',read('Console/Features/SpyderID/SpyderVaultChatView.swift'))
    def test_splash_is_visual_only(self):
        app = read('Console/ConsoleApp.swift')
        self.assertIn('SignatureHeaderDockHost(ready: true, aspectRatio: 1',app)
        self.assertIn('switch WalletSessionPolicy.route(hasWallet: walletAccess.hasWallet,',app)
        self.assertIn('unlocked: walletAccess.unlocked,',app)
        self.assertIn('case .unlock: WalletUnlockView()',app)
        policy = read('Console/Security/WalletSessionPolicy.swift')
        self.assertIn('guard unlocked else { return .unlock }',policy)
        self.assertLess(policy.index('guard unlocked else { return .unlock }'), policy.index('return finishingSetup ? .onboarding : .home'))
        self.assertIn('if startupMotion == .signature',app)
        self.assertIn('SpyderMotionKeys.nativeSplashMigrated',app)
        self.assertIn('choice != .simple',app)
        self.assertNotIn('if scenePhase != .active {\n                    Color("SpyderLaunchCanvas")',app)
if __name__ == '__main__': unittest.main()
