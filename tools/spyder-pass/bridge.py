#!/usr/bin/env python3
"""Spider Pass BLOCK 02/03: isolated OpenClaw OAuth and approved chat prompts; no vault access."""
import argparse
import base64
import getpass
import subprocess
from urllib.parse import urlsplit
import hashlib
import hmac
import json
import os
import pathlib
import re
import secrets
import shutil
import stat
import uuid
from http.server import BaseHTTPRequestHandler, HTTPServer
import chatgpt_account as cg

HOME = pathlib.Path.home() / '.spider-pass-chatgpt'
PATH = '/v1/spider-pass/chatgpt'
ACTIONS = {'status', 'start', 'inspect', 'test', 'cancel', 'disconnect', 'ask'}

def unique_object(pairs):
    obj = {}
    for key, value in pairs:
        if key in obj: raise ValueError('Duplicate field')
        obj[key] = value
    return obj

def load_pair(home):
    p = home / 'pair.json'
    try:
        fd = os.open(p, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
        with os.fdopen(fd, 'rb') as f:
            st = os.fstat(f.fileno())
            if not stat.S_ISREG(st.st_mode) or st.st_uid != os.getuid() or st.st_mode & 0o077 or st.st_size > 4096:
                raise ValueError()
            data = f.read(4097)
            if len(data) > 4096: raise ValueError()
            conf = json.loads(data, object_pairs_hook=unique_object)
    except (OSError, ValueError, TypeError): raise cg.SafeError('UNSAFE_STORAGE') from None
    try:
        if not isinstance(conf, dict) or set(conf) != {'workspace', 'digest'} or str(uuid.UUID(conf['workspace'])) != conf['workspace'] or not re.fullmatch(r'[a-f0-9]{64}', conf['digest']): raise ValueError()
    except (ValueError, TypeError, AttributeError): raise cg.SafeError('UNSAFE_STORAGE') from None
    return conf

def authorize(home, token, workspace):
    if not re.fullmatch(r'[a-f0-9]{64}', token): return None
    conf = load_pair(home)
    return conf if workspace == conf['workspace'] and hmac.compare_digest(conf['digest'], hashlib.sha256(token.encode()).hexdigest()) else None

def validate(obj):
    if not isinstance(obj, dict) or not {'workspace', 'action'} <= set(obj) or not set(obj) <= {'workspace', 'action', 'operation', 'model', 'prompt'}:
        raise cg.SafeError('INVALID_ACTION')
    if not all(isinstance(v, str) for v in obj.values()) or obj['action'] not in ACTIONS:
        raise cg.SafeError('INVALID_ACTION')
    action = obj['action']
    if action in {'test', 'ask'}:
        if not cg.MODEL.fullmatch(obj.get('model', '')): raise cg.SafeError('MODEL_UNAVAILABLE')
    elif 'model' in obj: raise cg.SafeError('INVALID_ACTION')
    if action == 'ask':
        if not 1 <= len(obj.get('prompt', '').encode()) <= cg.MAX_PROMPT or not obj['prompt'].strip(): raise cg.SafeError('INVALID_ACTION')
    elif 'prompt' in obj: raise cg.SafeError('INVALID_ACTION')
    if action not in {'status', 'cancel'} and 'operation' not in obj: raise cg.SafeError('INVALID_ACTION')
    if 'operation' in obj:
        try:
            if str(uuid.UUID(obj['operation'])) != obj['operation']: raise ValueError()
        except (ValueError, TypeError): raise cg.SafeError('INVALID_ACTION') from None
    return obj

def handler_for(home):
    accounts = cg.Manager(home)
    class Handler(BaseHTTPRequestHandler):
        def setup(self):
            super().setup(); self.connection.settimeout(8)
        def log_message(self, *_): pass
        def reply(self, status, obj):
            data = json.dumps(obj, ensure_ascii=False).encode()
            self.close_connection = True
            self.send_response(status); self.send_header('Content-Type', 'application/json'); self.send_header('Cache-Control', 'no-store'); self.send_header('X-Content-Type-Options', 'nosniff'); self.send_header('Connection', 'close'); self.send_header('Content-Length', str(len(data))); self.end_headers()
            try: self.wfile.write(data)
            except (BrokenPipeError, ConnectionResetError): pass
        def do_POST(self):
            if self.path != PATH: return self.reply(404, {'error': 'Not found'})
            try:
                lengths = self.headers.get_all('Content-Length', [])
                auth = self.headers.get_all('Authorization', [])
                if len(lengths) != 1 or not re.fullmatch(r'[0-9]{1,5}', lengths[0]) or self.headers.get_all('Transfer-Encoding') or self.headers.get_all('Content-Type') != ['application/json']: raise ValueError()
                if len(auth) != 1 or not re.fullmatch(r'Bearer [a-f0-9]{64}', auth[0]): return self.reply(403, {'error': 'Pairing denied'})
                n = int(lengths[0])
                if not 1 <= n <= 32768: raise ValueError()
                raw = self.rfile.read(n)
                if len(raw) != n: raise ValueError()
                obj = validate(json.loads(raw, object_pairs_hook=unique_object))
                conf = authorize(home, auth[0][7:], obj['workspace'])
                if not conf: return self.reply(403, {'error': 'Pairing denied'})
                def allowed():
                    try: return load_pair(home) == conf
                    except Exception: return False
                result = accounts.request(conf, obj, allowed)
                if not allowed(): return self.reply(403, {'error': 'Pairing denied'})
                if obj['action'] not in {'ask', 'status'} or not obj.get('operation') or result.get('operation') != obj['operation']: result.pop('reply', None)
                self.reply(200, result)
            except cg.SafeError as e: self.reply(409, {'state': 'error', 'code': str(e), 'models': []})
            except Exception: self.reply(400, {'error': 'Invalid or unavailable request'})
        def do_GET(self): self.reply(405, {'error': 'POST required'})
    return Handler

def write_private(path, obj):
    # Atomic replacement, private permissions, no partially written configuration.
    tmp = path.with_name('.' + path.name + '.' + secrets.token_hex(8))
    try:
        fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o600)
        with os.fdopen(fd, 'w') as f: json.dump(obj, f)
        os.replace(tmp, path)
    finally:
        if tmp.exists(): tmp.unlink()

