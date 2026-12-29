"""Local proof of the node wiring. Uses synthetic keys and loopback only."""
import datetime
import hashlib
import http.client
from http.server import BaseHTTPRequestHandler, HTTPServer
import importlib.util
import json
import os
from pathlib import Path
import shutil
import socket
import socketserver
import sqlite3
import ssl
import subprocess
import sys
import tempfile
import threading
import unittest
from contextlib import closing
from unittest.mock import patch

try:
    from cryptography import x509
    from cryptography.hazmat.primitives import serialization, hashes
    from cryptography.hazmat.primitives.asymmetric import ec
    from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey
except ModuleNotFoundError:
    raise unittest.SkipTest('Python cryptography is needed to exercise the node')

ROOT = Path(__file__).resolve().parents[2]
DEPLOY = ROOT/'deploy/messenger'
CASES = 'https://safety.spyder-qa.org'
ORIGIN = 'https://alerts.spyder-qa.org'


def load(name):
    spec = importlib.util.spec_from_file_location(name, DEPLOY / (name + '.py'))
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


activation = load('activate')
erase = load('remove_push')
cases = erase.cases
push = cases.gateway


def put(path, data):
    path.write_bytes(data if isinstance(data, bytes) else cases.encoded(data))
    path.chmod(0o600)


def raw(key):
    return key.public_key().public_bytes(serialization.Encoding.Raw, serialization.PublicFormat.Raw)


def pem(key):
    return key.private_bytes(serialization.Encoding.PEM, serialization.PrivateFormat.PKCS8,
                             serialization.NoEncryption())


