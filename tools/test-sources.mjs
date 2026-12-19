// Runs each built package's script in a sandbox the way the app's runtime does, against sample API responses.
//   node tools/test-sources.mjs
import fs from "node:fs";
import path from "node:path";
import vm from "node:vm";
import assert from "node:assert/strict";

const root = path.resolve(path.dirname(new URL(import.meta.url).pathname), "..");
const index = JSON.parse(fs.readFileSync(path.join(root, "repo", "index.json"), "utf8"));

function load(entry) {
  const pkg = JSON.parse(fs.readFileSync(path.join(root, "repo", entry.package), "utf8"));
  const context = vm.createContext({});
  vm.runInContext(`var host = Object.freeze({ log(){}, parseHTML(){ throw new Error("no DOM in this harness"); } });`, context);
  vm.runInContext(pkg.script, context);
  // same calling convention as the app's __invoke: JSON in, JSON out
  const call = (name, ...args) => {
    context.__args = JSON.stringify(args);
    const out = vm.runInContext(`(function(){ var a = JSON.parse(__args); var r = source["${name}"].apply(source, a); return r === undefined ? "null" : JSON.stringify(r); })()`, context);
    return JSON.parse(out);
  };
  return { pkg, call };
}

const iaFixtures = {
  search: JSON.stringify({ response: { numFound: 50, start: 0, docs: [
    { identifier: "comic_one", title: "Comic One", creator: "A. Artist" },
    { identifier: "comic_two", title: ["Comic Two", "alt"] } ] } }),
  metadata: JSON.stringify({ metadata: { identifier: "comic_one", title: "Comic One", creator: ["A. Artist"],
    description: "<p>A <b>great</b> story.</p>", subject: ["Golden Age", "Adventure"], imagecount: "3", publicdate: "2020-01-02 03:04:05" } }),
  noscans: JSON.stringify({ metadata: { identifier: "empty_item", title: "No scans" } }),
};

let failures = 0;
const test = (name, fn) => { try { fn(); console.log("ok   -", name); } catch (e) { failures++; console.log("FAIL -", name, "\n      ", e.message); } };


// ---------- shared: every source's requests stay on its declared domains ----------
function domainChecker(manifest) {
  return (u) => { const h = new URL(u).hostname; return manifest.domains.some((d) => d.startsWith("*.") ? (h === d.slice(2) || h.endsWith(d.slice(1))) : h === d); };
}
const res = (text, url = "https://example.test/") => ({ status: 200, url, headers: {}, text: typeof text === "string" ? text : JSON.stringify(text) });

