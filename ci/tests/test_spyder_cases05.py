"""Exercise signed client requests and human decisions against a temporary inbox."""
from concurrent.futures import ThreadPoolExecutor
from contextlib import closing
from http.client import HTTPConnection
from importlib.util import module_from_spec, spec_from_file_location
import json
from pathlib import Path
import shutil
import sqlite3
import subprocess
import sys
import tempfile
import threading
import unittest
from unittest.mock import patch

try:
    from cryptography.exceptions import InvalidSignature
    from cryptography.hazmat.primitives import serialization
    from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey
except ModuleNotFoundError as exc:
    if exc.name != 'cryptography':
        raise
    raise unittest.SkipTest('install cryptography for the operator inbox integration tests') from exc

ROOT = Path(__file__).resolve().parents[2]
SCRIPT = ROOT / 'deploy/messenger/cases.py'
spec = spec_from_file_location('case_api', SCRIPT)
api = module_from_spec(spec)
spec.loader.exec_module(api)
# Only used as an inert signed audience. HTTP tests connect strictly to loopback.
ORIGIN = 'https://safety.spyder-qa.org'
T = 1800000000
CID = 'abc3' * 8


def public(key):
    return key.public_key().public_bytes(serialization.Encoding.Raw, serialization.PublicFormat.Raw)


def write(path, data):
    path.write_bytes(data if isinstance(data, bytes) else json.dumps(data).encode())
    path.chmod(0o600)


def issue(root, device, action='report', cid=CID, **changes):
    owner = public(root)
    deletion = action == 'delete'
    obj = dict(action=action, origin=ORIGIN, owner=owner.hex(), id=cid, time=str(T),
               reason='other' if action == 'report' else '-', target='7'*64 if action == 'report' else '-',
               device='-' if deletion else public(device).hex(),
               certificate='-' if deletion else root.sign(
                   b'spyder.personal.device.v1\x00' + owner + public(device) + b'\x01').hex())
    obj.update(changes)
    message = ('spyder.cases.v1\n{origin}\n{action}\n{owner}\n{device}\n{id}\n{target}\n{reason}\n{time}'
               .format(**obj).encode('ascii'))
    obj['signature'] = (root if deletion else device).sign(message).hex()
    return obj


