#!/usr/bin/env python3
import tempfile
import unittest
from pathlib import Path
import mailbox_plan as m

class Plans(unittest.TestCase):
    def setUp(self):
        self.a='A'*44; self.b='B'*44
        self.nodes=[{'relay':c*44,'address':f'/ip4/127.0.0.1/tcp/4001/p2p/{c*44}','failure_domain':f'domain-{c}'} for c in 'CDEF']
    def test_placement(self):
        a=m.choose(self.nodes,self.a,self.b); self.assertEqual(len(a),3); self.assertEqual(a,m.choose(self.nodes[::-1],self.a,self.b)); self.assertEqual(len({n['failure_domain'] for n in a}),3)
    def test_insufficient_domains(self):
        for n in self.nodes:n['failure_domain']='same'
        with self.assertRaises(ValueError):m.choose(self.nodes,self.a,self.b)
    def test_duplicate(self):
        with self.assertRaises(ValueError):m.choose(self.nodes+[self.nodes[0]],self.a,self.b)
    def test_cloudflare(self):
        self.nodes[0]['address']=f'/dns4/a.workers.dev/tcp/4001/p2p/{self.nodes[0]["relay"]}'
        with self.assertRaises(ValueError):m.choose(self.nodes,self.a,self.b)
    def test_capability_split(self):
        i,o,r=m.create(self.nodes,self.a,self.b)
        for read,write in zip(i['read'],o['write']):
            self.assertEqual(r[read['relay']]['read'],read['read']); self.assertNotIn('read',write); self.assertNotIn('write',r[read['relay']]); self.assertEqual(write['mailbox'],m.digest(b'SPYDER-MAILBOX-READ-V1',bytes.fromhex(read['read'])).hex());self.assertEqual(r[read['relay']]['write_commitment'],m.digest(b'SPYDER-MAILBOX-WRITE-V1',bytes.fromhex(write['write'])).hex())
    def test_combine(self):
        i,_,_=m.create(self.nodes,self.a,self.b); _,o,_=m.create(self.nodes,self.b,self.a); p=m.combine(i,o);self.assertEqual(p['owner'],self.a);self.assertEqual(p['peer'],self.b); self.assertEqual(len(p['write']),3);self.assertEqual(len(p['read']),3)
        with self.assertRaises(ValueError):m.combine(i,m.create(self.nodes,self.a,self.b)[1])
    def test_bad_secret(self):
        i,_,_=m.create(self.nodes,self.a,self.b); _,o,_=m.create(self.nodes,self.b,self.a);o['write'][0]['write']='0'*64
        with self.assertRaises(ValueError):m.combine(i,o)
    def test_private_file(self):
        with tempfile.TemporaryDirectory() as t:
            p=Path(t)/'plan';m.write_private(p,{'x':1});self.assertEqual(p.stat().st_mode&0o777,0o600);self.assertEqual(m.read_json(p,True),{'x':1})
            with self.assertRaises(FileExistsError):m.write_private(p,{})
            p.chmod(0o644)
            with self.assertRaises(ValueError):m.read_json(p,True)
if __name__=='__main__': unittest.main()
