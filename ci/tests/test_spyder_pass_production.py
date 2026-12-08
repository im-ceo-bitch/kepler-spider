from pathlib import Path
import shutil, subprocess, tempfile, unittest
ROOT = Path(__file__).resolve().parents[2]
B = ROOT/'Console/Features/SpyderID'
class Production(unittest.TestCase):
    def test_portable_production(self):
        swift = shutil.which('swiftc')
        if not swift: self.skipTest('Swift unavailable')
        with tempfile.TemporaryDirectory() as tmp:
            exe = Path(tmp)/'production'
            sources = ['SpyderPassChatGPTClient.swift','SpyderPassChatPlan.swift','SpyderPassChatHistory.swift']
            subprocess.run([swift,'-swift-version','5',*[str(B/s) for s in sources],str(ROOT/'ci/tests/spyder_pass_production_driver.swift'),'-o',str(exe)],check=True,timeout=60)
            output = subprocess.check_output([str(exe)],text=True,timeout=15)
            print(output.strip()); self.assertIn('PASS 15 production scenarios',output)
    def test_wiring(self):
        view=(B/'SpyderVaultChatView.swift').read_text(); client=(B/'SpyderPassChatGPTClient.swift').read_text()
        self.assertIn('client.startAsk',view); self.assertIn('client.awaitCompletion',view)
        self.assertIn('PassStableReplyText(source: turn.reply).equatable()',view)
        self.assertIn('return try await request(.status, operation: operation)',client)
        self.assertEqual(client.count('URLSession(configuration:'),1)
        self.assertIn('guard try archive.put(thread) else { return }',(B/'SpyderIDStore.swift').read_text())
if __name__=='__main__': unittest.main()
