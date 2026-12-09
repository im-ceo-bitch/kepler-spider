from pathlib import Path
import importlib.util, json, plistlib, shutil, subprocess, tempfile, unittest
ROOT=Path(__file__).resolve().parents[2]; B=ROOT/'Console/Features/SpyderID'
spec=importlib.util.spec_from_file_location('mobile_config',ROOT/'tools/spyder-pass/configure_mobile_siwc.py');config=importlib.util.module_from_spec(spec);spec.loader.exec_module(config)
class MobileSIWC(unittest.TestCase):
    def test_portable_contract(self):
        swift=shutil.which('swiftc')
        if not swift:self.skipTest('Swift unavailable')
        with tempfile.TemporaryDirectory() as tmp:
            exe=Path(tmp)/'contract';subprocess.run([swift,'-swift-version','5',str(B/'SpyderPassChatGPTClient.swift'),str(B/'PassSIWCContract.swift'),str(ROOT/'ci/tests/spyder_pass_siwc_driver.swift'),'-o',str(exe)],check=True,timeout=60)
            result=subprocess.check_output([str(exe)],text=True,timeout=10);print(result.strip());self.assertIn('mobile SIWC contract scenarios',result)
    def test_provision_preserves_existing_config(self):
        with tempfile.TemporaryDirectory() as tmp:
            root=Path(tmp);(root/'Config').mkdir()
            for f in ('Console-Info.plist','Console.entitlements','Console-PassExtensions.entitlements'): shutil.copy(ROOT/'Config'/f,root/'Config'/f)
            old=plistlib.loads((root/'Config/Console-Info.plist').read_bytes());output=root/'aasa'
            config.configure(root,'oaiapp_fixture','https://wallet.example.org/auth/callback','ABCDE12345',output)
            new=plistlib.loads((root/'Config/Console-Info.plist').read_bytes());self.assertEqual(new['PassSIWCClientID'],'oaiapp_fixture');self.assertEqual({k:v for k,v in new.items() if k not in ('PassSIWCClientID','PassSIWCRedirectURI')},old)
            for f in ('Console.entitlements','Console-PassExtensions.entitlements'):
                base=plistlib.loads((ROOT/'Config'/f).read_bytes());after=plistlib.loads((root/'Config'/f).read_bytes());self.assertEqual(after['com.apple.developer.associated-domains'],['applinks:wallet.example.org','webcredentials:wallet.example.org']);self.assertEqual({k:v for k,v in after.items() if k!='com.apple.developer.associated-domains'},base)
            self.assertEqual(json.loads(output.read_text())['webcredentials']['apps'],['ABCDE12345.com.spyder.wallet'])
            with self.assertRaises(ValueError):config.configure(root,'oaiapp_fixture','https://wallet.example.org/auth/callback','ABCDE12345',output)
    def test_invalid_provision(self):
        with tempfile.TemporaryDirectory() as tmp:
            for client,uri,team in [('dynamic_agent_client','https://wallet.example.org/cb','ABCDE12345'),('oaiapp_x','http://wallet.example.org/cb','ABCDE12345'),('oaiapp_x','https://wallet.example.org/cb','bad')]:
                with self.assertRaises(ValueError):config.configure(Path(tmp),client,uri,team,Path(tmp)/'out')
    def test_wiring_and_signing_unchanged(self):
        view=(B/'SpyderPassChatGPTSettings.swift').read_text(); direct=view.split('@MainActor struct PassChatGPTSettingsView: View {',1)[1].split('/// Provider choice',1)[0]
        self.assertIn('account.signIn()',direct);self.assertIn('store.setPassConnection(model)',direct);self.assertNotIn('fromSetupCode',direct);self.assertNotIn('SecureField',direct)
        self.assertIn('PassChatGPTRoute.current()',(B/'SpyderIDStore.swift').read_text());self.assertIn('PassChatGPTRoute.current()',(B/'SpyderVaultChatView.swift').read_text())
        swift=(B/'PassSIWC.swift').read_text();self.assertIn('SFSafariViewController(url:url)',swift);self.assertIn('requiredLocalEndpoint = .hostPort(host:"127.0.0.1",port:.any)',swift);self.assertIn('SecKeyVerifySignature',swift);self.assertIn('"store":false,"stream":true',swift);self.assertIn('kSecAttrAccessibleWhenUnlockedThisDeviceOnly',swift);self.assertNotIn('backend-api',swift);self.assertNotIn('PassSIWCConfiguration.bundled()',swift)
        self.assertLess(swift.index('try PassSIWCKeychain.saveRegistration(config.clientID)'),swift.index('let tokens=try await exchange(["grant_type":"authorization_code"'))
        self.assertLess(swift.index('try PassSIWCKeychain.save(value);generation=UUID()'),swift.index('return try await verifySaved(preferred:UserDefaults'))
        self.assertLess(swift.index('_=try await atStage(.inference) {try await response("Reply with exactly OK."'),swift.index('models=available;verifiedModel=model;verifiedSubject=value.subject'))
        self.assertIn('old?.clientID ?? PassSIWCKeychain.registration()',swift)
        self.assertIn('diagnostic=(error as? PassChatGPTError)?.diagnostic',direct)
        self.assertIn('if PassSIWCAccount.shared.connected {return .direct}',swift)

if __name__=='__main__':unittest.main()
