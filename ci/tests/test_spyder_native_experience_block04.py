"""Regression source contracts; device/Apple SDK acceptance is a separate gate."""
from pathlib import Path
import unittest
ROOT = Path(__file__).resolve().parents[2]
def read(path): return (ROOT / path).read_text(encoding='utf-8')
class FinalIntegrationTests(unittest.TestCase):
    def test_wallet_read_scope_and_lock(self):
        app = read('Console/ConsoleApp.swift')
        for marker, end in [('.onChange(of: walletAccess.activeWalletID)', '.onChange(of: walletAccess.unlocked)'), ('.onChange(of: walletAccess.unlocked)', '.onChange(of: scenePhase)')]:
            handler = app.split(marker,1)[1].split(end,1)[0]
            self.assertIn('publicAssets.resetForAccountChange()', handler)
            self.assertIn('walletHistory.clear()', handler)
        home = read('Console/Features/Wallet/WalletHomeView.swift').split('private func refreshWallet()',1)[1].split('private var portfolioCard',1)[0]
        self.assertIn('walletID == access.activeWalletID, chains.publicAddressWalletID == walletID', home)
        self.assertIn('expectedGeneration: balanceGeneration', home)
        self.assertIn('expectedGeneration: activityGeneration', home)
        self.assertIn('expectedGeneration == refreshGeneration', read('Console/WalletCore/WalletPublicAssets.swift'))
        self.assertIn('expectedGeneration == generation', read('Console/WalletCore/WalletActivityHistory.swift'))
        # Public cached addresses are never a receive/sign authorization.
        chain = read('Console/WalletCore/WalletChains.swift')
        self.assertIn('var publicAddressWalletID: String { activeID }', chain)
        self.assertIn('verifiedWalletID = id', chain)
    def test_message_context_and_size(self):
        body = read('Console/ChatLive/SpyderChatService.swift').split('func sendMessage(to peer:',1)[1].split('func loadConversationSummaries',1)[0]
        self.assertIn('clean.count <= 2000, clean.utf8.count <= 10000', body)
        self.assertNotIn('.prefix(2000)',body)
        self.assertIn('epoch == cacheEpoch',body)
        self.assertIn('if sameContext() { await loadMessages(peer: peer) }',body)
        self.assertIn('if sameContext() { errorMessage = error.localizedDescription }',body)
        self.assertIn('Self.prefix.utf8.count + data.count <= 2000',read('Console/ChatLive/SpyderChatAttachment.swift'))
    def test_media_cleanup(self):
        media = read('Console/Features/Chats/SpyderChatMediaView.swift')
        self.assertIn('defer { if token == generation { busy = false; picked = nil } }',media)
        self.assertIn('Button("Остановить") { stopPlayback() }',media)
        self.assertIn('stopPlayback(); busy = false; data = nil',media)
        self.assertIn('setActive(false, options: .notifyOthersOnDeactivation)',media)
    def test_navigation_and_protected_target(self):
        root = read('Console/WalletRootView.swift')
        tags = [root.index('.tag(WalletTab.'+tab+')') for tab in ('wallet','chats','vault','identity')]
        self.assertEqual(tags, sorted(tags))
        self.assertIn('selectedTab == .vault',root)
        self.assertIn('SpyderNativeTabPolicy',root)
        project = read('project.yml')
        self.assertIn('PRODUCT_BUNDLE_IDENTIFIER: com.spyder.wallet',project)
        self.assertIn('deploymentTarget: "17.0"',project)
if __name__=='__main__': unittest.main()
