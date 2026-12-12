#!/usr/bin/env python3
"""Offline private pilot provisioning. No web calls, public DHT, or admission tokens.
Run create separately on each trusted device/operator workstation; exchange only
write-offer through a verified private channel. The node receives its registration
file separately, then register-local is run with the daemon stopped.
"""
import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import secrets


def digest(domain, *parts):
    h = hashlib.sha256(domain)
    for part in parts:
        h.update(len(part).to_bytes(8, 'big'))
        h.update(part)
    return h.digest()


def peer(value):
    if not isinstance(value, str) or not re.fullmatch(r'[1-9A-HJ-NP-Za-km-z]{32,128}', value):
        raise ValueError('invalid peer pin')
    return value


def token(value):
    if not isinstance(value, str) or not re.fullmatch(r'[0-9a-f]{64}', value) or value == '0' * 64:
        raise ValueError('invalid capability')
    return value


def node_address(value, pin):
    if not isinstance(value, str) or len(value) > 512 or not value.endswith('/p2p/' + pin):
        raise ValueError('missing node pin')
    parts = value.split('/')[1:]
    if len(parts) not in (6, 7) or parts[0] not in ('ip4', 'ip6', 'dns', 'dns4', 'dns6'):
        raise ValueError('invalid node address')
    host = parts[1].rstrip('.').lower()
    if not host or host == 'workers.dev' or host.endswith('.workers.dev'):
        raise ValueError('invalid node host')
    if not parts[3].isdigit() or not 1 <= int(parts[3]) <= 65535:
        raise ValueError('invalid node port')
    if (len(parts) == 6 and parts[2] != 'tcp') or (len(parts) == 7 and parts[2:5:2] != ['udp', 'quic-v1']):
        raise ValueError('invalid node transport')
    return value


def choose(nodes, owner, remote, count=3):
    peer(owner); peer(remote)
    if owner == remote or not 1 <= count <= 3 or not isinstance(nodes, list) or not 1 <= len(nodes) <= 64:
        raise ValueError('invalid pool')
    seen = set()
    for n in nodes:
        if set(n) != {'relay', 'address', 'failure_domain'}:
            raise ValueError('invalid node fields')
        pin = peer(n['relay']); node_address(n['address'], pin)
        if pin in seen or pin in (owner, remote):
            raise ValueError('duplicate or participant node')
        seen.add(pin)
        if not isinstance(n['failure_domain'], str) or not re.fullmatch(r'[a-zA-Z0-9_.-]{1,80}', n['failure_domain']):
            raise ValueError('invalid failure domain')
    # Deterministic distribution by direction. Independence is an operator
    # assertion: a different peer ID alone does not guarantee it.
    ranked = sorted(nodes, key=lambda n: digest(b'SPYDER-MAILBOX-PLACEMENT-V1', owner.encode(), remote.encode(), n['relay'].encode()))
    result = []; domains = set()
    for n in ranked:
        if n['failure_domain'] in domains: continue
        result.append(n); domains.add(n['failure_domain'])
        if len(result) == count: return result
    raise ValueError('insufficient independent failure domains')


def create(nodes, owner, remote, count=3):
    chosen = choose(nodes, owner, remote, count)
    addresses = [{k: n[k] for k in ('relay', 'address')} for n in chosen]
    inbound = {'owner': owner, 'peer': remote, 'read': [], 'addresses': addresses}
    offer = {'owner': owner, 'peer': remote, 'write': [], 'addresses': addresses}
    regs = {}
    for n in chosen:
        pin = n['relay']; read = secrets.token_bytes(32); write = secrets.token_bytes(32)
        inbound['read'].append({'relay': pin, 'read': read.hex()})
        offer['write'].append({'relay': pin, 'mailbox': digest(b'SPYDER-MAILBOX-READ-V1', read).hex(), 'write': write.hex()})
        regs[pin] = {'read': read.hex(), 'write_commitment': digest(b'SPYDER-MAILBOX-WRITE-V1', write).hex()}
    return inbound, offer, regs


def combine(inbound, offer):
    owner = peer(inbound['owner']); remote = peer(inbound['peer'])
    if owner == remote or offer['owner'] != remote or offer['peer'] != owner:
        raise ValueError('wrong private offer direction')
    if set(inbound) != {'owner', 'peer', 'read', 'addresses'} or set(offer) != {'owner', 'peer', 'write', 'addresses'}:
        raise ValueError('invalid plan fields')
    addresses = {}
    for obj, field, fields in ((inbound, 'read', {'relay', 'read'}), (offer, 'write', {'relay', 'mailbox', 'write'})):
        items = obj[field]; pins = set(); addr_pins = set()
        if not isinstance(items, list) or not 1 <= len(items) <= 3 or not isinstance(obj['addresses'], list) or len(obj['addresses']) != len(items):
            raise ValueError('invalid route count')
        for item in items:
            if set(item) != fields: raise ValueError('invalid route fields')
            pin = peer(item['relay'])
            if pin in pins or pin in (owner, remote): raise ValueError('duplicate or participant node')
            pins.add(pin)
            for f in fields - {'relay'}: token(item[f])
        for a in obj['addresses']:
            if set(a) != {'relay', 'address'}: raise ValueError('invalid address fields')
            pin = peer(a['relay']); address = node_address(a['address'], pin)
            if pin in addr_pins or pin not in pins or (pin in addresses and addresses[pin] != address):
                raise ValueError('inconsistent address')
            addr_pins.add(pin); addresses[pin] = address
        if addr_pins != pins: raise ValueError('missing route address')
    return {'owner': owner, 'peer': remote, 'read': inbound['read'], 'write': offer['write'], 'addresses': [{'relay': k, 'address': v} for k, v in addresses.items()]}


def read_json(path, private=False):
    p = Path(path)
    if p.is_symlink() or not p.is_file() or p.stat().st_size > 128 * 1024 or (private and p.stat().st_mode & 0o077):
        raise ValueError('invalid input file or permissions')
    return json.loads(p.read_text())


def write_private(path, obj):
    fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
    with os.fdopen(fd, 'w') as f:
        json.dump(obj, f, separators=(',', ':')); f.write('\n'); f.flush(); os.fsync(f.fileno())


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    subs = parser.add_subparsers(dest='cmd', required=True)
    a = subs.add_parser('create'); a.add_argument('pool'); a.add_argument('owner'); a.add_argument('remote'); a.add_argument('output'); a.add_argument('--replicas', type=int, default=3)
    b = subs.add_parser('combine'); b.add_argument('inbound'); b.add_argument('peer_offer'); b.add_argument('output')
    args = parser.parse_args()
    try:
        if args.cmd == 'create':
            inbound, offer, regs = create(read_json(args.pool), args.owner, args.remote, args.replicas)
            dest = Path(args.output); dest.mkdir(mode=0o700, exist_ok=False)
            write_private(dest / 'inbound.json', inbound); write_private(dest / 'write-offer.json', offer)
            for pin, reg in regs.items(): write_private(dest / (pin + '.register.json'), reg)
        else:
            write_private(args.output, combine(read_json(args.inbound, True), read_json(args.peer_offer, True)))
    except (ValueError, OSError, KeyError, TypeError):
        parser.exit(1, 'mailbox provisioning failed; verify inputs and permissions\n')
    print('Private provisioning files created. No registration or delivery claimed.')


if __name__ == '__main__': main()
