"""Static integration gates for native tabs and real Touch discovery. Runtime on iPhone remains required."""
from pathlib import Path
import plistlib
import unittest
ROOT = Path(__file__).resolve().parents[2]
def read(p): return (ROOT / p).read_text()
class NativeNavigationTests(unittest.TestCase):
    def test_native_tabs_and_demo_use_system_controls(self):
        root = read('Console/WalletRootView.swift')
        demo = read('Console/Features/Onboarding/SpyderReviewDemoView.swift')
        self.assertIn('TabView(selection: $selectedTab)', root)
        self.assertIn('TabView(selection: $tab)', demo)
        self.assertEqual(root.count('.tabItem { Label('), 4)
        self.assertEqual(demo.count('.tabItem { Label('), 4)
        self.assertNotIn('private var bottomBar', root)
        self.assertNotIn('private func demoTab', demo)
        self.assertNotIn('.toolbarBackground(', root)
        self.assertNotIn('UIDesignRequiresCompatibility', plistlib.loads((ROOT/'Config/Console-Info.plist').read_bytes()))
        self.assertIn('SpyderIDVisualPreview(tabRoot: true, quickRequest: passRequest, onRootAvailability:', root)
        vault = read('Console/Features/SpyderID/SpyderIDVisualPreview.swift')
        # Root tab owns its store; tab changes, background and explicit reset lock it. Navigation disappearance still cancels pending auth.
        self.assertIn('.onDisappear {\n            unlockJob?.cancel(); unlockJob = nil\n            if !tabRoot || !store.unlocked { store.lock() }', vault)
        reset = vault.split('private func reset() {', 1)[1].split('}', 1)[0]
        self.assertLess(reset.index('unlockJob?.cancel()'), reset.index('store.lock()'))
        self.assertIn('if phase == .background { reset() }', vault)
        self.assertIn('.onChange(of: wallet.unlocked) { _, open in if !open { reset() } }', vault)
        self.assertIn('@StateObject private var passStore = SpyderIDStore()', root)
        self.assertIn('store: passStore)', root)
        self.assertIn('if tab != .vault { passRequest = nil; passStore.lock() }', root)
        self.assertIn('if phase == .background { requestedCards = false; payModel.lock(); passStore.lock() }', root)
        store = read('Console/Features/SpyderID/SpyderIDStore.swift')
        lock = store.split('func lock() {', 1)[1].split('func authorizeSensitiveAccess()', 1)[0]
        for token in ('generation = UUID()', 'context?.invalidate()', 'key = nil', 'records = []', 'unlocked = false'):
            self.assertIn(token, lock)
        self.assertNotIn('Picker("Финансовый режим"', root)
        self.assertIn('if platform == .pay { SpyderPayRootView(model: payModel, onMenu: openMenu) }', root)
        self.assertIn('else { tabs }', root)
        self.assertIn('.searchable(text: $search', read('Console/Features/Chats/ChatsHomeView.swift'))
        self.assertNotIn('.pickerStyle(.segmented)', read('Console/Features/Chats/ChatsHomeView.swift'))
        self.assertIn('Toggle(isOn:', read('Console/Features/Settings/WalletSettingsView.swift'))
    def test_waiting_is_recoverable_without_removing_proximity_gates(self):
        s=read('Console/Features/Touch/SpyderTouchService.swift')
        for handler, end, name in [('listener.stateUpdateHandler','self.listener = listener','listener'),('browser.stateUpdateHandler','self.browser = browser','browser')]:
            body=s.split(handler,1)[1].split(end,1)[0]
            waiting=body.split('case .waiting:',1)[1].split('case .ready:',1)[0]
            self.assertIn(f'{name}Waiting = true', waiting)
            self.assertNotIn('self.fail(', waiting)
            self.assertIn(f'{name}Waiting = false', body)
            self.assertIn('case .failed:', body)
        self.assertIn('listenerWaiting || browserWaiting',s)
        self.assertIn('guard appActive, phase == .request',s)
        self.assertIn('SpyderTouchProximitySelection.decide',s)
        self.assertIn('self.phase == .waiting, self.selected == candidate.id',s)
        self.assertIn('now - self.began > 120',s)
        v=read('Console/Features/Touch/WalletTouchView.swift')
        self.assertIn('await chat.connectInvite(code)',v)
        self.assertIn('if let onAlternative { onAlternative() }',v)
        self.assertIn('touch.networkWaiting',v)
    def test_search_and_poll_cancellation_not_false_errors(self):
        s=read('Console/ChatLive/SpyderChatService.swift')
        self.assertIn('guard !Task.isCancelled, searchGeneration == run, expectedID == identity?.id',s)
        self.assertIn('guard !Task.isCancelled, expectedIdentity == identity?.id else',s)
        self.assertIn('guard !Task.isCancelled, own.id == identity?.id, cacheEpoch == epoch',s)
if __name__=='__main__': unittest.main()
