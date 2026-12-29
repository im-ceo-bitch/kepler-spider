"""Run the production Swift registration codec against local SQLite. No APNs requests."""
from importlib.util import module_from_spec, spec_from_file_location
from pathlib import Path
from contextlib import closing
import json
import re
import shutil
import sqlite3
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
CHAT = ROOT / 'Console/ChatLive'
SPEC = spec_from_file_location('delivery_api', ROOT / 'deploy/messenger/subscriptions.py')
api = module_from_spec(SPEC)
SPEC.loader.exec_module(api)


class Delivery04(unittest.TestCase):
    @unittest.skipUnless(shutil.which('swiftc'), 'Swift compiler unavailable')
    def test_subscription_codec_lifecycle_and_gateway(self):
        with tempfile.TemporaryDirectory() as tmp:
            base = Path(tmp).resolve()
            grant, mail, db = [base/name for name in ('grant.json', 'mail.db', 'subscription.db')]
            box = '1' * 64
            with closing(sqlite3.connect(mail)) as conn:
                conn.execute('CREATE TABLE mailboxes(id BLOB PRIMARY KEY,lease INTEGER)')
                conn.executemany('INSERT INTO mailboxes VALUES(?,?)', [
                    (bytes.fromhex(key), api.now_ms() + 2*api.WEEK_MS) for key in [box, '2' * 64]])
                conn.commit()
            mail.chmod(0o600)
            api.initialize(db, mail, 'https://push.example.org', 'sandbox')
            api.issue(db, dict(owner='9' * 64, mailboxes=[box, '2' * 64]), grant)
            secret = api.read_private(grant)['secret']
            worker = (ROOT/'modules/spyder-communication/src/bin/spyder-push.rs').read_text()
            payload = re.search(r'const PAYLOAD:\s*&str\s*=\s*r#"(.*?)"#;', worker).group(1)
            for mode in [5, 6]:
                program = base / 'driver'
                sources = [CHAT / ('Spyder'+name+'.swift') for name in
                           ['PushSubscription','PushDelivery','RecoveryPolicy','MailboxProvisioning']]
                subprocess.run(['swiftc','-j','1','-warnings-as-errors','-swift-version',str(mode),
                                *sources, ROOT / 'ci/tests/spyder_delivery04_driver.swift', '-o', program],
                               check=True, timeout=100)
                self.assertIn('PASS notification', subprocess.check_output([program], text=True, timeout=15))
                subprocess.run([program, '--worker-alert'], input=payload.encode(), check=True, timeout=10)
            for seq in [1, 2, 3]:
                command = [program, grant, str(seq)]
                request = subprocess.check_output(command, timeout=10)
                self.assertNotIn(secret.encode(), request)
                status, receipt = api.apply(db, secret, request)
                self.assertEqual(status, 200)
                subprocess.run(command+['receipt'], check=True, input=json.dumps(receipt).encode(), timeout=10)

    def test_generic_alert_has_no_recipient_authority(self):
        app = (ROOT/'Console/ConsoleApp.swift').read_text()
        root = (ROOT/'Console/Features/Onboarding/SpyderIdentityOnlyRootView.swift').read_text()
        delegate = (CHAT/'SpyderPushAppDelegate.swift').read_text()
        for check in ['SpyderPathChanges.events()', 'requestNetworkRecovery(for: ticket', 'consumeMailboxWake(for: ticket', 'isCurrentIdentity(ticket, active:']:
            self.assertIn(check, app)
        for check in ['canOpenNotification(ticket)', 'pending.take(', 'inboxOpen = UUID()', 'externalInvite.hold()']:
            self.assertIn(check, root)
        for check in ['UNNotificationDefaultActionIdentifier', 'SpyderPushOpen.accepts(', 'SpyderInboxWake.pending.receive()']:
            self.assertIn(check, delegate)
        self.assertNotIn('recoverConnection(for: ticket', root)
        self.assertIn('pending.hasTap()', (ROOT/'Console/Features/Chats/SpyderCandidateChatsRoot.swift').read_text())
        self.assertIn('provider.wakeMailbox()', (CHAT/'SpyderChatService.swift').read_text())
        for forbidden in ['payload["peer"]', 'payload["url"]', 'payload["name"]', 'markRead(', 'sendMessage(']:
            self.assertNotIn(forbidden, delegate)
