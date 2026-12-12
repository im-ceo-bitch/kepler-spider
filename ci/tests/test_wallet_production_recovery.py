"""Portable hardening checks; Apple SDK and real funds are NOT tested here."""
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest
ROOT = Path(__file__).resolve().parents[2]
CORE = ROOT / 'Console/WalletCore'
UI = ROOT / 'Console/Features/Wallet'

class ProductionRecoveryTests(unittest.TestCase):
    def run_driver(self, language):
        if not shutil.which('swiftc'):
            self.skipTest('Swift unavailable')
        with tempfile.TemporaryDirectory() as temp:
            exe = Path(temp) / 'wallet-journal'
            proc = subprocess.run(['swiftc', '-swift-version', language, str(CORE/'WalletJournalDurability.swift'), str(ROOT/'ci/tests/wallet_journal_durability_driver.swift'), '-o', str(exe)], capture_output=True, text=True, timeout=90)
            self.assertEqual(proc.returncode, 0, proc.stdout + proc.stderr)
            run = subprocess.run([str(exe)], capture_output=True, text=True, timeout=30)
            self.assertEqual(run.returncode, 0, run.stdout + run.stderr)
            self.assertIn('PASS initialized', run.stdout)
    def test_swift5(self): self.run_driver('5')
    def test_swift6(self): self.run_driver('6')
    def test_all_journals_use_durability(self):
        for file in ['WalletUSDTTransferJournal.swift', 'WalletTronJournal.swift', 'WalletNativeTransferJournal.swift', 'WalletMultichainEngine.swift']:
            source = (CORE/file).read_text()
            for marker in ['WalletJournalDurability.read(', 'WalletJournalDurability.adoptValidated(', 'WalletJournalDurability.write(']:
                self.assertIn(marker, source, file)
        source = (CORE/'WalletJournalDurability.swift').read_text()
        self.assertIn('.completeFileProtection', source)
        self.assertIn('handle.synchronize()', source)
        self.assertLess(source.index('try atomicWrite(markerBytes, to: marker(file))', source.index('static func write')), source.index('try atomicWrite(data, to: file)'))
    def test_recovery_address_scope_and_no_publication(self):
        view = (UI/'WalletRecoveryAuditView.swift').read_text()
        store = (CORE/'WalletUSDTTransferStore.swift').read_text()
        probe = (CORE/'WalletRecoveryProbe.swift').read_text()
        self.assertIn('verifiedSender: probe.ethereum', view)
        self.assertIn('record.intent.sender.caseInsensitiveCompare($0)', store)
        self.assertIn('generation == token', view)
        self.assertIn('auth?.invalidate()', view)
        self.assertIn('WalletVault.revealForSigning', probe)
        self.assertIn('WalletVault.canonicalPhrase', probe)
        for marker in ['.publish(', 'eth_sendRawTransaction', 'broadcasthex', 'sendTransaction(', 'removeItem(', 'UserDefaults', 'WalletNativeSigning.sign(']:
            self.assertNotIn(marker, view + probe)
        self.assertIn('WalletRecoveryAuditView()', (UI/'WalletSecurityCenterView.swift').read_text())
    def test_tron_generation_guard(self):
        view = (UI/'WalletTronView.swift').read_text()
        self.assertIn('generation == token', view)
        self.assertIn('generation = UUID(); busy = false', view)
        self.assertLess(view.index('validScope(id, approved.sender, token: token)'), view.index('journal.reserve(approved)'))
    def test_apple_ci_gate_covers_new_signers(self):
        script = (ROOT/'ci/check_usdt_signing.sh').read_text()
        for test in ['WalletProductionRecoveryTests', 'WalletTronSigningIntegrationTests', 'WalletNativeTransferSigningTests', 'WalletMultichainSigningTests', 'WalletEVMSepoliaSigningTests']:
            self.assertIn('-only-testing:ConsoleTests/' + test, script)
    def test_apple_source_parse(self):
        if not shutil.which('swiftc'): self.skipTest('Swift unavailable')
        sources = [UI/'WalletRecoveryAuditView.swift', CORE/'WalletRecoveryProbe.swift', UI/'WalletSecurityCenterView.swift', UI/'WalletTronView.swift', CORE/'WalletUSDTTransferStore.swift', ROOT/'Console/ConsoleApp.swift', ROOT/'Tests/WalletProductionRecoveryTests.swift']
        subprocess.run(['swiftc', '-frontend', '-parse', *map(str, sources)], check=True, timeout=45)
