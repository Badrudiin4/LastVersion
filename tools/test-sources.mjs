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

const fixtures = {
  search: JSON.stringify({ response: { numFound: 50, start: 0, docs: [
    { identifier: "comic_one", title: "Comic One", creator: "A. Artist" },
    { identifier: "comic_two", title: ["Comic Two", "alt"] } ] } }),
  metadata: JSON.stringify({ metadata: { identifier: "comic_one", title: "Comic One", creator: ["A. Artist"],
    description: "<p>A <b>great</b> story.</p>", subject: ["Golden Age", "Adventure"], imagecount: "3", publicdate: "2020-01-02 03:04:05" } }),
  noscans: JSON.stringify({ metadata: { identifier: "empty_item", title: "No scans" } }),
};

let failures = 0;
const test = (name, fn) => { try { fn(); console.log("ok   -", name); } catch (e) { failures++; console.log("FAIL -", name, "\n      ", e.message); } };

for (const entry of index.extensions) {
  console.log(`\n${entry.id} v${entry.version}`);
  const { pkg, call } = load(entry);
  const domains = pkg.manifest.domains;
  const allowed = (u) => { const h = new URL(u).hostname; return domains.some((d) => d.startsWith("*.") ? (h === d.slice(2) || h.endsWith(d.slice(1))) : h === d); };

  test("requests are absolute https URLs on declared domains", () => {
    for (const r of [call("popularRequest", 1), call("latestRequest", 1), call("searchRequest", "x men & co", 2),
                     call("detailsRequest", "comic_one"), call("pagesRequest", "comic_one")]) {
      assert.equal(new URL(r.url).protocol, "https:");
      assert.ok(allowed(r.url), `${r.url} not covered by manifest domains`);
    }
    assert.ok(call("searchRequest", "a&b=c", 1).url.includes(encodeURIComponent("a&b=c")), "query must be URL-encoded");
  });

  test("popular/search lists parse, with covers and paging", () => {
    const page = call("parsePopular", { status: 200, url: "https://archive.org/x", headers: {}, text: fixtures.search });
    assert.equal(page.items.length, 2);
    assert.equal(page.items[0].url, "comic_one");
    assert.equal(page.items[1].title, "Comic Two");
    assert.ok(page.items[0].cover.startsWith("https://archive.org/services/img/"));
    assert.equal(page.hasNext, true);
  });

  test("details and chapter parse", () => {
    const res = { status: 200, url: "https://archive.org/metadata/comic_one", headers: {}, text: fixtures.metadata };
    const d = call("parseDetails", res);
    assert.equal(d.title, "Comic One");
    assert.equal(d.summary, "A great story.");
    assert.deepEqual(d.genres, ["Golden Age", "Adventure"]);
    const chapters = call("parseChapters", res);
    assert.equal(chapters.length, 1);
    assert.equal(chapters[0].url, "comic_one");
    assert.ok(chapters[0].dateUpload > 0);
  });

  test("pages are IIIF image URLs, one per scan", () => {
    const pages = call("parsePages", { status: 200, url: "https://archive.org/metadata/comic_one", headers: {}, text: fixtures.metadata });
    assert.equal(pages.length, 3);
    assert.equal(pages[2].url, "https://iiif.archive.org/iiif/comic_one$2/full/1600,/0/default.jpg");
    assert.ok(allowed(pages[0].url));
  });

  test("items without scans report a readable error", () => {
    assert.throws(() => call("parsePages", { status: 200, url: "u", headers: {}, text: fixtures.noscans }), /no page scans/);
  });
}
console.log(failures ? `\n${failures} failure(s)` : "\nall source checks passed");
process.exit(failures ? 1 : 0);
