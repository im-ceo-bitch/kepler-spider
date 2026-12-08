"""Block 04 policy executable and source integration guards (not iOS runtime)."""
from pathlib import Path
import shutil, subprocess, tempfile, unittest
ROOT = Path(__file__).resolve().parents[2]
def read(p): return (ROOT / p).read_text()
class VaultV2Tests(unittest.TestCase):
    def test_edit_and_search_model(self):
        swift = shutil.which('swiftc')
        if not swift: self.skipTest('Swift compiler unavailable')
        with tempfile.TemporaryDirectory() as tmp:
            binary = Path(tmp) / 'vault'
            subprocess.run([swift, '-swift-version', '5', str(ROOT/'Console/Features/SpyderID/SpyderVaultPresentationModel.swift'), str(ROOT/'ci/tests/spyder_vault_v2_driver.swift'), '-o', str(binary)], check=True, timeout=60)
            result = subprocess.run([str(binary)], capture_output=True, text=True, timeout=15)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertIn('PASS Vault 2.0', result.stdout)
    def test_shared_record_page_and_authentication(self):
        base='Console/Features/SpyderID/'
        vault=read(base+'SpyderIDVisualPreview.swift'); chat=read(base+'SpyderVaultChatView.swift'); store=read(base+'SpyderIDStore.swift')
        self.assertIn('NavigationLink(value: SIDVaultRoute.record(item.id))',vault)
        card=read(base+'SpyderPassInteractiveResponse.swift')
        self.assertIn('PassVaultResponseCard(id: id, compact: compact)',chat)
        self.assertIn('NavigationLink(value: SIDVaultRoute.record(id))',card)
        self.assertIn('store.records.first { $0.id == id }',card)
        self.assertIn('try await store.authorizeSensitiveAccess()',card)
        self.assertIn('current.modified == expected',card)
        for token in ('authorize(.reveal)','authorize(.copy)','authorize(.edit)','try await store.authorizeSensitiveAccess()','current.modified == expected','accessTask?.cancel()','.localOnly: true'):
            self.assertIn(token,vault)
        # Passwords can be read for the local privacy deny-list, never to construct cloud input.
        cloud=chat.split('private func sendCloud(',1)[1].split('private func processNote(',1)[0]
        self.assertNotIn('item.password',cloud)
        self.assertIn('PassCloudPrivacy.permits(input, secrets: secrets)',cloud)
        self.assertIn('PassChatPlan.prompt(input: input, context: context',cloud)
        self.assertNotIn('URLSession',chat)
        self.assertIn('guard unlocked, token == generation, !Task.isCancelled',store)
        self.assertIn('SpyderVaultEditPolicy.permits',store)
        self.assertIn('replacingExisting: true',vault)
    def test_identity_routes_and_truthful_network_states(self):
        root=read('Console/WalletRootView.swift'); hub=read('Console/Features/Settings/SpyderIdentityHubView.swift'); identity=read('Console/Features/SpyderID/SpyderUnifiedIdentityView.swift')
        self.assertIn('SpyderIdentityHubView(onOpenVault: { selectedTab = .vault }, onOpenCards:',root)
        self.assertIn('NavigationLink { SpyderIdentityPrivacyView().toolbar(.hidden, for: .tabBar) }',hub)
        self.assertIn('independent keys',hub)
        enrollment=read('Console/Features/SpyderID/SpyderPersonalEnrollmentView.swift')
        self.assertIn('NavigationLink { SpyderPersonalEnrollmentView()',hub)
        self.assertNotIn('SpyderAuthPreviewView',hub)
        self.assertIn('SpyderPersonalSetup.shared.prepare',enrollment)
        self.assertIn('PersonalIdentityStore.enroll',read('Console/Features/SpyderID/SpyderPersonalSetup.swift'))
        self.assertIn('сетевое восстановление ещё не подключено',enrollment)
        self.assertNotIn('URLSession',enrollment)
        self.assertIn('Storage network is not live yet',identity)
        self.assertNotIn('URLSession',identity)
