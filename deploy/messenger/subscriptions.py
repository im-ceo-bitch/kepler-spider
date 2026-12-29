#!/usr/bin/env python3
"""Private, operator-assigned APNs subscriptions. Run behind a TLS reverse proxy.
The service cannot accept mailbox IDs or change grant scopes over the network.
Only the local CLI reads lease metadata. It never reads message bodies.
"""
import argparse
from contextlib import contextmanager, closing
import hashlib
import hmac
from http.server import BaseHTTPRequestHandler, HTTPServer
import json
import os
from pathlib import Path
import re
import secrets
import sqlite3
import stat
import threading
from socketserver import ThreadingMixIn
import time


WEEK_MS = 7 * 24 * 60 * 60 * 1000
MAX_SEQUENCE = (1 << 63) - 1
MAX_REQUEST = 1024
TOPIC = 'com.spyder.wallet'
ENVIRONMENTS = ('production', 'sandbox')


def now_ms():
    return time.time_ns() // 1_000_000


def require(ok):
    if not ok:
        raise ValueError('invalid input')


def valid_id(value):
    return isinstance(value, str) and re.fullmatch('[0-9a-f]{64}', value) and value != '0' * 64


def valid_origin(origin):
    if not isinstance(origin, str) or not origin.startswith('https://'):
        return False
    host = origin[8:]
    labels = host.split('.')
    return (len(host) <= 253 and len(labels) >= 2 and not labels[-1].isdigit() and
            host != 'workers.dev' and not host.endswith('.workers.dev') and
            all(re.fullmatch('[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?', s) for s in labels))


def private_path(path, create=False):
    p = Path(path).absolute()
    parent = p.parent.lstat()
    require(p.parent.resolve(strict=True) == p.parent and stat.S_ISDIR(parent.st_mode)
            and not parent.st_mode & 0o077)
    if not create:
        info = p.lstat()
        require(stat.S_ISREG(info.st_mode) and not info.st_mode & 0o077 and info.st_nlink == 1)
    return p


def create_private(path, data):
    p = private_path(path, True)
    fd = os.open(p, os.O_WRONLY | os.O_NOFOLLOW | os.O_CREAT | os.O_EXCL, 0o600)
    try:
        with os.fdopen(fd, 'wb') as out:
            out.write(data)
            out.flush()
            os.fsync(out.fileno())
    except Exception:
        p.unlink()
        raise


def object_only(raw):
    def strict(pairs):
        values = dict(pairs)
        require(len(values) == len(pairs))
        return values
    result = json.loads(raw.decode('utf-8'), object_pairs_hook=strict)
    require(isinstance(result, dict))
    return result


def read_private(path):
    with private_path(path).open('rb') as src:
        raw = src.read(16385)
    require(len(raw) <= 16384)
    return object_only(raw)


@contextmanager
def write_db(path):
    p = private_path(path)
    with closing(sqlite3.connect(p.as_uri() + '?mode=rw', uri=True, timeout=2, isolation_level=None)) as db:
        db.execute('PRAGMA foreign_keys=ON')
        db.execute('PRAGMA secure_delete=ON')
        db.execute('PRAGMA synchronous=FULL')
        with db:
            db.execute('BEGIN IMMEDIATE')
            yield db


def settings(db):
    version, environment, topic, origin, path = db.execute(
        'SELECT version,environment,topic,origin,mailbox_path FROM settings WHERE id=1'
    ).fetchone()
    require(version == 1 and environment in ENVIRONMENTS and topic == TOPIC and valid_origin(origin))
    return environment, origin, path


def initialize(path, mailbox, origin, environment):
    require(valid_origin(origin) and environment in ENVIRONMENTS)
    boxes = private_path(mailbox)
    with closing(sqlite3.connect(boxes.as_uri() + '?mode=ro', uri=True)) as db:
        db.execute('SELECT id,lease FROM mailboxes LIMIT 0')
    create_private(path, b'')
    with closing(sqlite3.connect(private_path(path))) as db:
        db.executescript(Path(__file__).with_suffix('.sql').read_text())
        with db:
            db.execute('INSERT INTO settings VALUES(1,1,?,?,?,?)', (environment, TOPIC, origin, str(boxes)))
            enable_erasure(db)


