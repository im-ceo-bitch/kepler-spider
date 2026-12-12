"""Block 02 UI route invariants; no claims of simulator validation."""
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
UI = ROOT / 'Console/Features/Wallet'

class WalletPresentationV2Tests(unittest.TestCase):
    def test_network_route_policy_compiles_and_runs(self):
        swift = shutil.which('swiftc')
        if not swift:
            self.skipTest('Swift compiler unavailable')
        with tempfile.TemporaryDirectory() as temp:
            binary = Path(temp) / 'route'
            subprocess.run([swift, '-swift-version', '5', str(UI / 'WalletNetworkPresentation.swift'), str(ROOT / 'ci/tests/wallet_presentation_v2_driver.swift'), '-o', str(binary)], check=True, timeout=60)
            output = subprocess.check_output([str(binary)], text=True, timeout=15)
            self.assertIn('PASS wallet presentation 2.0: 384 cases', output)

    def test_opening_networks_does_not_bypass_key_verification(self):
        home = (UI / 'WalletHomeView.swift').read_text()
        self.assertIn('WalletNetworkPresentation.canOpen(requestedWalletID: pendingNetworkWallet', home)
        self.assertIn('verified: chains.verifiedForReceiving, unlocked: access.unlocked, visible: isActive', home)
        self.assertIn('if !active { nativeSheet = nil; tronSheet = nil; pendingNetworkWallet = nil; showNetworkPortfolio = false }', home)
        self.assertIn('chains.verifiedWalletID == access.activeWalletID', home)
        self.assertIn('actionButton("Обмен · расчёт"', home)
        self.assertIn('openNetworks(preview: true)', home)
        self.assertIn('Только расчёт маршрута, без отправки средств', home)

    def test_compact_wallet_and_native_account_navigation(self):
        home = (UI / 'WalletHomeView.swift').read_text()
        root = (ROOT / 'Console/WalletRootView.swift').read_text()
        self.assertIn('count: dynamicTypeSize.isAccessibilitySize ? 2 : 4', home)
        self.assertIn('actionButton("История"', home)
        self.assertIn('isActive: selectedTab == .wallet && walletPath.isEmpty', root)
        self.assertIn('WalletAccountsView(embedded: true)', root)
        self.assertIn('case .send: WalletTransferView(isRequest: false', home)
        spd = home.split('private var spdAssetEntry:', 1)[1].split('private var spdDetails:', 1)[0]
        self.assertNotIn('WalletCard', spd)
        self.assertIn('spider.hasConfiguration ? .details : .settings', spd)
        self.assertIn('SPD · тестовая сеть', spd)

    def test_transfer_reviews_and_real_receive_remain_separate(self):
        send = (UI / 'WalletSendFlowView.swift').read_text()
        receive = (UI / 'WalletTransferView.swift').read_text()
        self.assertIn('guard let context = chatRecipient, context.payment.asset == .usdtEthereum', send)
        self.assertIn('Button("Подтвердить через Face ID / код") { sendUSDT() }', send)
        self.assertIn('if acknowledged {', receive)
        self.assertIn('Label("Показать адрес и QR", systemImage: "qrcode")', receive)
        self.assertIn('verifiedAddress', receive)

if __name__ == '__main__': unittest.main()