class Cases(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.base = Path(tmp.name).resolve()
        self.db = self.base/'cases.db'
        self.key = self.base/'reviewer.pem'
        self.pub = self.base/'public.pem'
        self.review = self.base/'review.json'
        self.sealed = self.base/'result.json'
        self.root = Ed25519PrivateKey.generate()
        self.device = Ed25519PrivateKey.generate()
        signer = Ed25519PrivateKey.generate()
        write(self.key, signer.private_bytes(serialization.Encoding.PEM, serialization.PrivateFormat.PKCS8,
                                            serialization.NoEncryption()))
        write(self.pub, signer.public_key().public_bytes(
            serialization.Encoding.PEM, serialization.PublicFormat.SubjectPublicKeyInfo))
        api.initialize(self.db, ORIGIN, self.pub)
        clock = patch.object(api, 'now', return_value=T)
        self.clock = clock.start()
        self.addCleanup(clock.stop)

    def submit(self, obj):
        return api.apply(self.db, json.dumps(obj).encode())

    def send(self, *args, **kw):
        return self.submit(issue(self.root, self.device, *args, **kw))

    def receipts(self, ref, decision):
        for scope in api.SCOPES[decision]:
            write(self.base/(scope + '.receipt'), dict(ref=ref, decision=decision, scope=scope,
                                                      evidence='test record for ' + scope))

    def test_status_requires_own_certificate_and_case_id(self):
        expected = 200, dict(id=CID, kind='report', state='received', updated=T)
        self.assertEqual(self.send(), expected)
        self.assertEqual(self.send('status'), expected)
        other = Ed25519PrivateKey.generate()
        self.assertEqual(self.submit(issue(other, self.device, 'status')), (404, {}))
        self.assertEqual(self.submit(issue(self.root, other, 'status')), expected)
        self.assertEqual(self.send('status', api.LATEST_DELETE), (404, {}))
        self.assertEqual(self.send('delete'), (409, {}))
        self.assertEqual(self.send(reason='spam'), (409, {}))
        self.assertEqual(self.send(target='d'*64), (409, {}))
        self.assertEqual(self.send('delete', '2'*32)[0], 200)
        self.assertEqual(self.send('delete', '1'*32), (409, {}))
        self.assertEqual(self.send('status', api.LATEST_DELETE)[1]['id'], '2'*32)

    def test_bad_signatures_roles_and_freshness(self):
        report = issue(self.root, self.device)
        wrong = Ed25519PrivateKey.generate()
        for changes in [dict(id='a'*32), dict(target='b'*64), dict(reason='spam'), dict(time=str(T+1)),
                        dict(origin='https://other.spyder-qa.org'), dict(owner=public(wrong).hex()),
                        dict(device=public(wrong).hex()), dict(certificate=self.root.sign(
                            b'spyder.personal.device.v1\0'+public(self.root)+public(self.device)+b'\2').hex())]:
            self.assertEqual(self.submit(dict(report, **changes)), (401, {}))
        deletion = issue(self.root, self.device, 'delete')
        self.assertEqual(self.submit(dict(deletion, signature=report['signature'])), (401, {}))
        self.assertEqual(self.submit(dict(deletion, device=report['device'],
                                          certificate=report['certificate'])), (400, {}))
        self.assertEqual(self.send(origin='https://other.spyder-qa.org'), (403, {}))
        self.assertEqual(self.send(time=str(T - 301)), (403, {}))
        self.assertEqual(self.send(time=str(T + 301)), (403, {}))
        self.assertEqual(api.pending(self.db), [])
        self.assertEqual(self.send(time=str(T + 300))[0], 200)

    def test_closed_schema_no_arbitrary_message_content(self):
        report = issue(self.root, self.device)
        for changes in [dict(text='test'), dict(id='0'*32), dict(id='ABC3'*8), dict(target=report['owner']),
                        dict(reason='url'), dict(target='0'*64), dict(device='-'), dict(reason=[]), dict(time=T),
                        dict(origin='https://safety.example.org'), dict(origin=ORIGIN + '/'), dict(action='erase')]:
            self.assertEqual(self.submit(dict(report, **changes)), (400, {}))
        for raw in [b'{}', b'\xff', b'a'*(api.BODY_LIMIT+1), b'['*1500, b'{"id":"a",'+json.dumps(report).encode()[1:]]:
            self.assertEqual(api.apply(self.db, raw), (400, {}))
        self.assertEqual(self.send('status', target='9'*64), (400, {}))
        self.assertEqual(self.send('delete', reason='spam'), (400, {}))
        self.assertEqual(self.send('delete', api.LATEST_DELETE), (400, {}))
        self.assertEqual(api.pending(self.db), [])

    def test_parallel_retries_and_daily_limit_do_not_block_deletion(self):
        with ThreadPoolExecutor(max_workers=6) as pool:
            rows = list(pool.map(lambda i: self.send(time=str(T+i)), range(12)))
        self.assertTrue(all(v == rows[0] and v[0] == 200 for v in rows))
        self.assertEqual(len(api.pending(self.db)), 1)
        for i in range(1, 10):
            self.assertEqual(self.send(cid=f'{i:032x}')[0], 200)
        self.assertEqual(self.send(cid='2'*32)[0], 429)
        self.assertEqual(self.send(), rows[0])
        self.assertEqual(self.send('delete', '2'*32)[0], 200)
        self.clock.return_value = T + api.DAY
        self.assertEqual(self.send(cid='3'*32, time=str(self.clock.return_value))[0], 200)
        self.assertEqual(len(api.pending(self.db, 10)), 2)

    def test_deletion_requires_review_and_complete_evidence_then_scrubs_packet(self):
        self.assertEqual(self.send('delete')[0], 200)
        ref = api.pending(self.db)[0]['ref']
        self.assertNotIn(public(self.root).hex(), str(api.pending(self.db)))
        write(self.review, b'no overwrite')
        with self.assertRaises(FileExistsError):
            api.review(self.db, ref, self.review)
        self.assertEqual(self.send('status')[1]['state'], 'received')
        self.review.unlink()
        api.review(self.db, ref, self.review)
        self.assertEqual(self.send('status')[1]['state'], 'reviewing')
        self.receipts(ref, 'deleted')
        for decision in ['resolved', 'reviewing']:
            with self.assertRaises(ValueError):
                api.attest(self.review, decision, self.base, self.key, self.sealed)
        (self.base/'push.receipt').unlink()
        with self.assertRaises(FileNotFoundError):
            api.attest(self.review, 'deleted', self.base, self.key, self.sealed)
        self.receipts('1'*32, 'deleted')
        with self.assertRaises(ValueError):
            api.attest(self.review, 'deleted', self.base, self.key, self.sealed)
        self.receipts(ref, 'deleted')
        api.attest(self.review, 'deleted', self.base, self.key, self.sealed)
        self.clock.return_value += 90
        api.close_case(self.db, self.sealed)
        expected = 200, dict(id=CID, state='deleted', kind='delete', updated=T+90)
        self.assertEqual(self.send('status', api.LATEST_DELETE), expected)
        self.assertEqual(self.send('delete'), expected)
        self.assertEqual(api.pending(self.db), [])
        with self.assertRaises(ValueError):
            api.close_case(self.db, self.sealed)
        with closing(sqlite3.connect(self.db)) as db:
            self.assertEqual(db.execute('SELECT packet,evidence FROM cases').fetchone(), (None, self.sealed.read_bytes()))
        self.assertNotIn(public(self.root).hex().encode(), self.db.read_bytes())
        self.clock.return_value += api.RETENTION - 1
        self.assertEqual(self.send('status', time=str(self.clock.return_value)), expected)
        self.clock.return_value += 1
        self.assertEqual(self.send('status', time=str(self.clock.return_value)), (404, {}))
        self.assertEqual(self.send('delete'), (403, {}))

    def test_report_tampered_resolution_fails_and_pending_cases_survive_pruning(self):
        self.send()
        self.send('delete', '1'*32)
        ref = api.pending(self.db)[0]['ref']
        api.review(self.db, ref, self.review)
        self.receipts(ref, 'resolved')
        api.attest(self.review, 'resolved', self.base, self.key, self.sealed)
        data = json.loads(self.sealed.read_bytes())
        data['body']['decision'] = 'deleted'
        wrong = self.base/'wrong'
        write(wrong, data)
        with self.assertRaises(InvalidSignature):
            api.close_case(self.db, wrong)
        self.assertEqual(self.send('status')[1]['state'], 'reviewing')
        api.close_case(self.db, self.sealed)
        self.assertEqual(self.send('status')[1]['state'], 'resolved')
        self.clock.return_value += 2 * api.RETENTION
        self.assertEqual([x['kind'] for x in api.pending(self.db)], ['delete'])

    def test_private_permissions_and_audiences(self):
        for origin in ['http://a.org', 'https://localhost', 'https://never.test', 'https://127.0.0.1',
                       'https://a.org:443', 'https://A.org', 'https://a.org/', 'https://foo.example.net']:
            with self.assertRaises(ValueError):
                api.initialize(self.base/'never.db', origin, self.pub)
        self.assertEqual(self.db.stat().st_mode & 0o777, 0o600)
        self.pub.chmod(0o644)
        with self.assertRaises(ValueError):
            api.initialize(self.base/'never.db', ORIGIN, self.pub)
        alias = self.base/'symlink'
        alias.symlink_to(self.db)
        with self.assertRaises(ValueError):
            api.pending(alias)
        self.db.chmod(0o644)
        with self.assertRaises(ValueError):
            self.send()

    def test_local_cli_private_handoff_and_decline(self):
        def cli(*args):
            return subprocess.check_output([sys.executable, '-I', '-B', str(SCRIPT), *map(str, args)])
        self.clock.return_value = int(api.time.time())
        self.send(time=str(self.clock.return_value))
        ref = json.loads(cli('pending', self.db))[0]['ref']
        self.assertEqual(cli('review', self.db, ref, self.review), b'')
        self.receipts(ref, 'declined')
        self.assertEqual(cli('attest', self.review, 'declined', self.base, self.key, self.sealed), b'')
        self.assertEqual(cli('close', self.db, self.sealed), b'')
        self.assertEqual(json.loads(cli('pending', self.db)), [])
        with closing(sqlite3.connect(self.db)) as db:
            self.assertEqual(db.execute('SELECT state FROM cases').fetchone(), ('declined',))

    def test_http_loopback_requires_https_proxy_and_no_cache(self):
        with api.LocalServer(self.db, 0) as server:
            thread = threading.Thread(target=server.serve_forever, kwargs={'poll_interval': 0.01})
            thread.start()
            try:
                def send(route='/v1/cases', body=None, **headers):
                    defaults = {'Host': ORIGIN[8:], 'X-Forwarded-Proto': 'https', 'Content-Type': 'application/json'}
                    if body is None:
                        body = json.dumps(issue(self.root, self.device)).encode()
                    with closing(HTTPConnection(*server.server_address, timeout=3)) as client:
                        client.request('POST', route, body=body, headers={**defaults, **headers})
                        result = client.getresponse()
                        self.assertEqual(result.getheader('Cache-Control'), 'no-store')
                        return result.status, json.loads(result.read())
                self.assertEqual(send('/v1/cases?test=1'), (404, {}))
                self.assertEqual(send('/v1/review'), (404, {}))
                self.assertEqual(send(Host='wrong.org'), (404, {}))
                self.assertEqual(send(**{'X-Forwarded-Proto':'http'}), (404, {}))
                self.assertEqual(send(**{'Content-Type':'text/plain'}), (400, {}))
                self.assertEqual(send(body=b'*'*(api.BODY_LIMIT+1)), (413, {}))
                self.assertEqual(send(), (200, dict(id=CID, kind='report', state='received', updated=T)))
            finally:
                server.shutdown()
                thread.join()

    @unittest.skipUnless(shutil.which('swiftc'), 'Swift toolchain required for wire interoperability')
    def test_apple_client_generates_the_exact_payload_for_all_operations(self):
        driver = self.base/'wire.swift'
        driver.write_text(r"""
import Foundation
@main struct Wire {
    static func main() throws {
        let a = CommandLine.arguments
        if a[1] == "read" {
            let response = try SpyderCaseReceipt.decode(Data(a[2].utf8), expectedID: a[3], kind: a[4])
            precondition(response.state == "received")
            return
        }
        let obj = try SpyderCaseRequest(origin: a[1], action: a[2], owner: a[3], id: a[4],
                                        target: a[5], reason: a[6])
        let (bytes, fields) = try obj.fields(device: a[7], certificate: a[8], seconds: Int64(a[9])!)
        print(bytes.base64EncodedString())
        print(String(decoding: try JSONEncoder().encode(fields), as: UTF8.self))
    }
}
""")
        exe = self.base/'wire'
        subprocess.run(['swiftc', '-j', '1', str(ROOT/'Packages/SpyderCore/Sources/SpyderCore/ServiceCase.swift'),
                        str(ROOT/'Console/Security/SpyderCaseLedger.swift'),
                        str(driver), '-o', str(exe)], check=True)
        import base64
        for action, cid in [('report', CID), ('delete', '1'*32), ('status', api.LATEST_DELETE)]:
            expected = issue(self.root, self.device, action, cid)
            args = [expected[k] for k in ('origin','action','owner','id','target','reason','device','certificate','time')]
            message, fields = subprocess.check_output([str(exe), *args]).splitlines()
            key = self.root if action == 'delete' else self.device
            obj = dict(json.loads(fields), signature=key.sign(base64.b64decode(message)).hex())
            self.assertEqual(obj, expected)
            code, response = self.submit(obj)
            self.assertEqual(code, 200)
            subprocess.run([str(exe), 'read', json.dumps(response), CID if action == 'report' else '1'*32,
                            'report' if action == 'report' else 'delete'], check=True)
