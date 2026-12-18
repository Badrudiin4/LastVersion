/// <reference path="../../../docs/reader-extension.d.ts" />

// Public-domain and openly licensed comics on the Internet Archive (https://archive.org).
// Uses the Archive's public search, metadata and IIIF image APIs. No scraping of HTML.

const SEARCH = "https://archive.org/advancedsearch.php";
const ROWS = 24;
const SCOPE = "mediatype:texts AND (collection:comics OR collection:digitalcomicmuseum)";

function first(v: unknown): string | undefined {
  if (Array.isArray(v)) return v.length ? String(v[0]) : undefined;
  return v === undefined || v === null ? undefined : String(v);
}

function all(v: unknown): string[] {
  if (Array.isArray(v)) return v.map(String);
  return v === undefined || v === null ? [] : [String(v)];
}

function plain(html: string): string {
  return html.replace(/<[^>]*>/g, " ").replace(/\s+/g, " ").trim();
}

function searchUrl(q: string, sort: string, page: number): string {
  return SEARCH + "?" + [
    "q=" + encodeURIComponent(q),
    "fl%5B%5D=identifier", "fl%5B%5D=title", "fl%5B%5D=creator",
    "sort%5B%5D=" + encodeURIComponent(sort),
    "rows=" + ROWS, "page=" + page, "output=json",
  ].join("&");
}

function parseList(res: Reader.HttpResponse): Reader.SeriesPage {
  const response = JSON.parse(res.text).response;
  const docs: any[] = response.docs || [];
  return {
    items: docs.map((d) => ({
      url: String(d.identifier),
      title: first(d.title) || String(d.identifier),
      cover: "https://archive.org/services/img/" + encodeURIComponent(String(d.identifier)),
    })),
    hasNext: Number(response.start || 0) + docs.length < Number(response.numFound || 0),
  };
}

function metadataRequest(id: string): Reader.HttpRequest {
  return { url: "https://archive.org/metadata/" + encodeURIComponent(id) };
}

const source: Reader.SourceProvider = {
  popularRequest: (page) => ({ url: searchUrl(SCOPE, "downloads desc", page) }),
  parsePopular: parseList,

  latestRequest: (page) => ({ url: searchUrl(SCOPE, "addeddate desc", page) }),
  parseLatest: parseList,

  searchRequest: (query, page) => ({ url: searchUrl("(" + query + ") AND " + SCOPE, "downloads desc", page) }),
  parseSearch: parseList,

  detailsRequest: metadataRequest,
  parseDetails(res) {
    const m = JSON.parse(res.text);
    const meta = m.metadata || {};
    const id = String(meta.identifier);
    return {
      url: id,
      title: first(meta.title) || id,
      cover: "https://archive.org/services/img/" + encodeURIComponent(id),
      author: first(meta.creator),
      summary: first(meta.description) ? plain(String(first(meta.description))) : undefined,
      genres: all(meta.subject).slice(0, 12),
      status: "completed",
    };
  },

  // An Archive item is one scanned book, so it has a single chapter. It reuses the metadata response.
  parseChapters(res) {
    const meta = JSON.parse(res.text).metadata || {};
    const id = String(meta.identifier);
    const added = Date.parse(first(meta.publicdate) || "");
    return [{ url: id, name: "Read", number: 1, dateUpload: isNaN(added) ? undefined : added }];
  },

  pagesRequest: metadataRequest,
  parsePages(res) {
    const meta = JSON.parse(res.text).metadata || {};
    const id = String(meta.identifier);
    const count = parseInt(first(meta.imagecount) || "0", 10);
    if (!(count > 0)) throw new Error("This item has no page scans to read online.");
    const pages: Reader.PageEntry[] = [];
    for (let i = 0; i < count; i++) {
      pages.push({ url: "https://iiif.archive.org/iiif/" + encodeURIComponent(id) + "$" + i + "/full/1600,/0/default.jpg" });
    }
    return pages;
  },
};
