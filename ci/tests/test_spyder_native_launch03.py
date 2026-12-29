"""Portable launch decisions and source checks. iOS appearance requires a signed build."""
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
APP = ROOT / 'Console'
ONBOARD = APP / 'Features/Onboarding'


class NativeLaunch03(unittest.TestCase):
    @unittest.skipUnless(shutil.which('swiftc'), 'Swift compiler unavailable')
    def test_launch_and_invitation_lifecycle(self):
        sources = [APP / 'Security/WalletSessionPolicy.swift', APP / 'ChatLive/SpyderMessengerCutoverPolicy.swift',
                   APP / 'Features/Chats/SpyderInviteLink.swift', ONBOARD / 'SpyderNativeLaunchPolicy.swift',
                   ROOT / 'ci/tests/spyder_native_launch03_driver.swift']
        with tempfile.TemporaryDirectory() as tmp:
            for version in ('5', '6'):
                target = Path(tmp) / 'launch'
                subprocess.run(['swiftc', '-j', '1', '-swift-version', version, '-warnings-as-errors',
                                *sources, '-o', target], check=True, timeout=90)
                self.assertIn('PASS 256 launch configurations and invitation lifecycle',
                              subprocess.check_output([target], text=True, timeout=10))

    def test_launch_does_not_gate_entry(self):
        app = (APP / 'ConsoleApp.swift').read_text()
        launch = app.split('WindowGroup {', 1)[1].split('.onOpenURL', 1)[0]
        self.assertTrue(launch.strip().startswith('safeRoute'))
        self.assertIn('.spyderConcealWhenInactive()', launch)
        for blocked in ('showingBrand', 'SignatureHeaderDockHost(', 'SpyderBrandHandoff(', '.allowsHitTesting(',
                        '.accessibilityHidden(', 'Task.sleep', '.opacity('):
            self.assertNotIn(blocked, launch)
        self.assertIn('WalletSessionPolicy.route(', app)
        self.assertIn('case .unlock: WalletUnlockView()', app)

    def test_invite_is_scoped_and_not_persisted(self):
        app = (APP / 'ConsoleApp.swift').read_text()
        root = (ONBOARD / 'SpyderIdentityOnlyRootView.swift').read_text()
        policy = (ONBOARD / 'SpyderNativeLaunchPolicy.swift').read_text()
        for marker in ('@State private var externalInvite', 'SpyderIdentityInvite.parse(url.absoluteString)',
                       'externalInvite.receive(invite, ticket:', 'externalInvite.reconcile(ticket:',
                       '.task(id: externalInvite.expiresAt)'):
            self.assertIn(marker, app)
        self.assertIn('externalInvite.interrupt()', app.split('if !unlocked {', 1)[1].split('.onChange(of: scenePhase)', 1)[0])
        self.assertIn('externalInvite.interrupt()', app.split('if phase == .background {', 1)[1])
        for marker in ('externalInvite.link(for: token', 'externalInvite.consume(token)', 'onInterruptedInvite:',
                       'ready: chat.isCandidateReady(for: ticket)', 'externalInvite.hold()', 'externalInvite.prepare(ticket:'):
            self.assertIn(marker, root)
        for forbidden in ('UserDefaults', 'FileManager', 'Keychain', 'URLSession', 'sendMessage(', 'connect('):
            self.assertNotIn(forbidden, policy)