def enable_erasure(db):
    # Independent domain and per-store salt. No plaintext ID or grant secret.
    # An interrupted migration rolls back with its transaction. Never treat an
    # old, unattributed grant as belonging to nobody.
    present = set(row[0] for row in db.execute(
        "SELECT name FROM sqlite_master WHERE type='table' "
        "AND name IN ('owner_salt','grant_subjects','erased_subjects')"))
    if present:
        require(len(present) == 3 and db.execute('SELECT length(key) FROM owner_salt WHERE id=1').fetchone() == (32,))
        return
    db.execute('CREATE TABLE IF NOT EXISTS owner_salt (id INTEGER PRIMARY KEY CHECK(id=1), key BLOB NOT NULL CHECK(length(key)=32))')
    db.execute('INSERT OR IGNORE INTO owner_salt VALUES(1,?)', (secrets.token_bytes(32),))
    db.execute('''CREATE TABLE IF NOT EXISTS grant_subjects (
        grant_id INTEGER PRIMARY KEY REFERENCES grants(id) ON DELETE CASCADE,
        subject BLOB NOT NULL CHECK(length(subject)=32))''')
    db.execute('CREATE INDEX IF NOT EXISTS grants_by_subject ON grant_subjects(subject)')
    db.execute('''CREATE TABLE IF NOT EXISTS erased_subjects (
        subject BLOB PRIMARY KEY NOT NULL CHECK(length(subject)=32))''')


def subject(db, owner):
    require(valid_id(owner))
    salt, = db.execute('SELECT key FROM owner_salt WHERE id=1').fetchone()
    return hmac.digest(salt, b'SPYDER-PUSH-OWNER-V1\x00' + bytes.fromhex(owner), 'sha256')


def allowed_subject(db, owner):
    key = subject(db, owner)
    require(not db.execute('SELECT 1 FROM erased_subjects WHERE subject=?', (key,)).fetchone())
    return key


def unattributed(db):
    return db.execute('''SELECT count(*) FROM grants g LEFT JOIN grant_subjects s
                         ON s.grant_id=g.id WHERE s.subject IS NULL''').fetchone()[0]


def migrate(path, enrollment=None):
    with write_db(path) as db:
        environment, origin, _ = settings(db)
        enable_erasure(db)
        if enrollment is not None:
            item = read_private(enrollment)
            require(set(item) == {'owner','secret','version','origin','environment'}
                    and type(item['version']) is int and item['version'] == 1
                    and item['origin'] == origin and item['environment'] == environment
                    and valid_id(item['secret']) and valid_id(item['owner']))
            key = allowed_subject(db, item['owner'])
            row = db.execute('SELECT id FROM grants WHERE credential=?',
                             (credential(item['secret'], item['owner']),)).fetchone()
            require(row)
            db.execute('INSERT OR IGNORE INTO grant_subjects VALUES(?,?)', (row[0], key))
            require(db.execute('SELECT subject FROM grant_subjects WHERE grant_id=?', row).fetchone() == (key,))
        return unattributed(db)


def lease_deadline(db, boxes, t):
    path = private_path(settings(db)[2])
    with closing(sqlite3.connect(path.as_uri() + '?mode=ro', uri=True, timeout=2)) as mail:
        mail.execute('BEGIN')
        leases = []
        for box in boxes:
            row = mail.execute('SELECT lease FROM mailboxes WHERE id=?', (box,)).fetchone()
            require(row and type(row[0]) is int and row[0] > t)
            leases.append(row[0])
        return min(leases)


def credential(secret, owner):
    return hashlib.sha256(b'SPYDER-PUSH-GRANT-V1\x00' + bytes.fromhex(secret) + bytes.fromhex(owner)).digest()


def issue(path, assignment, output):
    require(set(assignment) == {'owner', 'mailboxes'} and valid_id(assignment['owner']))
    boxes = assignment['mailboxes']
    require(isinstance(boxes, list) and 1 <= len(boxes) <= 128 and
            all(valid_id(b) for b in boxes) and len(set(boxes)) == len(boxes))
    ids = [bytes.fromhex(b) for b in boxes]
    secret = secrets.token_hex(32)
    require(valid_id(secret))
    created = False
    try:
        with write_db(path) as db:
            environment, origin, _ = settings(db)
            require(db.execute('SELECT COUNT(*) FROM assignments').fetchone()[0] + len(ids) <= 1024)
            key = allowed_subject(db, assignment['owner'])
            deadline = lease_deadline(db, ids, now_ms())
            grant = db.execute('INSERT INTO grants(credential,lease) VALUES(?,?)',
                               (credential(secret, assignment['owner']), deadline)).lastrowid
            db.execute('INSERT INTO grant_subjects VALUES(?,?)', (grant, key))
            db.executemany('INSERT INTO assignments VALUES(?,?)', [(box, grant) for box in ids])
            result = dict(version=1, owner=assignment['owner'], secret=secret,
                          environment=environment, origin=origin)
            create_private(output, json.dumps(result, separators=(',', ':')).encode('ascii'))
            created = True
        return grant
    except Exception:
        if created:
            Path(output).unlink()
        raise


