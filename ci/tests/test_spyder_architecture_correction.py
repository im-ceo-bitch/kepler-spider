"""User-approved architecture regression contracts; no SwiftUI runtime claims."""
from pathlib import Path
import unittest
import platform
import subprocess
ROOT = Path(__file__).resolve().parents[2]
def read(p): return (ROOT / p).read_text()
class ArchitectureCorrectionTests(unittest.TestCase):
    def test_four_tabs_and_identity_body(self):
        root=read('Console/WalletRootView.swift')
        hub=read('Console/Features/Settings/SpyderIdentityHubView.swift')
        settings=read('Console/Features/Settings/WalletSettingsView.swift')
        self.assertEqual(root.count('.tabItem {'),4)
        self.assertNotIn('Image(systemName: "gearshape")',root)
        self.assertIn('WalletSettingsView(identitySections: AnyView(identitySections)',hub)
        self.assertIn('HStack(alignment: .center, spacing: 14) { avatarButton; identityDetails }',hub)
        self.assertIn('diameter: 108',hub)
        self.assertIn('if let identitySections { identitySections }',settings)
        self.assertIn('WalletSecurityCenterView(showsRecoveryLink: false)',settings)
        self.assertIn('WalletAddressBookView()',settings)
        self.assertIn('.navigationBarTitleDisplayMode(.inline)',settings)
        self.assertIn('"Настройки кошелька" : "Spider ID"', settings)
        self.assertNotIn('SpyderRootTitle("Spyder ID")', settings)
    def test_wallet_structure_and_no_fabricated_balance(self):
        home=read('Console/Features/Wallet/WalletHomeView.swift')
        body=home.split('var body: some View {',1)[1].split('private func refreshWallet()',1)[0]
        parts=['portfolioCard','quickActions','Picker("Каталог"','assetsSection']
        self.assertEqual([body.index(x) for x in parts],sorted(body.index(x) for x in parts))
        self.assertIn('publicAssets.totalUSD.map',home)
        self.assertIn('String(address.suffix(4))',home)
        self.assertNotIn('cardsEntry(onCards)',body)
        fiat=read('Console/SpyderPay/SpyderPayHomeView.swift')
        self.assertIn('else if let directory = model.bankDirectory',fiat)
        self.assertIn('model.bankBalances[card.id]',fiat)
        self.assertIn('Баланс недоступен',fiat)
        root=read('Console/WalletRootView.swift')
        self.assertIn('payModel.connected, !payModel.busy',root)
        self.assertIn('payModel.open(.card)',root)
    def test_chat_search_swipes_and_glass(self):
        inbox=read('Console/Features/Chats/ChatsHomeView.swift')
        detail=read('Console/Features/Chats/ChatDetailView.swift')
        vault=read('Console/Features/SpyderID/SpyderIDVisualPreview.swift')
        self.assertIn('.searchable(text: $search',inbox)
        self.assertNotIn('showingVault',inbox)
        self.assertNotIn('showingContacts',inbox)
        self.assertIn('archiveRevealed = true',inbox)
        for token in ('.swipeActions(edge: .leading', '.swipeActions(edge: .trailing', 'markConversationRead(item)', 'toggleMute(item)', 'pendingDelete = item.peer'):
            self.assertIn(token,inbox)
        foundation=read('Console/Design/SpyderNativeExperience.swift')
        self.assertIn('SpyderNativeComposer',detail)
        self.assertIn('GlassEffectContainer',foundation)
        self.assertIn('.glassEffect(.regular.interactive(interactive && isEnabled)',foundation)
        self.assertIn('.safeAreaInset(edge: .bottom',detail)
        self.assertNotIn('darkBubble ? WalletTheme.accent',detail)
        self.assertIn('NavigationLink(value: SIDVaultRoute.chat)',vault)
    def test_rounding_uses_shared_tokens(self):
        theme=read('Console/Design/WalletTheme.swift')
        self.assertIn('cornerRadius: CGFloat = 28',theme)
        self.assertIn('financialCardRadius: CGFloat = 18',theme)
        self.assertIn('financialCardAspect: CGFloat = 85.60 / 53.98',theme)
        self.assertIn('ConcentricRectangle(corners: .concentric(minimum: .fixed(radius)), isUniform: true)',theme)
        self.assertIn('if #available(iOS 26.0, *)',theme)
    @unittest.skipUnless(platform.system() == "Darwin", "Apple iOS SDK unavailable on this host")
    def test_theme_typechecks_against_apple_ios_sdk(self):
        # The file is self-contained; check the actual SwiftUI/UIKit declarations
        # against the selected Xcode, not a mocked SDK or a syntax-only parse.
        sdk = subprocess.check_output(
            ["xcrun", "--sdk", "iphoneos", "--show-sdk-path"], text=True, timeout=30
        ).strip()
        result = subprocess.run(
            ["xcrun", "--sdk", "iphoneos", "swiftc", "-swift-version", "5",
             "-target", "arm64-apple-ios17.0", "-sdk", sdk, "-typecheck",
             str(ROOT / "Console/Design/WalletTheme.swift")],
            capture_output=True, text=True, timeout=120,
        )
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
if __name__ == '__main__': unittest.main()
