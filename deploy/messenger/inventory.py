#!/usr/bin/env python3
"""Validate operator-supplied public node inventory and emit client inputs.
No discovery of servers, no key generation, no network requests, no trust-anchor changes.
"""
import argparse
import ipaddress
import json
import re
import sys
from pathlib import Path
sys.path.insert(0, str(Path(__file__).resolve().parents[2] / 'modules/spyder-communication/tools'))
from mailbox_plan import peer, node_address


def compile_inventory(data):
    if not isinstance(data, dict) or set(data) != {'version', 'nodes'} or type(data['version']) is not int or data['version'] != 1:
        raise ValueError('unsupported inventory')
    nodes = data['nodes']
    if not isinstance(nodes, list) or not 5 <= len(nodes) <= 68:
        raise ValueError('invalid node count')
    groups = {'relay': [], 'mailbox': []}
    pins = set()
    for row in nodes:
        if not isinstance(row, dict) or set(row) != {'role', 'peer_id', 'address', 'failure_domain'} or row['role'] not in groups:
            raise ValueError('invalid node record')
        pin = peer(row['peer_id'])
        if pin in pins:
            raise ValueError('duplicate peer ID; isolate role keys')
        pins.add(pin)
        address = node_address(row['address'], pin)
        parts = address.split('/')[1:]
        host = parts[1].lower().rstrip('.')
        if parts[0] in ('ip4', 'ip6'):
            ip = ipaddress.ip_address(host)
            if ip.version != int(parts[0][-1]) or ip.is_unspecified or ip.is_multicast or ip.is_loopback or ip.is_link_local:
                raise ValueError('unusable advertised address')
            host = ip.compressed
        elif not re.fullmatch(r'(?=.{1,253}$)(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?', host) or host.endswith(('.example', '.invalid', '.localhost', '.test')):
            raise ValueError('use a real advertised DNS name')
        domain = row['failure_domain']
        if not isinstance(domain, str) or not re.fullmatch(r'[a-zA-Z0-9_.-]{1,80}', domain):
            raise ValueError('invalid failure domain')
        groups[row['role']].append((pin, address, domain.lower(), host))
    for role, minimum, maximum in [('relay', 2, 4), ('mailbox', 3, 64)]:
        rows = groups[role]
        if not minimum <= len(rows) <= maximum:
            raise ValueError(f'{role}: expected {minimum}–{maximum} nodes')
        if len({r[2] for r in rows}) != len(rows) or len({r[3] for r in rows}) != len(rows):
            raise ValueError(f'{role}: distinct hosts and declared failure domains required')
    return {'relay_addresses': [r[1] for r in groups['relay']]}, [dict(relay=r[0], address=r[1], failure_domain=r[2]) for r in groups['mailbox']]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('inventory', type=Path)
    parser.add_argument('--output', type=Path, required=True, help='new directory; will not overwrite existing config')
    args = parser.parse_args()
    try:
        if not args.inventory.is_file() or args.inventory.is_symlink() or args.inventory.stat().st_size > 128 * 1024:
            raise ValueError('invalid inventory file')
        relays, mailboxes = compile_inventory(json.loads(args.inventory.read_text()))
        args.output.mkdir(mode=0o700, parents=False, exist_ok=False)
        for name, obj in [('relay-config-fragment.json', relays), ('mailbox-pool.json', mailboxes)]:
            with (args.output / name).open('x') as f:
                json.dump(obj, f, indent=2); f.write('\n')
        print('Inventory validated structurally; peer reachability, independence and trust must be verified separately.')
    except (ValueError, OSError, TypeError, KeyError) as exc:
        parser.exit(2, f'Inventory rejected: {exc}\n')

if __name__ == '__main__':
    main()
