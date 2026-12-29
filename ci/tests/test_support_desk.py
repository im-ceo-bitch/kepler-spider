"""Cloudflare protocol fixtures and local SQLite only. Never open a socket."""
from contextlib import redirect_stdout, redirect_stderr
import importlib.util
import io
import json
import os
from pathlib import Path
import re
import sqlite3
import time
import unittest
from unittest.mock import patch

HERE = Path(__file__).resolve().parents[2] / 'deploy/support'
SPEC = importlib.util.spec_from_file_location('support_desk', HERE / 'desk.py')
desk = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(desk)
TOKEN = 'qa-only-secret-token'
ENV = {'CLOUDFLARE_ACCOUNT_ID': 'b'*32, 'CLOUDFLARE_NAMESPACE_ID': 'c'*32, 'CLOUDFLARE_API_TOKEN': TOKEN}
FIRST, SECOND, OLD = 'a'*24, 'b'*24, 'c'*24


class Response(io.BytesIO):
    def __init__(self, data, status=200, **headers):
        super().__init__(data)
        self.status = status
        self.fields = {'Content-Type': 'application/json; charset=utf-8', 'Content-Length': str(len(data))}
        self.fields.update(headers)

    def getheader(self, name, default=None):
        return self.fields.get(name, default)


def wire(columns, rows):
    page = dict(columns=columns, rows=rows, meta=dict(rows_read=len(rows)))
    return dict(success=True, errors=[], messages=[], result=dict(results=[page]))


