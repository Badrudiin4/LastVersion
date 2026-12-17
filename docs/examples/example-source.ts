/// <reference path="../reader-extension.d.ts" />

// manifest.json
// {
//   "id": "com.example.demo", "name": "Demo Source", "lang": "en", "version": 1, "kind": "comic",
//   "types": ["sourceProvider"], "permissions": ["network"], "domains": ["example.com"]
// }

const BASE = "https://example.com";

function parseList(res: Reader.HttpResponse): Reader.SeriesPage {
  const doc = host.parseHTML(res.text);
  return {
    hasNext: doc.first("a.next") !== null,
    items: doc.select("div.card").map((el) => ({
      url: el.first("a")?.attr("href") ?? "",
      title: el.first(".title")?.text() ?? "",
      cover: el.first("img")?.attr("src") ?? undefined,
    })),
  };
}

const source: Reader.SourceProvider = {
  popularRequest: (page) => ({ url: `${BASE}/popular?page=${page}` }),
  parsePopular: parseList,

  searchRequest: (query, page) => ({ url: `${BASE}/search?q=${encodeURIComponent(query)}&page=${page}` }),
  parseSearch: parseList,

  detailsRequest: (url) => ({ url: BASE + url }),
  parseDetails(res) {
    const doc = host.parseHTML(res.text);
    return {
      url: "", title: doc.first("h1")?.text() ?? "",
      summary: doc.first(".summary")?.text(),
      genres: doc.select(".genres a").map((a) => a.text()),
    };
  },

  parseChapters(res) {
    const doc = host.parseHTML(res.text);
    return doc.select("ul.chapters li a").map((a) => ({
      url: a.attr("href") ?? "", name: a.text(),
      number: parseFloat(a.text().replace(/[^0-9.]/g, "")) || undefined,
    }));
  },

  pagesRequest: (url) => ({ url: BASE + url }),
  parsePages(res) {
    const doc = host.parseHTML(res.text);
    return doc.select("img.page").map((img) => ({ url: img.attr("data-src") ?? img.attr("src") ?? "" }));
  },

  imageHeaders: () => ({ Referer: BASE + "/" }),
};
