import json
import os
from pathlib import Path
import random
import struct
import sys
import unittest
from unittest.mock import patch

ROOT=Path(__file__).resolve().parents[1]
sys.path.insert(0,str(ROOT/'reference'))
import spy_ref as s

PASS='SPY fixture only — not a secret 🔐'
ENTRIES=[s.Entry('Договор.txt','text/plain',b'SPY-TEST-CONTENT-NEVER-PLAINTEXT'),s.Entry('blob.bin','application/octet-stream',bytes(range(256))),s.Entry('empty.txt','text/plain',b'')]

class FoundationTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.blob=s.seal(ENTRIES,PASS)
    def test_roundtrip(self):
        self.assertEqual(s.open_file(self.blob,PASS),ENTRIES)
    def test_fresh_randomness(self):
        second=s.seal(ENTRIES,PASS)
        for a,b in [(20,44),(44,60),(60,84),(84,132),(132,len(second))]:
            self.assertNotEqual(self.blob[a:b],second[a:b])
        self.assertEqual(s.open_file(second,PASS),ENTRIES)
    def test_plaintext_not_visible(self):
        for e in ENTRIES:
            self.assertNotIn(e.name.encode(),self.blob)
            self.assertNotIn(e.media_type.encode(),self.blob)
        self.assertNotIn(ENTRIES[0].data,self.blob)
        self.assertNotIn(PASS.encode(),self.blob)
        self.assertNotIn(b'NEVER-PLAINTEXT',self.blob.decode('utf-8','replace').encode())
    def test_renaming_does_not_change_bytes_or_access(self):
        import tempfile
        with tempfile.TemporaryDirectory() as tmp:
            original=Path(tmp)/'document.spy'; original.write_bytes(self.blob)
            for ext in ('txt','json','zip','pdf','p8','spy'):
                original=original.rename(original.with_suffix('.'+ext))
                self.assertEqual(original.read_bytes(),self.blob)
                self.assertNotIn(ENTRIES[0].data,original.read_bytes())
            self.assertEqual(s.open_file(original.read_bytes(),PASS),ENTRIES)
    def test_wrong_password(self):
        with self.assertRaises(s.AuthenticationError): s.open_file(self.blob,PASS+'!')
    def test_header_or_payload_tampering(self):
        for offset in (20,43,44,59,60,83,84,131,132,len(self.blob)-1):
            with self.subTest(offset=offset):
                b=bytearray(self.blob); b[offset]^=1
                with self.assertRaises(s.AuthenticationError): s.open_file(bytes(b),PASS)
    def test_malformed_header_rejected_before_kdf(self):
        with patch.object(s,'_derive',side_effect=AssertionError('KDF called')):
            for offset in (0,7,8,9,10,11,12,19):
                b=bytearray(self.blob); b[offset]^=1
                with self.assertRaises(s.FormatError): s.open_file(bytes(b),PASS)
            for b in (b'',self.blob[:131],self.blob[:-1],self.blob+b'x'):
                with self.assertRaises(s.FormatError): s.open_file(b,PASS)
            b=bytearray(self.blob); b[10]=2
            with self.assertRaises(s.FormatError): s.open_file(bytes(b),PASS)
    def test_all_truncations(self):
        for n in range(len(self.blob)):
            with self.assertRaises(s.FormatError): s.inspect_header(self.blob[:n])
    def test_invalid_filenames(self):
        for n in ('','.', '..','../a','a/b','a\\b','C:x','a\0b','a\nb','a\u0085b','x'*256):
            with self.subTest(n=n), self.assertRaises(s.FormatError): s.encode_entries([s.Entry(n,'text/plain',b'')])
    def test_invalid_mime(self):
        for m in ('a','/b','a/','a/b/c','TEXT/plain','a/b;foo','a/б','a/b\n'):
            with self.subTest(m=m), self.assertRaises(s.FormatError): s.encode_entries([s.Entry('x',m,b'')])
    def test_invalid_count_duplicate(self):
        for entries in ([],[ENTRIES[0]]*2,[s.Entry(str(i),'a/b',b'') for i in range(129)]):
            with self.assertRaises(s.FormatError): s.encode_entries(entries)
    def test_payload_lengths(self):
        clear=s.encode_entries(ENTRIES)
        for n in range(len(clear)):
            with self.assertRaises(s.FormatError): s.decode_entries(clear[:n])
        with self.assertRaises(s.FormatError): s.decode_entries(clear+b'x')
        corrupt=bytearray(clear); struct.pack_into('>Q',corrupt,6,2**64-1)
        with self.assertRaises(s.FormatError): s.decode_entries(bytes(corrupt))
    def test_authenticated_invalid_inner_payload(self):
        # Valid tags are not sufficient to accept malformed inner data.
        cek=b'K'*32; salt=b'S'*16; wn=b'W'*24; pn=b'P'*24
        clear=b'\0\0'+b'X'*16
        prefix=s.PREFIX.pack(s.MAGIC,1,1,1,len(clear)+16,pn)+salt+wn
        header=prefix+s._seal(s._derive(PASS,salt),wn,cek,s.WRAP_DOMAIN+prefix)
        blob=header+s._seal(cek,pn,clear,s.PAYLOAD_DOMAIN+header)
        with self.assertRaises(s.FormatError): s.open_file(blob,PASS)
    def test_password_limits_and_exact_utf8(self):
        for p in ('','a'*1025,'\ud800'):
            with self.assertRaises(s.FormatError): s._derive(p,b'S'*16)
        b=s.seal([ENTRIES[0]],' é ')
        self.assertEqual(s.open_file(b,' é '),[ENTRIES[0]])
        for p in ('é',' e\u0301 '):
            with self.assertRaises(s.AuthenticationError): s.open_file(b,p)
    def test_minimal_file(self):
        e=[s.Entry('a','a/b',b'')]
        b=s.seal(e,PASS)
        self.assertEqual(len(b),166)
        self.assertEqual(s.open_file(b,PASS),e)
    def test_size_bound(self):
        with patch.object(s,'MAX_PLAIN',64):
            with self.assertRaises(s.FormatError): s.encode_entries([s.Entry('a','a/b',b'x'*65)])
        with patch.object(s,'MAX_FILE',len(self.blob)-1):
            with self.assertRaises(s.FormatError): s.inspect_header(self.blob)
    def test_random_input_parser(self):
        rng=random.Random(42)
        for _ in range(1500):
            b=rng.randbytes(rng.randrange(0,512))
            for parser in (s.inspect_header,s.decode_entries):
                try: parser(b)
                except s.FormatError: pass
    def test_golden_vector(self):
        fixture=json.loads((ROOT/'fixtures/password-v1.json').read_text())
        args=[bytes.fromhex(fixture[k]) for k in ('cek','salt','wrap_nonce','payload_nonce')]
        expected=bytes.fromhex(fixture['file_hex'])
        self.assertEqual(expected,(ROOT/'fixtures/password-v1.spy').read_bytes())
        self.assertEqual(s._seal_fixture(ENTRIES,PASS,*args),expected)
        self.assertEqual(s.open_file(expected,PASS),ENTRIES)

if __name__=='__main__': unittest.main()
