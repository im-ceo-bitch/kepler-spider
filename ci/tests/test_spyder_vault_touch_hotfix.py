"""Source integration contracts supplement the executable proximity/framing tests.
These are not a substitute for Xcode, Keychain, Face ID or two-iPhone tests.
"""
from pathlib import Path
import unittest

ROOT = Path(__file__).resolve().parents[2]
def src(path): return (ROOT / path).read_text(encoding='utf-8')

class VaultTouchHotfix(unittest.TestCase):
    def test_vault_unlock_has_stable_container_and_no_synchronous_reload(self):
        view = src('Console/Features/SpyderID/SpyderIDVisualPreview.swift')
        self.assertNotIn('.searchable(', view)
        self.assertIn('ZStack {\n            if store.unlocked {', view)
        self.assertNotIn('store.reload()', view)
        self.assertLess(view.index('if store.unlocked {'), view.index('NavigationStack(path: $path)'))
        self.assertEqual(view.count('SpyderVaultSearchField(query: $query'), 2)
        self.assertIn('if phase == .background { reset() }', view)
        self.assertIn('unlockJob?.cancel(); unlockJob = nil\n            if !tabRoot || !store.unlocked { store.lock() }', view)
        reset = view.split('private func reset() {', 1)[1].split('}', 1)[0]
        self.assertLess(reset.index('unlockJob?.cancel()'), reset.index('store.lock()'))
        self.assertIn('.onChange(of: wallet.unlocked) { _, open in if !open { reset() } }', view)
        store = src('Console/Features/SpyderID/SpyderIDStore.swift')
        unlock = store.split('func unlock(accounts: [String], accept: @MainActor (SpyderPersonalBinding?) -> Bool) async {', 1)[1].split('func lock()', 1)[0]
        setup = src('Console/Features/SpyderID/SpyderPersonalSetup.swift')
        self.assertIn('actor SpyderPersonalSetup', setup)
        self.assertLess(unlock.index('context = auth'), unlock.index('SpyderPersonalSetup.shared.openForPass'))
        self.assertLess(setup.index('authenticate(context: context)'), setup.index('SpyderIDRepository.key(context: context'))
        self.assertIn('guard token == generation, !Task.isCancelled', unlock)
        self.assertLess(unlock.index('guard accept(result.1) else'), unlock.index('unlocked = true'))
        self.assertIn('wallet.canPublishPass(ticket, binding: binding, foreground: scenePhase != .background)', view)
        self.assertIn('onCancel: { auth.invalidate() }', unlock)
        self.assertNotIn('try?', unlock)
        repo = src('Shared/SpyderID/SpyderIDRepository.swift')
        status = repo.split('static func hasVault()', 1)[1].split('static func authenticate', 1)[0]
        self.assertNotIn('directory()', status)
        self.assertIn('fileExists', status)
        self.assertIn('guard status == errSecItemNotFound, allowCreate, !hasVault()', repo)
        self.assertIn('if FileManager.default.fileExists(atPath: url.path) { _ = try read(url, key: key); return }', repo)
        self.assertIn('.userPresence', repo)
        self.assertIn('.completeFileProtection', repo)

    def test_touch_bounded_measurement_and_consent(self):
        peer = src('Console/Features/Touch/SpyderTouchPeer.swift')
        service = src('Console/Features/Touch/SpyderTouchService.swift')
        self.assertIn('measurementWatchdog.start(at:', peer)
        self.assertIn('measurementWatchdog.observe(distance, at: now)', peer)
        self.assertIn('measurementWatchdog.expired(at: now)', peer)
        self.assertIn('peer.checkMeasurement(at: now)', service)
        self.assertIn('gate.isFresh(at:', peer)
        self.assertIn('self.acknowledgementSent = true', peer)
        self.assertIn('guard !exchanged, acknowledged, acknowledgementSent, let decodedCode', peer)
        self.assertIn('handshake.receiveAcknowledgement(packet)', peer)
        self.assertIn('self.phase == .waiting, self.selected == candidate.id', service)
        self.assertIn('SpyderTouchProximitySelection.decide', service)
        self.assertIn('self.failureCounts[name, default: 0] >= 3', service)
        self.assertIn('label < name', service)

    def test_touch_opens_verified_response_after_dismissal(self):
        view = src('Console/Features/Touch/WalletTouchView.swift')
        self.assertIn('let person = await chat.connectInvite(code)', view)
        self.assertIn('guard let person else', view)
        self.assertIn('connectionTask?.cancel()', view)
        self.assertIn('guard code != ownCode', view)
        self.assertNotIn('chat.lastConnectedPerson', view)
        chat = src('Console/ChatLive/SpyderChatService.swift')
        connect = chat.split('func connectInvite(', 1)[1].split('func setContactPreferences', 1)[0]
        self.assertIn('epoch == cacheEpoch', connect)
        self.assertIn('origin == serverAddress', connect)
        self.assertIn('guard current() else { return nil }', connect)
        self.assertIn('let peer = ack.peer', connect)
        self.assertIn('peer.id != expected', connect)
        self.assertNotIn('await refresh()', connect)
        root = src('Console/WalletRootView.swift')
        self.assertIn('else { openPendingChatRoute() }', root)
        self.assertIn('owner == chat.activePersonaID', root)
        invite = src('Console/Features/Chats/SpyderInvitePage.swift')
        self.assertIn('onDismiss: {\n                if let contact = touchContact', invite)
