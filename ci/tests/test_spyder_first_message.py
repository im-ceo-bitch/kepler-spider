"""Run the portable production decisions. UI and device checks are separate."""
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
CHATS = ROOT / 'Console/Features/Chats'
LIVE = ROOT / 'Console/ChatLive'


class FirstMessage(unittest.TestCase):
    @unittest.skipUnless(shutil.which("swiftc"), "Swift unavailable")
    def test_pending_intent_and_report_scope(self):
        with tempfile.TemporaryDirectory() as tmp:
            exe = Path(tmp) / "first-message"
            for language in ('5', '6'):
                subprocess.run(['swiftc', '-j', '1', '-warnings-as-errors', '-swift-version', language,
                                ROOT / 'Console/Security/WalletSessionPolicy.swift',
                                LIVE / 'SpyderMessengerSessionPolicy.swift',
                                LIVE / 'SpyderMessengerCutoverPolicy.swift',
                                CHATS / 'SpyderInviteLink.swift', CHATS / 'SpyderFirstMessagePolicy.swift',
                                ROOT / 'ci/tests/spyder_first_message_driver.swift', '-o', exe],
                               cwd=ROOT, check=True, timeout=90)
                self.assertIn('PASS first send intent', subprocess.check_output([exe], text=True, timeout=10))

    def test_request_preview_is_local_and_inert(self):
        src = (LIVE / 'SpyderNativeWalletBackend.swift').read_text()
        preview = src.split('func requestPreview(', 1)[1].split('func decide(', 1)[0]
        self.assertIn('"history_local"', preview)
        self.assertIn('messageRequests().contains(request)', preview)
        self.assertIn('prefix(500)', preview)
        for op in ['mark_read', 'typing', 'resolve_request', 'fetch_attachment', 'ensure_session']:
            self.assertNotIn(op, preview)
        ui = (CHATS / 'SpyderMessageRequestsView.swift').read_text()
        self.assertIn('Text(verbatim: text)', ui)
        self.assertNotIn('AsyncImage', ui)
        self.assertIn('reconcileSelection()', ui)

    def test_local_composer_precedes_session(self):
        src = (LIVE / 'SpyderNativeWalletBackend.swift').read_text()
        prepare = src.split('func prepareConversation(', 1)[1].split('func establishSession(', 1)[0]
        self.assertNotIn('ensure_session', prepare)
        self.assertNotIn('resolve_request', prepare)
        self.assertIn('pendingRequest', prepare)
        self.assertLess(prepare.index('try await installVerifiedRoute'), prepare.index('try remember('))
        detail = (CHATS / 'ChatDetailView.swift').read_text()
        for gate in ('intent.matches(owner:', 'visible: readable', 'connectionScope == scope',
                     'pendingSend = nil', 'connection = .failed', 'flushDraft()', 'persistDraft: true'):
            self.assertIn(gate, detail)
        forward = detail.split('private func forward(', 1)[1].split('private func stopTyping', 1)[0]
        self.assertLess(forward.index('establishCandidateSession'), forward.index('chat.sendMessage('))
