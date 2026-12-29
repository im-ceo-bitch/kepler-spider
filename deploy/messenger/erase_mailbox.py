#!/usr/bin/env python3
"""Verified local mailbox ownership, revocation and queue erasure on one relay."""
import argparse
import base64
from contextlib import closing, contextmanager
import hashlib
import hmac
import importlib.util
import os
from pathlib import Path
import re
import secrets
import sqlite3

from cryptography.hazmat.primitives import serialization
from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey, Ed25519PublicKey


def sibling(name):
    spec = importlib.util.spec_from_file_location('spyder_' + name, Path(__file__).with_name(name + '.py'))
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


cases = sibling('cases')
gateway = cases.gateway
require = cases.require
ERRORS = cases.ERRORS + (KeyError, AttributeError, OverflowError)
DOMAIN = b'SPYDER-MAILBOX-OWNERSHIP-V1\n'
# Only additional objects. Existing column order, Rust writes, expiry, cascades
# and lease renewal are preserved. An ID cannot be created without a binding.
TABLES = {
    'relay_policy': '''CREATE TABLE relay_policy(
        id INTEGER PRIMARY KEY CHECK(id=1), context BLOB NOT NULL, relay TEXT NOT NULL,
        authority BLOB NOT NULL, salt BLOB NOT NULL CHECK(length(salt)=32),
        sealed INTEGER NOT NULL CHECK(sealed IN(0,1)))''',
    'box_owners': '''CREATE TABLE box_owners(
        box BLOB PRIMARY KEY NOT NULL CHECK(length(box)=32),
        writer BLOB NOT NULL CHECK(length(writer)=32),
        subject BLOB NOT NULL CHECK(length(subject)=32),
        tag BLOB NOT NULL CHECK(length(tag)=32))''',
    'revoked_readers': '''CREATE TABLE revoked_readers(
        subject BLOB PRIMARY KEY NOT NULL CHECK(length(subject)=32))''',
    'revoked_boxes': '''CREATE TABLE revoked_boxes(
        token BLOB PRIMARY KEY NOT NULL CHECK(length(token)=32))''',
}
TRIGGERS = {
    'registered_reader': '''CREATE TRIGGER registered_reader BEFORE INSERT ON mailboxes
        WHEN NOT EXISTS (SELECT 1 FROM box_owners b WHERE b.box=NEW.id AND b.writer=NEW.writer
            AND NOT EXISTS (SELECT 1 FROM revoked_readers r WHERE r.subject=b.subject))
        BEGIN SELECT RAISE(ABORT,'mailbox registration denied'); END''',
    'fixed_box': '''CREATE TRIGGER fixed_box BEFORE UPDATE OF id,writer ON mailboxes
        BEGIN SELECT RAISE(ABORT,'immutable mailbox'); END''',
    'bound_owner': '''CREATE TRIGGER bound_owner BEFORE INSERT ON box_owners
        WHEN EXISTS (SELECT 1 FROM revoked_readers WHERE subject=NEW.subject)
            OR EXISTS (SELECT 1 FROM box_owners WHERE box=NEW.box AND
                (subject<>NEW.subject OR writer<>NEW.writer OR tag<>NEW.tag))
        BEGIN SELECT RAISE(ABORT,'conflicting owner'); END''',
    'revoke_owner': '''CREATE TRIGGER revoke_owner BEFORE DELETE ON box_owners
        WHEN EXISTS (SELECT 1 FROM mailboxes WHERE id=OLD.box)
            OR NOT EXISTS (SELECT 1 FROM revoked_readers WHERE subject=OLD.subject)
        BEGIN SELECT RAISE(ABORT,'owner must be revoked first'); END''',
    'fixed_policy': '''CREATE TRIGGER fixed_policy BEFORE UPDATE OF context,relay,authority,salt ON relay_policy
        BEGIN SELECT RAISE(ABORT,'fixed relay policy'); END''',
    'fixed_owner': '''CREATE TRIGGER fixed_owner BEFORE UPDATE ON box_owners
        BEGIN SELECT RAISE(ABORT,'immutable owner'); END''',
    'bound_packet': '''CREATE TRIGGER bound_packet BEFORE INSERT ON packets
        WHEN NOT EXISTS (SELECT 1 FROM mailboxes WHERE id=NEW.mailbox)
        BEGIN SELECT RAISE(ABORT,'unknown mailbox'); END''',
    'fixed_packet': '''CREATE TRIGGER fixed_packet BEFORE UPDATE OF mailbox ON packets
        BEGIN SELECT RAISE(ABORT,'immutable packet destination'); END''',
}
# Schema cut from MailboxStore::open. Fail on unexpected relationships and
# triggers before touching a row. Do not attempt migrations of arbitrary DBs.
BASE = {
    'mailboxes': '''CREATE TABLE mailboxes(id BLOB PRIMARY KEY NOT NULL, writer BLOB NOT NULL, lease INTEGER NOT NULL)''',
    'packets': '''CREATE TABLE packets(mailbox BLOB NOT NULL REFERENCES mailboxes(id) ON DELETE CASCADE,
        id BLOB NOT NULL, kind INTEGER NOT NULL, body BLOB, expires INTEGER NOT NULL, PRIMARY KEY(mailbox,id))''',
}


