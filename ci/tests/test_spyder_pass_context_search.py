"""Portable behavior tests of the production search code. Apple UI/crypto/embedding require Xcode."""
from pathlib import Path
import shutil, subprocess, tempfile, unittest
ROOT = Path(__file__).resolve().parents[2]
B = ROOT / 'Console/Features/SpyderID'
class ContextSearch(unittest.TestCase):
    def test_search_and_context(self):
        swift = shutil.which('swiftc')
        if not swift: self.skipTest('Swift unavailable')
        with tempfile.TemporaryDirectory() as tmp:
            tmp = Path(tmp)
            # Compile the actual model declaration; only the Apple-dependent passkey
            # type and unrelated repository APIs are replaced by a minimal fixture.
            models = (ROOT/'Shared/SpyderID/SpyderIDModels.swift').read_text()
            types = models[models.index('enum SpyderIDKind:'):models.index('struct SpyderIDPayload:')]
            host_source = (ROOT/'Shared/SpyderID/SpyderIDRepository.swift').read_text()
            host = host_source[host_source.index('    static func host('):]
            host = host[:host.index('\n    }')+6]
            fixture = tmp/'Models.swift'
            fixture.write_text('import Foundation\n' + types + '\nstruct SpyderIDPasskey: Codable, Equatable { var relyingParty: String }\nfunc sidText(_ ru: String, _ en: String) -> String { en }\nenum SpyderIDRepository {\n'+host+'\n}\n')
            exe = tmp/'search'
            sources = ['SpyderPassLanguage.swift','SpyderPassSearch.swift','SpyderPassChatCapture.swift','SpyderPassIntelligencePolicy.swift','SpyderPassContextSearch.swift','SpyderPassChatGPTClient.swift','SpyderPassChatPlan.swift','SpyderPassChatHistory.swift']
            subprocess.run([swift,'-swift-version','5',str(fixture),*[str(B/f) for f in sources],str(ROOT/'ci/tests/spyder_pass_context_search_driver.swift'),'-o',str(exe)],check=True,timeout=60)
            output = subprocess.check_output([str(exe)], text=True, timeout=20)
            self.assertIn('PASS 51 context search scenarios',output)
            print(output.strip())
    def test_chat_wiring(self):
        s = (B/'SpyderVaultChatView.swift').read_text()
        for text in ['PassContextSearch.followUp(text)', 'turns.last?.records ?? []', 'PassContextSearch.scopedRecords', 'allowRewrite: reviewed', 'plan.action != .search', 'ChatGPT unavailable. Searched on device.', 'Item unavailable']:
            self.assertIn(text,s)
        p = (B/'SpyderPassContextSearch.swift').read_text()
        self.assertNotIn('URLSession',p)
        self.assertNotIn('record.password',p)
        self.assertNotIn('record.note',p)
if __name__ == '__main__': unittest.main()
