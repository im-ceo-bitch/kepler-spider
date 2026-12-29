#!/usr/bin/env python3
"""Exercise the operator CLI and compiled worker on isolated local SQLite files.
Always pass --dry-run to the worker. No APNs credentials or external connections.
"""
from contextlib import closing
import json
import os
from pathlib import Path
import sqlite3
import subprocess
import sys
import tempfile

import subscriptions as api


def check(worker, base):
    db = base / 'subscriptions.sqlite'
    mail = base / 'mail.sqlite'
    state = base / 'state.sqlite'
    cert = base / 'unused.pem'
    config = base / 'worker.json'
    assignment = base / 'scope.json'
    enrollment = base / 'phone.json'
    owner = '9' * 64
    token = 'd' * 64
    box = bytes([7] * 32)
    expiry = api.now_ms() + 86400000
    with closing(sqlite3.connect(mail)) as conn:
        conn.executescript('CREATE TABLE mailboxes(id BLOB PRIMARY KEY,lease INTEGER);'
                           'CREATE TABLE packets(mailbox BLOB,id BLOB,body BLOB,expires INTEGER);')
        conn.execute('INSERT INTO mailboxes VALUES(?,?)', (box, expiry))
        conn.execute("INSERT INTO packets VALUES(?,?,X'01',?)", (box, bytes([8] * 32), expiry))
        conn.commit()
    api.create_private(cert, b'')
    api.create_private(assignment, json.dumps(dict(owner=owner, mailboxes=[box.hex()])).encode())
    plan = dict(environment='sandbox', topic=api.TOPIC, certificate=str(cert), mailbox_db=str(mail),
                state_db=str(state), subscriptions_db=str(db), routes=[])
    api.create_private(config, json.dumps(plan).encode())

    def cli(*args):
        return subprocess.run([sys.executable, api.__file__, *args], check=True, capture_output=True, timeout=10)
    cli('init', db, mail, 'https://push.example.org', 'sandbox')
    cli('issue', db, assignment, enrollment)
    phone = api.read_private(enrollment)
    req = dict(version=1, environment='sandbox', owner=owner)

    def dry(expect):
        original = [p.read_bytes() for p in (mail, db)]
        r = subprocess.run([worker, config, '--dry-run'], capture_output=True, timeout=10)
        api.require(r.returncode == 0)
        api.require(r.stdout == (b'pending notification (1 packet markers)\n' if expect else b''))
        api.require(r.stderr == b'' and not state.exists() and original == [p.read_bytes() for p in (mail, db)])

    def mutate(sequence, **kwargs):
        code, _ = api.apply(db, phone['secret'], json.dumps(dict(req, sequence=sequence, **kwargs)).encode())
        api.require(code == 200)

    dry(False)
    mutate(1, action='subscribe', token=token)
    dry(True)
    mutate(2, action='subscribe', token='c' * 64)
    dry(True)
    mutate(3, action='unsubscribe')
    dry(False)
    mutate(4, action='subscribe', token=token)
    cli('renew', db, '1')
    dry(True)
    cli('revoke', db, '1')
    dry(False)
    # Mixing old static routes with subscriptions must fail closed.
    plan['routes'] = [dict(mailbox=box.hex(), token=token)]
    config.write_text(json.dumps(plan))
    result = subprocess.run([worker, config, '--dry-run'], capture_output=True, timeout=10)
    api.require(result.returncode != 0 and token.encode() not in result.stderr + result.stdout)


if __name__ == '__main__':
    if len(sys.argv) != 2:
        raise SystemExit('Usage: verify_push_worker.py PATH_TO_SPYDER_PUSH')
    os.umask(0o077)
    with tempfile.TemporaryDirectory() as tmp:
        check(Path(sys.argv[1]).resolve(strict=True), Path(tmp).resolve())
    print('PASS operator CLI, Rust worker dry run, rotation, unsubscribe, lease renewal, revocation and isolation')
