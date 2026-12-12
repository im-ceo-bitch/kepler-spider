"""Offline protocol/RPC tests. No Mainnet broadcast and no user seed."""
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]

class TronEngineTests(unittest.TestCase):
    def compile_run(self, version):
        swift = shutil.which('swiftc')
        if not swift: self.skipTest('Swift compiler unavailable')
        if not shutil.which('openssl'): self.skipTest('OpenSSL test SHA provider unavailable')
        files = ['WalletJournalDurability.swift','WalletTronProtocol.swift', 'WalletTronRPC.swift', 'WalletTronJournal.swift']
        with tempfile.TemporaryDirectory() as tmp:
            exe = str(Path(tmp) / 'tron-driver')
            args = [swift, '-swift-version', version] + [str(ROOT/'Console/WalletCore'/f) for f in files] + [str(ROOT/'ci/tests'/f) for f in ['wallet_tron_hash_linux.swift', 'wallet_tron_driver.swift']] + ['-o', exe]
            build = subprocess.run(args, capture_output=True, text=True, timeout=90)
            self.assertEqual(build.returncode, 0, build.stdout + build.stderr)
            run = subprocess.run([exe], capture_output=True, text=True, timeout=90)
            self.assertEqual(run.returncode, 0, run.stdout + run.stderr)
            self.assertIn('TRON protocol, mock RPC and journal tests passed', run.stdout)
    def test_swift5(self): self.compile_run('5')
    def test_swift6(self): self.compile_run('6')
    def test_view_routes_and_auth(self):
        home = (ROOT/'Console/Features/Wallet/WalletHomeView.swift').read_text()
        view = (ROOT/'Console/Features/Wallet/WalletTronView.swift').read_text()
        for entry in ['tronSheet = .send', 'tronSheet = .receive', 'tronSheet = .portfolio']:
            self.assertIn(entry, home)
        self.assertLess(view.index('WalletTronSigning.sign(approved'), view.index('journal.reserve(approved)'))
        self.assertLess(view.index('journal.reserve(approved)'), view.index('.publish(signed: signed'))
        self.assertIn('validScope(id, approved.sender, token: token)', view)
        self.assertIn('access.financialServiceReady', view)
        self.assertIn('phase == .background', view)
    def test_pinned_contract_and_local_signing(self):
        core = (ROOT/'Console/WalletCore/WalletTronProtocol.swift').read_text()
        sign = (ROOT/'Console/WalletCore/WalletTronSigning.swift').read_text()
        rpc = (ROOT/'Console/WalletCore/WalletTronRPC.swift').read_text()
        self.assertIn('TR7NHqjeKQxGTCi8q8ZY4pL8otSzgjLj6t', core)
        self.assertIn('revealForSigning', sign)
        self.assertIn('recoveredAddress(signature: sig, digest: digest)', sign)
        self.assertIn('getKeyForCoin(coin: .tron)', sign)
        self.assertNotIn('WalletVault', rpc)
        self.assertNotIn('https://cloudflare', rpc)
        self.assertIn('completionHandler(nil)', rpc)
