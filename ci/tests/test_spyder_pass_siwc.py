from pathlib import Path
import importlib.util, json, plistlib, shutil, subprocess, tempfile, unittest, threading, time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
ROOT=Path(__file__).resolve().parents[2]; B=ROOT/'Console/Features/SpyderID'
spec=importlib.util.spec_from_file_location('mobile_config',ROOT/'tools/spyder-pass/configure_mobile_siwc.py');config=importlib.util.module_from_spec(spec);spec.loader.exec_module(config)
class MobileSIWC(unittest.TestCase):
    def test_portable_contract(self):
        swift=shutil.which('swiftc')
        if not swift:self.skipTest('Swift unavailable')
        with tempfile.TemporaryDirectory() as tmp:
            exe=Path(tmp)/'contract';subprocess.run([swift,'-swift-version','5',str(B/'SpyderPassChatGPTClient.swift'),str(B/'PassSIWCContract.swift'),str(ROOT/'ci/tests/spyder_pass_siwc_driver.swift'),'-o',str(exe)],check=True,timeout=60)
            result=subprocess.check_output([str(exe)],text=True,timeout=10);print(result.strip());self.assertIn('mobile SIWC contract scenarios',result)
    def test_http_transport(self):
        swift=shutil.which('swiftc')
        if not swift:self.skipTest('Swift unavailable')
        class Fixture(BaseHTTPRequestHandler):
            protocol_version='HTTP/1.1'
            def log_message(self,*args):pass
            def do_POST(self):
                request=json.loads(self.rfile.read(int(self.headers['Content-Length'])))
                if request != {'model':'gpt-fixture','input':[{'role':'user','content':'fixture prompt'}],'store':False,'stream':True} or self.headers.get('Authorization') != 'Bearer fixture-token' or not self.headers.get('X-Client-Request-Id','').startswith('spyder-'):
                    self.send_error(400);return
                def event(obj):return ('data: '+json.dumps(obj)+'\r\n\r\n').encode()
                delta=event({'type':'response.output_text.delta','delta':'OK'})
                end=event({'type':'response.completed','response':{'status':'completed'}})
                final=event({'type':'response.completed','response':{'status':'completed','output':[{'type':'message','role':'assistant','content':[{'type':'output_text','text':'OK'}]}]}})
                limit=json.dumps({'error':{'code':'subscription_sharing_usage_limit_exceeded','message':'never-log-this'}}).encode()
                failed=event({'type':'response.failed','response':{'error':{'code':'subscription_sharing_user_not_eligible','message':'never-log-this'}}})
                status,media,body= {'/sse':(200,'text/event-stream',delta+end),'/headerless':(200,None,delta+end),'/terminal':(200,'text/event-stream',final),'/empty':(200,None,b''),'/html':(200,'text/html',b'<html>never-log-this</html>'),'/truncated':(200,'text/event-stream',delta),'/limit':(429,'application/json',limit),'/json-error':(200,'application/json',limit),'/redirect':(302,None,b''),'/failed':(200,'text/event-stream',failed),'/slow':(200,'text/event-stream',delta+end)}[self.path]
                self.send_response(status);self.send_header('x-request-id','req_fixture');self.send_header('Content-Length',str(len(body)))
                if media:self.send_header('Content-Type',media)
                if self.path=='/redirect':self.send_header('Location','/sse')
                self.end_headers()
                if self.path=='/slow':time.sleep(1)
                try:
                    for i in range(0,len(body),7):self.wfile.write(body[i:i+7]);self.wfile.flush()
                except (BrokenPipeError,ConnectionResetError):pass
        server=ThreadingHTTPServer(('127.0.0.1',0),Fixture)
        worker=threading.Thread(target=server.serve_forever,daemon=True);worker.start()
        try:
            with tempfile.TemporaryDirectory() as tmp:
                exe=Path(tmp)/'transport';subprocess.run([swift,'-swift-version','5',str(B/'SpyderPassChatGPTClient.swift'),str(B/'PassSIWCContract.swift'),str(ROOT/'ci/tests/spyder_pass_siwc_driver.swift'),'-o',str(exe)],check=True,timeout=60)
                output=subprocess.check_output([str(exe),f'http://127.0.0.1:{server.server_port}'],text=True,timeout=20);print(output.strip());self.assertIn('11 HTTP transport integration scenarios',output)
        finally:server.shutdown();server.server_close();worker.join(timeout=3)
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
        swift=(B/'PassSIWC.swift').read_text();self.assertIn('SFSafariViewController(url:url)',swift);self.assertIn('requiredLocalEndpoint = .hostPort(host:"127.0.0.1",port:.any)',swift);self.assertIn('SecKeyVerifySignature',swift);self.assertIn('"store":false,"stream":true',(B/'PassSIWCContract.swift').read_text());self.assertIn('kSecAttrAccessibleWhenUnlockedThisDeviceOnly',swift);self.assertNotIn('backend-api',swift);self.assertNotIn('PassSIWCConfiguration.bundled()',swift)
        self.assertLess(swift.index('try PassSIWCKeychain.saveRegistration(config.clientID)'),swift.index('let tokens=try await exchange(["grant_type":"authorization_code"'))
        self.assertLess(swift.index('try PassSIWCKeychain.save(value);generation=UUID()'),swift.index('return try await verifySaved(preferred:UserDefaults'))
        self.assertLess(swift.index('_=try await atStage(.inference) {try await response("Reply with exactly OK."'),swift.index('models=available;verifiedModel=model;verifiedSubject=value.subject'))
        self.assertIn('old?.clientID ?? PassSIWCKeychain.registration()',swift)
        self.assertIn('diagnostic=(error as? PassChatGPTError)?.diagnostic',direct)
        self.assertIn('if PassSIWCAccount.shared.connected {return .direct}',swift)
        self.assertIn('PassSIWCInferenceTransport.execute(request)',swift);self.assertIn('PassSIWCResponseParser(contentType: raw)',(B/'PassSIWCContract.swift').read_text())
        self.assertNotIn('try PassSIWCResponseParser.validateContentType(http.value',swift)

if __name__=='__main__':unittest.main()
