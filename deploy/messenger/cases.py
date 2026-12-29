#!/usr/bin/env python3
"""Signed abuse inbox and verified erasure. Run behind TLS."""
import argparse
import hashlib
import hmac
import http.client
import socket
import struct
from http.server import HTTPServer
import importlib.util
import json
import os
from pathlib import Path
import re
import secrets
import sqlite3
import stat
import threading
import time

from cryptography.exceptions import InvalidSignature, UnsupportedAlgorithm
from cryptography.hazmat.primitives import serialization
from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey, Ed25519PublicKey

# Load exactly the sibling file even when the process is launched with python -I.
_spec = importlib.util.spec_from_file_location('spyder_gateway', Path(__file__).with_name('subscriptions.py'))
gateway = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(gateway)
require = gateway.require

DAY = 86400
RETENTION = 30 * DAY
BODY_LIMIT = 2048
LATEST_DELETE = '0' * 32
WIRE_FIELDS = ('origin', 'action', 'owner', 'device', 'id', 'target', 'reason', 'time')
REASONS = ('spam', 'impersonation', 'harassment', 'other')
DECISION_DOMAIN = b'spyder.cases.decision.v1\0'
SCOPES = {
    'declined': ('review',),
    'resolved': ('moderation',),
    'deleted': ('account', 'sessions', 'directory', 'mailboxes', 'push', 'content', 'processors', 'backups')
}
ERRORS = (ValueError, TypeError, sqlite3.Error, RecursionError, OSError, InvalidSignature, UnsupportedAlgorithm)


def now():
    return int(time.time())


def encoded(value):
    return json.dumps(value, sort_keys=True, separators=(',', ':')).encode('ascii')


def digest(data):
    return hashlib.sha256(data).hexdigest()


def valid_hex(value, width=64):
    return isinstance(value, str) and re.fullmatch('[0-9a-f]{%d}' % width, value) and bool(value.strip('0'))


def valid_origin(value):
    if not isinstance(value, str) or not value.startswith('https://'):
        return False
    host = value[8:]
    labels = host.split('.')
    reserved = ('localhost','local','test','invalid','example','example.org','example.net','example.com','internal','onion','workers.dev')
    return (len(host) <= 253 and len(labels) >= 2 and bool(re.fullmatch('[a-z]{2,63}', labels[-1]))
            and not any(host == suffix or host.endswith('.' + suffix) for suffix in reserved)
            and all(re.fullmatch('[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?', label) for label in labels))


def verify_request(obj):
    """Authenticate the exact operation. Freshness is checked under the DB lock."""
    require(set(obj) == set(WIRE_FIELDS) | {'signature', 'certificate'}
            and all(type(v) is str for v in obj.values()))
    action = obj['action']
    require(action in ('report', 'delete', 'status') and valid_origin(obj['origin'])
            and valid_hex(obj['owner']) and valid_hex(obj['signature'], 128)
            and re.fullmatch('[1-9][0-9]{0,10}', obj['time']))
    require(valid_hex(obj['id'], 32) or (action == 'status' and obj['id'] == LATEST_DELETE))
    if action == 'report':
        require(valid_hex(obj['target']) and obj['target'] != obj['owner'] and obj['reason'] in REASONS)
    else:
        require(obj['target'] == obj['reason'] == '-')
    owner = bytes.fromhex(obj['owner'])
    signer = Ed25519PublicKey.from_public_bytes(owner)
    if action == 'delete':
        # A device certificate alone is never a deletion authorization.
        require(obj['device'] == obj['certificate'] == '-')
    else:
        require(valid_hex(obj['device']) and valid_hex(obj['certificate'], 128))
        device = bytes.fromhex(obj['device'])
        signer.verify(bytes.fromhex(obj['certificate']), b'spyder.personal.device.v1\0' + owner + device + b'\1')
        signer = Ed25519PublicKey.from_public_bytes(device)
    message = '\n'.join(['spyder.cases.v1'] + [obj[k] for k in WIRE_FIELDS]).encode('ascii')
    signer.verify(bytes.fromhex(obj['signature']), message)


def private(path, new=False):
    p = gateway.private_path(path, create=new)
    for f, mode in [(p.parent, 0o700)] + ([] if new else [(p, 0o600)]):
        info = f.lstat()
        require(info.st_uid == os.geteuid() and stat.S_IMODE(info.st_mode) == mode)
    return p


