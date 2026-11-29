// Read-only pilot indexers. No client-supplied URL or gateway credential is accepted.
const hex = /^[0-9a-f]{64}$/i;
const evm = /^0x[0-9a-f]{40}$/i;
const ethHash = /^0x[0-9a-f]{64}$/i;
const solHash = /^[1-9A-HJ-NP-Za-km-z]{64,90}$/;
const spdAddress = /^spider1[023456789acdefghjklmnpqrstuvwxyz]{38}$/;
export const networks = ['btc','eth','erc20','sol','spd','sepolia'];
export function normalizeWatch(w) {
  if (!w || typeof w.address !== 'string' || !networks.includes(w.network)) return null;
  let a = w.address;
  if (w.network === 'btc' && !/^bc1[ac-hj-np-z02-9]{38,87}$/.test(a)) return null;
  if (['eth','erc20','sepolia'].includes(w.network)) { if (!evm.test(a)) return null; a=a.toLowerCase(); }
  if (w.network === 'sol' && !/^[1-9A-HJ-NP-Za-km-z]{32,44}$/.test(a)) return null;
  if (w.network === 'spd' && (!spdAddress.test(a) || !/^[0-9a-f]{64}$/.test(w.genesis || ''))) return null;
  return {network:w.network,address:a,...(w.network==='spd'?{genesis:w.genesis}:{})};
}
export const watchKey = w => [w.network,w.address,w.genesis||''].join(':');
const contracts = {'0xdac17f958d2ee523a2206206994597c13d831ec7':'USDT','0xa0b86991c6218b36c1d19d4a2e9eb0ce3606eb48':'USDC'};
export function spdReady(env) {
  try { const u=new URL(env.WALLET_SPD_READ_ORIGIN); return u.protocol==='https:' && !u.username && !u.password && u.pathname==='/' && !u.search && !u.hash && /^[0-9a-f]{64}$/.test(env.WALLET_SPD_GENESIS||'') && !!env.WALLET_SPD_READ_TOKEN; } catch { return false; }
}
async function json(fetcher,url,options={}) {
  const r=await fetcher(url,{...options,redirect:'error',signal:AbortSignal.timeout(12000)});
  if(!r.ok) throw Error('upstream_http_'+r.status);
  const raw=await r.text(); if(raw.length>2_000_000)throw Error('upstream_size');
  return JSON.parse(raw);
}
const list = x => { if(!Array.isArray(x))throw Error('upstream_shape');return x; };
const integer = x => Number.isSafeInteger(x)&&x>=0;
const units = x => typeof x==='string' && /^\d{1,80}$/.test(x) ? BigInt(x) : null;
const decimal=(n,precision)=>{let s=n.toString().padStart(precision+1,'0');const frac=s.slice(-precision).replace(/0+$/,'');return s.slice(0,-precision)+(frac?'.'+frac:'');};
const row = (id,hash,direction,symbol,state='confirmed',amount=null)=>({id,hash,direction,symbol,state,amount});
const match = (x,a) => typeof x==='string' && x.toLowerCase()===a;
async function spiderID(tx){
  const encoder=new TextEncoder(),chunks=[];
  const str=v=>{if(typeof v!=='string'||v.length>256)throw Error('spd_string');const b=encoder.encode(v);const n=new Uint8Array(4);new DataView(n.buffer).setUint32(0,b.length);return [n,b];};
  const p=tx.payload;
  chunks.push(encoder.encode('SPIDER/TX/TRANSFER/V1\0'));
  for(const v of [p.chain_id,p.sender,p.recipient,p.asset_id])chunks.push(...str(v));
  for(const v of [p.amount,p.nonce,p.gas_limit,p.max_fee_per_gas,p.expiry_height]){if(!integer(v))throw Error('spd_integer');const b=new Uint8Array(8);new DataView(b.buffer).setBigUint64(0,BigInt(v));chunks.push(b);}
  const concat=xs=>{const out=new Uint8Array(xs.reduce((n,b)=>n+b.length,0));let off=0;for(const b of xs){out.set(b,off);off+=b.length;}return out;};
  const signing=concat(chunks),size=new Uint8Array(4);new DataView(size.buffer).setUint32(0,signing.length);
  const data=concat([encoder.encode('SPIDER/TXID/V1\0'),size,signing,...str(tx.public_key),...str(tx.signature)]);
  return Array.from(new Uint8Array(await crypto.subtle.digest('SHA-256',data)),b=>b.toString(16).padStart(2,'0')).join('');
}
// Snapshot includes neutral entries for cursor continuity, never generates a false payment.
export async function snapshot(w,env,fetcher=fetch,known=null, previousHeight=null) {
  const a=w.address;
  if(w.network==='btc') {
    const txs=list(await json(fetcher,`https://blockstream.info/api/address/${a}/txs/chain`));
    return txs.map(t=>{
      if(!hex.test(t.txid||'') || t.status?.confirmed!==true)throw Error('btc_shape');
      let incoming=0n,outgoing=0n;
      for(const o of list(t.vout))if(o.scriptpubkey_address===a){if(!integer(o.value))throw Error('btc_amount');incoming+=BigInt(o.value);}
      for(const i of list(t.vin))if(i.prevout?.scriptpubkey_address===a){if(!integer(i.prevout.value))throw Error('btc_amount');outgoing+=BigInt(i.prevout.value);}
      return row(t.txid,t.txid,incoming>outgoing?'incoming':outgoing>incoming?'outgoing':null,'BTC','confirmed',decimal(incoming>outgoing?incoming-outgoing:outgoing-incoming,8));
    });
  }
  if(['eth','erc20','sepolia'].includes(w.network)) {
    const host=w.network==='sepolia'?'eth-sepolia.blockscout.com':'eth.blockscout.com';
    const endpoint=`https://${host}/api/v2/addresses/${a}/`+(w.network!=='erc20'?'transactions':'token-transfers?type=ERC-20');
    const rows=list((await json(fetcher,endpoint)).items);
    const result=[];
    for(const t of rows) {
      const hash=w.network!=='erc20'?t.hash:(t.transaction_hash??t.tx_hash);
      if(!ethHash.test(hash||''))throw Error('eth_hash');
      const from=match(t.from?.hash,a),to=match(t.to?.hash,a);
      if(w.network!=='erc20') {
        if(!['ok','error','success'].includes(t.status)||!integer(t.block_number))continue;
        const amount=units(t.value); if(amount===null)throw Error('eth_amount');
        result.push(row(hash.toLowerCase(),hash.toLowerCase(),t.status==='error'?(from?'outgoing':null):amount>0n&&from!==to?(from?'outgoing':'incoming'):null,w.network==='sepolia'?'ETH · Sepolia':'ETH',t.status==='error'?'failed':'confirmed',t.status==='error'?null:decimal(amount,18)));
      } else {
        if(!integer(t.log_index)||(!integer(t.block_number)&&!ethHash.test(t.block_hash||'')))throw Error('erc20_shape');
        const id=hash.toLowerCase()+':'+t.log_index;
        const contract=t.token?.address_hash??t.token?.address;
        const symbol=typeof contract==='string'?contracts[contract.toLowerCase()]:undefined;
        const amount=units(t.total?.value);
        // Indexer token transfers are mined logs; require matching participant and verified contract.
        result.push(row(id,hash.toLowerCase(),symbol&&amount!==null&&amount>0n&&from!==to?(from?'outgoing':'incoming'):null,symbol||'ERC20','confirmed',symbol&&amount!==null?decimal(amount,6):null));
      }
    }
    return result;
  }
  if(w.network==='sol') {
    const rpc=(method,params)=>json(fetcher,'https://api.mainnet-beta.solana.com',{method:'POST',headers:{'content-type':'application/json'},body:JSON.stringify({jsonrpc:'2.0',id:1,method,params})}).then(x=>{if(x.error||x.result==null)throw Error('sol_rpc');return x.result;});
    const rows=list(await rpc('getSignaturesForAddress',[a,{limit:20,commitment:'finalized'}]));
    const result=[]; let details=0;
    for(const t of rows) {
      if(!solHash.test(t.signature||'')||t.confirmationStatus!=='finalized')throw Error('sol_shape');
      if(known===null||known.has(t.signature)){result.push(row(t.signature,t.signature,null,'SOL'));continue;}
      if(++details>8)throw Error('sol_window_exceeded');
      const tx=await rpc('getTransaction',[t.signature,{commitment:'finalized',encoding:'jsonParsed',maxSupportedTransactionVersion:0}]);
      if(!tx.meta||tx.transaction?.signatures?.[0]!==t.signature)throw Error('sol_tx');
      const keys=list(tx.transaction.message.accountKeys);
      const signer=keys.some(k=>k.pubkey===a&&k.signer===true);
      const transfers=list(tx.transaction.message.instructions).filter(i=>i.program==='system'&&i.parsed?.type==='transfer'&&integer(i.parsed.info?.lamports)&&i.parsed.info.lamports>0);
      const incoming=transfers.some(i=>i.parsed.info.destination===a&&i.parsed.info.source!==a);
      const outgoing=transfers.some(i=>i.parsed.info.source===a&&i.parsed.info.destination!==a);
      const net=transfers.reduce((n,i)=>n+(i.parsed.info.destination===a&&i.parsed.info.source!==a?BigInt(i.parsed.info.lamports):i.parsed.info.source===a&&i.parsed.info.destination!==a?-BigInt(i.parsed.info.lamports):0n),0n);
      result.push(row(t.signature,t.signature,tx.meta.err!==null?(signer?'outgoing':null):incoming!==outgoing?(incoming?'incoming':'outgoing'):null,'SOL',tx.meta.err!==null?'failed':'confirmed',tx.meta.err!==null?null:decimal(net<0n?-net:net,9)));
    }
    return result;
  }
  if(w.network==='spd') {
    if(!spdReady(env)||env.WALLET_SPD_GENESIS!==w.genesis)throw Error('spd_not_configured');
    const origin=new URL(env.WALLET_SPD_READ_ORIGIN).origin;
    const opts={headers:{authorization:'Bearer '+env.WALLET_SPD_READ_TOKEN}};
    const s=await json(fetcher,origin+'/v1/status',opts);
    if(s.chain_id!=='spider-devnet-1'||s.genesis_hash!==w.genesis||s.network!=='SPIDER_CERTIFIED_DEVNET_RESEARCH'||s.finality!=='verified_bft_evidence_research'||s.real_spd!==false||s.real_usdt!==false)throw Error('spd_identity');
    if(!integer(s.height))throw Error('spd_height');
    const result=[]; result.tip=s.height;
    // Initial baseline is the certified tip. Subsequent polls scan every new block page,
    // including empty pages; a gap is explicit rather than dropping older transfers.
    if(previousHeight===null)return result;
    if(!integer(previousHeight)||s.height<previousHeight)throw Error('spd_height_rollback');
    if(s.height===previousHeight)return result;
    // Catch up in bounded batches instead of permanently losing a fast-moving chain.
    result.tip=Math.min(s.height,previousHeight+160);
    let before=result.tip,pages=0;
    while(before>previousHeight){
      if(++pages>8)throw Error('spd_history_gap');
      const h=await json(fetcher,origin+'/v1/accounts/'+a+'/transactions/'+before,opts);
      if(h.chain_id!==s.chain_id||h.account!==a||h.finality!==s.finality||!integer(h.tip_height)||h.tip_height<before)throw Error('spd_history');
      for(const t of list(h.transactions)){
        const p=t.transaction?.payload;
        if(!hex.test(t.id||'')||!hex.test(t.block_hash||'')||!integer(t.height)||t.height>before||t.height<Math.max(1,before-19)||t.status!=='included_in_verified_devnet_block'||p?.chain_id!==s.chain_id||(p.sender!==a&&p.recipient!==a))throw Error('spd_entry');
        if(t.height<=previousHeight)continue;
        if(await spiderID(t.transaction)!==t.id)throw Error('spd_txid');
        result.push(row(t.id,t.id,p.asset_id!=='SPD'||p.amount<=0||p.sender===p.recipient?null:p.sender===a?'outgoing':'incoming','SPD','confirmed',decimal(BigInt(p.amount),9)));
      }
      const expected=before>20?before-20:null;
      if(h.next_before_height!==expected)throw Error('spd_cursor');
      if(expected===null)break;
      before=expected;
    }
    return result;
  }
  throw Error('unsupported_network');
}
// Baseline suppresses all existing history; a lost overlap is visible, not silently replayed.
export function advance(previous,rows) {
  if(rows.length>100||new Set(rows.map(r=>r.id)).size!==rows.length)throw Error('snapshot_window');
  const ids=rows.map(r=>r.id), old=new Set(previous||[]);
  if(previous===null)return {ids,events:[],gap:false};
  if(old.size&&(!ids.some(id=>old.has(id))))return {ids:previous,events:[],gap:true};
  return {ids,events:rows.filter(r=>!old.has(r.id)&&r.direction).reverse(),gap:false};
}
