// Devnet attachment relay. Bytes are encrypted on the device; only the conversation
// participants can fetch them. No filenames, keys, or MIME metadata reach this route.
const MAX = 2 * 1024 * 1024 + 28, CHUNK = 48 * 1024;
const TTL = 7 * 86400000, MAX_OWNER = 8, MAX_TOTAL = 128;
const uuid = s => typeof s === 'string' && /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/.test(s);
const id = s => typeof s === 'string' && /^[a-f0-9]{32}$/.test(s);
const prefix = 'media:meta:';
const meta = (owner, key) => prefix + owner + ':' + key;
const part = (owner, key, n) => 'media:part:' + owner + ':' + key + ':' + n;
const link = (a,b) => 'link:' + [a,b].sort().join(':');
const json = (value,status=200) => new Response(JSON.stringify(value), {status,headers:{'content-type':'application/json','cache-control':'no-store','x-content-type-options':'nosniff'}});
const bad = (error,status=400) => json({error},status);
async function readBounded(req) {
  if(Number(req.headers.get('content-length')||0)>MAX || !req.body)return null;
  const reader=req.body.getReader(), parts=[]; let size=0;
  try {while(true){const {done,value}=await reader.read(); if(done)break; size+=value.byteLength;
    if(size>MAX){await reader.cancel();return null;} parts.push(value);}}
  catch{return null;} finally{reader.releaseLock();}
  if(size<=28)return null;
  const bytes=new Uint8Array(size);let off=0;for(const p of parts){bytes.set(p,off);off+=p.byteLength;}return bytes;
}
async function remove(storage,m){for(let i=0;i<m.parts;i++)await storage.delete(part(m.owner,m.key,i)); await storage.delete(meta(m.owner,m.key));}
export async function cleanupMedia(hub){
  const rows=await hub.ctx.storage.list({prefix});const now=Date.now();
  for(const [,m] of rows)if(m.expires<=now)await hub.transaction(async storage=>{
    const current=await storage.get(meta(m.owner,m.key));if(current?.expires<=Date.now())await remove(storage,current);
  });
  await hub.transaction(async storage=>{
    const live=[...(await storage.list({prefix})).values()];
    if(live.length && typeof storage.setAlarm==='function')await storage.setAlarm(Math.max(Date.now()+1000,Math.min(...live.map(m=>m.expires))));
  });
}
export async function mediaRoute(hub,request,me,url){
  if(url.pathname==='/v4/media/capabilities' && request.method==='GET')return json({version:1,max_bytes:MAX-28,retention_days:7});
  if(url.pathname!=='/v4/media/blob')return null;
  const key=url.searchParams.get('id'), owner=url.searchParams.get('owner'), peer=url.searchParams.get('peer');
  if(!uuid(key)||!id(owner)||!id(peer)||owner===peer||![owner,peer].includes(me.id))return bad('invalid_media_scope',403);
  if(request.method==='POST'){
    if(me.id!==owner || !(await hub.ctx.storage.get(link(owner,peer))))return bad('not_contacts',403);
    if(!(await hub.permit(me.id,'media_upload',12,60000)))return bad('rate_limited',429);
    const bytes=await readBounded(request);if(!bytes)return bad('invalid_media_size',413);
    const expires=Date.now()+TTL;
    return hub.transaction(async storage=>{
      if(!(await storage.get(link(owner,peer))))return bad('not_contacts',403);
      if(await storage.get(meta(owner,key)))return bad('media_exists',409);
      const rows=await storage.list({prefix});
      // Expired blobs must not consume a live quota even if the alarm was delayed.
      const expired=[...rows].filter(([,m])=>m.expires<=Date.now())
        .sort((a,b)=>Number(b[1].owner===owner)-Number(a[1].owner===owner)||a[1].expires-b[1].expires);
      for(const [k,m] of expired.slice(0,8)){await remove(storage,m);rows.delete(k);}
      // Hard caps bound stored bytes and protect the shared Devnet relay.
      if(rows.size>=MAX_TOTAL || [...rows.values()].filter(m=>m.owner===owner).length>=MAX_OWNER)return bad('media_quota',429);
      const parts=Math.ceil(bytes.length/CHUNK);
      for(let i=0;i<parts;i++)await storage.put(part(owner,key,i),bytes.slice(i*CHUNK,(i+1)*CHUNK));
      await storage.put(meta(owner,key),{owner,peer,key,parts,size:bytes.length,expires});
      if(typeof storage.setAlarm==='function'){
        const current=await storage.getAlarm(); if(current==null||current>expires)await storage.setAlarm(expires);
      }
      return json({status:'stored'},201);
    });
  }
  if(request.method==='GET')return hub.transaction(async storage=>{
    if(!(await storage.get(link(owner,peer))))return bad('not_contacts',403);
    const m=await storage.get(meta(owner,key));if(!m||m.peer!==peer||m.expires<=Date.now())return bad('media_unavailable',404);
    const bytes=new Uint8Array(m.size);let off=0;
    for(let i=0;i<m.parts;i++){const p=await storage.get(part(owner,key,i));if(!p||off+p.length>bytes.length)return bad('media_unavailable',404);bytes.set(p,off);off+=p.length;}
    if(off!==bytes.length)return bad('media_unavailable',404);
    return new Response(bytes,{headers:{'content-type':'application/octet-stream','cache-control':'no-store','x-content-type-options':'nosniff'}});
  });
  return bad('method_not_allowed',405);
}
