"""Approved UI/UX 3.0 source contracts; not a substitute for SwiftUI rendering tests."""
from pathlib import Path
import unittest
ROOT=Path(__file__).resolve().parents[2]
def read(p): return (ROOT/p).read_text()
class UIUX3Tests(unittest.TestCase):
    def test_wallet_carousel_requires_explicit_activation(self):
        s=read('Console/Features/Wallet/WalletProductViews.swift').split('struct WalletAssetMark')[0]
        self.assertIn('Button { previewID = account.id }',s)
        self.assertIn('SpyderPreviewCarousel(previewID: $previewID)',s)
        shared=read('Console/Design/SpyderNativeExperience.swift')
        self.assertIn('.scrollPosition(id: $previewID)',shared)
        self.assertNotIn('switchAccount',shared)
        self.assertIn('Button("Выбрать: " + account.name)',s)
        for token in ('access.switchAccount(account.id)','chains.selectAccount(account.id)','assets.resetForAccountChange()','history.clear()','chains.verifiedWalletID == access.activeWalletID','SpyderWalletIdentityContent()'):
            self.assertIn(token,s)
        self.assertNotIn('SpyderWalletIdentityContent().id(access.activeWalletID)', s)
    def test_identity_auth_and_lifecycle_preserved(self):
        s=read('Console/Features/SpyderID/SpyderUnifiedIdentityView.swift')
        for token in ('SpyderPersonalSetup.shared.prepare(accounts: wallet.accounts.map(\\.id), context: context)', 'prepared.binding.identityID', 'guard wallet.unlocked, phase == .active', 'context.invalidate()','guard wallet.unlocked','if value == .background { reset() }','if !value { reset() }','.onDisappear { reset() }'):
            self.assertIn(token,s)
        self.assertNotIn('SpyderSeedRecovery.withWallet(wallet.activeWalletID)', s)
        setup=read('Console/Features/SpyderID/SpyderPersonalSetup.swift')
        for token in ('SpyderIDRepository.authenticate(context: context)', 'SpyderPersonalBinding.candidates(accounts: accounts, saved: saved', 'PersonalIdentity.identityID(phrase)', 'guard certificate.identityID == id', 'bindOwner(binding.identityID, key: key)', 'binding.persist()'):
            self.assertIn(token,setup)
    def test_cards_are_server_backed_sandbox_cards(self):
        s=read('Console/SpyderPay/SpyderPayHomeView.swift')
        for x in ('model.bankDirectory','ForEach(directory.cards)','model.bankBalances[card.id]','model.accountsFresh','Баланс недоступен','if !model.configured {unconfigured}','Sandbox · привязана'):
            self.assertIn(x,s)
        self.assertNotIn('cardsEntry(onCards)',read('Console/Features/Wallet/WalletHomeView.swift'))
    def test_avatar_gallery_reuses_real_renderer(self):
        s=read('Console/Features/Settings/SpyderPersonaStyleView.swift')
        for token in ('SpyderAvatarMotion.allCases','SpyderSignalAccent.allCases','SpyderPersonaRingStyle.allCases','SpyderProfileAvatarView','animate: false','await chat.savePersonaStyle'):
            self.assertIn(token,s)
    def test_receive_and_swap_not_reimplemented(self):
        s=read('Console/Features/Wallet/WalletTransferView.swift')
        self.assertIn('chains.verifiedWalletID == access.activeWalletID',s)
        self.assertIn('if acknowledged {',s)
        s=read('Console/Features/Wallet/WalletNetworkPortfolioView.swift')
        self.assertIn('invalidateQuote()\n                        let old = source',s)
        self.assertIn('No transaction is signed or sent.',s)
        self.assertIn('quote.isFresh(now: context.date)',s)
if __name__=='__main__': unittest.main()
