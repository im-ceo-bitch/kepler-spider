import hashlib, json, os, pathlib, sys, tempfile, threading, unittest, urllib.request, urllib.error, uuid
from http.server import HTTPServer
sys.path.insert(0, str(pathlib.Path(__file__).resolve().parents[1]))
import bridge
import chatgpt_account as cg

class BridgeTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory(); self.addCleanup(self.tmp.cleanup)
        self.home = pathlib.Path(self.tmp.name); self.token = 'a' * 64; self.workspace = str(uuid.uuid4())
        self.conf = {'workspace': self.workspace, 'digest': hashlib.sha256(self.token.encode()).hexdigest()}
        p = self.home / 'pair.json'; p.write_text(json.dumps(self.conf)); p.chmod(0o600)
        self.server = HTTPServer(('127.0.0.1', 0), bridge.handler_for(self.home)); self.thread = threading.Thread(target=self.server.serve_forever, daemon=True); self.thread.start(); self.addCleanup(self.close)
    def close(self):
        self.server.shutdown(); self.server.server_close(); self.thread.join(3)
    def send(self, action='status', token=None, path=bridge.PATH, **extra):
        obj = {'workspace': self.workspace, 'action': action, **extra}
        req = urllib.request.Request(f'http://127.0.0.1:{self.server.server_port}{path}', json.dumps(obj).encode(), {'Authorization': 'Bearer ' + (token if token is not None else self.token), 'Content-Type': 'application/json'})
        try: resp = urllib.request.urlopen(req, timeout=4)
        except urllib.error.HTTPError as e: resp = e
        with resp: return resp.status, json.loads(resp.read()), resp.headers.get('Cache-Control')
    def test_setup_code(self):
        import base64
        value = bridge.setup_code('https://mac.example.com:8443', self.workspace, self.token)
        self.assertTrue(value.startswith('SPIDERPASS1.'))
        self.assertEqual(json.loads(base64.b64decode(value.split('.',1)[1])), {'origin':'https://mac.example.com:8443','workspace':self.workspace,'token':self.token})
        for origin in ('http://mac.example.com','https://user@mac.example.com','https://mac.example.com/path','https://mac.example.com?x=1','https://mac.example.com/#x'):
            with self.assertRaises(ValueError): bridge.setup_code(origin,self.workspace,self.token)
    def test_status_and_no_cache(self):
        code, body, cache = self.send(); self.assertEqual(code, 200); self.assertEqual(body['code'], 'HOST_OPT_IN_REQUIRED'); self.assertEqual(cache, 'no-store')
    def test_wrong_token_and_workspace(self):
        self.assertEqual(self.send(token='b'*64)[0], 403); self.assertEqual(self.send(workspace=str(uuid.uuid4()))[0], 403)
    def test_no_unscoped_prompt_or_general_agent_route(self):
        self.assertEqual(self.send('ask', prompt='secret')[0], 409); self.assertEqual(self.send(prompt='secret')[0], 409); self.assertEqual(self.send(path='/v1/kelvin/command')[0], 404)
    def test_ask_validation_and_scope(self):
        op = str(uuid.uuid4())
        self.assertEqual(self.send('ask', model='openai/gpt-fixture', operation=op, prompt='Find GitHub')[1]['code'], 'TEST_REQUIRED')
        for bad in ['', ' ', 'x'*(cg.MAX_PROMPT+1), '🙂'*(cg.MAX_PROMPT//4+1)]:
            self.assertEqual(self.send('ask', model='openai/gpt-fixture', operation=op, prompt=bad)[0], 409)
        self.assertEqual(self.send('ask', model='openai/gpt-fixture', prompt='Find GitHub')[0], 409)
        self.assertEqual(self.send('ask', model='openai/gpt-fixture', operation=op, prompt='Find GitHub', vault='secret')[0], 409)
        self.assertEqual(self.send('ask', model='openai/gpt-fixture', operation=op, prompt='Find GitHub', token='b'*64)[0], 403)
    def test_reply_scoped_to_operation(self):
        from unittest.mock import patch
        op = str(uuid.uuid4())
        result = {'state':'connected','code':'VERIFIED','models':['openai/gpt-fixture'],'model':'openai/gpt-fixture','operation':op,'reply':'fixture result'}
        with patch.object(cg.Manager, 'request', side_effect=lambda *_: dict(result)):
            self.assertEqual(self.send('ask',model='openai/gpt-fixture',operation=op,prompt='Find GitHub')[1]['reply'],'fixture result')
            self.assertEqual(self.send('status',operation=op)[1]['reply'],'fixture result')
            self.assertNotIn('reply',self.send('status')[1])
            self.assertNotIn('reply',self.send('status',operation=str(uuid.uuid4()))[1])
            self.assertNotIn('reply',self.send('cancel',operation=op)[1])
    def test_operation_and_model_validation(self):
        self.assertEqual(self.send('test', model='openai/../../secret', operation=str(uuid.uuid4()))[0], 409)
        self.assertEqual(self.send('start')[0], 409); self.assertEqual(self.send('cancel', operation='bad')[0], 409)
    def test_revocation_and_permissions(self):
        p = self.home / 'pair.json'; p.chmod(0o644); self.assertEqual(self.send()[0], 409); p.unlink(); self.assertNotEqual(self.send()[0], 200)
if __name__ == '__main__': unittest.main()
