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
        for token in ('config.edgeSwipeEnabled = menuAvailable','walletPath.isEmpty','networkPath.isEmpty && chatsRootAvailable','case .vault: return passRootAvailable','case .identity: return identityRootAvailable','guard scenePhase == .active, presented == nil, !showingLinkInvite','if platform == .pay { return !payModel.busy }','else { tabs }','}.environment(\\.spyderOpenMenu','if !available { menuPresented = false }'):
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
        title, inline = header.split('struct SpyderRootInlineHeader',1)
        self.assertNotIn('SpyderRootMark(', title)
        self.assertIn('HStack(spacing: 8)', inline)
        self.assertLess(inline.index('SpyderRootHeader(title: title)'), inline.index('SpyderRootMark()'))
        self.assertIn('Spacer(minLength: 8)', inline)
        self.assertIn('.font(.largeTitle.bold())',header)
        self.assertIn('.lineLimit(1)',header)
        self.assertNotIn('VStack',header)
        for path, title in [('Console/WalletRootView.swift','Кошелёк'),('Console/Features/Chats/ChatsHomeView.swift','Чаты'),('Console/Features/Settings/WalletSettingsView.swift','Spider ID')]:
            source=read(path); self.assertIn(f'SpyderRootHeader(title: "{title}"',source)
            self.assertIn('navigationBarTitleDisplayMode(.inline)',source)
            self.assertIn('ToolbarItem(placement: .topBarTrailing)',source)
            self.assertIn('SpyderRootMark(',source)
        self.assertIn('SpyderRootInlineHeader(title: "Сейф")',read('Console/Features/SpyderID/SpyderIDVisualPreview.swift'))
        self.assertIn('SpyderRootInlineHeader(title: "Сейф")',read('Console/Features/SpyderID/SpyderVaultChatView.swift'))
        self.assertNotIn('Button { selectedTab = .identity }',read('Console/WalletRootView.swift'))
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
        self.assertIn('switch WalletSessionPolicy.route(hasWallet: walletAccess.hasWallet, unlocked: walletAccess.unlocked, finishingSetup: walletAccess.finishingSetup)',app)
        self.assertIn('case .unlock: WalletUnlockView()',app)
        self.assertIn('case .onboarding: WalletOnboardingView()',app)
        self.assertIn('if startupMotion == .signature',app)
        self.assertIn('SpyderMotionKeys.nativeSplashMigrated',app)
        self.assertIn('choice != .simple',app)
        self.assertNotIn('if scenePhase != .active {\n                    Color("SpyderLaunchCanvas")',app)
if __name__ == '__main__': unittest.main()
