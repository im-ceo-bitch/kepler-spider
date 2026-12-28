"""Native Originals / wire compatibility regression checks. Xcode build is still required."""
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
ORIGINALS = ROOT / 'Console/Features/Chats/SpyderOriginals.swift'
CHAT = ROOT / 'Console/Features/Chats/ChatDetailView.swift'
SERVICE = ROOT / 'Console/ChatLive/SpyderChatService.swift'


class SpyderOriginalsTests(unittest.TestCase):
    def test_absent_originals_not_referenced_by_compiled_sources(self):
        if ORIGINALS.exists():
            self.skipTest("Codec included, use dedicated codec checks")
        for source in (ROOT / "Console").rglob("*.swift"):
            self.assertNotIn("SpyderOriginalsPicker(", source.read_text())
            self.assertNotIn("SpyderOriginalView(", source.read_text())

    @unittest.skipUnless(ORIGINALS.exists(), "Originals codec excluded from Messenger")
    def test_eight_unique_serialized_originals_and_no_remote_assets(self):
        text = ORIGINALS.read_text()
        self.assertIn('case watcher, blink, threat, webDrop, crawl, phantom, webCast, retreat', text)
        self.assertIn('spyder:originals:v1:', text)
        self.assertIn('return Self(rawValue: String(message.dropFirst(prefix.count)))', text)
        self.assertNotIn('URLSession', text)
        self.assertNotIn('WKWebView', text)
        self.assertIn('import SceneKit', text)
        self.assertIn('!reduceMotion', text)
        self.assertIn('isLowPowerModeEnabled', text)
        self.assertIn('view.isPlaying = false', text)

    def test_stickers_disabled_while_encrypted_message_path_remains(self):
        chat = CHAT.read_text()
        service = SERVICE.read_text()
        self.assertNotIn('SpyderOriginalsPicker(', chat)
        self.assertNotIn('SpyderOriginalView(', chat)
        self.assertIn('await chat.sendMessage(to: contact.id, text: text, clientID: id, requiredEpoch: epoch, replyTo: reply, persistDraft: true)', chat)
        self.assertIn('try await backend.send(peer: peer, text: clean, clientID: clientID)', service)
        self.assertIn('try await native.sendReply(peer: peer, text: clean, reply: replyTo, clientID: clientID)', service)
        self.assertNotIn('SpyderPaymentEnvelope.preview(text)', service)
        cutover = (SERVICE.parent / 'SpyderMessengerCutoverPolicy.swift').read_text()
        self.assertIn('static var candidate: Bool { true }', cutover)
        self.assertIn('throw Failure.legacyDisabled', cutover)
        project = (ROOT / 'project.yml').read_text()
        self.assertNotIn('package: SpyderPayKit', project)
        if ORIGINALS.exists():
            self.assertIn('Features/Chats/SpyderOriginals.swift', project)
            self.assertIn('excludes:', project)

    @unittest.skipUnless(ORIGINALS.exists(), "Originals codec excluded from Messenger")
    def test_wire_codec_compiles_and_rejects_unknown_or_partial_codes(self):
        if not shutil.which('swiftc'):
            self.skipTest('Swift compiler not available')
        source = ORIGINALS.read_text().split('enum SpyderOriginal:', 1)[1].split('/// GPU-rendered', 1)[0]
        with tempfile.TemporaryDirectory(prefix='spyder-originals-codec-') as tmp:
            swift = Path(tmp) / 'main.swift'
            swift.write_text('''import Foundation
            enum SpyderOriginal:''' + source + '''
            assert(SpyderOriginal.allCases.count == 8)
            for item in SpyderOriginal.allCases {
                assert(SpyderOriginal.decode(item.payload) == item)
            }
            assert(SpyderOriginal.decode("spyder:originals:v1:unknown") == nil)
            assert(SpyderOriginal.decode("spyder:originals:v1:watcher more") == nil)
            assert(SpyderOriginal.decode("Spyder Originals") == nil)
            assert(SpyderOriginal.decode("spyder:originals:v2:watcher") == nil)
            print("Wire codec OK")
            ''')
            exe = Path(tmp) / 'codec'
            build = subprocess.run(['swiftc', str(swift), '-o', str(exe)], capture_output=True, text=True, timeout=90)
            self.assertEqual(build.returncode, 0, build.stderr)
            check = subprocess.run([str(exe)], capture_output=True, text=True, timeout=20)
            self.assertEqual(check.returncode, 0, check.stderr)
            self.assertIn('Wire codec OK', check.stdout)


if __name__ == '__main__':
    unittest.main()
