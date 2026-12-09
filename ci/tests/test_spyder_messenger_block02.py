"""Block 02: executable Foundation checks and static UI/transport boundaries.
The SwiftUI layout and Apple SDK build are not tested by these checks.
"""
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]

def read(path):
    return (ROOT / path).read_text(encoding='utf-8')

class MessengerBlock02(unittest.TestCase):
    @unittest.skipUnless(shutil.which('swiftc'), 'Swift compiler unavailable')
    def test_foundation_logic_executes(self):
        with tempfile.TemporaryDirectory() as temp:
            binary = Path(temp) / 'messenger-tests'
            subprocess.run(['swiftc', str(ROOT / 'Console/Features/Chats/SpyderMessengerFolders.swift'),
                            str(ROOT / 'ci/tests/spyder_messenger_block02_driver.swift'), '-o', str(binary)],
                           check=True, timeout=90, capture_output=True, text=True)
            run = subprocess.run([str(binary)], check=True, timeout=30, capture_output=True, text=True)
            self.assertIn('36 executable Foundation assertions passed', run.stdout)

    def test_folders_use_real_inbox_and_scoped_storage(self):
        inbox = read('Console/Features/Chats/ChatsHomeView.swift')
        folders = read('Console/Features/Chats/SpyderMessengerFolders.swift')
        editor = read('Console/Features/Chats/SpyderMessengerFolderEditor.swift')
        for token in ('filter.includes(peer: item.id', 'SpyderMessengerFolderEditor(', 'expectedScope == folderScope',
                      'folderScope == SpyderMessengerFolderStore.key', 'scenePhase == .active',
                      'showHidden || !item.preferences.hidden', 'stride(from: 0, to: ids.count, by: 100)'):
            self.assertIn(token, inbox)
        self.assertIn('folders.allSatisfy', folders)
        self.assertIn('Папки не синхронизируются', editor)

    def test_search_is_local_verified_and_has_no_background_web_fetch(self):
        detail = read('Console/Features/Chats/ChatDetailView.swift')
        history = read('Console/Features/Chats/SpyderMessengerHistoryView.swift')
        self.assertIn('!showingSecurity && !showingSearch', detail)
        self.assertIn('proxy.scrollTo(target, anchor: .center)', detail)
        self.assertIn('atBottom || sending', detail)
        self.assertIn('SpyderMessengerTimeline.day', detail)
        self.assertIn('owner == chat.activePersonaID && server == chat.serverAddress', history)
        self.assertIn('filter { $0.verified && (chat.usesCandidateEvents || !$0.text.hasPrefix(SpyderChatReaction.prefix)) }', history)
        self.assertIn('guard currentScope else { return [] }', history)
        self.assertIn('guard !message.text.hasPrefix("spyder:")', history)
        self.assertIn('Открыть внешний сайт?', history)
        self.assertIn('if currentScope && SpyderMessengerTimeline.isWebLink(url) { openURL(url) }', history)
        self.assertNotIn('URLSession', history)
        self.assertNotIn('UserDefaults', history)

    def test_payments_and_identity_use_existing_routes(self):
        detail = read('Console/Features/Chats/ChatDetailView.swift')
        session = read('Console/Features/Chats/SpyderConversationSession.swift')
        profile = read('Console/Features/Chats/SpyderContactProfilePage.swift')
        for token in ('SpyderChatPaymentView(contact: contact', 'transfer.matches(messages: messages',
                      'await chat.sendMessage(to: contact.id, text: text, clientID: id, requiredEpoch: epoch)', 'SpyderReadViewport.visibleIDs',
                      'chat.selectChatPersona(id, peer: contact)', 'SpyderNativeComposer'):
            self.assertIn(token, detail)
        self.assertIn('externalPaymentRequest: $paymentRequested', session)
        self.assertIn('isVisible: !showingContact', session)
        self.assertIn('onStartPayment: { paymentRequested = true; showingContact = false }', session)
        self.assertIn('action: onStartPayment', profile)
        self.assertIn('session.clearDecryptedCache()', session)

    def test_local_reactions_are_not_wire_messages(self):
        detail = read('Console/Features/Chats/ChatDetailView.swift')
        self.assertIn('SpyderLocalChatReactions.toggle', detail)
        self.assertIn('Только у вас', detail)
        self.assertIn('Собеседник её не видит', detail)
        self.assertIn('message.verified && !message.text.hasPrefix("spyder:")', detail)
        self.assertNotIn('sendReaction(', detail)
        self.assertNotIn('sendMessage(to: contact.id, text: emoji)', detail)

    def test_no_call_story_or_fake_media_entrypoints(self):
        active = ['ChatsHomeView.swift', 'ChatDetailView.swift', 'SpyderContactProfilePage.swift',
                  'SpyderMessengerHistoryView.swift', 'SpyderMessengerFolderEditor.swift']
        for file in active:
            code = read('Console/Features/Chats/' + file)
            for token in ('TelegramCallsUI', 'VoiceChatController', 'StoriesScreen', 'sendAudio(', 'sendVideo(', 'sendSticker('):
                self.assertNotIn(token, code)
        self.assertIn('cleanDraft.count <= 2000 && cleanDraft.utf8.count <= 10000', read('Console/Features/Chats/ChatDetailView.swift'))

if __name__ == '__main__':
    unittest.main()
