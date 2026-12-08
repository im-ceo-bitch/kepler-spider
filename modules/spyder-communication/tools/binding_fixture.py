#!/usr/bin/env python3
"""Independent canonical binding vector; deterministic TEST keys only."""
from pathlib import Path
import json,struct,sys
from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey
from cryptography.hazmat.primitives.serialization import Encoding,PublicFormat
from cryptography.exceptions import InvalidSignature

def key(n):return Ed25519PrivateKey.from_private_bytes(bytes([n])*32)
def pub(n):return key(n).public_key().public_bytes(Encoding.Raw,PublicFormat.Raw).hex()
fields=('chain_id','genesis_hash','identity_id','device_key','transport_public_key','signal_identity','suite')
b=dict(chain_id='spider-identity-devnet-1',genesis_hash='ab'*32,identity_id=pub(11),device_key=pub(13),transport_public_key=pub(14),signal_identity='05'+'12'*32,suite='signal-pqxdh-ratchet-v1',issued_ms=11,expires_ms=22)
def encode(b):
    out=b'SPYDER-COMM-BINDING-V1\0'
    for k in fields:
        s=b[k].encode('ascii');out+=struct.pack('>H',len(s))+s
    return out+struct.pack('>QQ',b['issued_ms'],b['expires_ms'])
raw=encode(b);sig=key(13).sign(raw);key(13).public_key().verify(sig,raw)
for k,v in [('transport_public_key',pub(15)),('identity_id',pub(16)),('device_key',pub(17)),('genesis_hash','ff'*32),('signal_identity','05'+'13'*32),('suite','legacy'),('expires_ms',23)]:
    try:key(13).public_key().verify(sig,encode(dict(b,**{k:v})))
    except InvalidSignature:continue
    raise AssertionError(k+' accepted')
f=Path(__file__).resolve().parents[1]/'test-vectors/binding-v1.json'
s=json.dumps(dict(signed_binding=dict(binding=b,signature=sig.hex()),signing_bytes_hex=raw.hex()),indent=2)+'\n'
if '--write' in sys.argv:f.write_text(s)
else:assert f.read_text()==s
print('PASS: canonical binding, valid Ed25519 signature, 7 mutations rejected')
