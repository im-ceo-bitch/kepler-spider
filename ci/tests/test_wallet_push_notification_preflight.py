"""Notification isolation and early typechecking against the real iOS SDK on macOS."""
import platform
import subprocess
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
def read(p): return (ROOT / p).read_text(encoding='utf-8')

class WalletNotificationPreflight(unittest.TestCase):
    def test_uses_independent_subscription_and_keeps_chat(self):
        app = read('Console/ConsoleApp.swift')
        store = read('Console/ChatLive/SpyderWalletPushStore.swift')
        delegate = read('Console/ChatLive/SpyderPushAppDelegate.swift')
        root = read('Console/WalletRootView.swift')
        self.assertIn('Task { await spyderChat.registerPushToken(token) }', app)
        self.assertIn('Task { await walletPush.receiveToken(token) }', app)
        self.assertIn('kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly', store)
        self.assertNotIn('WalletVault.', store)
        self.assertNotIn('devnetBearerToken', store)
        self.assertIn('requestAuthorization(options:', store)
        self.assertIn('walletPush.clearEvents()', app)
        self.assertIn('spyder.wallet.push.open.pending', delegate)
        self.assertIn('walletPath = [.notification(id)]', root)
        self.assertIn('openChatAfterNotificationIfNeeded()', root)
    def test_keeps_existing_cloudflare_migrations_and_apns(self):
        import json
        wrangler = json.loads(read('server/wrangler.jsonc'))
        self.assertEqual(wrangler['name'], 'kepler-spider')
        self.assertEqual([x['tag'] for x in wrangler['migrations']], ['v1','v2-add-chat-hub','v3-wallet-push-hub'])
        self.assertEqual(wrangler['durable_objects']['bindings'][-1]['name'],'WALLET_PUSH_HUB')
        self.assertIn("'apns-collapse-id':walletEvent.id", read('server/src/apns.mjs'))
    @unittest.skipUnless(platform.system() == 'Darwin', 'Apple iOS SDK unavailable on this host')
    def test_new_push_store_views_and_delegate_typecheck_with_apple_sdk(self):
        # Only existing application dependencies are stubbed; imported Apple APIs are real.
        stub = '''import SwiftUI
@MainActor final class WalletAccess: ObservableObject { var activeWalletID: String = "" }
enum SpyderChain { case bitcoin, ethereum, solana }
struct SpyderAddress { let chain: SpyderChain; let value: String }
@MainActor final class WalletChainStore: ObservableObject {
    var verifiedWalletID: String?; var verifiedForReceiving = false; var addresses: [SpyderAddress] = []; var isLoading = false
    func selectAccount(_ id: String) {}; func activate() {}
}
struct SpiderGatewayConfiguration { let genesisHash: String }
@MainActor final class SpiderDevnetStore: ObservableObject {
    var walletID = ""; var address: String?; var configuration: SpiderGatewayConfiguration?; var busy = false; var hasConfiguration = false
    func selectAccount(_ id: String) {}; func deriveAddress() {}
}
@MainActor final class SpyderChatStore: ObservableObject {
    var pushEnabled=false; var hasIdentity=false; var pushProviderReady: Bool?; var pushRegisteredOnServer: Bool?; var pushSoundOnServer: String?; var lastAPNsResponse: Int?; var lastAPNsAttempt: String?; var pushStatus: String?
    func enablePush() async {}; func disablePush() async {}; func updatePushSound(_ value: String) async {}; func refreshPushDiagnostics() async {}; func sendTestPush() async {}
}
@MainActor final class SpyderSonicPlayer { static let shared=SpyderSonicPlayer(); func preview(_ value: String) {} }
'''
        sdk = subprocess.check_output(['xcrun','--sdk','iphoneos','--show-sdk-path'],text=True,timeout=30).strip()
        with tempfile.TemporaryDirectory() as temp:
            f=Path(temp)/'AppContext.swift'; f.write_text(stub)
            sources=['Console/ChatLive/SpyderChatEndpoint.swift','Console/ChatLive/SpyderWalletPushStore.swift','Console/ChatLive/SpyderPushAppDelegate.swift','Console/Features/Settings/SpyderWalletPushViews.swift','Console/Features/Settings/SpyderNotificationSettingsView.swift']
            result=subprocess.run(['xcrun','--sdk','iphoneos','swiftc','-swift-version','5','-target','arm64-apple-ios17.0','-sdk',sdk,'-typecheck',str(f),*[str(ROOT/s) for s in sources]],capture_output=True,text=True,timeout=120)
            self.assertEqual(result.returncode,0,result.stdout+result.stderr)

if __name__=='__main__': unittest.main()
