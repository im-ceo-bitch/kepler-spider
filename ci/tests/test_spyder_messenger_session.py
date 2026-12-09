import unittest
from pathlib import Path
ROOT = Path(__file__).resolve().parents[2]
def source(p): return (ROOT/p).read_text()
class MessengerSessionTests(unittest.TestCase):
    def test_same_candidate_root(self):
        for name in ['Console/WalletRootView.swift','Console/Features/Onboarding/SpyderIdentityOnlyRootView.swift']:
            self.assertIn('if SpyderMessengerCutoverPolicy.candidate {',source(name))
            self.assertIn('SpyderCandidateChatsRoot(isActive:',source(name))
        root=source('Console/Features/Chats/SpyderCandidateChatsRoot.swift')
        for token in ['access.identityTicket?.identityID == chat.activePersonaID','SpyderMessengerSessionPolicy.permits','knownPeers: Set(chat.contacts.map(\\.id))','chat.inviteUsername(name, expectedIdentity: person.id)','ChatDetailView(contact: contact','chat.candidateChanges()','if !value { reset() }','connection?.cancel()','WalletTheme','SpyderActionButtonStyle']:
            self.assertIn(token,root)
        for token in ['WalletTouchView(', 'SpyderInvitePage(', 'SpyderChatPaymentView(', 'SpyderConversationSession(', 'registerIdentity(']:
            self.assertNotIn(token,root)
    def test_startup_after_proof_and_retry(self):
        app=source('Console/ConsoleApp.swift'); start=app.index('try await SpyderMessengerStartup.activate')
        self.assertIn('retry: spyderChat.candidateStartupAttempt',app)
        self.assertLess(start,app.index('spyderChat.resumeDecryption()',start))
        self.assertLess(app.index('spyderChat.resumeDecryption()',start),app.index('await spyderChat.refresh()',start))
        self.assertIn('if !SpyderMessengerCutoverPolicy.candidate { await transfers.announce(chat: spyderChat) }',app)
    def test_stale_refresh_and_send(self):
        store=source('Console/ChatLive/SpyderChatService.swift'); detail=source('Console/Features/Chats/ChatDetailView.swift')
        for token in ['candidateRefreshToken = nil; refreshing = false','candidateRefreshToken == token','epoch == cacheEpoch, candidateRefreshToken == token','guard decryptionAllowed, !refreshing','guard candidateCurrent(epoch, owner), !Task.isCancelled else { return false }','guard !usesCandidateEvents, pushEnabled']:
            self.assertIn(token,store)
        for token in ['candidateDraft.identifier(for: text)','requiredEpoch: epoch','guard !chat.usesCandidateEvents else { return }','if chat.usesCandidateEvents {\n                    Text(message.verified ? message.text','if !chat.usesCandidateEvents { Menu {']:
            self.assertIn(token,detail)
        self.assertIn('try SpyderMessengerCutoverPolicy.requireLegacy()',store)
if __name__=='__main__': unittest.main()
