#!/usr/bin/env python3
"""Immediate owner-authorized erasure or reviewed pilot erasure. No network."""
import argparse
from contextlib import contextmanager
import fcntl
import hashlib
import importlib.util
import os
import sqlite3
from contextlib import closing
from pathlib import Path

from cryptography.hazmat.primitives import serialization as pem
from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey, Ed25519PublicKey

spec = importlib.util.spec_from_file_location('spyder_cases', Path(__file__).with_name('cases.py'))
cases = importlib.util.module_from_spec(spec)
spec.loader.exec_module(cases)
push = cases.gateway
require = cases.require
DOMAIN = b'spyder.cases.remove-push.v1\0'
TTL = 600


def request(packet, case_origin):
    require(isinstance(packet, dict) and set(packet) == {'ref', 'created', 'request'}
            and cases.valid_hex(packet['ref'], 32) and type(packet['created']) is int
            and isinstance(packet['request'], dict) and cases.valid_origin(case_origin))
    obj = packet['request']
    cases.verify_request(obj)
    require(obj['action'] == 'delete' and obj['origin'] == case_origin
            and abs(packet['created'] - int(obj['time'])) <= 300)
    return obj


def authorize(review_file, key_file, case_origin, push_origin, environment, output):
    """Offline reviewer verifies the open case and signs a short-lived, narrow order."""
    packet = push.object_only(cases.read(review_file))
    request(packet, case_origin)
    require(cases.valid_origin(push_origin) and environment in push.ENVIRONMENTS)
    issued = cases.now()
    require(packet['created'] <= issued)
    body = dict(review=packet, push_origin=push_origin, environment=environment, issued=issued)
    key = pem.load_pem_private_key(cases.read(key_file), password=None)
    require(isinstance(key, Ed25519PrivateKey))
    signature = key.sign(DOMAIN + cases.encoded(body)).hex()
    push.create_private(cases.private(output, True), cases.encoded(dict(body=body, signature=signature)))


def check_order(order, policy, config):
    require(set(policy) == {'origin', 'reviewer'} and cases.valid_hex(policy['reviewer']))
    require(set(order) == {'body', 'signature'} and cases.valid_hex(order['signature'], 128))
    body = order['body']
    require(isinstance(body, dict) and set(body) == {'review', 'push_origin', 'environment', 'issued'})
    public_key = Ed25519PublicKey.from_public_bytes(bytes.fromhex(policy['reviewer']))
    public_key.verify(bytes.fromhex(order['signature']), DOMAIN + cases.encoded(body))
    obj = request(body['review'], policy['origin'])
    require(cases.valid_origin(body['push_origin']) and type(body['issued']) is int
            and body['review']['created'] <= body['issued'] and 0 <= cases.now() - body['issued'] <= TTL)
    require(set(config) == {'topic','routes','state_db','subscriptions_db','mailbox_db','environment','certificate'}
            and config['topic'] == push.TOPIC and config['environment'] == body['environment']
            and config['routes'] == [] and all(isinstance(config[k], str) and Path(config[k]).is_absolute()
                 for k in ('subscriptions_db', 'state_db', 'mailbox_db', 'certificate')))
    return body, obj


@contextmanager
def exclusive_worker(state):
    # Held throughout each dispatch pass, including in-flight calls to curl.
    # A busy pass is retried by the coordinator after the lock is released.
    lock = push.private_path(state.parent / 'worker.lock', create=True)
    fd = os.open(lock, os.O_NOFOLLOW | os.O_CREAT | os.O_RDWR | os.O_NONBLOCK, 0o600)
    with os.fdopen(fd, 'r+b') as handle:
        push.private_path(lock)
        fcntl.flock(handle.fileno(), fcntl.LOCK_EX | fcntl.LOCK_NB)
        yield


def device_key(environment, grant, credential):
    # Must match device_key() in spyder-push.rs and grant token in live_routes.rs.
    return hashlib.sha256(('SPYDER-PUSH-V1\0' + environment + '\0' + push.TOPIC +
                           '\0grant:' + str(grant) + ':' + credential.hex()).encode('ascii')).hexdigest()


def remove_state(state, environment, grants):
    if not state.exists():
        require(not state.is_symlink() and not any(Path(str(state) + suffix).exists()
                                                   for suffix in ('-wal','-shm','-journal')))
        return
    with push.write_db(state) as db:
        keys = [(device_key(environment, g, c),) for g, c in grants]
        db.executemany('DELETE FROM seen WHERE device=?', keys)
        db.executemany('DELETE FROM devices WHERE device=?', keys)
    checkpoint(state)


def checkpoint(path):
    with closing(sqlite3.connect(push.private_path(path).as_uri() + '?mode=rw', uri=True, timeout=2)) as db:
        require(db.execute('PRAGMA wal_checkpoint(TRUNCATE)').fetchone()[0] == 0)


def execute(order_file, config_file, policy_file, output):
    order = push.read_private(order_file)
    config = push.read_private(config_file)
    policy = push.read_private(policy_file)
    body, obj = check_order(order, policy, config)
    require(not os.path.lexists(push.private_path(output, create=True)))
    receipt = erase_grants(obj, body['review']['ref'], config, config_file, body['push_origin'], body)
    push.create_private(output, cases.encoded(receipt))


