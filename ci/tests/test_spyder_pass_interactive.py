from pathlib import Path
import re
import shutil
import subprocess
import tempfile
import unittest
ROOT = Path(__file__).resolve().parents[2]
BASE = ROOT / 'Console/Features/SpyderID'

class PassInteractive(unittest.TestCase):
    def test_native_contract_and_logo_policy(self):
        swift = shutil.which('swiftc')
        if not swift:
            self.skipTest('Swift unavailable')
        with tempfile.TemporaryDirectory() as tmp:
            exe = Path(tmp) / 'interactive'
            sources = ['SpyderPassChatGPTClient.swift', 'SpyderPassChatPlan.swift', 'SpyderPassChatHistory.swift', 'SpyderPassLogoPolicy.swift']
            subprocess.run([swift, '-swift-version', '5', *[str(BASE / s) for s in sources], str(ROOT / 'ci/tests/spyder_pass_interactive_driver.swift'), '-o', str(exe)], check=True, timeout=45)
            output = subprocess.check_output([str(exe)], text=True, timeout=15)
            self.assertRegex(output, r'PASS \d+ interactive response and logo policy scenarios')
            print(output.strip())

    def test_wiring_and_security(self):
        chat = (BASE / 'SpyderVaultChatView.swift').read_text()
        store = (BASE / 'SpyderIDStore.swift').read_text()
        view = (BASE / 'SpyderPassInteractiveResponse.swift').read_text()
        fetch = (BASE / 'SpyderPassLogoFetch.swift').read_text()
        self.assertIn('card: plan.card', chat)
        self.assertIn('presentation: plan.presentation', chat)
        self.assertIn('store.requestPassLogo(brand)', chat)
        self.assertIn('store.records.first', chat)
        self.assertIn('try await store.authorizeSensitiveAccess()', view)
        self.assertIn('current.modified == expected', view)
        self.assertIn('store.passSession == session', view)
        self.assertIn('.localOnly: true', view)
        self.assertIn('revealed = false', view)
        self.assertIn('AES.GCM.seal(data, using: key, authenticating: self.passLogoAAD)', store)
        self.assertIn('AES.GCM.open(AES.GCM.SealedBox(combined: Data(contentsOf: url)), using: key, authenticating: passLogoAAD)', store)
        self.assertIn('cancelPassLogoDownloads(); passLogos = [:]', store)
        self.assertIn('passLogoJobs.count >= 3', store)
        self.assertIn('completionHandler(nil)', fetch)
        self.assertIn('config.httpShouldSetCookies = false', fetch)
        self.assertIn('PassBrand.registered(id)', fetch)
        self.assertIn('CGImageDestinationFinalize', fetch)
        self.assertIn('PassBrand.maxDownload', fetch)
        self.assertNotIn('record.', fetch)
        self.assertNotIn('WebView', view)

if __name__ == '__main__': unittest.main()