class SupportDesk(unittest.TestCase):
    def setUp(self):
        env = patch.dict(os.environ, ENV)
        env.start()
        self.addCleanup(env.stop)
        https = patch.object(desk.http.client, 'HTTPSConnection')
        self.client = https.start()
        self.addCleanup(https.stop)
        self.client.return_value.getresponse.side_effect = self.fixture
        self.db = sqlite3.connect(':memory:')
        self.addCleanup(self.db.close)
        schema = re.search(r'"(CREATE TABLE IF NOT EXISTS tickets\(.*?)"', (HERE/'worker.mjs').read_text())
        self.db.execute(schema[1])
        now = int(time.time())
        self.db.executemany('INSERT INTO tickets VALUES(?,?,?,?,?,?,?)', [
            (FIRST, 'do-not-return-first-digest', 'ru', 'Вопрос', None, now-60, now+5400),
            (SECOND, 'do-not-return-second-digest', 'uz', 'Savol', None, now-60, now+5400),
            (OLD, 'expired', 'en', 'Old', None, now-6000, now-1200)])
        self.db.commit()
        self.calls = []

    def fixture(self):
        req = self.client.return_value.request.call_args
        method, path = req.args
        self.assertEqual(method, 'POST')
        self.assertEqual(path, '/client/v4/accounts/' + 'b'*32 + '/workers/durable_objects/namespaces/' + 'c'*32 + '/query/v2')
        self.assertEqual(req.kwargs['headers']['Authorization'], 'Bearer ' + TOKEN)
        data = json.loads(req.kwargs['body'])
        self.assertEqual(set(data), {'durable_object_name','jurisdiction','queries'})
        self.assertEqual((data['durable_object_name'], data['jurisdiction']), ('messenger-v1', 'none'))
        self.assertEqual(len(data['queries']), 1)
        item = data['queries'][0]
        self.assertEqual(set(item), {'sql','params'})
        self.assertIn('expires > unixepoch()', item['sql'])
        self.assertNotIn('digest', item['sql'])
        self.assertNotIn(TOKEN, str(data))
        self.calls.append(item)
        cursor = self.db.execute(item['sql'], item['params'])
        obj = wire([column[0] for column in cursor.description], cursor.fetchall())
        self.db.commit()
        return Response(json.dumps(obj).encode())

    def call(self, args, message=b'', expected=0):
        stdout, stderr = io.StringIO(), io.StringIO()
        with redirect_stdout(stdout), redirect_stderr(stderr):
            try:
                code = desk.main(args, io.BytesIO(message))
            except SystemExit as exc:
                code = exc.code
        self.assertEqual(code, expected, stderr.getvalue())
        self.assertNotIn(TOKEN, stdout.getvalue() + stderr.getvalue())
        self.assertNotIn('do-not-return', stdout.getvalue())
        if expected:
            self.assertEqual(stdout.getvalue(), '')
            return stderr.getvalue()
        self.assertEqual(stderr.getvalue(), '')
        return stdout.getvalue()

    def test_active_inbox_cursor_and_api_contract(self):
        page = json.loads(self.call(['list', '--limit', '1']))
        self.assertEqual(self.client.call_args.args, ('api.cloudflare.com',))
        self.assertTrue(self.client.call_args.kwargs['context'].check_hostname)
        self.assertEqual([r['id'] for r in page['tickets']], [FIRST])
        self.assertNotIn('question', page['tickets'][0])
        self.assertNotIn('reply', page['tickets'][0])
        after = json.loads(self.call(['list', '--after', page['next']]))
        self.assertEqual([r['id'] for r in after['tickets']], [SECOND])
        self.assertIsNone(after['next'])
        self.assertEqual(self.calls[-1]['params'][1], FIRST)
        self.assertEqual(json.loads(self.call(['show', FIRST]))['question'], 'Вопрос')
        self.call(['show', OLD], expected=1)

    def test_stdin_parameters_atomic_write_and_expiry(self):
        text = "Здравствуйте!\n' ?\nSQL --"
        result = self.call(['reply', FIRST, '--confirm'], (text+'\n').encode())
        self.assertEqual(json.loads(result), {'id':FIRST, 'saved':True})
        self.assertEqual(len(self.calls), 1)
        self.assertEqual(self.calls[0]['params'], [text, FIRST])
        self.assertNotIn(text, self.calls[0]['sql'])
        self.assertNotIn(FIRST, self.calls[0]['sql'])
        self.call(['reply', FIRST, '--confirm'], b'changed', 1)
        self.call(['reply', OLD, '--confirm'], b'cannot deliver', 1)
        self.call(['reply', 'd'*24, '--confirm'], b'unknown', 1)
        self.assertEqual(self.db.execute('SELECT reply FROM tickets WHERE id=?', (OLD,)).fetchone(), (None,))
        self.assertEqual(json.loads(self.call(['show', FIRST]))['reply'], text)
        self.assertEqual([r['id'] for r in json.loads(self.call(['list']))['tickets']], [SECOND])
        self.call(['reply', SECOND, '--confirm'], ('й'*2000).encode())
        self.assertEqual(json.loads(self.call(['list']))['tickets'], [])

    def test_invalid_input_and_unconfirmed_writes_never_contact_api(self):
        for text in [b'', b'\xff', b'   ', b'\x1b[2J', b'a\rb', b'\x00', b'a\tb', b'\x7f',
                     'a\u202eb'.encode(), ('🙂'*2001).encode(), TOKEN.encode()]:
            self.call(['reply', FIRST, '--confirm'], text, 1)
        self.call(['reply', FIRST], b'hello', 2)
        self.call(['reply', FIRST, '--con'], b'hello', 2)
        for args in [['list','--limit','0'], ['list','--limit','101'], ['list','--after','1.abc'],
                     ['show',FIRST.upper()], ['show',"x' OR 1"], ['reply',SECOND+'0','--confirm']]:
            self.call(args, b'hello', 1)
        for field in ENV:
            with patch.dict(os.environ, {field:'denied/path\nheader'}):
                self.call(['list'], expected=1)
        self.client.assert_not_called()

    def test_malformed_and_partial_success_are_not_confirmations(self):
        good = wire(['id'], [[FIRST]])
        data = [dict(good, errors=[{'message': TOKEN}]), dict(good, success=1),
                dict(good, result=dict(good['result'], error=TOKEN)),
                wire(['id'], [[SECOND]]), wire(['id'], [[FIRST],[FIRST]]),
                wire(['id','digest'], [[FIRST, TOKEN]]), wire(['id'], [['wrong-length']]),
                dict(good, result={'results': []}), dict(good, result=None)]
        for body in [json.dumps(obj).encode() for obj in data] + [
            b'{"success":true,"success":true}', b'\xff', b'{}', b'x'*(desk.LIMIT+1)]:
            self.client.return_value.getresponse.side_effect = [Response(body)]
            self.call(['reply', FIRST, '--confirm'], b'answer', 1)
        self.assertEqual(self.client.return_value.close.call_count, len(data)+4)

    def test_no_automatic_retry_redirects_or_upstream_text(self):
        for value in [Response(TOKEN.encode(), 302, Location='https://other.invalid'),
                      Response(TOKEN.encode(), 429), Response(TOKEN.encode(), 401),
                      Response(TOKEN.encode(), 500), Response(b'{}', **{'Content-Type':'text/html'}),
                      Response(b'{}', **{'Content-Length':'20'}), TimeoutError(TOKEN)]:
            self.client.return_value.getresponse.side_effect = [value]
            before = self.client.return_value.request.call_count
            self.call(['reply', FIRST, '--confirm'], b'answer', 1)
            self.assertEqual(self.client.return_value.request.call_count, before+1)

    def test_question_cannot_control_operator_terminal(self):
        text = 'Вопрос\n\x1b[2J\x9b\u202e\u2066\u2029'
        self.db.execute('UPDATE tickets SET question=? WHERE id=?', (text, FIRST))
        printed = self.call(['show', FIRST])
        self.assertEqual(json.loads(printed)['question'], text)
        self.assertTrue(all(c == '\n' or not desk.unsafe(c) for c in printed))
