"""Final integration checks. These are static guards, not iOS device tests."""
from pathlib import Path
import unittest

ROOT = Path(__file__).resolve().parents[2]
def read(path): return (ROOT / path).read_text()

class SpyderReleaseAudit(unittest.TestCase):
    def test_recovery_callbacks_are_bound_to_active_request_and_account(self):
        settings = read('Console/Features/Settings/WalletSettingsView.swift')
        for method in ('saveCloudBackup', 'revealRecovery'):
            body = settings.split('private func ' + method + '()', 1)[1].split('\n    private func', 1)[0]
            self.assertIn('recoveryRequest.begin()', body)
            self.assertIn('guard recoveryRequest.finish(attempt)', body)
            self.assertIn('guard scenePhase == .active, access.unlocked, access.activeWalletID == selectedID', body)
        clear = settings.split('private func clearRecovery()', 1)[1].split('private func', 1)[0]
        for token in ('recoveryRequest.cancel()', 'backupWords.removeAll()', 'showBackup = false', 'backupCloudBusy = false'):
            self.assertIn(token, clear)
        self.assertIn('.onChange(of: access.activeWalletID)', settings)
        self.assertIn('.onDisappear { clearRecovery() }', settings)
        self.assertIn('WalletAccountsView(embedded: true)', settings)

    def test_system_tab_bar_and_supported_glass(self):
        root = read('Console/WalletRootView.swift')
        demo = read('Console/Features/Onboarding/SpyderReviewDemoView.swift')
        motion = read('Console/Design/SpyderMotion.swift')
        for view in (root, demo):
            self.assertIn('TabView(selection:', view)
            self.assertEqual(view.count('.tabItem {'), 4)
        self.assertIn('if #available(iOS 26.0, *)', motion)
        self.assertIn('.buttonStyle(.glass)', motion)
        self.assertNotIn('Picker("Финансовый режим"', root)
        self.assertIn('if platform == .pay { SpyderPayRootView(model: payModel, onMenu: openMenu) }', root)
        self.assertIn('else { tabs }', root)

if __name__ == '__main__': unittest.main()
