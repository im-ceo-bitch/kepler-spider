import { texts } from "./copy.mjs";

export function page(lang,section) {
  const t=texts[lang], form=section==="support";
  const title=form?t.title:section==="privacy"?t.privacyTitle:t.termsTitle;
  const language=Object.keys(texts).map(code=>'<a lang="'+code+'" hreflang="'+code+'" href="/'+code+'/'+section+'"'+(code===lang?' aria-current="true"':'')+'>'+code.toUpperCase()+'</a>').join("");
  const links=["support","privacy","terms"].map(key=>'<a href="/'+lang+'/'+key+'"'+(section===key?' aria-current="page"':'')+'>'+t[key]+'</a>').join("");
  const doc=form?"":(section==="privacy"?t.policy:t.rules).map(([heading,body])=>'<section><h2>'+heading+'</h2><p>'+body+'</p></section>').join("");
  const messages=Object.fromEntries(["copied","copy","save","pending","sent","answer","expires","remove","confirm","removed","invalid","missing","private","limit","failed","required","manual"].map(k=>[k,t[k]]));
  return `<!doctype html>
<html lang="${lang}"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1,viewport-fit=cover">
<title>${t[section]} · Spyder Messenger</title><meta name="color-scheme" content="light dark">
<link rel="stylesheet" href="/style.css">${form?'<script defer src="/client.js"></script>':""}</head>
<body><header><a class="brand" href="/${lang}/support"><i aria-hidden="true"></i>Spyder Messenger</a>
<nav aria-label="${t.language}">${language}</nav></header>
<main class="${form?"support":"document"}"><div class="eyebrow">${t.pilot}${form?"":" · "+t.date}</div><h1>${title}</h1>
${form?`<p class="intro">${t.intro}</p><noscript>${t.js}</noscript>
<div id="compose" hidden><div class="switch">
<button type="button" id="write" aria-pressed="true">${t.write}</button><button type="button" id="check" aria-pressed="false">${t.check}</button></div>
<form id="question" autocomplete="off">
<label for="text">${t.message}</label>
<textarea id="text" maxlength="1200" required rows="4" aria-describedby="hint"></textarea><div class="help"><span id="hint">${t.hint}</span><span id="length">0/1200</span></div>
<button class="primary">${t.send}</button><p class="small">${t.consent} <a href="/${lang}/privacy">${t.privacyTitle}</a></p>
</form>
<form id="read" autocomplete="off" hidden><label for="code">${t.number}</label>
<input id="code" autocomplete="off" autocapitalize="none" spellcheck="false" maxlength="36" required>
<button class="primary">${t.open}</button></form></div>
<section id="result" hidden><h2 id="heading" tabindex="-1"></h2>
<div id="secret" hidden><code id="out" dir="ltr"></code><button id="copy">${t.copy}</button><p class="small">${t.save}</p></div>
<div id="response" hidden><p class="question" dir="auto" id="original"></p><p dir="auto" id="reply"></p></div>
<p id="expires" class="small"></p><button id="done" class="primary">${t.back}</button><button id="remove" hidden>${t.remove}</button></section>
<p id="alert" role="alert" data-text="${encodeURIComponent(JSON.stringify(messages))}"></p>
<p class="note">${t.managed}</p>`:doc}
</main><footer><nav>${links}</nav><p>${t.operator} · ${t.owner}</p></footer></body></html>`;
}