def valid_relay(value):
    return isinstance(value, str) and re.fullmatch('[1-9A-HJ-NP-Za-km-z]{32,128}', value)


def b64(text):
    require(isinstance(text, str))
    data = base64.b64decode(text, validate=True)
    require(base64.b64encode(data).decode('ascii') == text)
    return data


def valid_window(item):
    start, end = item['issued_ms'], item['expires_ms']
    require(type(start) is int and type(end) is int and 0 < start <= gateway.now_ms() < end
            and 0 < end - start <= 1_800_000)


def issue(key_file, signed_plan, registration, case_origin, relay, output):
    """Offline only. Give the relay no read/write secret from the combined plan."""
    signer = sibling('sign_plan')
    require(cases.valid_origin(case_origin) and valid_relay(relay))
    key = serialization.load_pem_private_key(cases.read(key_file, 4096), password=None)
    require(isinstance(key, Ed25519PrivateKey))
    envelope = gateway.object_only(cases.read(signed_plan, 65536))
    require(set(envelope) == {'payload', 'signature'})
    payload = b64(envelope['payload'])
    key.public_key().verify(b64(envelope['signature']), signer.CONTEXT + payload)
    fields = gateway.object_only(payload)
    require(set(fields) == {'version', 'owner', 'peer', 'issued_ms', 'expires_ms', 'plan'}
            and type(fields['version']) is int and fields['version'] == 1
            and cases.valid_hex(fields['owner']) and cases.valid_hex(fields['peer'])
            and fields['owner'] != fields['peer'])
    valid_window(fields)
    raw = b64(fields['plan'])
    require(0 < len(raw) <= signer.MAX_PLAN)
    plan = gateway.object_only(raw)
    signer.validate(plan)
    record = gateway.object_only(cases.read(registration, 2048))
    require(set(record) == {'read', 'write_commitment'} and cases.valid_hex(record['read'])
            and cases.valid_hex(record['write_commitment']))
    # The opposite direction belongs to the peer. Never import its write IDs.
    require([r['read'] for r in plan['read'] if r['relay'] == relay] == [record['read']])
    box = signer.plans.digest(b'SPYDER-MAILBOX-READ-V1', bytes.fromhex(record['read']))
    claim = dict(version=1, owner=fields['owner'], origin=case_origin, relay=relay,
                 issued_ms=fields['issued_ms'], expires_ms=fields['expires_ms'],
                 box=box.hex(), writer=record['write_commitment'])
    signature = key.sign(DOMAIN + cases.encoded(claim)).hex()
    gateway.create_private(cases.private(output, True), cases.encoded(dict(claim=claim, signature=signature)))


def config(config_file, policy_file):
    worker = gateway.object_only(cases.read(config_file))
    policy = gateway.object_only(cases.read(policy_file))
    require(set(worker) == {'topic','routes','state_db','subscriptions_db','mailbox_db','environment','certificate'}
            and worker['routes'] == [] and worker['topic'] == gateway.TOPIC
            and worker['environment'] in gateway.ENVIRONMENTS
            and set(policy) == {'origin','reviewer'} and cases.valid_origin(policy['origin'])
            and cases.valid_hex(policy['reviewer']))
    path = cases.private(worker['mailbox_db'])
    require(str(path) == worker['mailbox_db'])
    for suffix in ('-wal', '-shm', '-journal'):
        side = Path(str(path) + suffix)
        if os.path.lexists(side):
            cases.private(side)
    context = hashlib.sha256(cases.encoded([policy['origin'], worker['environment'], str(path)])).digest()
    return path, policy['origin'], context


