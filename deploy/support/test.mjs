// Node 24, with no network or Cloudflare account. The Worker handles the
// original Request. Only Durable Object routing and storage are adapted.
import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import { DatabaseSync } from "node:sqlite";
import test from "node:test";
import { runInNewContext } from "node:vm";
import { texts } from "./copy.mjs";
import worker, { SupportInbox } from "./worker.mjs";

const host = "https://messenger.spyder.ac";
const hour = 3600;
const lifetime = 30 * 86400;
const code = (n = 1) => String(n).padStart(32, "x");
const ticket = (n = 1) => ({ code: code(n), language: "ru", question: "Как отключить уведомления?" });
const digest = value => createHash("sha256").update(value).digest("hex");

function fixture(t) {
  const db = new DatabaseSync(":memory:");
  let now = 1_800_000_100;
  let alarm = null;
  const routes = [];
  t.after(() => db.close());
  t.mock.method(Date, "now", () => now * 1000);
  t.mock.method(globalThis, "fetch", () => { throw Error("External requests are forbidden in this test"); });
  const sql = (text, ...values) => db.prepare(text).all(...values);
  const storage = {
    sql: {
      exec(text, ...values) {
        const rows = sql(text, ...values);
        return { toArray: () => rows };
      }
    },
    getAlarm: async () => alarm,
    setAlarm: async value => { alarm = value; },
    transactionSync(callback) {
      db.exec("BEGIN IMMEDIATE");
      try {
        const result = callback();
        db.exec("COMMIT");
        return result;
      } catch (error) {
        db.exec("ROLLBACK");
        throw error;
      }
    }
  };
  const inbox = new SupportInbox({ storage });
  const env = { SUPPORT: {
    idFromName: name => name,
    get(name) {
      assert.equal(name, "messenger-v1");
      return {
        fetch(url, init) {
          assert.equal(new URL(url).origin, "https://private");
          assert.equal(init.method, "POST");
          routes.push(JSON.parse(init.body));
          return inbox.fetch(new Request(url, init));
        }
      };
    }
  }};
  const send = (path, init = {}) => worker.fetch(new Request(new URL(path, host), init), env);
  const post = (action, payload, headers = {}) => send("/api/" + action, {
    method: "POST",
    headers: {
      Origin: host, "Content-Type": "application/json; charset=utf-8",
      "CF-Connecting-IP": "192.0.2.11", ...headers
    },
    body: payload instanceof Uint8Array || typeof payload === "string" ? payload : JSON.stringify(payload)
  });
  const runAlarm = async () => {
    alarm = null;
    await inbox.alarm();
  };
  return { db, storage, send, post, routes, sql, runAlarm, clock: () => now,
    advance: delta => { now += delta; }, alarm: () => alarm };
}

function protectedResponse(response) {
  const h = name => response.headers.get(name);
  assert.equal(h("Cache-Control"), "no-store");
  assert.equal(h("X-Frame-Options"), "DENY");
  assert.equal(h("X-Content-Type-Options"), "nosniff");
  assert.equal(h("Referrer-Policy"), "no-referrer");
  assert.equal(h("Cross-Origin-Resource-Policy"), "same-origin");
  assert.equal(h("Strict-Transport-Security"), "max-age=31536000");
  assert.match(h("Permissions-Policy"), /camera=\(\)/);
  assert.match(h("Content-Security-Policy"), /default-src 'none'/);
  assert.match(h("Content-Security-Policy"), /frame-ancestors 'none'/);
  assert.match(h("Content-Security-Policy"), /connect-src 'self'/);
  assert.doesNotMatch(h("Content-Security-Policy"), /unsafe-inline|unsafe-eval/);
  assert.equal(h("Set-Cookie"), null);
  assert.equal(h("Access-Control-Allow-Origin"), null);
}

async function result(response, expected) {
  assert.equal(response.status, expected);
  protectedResponse(response);
  assert.match(response.headers.get("content-type"), /^application\/json/);
  const body = await response.json();
  if (expected >= 400) assert.deepEqual(body, { ok: false });
  return body;
}