export const style=`
:root{color-scheme:light dark;--paper:#fff;--ink:#171718;--muted:#5f6167;--edge:#e4e4e7;--soft:#f4f4f6;--red:#b52329;--focus:#1965c9}
@media(prefers-color-scheme:dark){:root{--paper:#131314;--ink:#f8f8f9;--muted:#b3b3b9;--edge:#373739;--soft:#242426;--red:#ff8c8e;--focus:#72b2ff}}
*{box-sizing:border-box}body{margin:0;background:var(--paper);color:var(--ink);font:16px/1.48 -apple-system,BlinkMacSystemFont,"Segoe UI",Arial,sans-serif;-webkit-font-smoothing:antialiased}
[hidden]{display:none!important}a{color:inherit;text-underline-offset:3px}header,footer{width:min(calc(100% - 40px),960px);margin:auto;display:flex;align-items:center;justify-content:space-between;gap:8px;flex-wrap:wrap}
nav,.brand{display:flex;align-items:center}header{min-height:80px;border-bottom:1px solid var(--edge)}
.brand{font-size:17px;letter-spacing:-.6px;font-weight:680;text-decoration:none;gap:10px;min-height:44px}
i{display:block;width:20px;height:18px;background:var(--ink);border-radius:10px 10px 10px 3px;position:relative}
i:after{content:"";position:absolute;background:var(--paper);width:8px;height:2px;border-radius:2px;top:8px;left:6px}
nav a{display:flex;justify-content:center;align-items:center;min-height:44px;min-width:44px;text-decoration:none;color:var(--muted);font-size:14px;font-weight:520}
nav a[aria-current]{color:var(--ink);font-weight:710}nav a:hover{text-decoration:underline}
main{width:min(calc(100% - 40px),530px);margin:clamp(38px,7vh,82px) auto 52px}
h1,h2,p{margin:0;overflow-wrap:anywhere}h1{font-size:clamp(34px,5vw,48px);letter-spacing:-.045em;line-height:1.08;font-weight:710;text-wrap:balance}
.eyebrow{color:var(--muted);margin-bottom:10px;font-size:14px}
.intro{font-size:17px;color:var(--muted);margin-top:14px;text-wrap:pretty}
.switch{display:flex;border-radius:15px;padding:4px;background:var(--soft);margin:30px 0 24px}
button,input,textarea{font:inherit;color:inherit}
button{border:0;cursor:pointer;background:none;font-weight:600;border-radius:12px;padding:10px;width:100%;min-height:46px;line-height:1.22;transition:opacity .16s,transform .16s,background .16s}
button:active{transform:scale(.985)}button:disabled{opacity:.55;cursor:progress}
.switch button{color:var(--muted);font-size:15px}.switch button[aria-pressed=true]{background:var(--paper);color:var(--ink);box-shadow:0 1px 4px #0001}
label{display:block;margin:0 0 9px;font-weight:600}
textarea,input{border-radius:16px;font-size:17px;border:1px solid var(--edge);padding:14px 16px;background:var(--paper);width:100%;display:block;resize:vertical}
textarea{min-height:110px}input{font:16px/1.6 ui-monospace,monospace}
:focus-visible{outline:3px solid var(--focus);outline-offset:3px}
.help,.small,.note,footer{font-size:14px;color:var(--muted)}.help{display:flex;justify-content:space-between;gap:16px;margin-top:9px}.small{margin-top:14px}
.primary{margin-top:22px;background:var(--ink);color:var(--paper);border-radius:30px;min-height:52px}.note{border-top:1px solid var(--edge);padding-top:20px;margin-top:26px}
code{word-break:break-all;user-select:all;background:var(--soft);border-radius:12px;padding:16px;display:block;font:17px/1.4 ui-monospace,monospace}
#copy{margin-top:8px}#remove,#alert{color:var(--red);margin-top:14px}#alert:empty{display:none}
#response p{white-space:pre-wrap;overflow-wrap:anywhere;margin-top:14px}.question{border-inline-start:2px solid var(--edge);padding-inline-start:14px;color:var(--muted)}
#heading:focus{outline:none}.document{max-width:100%;width:min(calc(100% - 40px),660px);font-size:18px;line-height:1.65}.document h1{hyphens:auto}
section{margin-top:34px}h2{font-size:23px;line-height:1.25;letter-spacing:-.024em;margin-bottom:10px}
footer{border-top:1px solid var(--edge);padding:16px 0 max(36px,env(safe-area-inset-bottom))}footer nav{gap:18px;flex-wrap:wrap;row-gap:0}
@media(max-width:490px){header{min-height:65px}.brand{font-size:15px;gap:6px}header nav a{font-size:13px}.switch button{font-size:14px;padding:7px 4px}.document{font-size:17px}footer nav{gap:11px}footer nav a{font-size:13px}main{margin-bottom:34px}.document h1{font-size:31px}}
@media(max-width:345px){header i{display:none}header nav a{min-width:40px}.brand{font-size:14px}.document h1{font-size:28px}footer nav{gap:8px}}
@media(prefers-reduced-motion:reduce){button{transition:none}button:active{transform:none}}
`;

