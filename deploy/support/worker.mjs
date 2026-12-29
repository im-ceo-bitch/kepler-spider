import { page, style, script } from "./pages.mjs";

const HOST = "https://messenger.spyder.ac";
const LANG = ["ru","en","uz"];
const PAGES = ["support","privacy","terms"];
const TICKET_LIFETIME = 30 * 86400;
const headers = {
  "Content-Security-Policy": "default-src 'none'; script-src 'self'; style-src 'self'; connect-src 'self'; base-uri 'none'; form-action 'none'; frame-ancestors 'none'",
  "Cache-Control": "no-store",
  "Strict-Transport-Security": "max-age=31536000",
  "Permissions-Policy": "geolocation=(), microphone=(), camera=()",
  "Referrer-Policy": "no-referrer",
  "X-Frame-Options": "DENY",
  "X-Content-Type-Options": "nosniff",
  "Cross-Origin-Resource-Policy": "same-origin"
};
const json = (data,status=200) => Response.json(data,{status,headers});
const error = status => json({ok:false},status);
const hex = bytes => Array.from(new Uint8Array(bytes), x=>x.toString(16).padStart(2,"0")).join("");
const random = size => hex(crypto.getRandomValues(new Uint8Array(size)));
const hash = async text => hex(await crypto.subtle.digest("SHA-256",new TextEncoder().encode(text)));
const seconds = () => Math.floor(Date.now()/1000);

async function intake(req, path, env) {
  if (req.method !== "POST") return error(405);
  if (req.headers.get("Origin") !== HOST || !/^application\/json(?:;\s*charset=utf-8)?$/i.test(req.headers.get("Content-Type") || "")) return error(403);
  if (+(req.headers.get("Content-Length") || 0) > 8192) return error(413);
  if (!req.body) return error(400);
  const reader = req.body.getReader();
  const bytes = new Uint8Array(8192);
  let total=0;
  for (;;) {
    const {value,done} = await reader.read();
    if (done) break;
    if (total+value.length > bytes.length) { await reader.cancel(); return error(413); }
    bytes.set(value,total); total+=value.length;
  }
  let body;
  try { body = JSON.parse(new TextDecoder("utf-8",{fatal:true}).decode(bytes.subarray(0,total))); }
  catch { return error(400); }
  const create = path==="/api/new";
  if (!body || typeof body !== "object" || Object.keys(body).sort().join(",") !== (create?"code,language,question":"code") ||
      typeof body.code !== "string" || !/^[A-Za-z0-9_-]{32}$/.test(body.code)) return error(400);
  const data = {digest:await hash(body.code)};
  if (create) {
    if (!LANG.includes(body.language) || typeof body.question!=="string") return error(400);
    const question=body.question.replace(/\r\n/g,"\n").trim();
    if (!question || question.length>1200 || /[\x00-\x09\x0b-\x1f\x7f\u202a-\u202e\u2066-\u2069]/u.test(question)) return error(400);
    if (/[\w.+-]+@[\w.-]+\.\w+|[a-zA-Z0-9_-]{32,}|(?:\d[ ()+-]*){9,}/u.test(question)) return error(422);
    Object.assign(data,{language:body.language,question,ip:req.headers.get("CF-Connecting-IP")||"unknown"});
  }
  const stub=env.SUPPORT.get(env.SUPPORT.idFromName("messenger-v1"));
  return stub.fetch("https://private"+path,{method:"POST",body:JSON.stringify(data)});
}

