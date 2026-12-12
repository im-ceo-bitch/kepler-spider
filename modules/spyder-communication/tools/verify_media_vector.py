#!/usr/bin/env python3
"""Independent libsodium interoperability fixture; not a Rust test."""
import ctypes as c, ctypes.util, hashlib, json, struct, os
from pathlib import Path
lib=c.CDLL(os.environ.get('SPYDER_SODIUM_LIBRARY') or ctypes.util.find_library('sodium') or 'libsodium.so.23'); assert lib.sodium_init()>=0
enc=lib.crypto_aead_xchacha20poly1305_ietf_encrypt; dec=lib.crypto_aead_xchacha20poly1305_ietf_decrypt
enc.argtypes=[c.c_void_p,c.POINTER(c.c_ulonglong),c.c_void_p,c.c_ulonglong,c.c_void_p,c.c_ulonglong,c.c_void_p,c.c_void_p,c.c_void_p]
dec.argtypes=[c.c_void_p,c.POINTER(c.c_ulonglong),c.c_void_p,c.c_void_p,c.c_ulonglong,c.c_void_p,c.c_ulonglong,c.c_void_p,c.c_void_p]
plain=b'Spyder attachment interoperability fixture v1'; key=bytes(range(1,33)); nonce=bytes(range(24)); obj=bytes(range(16)); digest=hashlib.sha256(plain).digest()
aad=b'SPYDER-MEDIA-CHUNK-V1\0'+obj+struct.pack('>Q',len(plain))+digest+struct.pack('>II',0,len(plain))
out=c.create_string_buffer(len(plain)+16); n=c.c_ulonglong(); assert enc(out,c.byref(n),plain,len(plain),aad,len(aad),None,nonce,key)==0
cipher=out.raw[:n.value]; buf=c.create_string_buffer(len(plain)); size=c.c_ulonglong()
def decrypt(data,ad=aad,k=key):return dec(buf,c.byref(size),None,data,len(data),ad,len(ad),nonce,k)
assert decrypt(cipher)==0 and buf.raw[:size.value]==plain
bad=bytes([cipher[0]^1])+cipher[1:];assert decrypt(bad)!=0;assert decrypt(cipher,aad[:-1]+bytes([aad[-1]^1]))!=0;assert decrypt(cipher,k=bytes(32))!=0
manifest=dict(version=1,id=list(obj),kind='document',filename='fixture.bin',mime='application/octet-stream',bytes=len(plain),sha256=list(digest),key=list(key),read_cap=list(bytes(range(32,64))))
fixture=dict(manifest=manifest,plain_hex=plain.hex(),wire_hex=(nonce+cipher).hex(),aad_hex=aad.hex())
p=Path(__file__).resolve().parents[1]/'test-vectors/media-v1.json'
if p.exists(): assert json.loads(p.read_text())==fixture
else: p.write_text(json.dumps(fixture,indent=2)+'\n')
print('PASS libsodium XChaCha20-Poly1305 fixture; tampered ciphertext, AAD and wrong key rejected (3/3)')