class Node(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.path = Path(tmp.name).resolve()
        self.root = Ed25519PrivateKey.generate()
        self.reviewer = Ed25519PrivateKey.generate()
        self.owner = raw(self.root).hex()
        self.mail = self.path / 'mail.db'
        self.db = self.path / 'grants.sqlite'
        self.state = self.path / 'state.sqlite'
        self.inbox = self.path / 'cases.sqlite'
        self.private = self.path / 'reviewer-key.pem'
        self.public = self.path / 'reviewer.pem'
        self.config = self.path / 'worker.json'
        self.policy = self.path / 'policy.json'
        self.review = self.path / 'review.json'
        self.receipt = self.path / 'push.receipt'
        self.order = self.path / 'order.json'
        self.ca = self.path / 'trust.pem'
        self.provider = self.path / 'provider.pem'
        self.tls = self.path / 'chain.pem'
        self.key = self.path / 'tls.key'
        self.network = self.path / 'network.json'
        self.profile = self.path / 'services.json'
        self.inputs = dict(SpyderCaseOrigin=CASES, SpyderSupportURL='https://www.spyder-qa.org/support',
                           SpyderTermsURL='https://www.spyder-qa.org/terms', SpyderPrivacyURL='https://www.spyder-qa.org/privacy',
                           SpyderDeletionDays=12)
        put(self.network, dict(push_origin=ORIGIN, push_environment='production', pilot_services=self.inputs,
                               anchor=dict(chain_id='spider-names-devnet-1')))
        put(self.profile, self.inputs)
        put(self.private, pem(self.reviewer))
        put(self.public, self.reviewer.public_key().public_bytes(
            serialization.Encoding.PEM, serialization.PublicFormat.SubjectPublicKeyInfo))
        cases.initialize(self.inbox, CASES, self.public)
        put(self.policy, dict(origin=CASES, reviewer=raw(self.reviewer).hex()))
        put(self.config, activation.worker_config('production', self.provider, self.mail, self.db, self.state))
        with closing(sqlite3.connect(self.mail)) as conn:
            conn.executescript('CREATE TABLE mailboxes(id BLOB PRIMARY KEY, lease INTEGER);'
                               'CREATE TABLE packets(mailbox BLOB,id BLOB,body BLOB,expires INTEGER);')
            for i in range(1, 5):
                expiry = push.now_ms()+86400000
                box = bytes([i]*32)
                conn.execute('INSERT INTO mailboxes VALUES (?,?)', (box, expiry))
                conn.execute("INSERT INTO packets VALUES (?,?,X'ff',?)", (box, box, expiry))
            conn.commit()
        self.mail.chmod(0o600)
        push.initialize(self.db, self.mail, ORIGIN, 'production')
        with closing(sqlite3.connect(self.state)) as conn:
            conn.executescript((ROOT/'docs/messenger/push-media/push-state.sql').read_text())
        self.state.chmod(0o600)

    def grant(self, i, owner=None):
        owner = owner or self.owner
        scope = dict(owner=owner, mailboxes=[bytes([i]*32).hex()])
        file = self.path / ('issued%d.json' % i)
        grant = push.issue(self.db, scope, file)
        token = bytes([i+4]*32).hex()
        payload = dict(version=1, environment='production', action='subscribe', sequence=1,
                       owner=owner, token=token)
        secret = push.read_private(file)['secret']
        self.assertEqual(push.apply(self.db, secret, cases.encoded(payload))[0], 200)
        marker = erase.device_key('production', grant, push.credential(secret, owner))
        with push.write_db(self.state) as state:
            state.execute('INSERT INTO devices VALUES (?,1)', (marker,))
            state.execute('INSERT INTO seen VALUES (?,?,?,?)',
                          (marker, bytes([i]*32), b'B'*32, push.now_ms()+86400000))
        return secret, payload, marker

    def request(self):
        obj = dict(action='delete', owner=self.owner, device='-', reason='-', certificate='-',
                   target='-', id='b'*32, time=str(cases.now()), origin=CASES)
        msg = '\n'.join(['spyder.cases.v1'] + [obj[k] for k in cases.WIRE_FIELDS]).encode()
        obj['signature'] = self.root.sign(msg).hex()
        self.assertEqual(cases.apply(self.inbox, cases.encoded(obj))[0], 200)
        self.ref = cases.pending(self.inbox)[0]['ref']
        cases.review(self.inbox, self.ref, self.review)
        erase.authorize(self.review, self.private, CASES, ORIGIN, 'production', self.order)

    def execute(self):
        erase.execute(self.order, self.config, self.policy, self.receipt)

    def test_delete_all_owner_routes_and_keep_unrelated_account(self):
        secret, payload, _ = self.grant(1)
        self.grant(2)
        other, _, marker = self.grant(3, 'a'*64)
        self.request()
        self.execute()
        receipt = push.read_private(self.receipt)
        self.assertEqual((receipt['ref'], receipt['scope'], receipt['decision']), (self.ref, 'push', 'deleted'))
        self.assertEqual(cases.pending(self.inbox)[0]['state'], 'reviewing')
        self.assertTrue(cases.receipt_digest(self.path, self.ref, 'push', 'deleted'))
        self.assertEqual(push.apply(self.db, secret, cases.encoded(dict(payload, sequence=2)))[0], 401)
        self.assertNotIn(self.owner.encode(), self.receipt.read_bytes())
        self.assertNotIn(payload['token'].encode(), self.db.read_bytes())
        with self.assertRaises(ValueError):
            self.grant(4)
        with push.write_db(self.db) as db:
            self.assertEqual(db.execute('SELECT credential FROM grants').fetchall(),
                             [(push.credential(other, 'a'*64),)])
            self.assertEqual(db.execute('SELECT COUNT(*) FROM assignments').fetchone()[0], 1)
        with push.write_db(self.state) as state:
            self.assertEqual(state.execute('SELECT device FROM seen').fetchall(), [(marker,)])
            self.assertEqual(state.execute('SELECT device FROM devices').fetchall(), [(marker,)])
        with self.assertRaises(FileNotFoundError):
            cases.attest(self.review, 'deleted', self.path, self.private, self.path/'closed.json')
        original = self.receipt.read_bytes()
        self.receipt.unlink()
        self.execute()
        self.assertEqual(original, self.receipt.read_bytes())

    def test_old_grants_require_revocation_or_proof(self):
        self.grant(1)
        with push.write_db(self.db) as db:
            for table in ('grant_subjects', 'erased_subjects', 'owner_salt'):
                db.execute('DROP TABLE '+table)
        self.assertEqual(push.migrate(self.db), 1)
        self.request()
        with self.assertRaises(ValueError):
            self.execute()
        old = self.path/'issued1.json'
        bad = self.path/'wrong.json'
        put(bad, dict(push.read_private(old), owner='3'*64))
        with self.assertRaises(ValueError):
            push.migrate(self.db, bad)
        self.assertFalse(self.receipt.exists())
        self.assertEqual(push.migrate(self.db, old), 0)
        self.execute()
        self.assertTrue(self.receipt.exists())

    def test_reject_modified_order_expired_review_and_active_worker(self):
        self.grant(1)
        self.request()
        packet = push.read_private(self.order)
        sig = packet['signature']
        put(self.order, dict(packet, signature=('2' if sig[0]!='2' else '1') + sig[1:]))
        with self.assertRaises(cases.InvalidSignature):
            self.execute()
        put(self.order, packet)
        with patch.object(cases, 'now', return_value=cases.now()+601), self.assertRaises(ValueError):
            self.execute()
        with erase.exclusive_worker(self.state), self.assertRaises(BlockingIOError):
            self.execute()
        with push.write_db(self.db) as db:
            self.assertEqual(db.execute('SELECT count(*) FROM grants').fetchone()[0], 1)
        self.assertFalse(self.receipt.exists())

    def test_denial_record_blocks_first_grant_even_for_no_current_lease(self):
        self.request()
        self.execute()
        with self.assertRaises(ValueError):
            self.grant(4)

    def test_only_the_reviewed_operation_and_audience_are_authorized(self):
        self.request()
        packet = push.read_private(self.review)
        for key, value in [('action','report'), ('owner','a'*64)]:
            put(self.review, dict(packet, request=dict(packet['request'], **{key:value})))
            with self.assertRaises(cases.ERRORS):
                erase.authorize(self.review, self.private, CASES, ORIGIN, 'production', self.path/'other.json')
        put(self.policy, dict(origin=ORIGIN, reviewer=raw(self.reviewer).hex()))
        with self.assertRaises(ValueError):
            self.execute()
        self.assertFalse(self.receipt.exists())

    def certificates(self, topic=push.TOPIC, days=5):
        # Entirely ephemeral local CA. Never trusted by Apple or a system store.
        ca = ec.generate_private_key(ec.SECP256R1())
        authority = x509.Name([x509.NameAttribute(x509.NameOID.COMMON_NAME, 'Synthetic local fixture'),
                               x509.NameAttribute(x509.NameOID.ORGANIZATION_NAME, 'Apple Inc.')])
        start = datetime.datetime.now(datetime.timezone.utc) - datetime.timedelta(seconds=60)

        def sign(key, subject, role=None, duration=10):
            b = (x509.CertificateBuilder().issuer_name(authority).subject_name(subject)
                 .serial_number(x509.random_serial_number()).public_key(key.public_key())
                 .not_valid_before(start).not_valid_after(start + datetime.timedelta(days=duration))
                 .add_extension(x509.SubjectKeyIdentifier.from_public_key(key.public_key()), critical=False)
                 .add_extension(x509.AuthorityKeyIdentifier.from_issuer_public_key(ca.public_key()), critical=False)
                 .add_extension(x509.KeyUsage(digital_signature=True, content_commitment=False,
                                              key_encipherment=False, data_encipherment=False,
                                              key_agreement=False, key_cert_sign=role is None, crl_sign=role is None,
                                              encipher_only=False, decipher_only=False), critical=True)
                 .add_extension(x509.BasicConstraints(ca=role is None, path_length=None), critical=True))
            if role is not None:
                b = b.add_extension(x509.ExtendedKeyUsage([role]), critical=False)
            if role == x509.ExtendedKeyUsageOID.SERVER_AUTH:
                b = b.add_extension(x509.SubjectAlternativeName([x509.DNSName(h[8:]) for h in (CASES,ORIGIN)]),
                                    critical=False)
            return b.sign(ca, hashes.SHA256()).public_bytes(serialization.Encoding.PEM)

        put(self.ca, sign(ca, authority))
        key = ec.generate_private_key(ec.SECP256R1())
        subject = x509.Name([x509.NameAttribute(x509.NameOID.COMMON_NAME, 'Apple Push Services: ' + topic),
                             x509.NameAttribute(x509.NameOID.USER_ID, topic)])
        put(self.provider, sign(key, subject, x509.ExtendedKeyUsageOID.CLIENT_AUTH, days)+pem(key))
        server = ec.generate_private_key(ec.SECP256R1())
        put(self.key, pem(server))
        put(self.tls, sign(server, x509.Name([x509.NameAttribute(x509.NameOID.COMMON_NAME, CASES[8:])]), x509.ExtendedKeyUsageOID.SERVER_AUTH))

    def stage(self):
        activation.stage(self.network, self.profile, self.provider, self.ca, self.public,
                         self.tls, self.key, self.ca, self.path/'stage')

    @unittest.skipUnless(sys.platform.startswith('linux') and os.path.exists('/usr/bin/curl'),
                         'Linux node checks')
    def test_validate_profile_tls_and_provider_before_staging(self):
        self.certificates(topic='wrong.topic')
        with self.assertRaises(ValueError):
            self.stage()
        self.certificates(days=1)
        with self.assertRaises(subprocess.CalledProcessError):
            self.stage()
        self.certificates()
        self.key.chmod(0o644)
        with self.assertRaises(ValueError):
            self.stage()
        self.key.chmod(0o600)
        self.stage()
        rendered = (self.path/'stage/spyder-messenger.conf').read_text()
        self.assertIn('proxy_pass http://127.0.0.1:7814/v1/cases;', rendered)
        self.assertIn('proxy_pass http://127.0.0.1:7813/v1/subscriptions;', rendered)
        self.assertNotIn('PRIVATE KEY', rendered)
        self.assertEqual(push.read_private(self.path/'stage/policy.json')['reviewer'], raw(self.reviewer).hex())
        with self.assertRaises(FileExistsError):
            self.stage()
        with self.assertRaises(ValueError):
            activation.proxy(ORIGIN, CASES, '/etc/test cert\n}', '/safe')

    @unittest.skipUnless(sys.platform.startswith('linux'), 'Linux node checks')
    def test_local_worker_when_built(self):
        path = os.getenv('SPYDER_PUSH_TEST_BINARY')
        if not path:
            self.skipTest('set SPYDER_PUSH_TEST_BINARY to the built Rust worker to test --dry-run')
        self.certificates()
        self.grant(1)
        before = hashlib.sha256(self.state.read_bytes()).digest()
        activation.check_worker(self.config, self.ca, Path(path))
        self.assertEqual(before, hashlib.sha256(self.state.read_bytes()).digest())

    def test_loopback_tls_routes_and_server_name(self):
        self.certificates()
        # The fixture only terminates local TLS. Each backend is the real server.
        def server(instance):
            self.addCleanup(instance.server_close)
            thread = threading.Thread(target=instance.serve_forever, kwargs={'poll_interval': 0.01}, daemon=True)
            thread.start()
            self.addCleanup(thread.join, 3)
            self.addCleanup(instance.shutdown)
            return instance.server_address

        addresses = {'/v1/cases': server(cases.LocalServer(self.inbox, 0)),
                     '/v1/subscriptions': server(push.LocalServer(self.db, 0))}

        class LocalTLS(BaseHTTPRequestHandler):
            def do_POST(self):
                with closing(http.client.HTTPConnection(*addresses[self.path], timeout=3)) as conn:
                    conn.request('POST', self.path, self.rfile.read(2),
                                 {'Host':self.headers['Host'], 'Content-Type':'application/json',
                                  'X-Forwarded-Proto':'https'})
                    response = conn.getresponse()
                    self.send_response_only(response.status)
                    self.send_header('Cache-Control', response.getheader('Cache-Control'))
                    self.end_headers()
                    self.wfile.write(response.read())

            def log_message(self, *args):
                pass

        srv = HTTPServer(('127.0.0.1', 0), LocalTLS)
        ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        ctx.load_cert_chain(self.tls, self.key)
        srv.socket = ctx.wrap_socket(srv.socket, server_side=True)
        host, port = server(srv)
        activation.probe(CASES[8:], '/v1/cases', self.ca, port)
        activation.probe(ORIGIN[8:], '/v1/subscriptions', self.ca, port)
        with self.assertRaises(ssl.SSLCertVerificationError):
            activation.probe('other.spyder-qa.org', '/v1/cases', self.ca, port)

    def test_install_script_and_systemd_syntax(self):
        subprocess.run(['bash', '-n', DEPLOY/'install-services.sh'], check=True)
        if sys.platform.startswith('linux') and shutil.which('systemd-analyze'):
            subprocess.run(['systemd-analyze', 'verify',
                            *(DEPLOY/'systemd'/('spyder-' + name + '.service')
                              for name in ('cases','push','subscriptions','erasure'))], check=True, timeout=20)

    def immediate(self):
        self.auto = self.path/'automatic.sqlite'
        cases.initialize(self.auto, CASES, self.public, immediate=True)

    def signed(self, action='delete', client='b'*32, root=None):
        key = root or self.root
        device = Ed25519PrivateKey.generate()
        deleting = action == 'delete'
        cert = key.sign(b'spyder.personal.device.v1\0' + raw(key) + raw(device) + b'\1')
        request = dict(action=action, owner=raw(key).hex(), device='-' if deleting else raw(device).hex(),
                       reason='other' if action == 'report' else '-', certificate='-' if deleting else cert.hex(),
                       target='e'*64 if action == 'report' else '-', id=client, time=str(cases.now()), origin=CASES)
        msg = '\n'.join(['spyder.cases.v1'] + [request[k] for k in cases.WIRE_FIELDS]).encode()
        request['signature'] = (key if deleting else device).sign(msg).hex()
        return request

    @staticmethod
    def complete(packet):
        ref = packet['ref']
        return dict(version=1, ref=ref, receipts=[
            dict(ref=ref, scope=scope, decision='deleted', evidence='verified ' + scope)
            for scope in cases.SCOPES['deleted']])

    def send(self, *args, **kwargs):
        return cases.apply(self.auto, cases.encoded(self.signed(*args, **kwargs)))

    @unittest.skipUnless(sys.platform.startswith('linux'), 'Unix peer credentials')
    def test_real_http_and_unix_coordinator_failure_then_immediate_success(self):
        import pwd
        coordinator = load('erase_account')
        unix = self.path/'erase.sock'
        try:
            service = coordinator.Server(str(unix), coordinator.Endpoint)
        except PermissionError as error:
            self.skipTest('AF_UNIX denied by this runner: ' + str(error))
        with service, patch.object(cases, 'ERASURE_SOCKET', str(unix)), \
                patch.object(pwd,'getpwnam', return_value=pwd.getpwuid(os.geteuid())):
            self.exercise_coordinator(coordinator, service)

    def test_http_and_loopback_coordinator_failure_then_immediate_success(self):
        coordinator = load('erase_account')
        with socketserver.TCPServer(('127.0.0.1', 0), coordinator.Endpoint) as service:
            def connect():
                return socket.create_connection(service.server_address, timeout=4)
            with patch.object(cases, 'connect_broker', side_effect=connect):
                self.exercise_coordinator(coordinator, service)

    def exercise_coordinator(self, coordinator, local):
        self.immediate()
        self.grant(1)
        self.grant(2, 'a'*64)
        with cases.LocalServer(self.auto, 0) as web:
            local.config = {}
            def post(*args):
                conn = http.client.HTTPConnection(*web.server_address, timeout=4)
                try:
                    conn.request('POST', '/v1/cases', cases.encoded(self.signed(*args)), {
                        'Host': CASES[8:], 'X-Forwarded-Proto':'https', 'Content-Type':'application/json'})
                    response = conn.getresponse()
                    return response.status, json.loads(response.read())
                finally:
                    conn.close()

            def handler(_, payload):
                packet = dict(ref=payload['ref'], request=payload['request'])
                answer = self.complete(packet)
                row = erase.erase_immediate(packet, self.config, self.policy)
                answer['receipts'] = [row if r['scope'] == 'push' else r for r in answer['receipts']]
                return answer

            with patch.object(coordinator, 'ready', side_effect=ValueError()) as ready, \
                    patch.object(coordinator, 'execute', side_effect=handler) as commit:
                for server in (web, local):
                    threading.Thread(target=server.serve_forever, args=(0.03,), daemon=True).start()
                try:
                    self.assertEqual(post('delete'), (503, {}))
                    self.assertEqual(post('status', cases.LATEST_DELETE), (404, {}))
                    self.assertFalse(commit.called)
                    self.assertEqual(cases.pending(self.auto), [])
                    self.assertEqual(post('report', 'c'*32)[0], 200)
                    ready.side_effect = None
                    cases.check_ready(self.auto)
                    with self.assertRaises(ValueError):
                        cases.check_ready(self.inbox)
                    result = post('delete')
                    self.assertEqual((result[0],result[1]['state']), (200,'deleted'))
                    self.assertEqual(cases.pending(self.auto), [])
                    self.assertEqual(post('delete'), result)
                    self.assertEqual(post('status', cases.LATEST_DELETE), result)
                    self.assertEqual(post('report', 'f'*32)[0], 403)
                    self.assertEqual(commit.call_count, 1)
                    self.assertEqual(ready.call_count, 3)
                    with push.write_db(self.db) as db:
                        self.assertEqual(db.execute('SELECT count(*) FROM grants').fetchone(), (1,))
                    with self.assertRaises(ValueError):
                        self.grant(4)
                finally:
                    web.shutdown()
                    local.shutdown()
        self.assertNotIn(self.owner.encode(), self.auto.read_bytes())

    def test_retries_require_all_receipts_and_refresh_after_expiry(self):
        self.immediate()
        accepted = []
        broken = True
        def dispatch(packet=None):
            if not packet:
                return dict(version=1, ready=True)
            accepted.append(packet['ref'])
            result = self.complete(packet)
            if broken:
                result['receipts'][-1] = result['receipts'][0]
            return result

        with patch.object(cases, 'broker', side_effect=dispatch), patch.object(cases,'now',return_value=1789000000) as clock:
            self.assertEqual(self.send('report', 'c'*32)[0], 200)
            self.assertEqual(self.send('report', 'c'*32, root=Ed25519PrivateKey.generate())[0], 200)
            self.assertEqual(self.send(), (503, {}))
            self.assertEqual(self.send('status', cases.LATEST_DELETE)[1]['state'], 'reviewing')
            self.assertEqual(self.send('report', 'e'*32)[0], 403)
            self.assertEqual(self.send('delete', 'e'*32)[0], 409)
            self.assertEqual([r['kind'] for r in cases.pending(self.auto)], ['report'])
            self.assertFalse(cases.retry_due(self.auto))
            clock.return_value += 2
            self.assertTrue(cases.retry_due(self.auto))
            self.assertEqual(len(accepted), 2)
            clock.return_value += 301
            self.assertTrue(cases.retry_due(self.auto))
            self.assertFalse(cases.retry_due(self.auto))
            self.assertEqual(self.send('status')[1]['state'], 'reviewing')
            self.assertEqual(len(accepted), 2)
            self.assertNotIn(self.owner.encode(), self.auto.read_bytes())
            broken = False
            result = self.send()
            self.assertEqual(result[1]['state'],'deleted')
            self.assertEqual(len(set(accepted)), 1)
            self.assertEqual(len(accepted), 3)
            self.assertEqual(self.send(), result)
            self.assertEqual(len(accepted), 3)
            clock.return_value += cases.RETENTION
            self.assertEqual(self.send('status')[0], 404)

    def test_automatic_retry_once_after_dispatch_failure_and_recovery(self):
        self.immediate()
        refs = []
        def dispatch(packet=None):
            if not packet:
                return dict(version=1, ready=True)
            refs.append(packet['ref'])
            if len(refs) == 1:
                raise TimeoutError
            return self.complete(packet)

        with patch.object(cases, 'broker', side_effect=dispatch), patch.object(cases,'now',return_value=1789000000) as clock:
            self.assertEqual(self.send(), (503, {}))
            self.assertEqual(self.send('status')[1]['state'],'reviewing')
            clock.return_value += 2
            self.assertTrue(cases.retry_due(self.auto))
            self.assertFalse(cases.retry_due(self.auto))
            self.assertEqual(self.send('status')[1]['state'],'deleted')
            self.assertEqual(refs, [refs[0], refs[0]])

    def test_push_immediate_requires_owner_and_correct_audience(self):
        self.grant(1)
        self.assertTrue(erase.check_ready(self.config, self.policy))
        request = self.signed()
        packet = dict(ref='a'*32, request=request)
        for obj in (self.signed('report'), self.signed('status'), dict(request, id='9'*32)):
            with self.assertRaises(cases.ERRORS):
                erase.erase_immediate(dict(packet, request=obj), self.config, self.policy)
        with patch.object(cases,'now', return_value=int(request['time'])+301), self.assertRaises(ValueError):
            erase.erase_immediate(packet, self.config, self.policy)
        with erase.exclusive_worker(self.state), self.assertRaises(BlockingIOError):
            erase.erase_immediate(packet, self.config, self.policy)
        receipt = erase.erase_immediate(packet, self.config, self.policy)
        self.assertEqual(receipt, erase.erase_immediate(packet, self.config, self.policy))
        put(self.config, dict(push.read_private(self.config), routes=[dict(token='b'*32)]))
        self.assertFalse(erase.check_ready(self.config, self.policy))

    @unittest.skipUnless(sys.platform.startswith('linux') and os.path.exists('/usr/bin/curl'), 'Linux node checks')
    def test_release_requires_explicit_immediate_profile(self):
        self.certificates()
        public = dict(push.read_private(self.network), anchor=dict(chain_id='network-release'))
        put(self.network, public)
        with self.assertRaises(ValueError):
            self.stage()
        services = dict(self.inputs, SpyderDeletionDays=0)
        put(self.profile, services)
        put(self.network, dict(public, pilot_services=services))
        with self.assertRaises(ValueError):
            self.stage()
        cfg = self.path/'erase.json'
        plan = dict(version=1, origin=CASES, systems=[dict(
            socket='/run/spyder-qa/operator.sock', key=raw(self.root).hex(),
            scopes=['account','sessions','directory','content','processors','backups'])])
        out = self.path/'stage'
        def stage():
            activation.stage(self.network, self.profile, self.provider, self.ca, self.public,
                             self.tls, self.key, self.ca, out, erasure=cfg)
        put(cfg, dict(plan, origin=ORIGIN))
        with self.assertRaises(ValueError):
            stage()
        put(cfg, plan)
        stage()
        self.assertEqual(push.read_private(out/'erasure.json'), plan)

    def test_coordinator_rejects_missing_or_untrusted_service_configuration(self):
        service = load('erase_account')
        cfg = self.path/'provider-config.json'
        provider = dict(socket='/run/spyder-qa/operator.sock', key=raw(self.root).hex(),
                        scopes=sorted(service.EXTERNAL))
        for systems in ([], [dict(provider, scopes=['account'])], [provider, provider],
                        [dict(provider, socket='https://spyder-qa.org')],
                        [dict(provider, key='0'*64)], [dict(provider, socket=str(service.SOCKET))],
                        [dict(provider, scopes=provider['scopes']+['push'])]):
            put(cfg, dict(version=1, origin=CASES, systems=systems))
            with self.subTest(systems=systems), self.assertRaises(ValueError):
                service.configuration(cfg)
        put(cfg, dict(version=1, origin=CASES, systems=[provider]))
        self.assertEqual(service.configuration(cfg)['origin'], CASES)
        cfg.chmod(0o644)
        with self.assertRaises(ValueError):
            service.configuration(cfg)

    def test_coordinator_validates_signed_rpc_and_every_replica(self):
        from types import SimpleNamespace
        service = load('erase_account')
        self.grant(1)
        owner_key, mirror_key = Ed25519PrivateKey.generate(), Ed25519PrivateKey.generate()
        systems = [
            dict(socket='/run/spyder-qa/account.sock', key=raw(owner_key).hex(), scopes=sorted(service.EXTERNAL)),
            dict(socket='/run/spyder-qa/mirror.sock', key=raw(mirror_key).hex(), scopes=['backups'])]
        cfg = self.path/'erasure.json'
        put(cfg, dict(version=1, origin=CASES, systems=systems))
        config = service.configuration(cfg)
        command = dict(version=1, ref='1'*32, request=self.signed())
        events = []
        reject = {}
        prior = {}

        def mail_erase(packet, *args):
            events.append('mailboxes')
            return dict(ref=packet['ref'], scope='mailboxes', decision='deleted', evidence='committed')

        mailbox = SimpleNamespace(check_ready=lambda *args: True, erase_immediate=mail_erase)

        class Handler(BaseHTTPRequestHandler):
            def log_message(self, *args):
                pass

            def do_POST(self):
                if self.path != '/v1/account-erasure':
                    return self.send_error(404)
                raw_body = self.rfile.read(int(self.headers['Content-Length']))
                body = push.object_only(raw_body)
                account = 'account' in body['scopes']
                key = owner_key if account else mirror_key
                role = 'account' if account else 'mirror'
                events.append(role + '-' + body['operation'])
                mode = reject.get(role)
                if mode == 'offline':
                    return self.send_error(503)
                if mode == 'wrong-key':
                    key = Ed25519PrivateKey.generate()
                proof = dict(request_sha256=cases.digest(raw_body),
                             result='ready' if body['operation']=='ready' else 'deleted',
                             scopes=body['scopes'], evidence_sha256=cases.digest(body['nonce'].encode()))
                if mode == 'wrong-scope':
                    proof['scopes'] = ['sessions']
                if mode == 'accepted-only':
                    proof['result'] = 'accepted'
                sig = key.sign(service.DOMAIN + cases.encoded(proof)).hex()
                reply = cases.encoded(dict(body=proof, signature=sig))
                if mode == 'replay':
                    reply = prior[role]
                else:
                    prior[role] = reply
                self.send_response(200)
                self.send_header('Content-Type','application/json')
                self.send_header('Content-Length',str(len(reply)))
                self.end_headers()
                self.wfile.write(reply)

        with HTTPServer(('127.0.0.1', 0), Handler) as remote:
            def connect_local(client):
                client.sock = socket.create_connection(remote.server_address, timeout=4)
            def sibling(name):
                return {'erase_mailbox': mailbox, 'remove_push': erase}[name]
            with patch.object(service, 'WORKER', self.config), patch.object(service, 'POLICY', self.policy), \
                    patch.object(service.LocalHTTP, 'connect', connect_local), patch.object(service, 'sibling', sibling):
                threading.Thread(target=remote.serve_forever, args=(0.02,), daemon=True).start()
                try:
                    service.ready(config)
                    for problem in ('replay', 'wrong-key', 'wrong-scope', 'accepted-only', 'offline'):
                        reject['mirror'] = problem
                        with self.subTest(problem=problem), self.assertRaises(cases.ERRORS):
                            service.ready(config)
                    reject.clear()
                    with self.assertRaises(cases.InvalidSignature):
                        service.execute(config, dict(command, request=dict(command['request'], id='a'*32)))
                    with self.assertRaises(ValueError):
                        service.execute(config, dict(command, request=self.signed('report')))
                    with self.assertRaises(ValueError):
                        service.execute(dict(config, origin=ORIGIN), command)
                    events.clear()
                    reject['account'] = 'wrong-key'
                    with self.assertRaises(cases.InvalidSignature):
                        service.execute(config, command)
                    self.assertEqual(events, ['account-erase'])
                    with push.write_db(self.db) as db:
                        self.assertEqual(db.execute('SELECT count(*) FROM grants').fetchone(), (1,))
                    reject.clear()
                    reject['mirror'] = 'offline'
                    events.clear()
                    with self.assertRaises(ValueError):
                        service.execute(config, command)
                    self.assertEqual(events, ['account-erase', 'mailboxes', 'mirror-erase'])
                    with push.write_db(self.db) as db:
                        self.assertEqual(db.execute('SELECT count(*) FROM grants').fetchone(), (0,))
                    reject.clear()
                    events.clear()
                    proof = service.execute(config, command)
                    self.assertEqual(events, ['account-erase', 'mailboxes', 'mirror-erase'])
                    digests = push.object_only(cases.validated_proof(proof, command['ref']))
                    self.assertEqual(set(digests), set(cases.SCOPES['deleted']))
                finally:
                    remote.shutdown()