// This class has no public route. Only the binding above can call it.
// Single-object SQLite transactions serialize creation, expiry and removal.
export class SupportInbox {
  constructor(ctx) {
    this.storage=ctx.storage;
    this.sql=ctx.storage.sql;
    this.sql.exec("CREATE TABLE IF NOT EXISTS tickets(id TEXT PRIMARY KEY, digest TEXT UNIQUE NOT NULL, language TEXT NOT NULL, question TEXT NOT NULL, reply TEXT, created INTEGER NOT NULL, expires INTEGER NOT NULL)");
    this.sql.exec("CREATE INDEX IF NOT EXISTS tickets_expiry ON tickets(expires)");
    this.sql.exec("CREATE TABLE IF NOT EXISTS throttle(tag TEXT PRIMARY KEY, used INTEGER NOT NULL, expires INTEGER NOT NULL)");
    this.sql.exec("CREATE TABLE IF NOT EXISTS salts(hour INTEGER PRIMARY KEY, value TEXT NOT NULL)");
  }
  cleanup(now) {
    this.sql.exec("DELETE FROM tickets WHERE expires<=?",now);
    this.sql.exec("DELETE FROM throttle WHERE expires<=?",now);
    this.sql.exec("DELETE FROM salts WHERE hour<?",Math.floor(now/3600));
  }
  async alarm() {
    // Re-arm before cleanup, including after a cold start or delayed alarm.
    if (this.sql.exec("SELECT 1 FROM tickets UNION ALL SELECT 1 FROM salts LIMIT 1").toArray().length)
      await this.storage.setAlarm(Date.now()+3600000);
    this.cleanup(seconds());
  }
  async fetch(req) {
    const path=new URL(req.url).pathname;
    const {digest,language,question,ip}=await req.json();
    const create=path==="/api/new";
    let tag,hour;
    if (create) {
      if (await this.storage.getAlarm()===null) await this.storage.setAlarm(Date.now()+3600000);
      hour=Math.floor(seconds()/3600);
      this.sql.exec("INSERT OR IGNORE INTO salts VALUES (?,?)",hour,random(32));
      const salt=this.sql.exec("SELECT value FROM salts WHERE hour=?",hour).toArray()[0].value;
      tag=await hash(salt+"|"+ip);
    }
    return this.storage.transactionSync(()=>{
      const now=seconds();
      if (create) this.cleanup(now);
      const row=this.sql.exec("SELECT language,question,reply,expires FROM tickets WHERE digest=? AND expires>?",digest,now).toArray()[0];
      if (create) {
        if (row) return row.language===language && row.question===question ? json({ok:true,expires:row.expires}):error(409);
        if (hour!==Math.floor(now/3600)) return error(503);
        const rate=this.sql.exec("SELECT used FROM throttle WHERE tag=?",tag).toArray()[0];
        if ((rate?.used||0)>=5 || this.sql.exec("SELECT count(*) AS n FROM tickets").toArray()[0].n>=5000) return error(429);
        this.sql.exec("INSERT INTO throttle VALUES (?,1,?) ON CONFLICT(tag) DO UPDATE SET used=used+1",tag,(hour+1)*3600);
        const expires=now+TICKET_LIFETIME;
        this.sql.exec("INSERT INTO tickets(id,digest,language,question,created,expires) VALUES (?,?,?,?,?,?)",random(12),digest,language,question,now,expires);
        return json({ok:true,expires},201);
      }
      if (path==="/api/remove") {
        this.sql.exec("DELETE FROM tickets WHERE digest=?",digest);
        return json({ok:true});
      }
      return path==="/api/status" && row ? json({ok:true,...row}) : error(404);
    });
  }
}

export default {
  async fetch(req,env) {
    try {
      const {origin,pathname:path,search}=new URL(req.url);
      if(origin!==HOST || search) return error(404);
      if(["/api/new","/api/status","/api/remove"].includes(path)) return await intake(req,path,env);
      if(!["GET","HEAD"].includes(req.method)) return error(405);
      const serve=(body,type,lang={})=>new Response(req.method==="HEAD"?null:body,{headers:{...headers,...lang,"Content-Type":type+"; charset=utf-8"}});
      if(path==="/style.css") return serve(style,"text/css");
      if(path==="/client.js") return serve(script,"text/javascript");
      const parts=path.slice(1).split("/");
      if(parts.length===1 && (!parts[0]||PAGES.includes(parts[0])||LANG.includes(parts[0]))) {
        const langs=(req.headers.get("accept-language")||"").toLowerCase().split(",").map(x=>x.trim().slice(0,2));
        const loc=LANG.includes(parts[0])?parts[0]:langs.find(x=>LANG.includes(x))||"ru";
        const name=PAGES.includes(parts[0])?parts[0]:"support";
        return new Response(null,{status:302,headers:{...headers,Location:HOST+"/"+loc+"/"+name,Vary:"Accept-Language"}});
      }
      if(parts.length!==2 || !LANG.includes(parts[0]) || !PAGES.includes(parts[1])) return error(404);
      return serve(page(...parts),"text/html",{"Content-Language":parts[0]});
    } catch { return error(503); }
  }
};
