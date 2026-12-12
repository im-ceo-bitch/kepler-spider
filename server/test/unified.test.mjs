import test from 'node:test';
import assert from 'node:assert/strict';
import worker, {ChatHub, SpyderMessageRoom, WalletPushHub} from '../src/index.mjs';
const url='https://example.invalid';
const blocked={idFromName(){throw new Error('legacy binding accessed');},get(){throw new Error('legacy binding accessed');}};
const env={CHAT_HUB:blocked,MESSAGE_ROOMS:blocked};
for (const path of ['/chat/health','/v1/register','/v1/users/search?q=a','/v2/messages','/v1/conversations/a/envelopes','/v1/push/register','/unknown','/wallet-push/v1evil/health']) {
  test(`retired: ${path}`, async()=>{
    for (const method of ['GET','POST','DELETE']) {
      const res=await worker.fetch(new Request(url+path,{method,headers:{'x-spyder-devnet-token':'test'}}),env);
      assert.equal(res.status,410);assert.equal(res.headers.get('cache-control'),'no-store');
      assert.equal((await res.json()).error,'legacy_messenger_retired');
    }
  });
}
test('wallet health no longer advertises legacy messenger',async()=>{
  const r=await worker.fetch(new Request(url+'/health'),env);
  assert.deepEqual(await r.json(),{status:'ok',service:'spyder-wallet-push',messenger:'retired'});
});
test('wallet push remains routed, old DO classes preserved',async()=>{
  assert.equal(typeof ChatHub,'function');assert.equal(typeof SpyderMessageRoom,'function');assert.equal(typeof WalletPushHub,'function');
  const r=await worker.fetch(new Request(url+'/wallet-push/v1/health'),{...env,WALLET_PUSH_HUB:{idFromName:id=>{assert.equal(id,'wallet-push-pilot-v1');return id;},get:()=>({fetch:req=>Response.json({path:new URL(req.url).pathname})})}});
  assert.deepEqual(await r.json(),{path:'/wallet-push/v1/health'});
  assert.equal((await worker.fetch(new Request(url+'/wallet-push/v1/health'),env)).status,503);
});

test('retired objects reject internal requests, ignore alarms, close existing sockets',async()=>{
  for (const C of [ChatHub,SpyderMessageRoom]) {
    const obj=new C({storage:new Proxy({}, {get(){throw new Error('unexpected storage access');}})});
    assert.equal((await obj.fetch(new Request(url+'/v2/messages'))).status,410);
    await obj.alarm();let closed=false;
    await obj.webSocketMessage({close(code){closed=true;assert.equal(code,1008);}});assert.ok(closed);
  }
});