test("public routes serve all localized documents, assets and body-free HEAD requests", async t => {
  const { send, routes } = fixture(t);
  for (const language of ["ru", "uz", "en"]) {
    for (const page of ["support", "terms", "privacy"]) {
      const url = "/" + language + "/" + page;
      const response = await send(url);
      assert.equal(response.status, 200);
      protectedResponse(response);
      assert.equal(response.headers.get("Content-Language"), language);
      assert.equal(response.headers.get("Content-Type"), "text/html; charset=utf-8");
      const html = await response.text();
      const labels = texts[language];
      assert.ok(html.includes('<html lang="' + language + '"'));
      assert.ok(html.includes(labels.owner));
      assert.ok(html.includes('<h1>' + (page === "support" ? labels.title : labels[page + "Title"]) + '</h1>'));
      for (const alternate of ["ru","en","uz"]) {
        assert.ok(html.includes('href="/' + alternate + '/' + page + '"'));
      }
      assert.doesNotMatch(html, /mailto:|<iframe|<img|src="https?:|href="https?:|\bundefined\b/);
      if (page === "support") {
        assert.match(html, /<script defer src="\/client\.js"><\/script>/);
        assert.match(html, /<textarea[^>]+maxlength="1200"/);
        assert.match(html, /<input[^>]+id="code"[^>]+autocomplete="off"/);
        assert.match(html, /role="alert"/);
        assert.ok(html.includes(labels.consent));
      } else {
        assert.doesNotMatch(html, /<script|<form/);
      }
      const head = await send(url, { method: "HEAD" });
      assert.equal(head.status, 200);
      assert.equal(head.headers.get("Content-Language"), language);
      assert.equal(head.body, null);
    }
  }
  for (const [url, type] of [["/style.css", "text/css"], ["/client.js", "text/javascript"]]) {
    const response = await send(url);
    protectedResponse(response);
    assert.equal(response.headers.get("Content-Type"), type + "; charset=utf-8");
    assert.ok((await response.text()).length > 0);
  }
  for (const [url, expected] of [["/", "/uz/support"], ["/en", "/en/support"], ["/privacy", "/uz/privacy"]]) {
    const response = await send(url, { headers: { "Accept-Language": "uz-Latn,ru;q=0.8" } });
    assert.equal(response.status, 302);
    assert.equal(response.headers.get("Vary"), "Accept-Language");
    assert.equal(response.headers.get("Location"), host + expected);
  }
  assert.deepEqual(routes, []);
});

test("untrusted origins, URL parameters, unsupported methods and media types never reach SQLite", async t => {
  const { send, post, routes } = fixture(t);
  for (const path of ["https://wrong.invalid/api/new", "/support?code=private", "/api/status?code=private",
                      "/ru/debug", "/en/terms/other", "/fr/support", "/api/list"]) {
    await result(await send(path), 404);
  }
  await result(await send("/ru/privacy", { method: "POST" }), 405);
  for (const path of ["new", "status", "remove"]) {
    await result(await send("/api/" + path), 405);
    await result(await post(path, ticket(), { Origin: "https://wrong.invalid" }), 403);
    await result(await post(path, ticket(), { Origin: "" }), 403);
    await result(await post(path, ticket(), { "Content-Type": "text/plain" }), 403);
    await result(await post(path, ticket(), { "Content-Type": "application/json; charset=iso-8859-1" }), 403);
  }
  assert.deepEqual(routes, []);
});

test("payload limits, corruption, unrecognized fields and personal details are rejected", async t => {
  const { post, routes } = fixture(t);
  for (const payload of ["{", "null", "[]", "{}", new Uint8Array([0xff]), { code: code() },
                         { ...ticket(), code: "x".repeat(31) }, { ...ticket(), code: "!".repeat(32) },
                         { ...ticket(), language: "es" }, { ...ticket(), email: "extra" },
                         ...[null, 23, " \r\n ", "\u0000x", "x\u202e", "x\u2068", "я".repeat(1201)]
                           .map(question => ({ ...ticket(), question }))]) {
    await result(await post("new", payload), 400);
  }
  for (const question of ["name@user.invalid", "+998 90 000 00 00", code(9)]) {
    await result(await post("new", { ...ticket(), question }), 422);
  }
  await result(await post("new", ticket(), { "Content-Length": "8193" }), 413);
  await result(await post("new", "𐍈".repeat(2050)), 413);
  await result(await post("status", ticket()), 400);
  await result(await post("remove", ticket()), 400);
  assert.deepEqual(routes, []);
});