def read(path, limit=16384):
    with os.fdopen(os.open(private(path), os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK), 'rb') as f:
        data = f.read(limit + 1)
        require(0 < len(data) <= limit)
        return data


def initialize(path, origin, public_pem, *, immediate=False):
    require(type(immediate) is bool)
    require(valid_origin(origin))
    key = serialization.load_pem_public_key(read(public_pem))
    require(isinstance(key, Ed25519PublicKey))
    public = key.public_bytes(serialization.Encoding.Raw, serialization.PublicFormat.Raw)
    require(any(public))
    gateway.create_private(private(path, True), b'')
    with gateway.write_db(path) as db:
        db.execute("""CREATE TABLE config (id INTEGER PRIMARY KEY CHECK(id=1),origin TEXT,review_key BLOB,
                      salt BLOB, immediate INTEGER NOT NULL CHECK(immediate IN (0,1)))""")
        db.execute('INSERT INTO config VALUES (1,?,?,?,?)', (origin, public, secrets.token_bytes(32), int(immediate)))
        db.execute("""CREATE TABLE cases (
            seq INTEGER PRIMARY KEY, ref TEXT UNIQUE NOT NULL, subject BLOB NOT NULL, client TEXT NOT NULL,
            intent BLOB NOT NULL, kind TEXT NOT NULL CHECK(kind IN ('report','delete')),
            state TEXT NOT NULL CHECK(state IN ('received','reviewing','declined','resolved','deleted')),
            created INTEGER NOT NULL, updated INTEGER NOT NULL, packet BLOB, evidence BLOB,
            UNIQUE(subject,client),
            CHECK ((state IN ('received','reviewing') AND packet IS NOT NULL AND evidence IS NULL) OR
                   (state NOT IN ('received','reviewing') AND packet IS NULL AND evidence IS NOT NULL)))""")
        db.execute('CREATE INDEX limits_by_owner ON cases(subject,kind,created)')
        db.execute('CREATE INDEX retention ON cases(updated) WHERE packet IS NULL')
        db.execute('CREATE INDEX pending ON cases(seq) WHERE packet IS NOT NULL')
        if immediate:
            db.execute("""CREATE TABLE erasures(
                ref TEXT PRIMARY KEY, subject BLOB NOT NULL UNIQUE, client TEXT NOT NULL,
                updated INTEGER NOT NULL, packet BLOB, lease BLOB, due INTEGER,
                attempt INTEGER NOT NULL DEFAULT 0, proof BLOB,
                CHECK (proof IS NULL OR (packet IS NULL AND lease IS NULL AND due IS NULL)))""")
            db.execute('CREATE INDEX erasures_by_due ON erasures(due) WHERE packet IS NOT NULL')
            db.execute('CREATE INDEX erasure_retention ON erasures(updated) WHERE proof IS NOT NULL')


def settings(db):
    row = db.execute('SELECT origin,review_key,salt FROM config WHERE id=1').fetchone()
    require(row and valid_origin(row[0]) and len(row[1]) == len(row[2]) == 32)
    return row


def prune(db, t):
    db.execute('DELETE FROM cases WHERE packet IS NULL AND updated<=?', (t - RETENTION,))
    if automatic(db):
        db.execute('DELETE FROM erasures WHERE proof IS NOT NULL AND updated<=?', (t - RETENTION,))


ERASURE_SOCKET = '/run/spyder-erasure/execute.sock'
ERASURE_TIMEOUT = 16
MAX_REPLY = 16384


def automatic(db):
    # A database deployed before either mode existed is a reviewed pilot.
    # A missing job table for an immediate database must never downgrade it.
    if not any(col[1] == 'immediate' for col in db.execute('PRAGMA table_info(config)')):
        require(not db.execute("SELECT 1 FROM sqlite_master WHERE name='erasures'").fetchone())
        return False
    mode, = db.execute('SELECT immediate FROM config WHERE id=1').fetchone()
    require(mode in (0, 1))
    return bool(mode)


def connect_broker():
    # The Unix socket does not trust other local processes or network peers.
    from pwd import getpwnam
    sock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    try:
        sock.settimeout(ERASURE_TIMEOUT)
        sock.connect(ERASURE_SOCKET)
        peer = sock.getsockopt(socket.SOL_SOCKET, socket.SO_PEERCRED, struct.calcsize('3i'))
        require(struct.unpack('3i', peer)[1] == getpwnam('spyder-mailbox').pw_uid)
        return sock
    except BaseException:
        sock.close()
        raise


