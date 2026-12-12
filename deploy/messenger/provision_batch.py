#!/usr/bin/env python3
"""Private pilot provisioning; never a public enrollment API.
Collect node-local registration inputs into an atomic Rust batch, or bind APNs
routes to existing unexpired mailboxes. The daemon/gateway must be stopped by
its trusted operator before changes. No network calls or secrets in logs.
"""
import argparse
import json
from pathlib import Path
import sqlite3
import sys
import time

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / 'modules/spyder-communication/tools'))
import mailbox_plan as plans
import push_routes as push


def registration_batch(records):
    if not isinstance(records, list) or not 1 <= len(records) <= 128:
        raise ValueError('invalid batch size')
    seen = set()
    result = []
    for record in records:
        if not isinstance(record, dict) or set(record) != {'read', 'write_commitment'}:
            raise ValueError('invalid registration')
        read = plans.token(record['read']); writer = plans.token(record['write_commitment'])
        box = plans.digest(b'SPYDER-MAILBOX-READ-V1', bytes.fromhex(read))
        if box in seen:
            raise ValueError('duplicate mailbox')
        seen.add(box)
        result.append({'read': read, 'write_commitment': writer})
    return result


def enroll_batch(config, records, mailbox_db, now_ms):
    """Validate all routes before changing config. Require a private trusted DB.
    Inputs must be collected by an authorized operator; token ownership is not
    proven by this function. No overwrite of a different existing device.
    """
    if not isinstance(records, list) or not 1 <= len(records) <= 128:
        raise ValueError('invalid batch size')
    if not isinstance(config, dict) or Path(config['mailbox_db']).resolve(strict=True) != Path(mailbox_db).resolve(strict=True):
        raise ValueError('wrong mailbox database')
    existing = {row['mailbox']: row['token'] for row in config['routes']}
    updated = config
    seen = set()
    with sqlite3.connect(Path(mailbox_db).resolve(strict=True).as_uri()+'?mode=ro', uri=True) as db:
        db.execute('PRAGMA query_only=ON')
        db.execute('BEGIN')
        for record in records:
            if not isinstance(record, dict) or set(record) != {'mailbox', 'token'}:
                raise ValueError('invalid push route')
            box = plans.token(record['mailbox'])
            if box in seen or (box in existing and existing[box] != record['token']):
                raise ValueError('duplicate or conflicting push route; rotate explicitly')
            if db.execute('SELECT 1 FROM mailboxes WHERE id=? AND lease>?', (bytes.fromhex(box), now_ms)).fetchone() is None:
                raise ValueError('mailbox absent or expired')
            seen.add(box)
            updated = push.change(updated, 'enroll', record)
    return updated


def main():
    p = argparse.ArgumentParser(description=__doc__)
    sub = p.add_subparsers(dest='op', required=True)
    batch = sub.add_parser('mailbox-batch'); batch.add_argument('output'); batch.add_argument('inputs', nargs='+')
    enroll = sub.add_parser('push-batch'); enroll.add_argument('config'); enroll.add_argument('routes'); enroll.add_argument('--gateway-stopped', action='store_true', required=True)
    args = p.parse_args()
    try:
        if args.op == 'mailbox-batch':
            if len(args.inputs) > 128: raise ValueError('too many files')
            output = Path(args.output)
            if output.parent.is_symlink() or not output.parent.is_dir() or output.parent.stat().st_mode & 0o077:
                raise ValueError('private output directory required')
            plans.write_private(output, registration_batch([push.read_private(x) for x in args.inputs]))
            print('Private batch prepared; execute register-batch-local on the intended node. No registration claimed.')
        else:
            if Path(args.config).resolve() == Path(args.routes).resolve(): raise ValueError('separate input required')
            config = push.read_private(args.config); records = push.read_private(args.routes)
            db = Path(config['mailbox_db'])
            if db.is_symlink() or not db.is_file() or db.stat().st_mode & 0o077:
                raise ValueError('private mailbox DB required')
            result = enroll_batch(config, records, db, time.time_ns()//1_000_000)
            push.replace_private(args.config, result)
            print('Private APNs routes updated. Restart the gateway; no APNs delivery claimed.')
    except (ValueError, OSError, TypeError, KeyError, sqlite3.Error):
        p.exit(1, 'Provisioning rejected; verify authorized inputs and node state.\n')

if __name__ == '__main__':
    main()
