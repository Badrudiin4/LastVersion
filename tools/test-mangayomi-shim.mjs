// Runs the app's exact prelude + Mangayomi shim (extracted from the Swift sources) in a Node sandbox.
// DOM natives are backed by cheerio and `fetch` by fixtures, standing in for SwiftSoup and the Swift HTTP layer.
//   node tools/test-mangayomi-shim.mjs [dir-with-mangayomi-js-sources]
import fs from "node:fs";
import path from "node:path";
import vm from "node:vm";
import assert from "node:assert/strict";
import { createRequire } from "node:module";
const require = createRequire(import.meta.url);
const cheerio = require(process.env.CHEERIO_PATH || "cheerio");

const rt = path.resolve(path.dirname(new URL(import.meta.url).pathname), "../ReaderKit/Sources/ReaderRuntime");
const grab = (file, re) => fs.readFileSync(path.join(rt, file), "utf8").match(re)[1];
const PRELUDE = grab("JSSource.swift", /static let prelude = #"""\n([\s\S]*?)\n\s*"""#/);
const BEFORE = grab("MangayomiShim.swift", /static let before = #"""\n([\s\S]*?)\n\s*"""#/);
const AFTER = grab("MangayomiShim.swift", /private static let afterBody = #"""\n([\s\S]*?)\n\s*"""#/);

function makeSandbox(script, sourceId, fetchFixture) {
  const nodes = new Map(); let next = 1;
  const put = (v) => { nodes.set(next, v); return next++; };
  const ctx = vm.createContext({});
  const pendingCalls = new Map();
  const natives = {
    __h_parse: (html) => { const $ = cheerio.load(String(html)); return put({ $, el: $.root() }); },
    __h_select: (id, css) => { const { $, el } = nodes.get(id); try { return el.find(css).toArray().map((e) => put({ $, el: $(e) })); } catch { return []; } },
    __h_text: (id) => nodes.get(id).el.text().replace(/\s+/g, " ").trim(),
    __h_html: (id) => nodes.get(id).el.html() ?? "",
    __h_outer: (id) => nodes.get(id).$.html(nodes.get(id).el) ?? "",
    __h_attr: (id, n) => { const v = nodes.get(id).el.attr(n); return v === undefined ? null : v; },
    __h_parent: (id) => { const { $, el } = nodes.get(id); const p = el.parent(); return p.length ? put({ $, el: p }) : 0; },
    __h_children: (id) => { const { $, el } = nodes.get(id); return el.children().toArray().map((e) => put({ $, el: $(e) })); },
    __log: () => {},
    __fetch: (token, reqJSON) => {
      const req = JSON.parse(reqJSON);
      setTimeout(async () => {
        try { const r = await fetchFixture(req); vm.runInContext(`__fetchSettled(${token}, true, ${JSON.stringify(JSON.stringify(r))})`, ctx); }
        catch (e) { vm.runInContext(`__fetchSettled(${token}, false, ${JSON.stringify(String(e.message))})`, ctx); }
      }, 0);
    },
    __done: (id, ok, payload) => { const p = pendingCalls.get(id); pendingCalls.delete(id); ok ? p.resolve(JSON.parse(payload)) : p.reject(new Error(payload)); },
  };
  Object.assign(ctx, natives);
  vm.runInContext(PRELUDE, ctx); vm.runInContext(BEFORE, ctx);
  vm.runInContext(script, ctx);
  vm.runInContext(`var __mangayomiId = "${String(sourceId).replace(/\D/g, "")}";\n` + AFTER, ctx);
  let callId = 1;
  return {
    ctx,
    call: (name, ...args) => new Promise((resolve, reject) => {
      const id = callId++; pendingCalls.set(id, { resolve, reject });
      ctx.__args = JSON.stringify(args);
      vm.runInContext(`__invokeAsync(${id}, ${JSON.stringify(name)}, __args)`, ctx);
    }),
    callSync: (name, ...args) => { ctx.__args = JSON.stringify(args); return JSON.parse(vm.runInContext(`__invoke(${JSON.stringify(name)}, __args)`, ctx)); },
  };
}

let failures = 0;
const test = async (name, fn) => { try { await fn(); console.log("ok   -", name); } catch (e) { failures++; console.log("FAIL -", name, "\n      ", e.stack?.split("\n").slice(0, 3).join(" | ")); } };

// ---------- synthetic source exercising Client, Document, async chains, preferences ----------
const demo = `
const mangayomiSources = [{ id: 123, name: "Demo", baseUrl: "https://demo.test", lang: "en" }];
class DefaultExtension extends MProvider {
  constructor() { super(); this.client = new Client(); }
  getHeaders(url) { return { Referer: this.source.baseUrl + "/", "user-agent": this.getPreference("ua") }; }
  getPreference(key) { return new SharedPreferences().get(key); }
  async getPopular(page) {
    const res = await this.client.get(this.source.baseUrl + "/popular?p=" + page, this.getHeaders());
    const doc = new Document(res.body);
    const list = doc.select("div.item").map((e) => ({ name: e.selectFirst("h3").text, imageUrl: e.selectFirst("img").getSrc, link: e.selectFirst("a").getHref }));
    return { list, hasNextPage: doc.selectFirst("a.next") != null };
  }
  async getLatestUpdates(page) { return this.getPopular(page); }
  async search(query, page, filters) {
    const res = await this.client.post(this.source.baseUrl + "/s", { "Content-Type": "application/json" }, { q: query, page });
    return { list: JSON.parse(res.body).hits.map((h) => ({ name: h.t, imageUrl: h.c, link: h.u })), hasNextPage: false };
  }
  async getDetail(url) {
    const res = await this.client.get(this.source.baseUrl + url, {});
    const doc = new Document(res.body);
    const list = await this.client.get(this.source.baseUrl + url + "/chapters", {});
    const chapters = new Document(list.body).select("li a").map((a) => ({ name: a.text, url: a.getHref, dateUpload: "1700000000000", scanlator: a.attr("data-group") }));
    return { description: doc.selectFirst(".desc").text, imageUrl: doc.selectFirst("img").getSrc, author: "Au", genre: doc.select(".g").map((g) => g.text), status: 1, chapters };
  }
  async getPageList(url) {
    const res = await this.client.get(this.source.baseUrl + url, {});
    return new Document(res.body).select("img.p").map((i) => ({ url: i.attr("data-src"), headers: { Referer: this.source.baseUrl } }));
  }
  getFilterList() { return [{ type_name: "SelectFilter", name: "Sort", state: 0, values: [{ type_name: "SelectOption", name: "A", value: "a" }] }]; }
  getSourcePreferences() { return [{ key: "ua", listPreference: { title: "UA", summary: "", valueIndex: 1, entries: ["x", "y"], entryValues: ["ua-x", "ua-y"] } }]; }
}`;
const site = {
  "https://demo.test/popular?p=1": `<div class="item"><a href="/m/1"><img src="/c/1.jpg"><h3> One </h3></a></div><div class="item"><a href="/m/2"><img data-src="/c/2.jpg"><h3>Two</h3></a></div><a class="next">n</a>`,
  "https://demo.test/m/1": `<p class="desc">Desc here</p><img src="/big.jpg"><span class="g">Action</span><span class="g">Drama</span>`,
  "https://demo.test/m/1/chapters": `<ul><li><a href="/c/2" data-group="G1">Ch 2</a></li><li><a href="/c/1">Ch 1</a></li></ul>`,
  "https://demo.test/c/1": `<img class="p" data-src="/p/1.jpg"><img class="p" data-src="/p/2.jpg">`,
};
let lastPost;
const demoFetch = async (req) => {
  if (req.method === "POST") { lastPost = req; return { status: 200, url: req.url, headers: {}, text: JSON.stringify({ hits: [{ t: "Hit", c: "https://demo.test/h.jpg", u: "/m/9" }] }) }; }
  if (!(req.url in site)) return { status: 404, url: req.url, headers: {}, text: "" };
  return { status: 200, url: req.url, headers: {}, text: site[req.url] };
};

await test("synthetic source: popular list parses through Client + Document", async () => {
  const s = makeSandbox(demo, "mangayomi.123", demoFetch);
  const r = await s.call("popular", 1);
  assert.deepEqual(r.items.map((i) => [i.title, i.url, i.cover]), [["One", "/m/1", "/c/1.jpg"], ["Two", "/m/2", "/c/2.jpg"]]);
  assert.equal(r.hasNext, true);
});
await test("synthetic source: search posts JSON when Content-Type says so", async () => {
  const s = makeSandbox(demo, "mangayomi.123", demoFetch);
  const r = await s.call("search", "x men", 1);
  assert.equal(r.items[0].url, "/m/9");
  assert.equal(lastPost.body, JSON.stringify({ q: "x men", page: 1 }));
});
await test("synthetic source: details chains two requests and maps status/dates", async () => {
  const s = makeSandbox(demo, "mangayomi.123", demoFetch);
  const d = await s.call("details", "/m/1");
  assert.equal(d.summary, "Desc here");
  assert.deepEqual(d.genres, ["Action", "Drama"]);
  assert.equal(d.status, "completed");
  assert.deepEqual(d.chapters.map((c) => [c.name, c.url, c.scanlator ?? null]), [["Ch 2", "/c/2", "G1"], ["Ch 1", "/c/1", null]]);
  assert.equal(d.chapters[0].dateUpload, 1700000000000);
});
await test("synthetic source: pages carry per-page headers; image headers use preference defaults", async () => {
  const s = makeSandbox(demo, "mangayomi.123", demoFetch);
  const pages = await s.call("pages", "/c/1");
  assert.deepEqual(pages.map((p) => p.url), ["/p/1.jpg", "/p/2.jpg"]);
  assert.equal(pages[0].headers.Referer, "https://demo.test");
  const h = s.callSync("imageHeaders");
  assert.equal(h.Referer, "https://demo.test/");
  assert.equal(h["user-agent"], "ua-y", "list preference default (valueIndex 1)");
});
await test("errors from the script and from fetch surface as rejections", async () => {
  const s = makeSandbox(demo, "mangayomi.123", demoFetch);
  await assert.rejects(s.call("details", "/nope"), /Cannot read|null|undefined/);
  const s2 = makeSandbox(demo, "mangayomi.123", async () => { throw new Error("blocked: evil.test"); });
  await assert.rejects(s2.call("popular", 1), /blocked: evil.test/);
});
await test("globals the sandbox must not expose are gone", async () => {
  const s = makeSandbox(demo, "mangayomi.123", demoFetch);
  for (const n of ["__h_parse", "__h_select", "__fetch", "__done", "__log"]) assert.equal(vm.runInContext(`typeof ${n}`, s.ctx), "undefined", n);
  assert.throws(() => vm.runInContext(`host.fetch = 1; if (host.fetch === 1) throw new Error("mutable")`, s.ctx).valueOf?.call, undefined);
});

// ---------- every real source in a corpus must load, instantiate and describe itself ----------
const corpus = process.argv[2];
if (corpus) {
  const files = [];
  const walk = (d) => { for (const f of fs.readdirSync(d, { withFileTypes: true })) { const p = path.join(d, f.name); f.isDirectory() ? walk(p) : p.endsWith(".js") && files.push(p); } };
  walk(corpus);
  console.log(`\nreal sources found: ${files.length}`);
  for (const f of files) {
    await test(`loads + instantiates: ${path.relative(corpus, f)}`, async () => {
      const script = fs.readFileSync(f, "utf8");
      const probe = vm.createContext({}); vm.runInContext(script.split("class DefaultExtension")[0], probe);
      const meta = vm.runInContext("mangayomiSources[0]", probe);
      const s = makeSandbox(script, meta.id, async () => ({ status: 404, url: "", headers: {}, text: "" }));
      assert.ok(vm.runInContext("typeof source.popular", s.ctx) === "function");
      s.callSync("imageHeaders");
      vm.runInContext(`for (const f of ["getFilterList", "getSourcePreferences"]) { try { __ext[f](); } catch (e) { if (!/not implemented/i.test(String(e.message))) throw e; } }`, s.ctx);
    });
  }
}
console.log(failures ? `\n${failures} failure(s)` : "\nall shim checks passed");
process.exit(failures ? 1 : 0);
