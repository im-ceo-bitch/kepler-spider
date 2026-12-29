#!/usr/bin/env python3
"""Sign a private combined mailbox plan locally. No network or secret output."""
import base64
import ipaddress
import json
import os
from pathlib import Path
import re
import stat
import subprocess
import sys
import tempfile
import time

sys.dont_write_bytecode = True
sys.path.insert(0, str(Path(__file__).resolve().parents[2] / 'modules/spyder-communication/tools'))
import mailbox_plan as plans

CONTEXT = b'SPYDER-MAILBOX-IMPORT-V1\n'
ED25519_SPKI = bytes.fromhex('302a300506032b6570032100')
BASE58 = '123456789ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz'
MAX_PLAN = 32 * 1024


def require(ok):
    if not ok:
        raise ValueError('invalid input')


def private_path(path):
    p = Path(path).absolute()
    info = p.parent.lstat()
    require(p.name not in ('', '.', '..') and p.parent == p.parent.resolve(strict=True)
            and stat.S_ISDIR(info.st_mode) and stat.S_IMODE(info.st_mode) == 0o700
            and info.st_uid == os.geteuid())
    return p


def read_private(path, limit):
    fd = os.open(private_path(path), os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
    with os.fdopen(fd, 'rb') as f:
        info = os.fstat(fd)
        require(stat.S_ISREG(info.st_mode) and stat.S_IMODE(info.st_mode) == 0o600
                and info.st_uid == os.geteuid() and info.st_nlink == 1
                and 0 < info.st_size <= limit)
        data = f.read(limit + 1)
        require(len(data) == info.st_size)
        return data


def write_private(path, data):
    require(len(data) <= 65536)
    fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o600)
    try:
        with os.fdopen(fd, 'wb') as f:
            f.write(data)
            f.flush()
            os.fsync(fd)
    except Exception:
        path.unlink()
        raise


def decode(data):
    def unique(pairs):
        result = dict(pairs)
        require(len(result) == len(pairs))
        return result
    return json.loads(data.decode('utf-8'), object_pairs_hook=unique)


def encoded(obj):
    return json.dumps(obj, separators=(',', ':'), sort_keys=True).encode('utf-8')


def b64(data):
    return base64.b64encode(data).decode('ascii')


def pin(value, relay=False):
    # libp2p base58 PeerId. Device keys are Ed25519, relays may also use
    # SHA-256 multihash pins. The native transport authenticates each pin.
    n = 0
    for char in plans.peer(value):
        n = n * 58 + BASE58.index(char)
    raw = bytes(len(value) - len(value.lstrip('1'))) + n.to_bytes((n.bit_length()+7)//8, 'big')
    require(any(raw[-32:]) and (raw[:-32] == bytes.fromhex('002408011220')
                                or (relay and raw[:-32] == bytes.fromhex('1220'))))
    return value


def checked_address(item):
    require(isinstance(item, dict) and set(item) == {'relay', 'address'})
    relay = pin(item['relay'], True)
    address = plans.node_address(item['address'], relay)
    require(address.isascii() and address.startswith('/'))
    _, kind, host, *_ = address.split('/')
    if kind in ('ip4', 'ip6'):
        require('%' not in host and ipaddress.ip_address(host).version == int(kind[-1]))
    else:
        require(len(host) <= 253 and all(re.fullmatch(r'[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?', s)
                                         for s in host.removesuffix('.').split('.')))
    return relay


def validate(plan):
    require(isinstance(plan, dict) and set(plan) == {'owner', 'peer', 'read', 'write', 'addresses'})
    endpoints = {pin(plan['owner']), pin(plan['peer'])}
    require(len(endpoints) == 2)
    routes, values = set(), set()
    for side, fields in (('read', {'read'}), ('write', {'mailbox', 'write'})):
        entries = plan[side]
        require(isinstance(entries, list) and 1 <= len(entries) <= 3)
        seen = set()
        for row in entries:
            require(isinstance(row, dict) and set(row) == fields | {'relay'})
            relay = pin(row['relay'], True)
            require(relay not in endpoints and relay not in seen)
            seen.add(relay)
            for field in fields:
                value = plans.token(row[field])
                require(value not in values)
                values.add(value)
        routes.update(seen)
    addresses = plan['addresses']
    require(isinstance(addresses, list) and len(addresses) == len(routes))
    require({checked_address(item) for item in addresses} == routes)


def openssl(key, command, fds=()):
    return subprocess.run(['openssl', *command], input=key, stdout=subprocess.PIPE,
                          stderr=subprocess.DEVNULL, pass_fds=fds, timeout=15, check=True).stdout


def authority(path):
    key = read_private(path, 4096)
    require(re.fullmatch(rb'-----BEGIN PRIVATE KEY-----\r?\n[A-Za-z0-9+/=\r\n]+-----END PRIVATE KEY-----\s*', key))
    der = openssl(key, ['pkey', '-pubout', '-outform', 'DER'])
    require(der[:-32] == ED25519_SPKI and any(der[-32:]))
    return key, der[-32:]


def sign(key_path, plan_path, ids_path, output_path):
    key, _ = authority(key_path)
    plan = read_private(plan_path, MAX_PLAN)
    validate(decode(plan))
    ids = decode(read_private(ids_path, 2048))
    require(isinstance(ids, dict) and set(ids) == {'owner', 'peer'})
    require(plans.token(ids['owner']) != plans.token(ids['peer']))
    output = private_path(output_path)
    now = time.time_ns() // 1_000_000
    payload = encoded(dict(ids, version=1, issued_ms=now, expires_ms=now+1_800_000, plan=b64(plan)))
    # OpenSSL needs a seekable input for one-shot Ed25519. The key travels
    # only on stdin. The private message has no persistent temporary name.
    with tempfile.TemporaryFile(dir=output.parent) as message:
        message.write(CONTEXT + payload)
        message.seek(0)
        fd = message.fileno()
        signature = openssl(key, ['pkeyutl', '-sign', '-rawin', '-inkey', '/dev/stdin',
                                  '-in', f'/dev/fd/{fd}'], (fd,))
    require(len(signature) == 64)
    write_private(output, encoded({'payload': b64(payload), 'signature': b64(signature)}) + b'\n')


if __name__ == '__main__':
    os.umask(0o077)
    try:
        if len(sys.argv) == 3 and sys.argv[1] == 'public-key':
            print(b64(authority(sys.argv[2])[1]))
        elif len(sys.argv) == 6 and sys.argv[1] == 'sign':
            sign(*sys.argv[2:])
        else:
            sys.exit('Usage: sign_plan.py public-key KEY | sign KEY PLAN IDS OUTPUT')
    except (ValueError, OSError, TypeError, KeyError, RecursionError, subprocess.SubprocessError):
        sys.exit('Mailbox plan signing failed. Check inputs, private permissions and OpenSSL 3.')
