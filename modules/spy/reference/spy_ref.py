"""Non-production executable reference for SPY Foundation password profile."""
from dataclasses import dataclass
import ctypes as C
import ctypes.util
import os
import re
import struct
import unicodedata
from argon2.low_level import hash_secret_raw, Type

MAGIC = b'SPY\x00\r\n\x1a\n'
PREFIX = struct.Struct('>8sHBBQ24s')
ENTRY = struct.Struct('>HHQ')
HEADER = 132
MAX_PLAIN = 64 * 1024 * 1024
MAX_FILE = HEADER + MAX_PLAIN + 16
WRAP_DOMAIN = b'SPY1/key-wrap\x00'
PAYLOAD_DOMAIN = b'SPY1/payload\x00'
MIME = re.compile(rb'[a-z0-9!#$&^_.+\-]+/[a-z0-9!#$&^_.+\-]+\Z')

class FormatError(ValueError): pass
class AuthenticationError(ValueError): pass

@dataclass(frozen=True)
class Entry:
    name: str
    media_type: str
    data: bytes

# Delegate cryptographic primitive to installed libsodium; no custom cipher.
_libname = ctypes.util.find_library('sodium')
if not _libname:
    raise RuntimeError('libsodium shared library is required')
_sodium = C.CDLL(_libname)
_sodium.sodium_init.restype = C.c_int
if _sodium.sodium_init() < 0: raise RuntimeError('libsodium initialization failed')
_enc = _sodium.crypto_aead_xchacha20poly1305_ietf_encrypt
_dec = _sodium.crypto_aead_xchacha20poly1305_ietf_decrypt
P, U, L = C.c_void_p, C.c_ulonglong, C.POINTER(C.c_ulonglong)
_enc.argtypes = [P,L,P,U,P,U,P,P,P]
_dec.argtypes = [P,L,P,P,U,P,U,P,P]
_enc.restype = _dec.restype = C.c_int

def _seal(key, nonce, clear, aad):
    if len(key) != 32 or len(nonce) != 24: raise FormatError('bad key/nonce')
    out = C.create_string_buffer(len(clear)+16); n=U()
    if _enc(out,C.byref(n),clear,len(clear),aad,len(aad),None,nonce,key) or n.value != len(clear)+16:
        raise RuntimeError('encryption failed')
    return out.raw

def _open(key, nonce, cipher, aad):
    if len(key)!=32 or len(nonce)!=24 or len(cipher)<16: raise FormatError('invalid ciphertext')
    out=C.create_string_buffer(len(cipher)-16); n=U()
    if _dec(out,C.byref(n),None,cipher,len(cipher),aad,len(aad),nonce,key) or n.value != len(cipher)-16:
        raise AuthenticationError('authentication failed')
    return out.raw

def _derive(password, salt):
    if not isinstance(password,str): raise FormatError('password must be text')
    try: raw = password.encode('utf-8')
    except UnicodeError as e: raise FormatError('invalid password encoding') from e
    if not 1 <= len(raw) <= 1024 or len(salt)!=16: raise FormatError('invalid password/salt length')
    return hash_secret_raw(raw,salt,3,65536,4,32,Type.ID,version=19)

def _metadata(name, mime):
    try: n=name.encode('utf-8'); m=mime.encode('ascii')
    except (UnicodeError,AttributeError) as e: raise FormatError('invalid metadata') from e
    if not 1 <= len(n) <= 255 or name in ('.','..') or any(c in '/\\:' or unicodedata.category(c)=='Cc' for c in name):
        raise FormatError('invalid filename')
    if not 3 <= len(m) <= 127 or not MIME.fullmatch(m): raise FormatError('invalid media type')
    return n,m

def encode_entries(entries):
    if not 1 <= len(entries) <= 128: raise FormatError('invalid entry count')
    parts=[struct.pack('>H',len(entries))]; size=2; names=set()
    for entry in entries:
        n,m=_metadata(entry.name,entry.media_type)
        if n in names or not isinstance(entry.data,bytes): raise FormatError('duplicate name or invalid content')
        names.add(n); size+=ENTRY.size+len(n)+len(m)+len(entry.data)
        if size>MAX_PLAIN: raise FormatError('payload too large')
        parts.extend((ENTRY.pack(len(n),len(m),len(entry.data)),n,m,entry.data))
    return b''.join(parts)

def decode_entries(clear):
    if not 18 <= len(clear) <= MAX_PLAIN: raise FormatError('invalid payload size')
    count=struct.unpack_from('>H',clear)[0]; pos=2; entries=[]; names=set()
    if not 1 <= count <= 128: raise FormatError('invalid entry count')
    for _ in range(count):
        if len(clear)-pos < ENTRY.size: raise FormatError('truncated entry')
        n,m,d=ENTRY.unpack_from(clear,pos); pos+=ENTRY.size
        if not 1<=n<=255 or not 3<=m<=127 or n+m+d>len(clear)-pos: raise FormatError('invalid entry lengths')
        try: name=clear[pos:pos+n].decode('utf-8'); mime=clear[pos+n:pos+n+m].decode('ascii')
        except UnicodeError as e: raise FormatError('invalid metadata encoding') from e
        nb,_=_metadata(name,mime)
        if nb in names: raise FormatError('duplicate name')
        names.add(nb); pos+=n+m; entries.append(Entry(name,mime,clear[pos:pos+d])); pos+=d
    if pos!=len(clear): raise FormatError('trailing plaintext')
    return entries

def inspect_header(blob):
    if not HEADER+34 <= len(blob) <= MAX_FILE: raise FormatError('invalid file size')
    magic,v,profile,suite,length,nonce=PREFIX.unpack_from(blob)
    if (magic,v,profile,suite)!=(MAGIC,1,1,1): raise FormatError('unsupported format/profile/suite')
    if length!=len(blob)-HEADER: raise FormatError('invalid ciphertext length')
    return nonce

def _seal_fixture(entries,password,cek,salt,wrap_nonce,payload_nonce):
    # Private test hook only; never expose deterministic nonces to public API.
    clear=encode_entries(entries)
    prefix=PREFIX.pack(MAGIC,1,1,1,len(clear)+16,payload_nonce)+salt+wrap_nonce
    wrapped=_seal(_derive(password,salt),wrap_nonce,cek,WRAP_DOMAIN+prefix)
    header=prefix+wrapped
    return header+_seal(cek,payload_nonce,clear,PAYLOAD_DOMAIN+header)

def seal(entries,password):
    return _seal_fixture(entries,password,os.urandom(32),os.urandom(16),os.urandom(24),os.urandom(24))

def open_file(blob,password):
    nonce=inspect_header(blob)
    cek=_open(_derive(password,blob[44:60]),blob[60:84],blob[84:132],WRAP_DOMAIN+blob[:84])
    clear=_open(cek,nonce,blob[HEADER:],PAYLOAD_DOMAIN+blob[:HEADER])
    return decode_entries(clear)