def schema(db, existing=True):
    expected = dict(BASE)
    if existing:
        expected.update(TABLES)
        expected.update(TRIGGERS)
    actual = dict(db.execute("SELECT name,sql FROM sqlite_master WHERE type IN ('table','view','trigger')"))
    require(set(actual) == set(expected))
    for name, statement in expected.items():
        require(''.join(actual[name].split()) == ''.join(statement.split()))
    require(db.execute('PRAGMA foreign_key_check').fetchone() is None)


@contextmanager
def transaction(path, *, readonly=False, new=False, truncate=False):
    mode = 'ro' if readonly else 'rw'
    with closing(sqlite3.connect(path.as_uri() + '?mode=' + mode, uri=True, isolation_level=None,
                                 timeout=1)) as db:
        db.execute('PRAGMA trusted_schema=OFF')
        db.execute('PRAGMA foreign_keys=ON')
        require(db.execute('PRAGMA foreign_keys').fetchone() == (1,))
        require(db.execute('PRAGMA journal_mode').fetchone() == ('wal',))
        if readonly:
            db.execute('PRAGMA query_only=ON')
        else:
            db.execute('PRAGMA synchronous=FULL')
            require(db.execute('PRAGMA secure_delete=ON').fetchone() == (1,))
        with db:
            db.execute('BEGIN' if readonly else 'BEGIN IMMEDIATE')
            schema(db, existing=not new)
            yield db
        # Readers can hold the old WAL snapshot. Never return a deletion
        # receipt until it can be truncated. Retrying after commit is safe.
        if truncate:
            require(db.execute('PRAGMA wal_checkpoint(TRUNCATE)').fetchone() == (0, 0, 0))


def secret(salt, purpose, data):
    return hmac.digest(salt, b'SPYDER-MAILBOX-' + purpose + b'-V1\0' + data, 'sha256')


def settings(db, context, *, sealed=True):
    row = db.execute('SELECT context,relay,authority,salt,sealed FROM relay_policy WHERE id=1').fetchone()
    require(row and row[0] == context and valid_relay(row[1]) and isinstance(row[2], bytes)
            and len(row[2]) == 32 and any(row[2]) and isinstance(row[3], bytes) and len(row[3]) == 32
            and (not sealed or row[4] == 1))
    return row[1], row[2], row[3]


def coverage(db, salt):
    # Include expired leases and packet tombstones. A grant or subscription
    # is not evidence that a root identity owns a mailbox.
    require(not db.execute('''SELECT 1 FROM mailboxes m LEFT JOIN box_owners b
        ON b.box=m.id AND b.writer=m.writer WHERE b.box IS NULL LIMIT 1''').fetchone())
    require(not db.execute('''SELECT 1 FROM box_owners b JOIN revoked_readers r
        ON b.subject=r.subject LIMIT 1''').fetchone())
    for box, writer, subject, tag in db.execute('SELECT box,writer,subject,tag FROM box_owners'):
        require(all(isinstance(v, bytes) and len(v) == 32 for v in (box, writer, subject, tag))
                and hmac.compare_digest(tag, secret(salt, b'BIND', box + writer + subject)))


def initialize(config_file, policy_file, relay, authority_b64):
    path, _, context = config(config_file, policy_file)
    key = b64(authority_b64)
    require(valid_relay(relay) and len(key) == 32 and any(key))
    with transaction(path, new=True) as db:
        for statement in (*TABLES.values(), *TRIGGERS.values()):
            db.execute(statement)
        db.execute('INSERT INTO relay_policy VALUES(1,?,?,?,?,0)', (context, relay, key, secrets.token_bytes(32)))
        schema(db)