// The client is served as a same-origin resource. User content only reaches text nodes.
function client() {
  const el=id=>document.getElementById(id);
  const t=JSON.parse(decodeURIComponent(el("alert").dataset.text));
  const language=document.documentElement.lang;
  const notify=message=>{el("alert").textContent=message||""};
  let key="",pending=null,busy=false,active=null;
  const show=(id,value)=>{el(id).hidden=!value};
  const choose=write=>{
    if(busy)return;
    notify();
    show("question",write);show("read",!write);
    el("write").setAttribute("aria-pressed",write);
    el("check").setAttribute("aria-pressed",!write);
  };
  const reset=()=>{
    key="";pending=null;
    for(const id of ["text","code"]) el(id).value="";
    for(const id of ["out","reply","original","expires","heading"]) el(id).textContent="";
    el("length").textContent="0/1200";
    show("compose",true);show("result",false);
    choose(true);
  };
  const request=async (path,body,success)=>{
    if(busy)return;
    busy=true;notify();
    const controller=new AbortController();
    active=controller;
    const timeout=setTimeout(()=>controller.abort(),18000);
    const controls=document.querySelectorAll("button,textarea,input");
    controls.forEach(x=>x.disabled=true);
    try {
      const r=await fetch("/api/"+path,{method:"POST",body:JSON.stringify(body),headers:{"Content-Type":"application/json"},credentials:"omit",cache:"no-store",signal:controller.signal});
      if(active!==controller)return;
      if(!r.ok) return notify(t[({404:"missing",422:"private",429:"limit",400:path==="new"?"required":"invalid"})[r.status]]||t.failed);
      const data=await r.json();
      if(active!==controller)return;
      if(data.ok===true) success(data);else notify(t.failed);
    }catch{if(active===controller)notify(t.failed)}
    finally{clearTimeout(timeout);if(active===controller){controls.forEach(x=>x.disabled=false);busy=false;active=null}}
  };
  const result=(kind,code,data)=>{
    key=code;pending=null;
    show("compose",false);show("result",true);show("secret",kind==="new");show("response",kind==="read");show("remove",kind==="read");
    el("heading").textContent=kind==="new"?t.sent:kind==="read"?(data.reply?t.answer:t.pending):t.removed;
    el("out").textContent=kind==="new"?key:"";el("copy").textContent=t.copy;
    el("reply").textContent=data.reply||"";el("original").textContent=data.question||"";
    el("expires").textContent=data.expires?t.expires+" "+new Date(data.expires*1000).toLocaleString(language,{dateStyle:"medium",timeStyle:"short"}):"";
    el("code").value="";el("text").value="";
    el("heading").focus();
  };
  el("write").onclick=()=>choose(true);el("check").onclick=()=>choose(false);
  el("text").oninput=()=>{el("length").textContent=el("text").value.length+"/1200"};
  el("question").onsubmit=e=>{
    e.preventDefault();
    const question=el("text").value.trim();
    if(!question)return notify(t.required);
    if(pending?.question!==question){
      const code=btoa(String.fromCharCode(...crypto.getRandomValues(new Uint8Array(24)))).replaceAll("+","-").replaceAll("/","_");
      pending={question,language,code};
    }
    const submission=pending;
    request("new",submission,data=>result("new",submission.code,data));
  };
  el("read").onsubmit=e=>{
    e.preventDefault();
    const code=el("code").value.trim();
    if(!/^[a-zA-Z0-9_-]{32}$/.test(code))return notify(t.invalid);
    request("status",{code},data=>result("read",code,data));
  };
  el("copy").onclick=async()=>{
    try{await navigator.clipboard.writeText(key);el("copy").textContent=t.copied}
    catch{const selection=window.getSelection();selection.selectAllChildren(el("out"));notify(t.manual)}
  };
  el("remove").onclick=()=>{
    if(window.confirm(t.confirm)) request("remove",{code:key},data=>result("deleted","",data));
  };
  el("done").onclick=()=>{reset();el("write").focus()};
  window.addEventListener("pagehide",()=>{
    active?.abort();active=null;busy=false;
    document.querySelectorAll("button,textarea,input").forEach(x=>x.disabled=false);
    reset();
  });
  reset();
}
export const script="("+client.toString()+")()";
