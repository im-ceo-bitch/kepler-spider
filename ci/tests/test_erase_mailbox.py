"""Only temporary Rust-schema databases and synthetic, ephemeral credentials."""
import base64
from contextlib import closing
import hashlib
import importlib.util
import json
from pathlib import Path
import re
import secrets
import sqlite3
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

try:
    from cryptography.hazmat.primitives import serialization
    from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey
except ModuleNotFoundError:
    raise unittest.SkipTest('Python cryptography required for signed relay erasure tests')

ROOT = Path(__file__).resolve().parents[2]
COMMAND = ROOT / 'deploy/messenger/erase_mailbox.py'
spec = importlib.util.spec_from_file_location('spyder_mailbox_erasure', COMMAND)
erase = importlib.util.module_from_spec(spec)
spec.loader.exec_module(erase)
cases = erase.cases
ORIGIN = 'https://cases.spyder-qa.org'
SCHEMA = re.search(r'const SCHEMA:&str=r#"(.*?)"#;',
                   (ROOT/'modules/spyder-communication/src/mailbox.rs').read_text(), re.S)[1]


def public(key):
    return key.public_key().public_bytes(serialization.Encoding.Raw, serialization.PublicFormat.Raw)


def b64(data):
    return base64.b64encode(data).decode('ascii')


def pin():
    n = int.from_bytes(bytes.fromhex('2408011220') + public(Ed25519PrivateKey.generate()), 'big')
    result = ''
    while n:
        n, digit = divmod(n, 58)
        result = '123456789ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz'[digit] + result
    return '1' + result


def write(path, obj):
    path.write_bytes(obj if isinstance(obj, bytes) else cases.encoded(obj))
    path.chmod(0o600)
    return path


def packet(key, *, origin=ORIGIN, offset=0, action='delete'):
    owner = public(key).hex()
    obj = dict(action=action, origin=origin, owner=owner, device='-', certificate='-',
               target='-', reason='-', id='f'*32, time=str(cases.now() + offset))
    msg = '\n'.join(['spyder.cases.v1'] + [obj[k] for k in cases.WIRE_FIELDS]).encode('ascii')
    obj['signature'] = key.sign(msg).hex()
    return dict(ref='7'*32, request=obj)


