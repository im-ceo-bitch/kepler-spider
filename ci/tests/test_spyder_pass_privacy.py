from pathlib import Path
import shutil, subprocess, tempfile, unittest
ROOT = Path(__file__).resolve().parents[2]
B = ROOT/'Console/Features/SpyderID'
class Privacy(unittest.TestCase):
    def test_cloud_policy(self):
        swift = shutil.which('swiftc')
        if not swift: self.skipTest('Swift unavailable')
        with tempfile.TemporaryDirectory() as tmp:
            exe = Path(tmp)/'privacy'
            subprocess.run([swift,'-swift-version','5',str(B/'SpyderPassChatGPTClient.swift'),str(ROOT/'ci/tests/spyder_pass_privacy_driver.swift'),'-o',str(exe)],check=True,timeout=60)
            output = subprocess.check_output([str(exe)],text=True,timeout=15)
            print(output.strip()); self.assertRegex(output,r'PASS \d+ cloud privacy scenarios')
    def test_wiring(self):
        chat = (B/'SpyderVaultChatView.swift').read_text()
        client = (B/'SpyderPassChatGPTClient.swift').read_text()
        store = (B/'SpyderIDStore.swift').read_text()
        card = (B/'SpyderPassInteractiveResponse.swift').read_text()
        shield = (B/'SpyderIDVisualPreview.swift').read_text()
        settings = (B/'SpyderPassChatGPTSettings.swift').read_text()
        for token in ['fixedCapture.contains(input)', 'reviewed || publicSearchDescription(original) == input', 'PassCloudPrivacy.priorInputs', 'cloudSecrets(candidate: candidate)', 'reviewed: true', 'code: "PRIVACY_BLOCKED"']:
            self.assertIn(token,chat)
        self.assertNotIn('turn.cloudReply.map',chat)
        self.assertIn('config.httpShouldSetCookies = false',client)
        self.assertIn('bounded.count < 450_000',client)
        self.assertIn('PassTemporaryMedia.cleanStale()',store)
        self.assertIn('isExcludedFromBackup = true',store)
        for ui in (card,shield):
            self.assertIn('UIScreen.capturedDidChangeNotification',ui)
            self.assertIn('Task.sleep(for: .seconds(30))',ui)
            self.assertIn('store.passSession == session',ui)
            self.assertIn('.localOnly: true',ui)
        self.assertIn('allowsHitTesting(!obscured)',shield)
        self.assertIn('(try? decoded.endpoint()) != nil',settings)
if __name__=='__main__': unittest.main()
