import test from 'node:test';
import assert from 'node:assert/strict';
import {createHash,webcrypto} from 'node:crypto';
import {snapshot,advance,normalizeWatch} from '../src/wallet-monitor.mjs';
import {WalletPushHub} from '../src/wallet-push.mjs';
import {sendAPNs} from '../src/apns.mjs';
if(!globalThis.crypto)globalThis.crypto=webcrypto;
const btc='bc1'+'q'.repeat(39), addr='0x'+'1'.repeat(40), other='0x'+'2'.repeat(40), spd='spider1'+'q'.repeat(38), genesis='f'.repeat(64), sol='A'.repeat(32);
const hash=n=>n.toString(16).padStart(64,'0');
const response=data=>Response.json(data);
const btcTx=(n,dir)=>({txid:hash(n),status:{confirmed:true},vin:dir==='outgoing'?[{prevout:{scriptpubkey_address:btc,value:1000}}]:[],vout:dir==='incoming'?[{scriptpubkey_address:btc,value:1000}]:[]});
const fixture={WALLET_PUSH_ENABLED:'true',APNS_TEAM_ID:'ABCDE12345',APNS_KEY_ID:'12345ABCDE',APNS_BUNDLE_ID:'com.spyder.wallet',APNS_PRIVATE_KEY:'configured'};
const uuid='aaaaaaaa-aaaa-4aaa-aaaa-aaaaaaaaaaaa', secret='a'.repeat(64), device='b'.repeat(64), auth='Bearer '+uuid+'.'+secret;
function hubFixture(env=fixture){
  const db=new Map(); const storage={get:async k=>structuredClone(db.get(k)),put:async(k,v)=>db.set(k,structuredClone(v)),delete:async k=>db.delete(k),list:async({prefix})=>new Map([...db].filter(([k])=>k.startsWith(prefix)).map(([k,v])=>[k,structuredClone(v)])),setAlarm:async()=>{},deleteAlarm:async()=>{}};
  const hub=new WalletPushHub({storage},env);
  const call=async(method,path,body,authorization=auth)=>hub.fetch(new Request('https://worker.test/wallet-push/v1/'+path,{method,headers:{authorization},...(body?{body:JSON.stringify(body)}:{})}));
  const due=()=>{db.get('device:'+uuid).next=0;};
  return {hub,db,call,due};
}
test('rejects arbitrary network and URL, normalizes ETH address, validates genesis',()=>{
  assert.equal(normalizeWatch({network:'http',address:'https://attacker.test'}),null);
  assert.equal(normalizeWatch({network:'spd',address:spd,genesis:'bad'}),null);
  assert.deepEqual(normalizeWatch({network:'eth',address:'0x'+'A'.repeat(40),origin:'https://attacker.test'}),{network:'eth',address:'0x'+'a'.repeat(40)});
});
test('BTC net direction, baseline suppression and lost-window protection',async()=>{
  const w={network:'btc',address:btc};const a=await snapshot(w,{},async()=>response([btcTx(1,'incoming')]));
  const b=await snapshot(w,{},async()=>response([btcTx(2,'outgoing'),btcTx(1,'incoming')]));
  assert.equal(advance(null,a).events.length,0);assert.equal(advance(a.map(x=>x.id),b).events[0].direction,'outgoing');
  assert.equal(advance([hash(3)],b).gap,true);assert.equal(advance(b.map(x=>x.id),b).events.length,0);
});
test('Ethereum rejects unrelated and failed incoming transactions, accepts mined native and allowlisted ERC20 only',async()=>{
  const h='0x'+hash(1), tx={hash:h,status:'ok',block_number:10,from:{hash:other},to:{hash:addr},value:'10'};
  const rows=await snapshot({network:'eth',address:addr},{},async()=>response({items:[tx,{...tx,hash:'0x'+hash(2),status:'error'},{...tx,hash:'0x'+hash(3),to:{hash:other}},{...tx,hash:'0x'+hash(4),status:'error',from:{hash:addr},to:{hash:other}}]}));
  assert.deepEqual(rows.map(r=>r.direction),['incoming',null,null,'outgoing']);assert.equal(rows[3].state,'failed');
  const token={transaction_hash:h,block_hash:'0x'+hash(8),log_index:1,from:tx.from,to:tx.to,total:{value:'1000000'},token:{address:'0xdAC17F958D2ee523a2206206994597C13D831ec7'}};
  const erc=await snapshot({network:'erc20',address:addr},{},async()=>response({items:[token,{...token,log_index:2,token:{address:other}}]}));
  assert.equal(erc[0].symbol,'USDT');assert.equal(erc[0].direction,'incoming');assert.equal(erc[1].direction,null);assert.notEqual(erc[0].id,erc[1].id);
  await snapshot({network:'sepolia',address:addr},{},async url=>{assert.match(url,/^https:\/\/eth-sepolia\.blockscout\.com\//);return response({items:[tx]});});
});
test('SOL baseline does not fetch details; first transaction after empty baseline is correctly detected',async()=>{
  let count=0;const signature='A'.repeat(64);
  const f=async(url,o)=>{count++;const {method}=JSON.parse(o.body);return response({result:method==='getSignaturesForAddress'?[{signature,confirmationStatus:'finalized',err:null}]:{meta:{err:null},transaction:{signatures:[signature],message:{accountKeys:[{pubkey:sol,signer:false}],instructions:[{program:'system',parsed:{type:'transfer',info:{source:'B'.repeat(32),destination:sol,lamports:100}}}]}}}});};
  assert.equal((await snapshot({network:'sol',address:sol},{},f,null))[0].direction,null);assert.equal(count,1);
  assert.equal((await snapshot({network:'sol',address:sol},{},f,new Set()))[0].direction,'incoming');assert.equal(count,3);
});
function txid(tx){const u32=n=>{const b=Buffer.alloc(4);b.writeUInt32BE(n);return b;},u64=n=>{const b=Buffer.alloc(8);b.writeBigUInt64BE(BigInt(n));return b;},str=s=>Buffer.concat([u32(Buffer.byteLength(s)),Buffer.from(s)]),p=tx.payload;const signing=Buffer.concat([Buffer.from('SPIDER/TX/TRANSFER/V1\0'),...['chain_id','sender','recipient','asset_id'].map(k=>str(p[k])),...['amount','nonce','gas_limit','max_fee_per_gas','expiry_height'].map(k=>u64(p[k]))]);return createHash('sha256').update(Buffer.concat([Buffer.from('SPIDER/TXID/V1\0'),u32(signing.length),signing,str(tx.public_key),str(tx.signature)])).digest('hex');}
test('SPD scans paginated certified history from height watermark; validates genesis and canonical transaction id',async()=>{
  const env={WALLET_SPD_READ_ORIGIN:'https://root.example',WALLET_SPD_READ_TOKEN:'read-only-test',WALLET_SPD_GENESIS:genesis};
  const status={height:61,chain_id:'spider-devnet-1',genesis_hash:genesis,network:'SPIDER_CERTIFIED_DEVNET_RESEARCH',finality:'verified_bft_evidence_research',real_spd:false,real_usdt:false};
  const tx={payload:{chain_id:status.chain_id,sender:'spider1'+'p'.repeat(38),recipient:spd,asset_id:'SPD',amount:100,nonce:0,gas_limit:21000,max_fee_per_gas:1,expiry_height:80},public_key:hash(1),signature:hash(2)+hash(3)};
  const entry={id:txid(tx),block_hash:hash(4),height:40,transaction:tx,status:'included_in_verified_devnet_block'};
  let calls=[];const f=async(url,o)=>{assert.equal(o.headers.authorization,'Bearer read-only-test');calls.push(url);if(url.endsWith('/status'))return response(status);let n=Number(url.split('/').at(-1));return response({chain_id:status.chain_id,account:spd,finality:status.finality,tip_height:61,next_before_height:n>20?n-20:null,transactions:n===41?[entry]:[]});};
  const w={network:'spd',address:spd,genesis};const first=await snapshot(w,env,f,null,null);assert.equal(first.tip,61);assert.equal(first.length,0);
  const next=await snapshot(w,env,f,new Set(),30);assert.equal(next.tip,61);assert.equal(next[0].direction,'incoming');assert.equal(calls.length,4);
  await assert.rejects(snapshot({...w,genesis:hash(2)},env,f),/spd_not_configured/);
  entry.id=hash(9);await assert.rejects(snapshot(w,env,f,new Set(),30),/spd_txid/);
});
test('wallet-only subscription, auth isolation, baseline, retry stable id, dedup and unsubscribe',async()=>{
  const {hub,db,call,due}=hubFixture();
  const payload={token:device,tone:'pulse',watches:[{network:'btc',address:btc}]};
  assert.equal((await call('PUT','subscription',payload,'')).status,401);
  assert.equal((await call('PUT','subscription',payload)).status,200);
  assert.equal((await call('PUT','subscription',payload)).status,200);
  assert.equal((await call('GET','events',null,'Bearer '+uuid+'.'+'f'.repeat(64))).status,401);
  const status=await (await call('GET','status')).json();assert.equal(status.registered,true);assert.equal(JSON.stringify(status).includes(device),false);
  let rows=[btcTx(1,'incoming')],sent=[];const f=async()=>response(rows);let code=500;
  const deliver=async(e,t,event,fetcher,tone,item)=>{sent.push(item.id);return code;};
  due();await hub.tick(f,deliver);assert.equal(sent.length,0);
  rows=[btcTx(2,'outgoing'),...rows];due();await hub.tick(f,deliver);assert.equal(sent.length,1);
  code=200;due();await hub.tick(f,deliver);assert.equal(sent[0],sent[1]);
  due();await hub.tick(f,deliver);assert.equal(sent.length,2);
  const events=await (await call('GET','events')).json();assert.equal(events.events.length,1);assert.equal(events.events[0].delivery,'accepted');
  assert.equal((await call('DELETE','subscription')).status,200);assert.equal(db.size,0);
});
test('disabled pilot is fail closed and invalid token/body are rejected',async()=>{
  const off=hubFixture({...fixture,WALLET_PUSH_ENABLED:'false'});assert.equal((await off.call('PUT','subscription',{token:device,tone:'pulse',watches:[{network:'btc',address:btc}]})).status,503);
  const on=hubFixture();assert.equal((await on.call('PUT','subscription',{token:'bad',tone:'pulse',watches:[]})).status,400);
});
test('wallet APNs contains no addresses, balances or transaction hashes; stable collapse ID and correct sound',async()=>{
  const keys=await crypto.subtle.generateKey({name:'ECDSA',namedCurve:'P-256'},true,['sign','verify']);const p=Buffer.from(await crypto.subtle.exportKey('pkcs8',keys.privateKey)).toString('base64');
  const e={...fixture,APNS_PRIVATE_KEY:p};let payload,headers;
  const send=async(url,opts)=>{payload=JSON.parse(opts.body);headers=opts.headers;return {status:200};};
  const item={id:uuid,direction:'outgoing',state:'confirmed',hash:hash(5),watch:btc,amount:99999};
  assert.equal(await sendAPNs(e,device,'wallet',send,'pulse',item),200);
  assert.equal(payload.spyder_wallet_event,uuid);assert.equal(headers['apns-collapse-id'],uuid);assert.equal(payload.aps.sound,'spyder_sent.caf');assert.equal(JSON.stringify(payload).includes(item.hash),false);assert.equal(JSON.stringify(payload).includes(btc),false);assert.equal(JSON.stringify(payload).includes('99999'),false);
  assert.equal(await sendAPNs(e,device,'wallet_test',send,'mute'),200);assert.equal(payload.spyder_event,'wallet_test');assert.equal(payload.aps.sound,undefined);
});