def broker(packet=None):
    ready = packet is None
    payload = b'' if ready else encoded(dict(version=1, **packet))
    route = 'GET /v1/ready' if ready else 'POST /v1/erase'
    header = (route + ' HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n'
              'Content-Type: application/json\r\nContent-Length: ' + str(len(payload)) + '\r\n\r\n')
    with connect_broker() as sock:
        sock.sendall(header.encode('ascii') + payload)
        with http.client.HTTPResponse(sock) as response:
            response.begin()
            size = response.getheader('Content-Length', '')
            require(response.status == 200 and not response.getheader('Transfer-Encoding')
                    and re.fullmatch('[1-9][0-9]{0,4}', size) and int(size) <= MAX_REPLY)
            raw = response.read(int(size))
            require(len(raw) == int(size))
    return gateway.object_only(raw)


def validated_proof(result, ref):
    require(isinstance(result, dict) and set(result) == {'version','ref','receipts'}
            and type(result['version']) is int and result['version'] == 1 and result['ref'] == ref
            and isinstance(result['receipts'], list) and len(result['receipts']) == len(SCOPES['deleted']))
    hashes = {}
    for item in result['receipts']:
        require(isinstance(item, dict) and set(item) == {'ref','scope','decision','evidence'}
                and item['ref'] == ref and item['decision'] == 'deleted'
                and item['scope'] in SCOPES['deleted'] and item['scope'] not in hashes
                and isinstance(item['evidence'], str) and item['evidence'].strip())
        hashes[item['scope']] = digest(encoded(item))
    require(set(hashes) == set(SCOPES['deleted']))
    return encoded(hashes)


def deletion_status(row):
    ref, client, updated, proof = row
    return 200, dict(id=client, kind='delete', state='deleted' if proof else 'reviewing', updated=updated)


def deletion_for(db, subject):
    return db.execute('SELECT ref,client,updated,proof FROM erasures WHERE subject=?', (subject,)).fetchone()


def perform(path, ref, lease, obj):
    # No inbox lock is held over the network. A crashed process loses its
    # lease, and a retry always carries the same operation reference.
    proof = None
    try:
        verify_request(obj)
        require(obj['action'] == 'delete' and abs(now() - int(obj['time'])) <= 300)
        proof = validated_proof(broker(dict(ref=ref, request=obj)), ref)
    except ERRORS + (KeyError, http.client.HTTPException):
        pass
    with gateway.write_db(private(path)) as db:
        if proof is None:
            db.execute("""UPDATE erasures SET lease=NULL, attempt=min(attempt+1,6),
                          due=? + min(60, 2 << attempt) WHERE ref=? AND lease=?""", (now(), ref, lease))
            return 503, {}
        t = now()
        require(db.execute("""UPDATE erasures SET packet=NULL, proof=?, updated=?, lease=NULL, due=NULL
                              WHERE ref=? AND lease=? AND proof IS NULL""", (proof, t, ref, lease)).rowcount == 1)
        return 200, dict(id=obj['id'], kind='delete', state='deleted', updated=t)


def require_ready():
    ready = broker()
    require(isinstance(ready, dict) and set(ready) == {'version','ready'} and type(ready['version']) is int
            and ready['version'] == 1 and ready['ready'] is True)


def check_ready(path):
    with gateway.write_db(private(path)) as db:
        require(automatic(db))
        settings(db)
        db.execute('SELECT ref,subject,packet,due,proof FROM erasures LIMIT 0')
    require_ready()


