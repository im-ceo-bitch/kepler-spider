import hashlib, http.client, json, os, pathlib, sys, tempfile, threading, time, unittest, uuid
from unittest.mock import patch
from http.server import HTTPServer
sys.path.insert(0,str(pathlib.Path(__file__).resolve().parents[1]))
import bridge
import chatgpt_account as cg
class PrivacyBridge(unittest.TestCase):
    def setUp(self):
        self.tmp=tempfile.TemporaryDirectory(); self.addCleanup(self.tmp.cleanup)
        self.home=pathlib.Path(self.tmp.name); self.token='a'*64; self.workspace=str(uuid.uuid4())
        self.conf={'workspace':self.workspace,'digest':hashlib.sha256(self.token.encode()).hexdigest()}
        self.pair=self.home/'pair.json'; self.pair.write_text(json.dumps(self.conf)); self.pair.chmod(0o600)
        self.server=HTTPServer(('127.0.0.1',0),bridge.handler_for(self.home)); self.worker=threading.Thread(target=self.server.serve_forever,daemon=True);self.worker.start();self.addCleanup(self.stop)
    def stop(self):
        self.server.shutdown(); self.server.server_close(); self.worker.join(3)
    def request(self, body=None, headers=None):
        if body is None: body=json.dumps({'workspace':self.workspace,'action':'status'}).encode()
        conn=http.client.HTTPConnection('127.0.0.1',self.server.server_port,timeout=4)
        try:
            conn.putrequest('POST',bridge.PATH)
            if headers is None: headers=[('Authorization','Bearer '+self.token)]
            for k,v in [('Content-Type','application/json'),('Content-Length',str(len(body))),*headers]: conn.putheader(k,v)
            conn.endheaders(body); response=conn.getresponse(); return response.status,json.loads(response.read()),response.getheader('Cache-Control')
        finally: conn.close()
    def test_header_bearer_required(self):
        for headers in [[],[('Authorization',self.token)],[('Authorization','Bearer '+self.token),('Authorization','Bearer '+self.token)],[('Authorization','Basic '+self.token)]]:
            self.assertEqual(self.request(headers=headers)[0],403)
        self.assertEqual(self.request()[0],200)
    def test_ambiguous_framing(self):
        for extra in [('Content-Length','1'),('Transfer-Encoding','chunked'),('Content-Type','application/json')]:
            self.assertEqual(self.request(headers=[('Authorization','Bearer '+self.token),extra])[0],400)
    def test_duplicate_fields(self):
        body=('{"workspace":"'+self.workspace+'","action":"ask","action":"status"}').encode()
        self.assertEqual(self.request(body=body)[0],400)
    def test_pair_file_symlink_fifo_and_bad_shape(self):
        self.pair.unlink(); target=self.home/'outside';target.write_text(json.dumps(self.conf));target.chmod(0o600)
        self.pair.symlink_to(target); self.assertEqual(self.request()[0],409);self.pair.unlink()
        os.mkfifo(self.pair,0o600); self.assertEqual(self.request()[0],409); self.pair.unlink()
        self.pair.write_text('[]');self.pair.chmod(0o600);self.assertEqual(self.request()[0],409)
    def test_revocation_before_reply(self):
        def revoke(*_):
            self.pair.unlink();return {'state':'connected','reply':'fixture-only'}
        with patch.object(cg.Manager,'request',side_effect=revoke):
            status,body,cache=self.request()
            self.assertEqual(status,403);self.assertNotIn('reply',body);self.assertEqual(cache,'no-store')
    def test_pair_permissions_on_create(self):
        p=self.home/'new.json'; bridge.write_private(p,{'fixture':True});self.assertEqual(p.stat().st_mode & 0o777,0o600)
    def test_config_rejects_fifo(self):
        os.mkfifo(self.home/'chatgpt-cli.json',0o600)
        with self.assertRaisesRegex(cg.SafeError,'UNSAFE_STORAGE'): cg.cli_config(self.home)
    def test_reply_ack_and_expiry(self):
        account=cg.Account(self.home,self.conf,lambda:True); op=str(uuid.uuid4())
        account.update(operation=op,state='connected',code='VERIFIED',reply='fixture-only')
        self.assertEqual(account.snapshot(op)['reply'],'fixture-only')
        account.request('cancel',operation=str(uuid.uuid4()));self.assertIn('reply',account.snapshot(op))
        account.request('cancel',operation=op);self.assertNotIn('reply',account.snapshot(op));self.assertIsNone(account.value['reply'])
        with patch.object(cg,'REPLY_TTL',0.03):
            account.update(reply='fixture-only'); deadline=time.monotonic()+1
            while account.value['reply'] is not None and time.monotonic()<deadline: time.sleep(.01)
            self.assertIsNone(account.value['reply']);self.assertNotIn('reply',account.snapshot(op))
if __name__=='__main__':unittest.main()
