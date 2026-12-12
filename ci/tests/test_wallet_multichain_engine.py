"""Offline protocol, mocked providers and journal tests. No mainnet publication."""
from pathlib import Path
import shutil, subprocess, tempfile, unittest
ROOT = Path(__file__).resolve().parents[2]
CORE = ROOT / 'Console/WalletCore'
class MultichainTests(unittest.TestCase):
    def run_swift(self, version):
        if not shutil.which('swiftc'): self.skipTest('Swift unavailable')
        files = ['WalletJournalDurability','WalletEVMPreflight','WalletNetworkExpansion','WalletNetworkTokenEngine','WalletEVMUnsignedIntent','WalletEVMKeccak256','WalletMultichainEngine']
        with tempfile.TemporaryDirectory() as temp:
            exe = Path(temp) / 'driver'
            build = subprocess.run(['swiftc','-swift-version',version,*[str(CORE/(f+'.swift')) for f in files],str(ROOT/'ci/tests/wallet_multichain_driver.swift'),'-o',str(exe)],capture_output=True,text=True,timeout=120)
            self.assertEqual(build.returncode,0,build.stdout+build.stderr)
            result = subprocess.run([str(exe)],capture_output=True,text=True,timeout=60)
            self.assertEqual(result.returncode,0,result.stdout+result.stderr)
            self.assertIn('PASS multichain RLP',result.stdout)
    def test_swift5(self): self.run_swift('5')
    def test_swift6(self): self.run_swift('6')
    def test_publication_order_and_scope(self):
        ui = (ROOT/'Console/Features/Wallet/WalletMultichainView.swift').read_text()
        for a,b in zip(['rpc.revalidate(approved)','WalletMultiSigning.sign(approved','rpc.verify(approved.asset.network','journal.reserve(approved','rpc.publish(signed'],['WalletMultiSigning.sign(approved','rpc.verify(approved.asset.network','journal.reserve(approved','rpc.publish(signed','journal.update(row,state:.submitted)']):
            self.assertLess(ui.index(a),ui.index(b))
        for marker in ['access.financialServiceReady','access.activeWalletID == walletID','generation == token','phase == .background','auth?.invalidate()','network != .ethereum']:
            self.assertIn(marker,ui)
        core=(CORE/'WalletMultichainEngine.swift').read_text()
        self.assertNotIn('WalletVault',core)
        self.assertNotIn('cloudflare',core.lower())
        self.assertIn('getL1FeeUpperBound(uint256)',core)
        self.assertIn('getOperatorFee(uint256)',core)
        self.assertIn('"finalized"',core)
    def test_ui_parse(self):
        if not shutil.which('swiftc'): self.skipTest('Swift unavailable')
        files = [ROOT/'Console/Features/Wallet'/f for f in ['WalletMultichainView.swift','WalletHomeView.swift','WalletNetworkPortfolioView.swift']]+[CORE/'WalletMultichainSigning.swift', ROOT/'Tests/WalletMultichainSigningTests.swift']
        subprocess.run(['swiftc','-frontend','-parse',*[str(f) for f in files]],check=True,timeout=60)
