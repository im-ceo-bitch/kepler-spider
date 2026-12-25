"""Source wiring checks; runtime behaviour is covered by Swift provider and Rust binding tests."""
from pathlib import Path
import unittest
ROOT = Path(__file__).resolve().parents[2]

def read(path):
    return (ROOT / path).read_text()

class Block07(unittest.TestCase):
    def test_native_preferences_not_http(self):
        swift = read('Console/ChatLive/SpyderNativeWalletBackend.swift')
        service = read('Console/ChatLive/SpyderChatService.swift')
        rust = read('modules/spyder-communication/src/native_host.rs')
        for operation in ('block_contact', 'share_read', 'share_activity'):
            self.assertIn('"kind":"' + operation + '"', swift)
        self.assertIn('result.privacy?.blocked == value', swift)
        self.assertIn('result.privacy?.share_read == value', swift)
        self.assertIn('result.privacy?.share_activity == value', swift)
        self.assertIn('if usesCandidateEvents { return await changeNativeState(peer: peer, change: .blockContact(true)) }', service)
        self.assertIn('value["privacy"]=json!(self.engine.local_preferences(&handle)?)', rust)

    def test_read_receipt_cancel_and_block(self):
        rust = read('modules/spyder-communication/src/messaging.rs')
        stage = rust.split('fn stage_preferences(',1)[1].split('pub fn set_preferences_local',1)[0]
        self.assertIn('!p.share_read || p.blocked', stage)
        self.assertIn('filter(|e|e.read_receipt)', stage)
        self.assertIn('Option::<Pending>::None', stage)
        self.assertIn('b.put(c.key("prefs",""),p)', stage)
        self.assertIn('if prefs.blocked{return Err("blocked contact".into())}', rust)
        self.assertIn('if prefs.blocked{return Ok(vec![])}', rust)
        self.assertIn('if self.prefs(&c)?.blocked{return Err("send disallowed".into())}', rust)

    def test_vault_picker_sessions(self):
        view = read('Console/Features/SpyderID/SpyderPassTransferView.swift')
        self.assertIn('exportRequestSession = store.passSession; export = true', view)
        self.assertIn('importRequestSession = store.passSession; choose = true', view)
        self.assertIn('requestedSession == store.passSession', view)
        self.assertIn('session == store.passSession, let document', view)
        self.assertIn('if operationID == token { busy = false; job = nil }', view)
        self.assertIn('.onChange(of: store.passSession) { _, _ in clear() }', view)
        self.assertIn('session == store.passSession, !Task.isCancelled', view)

    def test_local_profile_not_global(self):
        view = read('Console/Features/SpyderID/SpyderUnifiedIdentityView.swift')
        self.assertIn('loadedAccount == access.identityTicket?.rootAccountID', view)
        self.assertIn('loadedEpoch == access.identitySessionEpoch', view)
        policy = read('Console/Features/SpyderID/SpyderIdentityProfilePolicy.swift')
        self.assertIn('SpyderIdentityProfilePolicy.save(account: account, expected: baseline', view)
        self.assertIn('profileKey(account: account)', policy)
        self.assertIn('guard current == expected', policy)
        self.assertIn('Name and bio are not published to the network yet.', view)
        self.assertIn('This is not a network-wide identity ban.', view)

if __name__ == '__main__':
    unittest.main()
