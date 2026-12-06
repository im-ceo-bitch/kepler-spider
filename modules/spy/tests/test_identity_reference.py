"""Independent test oracle, NOT production HPKE. RFC 9180 A.2.1 checks the
key schedule; cryptography supplies X25519, Ed25519 and AEAD; libsodium XChaCha.
All keys in the fixture are PUBLIC test values. Never use them in real files.
"""
import base64, hashlib, hmac, json, random, struct, sys, unittest
from pathlib import Path
from cryptography.hazmat.primitives.asymmetric import x25519, ed25519
from cryptography.hazmat.primitives.ciphers.aead import ChaCha20Poly1305
from cryptography.exceptions import InvalidTag, InvalidSignature
ROOT=Path(__file__).resolve().parents[1]
sys.path.insert(0,str(ROOT/'reference'))
import spy_ref as s
KEM=b'KEM\x00\x20'; SUITE=b'HPKE\x00\x20\x00\x01\x00\x03'; INFO=b'SPY1/identity-hpke\0'
CARD_DOMAIN=b'SPY1/recipient-card\0'; CARD_MAGIC=b'SPYKEY1\0'

def extract(salt,ikm): return hmac.digest(salt or bytes(32),ikm,'sha256')
def expand(prk,info,length):
    assert 0<length<=32  # all lengths in this specific test suite fit one block
    return hmac.digest(prk,info+b'\x01','sha256')[:length]
def lex(suite,salt,label,ikm): return extract(salt,b'HPKE-v1'+suite+label+ikm)
def lxp(suite,prk,label,info,length): return expand(prk,length.to_bytes(2,'big')+b'HPKE-v1'+suite+label+info,length)
def key_schedule(dh,enc,pk,info):
    shared=lxp(KEM,lex(KEM,b'',b'eae_prk',dh),b'shared_secret',enc+pk,32)
    context=b'\0'+lex(SUITE,b'',b'psk_id_hash',b'')+lex(SUITE,b'',b'info_hash',info)
    secret=lex(SUITE,shared,b'secret',b'')
    return lxp(SUITE,secret,b'key',context,32),lxp(SUITE,secret,b'base_nonce',context,12)
def xsk(raw): return x25519.X25519PrivateKey.from_private_bytes(raw)
def pk(sk): return sk.public_key().public_bytes_raw()
def seal_identity(clear,recipient,ephemeral,cek,nonce):
    e=xsk(ephemeral); enc=pk(e); h=s.PREFIX.pack(s.MAGIC,1,2,1,len(clear)+16,nonce)+enc
    key,n=key_schedule(e.exchange(x25519.X25519PublicKey.from_public_bytes(recipient)),enc,recipient,INFO)
    h+=ChaCha20Poly1305(key).encrypt(n,cek,s.WRAP_DOMAIN+h)
    return h+s._seal(cek,nonce,clear,s.PAYLOAD_DOMAIN+h)
def open_identity(blob,private):
    if not 158<=len(blob)<=s.MAX_FILE: raise s.FormatError('size')
    magic,v,profile,suite,length,nonce=s.PREFIX.unpack_from(blob)
    if (magic,v,profile,suite)!=(s.MAGIC,1,2,1) or length!=len(blob)-124 or length-16>s.MAX_PLAIN: raise s.FormatError('header')
    sk=xsk(private); enc=blob[44:76]
    key,n=key_schedule(sk.exchange(x25519.X25519PublicKey.from_public_bytes(enc)),enc,pk(sk),INFO)
    cek=ChaCha20Poly1305(key).decrypt(n,blob[76:124],s.WRAP_DOMAIN+blob[:76])
    return s.decode_entries(s._open(cek,nonce,blob[124:],s.PAYLOAD_DOMAIN+blob[:124]))
def card(root,recipient):
    sk=ed25519.Ed25519PrivateKey.from_private_bytes(root); prefix=CARD_MAGIC+pk(sk)+recipient
    return base64.b64encode(prefix+sk.sign(CARD_DOMAIN+prefix)).decode()
def verify_card(text,expected):
    if len(text)!=184 or len(expected)!=64: raise ValueError('length')
    data=base64.b64decode(text,validate=True)
    if len(data)!=136 or base64.b64encode(data).decode()!=text or data[:8]!=CARD_MAGIC or data[8:40].hex()!=expected: raise ValueError('binding')
    ed25519.Ed25519PublicKey.from_public_bytes(data[8:40]).verify(data[72:],CARD_DOMAIN+data[:72])
    xsk(bytes(range(32))).exchange(x25519.X25519PublicKey.from_public_bytes(data[40:72]))
    return data[40:72]