def begin_deletion(path, obj):
    try:
        require_ready()
    except ERRORS + (KeyError, http.client.HTTPException):
        return 503, {}
    with gateway.write_db(private(path)) as db:
        origin, _, salt = settings(db)
        t = now()
        require(automatic(db) and obj['origin'] == origin and abs(t - int(obj['time'])) <= 300)
        subject = hmac.digest(salt, bytes.fromhex(obj['owner']), 'sha256')
        client = obj['id']
        row = deletion_for(db, subject)
        if row:
            if row[1] != client:
                return 409, {}
            if row[3]:
                return deletion_status(row)
            ref = row[0]
        else:
            if db.execute('SELECT 1 FROM cases WHERE subject=? AND client=?', (subject,client)).fetchone():
                return 409, {}
            if db.execute('SELECT count(*) FROM erasures').fetchone()[0] >= 100000:
                return 503, {}
            ref = secrets.token_hex(16)
            db.execute('INSERT INTO erasures(ref,subject,client,updated) VALUES(?,?,?,?)',
                       (ref, subject, client, t))
            # Remove authored reports atomically with the durable request.
            # Reports filed by others must remain available for moderation.
            db.execute("DELETE FROM cases WHERE subject=? AND kind='report'", (subject,))
        lease = secrets.token_bytes(16)
        count = db.execute("""UPDATE erasures SET packet=?,lease=?,due=?,attempt=0 WHERE ref=?
                              AND proof IS NULL AND (lease IS NULL OR due<=?)""",
                           (encoded(obj), lease, t + 2*ERASURE_TIMEOUT, ref, t)).rowcount
        if not count:
            return 503, {}
    return perform(path, ref, lease, obj)


def retry_due(path):
    with gateway.write_db(private(path)) as db:
        if not automatic(db):
            return False
        t = now()
        row = db.execute("""SELECT ref,packet,subject,client FROM erasures
                          WHERE packet IS NOT NULL AND due<=? ORDER BY due LIMIT 1""", (t,)).fetchone()
        if row is None:
            return False
        ref, raw, subject, client = row
        obj = gateway.object_only(raw)
        origin, _, salt = settings(db)
        require(obj['origin'] == origin and obj['id'] == client
                and hmac.compare_digest(hmac.digest(salt, bytes.fromhex(obj['owner']), 'sha256'), subject))
        if abs(t - int(obj['time'])) > 300:
            # No extension of authority. Only a new owner signature for this
            # same client ID can resume an expired request.
            db.execute('UPDATE erasures SET packet=NULL,lease=NULL,due=NULL WHERE ref=?', (ref,))
            return True
        lease = secrets.token_bytes(16)
        db.execute('UPDATE erasures SET lease=?,due=? WHERE ref=?', (lease, t + 2*ERASURE_TIMEOUT, ref))
    perform(path, ref, lease, obj)
    return True


def retry_batch(path):
    try:
        for _ in range(8):
            if not retry_due(path):
                break
    except ERRORS + (KeyError, http.client.HTTPException):
        # Do not print signed requests, database paths or service evidence.
        pass


def apply(path, body):
    try:
        require(0 < len(body) <= BODY_LIMIT)
        obj = gateway.object_only(body)
        verify_request(obj)
    except InvalidSignature:
        return 401, {}
    except (RecursionError, ValueError):
        return 400, {}

    action, client = obj['action'], obj['id']
    with gateway.write_db(private(path)) as db:
        origin, _, salt = settings(db)
        t = now()
        if origin != obj['origin'] or abs(t - int(obj['time'])) > 300:
            return 403, {}
        # Terminal rows contain no original request, owner ID, target or certificate.
        subject = hmac.digest(salt, bytes.fromhex(obj['owner']), 'sha256')
        intent = hmac.digest(salt, encoded([obj[k] for k in ('owner','id','action','target','reason')]), 'sha256')
        prune(db, t)
        instant = automatic(db)
        if instant:
            job = deletion_for(db, subject)
            if job and action == 'report':
                return 403, {}
            if job and action == 'status' and client in (LATEST_DELETE, job[1]):
                return deletion_status(job)
            if job and action == 'delete':
                if client != job[1]:
                    return 409, {}
                if job[3]:
                    return deletion_status(job)
        if not (instant and action == 'delete'):
            query = 'SELECT client,kind,state,updated,intent FROM cases WHERE subject=? AND '
            if client == LATEST_DELETE:
                row = db.execute(query + "kind='delete' ORDER BY seq DESC LIMIT 1", (subject,)).fetchone()
            else:
                row = db.execute(query + 'client=?', (subject, client)).fetchone()
            if row:
                if action != 'status' and not hmac.compare_digest(row[4], intent):
                    return 409, {}
                return 200, dict(id=row[0], kind=row[1], state=row[2], updated=row[3])
            if action == 'status':
                return 404, {}
            if action == 'delete' and db.execute(
                    "SELECT 1 FROM cases WHERE subject=? AND kind='delete' AND packet IS NOT NULL", (subject,)).fetchone():
                return 409, {}
            daily = db.execute('SELECT count(*) FROM cases WHERE subject=? AND kind=? AND created>?',
                               (subject, action, t - DAY)).fetchone()[0]
            if daily >= (10 if action == 'report' else 3):
                return 429, {}
            # Reserve room for erasure even if the report inbox is overwhelmed.
            if db.execute('SELECT count(*) FROM cases').fetchone()[0] >= (90000 if action == 'report' else 100000):
                return 503, {}
            db.execute("""INSERT INTO cases(ref,subject,client,intent,kind,state,created,updated,packet)
                          VALUES (?,?,?,?,?,'received',?,?,?)""",
                       (secrets.token_hex(16), subject, client, intent, action, t, t, encoded(obj)))
            return 200, dict(id=client, kind=action, state='received', updated=t)
    return begin_deletion(path, obj)


