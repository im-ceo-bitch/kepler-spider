import test from 'node:test';
import assert from 'node:assert/strict';
import {setup,id} from './helpers/conversation-harness.mjs';
const path=(key,owner='a',peer='b')=>`/v4/media/blob?id=${key}&owner=${id(owner)}&peer=${id(peer)}`;
const raw=async(hub,url,who,method='GET',data)=>hub.fetch(new Request('https://test'+url,{method,headers:who?{authorization:'Bearer '+id(who)+'.'+who.repeat(64)}:{},body:data}));
const bytes=()=>crypto.getRandomValues(new Uint8Array(60000));
test('opaque attachment round trip is restricted to both authorized participants',async()=>{
 const {hub,db}=await setup(), key=crypto.randomUUID(), data=bytes();
 assert.equal((await raw(hub,path(key),'b','POST',data)).status,403);
 assert.equal((await raw(hub,path(key),'a','POST',data)).status,201);
 assert.equal((await raw(hub,path(key),'a','POST',data)).status,409);
 for(const who of ['a','b']) { const r=await raw(hub,path(key),who);assert.equal(r.status,200);assert.deepEqual(new Uint8Array(await r.arrayBuffer()),data); }
 assert.equal((await raw(hub,path(key),'c')).status,403);
 assert.equal((await raw(hub,path(key),null)).status,401);
 assert.equal((await raw(hub,path(key,'a','c'),'a')).status,403);
 assert.equal([...db.keys()].filter(k=>k.startsWith('media:part:')).length,2);
 assert.equal([...db.values()].some(v=>v?.key===key && ('name' in v || 'key_material' in v)),false);
});
test('reject invalid size, invalid scope, and excess quota',async()=>{
 const {hub}=await setup();const make=()=>path(crypto.randomUUID());
 assert.equal((await raw(hub,make(),'a','POST',new Uint8Array(28))).status,413);
 assert.equal((await raw(hub,make(),'a','POST',new Uint8Array(2*1024*1024+29))).status,413);
 assert.equal((await raw(hub,path('invalid'),'a','POST',bytes())).status,403);
 for(let i=0;i<8;i++)assert.equal((await raw(hub,make(),'a','POST',new Uint8Array(29))).status,201);
 assert.equal((await raw(hub,make(),'a','POST',new Uint8Array(29))).status,429);
});
test('expiry denies download, alarm removes all chunks, and block revokes access',async()=>{
 const {hub,db,call}=await setup(), key=crypto.randomUUID();
 assert.equal((await raw(hub,path(key),'a','POST',bytes())).status,201);
 const mkey=[...db.keys()].find(k=>k.startsWith('media:meta:'));db.get(mkey).expires=Date.now()-1;
 assert.equal((await raw(hub,path(key),'b')).status,404);
 await hub.alarm();assert.equal([...db.keys()].filter(k=>k.startsWith('media:')).length,0);
 assert.equal((await raw(hub,path(key),'a','POST',bytes())).status,201);
 assert.equal((await call('/v2/contacts/block',{peer_id:id('b')})).status,200);
 assert.equal((await raw(hub,path(key),'b')).status,403);
});

test('expired uploads release quota before alarm and cannot be downloaded',async()=>{
 const {hub,db}=await setup(), keys=Array.from({length:8},()=>crypto.randomUUID());
 for(const key of keys)assert.equal((await raw(hub,path(key),'a','POST',new Uint8Array(29))).status,201);
 for(const [k,m] of db)if(k.startsWith('media:meta:'))m.expires=Date.now()-1;
 assert.equal((await raw(hub,path(keys[0]),'b')).status,404);
 assert.equal((await raw(hub,path(crypto.randomUUID()),'a','POST',new Uint8Array(29))).status,201);
 assert.equal([...db.keys()].filter(k=>k.startsWith('media:meta:')).length,1);
 assert.equal([...db.keys()].filter(k=>k.startsWith('media:part:')).length,1);
});
