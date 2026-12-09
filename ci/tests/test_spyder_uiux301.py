"""Targeted source guards for the 3.0.1 layout hotfix; no iOS runtime claim."""
from pathlib import Path
import unittest
ROOT=Path(__file__).resolve().parents[2]
def source(path): return (ROOT/path).read_text()
class HotfixTests(unittest.TestCase):
    def test_root_titles_share_horizontal_header(self):
        for path, fragment in [('Console/WalletRootView.swift','SpyderRootHeader(title: "Wallet"'),('Console/Features/Chats/ChatsHomeView.swift','SpyderRootHeader(title: "Chats"'),('Console/Features/Settings/WalletSettingsView.swift','SpyderRootHeader(title: "Spider ID"'),('Console/Features/SpyderID/SpyderIDVisualPreview.swift','SpyderRootHeader(title: "Spider Pass"')]:
            s=source(path); self.assertIn(fragment,s); self.assertNotIn('SpyderRootTitle(',s)
    def test_identity_compact_buttons(self):
        s=source('Console/Features/Settings/SpyderIdentityHubView.swift')
        actions=s.split('private var shareActions:',1)[1].split('private var noIdentityHint:',1)[0]
        for x in ('HStack(spacing: 8) { shareQR; shareInvite }','VStack(spacing: 8) { shareQR; shareInvite }','Text(title)','Image(systemName: symbol)','frame(minHeight: dynamicTypeSize.isAccessibilitySize ? 64 : 48)','compactAction("Мой QR"','compactAction("Поделиться"','ShareLink(item: SpyderInviteLink.url(code: chat.inviteCode)'):
            self.assertIn(x,actions)
        self.assertNotIn('ViewThatFits',actions); self.assertNotIn('NavigationLink',actions)
        self.assertIn('.navigationDestination(isPresented: $showingQR)',s)
    def test_profile_single_save_and_identity_scope(self):
        s=source('Console/Features/Settings/SpyderIdentityHubView.swift').split('private struct SpyderProfileEditView:',1)[1].split('struct SpyderIdentityQRView:',1)[0]
        for x in ('ScrollView {','.toolbar(.hidden, for: .tabBar)','Сохранить профиль','await chat.updateDisplayName(name)','await chat.updateProfile(bio: newBio, status: newStatus','await chat.claimUsername(handle)','Остальные изменения могли сохраниться','loadedPersona == chat.activePersonaID','if loadedPersona != chat.activePersonaID { load() }'):
            self.assertIn(x,s)
        self.assertGreaterEqual(s.count('guard persona == chat.activePersonaID else { return }'),3)
        self.assertNotIn('Form {',s)
    def test_vault_stable_root_and_search(self):
        s=source('Console/Features/SpyderID/SpyderIDVisualPreview.swift').split('private struct SIDVaultCatalog',1)[0]
        self.assertIn('ZStack {\n            if store.unlocked',s)
        self.assertNotIn('vault.searchable',s)
        self.assertIn('SpyderVaultSearchField(query: $query',s)
        self.assertNotIn('.searchable(',s)
        self.assertIn('struct SpyderVaultSearchField: View',source('Console/Design/SpyderNativeExperience.swift'))
        self.assertIn('ticket = try wallet.passOpenTicket()',s)
        self.assertIn('await store.unlock(accounts: ticket.accounts) { binding in',s)
        self.assertIn('wallet.canPublishPass(ticket, binding: binding, foreground: scenePhase != .background)',s)
        vault=source('Console/Security/WalletVault.swift')
        self.assertIn('guard sessionReady, unlocked else { throw SpyderIDFailure.locked }',vault)
        self.assertIn('ticket.permits(epoch: identitySessionEpoch, authorizedIDs: accounts.map(\\.id)',vault)
        self.assertIn('unlockJob?.cancel()',s)
        self.assertIn('.privacySensitive().modifier(SIDPrivacyShield())',s)
        self.assertIn('if phase == .background { reset() }',s)
        self.assertIn('.onDisappear {\n            unlockJob?.cancel(); unlockJob = nil\n            if !tabRoot || !store.unlocked { store.lock() }', s)
        reset = s.split('private func reset() {', 1)[1].split('}', 1)[0]
        self.assertLess(reset.index('unlockJob?.cancel()'), reset.index('store.lock()'))
        self.assertIn('if phase == .background { reset() }', s)
        self.assertIn('.onChange(of: wallet.unlocked) { _, open in if !open { reset() } }', s)
        store=source('Console/Features/SpyderID/SpyderIDStore.swift')
        for x in ('SpyderPersonalSetup.shared.openForPass(accounts: accounts, context: auth)', 'withTaskCancellationHandler', 'onCancel: { auth.invalidate() }', 'guard token == generation, !Task.isCancelled else { return }'):
            self.assertIn(x,store)
        setup=source('Console/Features/SpyderID/SpyderPersonalSetup.swift')
        for x in ('try await SpyderIDRepository.authenticate(context: context)', 'try SpyderIDRepository.key(context: context, allowCreate: true)', 'try SpyderIDRepository.initialize(context: context, key: key)', 'try SpyderIDRepository.bindOwner(binding.identityID, key: key)'):
            self.assertIn(x,setup)
        self.assertLess(setup.index('try await SpyderIDRepository.authenticate(context: context)'),setup.index('try SpyderIDRepository.key(context: context, allowCreate: true)'))
if __name__=='__main__': unittest.main()