def pending(path, after=0):
    with gateway.write_db(private(path)) as db:
        prune(db, now())
        rows = db.execute('SELECT seq,ref,kind,state,created FROM cases '
                          'WHERE packet IS NOT NULL AND seq>? ORDER BY seq LIMIT 100', (after,))
        return [dict(seq=seq, ref=ref, kind=kind, state=state, created=t) for seq, ref, kind, state, t in rows]


def packet_for_review(db, ref):
    require(valid_hex(ref, 32))
    row = db.execute('SELECT packet,created FROM cases WHERE ref=? AND packet IS NOT NULL', (ref,)).fetchone()
    require(row)
    obj = gateway.object_only(row[0])
    verify_request(obj)
    require(obj['origin'] == settings(db)[0] and abs(row[1] - int(obj['time'])) <= 300)
    return encoded(dict(ref=ref, created=row[1], request=obj))


def review(path, ref, output):
    # An interrupted handoff can be exported again without restarting the clock.
    with gateway.write_db(private(path)) as db:
        packet = packet_for_review(db, ref)
        db.execute("UPDATE cases SET state='reviewing',updated=? WHERE ref=? AND state='received'", (now(), ref))
        gateway.create_private(private(output, True), packet)


def validate_decision(action, decision):
    require(decision in ('declined', 'resolved' if action == 'report' else 'deleted'))


def receipt_digest(directory, ref, scope, decision):
    raw = read(Path(directory) / (scope + '.receipt'), 1024 * 1024)
    obj = gateway.object_only(raw)
    require(set(obj) == {'ref', 'scope', 'decision', 'evidence'}
            and obj['ref'] == ref and obj['scope'] == scope and obj['decision'] == decision
            and isinstance(obj['evidence'], str) and obj['evidence'].strip())
    return digest(raw)


def attest(review_file, decision, receipts, key_file, output):
    """Offline only. The reviewer decides after checking each service receipt."""
    packet = read(review_file)
    case = gateway.object_only(packet)
    require(set(case) == {'ref', 'created', 'request'} and valid_hex(case['ref'], 32)
            and isinstance(case['request'], dict) and type(case['created']) is int)
    obj = case['request']
    verify_request(obj)
    require(obj['action'] in ('delete', 'report') and abs(case['created'] - int(obj['time'])) <= 300)
    validate_decision(obj['action'], decision)
    proof = {scope: receipt_digest(receipts, case['ref'], scope, decision)
             for scope in SCOPES[decision]}
    require(len(set(proof.values())) == len(proof))
    body = dict(ref=case['ref'], packet=digest(packet), decision=decision, receipts=proof, time=now())
    key = serialization.load_pem_private_key(read(key_file), password=None)
    require(isinstance(key, Ed25519PrivateKey))
    signature = key.sign(DECISION_DOMAIN + encoded(body)).hex()
    gateway.create_private(private(output, True), encoded(dict(body=body, signature=signature)))


def close_case(path, sealed):
    obj = gateway.object_only(read(sealed))
    require(set(obj) == {'body','signature'} and valid_hex(obj['signature'], 128))
    body = obj['body']
    require(isinstance(body, dict) and set(body) == {'ref','packet','decision','receipts','time'})
    with gateway.write_db(private(path)) as db:
        key = Ed25519PublicKey.from_public_bytes(settings(db)[1])
        key.verify(bytes.fromhex(obj['signature']), DECISION_DOMAIN + encoded(body))
        ref = body['ref']
        packet = packet_for_review(db, ref)
        require(digest(packet) == body['packet'])
        decision = body['decision']
        validate_decision(gateway.object_only(packet)['request']['action'], decision)
        proof = body['receipts']
        require(isinstance(proof, dict) and set(proof) == set(SCOPES[decision])
                and all(valid_hex(x) for x in proof.values()) and len(set(proof.values())) == len(proof))
        t = now()
        require(type(body['time']) is int and body['time'] <= t)
        # Receipt and state commit together. Never delete data in other services here.
        require(db.execute("""UPDATE cases SET packet=NULL,evidence=?,state=?,updated=?
                              WHERE ref=? AND state='reviewing' AND updated<=?""",
                           (encoded(obj), decision, t, ref, body['time'])).rowcount == 1)


