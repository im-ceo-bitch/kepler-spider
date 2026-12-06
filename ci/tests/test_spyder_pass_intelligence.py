from pathlib import Path
import shutil, subprocess, tempfile, unittest
ROOT = Path(__file__).resolve().parents[2]
B = ROOT / 'Console/Features/SpyderID'
class Intelligence(unittest.TestCase):
    def test_policy_driver(self):
        swift = shutil.which('swiftc')
        if not swift: self.skipTest('Swift unavailable')
        with tempfile.TemporaryDirectory() as tmp:
            exe = Path(tmp)/'policy'
            subprocess.run([swift, *[str(B/f) for f in ['SpyderPassLanguage.swift','SpyderPassChatCapture.swift','SpyderPassIntelligencePolicy.swift']], str(ROOT/'ci/tests/spyder_pass_intelligence_driver.swift'), '-o', str(exe)], check=True, timeout=60)
            self.assertIn('PASS 26 intelligence scenarios', subprocess.check_output([str(exe)],text=True,timeout=15))
    def test_protected_asset_scope(self):
        self.assertIn('original.sensitiveNote ? "Protected media"', (B/'SpyderPassPortable.swift').read_text())
        self.assertIn('categoryLabel == "Protected media"', (ROOT/'Shared/SpyderID/SpyderIDModels.swift').read_text())
    def test_local_media_and_public_cloud_separate(self):
        chat = (B/'SpyderVaultChatView.swift').read_text()
        self.assertIn('PassMediaIntelligence.inspect',chat)
        self.assertIn('NativeComposerHost',chat)
        self.assertIn('PassQuickCaptureSheet',chat)
        self.assertNotIn('analyzePublic(',chat)
        self.assertIn('requiresOnDeviceRecognition = true',(B/'SpyderPassVideoSpeech.swift').read_text())
        self.assertNotIn('URLSession',(B/'SpyderPassMediaIntelligence.swift').read_text())
    def test_optional_model_not_normal_build(self):
        self.assertNotIn('PassLocalLLM', (ROOT/'project.yml').read_text())
        self.assertIn('PassLocalLLM', (ROOT/'project.pass-local-model.yml').read_text())
        self.assertIn('canImport(PassLocalLLM)',(B/'SpyderPassLocalPlanner.swift').read_text())
