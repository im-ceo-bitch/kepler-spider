#!/usr/bin/env python3
"""Exercise the exact SQL used by the Rust pilot; not a Rust/APNs test."""
import sqlite3, unittest, json, re
from pathlib import Path
ROOT=Path(__file__).resolve().parents[3]
P=ROOT/'docs/messenger/push-media'
class PushSQL(unittest.TestCase):
    def setUp(self):
        self.mail=sqlite3.connect(':memory:'); self.state=sqlite3.connect(':memory:')
        self.mail.executescript('CREATE TABLE mailboxes(id BLOB PRIMARY KEY,lease INTEGER); CREATE TABLE packets(mailbox BLOB,id BLOB,body BLOB,expires INTEGER);')
        self.state.executescript((P/'push-state.sql').read_text()); self.query=(P/'push-select.sql').read_text()
        self.mail.executemany('INSERT INTO mailboxes VALUES(?,?)',[(b'a'*32,200),(b'b'*32,90)])
    def add(self,box=b'a'*32,id=b'1'*32,body=b'cipher',expires=200): self.mail.execute('INSERT INTO packets VALUES(?,?,?,?)',(box,id,body,expires))
    def get(self,box=b'a'*32):return self.mail.execute(self.query,(box,100)).fetchall()
    def test_active(self):self.add();self.assertEqual(self.get(),[(b'1'*32,)])
    def test_tombstone(self):self.add(body=None);self.assertEqual(self.get(),[])
    def test_expired_packet(self):self.add(expires=100);self.assertEqual(self.get(),[])
    def test_expired_lease(self):self.add(box=b'b'*32);self.assertEqual(self.get(b'b'*32),[])
    def test_wrong_box(self):self.add(box=b'b'*32);self.assertEqual(self.get(),[])
    def test_limit(self):
        for i in range(600):self.add(id=i.to_bytes(32,'big'))
        self.assertEqual(len(self.get()),512)
    def test_dedup(self):
        self.state.execute('INSERT OR IGNORE INTO seen VALUES(?,?,?,?)',('device',b'a'*32,b'1'*32,200)); self.state.execute('INSERT OR IGNORE INTO seen VALUES(?,?,?,?)',('device',b'a'*32,b'1'*32,200));self.assertEqual(self.state.execute('SELECT COUNT(*) FROM seen').fetchone(),(1,))
    def test_payload(self):
        source=(ROOT/'modules/spyder-communication/src/bin/spyder-push.rs').read_text(); p=json.loads(re.search(r'const PAYLOAD:&str=r#"(.*?)"#;',source).group(1));self.assertEqual(set(p),{'aps','spyder_event'});self.assertEqual(p['spyder_event'],'messenger_v2');self.assertEqual(set(p['aps']),{'alert','sound'});self.assertEqual(set(p['aps']['alert']),{'title','loc-key'});self.assertEqual(p['aps']['alert']['loc-key'],'SPIDER_PUSH_GENERIC_BODY')
        for lang in ('ru','en','uz'):
            self.assertIn('"SPIDER_PUSH_GENERIC_BODY" = ',(ROOT/f'Console/Resources/{lang}.lproj/Localizable.strings').read_text())
if __name__=='__main__':unittest.main()
