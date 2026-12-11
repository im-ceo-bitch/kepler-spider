"""Wallet-only product guards; these do not replace an Xcode/Simulator build."""
from pathlib import Path
import re
import unittest

ROOT = Path(__file__).resolve().parents[2]
HOME = (ROOT / 'Console/Features/Wallet/WalletHomeView.swift').read_text()
DETAILS = (ROOT / 'Console/Features/Wallet/WalletProductViews.swift').read_text()
ROOT_VIEW = (ROOT / 'Console/WalletRootView.swift').read_text()
RECEIVE = (ROOT / 'Console/Features/Wallet/WalletTransferView.swift').read_text()


class WalletPortfolioUIRegressions(unittest.TestCase):
    def test_header_stays_outside_scrolling_content(self):
        body = HOME.split('var body: some View {', 1)[1].split('private func refreshWallet()', 1)[0]
        # Keep the fixed-header invariant under the new horizontal root branding.
        nav = ROOT_VIEW.split('private var walletNavigation:', 1)[1].split('private var networkNavigation:', 1)[0]
        self.assertIn('.navigationTitle("")', nav)
        self.assertIn('ToolbarItem(placement: .topBarLeading) { SpyderRootHeader(title: "Кошелёк"', nav)
        self.assertNotIn('SpyderRootHeader', body)
        self.assertNotIn('.navigationBarTitleDisplayMode(.large)', nav)
        brand = (ROOT / 'Console/Design/SpyderRootBrand.swift').read_text()
        header = brand.split('struct SpyderRootHeader: View {', 1)[1].split('struct SpyderSpiderLogo:', 1)[0]
        self.assertIn('ToolbarItem(placement: .topBarTrailing) { SpyderRootMark(', nav)
        self.assertLess(nav.index('SpyderRootHeader('), nav.index('SpyderRootMark('))
        self.assertNotIn('SpyderRootMark(', header.split('struct SpyderRootInlineHeader',1)[0])
        self.assertIn('.font(.largeTitle.bold())', header)
        self.assertNotIn('VStack', header)
        self.assertIn('.navigationBarTitleDisplayMode(.inline)', ROOT_VIEW)
        self.assertNotIn('Picker("Финансовый режим"', ROOT_VIEW)
        self.assertIn('OverlaySidebarRow("Spider Pay"', ROOT_VIEW)
        self.assertIn('ScrollView(showsIndicators: false)', body)
        self.assertIn('.background(WalletTheme.canvas.ignoresSafeArea())', body)

    def test_assets_are_live_store_data_not_demo_balances(self):
        self.assertIn('publicAssets.balances[chain]', HOME)
        self.assertIn('publicAssets.prices[chain]', HOME)
        self.assertIn('publicAssets.stablecoins[token.ticker]', HOME)
        self.assertIn('WalletTokenCatalog.ethereumERC20', HOME)
        self.assertIn('guard let balance = publicAssets.balances[chain]', HOME)
        self.assertNotIn('Crypto assets', HOME)

    def test_tokens_have_real_destinations_and_verified_contracts(self):
        self.assertIn('.sheet(item: $selectedToken)', HOME)
        self.assertIn('WalletTokenDetailView(token: token)', HOME)
        self.assertIn('let token: WalletVerifiedToken', DETAILS)
        self.assertIn('Text(token.contract)', DETAILS)
        self.assertIn('WalletReceiveView(preselected: .ethereum, tokenTicker: token.ticker)', DETAILS)

    def test_receive_goes_to_ethereum_not_test_devnet(self):
        self.assertIn('WalletReceiveView(preselected: sendChain ?? .ethereum)', ROOT_VIEW)
        self.assertIn('@State private var selected: WalletReceiveAsset', RECEIVE)
        self.assertIn('WalletReceiveAsset.preselected(chainID:', RECEIVE)
        self.assertIn('ForEach(WalletReceiveAsset.supportedMainnet + [.spdDevnet])', RECEIVE)
        self.assertIn('selected == .spdDevnet && !spider.hasConfiguration', RECEIVE)

    def test_devnet_visible_before_configuration_and_explicitly_test_only(self):
        self.assertLess(HOME.index('portfolioCard\n'), HOME.index('assetsSection\n'))
        self.assertIn('Text("Активы").tag(WalletHomeSection.assets.rawValue)', HOME)
        self.assertIn('"Подключить SPD"', HOME)
        self.assertIn('spdAssetEntry', HOME.split('private var assetsSection:', 1)[1].split('private var assetDivider:', 1)[0])
        self.assertIn('SPD · тестовая сеть', HOME)
        self.assertIn('spider.hasConfiguration ? .details : .settings', HOME)
        self.assertIn('WalletReceiveView(spd: true)', HOME)


if __name__ == '__main__':
    unittest.main()
