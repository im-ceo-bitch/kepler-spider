"""Offline transaction serialization, mock RPC and durable journal; not device or mainnet tests."""
from pathlib import Path
import shutil, subprocess, tempfile, unittest
ROOT=Path(__file__).resolve().parents[2]
CORE=ROOT/'Console/WalletCore'
class NativeEngineTests(unittest.TestCase):
    def run_swift(self, version):
        if not shutil.which('swiftc') or not shutil.which('openssl'): self.skipTest('Swift/OpenSSL unavailable')
        files=['WalletJournalDurability.swift','WalletEVMPreflight.swift','WalletEVMUnsignedIntent.swift','WalletEVMKeccak256.swift','WalletEVMSignedEnvelopeGuard.swift','WalletNetworkExpansion.swift','WalletNetworkTokenEngine.swift','WalletAddressValidator.swift','WalletPublicInventory.swift','WalletTronProtocol.swift','WalletNativeTransferProtocol.swift','WalletNativeTransferRPC.swift','WalletNativeTransferJournal.swift']
        with tempfile.TemporaryDirectory() as tmp:
            exe=Path(tmp)/'native'
            proc=subprocess.run(['swiftc','-swift-version',version,*[str(CORE/f) for f in files],str(ROOT/'ci/tests/wallet_tron_hash_linux.swift'),str(ROOT/'ci/tests/wallet_native_transfer_driver.swift'),'-o',str(exe)],capture_output=True,text=True,timeout=120)
            self.assertEqual(proc.returncode,0,proc.stdout+proc.stderr)
            run=subprocess.run([str(exe)],capture_output=True,text=True,timeout=60)
            self.assertEqual(run.returncode,0,run.stdout+run.stderr)
            self.assertIn('PASS Bitcoin and Solana protocol, mock RPC and journal',run.stdout)
    def test_swift5(self): self.run_swift('5')
    def test_swift6(self): self.run_swift('6')
    def test_publication_boundary(self):
        ui=(ROOT/'Console/Features/Wallet/WalletNativeTransferView.swift').read_text()
        rpc=(CORE/'WalletNativeTransferRPC.swift').read_text()
        self.assertLess(ui.index('.revalidate(approved)'),ui.index('WalletNativeSigning.sign(approved'))
        self.assertLess(ui.index('WalletNativeSigning.sign(approved'),ui.index('journal.reserve(approved'))
        self.assertLess(ui.index('journal.reserve(approved'),ui.index('.publish(signed'))
        self.assertIn('signature: Data(repeating: 0, count: 64)',rpc)
        self.assertIn('"sigVerify":false',rpc)
        self.assertNotIn('WalletVault',rpc)
        self.assertNotIn('cloudflare',rpc.lower())
    def test_routes_and_scope(self):
        root=(ROOT/'Console/WalletRootView.swift').read_text(); home=(ROOT/'Console/Features/Wallet/WalletHomeView.swift').read_text(); ui=(ROOT/'Console/Features/Wallet/WalletNativeTransferView.swift').read_text()
        for marker in ['nativeSheet = .btc','nativeSheet = .sol','WalletNativeTransferView(kind: kind)']: self.assertIn(marker,home)
        self.assertIn('WalletNativeTransferView(kind: sendChain == .bitcoin ? .btc : .sol)',root)
        self.assertIn('access.financialServiceReady',ui)
        self.assertIn('phase == .background',ui)
        self.assertIn('generation == token',ui)
    def test_signer_security(self):
        code=(CORE/'WalletNativeTransferSigning.swift').read_text()
        for marker in ['WalletVault.revealForSigning','Hash.sha256RIPEMD','pub.verify(signature:', 'key.publicKey.isValidSignature','getKeyForCoin(coin: .bitcoin)','getKeyForCoin(coin: .solana)']:
            self.assertIn(marker,code)
