"""Release regressions for wallet routes and supported transfer boundaries.

Supported manual transfers have a separate review and authorization.
Chat USDT transfers additionally require verified recipient credentials.
"""
from pathlib import Path
import re
import unittest

ROOT = Path(__file__).resolve().parents[2]


def source(path):
    return (ROOT / path).read_text(encoding="utf-8")


class LiveReleaseChecks(unittest.TestCase):
    def test_chat_onboarding_never_requests_server_address(self):
        chat = source('Console/Features/Chats/ChatsHomeView.swift')
        setup = chat.split('private var setup:', 1)[1].split('private var inviteSheet:', 1)[0]
        self.assertNotIn('TextField("https://', setup)
        self.assertNotIn('text: $chat.serverAddress', setup)
        self.assertRegex(setup, r'chat\.register\(name: name, username: username(?:, discoverable: visibleInSearch)?\)')

    def test_public_address_cache_contains_no_secret_phrase(self):
        chains = source('Console/WalletCore/WalletChains.swift')
        self.assertIn('spyder.wallet.publicAddresses.v1', chains)
        self.assertIn('JSONEncoder().encode(resolved)', chains)
        self.assertNotIn('UserDefaults.standard.set(phrase', chains)

    def test_spider_devnet_is_explicitly_test_only(self):
        home = source('Console/Features/Wallet/WalletHomeView.swift')
        self.assertIn('SPD · тестовая сеть', home)
        self.assertIn('spider.hasConfiguration ? .details : .settings', home)
        self.assertIn('spider.connected ? spider.balanceText', home)
        self.assertNotIn('WalletDemoLabel()', home)

    def test_mainnet_ui_has_no_direct_broadcaster_and_requires_review(self):
        root = source('Console/WalletRootView.swift')
        flow = source('Console/Features/Wallet/WalletSendFlowView.swift')
        self.assertRegex(root, r'case\s+\.send:\s*if let sendChain, sendChain != \.ethereum\s*\{\s*WalletNativeTransferView\(kind: sendChain == \.bitcoin \? \.btc : \.sol\)\s*\} else \{\s*WalletSendFlowView\(preselected: sendChain\)')
        # Chat retains ownership proof; direct transfers have separate review.
        self.assertIn('guard let context = chatRecipient, context.payment.asset == .usdtEthereum,', flow)
        self.assertIn('WalletEthereumSignature.verifyOwnership(', flow)
        self.assertIn('else if canSendUSDT { confirmUSDT = true }', flow)
        self.assertIn('Button("Подтвердить через Face ID / код") { sendUSDT() }', flow)
        self.assertIn('guard canSendUSDT, !transfers.busy', flow)
        self.assertIn('Это предпросмотр. Отправка выбранного актива здесь недоступна.', flow)
        self.assertIn('else if canSendManual { confirmManual = true }', flow)
        self.assertIn('Button("Подтвердить через Face ID / код") { sendManual() }', flow)
        # Do not mistake a visible send form for a complete signing engine.
        for api in ('eth_sendRawTransaction', 'sendRawTransaction', 'sendTransaction',
                    'sendAndConfirmTransaction', 'broadcastTransaction', 'URLSession.shared.data(for:'):
            self.assertNotIn(api, flow, f'Mainnet preview unexpectedly references {api}')
        self.assertIn('.disabled(transfers.busy || submissionPending || (submitted == nil && !sendAttempted && !reviewing && (!validToReview || quoteLoading)))', flow) # prevent quoting when invalid and keep unknown-outcome exit available
        self.assertIn('sendAttempted = true', flow)
        self.assertIn('guard canSendUSDT, !transfers.busy, !sendAttempted', flow)

    def test_market_prices_include_tokens_and_partial_banner(self):
        market = source('Console/WalletCore/WalletPublicAssets.swift')
        self.assertIn('tether,usd-coin', market)
        self.assertIn('var isPartialEstimate: Bool', market)
        self.assertIn('stablecoinPrices[ticker]', market)

    def test_chat_backend_enforces_authentication(self):
        router = source('server/src/index.mjs')
        server = source('server/src/chat.mjs')
        self.assertIn("class ChatHub extends RetiredMessengerObject", router)
        self.assertIn("legacy_messenger_retired", router)
        self.assertIn("if(!me)return bad('unauthorized',401)", server)
        self.assertIn('username_taken', server)
        self.assertIn('not_contacts', server)


if __name__ == '__main__':
    unittest.main()