def renew(path, grant):
    with write_db(path) as db:
        boxes = [r[0] for r in db.execute('SELECT mailbox FROM assignments WHERE grant_id=?', (grant,))]
        require(bool(boxes))
        # A renewal never extends an existing device consent or revives an expired grant.
        t = now_ms()
        deadline = lease_deadline(db, boxes, t)
        require(db.execute('UPDATE grants SET lease=? WHERE id=? AND lease>? AND lease<=?',
                           (deadline, grant, t, deadline)).rowcount == 1)


def revoke(path, grant):
    with write_db(path) as db:
        require(db.execute('DELETE FROM grants WHERE id=?', (grant,)).rowcount == 1)


def clear_expired(db, t):
    db.execute('UPDATE grants SET token=NULL, expires=0 WHERE token IS NOT NULL AND expires<=?', (t,))


def parse_payload(body):
    item = object_only(body)
    action = item.get('action')
    require(type(item.get('version')) is int and item['version'] == 1 and
            item.get('environment') in ENVIRONMENTS and action in ('subscribe', 'unsubscribe'))
    require(valid_id(item.get('owner')))
    fields = {'version', 'environment', 'action', 'sequence', 'owner'}
    seq = item.get('sequence')
    require(type(seq) is int and 1 <= seq <= MAX_SEQUENCE)
    token = item.get('token')
    if action == 'subscribe':
        fields.add('token')
        require(isinstance(token, str) and re.fullmatch('[0-9a-f]{32,256}', token) and
                len(token) % 2 == 0 and token.strip('0'))
    require(set(item) == fields)
    return item['owner'], item['environment'], seq, token


def apply(path, secret, body):
    if not valid_id(secret):
        return 401, {}
    try:
        owner, environment, seq, token = parse_payload(body)
    except (RecursionError, ValueError):
        return 400, {}
    with write_db(path) as db:
        row = db.execute('SELECT id,lease,sequence,subscribed,token,expires,invalidated '
                         'FROM grants WHERE credential=?', (credential(secret, owner),)).fetchone()
        if row is None:
            return 401, {}
        grant, deadline, current, subscribed, prior, expires, invalidated = row
        t = now_ms()
        if settings(db)[0] != environment or (token is not None and deadline <= t):
            return 403, {}
        # Check the last committed mutation under the same lock as token rotation.
        # Retries of an accepted request return the original deadline unchanged.
        if seq < current or (seq == current and (
                bool(subscribed) != bool(token) or prior != token or (token and expires <= t))):
            return 409, dict(version=1, sequence=current)
        count = db.execute('SELECT COUNT(*) FROM assignments WHERE grant_id=?', (grant,)).fetchone()[0]
        require(1 <= count <= 128)
        if seq > current:
            clear_expired(db, t)
            if token is not None and (
                    hashlib.sha256(token.encode('ascii')).digest() == invalidated or
                    db.execute('SELECT 1 FROM grants WHERE token=? AND id<>?', (token, grant)).fetchone()):
                return 422, {}
            expires = min(deadline, t + WEEK_MS) if token else 0
            db.execute('UPDATE grants SET sequence=?,subscribed=?,token=?,expires=? WHERE id=?',
                       (seq, int(token is not None), token, expires, grant))
        return 200, dict(version=1, sequence=seq, active=bool(token),
                         routes=count if token else 0, expires_ms=expires)


