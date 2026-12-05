from pathlib import Path
import unittest, subprocess, tempfile, shutil, plistlib, sys
ROOT=Path(__file__).resolve().parents[2]; B=ROOT/'Console/Features/SpyderID'
class Pass03(unittest.TestCase):
    def test_language_engine(self):
        swift=shutil.which('swiftc')
        if not swift: self.skipTest('Swift unavailable')
        with tempfile.TemporaryDirectory() as tmp:
            exe=Path(tmp)/'language'
            subprocess.run([swift,str(B/'SpyderPassLanguage.swift'),str(ROOT/'ci/tests/spyder_pass_language_driver.swift'),'-o',str(exe)],check=True,timeout=40)
            self.assertIn('PASS 24 language scenarios',subprocess.check_output([str(exe)],text=True))
    def test_voice_fails_closed(self):
        speech=(B/'SpyderPassSpeech.swift').read_text(); view=(B/'SpyderVaultChatView.swift').read_text()
        self.assertIn('speech.supportsOnDeviceRecognition',speech); self.assertIn('req.requiresOnDeviceRecognition = true',speech)
        self.assertNotIn('AVAudioRecorder',speech); self.assertNotIn('URLSession',speech)
        self.assertIn('generation == token',speech); self.assertIn('recognition?.cancel()',speech)
        self.assertIn('c.builtInRecording = false',view); self.assertIn('c.privateInput = true',view)
        self.assertIn('voice.cancel()',view); self.assertIn('phase == .active',view)
        self.assertIn('NSSpeechRecognitionUsageDescription',plistlib.loads((ROOT/'Config/Console-Info.plist').read_bytes()))
    def test_sensitive_fields_and_exports(self):
        search=(B/'SpyderPassSearch.swift').read_text(); archive=(B/'SpyderPassPortable.swift').read_text(); reader=(B/'SpyderPassTransferView.swift').read_text()
        self.assertNotIn('item.password',search); self.assertNotIn('privateKey',search)
        self.assertIn('item.privateNote == false ? item.note',search)
        self.assertIn('item.recognizedText = nil',archive); self.assertIn('item.searchDescription == nil',archive)
        self.assertIn('PassSearch.results(preview, query: query)',reader)
        self.assertIn('PassSearch.results(preview, query: query)',(B/'SpyderPassStorageViews.swift').read_text())
        model=(ROOT/'Shared/SpyderID/SpyderIDModels.swift').read_text()
        self.assertIn('var privateNote: Bool? = nil',model); self.assertIn('privateNote != false',model)
        self.assertIn('var recognizedText: String? = nil',model)
        ui=(B/'SpyderIDVisualPreview.swift').read_text(); self.assertIn('authorize(.copyNote)',ui)
        self.assertIn('store.passSession == session',ui)
    def test_quick_routes_only(self):
        quick=(B/'SpyderPassQuickActions.swift').read_text(); root=(ROOT/'Console/WalletRootView.swift').read_text()
        self.assertEqual(quick.count('openAppWhenRun = true'),2); self.assertNotIn('@Parameter',quick)
        self.assertNotIn('UserDefaults',quick); self.assertIn('.requiresAuthentication',quick)
        self.assertIn('passRouter.take()',root)
        ui=(B/'SpyderIDVisualPreview.swift').read_text(); self.assertIn('guard store.unlocked, handledQuickID',ui)
    def test_extension_signing_is_explicit(self):
        base=(ROOT/'project.yml').read_text(); opt=(ROOT/'project.pass-extensions.yml').read_text()
        self.assertNotIn('type: app-extension',base); self.assertEqual(opt.count('type: app-extension'),2)
        self.assertEqual(opt.count('embed: true'),2)
        host=plistlib.loads((ROOT/'Config/Console-PassExtensions.entitlements').read_bytes())
        self.assertTrue(host['com.apple.developer.authentication-services.autofill-credential-provider'])
        for name in ['SpyderAutoFill','SpyderShare']:
            ent=plistlib.loads((ROOT/f'Config/{name}.entitlements').read_bytes())
            self.assertIn('group.com.spyder.wallet.id',ent['com.apple.security.application-groups'])
            self.assertIn('$(AppIdentifierPrefix)com.spyder.wallet.id',ent['keychain-access-groups'])
        share=(ROOT/'Extensions/SpyderShare/ShareViewController.swift').read_text()
        self.assertIn('allowCreate: false',share); self.assertIn('generation == token',share)
        self.assertIn('inputs.count == 1',share)
        picker=(ROOT/'Extensions/SpyderAutoFill/CredentialProviderViewController.swift').read_text()
        self.assertIn('!domains.isEmpty',picker); self.assertIn('SpyderIDRepository.matches(record, host:',picker)
    def test_media_bounds(self):
        ocr=(B/'SpyderIDAssistant.swift').read_text(); media=(B/'SpyderPassCaptureMedia.swift').read_text()
        self.assertIn('min(document.pageCount, 10)',ocr); self.assertIn('worker.cancel()',ocr)
        self.assertIn('renderedPages == scan.pageCount',media); self.assertIn('limit + 1',media)
        self.assertNotIn('URLSession',ocr+media)
if __name__ == '__main__': unittest.main()
