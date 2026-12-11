"""Source contracts for block 03. These checks do not replace a real Apple SDK build."""
from pathlib import Path
import unittest
ROOT = Path(__file__).resolve().parents[2]
def read(path): return (ROOT / path).read_text(encoding='utf-8')
class NativeExperienceBlock03Tests(unittest.TestCase):
    def test_shared_carousel_only_previews_and_supports_dynamic_type(self):
        design = read('Console/Design/SpyderNativeExperience.swift')
        carousel = design.split('struct SpyderPreviewCarousel', 1)[1].split('struct SpyderPreviewCardWidth', 1)[0]
        for token in ('dynamicTypeSize.isAccessibilitySize', 'VStack(spacing: 12)', '.scrollTargetBehavior(.viewAligned)', '.scrollPosition(id: $previewID)'):
            self.assertIn(token, carousel)
        self.assertNotIn('switchAccount', carousel)
        self.assertNotIn('activatePersona', carousel)
        wallet = read('Console/Features/Wallet/WalletProductViews.swift')
        personas = read('Console/Features/Settings/SpyderPersonasView.swift')
        for view in (wallet, personas):
            self.assertIn('SpyderPreviewCarousel(previewID: $previewID)', view)
            self.assertIn('.modifier(SpyderPreviewCardWidth())', view)
        switch = wallet.split('Button("Выбрать: " + account.name)', 1)[1].split('Text("Карточка в предпросмотре.', 1)[0]
        self.assertIn('guard access.unlocked else { return }', switch)
        self.assertLess(switch.index('assets.resetForAccountChange()'), switch.index('access.switchAccount(account.id)'))
        self.assertIn('await chat.activatePersona(id)', personas)
    def test_identity_has_distinct_management_and_security_routes(self):
        hub = read('Console/Features/Settings/SpyderIdentityHubView.swift')
        settings = read('Console/Features/Settings/WalletSettingsView.swift')
        self.assertIn('Section("Кошельки и личности")', hub)
        self.assertIn('WalletAccountsView(embedded: true)', hub)
        self.assertIn('SpyderPersonasView()', hub)
        self.assertIn('independent keys', hub)
        self.assertIn('diameter: 108', hub)
        self.assertIn('SpyderNativeControlGroup(spacing: 8)', hub)
        for token in ('WalletSecurityCenterView(showsRecoveryLink: false)', 'WalletSettingsView(centerSecurityOnly: true)', 'Button(action: onOpenCards)', 'if identitySections == nil'):
            self.assertIn(token, settings)
    def test_vault_search_lock_and_existing_passkey_catalog(self):
        vault = read('Console/Features/SpyderID/SpyderIDVisualPreview.swift')
        design = read('Console/Design/SpyderNativeExperience.swift')
        self.assertIn('struct SpyderVaultSearchField: View', design)
        self.assertNotIn('content.searchable(', design)
        self.assertEqual(vault.count('SpyderVaultSearchField(query: $query'), 2)
        for token in ('Button { reset() }', 'case .passkeys:', '$0.passkey != nil', 'store.unlocked && !passkeysOnly', 'store.lock()', 'query = ""', 'try await store.authorizeSensitiveAccess()', 'if phase == .background { reset() }'):
            self.assertIn(token, vault)
        self.assertIn('Creation through the system extension is currently unavailable.', vault)
        self.assertIn('SIDRecordView(id: id).environmentObject(store)', vault)
    def test_native_sheet_chrome_and_recovery_still_use_existing_actions(self):
        wallet = read('Console/Features/Wallet/WalletHomeView.swift')
        send = read('Console/Features/Wallet/WalletSendFlowView.swift')
        onboarding = read('Console/Features/Onboarding/WalletOnboardingView.swift')
        fiat = read('Console/SpyderPay/SpyderPayHomeView.swift')
        self.assertIn('.spyderNativeSheetChrome()', wallet)
        self.assertIn('.spyderNativeSheetChrome()', send)
        self.assertIn('Button("Подтвердить через Face ID / код") { sendUSDT() }', send)
        self.assertIn('pageVisible && scenePhase == .active && access.unlocked', send)
        self.assertIn('WalletVault.canonicalPhrase(phrase)', onboarding)
        self.assertIn('if !isAddingAccount', onboarding)
        self.assertIn('model.pay()', fiat)
        self.assertIn('Управление картами и привязка', fiat)
        self.assertIn('.spyderControlGlass()', fiat)
        self.assertIn('.disabled(!model.paymentReady)', fiat)
if __name__ == '__main__': unittest.main()
