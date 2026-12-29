"""Run the actual local subscription handler. No traffic to APNs or external hosts."""
from concurrent.futures import ThreadPoolExecutor
from contextlib import closing
from http.client import HTTPConnection
from importlib.util import module_from_spec, spec_from_file_location
import hashlib
import json
from pathlib import Path
import sqlite3
import tempfile
import threading
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[2]
SPEC = spec_from_file_location('subscriptions', ROOT / 'deploy/messenger/subscriptions.py')
api = module_from_spec(SPEC)
SPEC.loader.exec_module(api)


class PushSubscriptionTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.base = Path(tmp.name).resolve()
        self.mail = self.base / 'mail.db'
        self.db = self.base / 'subscriptions.db'
        self.file = self.base / 'enrollment.json'
        self.origin = 'https://push.example.org'
        self.owner = '9' * 64
        self.box = '1' * 64
        self.second = '2' * 64
        self.extra = '3' * 64
        self.token = 'e' * 64
        self.deadline = api.now_ms() + 2 * api.WEEK_MS
        with closing(sqlite3.connect(self.mail)) as mail:
            mail.execute('CREATE TABLE mailboxes(id BLOB PRIMARY KEY,lease INTEGER)')
            mail.executemany('INSERT INTO mailboxes VALUES(?,?)', [
                (bytes.fromhex(k), self.deadline) for k in (self.box, self.second, self.extra)
            ])
            mail.commit()
        self.mail.chmod(0o600)
        api.initialize(self.db, self.mail, self.origin, 'sandbox')
        self.grant = api.issue(self.db, dict(owner=self.owner, mailboxes=[self.box, self.second]), self.file)
        self.record = api.read_private(self.file)
        self.secret = self.record['secret']

    def request(self, sequence, token=None, **changes):
        payload = dict(version=1, owner=self.owner, sequence=sequence,
                       environment='sandbox', action='unsubscribe')
        if token is not None:
            payload.update(action='subscribe', token=token)
        payload.update(changes)
        return json.dumps(payload).encode('ascii')

    def send(self, *args, **kwargs):
        return api.apply(self.db, self.secret, self.request(*args, **kwargs))

    def test_enrollment_and_environment_are_operator_bound(self):
        self.assertEqual(self.record, dict(version=1, environment='sandbox', owner=self.owner,
                                           origin=self.origin, secret=self.secret))
        self.assertEqual(self.file.stat().st_mode & 0o777, 0o600)
        self.assertNotIn(self.secret.encode(), self.db.read_bytes())
        self.assertNotIn(self.owner.encode(), self.db.read_bytes())
        req = self.request(1, self.token)
        self.assertEqual(api.apply(self.db, 'f' * 64, req)[0], 401)
        self.assertEqual(self.send(1, self.token, owner='a' * 64)[0], 401)
        self.assertEqual(self.send(1, self.token, environment='production')[0], 403)
        self.assertEqual(self.send(1, self.token, mailbox=self.extra)[0], 400)
        for origin in ['http://push.example.org', self.origin + '/v1', self.origin + ':444',
                       'https://a.workers.dev', 'https://127.0.0.1', 'https://user@push.example.org']:
            self.assertFalse(api.valid_origin(origin))

    def test_reject_ambiguous_commands_and_oversized_sequences(self):
        for invalid in [False, -1, 0, 2**63, '1', 1.0]:
            self.assertEqual(self.send(invalid, self.token)[0], 400)
        for invalid in ['0'*32, 'A'*32, 'ab'*129, '1'*33, '*', 3]:
            self.assertEqual(self.send(1, invalid)[0], 400)
        self.assertEqual(self.send(1, self.token, action='unsubscribe')[0], 400)
        self.assertEqual(self.send(1, self.token, version=True)[0], 400)
        raw = self.request(1, self.token)
        duplicate = b'{"sequence":1,' + raw[1:]
        self.assertEqual(api.apply(self.db, self.secret, duplicate)[0], 400)
        self.assertEqual(self.send(1, self.token)[0], 200)

    def test_assignment_registration_is_transactional(self):
        new = self.base / 'new.json'
        for boxes in [[self.box], [self.extra, self.extra], [self.extra, '4'*64], [self.extra, self.second]]:
            with self.assertRaises((ValueError, sqlite3.IntegrityError)):
                api.issue(self.db, dict(owner=self.owner, mailboxes=boxes), new)
            self.assertFalse(new.exists())
        new.write_bytes(b'do not overwrite')
        with self.assertRaises(FileExistsError):
            api.issue(self.db, dict(owner=self.owner, mailboxes=[self.extra]), new)
        self.assertEqual(new.read_bytes(), b'do not overwrite')
        with closing(sqlite3.connect(self.db)) as db:
            self.assertEqual(db.execute('SELECT COUNT(*) FROM assignments').fetchone(), (2,))
        with closing(sqlite3.connect(self.mail)) as db:
            db.execute('UPDATE mailboxes SET lease=1 WHERE id=?', (bytes.fromhex(self.extra),))
            db.commit()
        with self.assertRaises(ValueError):
            api.issue(self.db, dict(owner=self.owner, mailboxes=[self.extra]), self.base/'expired')

    def test_racing_new_subscription_and_unsubscribe_converge_across_restart(self):
        def operation(i):
            return self.send(i, None if i == 20 else f'{i:064x}')[0]
        with ThreadPoolExecutor(max_workers=6) as pool:
            self.assertTrue(set(pool.map(operation, [*range(1, 20), 20, 19])) <= {200, 409})
        with closing(sqlite3.connect(self.db)) as db:
            self.assertEqual(db.execute('SELECT sequence,token,expires FROM grants').fetchone(), (20, None, 0))
        self.assertEqual(self.send(19, self.token), (409, dict(version=1, sequence=20)))
        self.assertEqual(self.send(20, self.token)[0], 409)
        self.assertEqual(self.send(20), (200, dict(version=1, sequence=20, active=False, routes=0, expires_ms=0)))

    def test_rotation_replay_renewal_and_expiry(self):
        t = api.now_ms()
        with patch.object(api, 'now_ms', return_value=t):
            first = self.send(1, self.token)
        expected = dict(version=1, sequence=1, routes=2, active=True, expires_ms=t + api.WEEK_MS)
        self.assertEqual(first, (200, expected))
        with patch.object(api, 'now_ms', return_value=t + 1000):
            self.assertEqual(self.send(1, self.token), first)
            self.assertEqual(self.send(1, 'a' * 64)[0], 409)
            self.assertEqual(self.send(2, 'a' * 64)[0], 200)
            self.assertEqual(self.send(1, self.token)[0], 409)
        with patch.object(api, 'now_ms', return_value=t + api.WEEK_MS + 1000):
            self.assertEqual(self.send(2, 'a' * 64)[0], 409)
            self.assertEqual(self.send(3, 'a' * 64)[1]['expires_ms'], self.deadline)
        with patch.object(api, 'now_ms', return_value=self.deadline):
            self.assertEqual(self.send(4, self.token)[0], 403)
            self.assertEqual(self.send(5)[0], 200)
            with self.assertRaises(ValueError):
                api.renew(self.db, self.grant)

    def test_token_ownership_and_operator_revocation(self):
        other = self.base / 'next.json'
        api.issue(self.db, dict(owner=self.owner, mailboxes=[self.extra]), other)
        second = api.read_private(other)['secret']
        self.assertEqual(self.send(1, self.token)[0], 200)
        self.assertEqual(api.apply(self.db, second, self.request(1, self.token))[0], 422)
        api.revoke(self.db, self.grant)
        self.assertEqual(self.send(2, self.token)[0], 401)
        self.assertEqual(api.apply(self.db, second, self.request(1, self.token))[0], 200)
        with closing(sqlite3.connect(self.db)) as db:
            self.assertEqual(db.execute('SELECT mailbox FROM assignments').fetchall(), [(bytes.fromhex(self.extra),)])

    def test_apns_410_blocks_only_the_invalidated_token(self):
        self.assertEqual(self.send(1, self.token)[0], 200)
        with api.write_db(self.db) as db:
            db.execute('UPDATE grants SET token=NULL,expires=0,invalidated=?',
                       (hashlib.sha256(self.token.encode('ascii')).digest(),))
        self.assertEqual(self.send(1, self.token)[0], 409)
        self.assertEqual(self.send(2, self.token)[0], 422)
        self.assertEqual(self.send(3, 'f' * 64)[0], 200)

    def test_real_local_http_endpoint_rejects_wrong_origin_and_unbounded_requests(self):
        server = api.LocalServer(self.db, 0)
        thread = threading.Thread(target=server.serve_forever, kwargs={'poll_interval': 0.02}, daemon=True)
        thread.start()
        self.addCleanup(server.server_close)
        self.addCleanup(thread.join, 3)
        self.addCleanup(server.shutdown)
        self.assertEqual(server.server_address[0], '127.0.0.1')

        def post(body, **custom):
            headers = {'Host': 'push.example.org', 'Content-Type': 'application/json',
                       'Authorization': 'Bearer ' + self.secret, 'X-Forwarded-Proto': 'https', **custom}
            with closing(HTTPConnection(*server.server_address, timeout=4)) as client:
                client.request('POST', '/v1/subscriptions', body, headers)
                response = client.getresponse()
                self.assertEqual(response.getheader('Cache-Control'), 'no-store')
                data = response.read()
                for value in (self.secret, self.owner, self.token):
                    self.assertNotIn(value.encode(), data)
                return response.status, json.loads(data)

        req = self.request(1, self.token)
        self.assertEqual(post(req, Host='invalid')[0], 404)
        self.assertEqual(post(req, **{'X-Forwarded-Proto': 'http'})[0], 404)
        self.assertEqual(post(req, Authorization='')[0], 401)
        self.assertEqual(post(b'x' * 1025)[0], 413)
        self.assertEqual(post(req)[1]['routes'], 2)
        self.assertEqual(post(req)[1]['sequence'], 1)
        self.assertEqual(post(self.request(2))[1]['active'], False)
