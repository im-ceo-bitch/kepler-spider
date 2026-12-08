"""Portable tests of production media policy. Vision/PDFKit/SwiftUI require Apple SDK."""
from pathlib import Path
import shutil, subprocess, tempfile, unittest
ROOT = Path(__file__).resolve().parents[2]
B = ROOT/'Console/Features/SpyderID'
class MediaBatch(unittest.TestCase):
    def test_policy(self):
        swift = shutil.which('swiftc')
        if not swift: self.skipTest('Swift unavailable')
        with tempfile.TemporaryDirectory() as tmp:
            tmp = Path(tmp)
            models = (ROOT/'Shared/SpyderID/SpyderIDModels.swift').read_text()
            types = models[models.index('enum SpyderIDKind:'):models.index('struct SpyderIDPayload:')]
            fixture = tmp/'Models.swift'
            fixture.write_text('import Foundation\n'+types+'\nstruct SpyderIDPasskey: Codable, Equatable {}\nenum SpyderIDFailure: Error { case conflict }\nfunc sidText(_ ru: String, _ en: String) -> String { en }\n')
            exe = tmp/'media'
            sources = ['SpyderPassLanguage.swift','SpyderPassChatCapture.swift','SpyderPassIntelligencePolicy.swift','SpyderPassMediaBatch.swift']
            subprocess.run([swift,'-swift-version','5',str(fixture),*[str(B/f) for f in sources],str(ROOT/'ci/tests/spyder_pass_media_batch_driver.swift'),'-o',str(exe)],check=True,timeout=60)
            output = subprocess.check_output([str(exe)],text=True,timeout=20)
            print(output.strip()); self.assertIn('PASS 56 media batch scenarios',output)
    def test_wiring_and_transaction(self):
        view = (B/'SpyderVaultChatView.swift').read_text(); store = (B/'SpyderIDStore.swift').read_text(); media = (B/'SpyderPassMediaIntelligence.swift').read_text()
        block = view.split('private func processMedia(',1)[1].split('private func matchingAccount',1)[0]
        for token in ['PassMediaIntelligence.inspect','jobID == job','store.passSession == session','Task.checkCancellation()','store.savePassMediaBatch','clearMediaProposal(); consumed()']:
            self.assertIn(token,block)
        self.assertNotIn('sendCloud',block); self.assertNotIn('client.request',block)
        transaction = store.split('func savePassMediaBatch',1)[1].split('func delete',1)[0]
        self.assertEqual(transaction.count('SpyderIDRepository.mutate'),1)
        self.assertIn('PassMediaBatch.merge',transaction)
        for token in ['VNDetectBarcodesRequest','min(pdf.pageCount, 10)','worker.cancel()','requiresOnDeviceRecognition']:
            self.assertIn(token,media+(B/'SpyderPassVideoSpeech.swift').read_text())
        self.assertNotIn('URLSession',media)
        self.assertIn('stopJob(); clearProposal(); clearMediaProposal()',view)
        self.assertIn('mediaDrafts.isEmpty',view)
        composer = (ROOT/'Packages/NativeComposerKit/Sources/NativeComposerKit/Composer.swift').read_text()
        self.assertIn('configuration.inputLocked', composer)
        self.assertIn('if configuration.privateInput { importTask?.cancel()', composer)
if __name__ == '__main__': unittest.main()
