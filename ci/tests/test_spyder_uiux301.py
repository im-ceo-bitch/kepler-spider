"""Targeted source guards for the 3.0.1 layout hotfix; no iOS runtime claim."""
from pathlib import Path
import unittest
ROOT=Path(__file__).resolve().parents[2]
def source(path): return (ROOT/path).read_text()
class HotfixTests(unittest.TestCase):
    def test_real_native_titles_not_toolbar_buttons(self):
        for path, fragment in [('Console/WalletRootView.swift','.navigationTitle("Кошелёк")'),('Console/Features/Chats/ChatsHomeView.swift','archived ? "Архив" : "Чаты"'),('Console/Features/Settings/WalletSettingsView.swift','"Настройки кошелька" : "Spyder ID"'),('Console/Features/SpyderID/SpyderIDVisualPreview.swift','tabRoot ? "Vault" : "Private Vault"')]:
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
        self.assertIn('SIDPage {\n                if store.unlocked',s)
        self.assertNotIn('vault.searchable',s)
        self.assertIn('SpyderVaultSearchField(query: $query',s)
        self.assertNotIn('.searchable(',s)
        self.assertIn('struct SpyderVaultSearchField: View',source('Console/Design/SpyderNativeExperience.swift'))
        self.assertIn('let accounts = wallet.accounts.map(\\.id)',s)
        self.assertIn('unlockJob = Task { await store.unlock(accounts: accounts) }',s)
        self.assertIn('unlockJob?.cancel()',s)
        self.assertIn('.privacySensitive().modifier(SIDPrivacyShield())',s)
        self.assertIn('if phase == .background { reset() }',s)
        self.assertIn('.onDisappear { unlockJob?.cancel(); unlockJob = nil; store.lock() }',s)
        store=source('Console/Features/SpyderID/SpyderIDStore.swift')
        for x in ('SpyderPersonalSetup.shared.prepare(accounts: accounts, context: auth)', 'withTaskCancellationHandler', 'onCancel: { auth.invalidate() }', 'guard token == generation, !Task.isCancelled else { return }'):
            self.assertIn(x,store)
        setup=source('Console/Features/SpyderID/SpyderPersonalSetup.swift')
        for x in ('try await SpyderIDRepository.authenticate(context: context)', 'try SpyderIDRepository.key(context: context, allowCreate: true)', 'try SpyderIDRepository.initialize(context: context, key: key)', 'try SpyderIDRepository.bindOwner(binding.identityID, key: key)'):
            self.assertIn(x,setup)
        self.assertLess(setup.index('try await SpyderIDRepository.authenticate(context: context)'),setup.index('try SpyderIDRepository.key(context: context, allowCreate: true)'))
if __name__=='__main__': unittest.main()
