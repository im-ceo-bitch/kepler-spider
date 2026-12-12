import copy
import unittest
from inventory import compile_inventory

class InventoryTests(unittest.TestCase):
    def make(self):
        return {'version':1,'nodes':[dict(role='relay' if i<2 else 'mailbox',peer_id='1'*40+str(i+1),address=f'/ip4/10.1.0.{i+1}/tcp/4001/p2p/'+ '1'*40+str(i+1),failure_domain=f'zone-{i}') for i in range(5)]}
    def test_outputs(self):
        r,m=compile_inventory(self.make());self.assertEqual(len(r['relay_addresses']),2);self.assertEqual(len(m),3);self.assertEqual(set(m[0]),{'relay','address','failure_domain'})
    def test_missing_replica(self):
        d=self.make();d['nodes'].pop();self.assertRaises(ValueError,compile_inventory,d)
    def test_duplicate_peer(self):
        d=self.make();d['nodes'][1]['peer_id']=d['nodes'][0]['peer_id'];self.assertRaises(ValueError,compile_inventory,d)
    def test_duplicate_domain(self):
        d=self.make();d['nodes'][3]['failure_domain']=d['nodes'][2]['failure_domain'].upper();self.assertRaises(ValueError,compile_inventory,d)
    def test_duplicate_host(self):
        d=self.make();d['nodes'][3]['address']=d['nodes'][3]['address'].replace('10.1.0.4','10.1.0.3');self.assertRaises(ValueError,compile_inventory,d)
    def test_wrong_pin(self):
        d=self.make();d['nodes'][0]['address']=d['nodes'][0]['address'][:-1]+'9';self.assertRaises(ValueError,compile_inventory,d)
    def test_worker_rejected(self):
        d=self.make();d['nodes'][0]['address']=d['nodes'][0]['address'].replace('ip4/10.1.0.1','dns4/a.workers.dev');self.assertRaises(ValueError,compile_inventory,d)
    def test_unspecified_rejected(self):
        d=self.make();d['nodes'][0]['address']=d['nodes'][0]['address'].replace('10.1.0.1','0.0.0.0');self.assertRaises(ValueError,compile_inventory,d)
    def test_no_secret_fields(self):
        d=self.make();d['nodes'][0]['admission']='secret';self.assertRaises(ValueError,compile_inventory,d)
    def test_dns(self):
        d=self.make();d['nodes'][0]['address']=d['nodes'][0]['address'].replace('ip4/10.1.0.1','dns4/relay.my-network.org');compile_inventory(d)
    def test_fake_dns(self):
        d=self.make();d['nodes'][0]['address']=d['nodes'][0]['address'].replace('ip4/10.1.0.1','dns4/relay.example');self.assertRaises(ValueError,compile_inventory,d)

if __name__=='__main__':unittest.main()
