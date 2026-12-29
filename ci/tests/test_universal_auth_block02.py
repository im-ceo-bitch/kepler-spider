import base64
import hashlib
import json
import plistlib
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
DOC = ROOT / 'docs/universal-identity'
SEC = ROOT / 'Console/Security'
VIEW = ROOT / 'Console/Features/Onboarding'

class UniversalAuthBlock02Tests(unittest.TestCase):
    def test_reviewed_gate_defaults(self):
        p = plistlib.loads((ROOT/'Config/Console-Info.plist').read_bytes())
        self.assertEqual(p['SpyderReviewedBrowserAuthMethods'], [])
        self.assertIs(p['SpyderReviewedNativeDeviceAuth'], False)
        transport = (SEC/'SpyderUniversalAuthTransport.swift').read_text()
        self.assertIn('Bundle.main.object(forInfoDictionaryKey:', transport)
        view = (VIEW/'SpyderUniversalAuthView.swift').read_text()
        self.assertIn('SpyderUniversalAuthConfiguration.methods.contains(method)', view)
        self.assertIn('SpyderUniversalAuthConfiguration.nativeDeviceEnabled', view)

    def test_pkce_known_vector(self):
        # RFC 7636 Appendix B: independent interoperability oracle.
        verifier = 'dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk'
        value = base64.urlsafe_b64encode(hashlib.sha256(verifier.encode('ascii')).digest()).rstrip(b'=').decode()
        self.assertEqual(value, 'E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM')
        view = (VIEW/'SpyderUniversalAuthView.swift').read_text()
        self.assertIn('SecRandomCopyBytes', view)
        self.assertIn('SHA256.hash(data: Data(verifier.utf8))', view)
        self.assertIn('prefersEphemeralWebBrowserSession = true', view)

    def test_no_credential_persistence_or_local_unlock(self):
        view = (VIEW/'SpyderUniversalAuthView.swift').read_text()
        transport = (SEC/'SpyderUniversalAuthTransport.swift').read_text()
        for text in (view, transport):
            for bad in ('UserDefaults', '@AppStorage', 'print(', 'WalletVault.', 'savePhrase(', 'finishSetup()', 'restoreStoredAccount(', 'SecItemAdd'):
                self.assertNotIn(bad, text)
        self.assertIn('completionHandler(nil)', transport)
        self.assertIn('URLSessionConfiguration.ephemeral', transport)
        self.assertIn('config.httpCookieStorage = nil', transport)
        self.assertIn('config.urlCredentialStorage = nil', transport)
        self.assertIn('response.url == url', transport)
        self.assertIn('data.count < 32_768', transport)
        self.assertIn('response.mimeType == "application/json"', transport)
        self.assertIn('coordinator.acceptSession(response.session', view)
        self.assertIn('coordinator.cancel()', view)
        self.assertIn('access.identitySessionEpoch', view)

    def test_contract_additive_and_read_only_browser(self):
        old = json.loads((DOC/'openapi.json').read_text())
        new = json.loads((DOC/'openapi-block02.json').read_text())
        for path, item in old['paths'].items():
            self.assertEqual(new['paths'][path], item)
        for name, item in old['components']['schemas'].items():
            self.assertEqual(new['components']['schemas'][name], item)
        schema = new['components']['schemas']['BrowserGrant']
        self.assertEqual(set(schema['properties']['scopes']['items']['enum']), {'profile.read','spaces.read'})
        self.assertFalse(schema['additionalProperties'])
        self.assertEqual(new['servers'], [{'url':'https://id.spyder.ac'}])

    def test_onboarding_keeps_local_ownership_and_genesis(self):
        onboard=(VIEW/'WalletOnboardingView.swift').read_text()
        genesis=(VIEW/'SpiderGenesisView.swift').read_text()
        self.assertIn('if isAddingAccount { welcome } else { universalWelcome }', onboard)
        self.assertIn('let generated = try WalletVault.makeNewPhrase(wordCount: 24)', onboard)
        self.assertIn('access.savePhrase(generated)', onboard)
        self.assertIn('Восстановить по 24 словам', onboard)
        self.assertIn('access.restoreStoredAccount(id)', onboard)
        self.assertIn('needsResumeCheck = true; reset()', genesis)
        choices = onboard.split('private var recoveryChoices:', 1)[1].split('private var storedKeyButton:', 1)[0]
        self.assertIn('if !SpyderUniversalAuthConfiguration.methods.isEmpty', choices)
        self.assertIn('SpyderBrowserAuthMethod.allCases.filter { SpyderUniversalAuthConfiguration.methods.contains($0) }', choices)
        self.assertIn('if case .browser(let method) = action, !SpyderUniversalAuthConfiguration.methods.contains(method) { return }', onboard)
        self.assertIn('if SpyderUniversalAuthConfiguration.methods.contains(method) { authMethod = method }', onboard)
        begin = genesis.split('private func beginIfActive()', 1)[1].split('private func handOffIfReady()', 1)[0]
        self.assertIn('let fresh = !started && !needsResumeCheck', begin)
        self.assertIn('if fresh, let enrollment, enrollment.ticket == ticket', begin)
        self.assertLess(begin.index('label == name, enrollment.consume(for: ticket, name: name)'), begin.index('run(write: true)'))
        self.assertEqual(begin.count('run(write: true)'), 1)
        restore = begin.split('if enrollment.consume(for: ticket, name: nil)', 1)[1]
        self.assertIn('run(write: false, activateExisting: true)', restore)
        self.assertIn('run(write: false)', restore)
        self.assertNotIn('run(write: true)', restore)
        submitted = genesis.split('try await network.submit(', 1)[1].split('try await Task.sleep(', 1)[0]
        self.assertLess(submitted.index('guard current()'), submitted.index('Waiting for confirmation.'))
        self.assertNotIn('completed = 6', submitted)
        self.assertRegex(genesis, r'if !busy \{\s+Button\(sidText\("Настроить восстановление".*showRecovery = true')
        app=(ROOT/'Console/ConsoleApp.swift').read_text()
        self.assertIn('genesisPending == ticket.rootAccountID', app)

    def test_portable_callback_policy(self):
        swift = shutil.which('swiftc')
        if not swift: self.skipTest('Swift compiler unavailable')
        with tempfile.TemporaryDirectory() as tmp:
            exe = Path(tmp)/'auth'
            subprocess.run([swift, '-swift-version','5', '-warnings-as-errors',
                str(SEC/'SpyderBrowserAuthPolicy.swift'),str(ROOT/'ci/tests/universal_auth_block02_driver.swift'),
                '-o',str(exe)],check=True,timeout=60)
            self.assertIn('PASS: 23 browser authorization policy scenarios',subprocess.check_output([str(exe)],text=True,timeout=10))
