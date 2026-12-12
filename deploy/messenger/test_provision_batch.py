import copy
import sqlite3
import tempfile
import unittest
from pathlib import Path
import provision_batch as p

class BatchTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory(); self.addCleanup(self.tmp.cleanup)
        self.db = Path(self.tmp.name)/'mailbox.sqlite'
        self.box = 'a'*64; self.other = 'b'*64
        with sqlite3.connect(self.db) as db:
            db.execute('CREATE TABLE mailboxes(id BLOB PRIMARY KEY, lease INTEGER)')
            db.executemany('INSERT INTO mailboxes VALUES(?,?)', [(bytes.fromhex(self.box), 200),(bytes.fromhex(self.other),50)])
        self.config = dict(environment='sandbox', topic='com.spyder.wallet', certificate='/private/cert.pem', mailbox_db=str(self.db), state_db='/private/state.sqlite', routes=[])
        self.route = dict(mailbox=self.box, token='1'*64)
    def test_batch(self):
        rec = dict(read='a'*64,write_commitment='b'*64)
        self.assertEqual(p.registration_batch([rec]),[rec])
    def test_duplicate_registration(self):
        rec = dict(read='a'*64,write_commitment='b'*64)
        with self.assertRaises(ValueError): p.registration_batch([rec,rec])
    def test_zero_registration(self):
        with self.assertRaises(ValueError): p.registration_batch([dict(read='0'*64,write_commitment='b'*64)])
    def test_batch_size(self):
        for items in ([],[{}]*129):
            with self.assertRaises(ValueError): p.registration_batch(items)
    def test_enroll_and_repeat(self):
        out=p.enroll_batch(self.config,[self.route],self.db,100)
        self.assertEqual(out['routes'],[self.route]);self.assertEqual(self.config['routes'],[])
        self.assertEqual(p.enroll_batch(out,[self.route],self.db,100),out)
    def test_expired_and_unknown(self):
        for box in (self.other,'c'*64):
            with self.assertRaises(ValueError): p.enroll_batch(self.config,[self.route,dict(mailbox=box,token='2'*64)],self.db,100)
        self.assertEqual(self.config['routes'],[])
    def test_duplicate_and_conflict(self):
        with self.assertRaises(ValueError): p.enroll_batch(self.config,[self.route,self.route],self.db,100)
        conf=copy.deepcopy(self.config);conf['routes']=[self.route]
        with self.assertRaises(ValueError): p.enroll_batch(conf,[dict(mailbox=self.box,token='2'*64)],self.db,100)
    def test_wrong_database(self):
        other=Path(self.tmp.name)/'other';other.touch()
        with self.assertRaises(ValueError): p.enroll_batch(self.config,[self.route],other,100)
    def test_malformed_config(self):
        conf=copy.deepcopy(self.config);conf['topic']='wrong'
        with self.assertRaises(ValueError):p.enroll_batch(conf,[self.route],self.db,100)
    def test_invalid_token(self):
        with self.assertRaises(ValueError): p.enroll_batch(self.config,[dict(mailbox=self.box,token='bad')],self.db,100)

if __name__=='__main__': unittest.main()
