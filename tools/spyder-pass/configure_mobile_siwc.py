#!/usr/bin/env python3
"""Developer-only provisioning of an APPROVED public mobile OAuth client (no secrets)."""
import argparse
import json
import pathlib
import plistlib
import re
from urllib.parse import urlsplit

ROOT = pathlib.Path(__file__).resolve().parents[2]

def configure(root, client, redirect, team, output):
    if not re.fullmatch(r'oaiapp_[A-Za-z0-9_-]{1,160}', client):
        raise ValueError('Use the real approved OpenAI public OAuth client ID.')
    u = urlsplit(redirect)
    if (u.scheme != 'https' or not u.hostname or not re.fullmatch(r'[a-z0-9.-]+\.[a-z0-9-]+', u.hostname)
            or u.netloc != u.hostname or u.port is not None or u.username or u.password or u.query or u.fragment
            or not re.fullmatch(r'/[A-Za-z0-9_/-]+', u.path) or u.path == '/' or '//' in u.path):
        raise ValueError('Use the exact registered HTTPS callback on your verified domain.')
    if not re.fullmatch(r'[A-Z0-9]{10}', team):
        raise ValueError('Use the real Apple App ID prefix (usually Team ID).')
    app = team + '.com.spyder.wallet'
    # Read every input before writing. Preserve all previous entitlements and plist values.
    plist = root / 'Config/Console-Info.plist'
    values = plistlib.loads(plist.read_bytes())
    values['PassSIWCClientID'] = client
    values['PassSIWCRedirectURI'] = redirect
    entitlements = {}
    for name in ('Console.entitlements', 'Console-PassExtensions.entitlements'):
        p = root / 'Config' / name
        if p.exists():
            data = plistlib.loads(p.read_bytes())
            key = 'com.apple.developer.associated-domains'
            existing = data.get(key, [])
            if not isinstance(existing, list) or not all(isinstance(v, str) for v in existing):
                raise ValueError('Existing Associated Domains is not a string list.')
            data[key] = list(dict.fromkeys(existing + ['applinks:' + u.hostname, 'webcredentials:' + u.hostname]))
            entitlements[p] = data
    # Publish on callback host; do not overwrite an unrelated existing AASA automatically.
    if output.exists():
        raise ValueError('AASA output already exists; choose a new path and merge with the live site manually.')
    aasa = {'applinks': {'details': [{'appIDs': [app], 'components': [{'/': u.path}]}]}, 'webcredentials': {'apps': [app]}}
    output.parent.mkdir(parents=True, exist_ok=True)
    output.write_text(json.dumps(aasa, indent=2) + '\n', encoding='utf-8')
    plist.write_bytes(plistlib.dumps(values, sort_keys=False))
    for p, data in entitlements.items(): p.write_bytes(plistlib.dumps(data, sort_keys=False))

def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument('--client-id', required=True)
    p.add_argument('--redirect-uri', required=True)
    p.add_argument('--app-id-prefix', required=True)
    p.add_argument('--aasa-output', type=pathlib.Path, required=True)
    args = p.parse_args()
    try: configure(ROOT, args.client_id, args.redirect_uri, args.app_id_prefix, args.aasa_output)
    except (ValueError, OSError) as e: p.error(str(e))
    print('Mobile OAuth configuration written. Publish/merge AASA and enable Associated Domains before signing.')

if __name__ == '__main__': main()
