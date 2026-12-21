// Runs the app's exact prelude + Paperback host layer + bundled cheerio (extracted from the Swift sources)
// against compiled Paperback 0.8 source bundles, with `fetch` served by fixtures.
//   node tools/test-paperback-shim.mjs <dir containing <SourceId>/source.js bundles>
import fs from "node:fs";
import path from "node:path";
import vm from "node:vm";
import assert from "node:assert/strict";

const rt = path.resolve(path.dirname(new URL(import.meta.url).pathname), "../ReaderKit/Sources/ReaderRuntime");
const grab = (file, re) => fs.readFileSync(path.join(rt, file), "utf8").match(re)[1];
const PRELUDE = grab("JSSource.swift", /static let prelude = #"""\n([\s\S]*?)\n\s*"""#/);
const CHEERIO = grab("PaperbackCheerio.swift", /static let script = ###"""\n([\s\S]*?)\n"""###/);
const BEFORE = grab("PaperbackShim.swift", /static let before = #"""\n([\s\S]*?)\n\s*"""#/);
const AFTER = grab("PaperbackShim.swift", /private static let afterBody = #"""\n([\s\S]*?)\n\s*"""#/);

function sandbox(bundle, id, fetchFixture, log = []) {
  const ctx = vm.createContext({});
  const pending = new Map(); let callId = 1;
  Object.assign(ctx, {
    __log: (m) => log.push(m),
    __fetch: (token, reqJSON) => setTimeout(async () => {
      try { const r = await fetchFixture(JSON.parse(reqJSON)); vm.runInContext(`__fetchSettled(${token}, true, ${JSON.stringify(JSON.stringify(r))})`, ctx); }
      catch (e) { vm.runInContext(`__fetchSettled(${token}, false, ${JSON.stringify(String(e.message))})`, ctx); }
    }, 0),
    __done: (cid, ok, payload) => { const p = pending.get(cid); pending.delete(cid); ok ? p.resolve(JSON.parse(payload)) : p.reject(new Error(payload)); },
  });
  vm.runInContext(PRELUDE, ctx);
  vm.runInContext(CHEERIO, ctx);
  vm.runInContext(BEFORE, ctx);
  vm.runInContext(bundle, ctx);
  vm.runInContext(`var __paperbackId = "${id}";\n` + AFTER, ctx);
  return { ctx, log, call: (name, ...args) => new Promise((resolve, reject) => {
    const cid = callId++; pending.set(cid, { resolve, reject });
    ctx.__args = JSON.stringify(args);
    vm.runInContext(`__invokeAsync(${cid}, ${JSON.stringify(name)}, __args)`, ctx);
  }) };
}

let failures = 0;
const test = async (name, fn) => { try { await fn(); console.log("ok   -", name); } catch (e) { failures++; console.log("FAIL -", name, "\n      ", (e.stack || e.message).split("\n").slice(0, 4).join(" | ")); } };
const json = (o, url = "https://api.test/") => ({ status: 200, url, headers: { "content-type": "application/json" }, text: JSON.stringify(o) });

// MangaDex-shaped API responses, enough for the real MangaDex 0.8 source
const manga = (id, title) => ({ id, type: "manga", attributes: { title: { en: title }, altTitles: [], description: { en: "Desc " + title }, status: "ongoing", year: 2020,
  tags: [{ id: "t1", attributes: { name: { en: "Action" }, group: "genre" } }], contentRating: "safe", availableTranslatedLanguages: ["en"], originalLanguage: "ja", lastChapter: "10", updatedAt: "2024-01-01T00:00:00+00:00" },
  relationships: [{ id: "cov1", type: "cover_art", attributes: { fileName: "c.jpg" } }, { id: "au1", type: "author", attributes: { name: "Writer" } }, { id: "ar1", type: "artist", attributes: { name: "Drawer" } }] });
const mdApi = async (req) => {
  const u = req.url;
  if (/\/list\//.test(u)) return json({ result: "ok", data: { id: "list1", type: "custom_list", attributes: { name: "Seasonal" }, relationships: [{ id: "aaaaaaaa-0000-0000-0000-000000000001", type: "manga" }, { id: "bbbbbbbb-0000-0000-0000-000000000002", type: "manga" }] } });
  if (u.includes("/at-home/server/")) return json({ result: "ok", baseUrl: "https://node.mangadex.network", chapter: { hash: "HASH", data: ["a.png", "b.png"], dataSaver: ["a.jpg", "b.jpg"] } });
  if (/\/manga\/[0-9a-f-]+\/feed/.test(u)) return json({ result: "ok", total: 2, limit: 500, offset: 0, data: [
    { id: "ch-2", type: "chapter", attributes: { chapter: "2", volume: "1", title: "Two", translatedLanguage: "en", publishAt: "2024-02-01T00:00:00+00:00", pages: 12 }, relationships: [{ type: "scanlation_group", id: "g", attributes: { name: "Grp" } }] },
    { id: "ch-1", type: "chapter", attributes: { chapter: "1", volume: "1", title: "One", translatedLanguage: "en", publishAt: "2024-01-01T00:00:00+00:00", pages: 10 }, relationships: [] } ] });
  if (/\/manga\/[0-9a-f-]+(\?|$)/.test(u)) return json({ result: "ok", data: manga("aaaaaaaa-0000-0000-0000-000000000001", "Detail Title") });
  if (u.includes("/statistics")) return json({ result: "ok", statistics: {} });
  if (u.includes("/manga")) return json({ result: "ok", total: 50, limit: 20, offset: 0, data: [manga("aaaaaaaa-0000-0000-0000-000000000001", "First"), manga("bbbbbbbb-0000-0000-0000-000000000002", "Second")] });
  return json({ result: "ok", data: [], total: 0, limit: 0, offset: 0 });
};

const dir = process.argv[2];
if (!dir) { console.log("usage: node tools/test-paperback-shim.mjs <bundles dir>"); process.exit(2); }
const ids = fs.readdirSync(dir).filter((d) => fs.existsSync(path.join(dir, d, "source.js")));
console.log("bundles found:", ids.join(", "));

for (const id of ids) {
  await test(`instantiates: ${id}`, async () => {
    const s = sandbox(fs.readFileSync(path.join(dir, id, "source.js"), "utf8"), id, async () => { throw new Error("no network in this check"); });
    assert.equal(vm.runInContext("typeof source.home", s.ctx), "function");
    assert.equal(typeof vm.runInContext("__ext.getMangaDetails", s.ctx), "function");
  });
}

if (ids.includes("MangaDex")) {
  const bundle = fs.readFileSync(path.join(dir, "MangaDex", "source.js"), "utf8");
  const requested = [];
  const fx = async (req) => { requested.push(req); return mdApi(req); };
  await test("MangaDex bundle: home sections come through the shim", async () => {
    const s = sandbox(bundle, "MangaDex", fx);
    const sections = await s.call("home");
    assert.ok(sections.length >= 1, "at least one section");
    const first = sections[0];
    assert.ok(first.items.length >= 1 && first.items[0].url && first.items[0].title, JSON.stringify(first).slice(0, 200));
    console.log("      sections:", sections.map((x) => `${x.title}(${x.items.length})`).join(" | "));
  });
  await test("MangaDex bundle: search, details + chapters, pages", async () => {
    const s = sandbox(bundle, "MangaDex", fx);
    if (process.env.DEBUG_STACK) {
      for (const expr of [`__ext.getSearchResults({title:"x",parameters:{},includedTags:[],excludedTags:[],includeOperator:"AND",excludeOperator:"OR"}, undefined)`, `__ext.getMangaDetails("aaaaaaaa-0000-0000-0000-000000000001")`, `__ext.getChapters("aaaaaaaa-0000-0000-0000-000000000001")`]) {
        const stack = await vm.runInContext(`(async()=>{try{await ${expr};return "ok"}catch(e){return e.stack}})()`, s.ctx);
        console.log("      DEBUG", expr.slice(6, 30), "→", String(stack).split("\n").slice(0, 4).join(" | "));
      }
    }
    const r = await s.call("search", "anything");
    assert.ok(r.items.length >= 1, "search results");
    const d = await s.call("details", "aaaaaaaa-0000-0000-0000-000000000001");
    assert.equal(d.title, "Detail Title"); assert.ok(d.chapters.length >= 1, "chapters");
    console.log("      chapters:", d.chapters.map((c) => `${c.name} #${c.number}`).join(", "), "| author:", d.author, "| genres:", d.genres.join(","));
    const pages = await s.call("pages", d.chapters[0].url);
    assert.ok(pages.length >= 1 && pages[0].url.startsWith("https://"), JSON.stringify(pages));
    console.log("      page:", pages[0].url);
    const h = await s.call("imageHeaders");
    console.log("      image headers:", JSON.stringify(h));
  });
  await test("MangaDex bundle: every request is https and goes through host.fetch", async () => {
    assert.ok(requested.length > 0);
    for (const r of requested) assert.ok(r.url.startsWith("https://"), r.url);
  });
}
console.log(failures ? `\n${failures} failure(s)` : "\nall paperback shim checks passed");
process.exit(failures ? 1 : 0);
