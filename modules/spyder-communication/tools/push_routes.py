#!/usr/bin/env python3
"""Offline operator enrollment/revocation. Stop spyder-push before use.
Private input is a JSON object {mailbox,token} (enroll) or {mailbox} (revoke).
No authentication from a mobile device is implied. Never pass token on CLI.
"""
import argparse
import json
import os
from pathlib import Path
import re
import stat
import tempfile


def read_private(path):
    path = Path(path)
    with os.fdopen(os.open(path, os.O_RDONLY | os.O_NOFOLLOW), 'rb') as f:
        info = os.fstat(f.fileno())
        if not stat.S_ISREG(info.st_mode) or info.st_mode & 0o077 or info.st_size > 512*1024:
            raise ValueError('unsafe input')
        data = f.read(512*1024+1)
        if len(data)>512*1024: raise ValueError('input too large')
        return json.loads(data)


def valid_hex(value, low, high):
    return isinstance(value,str) and low<=len(value)<=high and len(value)%2==0 and re.fullmatch('[0-9a-f]+',value) is not None


def change(config, op, record):
    if not isinstance(config,dict) or set(config)!={'environment','topic','certificate','mailbox_db','state_db','routes'} or config['environment'] not in ('sandbox','production') or config['topic']!='com.spyder.wallet': raise ValueError('bad config')
    for k in ('certificate','mailbox_db','state_db'):
        if not isinstance(config[k],str) or not Path(config[k]).is_absolute(): raise ValueError('absolute paths required')
    if config['mailbox_db']==config['state_db']: raise ValueError('separate DB required')
    if not isinstance(record,dict) or set(record)!=({'mailbox','token'} if op=='enroll' else {'mailbox'}) or not valid_hex(record['mailbox'],64,64): raise ValueError('bad record')
    if op=='enroll' and not valid_hex(record['token'],32,256): raise ValueError('bad token')
    if op not in ('enroll','revoke'): raise ValueError('bad operation')
    if not isinstance(config['routes'],list) or len(config['routes'])>1024: raise ValueError('bad routes')
    routes={}
    for row in config['routes']:
        if not isinstance(row,dict) or set(row)!={'mailbox','token'} or not valid_hex(row['mailbox'],64,64) or not valid_hex(row['token'],32,256) or row['mailbox'] in routes: raise ValueError('bad route')
        routes[row['mailbox']]=row
    if op=='enroll': routes[record['mailbox']]=record.copy()
    elif routes.pop(record['mailbox'],None) is None: raise ValueError('unknown route')
    if len(routes)>1024: raise ValueError('route cap')
    return {**config,'routes':list(routes.values())}


def replace_private(path, config):
    path=Path(path)
    info=path.parent.lstat()
    if not stat.S_ISDIR(info.st_mode) or info.st_mode & 0o077: raise ValueError('private directory required')
    encoded=(json.dumps(config,separators=(',',':'))+'\n').encode()
    if len(encoded)>512*1024: raise ValueError('config too large')
    fd,name=tempfile.mkstemp(prefix='.push-routes-',dir=path.parent)
    try:
        with os.fdopen(fd,'wb') as f:
            f.write(encoded);f.flush();os.fsync(f.fileno())
        os.replace(name,path)
        parent=os.open(path.parent,os.O_DIRECTORY|os.O_RDONLY)
        try: os.fsync(parent)
        finally: os.close(parent)
    finally:
        if os.path.exists(name): os.unlink(name)


def main():
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument('operation',choices=['enroll','revoke']);p.add_argument('config');p.add_argument('private_record');p.add_argument('--gateway-stopped',action='store_true',required=True)
    args=p.parse_args()
    try:
        if Path(args.config).resolve()==Path(args.private_record).resolve(): raise ValueError('separate input required')
        replace_private(args.config,change(read_private(args.config),args.operation,read_private(args.private_record)))
    except (OSError,ValueError,TypeError,KeyError): p.exit(1,'Route update rejected; verify private config and input.\n')
    print('Private configuration updated. Restart gateway to apply; no APNs delivery claimed.')

if __name__=='__main__':main()