class Endpoint(gateway.Endpoint):
    """Reuse no-store JSON responses and disabled logging. No reviewer HTTP routes."""
    def do_POST(self):
        if (self.path != '/v1/cases' or self.header('Host') != self.server.expected_host or
                self.header('X-Forwarded-Proto') != 'https'):
            return self.reply(404, {})
        if self.header('Content-Type').lower() != 'application/json' or any(
                k in self.headers for k in ('Transfer-Encoding', 'Content-Encoding', 'Expect')):
            return self.reply(400, {})
        length = self.header('Content-Length')
        if not re.fullmatch('[1-9][0-9]{0,3}', length) or int(length) > BODY_LIMIT:
            return self.reply(413, {})
        body = self.rfile.read(int(length))
        if len(body) != int(length):
            return self.reply(400, {})
        try:
            result = apply(self.server.db_path, body)
        except ERRORS:
            result = 503, {}
        self.reply(*result)


class LocalServer(gateway.LocalServer):
    """Inherit bounded connection slots, short timeouts and silent error handling."""
    def __init__(self, path, port):
        self.db_path = private(path)
        self.slots = threading.BoundedSemaphore(16)
        self.next_cleanup = 0
        with gateway.write_db(self.db_path) as db:
            self.expected_host = settings(db)[0][8:]
            self.immediate = automatic(db)
        self.retry_thread = None
        self.next_retry = 0
        HTTPServer.__init__(self, ('127.0.0.1', port), Endpoint)

    def service_actions(self):
        if self.immediate and time.monotonic() >= self.next_retry:
            self.next_retry = time.monotonic() + 1
            if self.retry_thread is None or not self.retry_thread.is_alive():
                self.retry_thread = threading.Thread(target=retry_batch, args=(self.db_path,), daemon=True)
                self.retry_thread.start()
        if time.monotonic() >= self.next_cleanup:
            with gateway.write_db(self.db_path) as db:
                prune(db, now())
            self.next_cleanup = time.monotonic() + 60


def main():
    os.umask(0o077)
    p = argparse.ArgumentParser(description=__doc__)
    commands = p.add_subparsers(dest='command', required=True)
    for name, fields in (
        ('init', ('db', 'origin', 'reviewer_public_pem')),
        ('serve', ('db',)),
        ('ready', ('db',)),
        ('pending', ('db',)),
        ('review', ('db', 'ref', 'output')),
        ('attest', ('review_file', 'decision', 'receipts', 'key_file', 'output')),
        ('close', ('db', 'sealed')),
    ):
        sub = commands.add_parser(name)
        for field in fields:
            sub.add_argument(field)
        if name == 'init':
            sub.add_argument('--immediate', action='store_true')
        if name == 'pending':
            sub.add_argument('--after', type=int, default=0)
        if name == 'serve':
            sub.add_argument('--port', type=int, default=7814)
    a = p.parse_args()
    try:
        if a.command == 'init':
            initialize(a.db, a.origin, a.reviewer_public_pem, immediate=a.immediate)
        elif a.command == 'serve':
            require(1024 <= a.port <= 65535)
            with LocalServer(a.db, a.port) as server:
                server.serve_forever()
        elif a.command == 'ready':
            check_ready(a.db)
            print('OK immediate erasure')
        elif a.command == 'pending':
            print(encoded(pending(a.db, a.after)).decode('ascii'))
        elif a.command == 'review':
            review(a.db, a.ref, a.output)
        elif a.command == 'attest':
            attest(a.review_file, a.decision, a.receipts, a.key_file, a.output)
        elif a.command == 'close':
            close_case(a.db, a.sealed)
    except ERRORS + (KeyError, http.client.HTTPException):
        p.exit(1, 'Case operation failed. Check access, signature, state and required evidence.\n')


if __name__ == '__main__':
    main()
