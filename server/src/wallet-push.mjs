import {apnsConfigured,sendAPNs} from './apns.mjs';
import {normalizeWatch,watchKey,spdReady,snapshot,advance} from './wallet-monitor.mjs';
const json=(body,status=200)=>Response.json(body,{status,headers:{'cache-control':'no-store'}});
const error=(code,status=400)=>json({error:code},status);
const lease=30*86400000, interval=120000, maxDevices=25, maxWatches=12;
const validToken=t=>typeof t==='string'&&/^(?:[0-9a-f]{2}){16,128}$/i.test(t);
const validSecret=t=>typeof t==='string'&&/^[0-9a-f]{64}$/.test(t);
const validID=t=>typeof t==='string'&&/^[0-9a-f-]{36}$/.test(t);
const digest=async s=>Array.from(new Uint8Array(await crypto.subtle.digest('SHA-256',new TextEncoder().encode(s))),b=>b.toString(16).padStart(2,'0')).join('');
const safeEqual=(a,b)=>{if(typeof a!=='string'||typeof b!=='string'||a.length!==b.length)return false;let x=0;for(let i=0;i<a.length;i++)x|=a.charCodeAt(i)^b.charCodeAt(i);return x===0;};
// One bounded pilot scheduler; serialization prevents unsubscribe/update racing an in-flight poll.
// Never expose watch addresses, tokens, auth hashes or event details to unauthenticated callers.
export class WalletPushHub {
  constructor(ctx,env){this.ctx=ctx;this.env=env;this.tail=Promise.resolve();}
  run(fn){const p=this.tail.then(fn);this.tail=p.catch(()=>{});return p;}
  fetch(req){return this.run(()=>this.route(req));}
  alarm(){return this.run(()=>this.tick());}
  get enabled(){return this.env.WALLET_PUSH_ENABLED==='true'&&apnsConfigured(this.env);}
  async records(){return this.ctx.storage.list({prefix:'device:',limit:maxDevices+1});}
  async schedule(){
    const records=await this.records(); let next=Infinity;const now=Date.now();
    for(const [key,r] of records){if(r.expires<=now){await this.ctx.storage.delete(key);continue;}if(this.enabled&&r.watches.length)next=Math.min(next,r.next||now,r.expires);else next=Math.min(next,r.expires);}
    if(Number.isFinite(next))await this.ctx.storage.setAlarm(Math.max(now+10000,next));else await this.ctx.storage.deleteAlarm();
  }
  async route(req){
    const url=new URL(req.url),path=url.pathname;
    if(req.method==='GET'&&path==='/wallet-push/v1/health')return json({enabled:this.enabled,spd_ready:spdReady(this.env)});
    const auth=(req.headers.get('authorization')||'').match(/^Bearer ([0-9a-f-]{36})\.([0-9a-f]{64})$/);
    if(!auth||!validID(auth[1])||!validSecret(auth[2]))return error('unauthorized',401);
    const key='device:'+auth[1],secretHash=await digest(auth[2]);
    let r=await this.ctx.storage.get(key);const now=Date.now();
    if(r&&r.expires<=now){await this.ctx.storage.delete(key);r=null;}
    if(r&&!safeEqual(r.auth,secretHash))return error('unauthorized',401);
    if(req.method==='GET'&&path==='/wallet-push/v1/status')return json({enabled:this.enabled,spd_ready:spdReady(this.env),registered:!!r,watches:r?.watches.map(w=>({network:w.network,address:w.address,genesis:w.genesis,status:w.status||'baseline_pending'}))||[],last_apns_status:r?.lastAPNs??null,last_poll:r?.lastPoll??null});
    if(req.method==='GET'&&path==='/wallet-push/v1/events')return r?json({events:r.events.slice(-100).reverse()}):error('not_registered',404);
    if(req.method==='POST'&&path==='/wallet-push/v1/test'){
      if(!this.enabled||!r||!r.watches.length)return error('not_registered',409);
      if(now-(r.lastTest||0)<60000)return error('rate_limited',429);
      r.lastTest=now;await this.ctx.storage.put(key,r);
      r.lastAPNs=await sendAPNs(this.env,r.token,'wallet_test',fetch,r.tone);
      await this.ctx.storage.put(key,r);return json({ok:r.lastAPNs===200,status:r.lastAPNs});
    }
    if(req.method==='DELETE'&&path==='/wallet-push/v1/subscription'){if(r)await this.ctx.storage.delete(key);await this.schedule();return json({ok:true});}
    if(req.method!=='PUT'||path!=='/wallet-push/v1/subscription')return error('not_found',404);
    if(!this.enabled)return error('monitor_not_enabled',503);
    
    if(Number(req.headers.get('content-length')||0)>10000)return error('body_size',413);
    const text=await req.text();if(text.length>10000)return error('body_size',413);
    let b;try{b=JSON.parse(text);}catch{return error('invalid_json');}
    if(!b||typeof b!=='object'||!validToken(b.token)||!['pulse','system','mute'].includes(b.tone)||!Array.isArray(b.watches)||b.watches.length<1||b.watches.length>maxWatches)return error('invalid_subscription');
    const watches=b.watches.map(normalizeWatch);
    if(watches.some(w=>!w)||new Set(watches.map(watchKey)).size!==watches.length)return error('invalid_watch');
    if(r&&now-r.updated<3000){
      if(r.token===b.token&&r.tone===b.tone&&JSON.stringify(r.watches.map(watchKey))===JSON.stringify(watches.map(watchKey)))return json({ok:true});
      return error('rate_limited',429);
    }
    // Avoid account linkage through a messaging identity. Only one subscription per APNs token.
    const records=await this.records();
    if([...records].some(([k,v])=>k!==key&&v.expires>now&&v.token===b.token))return error('token_already_registered',409);
    if(!r&&[...records.values()].filter(v=>v.expires>now).length>=maxDevices)return error('pilot_capacity',429);
    const nextWatches=watches.map(w=>r?.watches.find(x=>watchKey(x)===watchKey(w))||{...w,ids:null,seen:[],status:'baseline_pending'});
    const keys=new Set(nextWatches.map(watchKey));
    r={auth:secretHash,token:b.token,tone:b.tone,watches:nextWatches,events:(r?.events||[]).filter(e=>keys.has(e.watch)),updated:now,expires:now+lease,next:Math.min(r?.next||now,now+interval),cursor:r?.cursor||0,lastAPNs:r?.lastAPNs??null,lastPoll:r?.lastPoll??null,lastTest:r?.lastTest??0};
    await this.ctx.storage.put(key,r);await this.schedule();return json({ok:true});
  }
  async tick(fetcher=fetch,deliver=sendAPNs){
    const now=Date.now(),records=await this.records();
    // Persist next alarm before any external I/O; recover after a crash or provider failure.
    await this.ctx.storage.setAlarm(now+interval);
    const due=[...records].filter(([,r])=>r.expires>now&&r.watches.length&&r.next<=now).sort((a,b)=>a[1].next-b[1].next)[0];
    if(this.enabled&&due){
      const [key,r]=due,w=r.watches[r.cursor%r.watches.length];
      r.cursor=(r.cursor+1)%r.watches.length;r.next=now+Math.max(10000,Math.floor(interval/r.watches.length));r.lastPoll=now;
      try{
        const rows=await snapshot(w,this.env,fetcher,w.ids===null?null:new Set(w.ids),w.height??null);
        const result=w.network==='spd'?{ids:rows.map(x=>x.id),events:rows.filter(x=>x.direction).reverse(),gap:false}:advance(w.ids,rows);
        if(w.network==='spd'){if(rows.length>100||new Set(result.ids).size!==result.ids.length)throw Error('spd_history_gap');w.height=rows.tip;}
        if(result.gap){w.status='history_gap';}
        else{
          const seen=new Set(w.seen||[]);const events=result.events.filter(e=>!seen.has(e.id));
          w.ids=result.ids;w.seen=[...new Set([...(w.seen||[]),...result.ids])].slice(-500);w.status='watching';
          for(const e of events){r.events.push({id:crypto.randomUUID(),watch:watchKey(w),network:w.network,hash:e.hash,direction:e.direction,symbol:e.symbol,state:e.state,amount:e.amount,address:w.address,created_at:now,delivery:'pending',attempts:0});}
          r.events=r.events.slice(-100);
        }
      }catch(e){w.status=String(e?.message||'upstream_error').startsWith('spd_not_configured')?'spd_not_configured':String(e?.message||'').includes('history_gap')?'history_gap':'upstream_error';}
      // Persist outbox BEFORE sending, stable event id doubles as APNs collapse id.
      await this.ctx.storage.put(key,r);
      for(const e of r.events.filter(e=>e.delivery==='pending').slice(0,3)){
        if(now-e.created_at>86400000){e.delivery='expired';continue;}
        const status=await deliver(this.env,r.token,'wallet',fetcher,r.tone,e);r.lastAPNs=status;e.attempts++;
        if(status===200)e.delivery='accepted';
        else if(status===410){r.watches=[];e.delivery='invalid_token';break;}
        else if(e.attempts>=5||[400,403,404,413].includes(status))e.delivery='failed';
        await this.ctx.storage.put(key,r);
      }
      await this.ctx.storage.put(key,r);
    }
    await this.schedule();
  }
}
export async function walletPushFetch(request,env){
  if(!env.WALLET_PUSH_HUB)return error('monitor_not_configured',503);
  const hub=env.WALLET_PUSH_HUB.get(env.WALLET_PUSH_HUB.idFromName('wallet-push-pilot-v1'));
  return hub.fetch(request);
}