def setup_code(origin, workspace, token):
    u = urlsplit(origin)
    if u.scheme != 'https' or not u.hostname or u.username is not None or u.password is not None or u.path not in ('', '/') or u.query or u.fragment or any(c.isspace() for c in origin) or len(origin) > 512:
        raise ValueError('Private HTTPS origin required')
    if str(uuid.UUID(workspace)) != workspace or not re.fullmatch(r'[a-f0-9]{64}', token):
        raise ValueError('Invalid pair')
    return 'SPIDERPASS1.' + base64.b64encode(json.dumps({'origin': origin, 'workspace': workspace, 'token': token}, separators=(',', ':')).encode()).decode()

def main():
    parser = argparse.ArgumentParser(description=__doc__)
    sub = parser.add_subparsers(dest='command', required=True)
    cfg = sub.add_parser('configure'); cfg.add_argument('--executable', required=True)
    pair = sub.add_parser('pair'); pair.add_argument('--origin')
    code = sub.add_parser('pair-code'); code.add_argument('--origin', required=True)
    sub.add_parser('login'); sub.add_parser('revoke')
    serve = sub.add_parser('serve'); serve.add_argument('--port', type=int, default=8766)
    args = parser.parse_args(); os.umask(0o077); home = cg.private_dir(HOME)
    if args.command == 'configure':
        exe = pathlib.Path(args.executable).expanduser().resolve(strict=True)
        if not exe.is_file() or not os.access(exe, os.X_OK): raise SystemExit('Invalid executable')
        node = shutil.which('node')
        write_private(home / 'chatgpt-cli.json', {'executable': str(exe), 'nodeDirectory': str(pathlib.Path(node).resolve().parent) if node else None})
        print('OpenClaw configured for Spider Pass.')
    elif args.command == 'pair':
        if (home / 'pair.json').exists(): raise SystemExit('Pair already exists; revoke explicitly before rotating.')
        token = secrets.token_hex(32); workspace = str(uuid.uuid4())
        code = setup_code(args.origin, workspace, token) if args.origin else None
        write_private(home / 'pair.json', {'workspace': workspace, 'digest': hashlib.sha256(token.encode()).hexdigest()})
        print('Workspace: ' + workspace + '\nPairing token: ' + token + '\nKeep private. Enter only into Spider Pass.')
        if code: print('Setup code: ' + code)
    elif args.command == 'pair-code':
        conf = load_pair(home); token = getpass.getpass('Existing pairing token: ')
        if not authorize(home, token, conf['workspace']): raise SystemExit('Invalid pairing token')
        print('Setup code: ' + setup_code(args.origin, conf['workspace'], token))
    elif args.command == 'login':
        conf = load_pair(home); account = cg.Account(home, conf, lambda: load_pair(home) == conf)
        exe, root, env = account.env()
        print('Opening official ChatGPT sign-in in the Spider Pass OpenClaw profile on this Mac. Do not run bridge requests concurrently.', flush=True)
        raise SystemExit(subprocess.call([exe, 'models', 'auth', 'login', '--provider', 'openai', '--method', 'siwc'], cwd=root, env=env))
    elif args.command == 'revoke':
        (home / 'pair.json').unlink(missing_ok=True); print('Pairing revoked. OAuth files remain on the Mac; disconnect before revoking to log out.')
    else:
        cg.cli_config(home); load_pair(home)
        with HTTPServer(('127.0.0.1', args.port), handler_for(home)) as server:
            print(f'Spider Pass bridge: 127.0.0.1:{args.port}; private HTTPS proxy required.', flush=True); server.serve_forever()
if __name__ == '__main__': main()