# Public, deterministic test keys. Not derived from a real wallet.
PRIVATE=bytes(range(32)); EPHEMERAL=bytes(range(32,64)); ROOT_KEY=bytes(range(64,96)); CEK=bytes(range(96,128)); NONCE=bytes(range(128,152))
ENTRIES=[s.Entry('private.txt','text/plain',b'CONFIDENTIAL TEST PAYLOAD')]
PUBLIC=pk(xsk(PRIVATE)); EXPECTED=pk(ed25519.Ed25519PrivateKey.from_private_bytes(ROOT_KEY)).hex()

def vector():
    blob=seal_identity(s.encode_entries(ENTRIES),PUBLIC,EPHEMERAL,CEK,NONCE)
    return {'warning':'PUBLIC TEST KEYS ONLY', 'private_hex':PRIVATE.hex(),'public_hex':PUBLIC.hex(),'identity_id':EXPECTED,'card_base64':card(ROOT_KEY,PUBLIC),'file_hex':blob.hex(),'clear_hex':s.encode_entries(ENTRIES).hex()}
class IdentityReferenceTests(unittest.TestCase):
    def test_rfc9180_a2_1(self):
        h=bytes.fromhex; e=xsk(h('f4ec9b33b792c372c1d2c2063507b684ef925b8c75a42dbcbf57d63ccd381600'))
        recipient=h('4310ee97d88cc1f088a5576c77ab0cf5c3ac797f3d95139c6c84b5429c59662a')
        key,n=key_schedule(e.exchange(x25519.X25519PublicKey.from_public_bytes(recipient)),pk(e),recipient,h('4f6465206f6e2061204772656369616e2055726e'))
        self.assertEqual(key.hex(),'ad2744de8e17f4ebba575b3f5f5a8fa1f69c2a07f6e7500bc60ca6e3e3ec1c91')
        self.assertEqual(n.hex(),'5c4d98150661b848853b547f')
        self.assertEqual(ChaCha20Poly1305(key).encrypt(n,h('4265617574792069732074727574682c20747275746820626561757479'),b'Count-0').hex(),'1c5250d8034ec2b784ba2cfd69dbdb8af406cfe3ff938e131f0def8c8b60b4db21993c62ce81883d2dd1b51a28')
    def test_fixture(self):
        self.assertEqual(vector(),json.loads((ROOT/'fixtures/identity-v1.json').read_text()))
        blob=(ROOT/'fixtures/identity-v1.spy').read_bytes()
        self.assertEqual(blob.hex(),vector()['file_hex']); self.assertEqual(open_identity(blob,PRIVATE),ENTRIES)
    def test_wrong_recipient(self):
        with self.assertRaises(InvalidTag): open_identity(bytes.fromhex(vector()['file_hex']),EPHEMERAL)
    def test_tamper_all_bytes(self):
        blob=bytes.fromhex(vector()['file_hex'])
        for i in range(len(blob)):
            b=bytearray(blob); b[i]^=1
            with self.assertRaises((s.FormatError,s.AuthenticationError,InvalidTag,ValueError)): open_identity(bytes(b),PRIVATE)
    def test_truncated_appended(self):
        blob=bytes.fromhex(vector()['file_hex'])
        for i in range(len(blob)):
            with self.assertRaises(s.FormatError): open_identity(blob[:i],PRIVATE)
        with self.assertRaises(s.FormatError): open_identity(blob+b'\0',PRIVATE)
    def test_card_binding(self):
        text=card(ROOT_KEY,PUBLIC); self.assertEqual(verify_card(text,EXPECTED),PUBLIC)
        with self.assertRaises(ValueError): verify_card(text,'00'*32)
        with self.assertRaises(ValueError): verify_card(text+'\n',EXPECTED)
    def test_card_tampering(self):
        data=base64.b64decode(card(ROOT_KEY,PUBLIC))
        for i in range(len(data)):
            b=bytearray(data); b[i]^=1
            with self.assertRaises((ValueError,InvalidSignature)): verify_card(base64.b64encode(b).decode(),EXPECTED)
    def test_signed_low_order_key_rejected(self):
        with self.assertRaises(ValueError): verify_card(card(ROOT_KEY,bytes(32)),EXPECTED)
    def test_no_plaintext(self):
        blob=bytes.fromhex(vector()['file_hex'])
        for secret in (PRIVATE,CEK,ENTRIES[0].name.encode(),ENTRIES[0].data): self.assertNotIn(secret,blob)
    def test_random_parser(self):
        rng=random.Random(42)
        for _ in range(1000):
            with self.assertRaises(s.FormatError): open_identity(rng.randbytes(rng.randrange(0,512)),PRIVATE)
if __name__=='__main__': unittest.main()
