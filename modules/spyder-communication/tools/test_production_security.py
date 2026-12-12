#!/usr/bin/env python3
"""Exact SQL and private operator tooling tests; not a Rust or APNs test."""
import json,sqlite3,tempfile,unittest,os
from pathlib import Path
from push_routes import change,change_device,read_private,replace_private
ROOT=Path(__file__).resolve().parents[3]
P=ROOT/'docs/messenger/production-security'
class Security(unittest.TestCase):
    def config(self): return dict(environment='sandbox',topic='com.spyder.wallet',certificate='/private/cert',mailbox_db='/private/mail',state_db='/private/state',routes=[])
    def record(self): return dict(mailbox='a'*64,token='b'*64)
    def test_enroll_revoke(self):
        c=change(self.config(),'enroll',self.record()); self.assertEqual(c['routes'],[self.record()]);self.assertEqual(change(c,'revoke',{'mailbox':'a'*64})['routes'],[])
    def test_rotate(self):
        c=change(self.config(),'enroll',self.record());r={**self.record(),'token':'c'*64};self.assertEqual(change(c,'enroll',r)['routes'],[r])
    def test_rotate_all_device_routes(self):
        c=self.config(); c['routes']=[self.record(),{'mailbox':'d'*64,'token':'b'*64},{'mailbox':'e'*64,'token':'f'*64}]
        next=change_device(c,'rotate-device',{'old_token':'b'*64,'new_token':'c'*64})
        self.assertEqual([r['token'] for r in next['routes']],['c'*64,'c'*64,'f'*64]);self.assertEqual(c['routes'][0]['token'],'b'*64)
    def test_revoke_all_device_routes(self):
        c=self.config(); c['routes']=[self.record(),{'mailbox':'d'*64,'token':'b'*64},{'mailbox':'e'*64,'token':'f'*64}]
        next=change_device(c,'revoke-device',{'old_token':'b'*64});self.assertEqual(next['routes'],[c['routes'][2]])
    def test_device_merge_rejected(self):
        c=self.config(); c['routes']=[self.record(),{'mailbox':'e'*64,'token':'f'*64}]
        with self.assertRaises(ValueError):change_device(c,'rotate-device',{'old_token':'b'*64,'new_token':'f'*64})
    def test_unknown_device_rejected(self):
        c=change(self.config(),'enroll',self.record())
        with self.assertRaises(ValueError):change_device(c,'revoke-device',{'old_token':'f'*64})
    def test_invalid_token(self):
        with self.assertRaises(ValueError):change(self.config(),'enroll',{**self.record(),'token':'a\n'})
    def test_unknown_revoke(self):
        with self.assertRaises(ValueError):change(self.config(),'revoke',{'mailbox':'a'*64})
    def test_duplicate_routes(self):
        with self.assertRaises(ValueError):change({**self.config(),'routes':[self.record(),self.record()]},'enroll',self.record())
    def test_route_limit(self):
        c={**self.config(),'routes':[{'mailbox':f'{i:064x}','token':'b'*64} for i in range(1024)]}
        with self.assertRaises(ValueError):change(c,'enroll',self.record())
    def test_private_atomic(self):
        with tempfile.TemporaryDirectory() as d:
            p=Path(d)/'c';replace_private(p,self.config());self.assertEqual(p.stat().st_mode&0o777,0o600);self.assertEqual(read_private(p),self.config());p.chmod(0o644)
            with self.assertRaises(ValueError):read_private(p)
    def test_symlink(self):
        with tempfile.TemporaryDirectory() as d:
            p=Path(d)/'c';replace_private(p,self.config());q=Path(d)/'link';q.symlink_to(p)
            with self.assertRaises(OSError):read_private(q)
    def test_quota_sql(self):
        db=sqlite3.connect(':memory:');db.execute('CREATE TABLE packets(mailbox BLOB,body BLOB)');q=(P/'mailbox-byte-quota.sql').read_text();self.assertEqual(db.execute(q,(b'a',)).fetchone(),(0,0));db.executemany('INSERT INTO packets VALUES(?,?)',[(b'a',b'x'*10),(b'a',None),(b'b',b'y'*20)]);self.assertEqual(db.execute(q,(b'a',)).fetchone(),(10,30));db.execute('UPDATE packets SET body=NULL WHERE mailbox=?',(b'a',));self.assertEqual(db.execute(q,(b'a',)).fetchone(),(0,20))
    def test_prune_sql(self):
        db=sqlite3.connect(':memory:');db.executescript((ROOT/'docs/messenger/push-media/push-state.sql').read_text());db.executescript("CREATE TEMP TABLE active_routes(device TEXT,mailbox BLOB); INSERT INTO active_routes VALUES('keep',X'01'); INSERT INTO seen VALUES('keep',X'01',X'01',100),('keep',X'02',X'02',100),('revoke',X'03',X'03',100); INSERT INTO devices VALUES('keep',10),('revoke',10);");db.executescript((P/'push-prune.sql').read_text());self.assertEqual(db.execute('SELECT device,mailbox FROM seen').fetchall(),[('keep',b'\x01')]);self.assertEqual(db.execute('SELECT device FROM devices').fetchall(),[('keep',)])
if __name__=='__main__':unittest.main()