class MailboxErasure(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.folder = Path(tmp.name).resolve()
        self.mail = self.folder / 'mailbox.sqlite'
        with closing(sqlite3.connect(self.mail)) as db:
            db.executescript(SCHEMA)
        self.mail.chmod(0o600)
        self.cfg = write(self.folder / 'worker.json', dict(mailbox_db=str(self.mail),
            subscriptions_db=str(self.folder/'subscriptions'), routes=[], state_db=str(self.folder/'state'),
            environment='production', topic=erase.gateway.TOPIC, certificate=str(self.folder/'provider.pem')))
        self.policy = write(self.folder / 'policy.json', dict(origin=ORIGIN, reviewer=secrets.token_hex(32)))
        self.params = (self.cfg, self.policy)
        self.key = Ed25519PrivateKey.generate()
        self.authority = Ed25519PrivateKey.generate()
        self.private = write(self.folder / 'authority.pem', self.authority.private_bytes(
            serialization.Encoding.PEM, serialization.PrivateFormat.PKCS8, serialization.NoEncryption()))
        self.relay = pin()
        self.alias = b64(public(self.authority))

    def init(self):
        erase.initialize(*self.params, self.relay, self.alias)

    def read(self, sql, *params):
        with closing(sqlite3.connect(self.mail)) as db:
            return list(db.execute(sql, params))

    def insert(self, box, writer, *, packets=True):
        with closing(sqlite3.connect(self.mail)) as db, db:
            db.execute('PRAGMA foreign_keys=ON')
            db.execute('INSERT INTO mailboxes VALUES(?,?,?)', (box, writer, 1))
            if packets:
                for body in (b'encrypted-packet', None):
                    db.execute('INSERT INTO packets VALUES(?,?,1,?,?)', (box, secrets.token_bytes(32), body, 1))

    def permit(self, owner=None, *, relay=None, read=None, writer=None, write_relay=None):
        relay = relay or self.relay
        read, writer = read or secrets.token_bytes(32), writer or secrets.token_bytes(32)
        box = hashlib.sha256(b'SPYDER-MAILBOX-READ-V1' + (32).to_bytes(8, 'big') + read).digest()
        outgoing = secrets.token_hex(32)
        target = write_relay or relay
        plan = dict(owner=pin(), peer=pin(), read=[dict(read=read.hex(), relay=relay)],
                    write=[dict(write=outgoing, relay=target, mailbox=secrets.token_hex(32))],
                    addresses=[dict(relay=r, address='/ip4/127.0.0.1/tcp/4001/p2p/' + r)
                               for r in sorted({relay, target})])
        now = erase.gateway.now_ms()
        payload = cases.encoded(dict(version=1, owner=public(owner or self.key).hex(), peer=secrets.token_hex(32),
                                     issued_ms=now - 1000, expires_ms=now + 900000, plan=b64(cases.encoded(plan))))
        signature = self.authority.sign(b'SPYDER-MAILBOX-IMPORT-V1\n' + payload)
        self.plan = write(self.folder/'import.json', dict(payload=b64(payload), signature=b64(signature)))
        self.record = write(self.folder/'registration.json', dict(read=read.hex(), write_commitment=writer.hex()))
        output = self.folder / (secrets.token_hex(8) + '.json')
        erase.issue(self.private, self.plan, self.record, ORIGIN, relay, output)
        self.assertNotIn(read.hex().encode(), output.read_bytes())
        self.assertNotIn(outgoing.encode(), output.read_bytes())
        return box, writer, output

    def register(self, owner=None):
        box, writer, binding = self.permit(owner)
        erase.bind(*self.params, binding)
        self.insert(box, writer)
        return box, writer, binding

    def test_erase_only_owned_queues_and_reject_renewals(self):
        self.init()
        first, writer, binding = self.register()
        second, _, _ = self.register()
        other, _, _ = self.register(Ed25519PrivateKey.generate())
        self.assertFalse(erase.check_ready(*self.params))
        erase.seal(*self.params)
        self.assertTrue(erase.check_ready(*self.params))
        stale = self.read('SELECT * FROM box_owners WHERE box=?', first)[0]
        request = packet(self.key)
        receipt = erase.erase_immediate(request, *self.params)
        self.assertEqual(receipt['ref'], request['ref'])
        self.assertEqual((receipt['scope'], receipt['decision']), ('mailboxes', 'deleted'))
        self.assertRegex(receipt['evidence'], '^[0-9a-f]{64}$')
        self.assertEqual(receipt, erase.erase_immediate(packet(self.key, offset=1), *self.params))
        self.assertEqual(self.read('SELECT id FROM mailboxes'), [(other,)])
        self.assertEqual(self.read('SELECT mailbox FROM packets'), [(other,), (other,)])
        self.assertEqual(self.read('SELECT box FROM box_owners'), [(other,)])
        self.assertEqual(self.read('SELECT COUNT(*) FROM revoked_boxes'), [(2,)])
        self.assertNotIn(public(self.key).hex().encode(), self.mail.read_bytes())
        self.assertNotIn(first, self.mail.read_bytes())
        self.assertNotIn(second, self.mail.read_bytes())
        for path in (binding, self.permit()[2]):
            with self.assertRaises(ValueError):
                erase.bind(*self.params, path)
        with self.assertRaises(sqlite3.IntegrityError):
            self.read('INSERT OR REPLACE INTO box_owners VALUES(?,?,?,?)', *stale)
        with self.assertRaises(sqlite3.IntegrityError):
            self.insert(first, writer)
        with self.assertRaises(sqlite3.IntegrityError):
            self.read('INSERT INTO packets VALUES(?,?,1,NULL,1)', first, secrets.token_bytes(32))
        self.assertTrue(erase.check_ready(*self.params))

    def test_provision_chain_rejects_wrong_direction_substitution_and_origin(self):
        self.init()
        relay = pin()
        _, _, permit = self.permit(write_relay=relay)
        output = self.folder/'forbidden'
        with self.assertRaises(ValueError):
            erase.issue(self.private, self.plan, self.record, ORIGIN, relay, output)
        write(self.record, dict(read=secrets.token_hex(32), write_commitment=secrets.token_hex(32)))
        with self.assertRaises(ValueError):
            erase.issue(self.private, self.plan, self.record, ORIGIN, self.relay, output)
        item = json.loads(permit.read_bytes())
        for key, value in [('owner', secrets.token_hex(32)), ('writer', secrets.token_hex(32)),
                           ('origin', 'https://push.spyder-qa.org'), ('box', secrets.token_hex(32))]:
            with self.subTest(key=key), self.assertRaises(erase.ERRORS):
                erase.bind(*self.params, write(permit, dict(item, claim=dict(item['claim'], **{key:value}))))
        with self.assertRaises(ValueError):
            erase.bind(*self.params, self.permit(relay=pin())[2])
        with patch.object(erase.gateway, 'now_ms', return_value=item['claim']['expires_ms']):
            with self.assertRaises(ValueError):
                erase.bind(*self.params, write(permit, item))
        self.assertEqual(self.read('SELECT * FROM box_owners'), [])
        self.assertFalse(output.exists())

    def test_unattributed_legacy_boxes_block_both_sealing_and_erasure(self):
        box, writer, binding = self.permit()
        self.insert(box, writer)
        self.init()
        for operation in [lambda: erase.seal(*self.params),
                          lambda: erase.erase_immediate(packet(self.key), *self.params)]:
            with self.assertRaises(ValueError):
                operation()
        self.assertEqual(self.read('SELECT COUNT(*) FROM packets'), [(2,)])
        erase.bind(*self.params, binding)
        erase.bind(*self.params, binding)
        erase.seal(*self.params)
        self.assertTrue(erase.check_ready(*self.params))
        erase.erase_immediate(packet(self.key), *self.params)
        self.assertEqual(self.read('SELECT * FROM packets'), [])

    def test_root_only_fresh_same_origin(self):
        self.init()
        box, _, _ = self.register()
        erase.seal(*self.params)
        request = packet(self.key)
        forged = dict(request, request=dict(request['request'], owner=secrets.token_hex(32)))
        for obj in [forged, packet(self.key, origin='https://push.spyder-qa.org'),
                    packet(self.key, offset=-301), packet(self.key, offset=600),
                    packet(self.key, action='status'), dict(request, extra=True),
                    dict(request, request=dict(request['request'], device='d'*64, certificate='c'*128))]:
            with self.assertRaises(erase.ERRORS):
                erase.erase_immediate(obj, *self.params)
        self.assertEqual(self.read('SELECT id FROM mailboxes'), [(box,)])
        self.assertEqual(self.read('SELECT * FROM revoked_readers'), [])

    def test_no_grant_is_not_an_error_after_seal_and_no_reprovisioning(self):
        self.init()
        erase.seal(*self.params)
        box, writer, binding = self.permit()
        erase.erase_immediate(packet(self.key), *self.params)
        with self.assertRaises(ValueError):
            erase.bind(*self.params, binding)
        with self.assertRaises(sqlite3.IntegrityError):
            self.insert(box, writer)

    def test_conflicting_binding_expiry_and_other_owner_replay(self):
        self.init()
        read = secrets.token_bytes(32)
        box, writer, original = self.permit(read=read)
        erase.bind(*self.params, original)
        self.insert(box, writer)
        wrong = self.permit(Ed25519PrivateKey.generate(), read=read, writer=writer)[2]
        for path in [wrong, self.permit(read=read)[2]]:
            with self.assertRaises(ValueError):
                erase.bind(*self.params, path)
        with closing(sqlite3.connect(self.mail)) as db, db:
            db.execute('PRAGMA foreign_keys=ON')
            db.execute('UPDATE mailboxes SET lease=2 WHERE id=?', (box,))
            db.execute('DELETE FROM mailboxes WHERE lease<=2')
        erase.seal(*self.params)
        erase.erase_immediate(packet(self.key), *self.params)
        with self.assertRaises(ValueError):
            erase.bind(*self.params, wrong)

    def test_refuse_malformed_db_or_changed_triggers(self):
        self.init()
        self.register()
        erase.seal(*self.params)
        with closing(sqlite3.connect(self.mail)) as db:
            db.executescript('DROP TRIGGER fixed_owner; CREATE TRIGGER fixed_owner BEFORE UPDATE ON box_owners BEGIN SELECT 1; END;')
        self.assertFalse(erase.check_ready(*self.params))
        with self.assertRaises(ValueError):
            erase.erase_immediate(packet(self.key), *self.params)
        self.assertEqual(self.read('SELECT COUNT(*) FROM mailboxes'), [(1,)])

    def test_busy_reader_cannot_produce_premature_receipt(self):
        self.init()
        self.register()
        erase.seal(*self.params)
        request = packet(self.key)
        with closing(sqlite3.connect(self.mail)) as reader:
            reader.execute('BEGIN')
            self.assertEqual(reader.execute('SELECT count(*) FROM packets').fetchone(), (2,))
            with self.assertRaises(erase.ERRORS):
                erase.erase_immediate(request, *self.params)
        self.assertEqual(self.read('SELECT COUNT(*) FROM packets'), [(0,)])
        self.assertEqual(erase.erase_immediate(request, *self.params)['decision'], 'deleted')

    def test_competing_writer_or_mid_operation_failure_cannot_skip_guards(self):
        self.init()
        self.register()
        erase.seal(*self.params)
        with closing(sqlite3.connect(self.mail)) as writer:
            writer.execute('BEGIN IMMEDIATE')
            with self.assertRaises(sqlite3.OperationalError):
                erase.erase_immediate(packet(self.key), *self.params)
        with patch.object(erase, 'coverage', side_effect=[None, ValueError('after deletion')]):
            with self.assertRaises(ValueError):
                erase.erase_immediate(packet(self.key), *self.params)
        self.assertEqual(self.read('SELECT COUNT(*) FROM packets'), [(2,)])
        self.assertEqual(self.read('SELECT COUNT(*) FROM revoked_readers'), [(0,)])

    def test_readiness_checks_ownership_and_context_without_writes(self):
        before = self.mail.read_bytes()
        self.assertFalse(erase.check_ready(*self.params))
        self.assertEqual(self.mail.read_bytes(), before)
        self.init()
        erase.seal(*self.params)
        result = subprocess.run([sys.executable, '-I', '-B', COMMAND, 'check', *self.params], capture_output=True)
        self.assertEqual((result.returncode, result.stdout, result.stderr), (0, b'', b''))
        self.policy.chmod(0o644)
        self.assertFalse(erase.check_ready(*self.params))
        write(self.policy, dict(origin='https://other.spyder-qa.org', reviewer='a'*64))
        self.assertFalse(erase.check_ready(*self.params))

    def test_coordinator_real_push_and_mailbox_with_signed_test_adapters(self):
        # Local actions run unmodified. Substitute only the six external scopes.
        coordinator = erase.sibling('erase_account')
        self.init()
        box, _, _ = self.register()
        other, _, _ = self.register(Ed25519PrivateKey.generate())
        erase.seal(*self.params)
        with closing(sqlite3.connect(self.mail)) as db, db:
            db.execute('UPDATE mailboxes SET lease=?', (erase.gateway.now_ms() + 100000,))
        grants = self.folder / 'subscriptions'
        erase.gateway.initialize(grants, self.mail, 'https://push.spyder-qa.org', 'production')
        grant = self.folder/'grant.json'
        owner = public(self.key).hex()
        erase.gateway.issue(grants, dict(owner=owner, mailboxes=[box.hex()]), grant)
        token = erase.gateway.read_private(grant)['secret']
        update = cases.encoded(dict(version=1, environment='production', action='subscribe',
                                    sequence=1, owner=owner, token=secrets.token_hex(32)))
        self.assertEqual(erase.gateway.apply(grants, token, update)[0], 200)
        adapter = Ed25519PrivateKey.generate()
        system = dict(socket='/run/qa-adapter/erase.sock', key=public(adapter).hex(),
                      scopes=sorted(coordinator.EXTERNAL))
        config = coordinator.configuration(write(self.folder/'erasure.json',
            dict(version=1, origin=ORIGIN, systems=[system])))

        def answer(dest, raw):
            self.assertEqual(dest, system['socket'])
            query = cases.gateway.object_only(raw)
            result = 'deleted' if query['operation'] == 'erase' else 'ready'
            body = dict(request_sha256=cases.digest(raw), scopes=query['scopes'],
                        result=result, evidence_sha256=cases.digest(b'synthetic evidence'))
            return dict(body=body, signature=adapter.sign(coordinator.DOMAIN + cases.encoded(body)).hex())

        with patch.multiple(coordinator, WORKER=self.cfg, POLICY=self.policy, rpc=answer):
            coordinator.ready(config)
            request = dict(version=1, **packet(self.key))
            result = coordinator.execute(config, request)
            coordinator.ready(config)
            self.assertEqual(result['ref'], request['ref'])
            self.assertEqual({r['scope'] for r in result['receipts']}, {'mailboxes', 'push'} | set(coordinator.EXTERNAL))
            self.assertTrue(all(r['decision'] == 'deleted' for r in result['receipts']))
            self.assertEqual(self.read('SELECT id FROM mailboxes'), [(other,)])
            self.assertEqual(self.read('SELECT mailbox FROM packets'), [(other,), (other,)])
            self.assertEqual(erase.gateway.apply(grants, token, update)[0], 401)
            self.assertEqual(coordinator.execute(config, request)['receipts'][:2], result['receipts'][:2])