test("tickets keep only a digest and normalized question, replies require the matching code", async t => {
  const { post, clock, routes, sql, alarm } = fixture(t);
  const item = { ...ticket(), language: "uz", question: "   Salom!\r\nQanday o‘chiraman?  " };
  const expires = clock() + lifetime;
  assert.deepEqual(await result(await post("new", item), 201), { ok: true, expires });
  assert.equal(alarm(), (clock() + hour) * 1000);
  const question = "Salom!\nQanday o‘chiraman?";
  assert.equal(routes[0].digest, digest(item.code));
  assert.equal(routes[0].code, undefined);
  const saved = sql("SELECT * FROM tickets")[0];
  assert.equal(saved.digest, digest(item.code));
  assert.equal(saved.question, question);
  assert.equal(saved.created, clock());
  assert.equal(saved.expires, expires);
  assert.match(saved.id, /^[a-f0-9]{24}$/);
  const persisted = JSON.stringify([saved, ...sql("SELECT * FROM salts"), ...sql("SELECT * FROM throttle")]);
  assert.equal(persisted.includes(item.code), false);
  assert.equal(persisted.includes("192.0.2.11"), false);
  const lookup = { code: item.code };
  const open = { ok: true, language: "uz", question, reply: null, expires };
  assert.deepEqual(await result(await post("status", lookup), 200), open);
  const reply = "Sozlamalarda yordam bo‘limini oching.";
  sql("UPDATE tickets SET reply=? WHERE id=?", reply, saved.id);
  await result(await post("status", { code: code(88) }), 404);
  await result(await post("remove", { code: code(88) }), 200);
  assert.deepEqual(await result(await post("status", lookup), 200), { ...open, reply });
  for (let i = 0; i < 2; i++) assert.deepEqual(await result(await post("remove", lookup), 200), { ok: true });
  assert.equal(sql("SELECT * FROM tickets").length, 0);
  await result(await post("status", lookup), 404);
});

test("concurrent retries preserve the original expiry and consume a single request quota", async t => {
  const { post, clock, sql, advance } = fixture(t);
  const expires = clock() + lifetime;
  const calls = await Promise.all(Array.from({ length: 8 }, () => post("new", ticket())));
  assert.deepEqual(calls.map(r => r.status).sort(), [200,200,200,200,200,200,200,201]);
  advance(30);
  assert.deepEqual(await result(await post("new", ticket()), 200), { ok: true, expires });
  await result(await post("new", { ...ticket(), question: "Другой вопрос" }), 409);
  await result(await post("new", { ...ticket(), language: "en" }), 409);
  assert.equal(sql("SELECT count(*) AS n FROM tickets")[0].n, 1);
  assert.equal(sql("SELECT used FROM throttle")[0].used, 1);
});

test("hourly abuse limits use independent addresses and rotate the stored tags", async t => {
  const { post, advance, runAlarm, sql } = fixture(t);
  for (let i = 1; i <= 5; i++) await result(await post("new", ticket(i)), 201);
  await result(await post("new", ticket(6)), 429);
  await result(await post("new", ticket(6), { "CF-Connecting-IP": "192.0.2.17" }), 201);
  const tags = sql("SELECT tag FROM throttle").map(r => r.tag);
  assert.equal(tags.length, 2);
  advance(hour);
  await runAlarm();
  assert.equal(sql("SELECT * FROM salts").length, 0);
  assert.equal(sql("SELECT * FROM throttle").length, 0);
  await result(await post("new", ticket(7)), 201);
  assert.equal(tags.includes(sql("SELECT tag FROM throttle")[0].tag), false);
});

test("closed TTL boundary is enforced even before the cleanup alarm fires", async t => {
  const { post, clock, advance, sql, runAlarm } = fixture(t);
  await result(await post("new", ticket()), 201);
  advance(lifetime - 1);
  await result(await post("status", { code: code() }), 200);
  advance(1);
  await result(await post("status", { code: code() }), 404);
  const fresh = await result(await post("new", ticket()), 201);
  assert.equal(fresh.expires, clock() + lifetime);
  await runAlarm();
  assert.equal(sql("SELECT * FROM tickets").length, 1);
  advance(lifetime);
  await runAlarm();
  assert.equal(sql("SELECT * FROM tickets").length, 0);
});