def load_profile(config_file, policy_file):
    config = push.read_private(config_file)
    policy = push.read_private(policy_file)
    require(set(policy) == {'origin','reviewer'} and cases.valid_origin(policy['origin'])
            and cases.valid_hex(policy['reviewer']))
    require(set(config) == {'topic','routes','state_db','subscriptions_db','mailbox_db','environment','certificate'}
            and config['topic'] == push.TOPIC and config['environment'] in push.ENVIRONMENTS
            and config['routes'] == [] and all(isinstance(config[k], str) and Path(config[k]).is_absolute()
                 for k in ('subscriptions_db', 'state_db', 'mailbox_db', 'certificate')))
    state = push.private_path(config['state_db'], create=True)
    path = push.private_path(config['subscriptions_db'])
    require(state != path and state.parent == Path(config_file).absolute().parent)
    if os.path.lexists(state):
        with closing(sqlite3.connect(push.private_path(state).as_uri() + '?mode=ro', uri=True)) as db:
            db.execute('SELECT device FROM devices LIMIT 0')
            db.execute('SELECT device FROM seen LIMIT 0')
    else:
        require(not any(os.path.lexists(str(state) + suffix) for suffix in ('-wal','-shm','-journal')))
    with closing(sqlite3.connect(path.as_uri() + '?mode=ro', uri=True)) as db:
        env, origin, mailbox = push.settings(db)
        require(env == config['environment'] and mailbox == config['mailbox_db']
                and push.unattributed(db) == 0 and not db.execute('PRAGMA foreign_key_check').fetchone())
        require(db.execute('SELECT length(key) FROM owner_salt WHERE id=1').fetchone() == (32,))
        db.execute('SELECT subject FROM erased_subjects LIMIT 0')
    return config, policy, origin


def check_ready(config_file, policy_file):
    try:
        load_profile(config_file, policy_file)
        return True
    except cases.ERRORS + (KeyError,):
        return False


def erase_immediate(packet, config_file, policy_file):
    require(isinstance(packet, dict) and set(packet) == {'request','ref'}
            and cases.valid_hex(packet['ref'], 32) and isinstance(packet['request'], dict))
    config, policy, origin = load_profile(config_file, policy_file)
    obj = packet['request']
    cases.verify_request(obj)
    require(obj['action'] == 'delete' and obj['origin'] == policy['origin']
            and abs(cases.now() - int(obj['time'])) <= 300)
    binding = dict(ref=packet['ref'], owner=obj['owner'], id=obj['id'], origin=policy['origin'])
    return erase_grants(obj, packet['ref'], config, config_file, origin, binding)


def erase_grants(obj, ref, config, config_file, expected_origin, binding):
    path = push.private_path(config['subscriptions_db'])
    state = push.private_path(config['state_db'], create=True)
    require(path != state and state.parent == Path(config_file).absolute().parent)
    with exclusive_worker(state):
        with push.write_db(path) as db:
            environment, origin, mailbox = push.settings(db)
            require(environment == config['environment'] and origin == expected_origin
                    and mailbox == config['mailbox_db'] and push.unattributed(db) == 0)
            key = push.subject(db, obj['owner'])
            grants = list(db.execute('SELECT g.id,g.credential FROM grants g '
                                    'JOIN grant_subjects s ON s.grant_id=g.id WHERE s.subject=?', (key,)))
            # Clear state first. The worker is drained and no writer can issue
            # or change a grant until this transaction commits. Retry is safe
            # after a process exit between the two store commits.
            remove_state(state, environment, grants)
            db.execute('INSERT OR IGNORE INTO erased_subjects VALUES(?)', (key,))
            require(db.execute('DELETE FROM grants WHERE id IN (SELECT grant_id FROM grant_subjects '
                               'WHERE subject=?)', (key,)).rowcount == len(grants))
            require(not db.execute('SELECT 1 FROM grant_subjects WHERE subject=?', (key,)).fetchone())
            require(not db.execute('PRAGMA foreign_key_check').fetchone())
        checkpoint(path)
        evidence = 'dynamic-grants-and-markers-erased-v1 ' + cases.digest(cases.encoded(binding))
        return dict(ref=ref, scope='push', decision='deleted', evidence=evidence)


def main():
    os.umask(0o077)
    parser = argparse.ArgumentParser(description=__doc__)
    cli = parser.add_subparsers(dest='action', required=True)
    for name, fields in [('authorize', ('review_file','key_file','case_origin','push_origin','environment','output')),
                         ('execute', ('order_file','config_file','policy_file','output'))]:
        op = cli.add_parser(name)
        for field in fields:
            op.add_argument(field)
    options = vars(parser.parse_args())
    action = options.pop('action')
    try:
        (authorize if action == 'authorize' else execute)(**options)
    except cases.ERRORS:
        parser.exit(1, 'No success receipt. Check review, time, service configuration and locks. Inspect state before retry.\n')


if __name__ == '__main__':
    main()
