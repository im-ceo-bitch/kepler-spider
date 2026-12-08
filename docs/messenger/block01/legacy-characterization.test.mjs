// Characterization of the supplied legacy ChatHub, not a desired property of the new core.
// Uses the existing in-memory test harness only. No external endpoint, account, or deployment.
import test from 'node:test';
import assert from 'node:assert/strict';
import {setup, id, cipher} from '../../../server/test/helpers/conversation-harness.mjs';

test('legacy history cap and deduplication window: pruned client ID can be accepted again', async () => {
  const {db, send, history, call} = await setup();
  const first = (await send()).body.message;
  const key = [...db.keys()].find(k => k.startsWith('encmsgs:'));
  assert.ok(key);
  // Seed retained log rather than hit the rate limiter. All following operations use actual ChatHub routes.
  db.set(key, [first, ...Array.from({length:299}, (_, i) => ({...first, id:crypto.randomUUID(), client_id:crypto.randomUUID(), seq:i+2}))]);
  db.set('seq:msgs:'+ [id('a'),id('b')].sort().join(':'), 300);
  assert.equal((await send('a','b',first.client_id)).body.status, 'already_sent');
  assert.equal((await send()).status, 201);
  assert.equal((await history()).length, 300);
  assert.equal((await history()).some(x=>x.id===first.id), false);
  assert.equal((await call('/v2/messages?peer='+id('b'))).body.messages.length, 100);
  assert.equal((await send('a','b',first.client_id)).status, 201);
});

test('legacy name can be re-claimed by another account after rename; no permanent owner binding', async () => {
  const {call} = await setup();
  assert.equal((await call('/v1/profile/username',{username:'new_a'},'a')).status,200);
  assert.equal((await call('/v1/profile/username',{username:'user_a'},'b')).status,200);
  const result = await call('/v1/users/search?q=user_a',undefined,'c');
  assert.equal(result.body.users[0].id,id('b'));
});

test('legacy relay accepts syntactically valid envelope; receiver must check signature', async () => {
  const {call, history} = await setup();
  const payload = cipher('b'); // harness creates arbitrary bytes, not a real signature
  assert.equal((await call('/v2/messages',payload)).status,201);
  const records=await history('b','a');
  assert.equal(records[0].signature,payload.signature);
  assert.equal(records[0].text,undefined);
  assert.equal(records[0].delivered_at,undefined);
});