const suites = {
  "org.archive.comics": ({ call, allowed }) => {
    test("requests are absolute https URLs on declared domains", () => {
      for (const r of [call("popularRequest", 1), call("latestRequest", 1), call("searchRequest", "x men & co", 2),
                       call("detailsRequest", "comic_one"), call("pagesRequest", "comic_one")]) {
        assert.equal(new URL(r.url).protocol, "https:");
        assert.ok(allowed(r.url), `${r.url} not covered by manifest domains`);
      }
      assert.ok(call("searchRequest", "a&b=c", 1).url.includes(encodeURIComponent("a&b=c")), "query must be URL-encoded");
    });
    test("popular/search lists parse, with covers and paging", () => {
      const page = call("parsePopular", res(iaFixtures.search));
      assert.equal(page.items.length, 2);
      assert.equal(page.items[0].url, "comic_one");
      assert.equal(page.items[1].title, "Comic Two");
      assert.ok(page.items[0].cover.startsWith("https://archive.org/services/img/"));
      assert.equal(page.hasNext, true);
    });
    test("details and chapter parse", () => {
      const r = res(iaFixtures.metadata);
      const d = call("parseDetails", r);
      assert.equal(d.title, "Comic One");
      assert.equal(d.summary, "A great story.");
      assert.deepEqual(d.genres, ["Golden Age", "Adventure"]);
      const chapters = call("parseChapters", r);
      assert.equal(chapters.length, 1);
      assert.equal(chapters[0].url, "comic_one");
      assert.ok(chapters[0].dateUpload > 0);
    });
    test("pages are IIIF image URLs, one per scan", () => {
      const pages = call("parsePages", res(iaFixtures.metadata));
      assert.equal(pages.length, 3);
      assert.equal(pages[2].url, "https://iiif.archive.org/iiif/comic_one$2/full/1600,/0/default.jpg");
      assert.ok(allowed(pages[0].url));
    });
    test("items without scans report a readable error", () => {
      assert.throws(() => call("parsePages", res(iaFixtures.noscans)), /no page scans/);
    });
  },

  "org.mangadex": ({ call, allowed }) => {
    const list = { result: "ok", limit: 24, offset: 0, total: 100, data: [
      { id: "aaa-111", type: "manga", attributes: { title: { ja: "ja title" }, status: "ongoing" },
        relationships: [{ type: "cover_art", attributes: { fileName: "cover1.png" } }] },
      { id: "bbb-222", type: "manga", attributes: { title: { en: "Second" } }, relationships: [] } ] };
    test("requests: https, declared domains, correct paging and encoding", () => {
      const popular = call("popularRequest", 3);
      assert.ok(popular.url.includes("offset=48"), "page 3 → offset 48");
      assert.ok(popular.url.includes("order%5BfollowedCount%5D=desc"));
      assert.ok(popular.url.includes("availableTranslatedLanguage%5B%5D=en"));
      assert.ok(!popular.url.includes("pornographic"), "no adult-only content ratings");
      assert.match(popular.headers["User-Agent"], /ReaderApp/);
      const search = call("searchRequest", "one piece & co", 1);
      assert.ok(search.url.includes("title=" + encodeURIComponent("one piece & co")));
      for (const r of [popular, search, call("latestRequest", 1), call("detailsRequest", "aaa-111"), call("chaptersRequest", "aaa-111"), call("pagesRequest", "ccc-333")]) {
        assert.equal(new URL(r.url).protocol, "https:");
        assert.ok(allowed(r.url), r.url);
      }
    });
    test("list parsing: title fallback, cover URL, paging", () => {
      const page = call("parsePopular", res(list));
      assert.deepEqual(page.items.map((i) => i.title), ["ja title", "Second"]);
      assert.equal(page.items[0].cover, "https://uploads.mangadex.org/covers/aaa-111/cover1.png.256.jpg");
      assert.equal(page.items[1].cover, undefined);
      assert.equal(page.hasNext, true);
      assert.equal(call("parsePopular", res({ ...list, offset: 96, total: 98 })).hasNext, false);
    });
    test("details: authors, tags, status", () => {
      const d = call("parseDetails", res({ data: { id: "aaa-111", attributes: { title: { en: "T" }, description: { en: "Desc" }, status: "completed",
        tags: [{ attributes: { name: { en: "Action" } } }, { attributes: { name: { en: "Drama" } } }] },
        relationships: [{ type: "author", attributes: { name: "A. Writer" } }, { type: "artist", attributes: { name: "B. Drawer" } },
                        { type: "cover_art", attributes: { fileName: "c.jpg" } }] } }));
      assert.equal(d.title, "T"); assert.equal(d.author, "A. Writer"); assert.equal(d.artist, "B. Drawer");
      assert.deepEqual(d.genres, ["Action", "Drama"]); assert.equal(d.status, "completed");
      assert.equal(d.cover, "https://uploads.mangadex.org/covers/aaa-111/c.jpg.256.jpg");
    });
    test("chapters: names, numbers, groups, dates; empty and unnumbered chapters handled", () => {
      const feed = { data: [
        { id: "c2", attributes: { chapter: "2.5", title: "Half", pages: 10, publishAt: "2024-01-02T00:00:00+00:00" }, relationships: [{ type: "scanlation_group", attributes: { name: "Group A" } }] },
        { id: "c1", attributes: { chapter: "1", title: null, pages: 8, publishAt: "2024-01-01T00:00:00+00:00" }, relationships: [] },
        { id: "one", attributes: { chapter: null, title: "Oneshot Title", pages: 30, publishAt: "2023-01-01T00:00:00+00:00" }, relationships: [] },
        { id: "gone", attributes: { chapter: "3", pages: 0 }, relationships: [] } ] };
      const ch = call("parseChapters", res(feed));
      assert.deepEqual(ch.map((c) => c.url), ["c2", "c1", "one"], "zero-page chapters are dropped");
      assert.deepEqual(ch.map((c) => c.name), ["Ch. 2.5 - Half", "Ch. 1", "Oneshot Title"]);
      assert.deepEqual(ch.map((c) => c.number), [2.5, 1, undefined]);
      assert.equal(ch[0].scanlator, "Group A");
      assert.equal(ch[0].dateUpload, Date.parse("2024-01-02T00:00:00+00:00"));
    });
    test("pages: at-home base URL + hash + file; image hosts are allowed", () => {
      const pages = call("parsePages", res({ result: "ok", baseUrl: "https://abc.def.mangadex.network:30000", chapter: { hash: "H4SH", data: ["1-a.png", "2-b.png"], dataSaver: [] } }));
      assert.deepEqual(pages.map((p) => p.url), ["https://abc.def.mangadex.network:30000/data/H4SH/1-a.png", "https://abc.def.mangadex.network:30000/data/H4SH/2-b.png"]);
      assert.ok(pages.every((p) => allowed(p.url)));
      assert.throws(() => call("parsePages", res({ result: "error" })), /no pages/);
    });
  },
};

for (const entry of index.extensions) {
  console.log(`\n${entry.id} v${entry.version}`);
  const { pkg, call } = load(entry);
  const suite = suites[entry.id];
  if (!suite) { failures++; console.log("FAIL - no test suite for", entry.id); continue; }
  suite({ call, allowed: domainChecker(pkg.manifest) });
}
console.log(failures ? `\n${failures} failure(s)` : "\nall source checks passed");
process.exit(failures ? 1 : 0);