def bind(config_file, policy_file, binding):
    path, origin, context = config(config_file, policy_file)
    item = gateway.object_only(cases.read(binding, 4096))
    require(set(item) == {'claim', 'signature'} and cases.valid_hex(item['signature'], 128))
    claim = item['claim']
    require(isinstance(claim, dict) and set(claim) == {'version','origin','owner','relay','box','writer',
                                                       'issued_ms','expires_ms'}
            and type(claim['version']) is int and claim['version'] == 1 and claim['origin'] == origin
            and all(cases.valid_hex(claim[k]) for k in ('box','writer','owner')))
    box, writer, owner = (bytes.fromhex(claim[k]) for k in ('box','writer','owner'))
    with transaction(path) as db:
        relay, authority, salt = settings(db, context, sealed=False)
        require(relay == claim['relay'])
        Ed25519PublicKey.from_public_bytes(authority).verify(bytes.fromhex(item['signature']),
                                                            DOMAIN + cases.encoded(claim))
        valid_window(claim)
        subject = secret(salt, b'OWNER', owner)
        require(not db.execute('SELECT 1 FROM revoked_readers WHERE subject=?', (subject,)).fetchone())
        require(not db.execute('SELECT 1 FROM revoked_boxes WHERE token=?', (secret(salt, b'BOX', box),)).fetchone())
        current = db.execute('SELECT writer FROM mailboxes WHERE id=?', (box,)).fetchone()
        require(current is None or current == (writer,))
        tag = secret(salt, b'BIND', box + writer + subject)
        existing = db.execute('SELECT writer,subject,tag FROM box_owners WHERE box=?', (box,)).fetchone()
        if existing is None:
            db.execute('INSERT INTO box_owners VALUES(?,?,?,?)', (box, writer, subject, tag))
        else:
            require(existing == (writer, subject, tag))


def seal(config_file, policy_file):
    path, _, context = config(config_file, policy_file)
    with transaction(path) as db:
        _, _, salt = settings(db, context, sealed=False)
        coverage(db, salt)
        db.execute('UPDATE relay_policy SET sealed=1 WHERE id=1')


def check_ready(config_file, policy_file):
    try:
        path, _, context = config(config_file, policy_file)
        with transaction(path, readonly=True) as db:
            _, _, salt = settings(db, context)
            coverage(db, salt)
        return True
    except ERRORS:
        return False


def erase_immediate(packet, config_file, policy_file):
    require(isinstance(packet, dict) and set(packet) == {'ref', 'request'} and cases.valid_hex(packet['ref'], 32)
            and isinstance(packet['request'], dict))
    ref, obj = packet['ref'], dict(packet['request'])
    require(obj.get('action') == 'delete')
    cases.verify_request(obj)
    path, origin, context = config(config_file, policy_file)
    require(obj['origin'] == origin)
    with transaction(path, truncate=True) as db:
        relay, _, salt = settings(db, context)
        coverage(db, salt)
        require(abs(cases.now() - int(obj['time'])) <= 300)
        subject = secret(salt, b'OWNER', bytes.fromhex(obj['owner']))
        db.execute('INSERT OR IGNORE INTO revoked_readers VALUES(?)', (subject,))
        boxes = [(box,) for box, in db.execute('SELECT box FROM box_owners WHERE subject=?', (subject,))]
        db.executemany('INSERT OR IGNORE INTO revoked_boxes VALUES(?)',
                       [(secret(salt, b'BOX', box),) for box, in boxes])
        # Same transaction as the revocation. Rust's lease purge can already
        # have removed a box. Include dormant bindings so renewal stays blocked.
        db.executemany('DELETE FROM mailboxes WHERE id=?', boxes)
        require(not db.execute('''SELECT 1 FROM packets p JOIN box_owners b ON b.box=p.mailbox
                                  WHERE b.subject=? LIMIT 1''', (subject,)).fetchone())
        require(db.execute('DELETE FROM box_owners WHERE subject=?', (subject,)).rowcount == len(boxes))
        coverage(db, salt)
        evidence = secret(salt, b'RECEIPT', cases.encoded([origin, relay, ref,
                                                           subject.hex(), obj['action'], obj['id']])).hex()
    return dict(ref=ref, scope='mailboxes', decision='deleted', evidence=evidence)


def main():
    os.umask(0o077)
    parser = argparse.ArgumentParser(description=__doc__)
    sub = parser.add_subparsers(dest='command', required=True)
    commands = {
        'init': (initialize, ('config_file','policy_file','relay','authority_b64')),
        'issue': (issue, ('key_file','signed_plan','registration','case_origin','relay','output')),
        'bind': (bind, ('config_file','policy_file','binding')),
        'seal': (seal, ('config_file','policy_file')),
        'check': (check_ready, ('config_file','policy_file')),
    }
    for command, (_, fields) in commands.items():
        op = sub.add_parser(command)
        for field in fields:
            op.add_argument(field)
    args = vars(parser.parse_args())
    fn, _ = commands[args.pop('command')]
    try:
        require(fn(**args) is not False)
    except ERRORS:
        parser.exit(1, 'Mailbox operation not confirmed. Check private inputs, bindings, database and locks.\n')


if __name__ == '__main__':
    main()