class Endpoint(BaseHTTPRequestHandler):
    """Accept only a single bounded, length-delimited POST from the TLS proxy."""
    def setup(self):
        self.request.settimeout(4)
        super().setup()

    def log_message(self, *args):
        pass

    def send_error(self, code, *args, **kwargs):
        self.reply(code, {})

    def reply(self, status, payload):
        self.close_connection = True
        data = json.dumps(payload, separators=(',', ':')).encode('ascii')
        self.send_response_only(status)
        self.send_header('Content-Type', 'application/json')
        self.send_header('Content-Length', str(len(data)))
        self.send_header('Cache-Control', 'no-store')
        self.send_header('Connection', 'close')
        self.end_headers()
        self.wfile.write(data)

    def header(self, name):
        values = self.headers.get_all(name, [])
        return values[0] if len(values) == 1 else ''

    def do_POST(self):
        if (self.path != '/v1/subscriptions' or self.header('Host') != self.server.expected_host or
                self.header('X-Forwarded-Proto') != 'https'):
            return self.reply(404, {})
        if (self.header('Content-Type').lower() != 'application/json' or
                any(k in self.headers for k in ('Transfer-Encoding', 'Content-Encoding', 'Expect'))):
            return self.reply(400, {})
        length = self.header('Content-Length')
        if not re.fullmatch('[1-9][0-9]{0,3}', length) or int(length) > MAX_REQUEST:
            return self.reply(413, {})
        auth = re.fullmatch('Bearer ([0-9a-f]{64})', self.header('Authorization'))
        if not auth:
            return self.reply(401, {})
        body = self.rfile.read(int(length))
        if len(body) != int(length):
            return self.reply(400, {})
        try:
            result = apply(self.server.db_path, auth[1], body)
        except (sqlite3.Error, ValueError, OSError, TypeError):
            result = 503, {}
        self.reply(*result)


class LocalServer(ThreadingMixIn, HTTPServer):
    daemon_threads = True
    request_queue_size = 16

    def __init__(self, path, port):
        self.db_path = private_path(path)
        self.slots = threading.BoundedSemaphore(16)
        self.next_cleanup = 0
        with write_db(path) as db:
            require(unattributed(db) == 0)
            self.expected_host = settings(db)[1][8:]
        super().__init__(('127.0.0.1', port), Endpoint)

    def process_request(self, request, client_address):
        if not self.slots.acquire(False):
            self.shutdown_request(request)
            return
        try:
            super().process_request(request, client_address)
        except Exception:
            self.slots.release()
            raise

    def process_request_thread(self, *args):
        try:
            super().process_request_thread(*args)
        finally:
            self.slots.release()

    def handle_error(self, *args):
        # Never dump a request, header or traceback, even if the connection breaks.
        pass

    def service_actions(self):
        if time.monotonic() >= self.next_cleanup:
            with write_db(self.db_path) as db:
                clear_expired(db, now_ms())
            self.next_cleanup = time.monotonic() + 60


def main():
    os.umask(0o077)
    p = argparse.ArgumentParser(description=__doc__)
    ops = p.add_subparsers(dest='command', required=True)
    init = ops.add_parser('init')
    init.add_argument('db')
    init.add_argument('mailbox')
    init.add_argument('origin')
    init.add_argument('environment', choices=ENVIRONMENTS)
    migration = ops.add_parser('migrate')
    migration.add_argument('db')
    migration.add_argument('--enrollment')
    register = ops.add_parser('issue')
    register.add_argument('db')
    register.add_argument('assignment')
    register.add_argument('output')
    for name in ('renew', 'revoke'):
        op = ops.add_parser(name)
        op.add_argument('db')
        op.add_argument('grant', type=int)
    serve = ops.add_parser('serve')
    serve.add_argument('db')
    serve.add_argument('--port', type=int, default=7813)
    a = p.parse_args()
    try:
        if a.command == 'init':
            initialize(a.db, a.mailbox, a.origin, a.environment)
        elif a.command == 'migrate':
            print('Unattributed grants remaining:', migrate(a.db, a.enrollment))
        elif a.command == 'issue':
            reference = issue(a.db, read_private(a.assignment), a.output)
            print('Private file issued. Retain this operator reference for renewal or revocation.', reference)
        elif a.command == 'renew':
            renew(a.db, a.grant)
        elif a.command == 'revoke':
            revoke(a.db, a.grant)
        elif a.command == 'serve':
            require(1024 <= a.port <= 65535)
            with LocalServer(a.db, a.port) as server:
                server.serve_forever()
    except (ValueError, OSError, TypeError, sqlite3.Error, OverflowError, RecursionError):
        p.exit(1, 'Subscription operation failed. Check permissions, assignments and lease.\n')


if __name__ == '__main__':
    main()