test("failed inserts roll back throttling and return a generic response", async t => {
  const { post, db, sql } = fixture(t);
  db.exec("CREATE TRIGGER prevent BEFORE INSERT ON tickets BEGIN SELECT RAISE(ABORT, 'internal details'); END");
  await result(await post("new", ticket()), 503);
  assert.equal(sql("SELECT * FROM throttle").length, 0);
  assert.equal(sql("SELECT * FROM tickets").length, 0);
  db.exec("DROP TRIGGER prevent");
  await result(await post("new", ticket()), 201);
});

test("the global inbox limit counts active tickets and releases capacity on removal", async t => {
  const { post, sql, clock } = fixture(t);
  sql("WITH RECURSIVE n(i) AS (VALUES(1) UNION ALL SELECT i+1 FROM n WHERE i<4999) " +
      "INSERT INTO tickets (id,digest,language,question,created,expires) " +
      "SELECT printf('%024x',i),printf('%064x',i),'en','Stored question',?,? FROM n",
      clock(), clock() + lifetime);
  await result(await post("new", ticket()), 201);
  await result(await post("new", ticket(2)), 429);
  await result(await post("status", { code: code() }), 200);
  await result(await post("remove", { code: code() }), 200);
  await result(await post("new", ticket(2)), 201);
  assert.equal(sql("SELECT count(*) n FROM tickets")[0].n, 5000);
});

test("the served form sends and reads a ticket, confirms deletion and rejects late pagehide responses", async t => {
  // Use the real client script, HTML IDs and Worker. Only browser events and
  // DOM fields are modelled here. CSS, scrolling and focus need browser QA.
  const { send, sql } = fixture(t);
  const html = await (await send("/ru/support")).text();
  const source = await (await send("/client.js")).text();
  const nodes = Object.fromEntries([...html.matchAll(/\bid="([^"]+)"/g)].map(([, id]) => [id, {
    value: "", textContent: "", setAttribute(name, value) { this[name] = String(value); }, focus() {}
  }]));
  nodes.alert.dataset = { text: html.match(/data-text="([^"]+)"/)[1] };
  const listeners = {};
  const calls = [];
  let confirmed = false;
  let delay = null;
  const fetch = (path, options) => {
    const hold = delay;
    const response = send(path, { ...options, headers: { ...options.headers, Origin: host } });
    const pending = hold ? response.then(async value => { await hold.promise; return value; }) : response;
    calls.push({ path, options, pending });
    return pending;
  };
  runInNewContext(source, {
    crypto, btoa, fetch, AbortController, setTimeout, clearTimeout,
    document: { documentElement: { lang: "ru" }, getElementById: id => nodes[id],
      querySelectorAll: () => Object.values(nodes) },
    window: { confirm: () => confirmed, addEventListener: (name, fn) => { listeners[name] = fn; } }
  }, { timeout: 1000 });
  const settle = async () => {
    const { options, pending } = calls.at(-1);
    assert.equal(options.credentials, "omit");
    assert.equal(options.cache, "no-store");
    await pending;
    await new Promise(resolve => setImmediate(resolve));
  };
  const event = { preventDefault() {} };
  nodes.text.value = ticket().question;
  nodes.question.onsubmit(event);
  nodes.question.onsubmit(event);
  assert.equal(calls.length, 1);
  await settle();
  const secret = nodes.out.textContent;
  assert.match(secret, /^[A-Za-z0-9_-]{32}$/);
  const answer = "Зайдите в <Настройки>";
  sql("UPDATE tickets SET reply=? WHERE digest=?", answer, digest(secret));
  nodes.done.onclick();
  nodes.check.onclick();
  nodes.code.value = secret;
  nodes.read.onsubmit(event);
  await settle();
  assert.equal(nodes.reply.textContent, answer);
  assert.equal(nodes.original.textContent, ticket().question);
  assert.equal(nodes.code.value, "");
  nodes.remove.onclick();
  assert.equal(calls.length, 2);
  confirmed = true;
  nodes.remove.onclick();
  await settle();
  assert.equal(sql("SELECT * FROM tickets").length, 0);
  assert.equal(nodes.reply.textContent, "");
  nodes.done.onclick();
  delay = Promise.withResolvers();
  nodes.text.value = "Есть ещё вопрос";
  nodes.question.onsubmit(event);
  listeners.pagehide();
  assert.equal(calls.at(-1).options.signal.aborted, true);
  delay.resolve();
  await settle();
  assert.equal(nodes.out.textContent, "");
  assert.equal(nodes.result.hidden, true);
  assert.equal(nodes.text.disabled, false);
  assert.equal(nodes.text.value, "");
});
