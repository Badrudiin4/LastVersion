/// <reference path="../../../docs/reader-extension.d.ts" />

// MangaDex through its official public API (https://api.mangadex.org/docs/). English chapters only.
// Chapter lists are limited to the newest 500 chapters per series.

const API = "https://api.mangadex.org";
const COVERS = "https://uploads.mangadex.org/covers";
const PAGE_SIZE = 24;
const HEADERS = { "User-Agent": "ReaderApp/1.0 (open-source iOS reader; +https://github.com/Badrudiin4/LastVersion)" };

const RATINGS = "contentRating%5B%5D=safe&contentRating%5B%5D=suggestive";

function listUrl(page: number, order: string, extra: string): string {
  return API + "/manga?limit=" + PAGE_SIZE + "&offset=" + (Math.max(page, 1) - 1) * PAGE_SIZE +
    "&includes%5B%5D=cover_art&hasAvailableChapters=true&availableTranslatedLanguage%5B%5D=en&" +
    RATINGS + "&order%5B" + order + "%5D=desc" + extra;
}

function pick(map: any): string | undefined {
  if (!map) return undefined;
  if (map.en) return String(map.en);
  const keys = Object.keys(map);
  return keys.length ? String(map[keys[0]]) : undefined;
}

function coverOf(m: any): string | undefined {
  const rel = (m.relationships || []).filter((r: any) => r.type === "cover_art")[0];
  return rel && rel.attributes && rel.attributes.fileName
    ? COVERS + "/" + m.id + "/" + rel.attributes.fileName + ".256.jpg" : undefined;
}

function parseList(res: Reader.HttpResponse): Reader.SeriesPage {
  const body = JSON.parse(res.text);
  const data: any[] = body.data || [];
  return {
    items: data.map((m) => ({ url: String(m.id), title: pick(m.attributes.title) || "Untitled", cover: coverOf(m) })),
    hasNext: Number(body.offset || 0) + data.length < Number(body.total || 0),
  };
}

function names(m: any, type: string): string | undefined {
  const list = (m.relationships || []).filter((r: any) => r.type === type && r.attributes && r.attributes.name)
    .map((r: any) => String(r.attributes.name));
  return list.length ? list.join(", ") : undefined;
}

const source: Reader.SourceProvider = {
  popularRequest: (page) => ({ url: listUrl(page, "followedCount", ""), headers: HEADERS }),
  parsePopular: parseList,

  latestRequest: (page) => ({ url: listUrl(page, "latestUploadedChapter", ""), headers: HEADERS }),
  parseLatest: parseList,

  searchRequest: (query, page) => ({ url: listUrl(page, "relevance", "&title=" + encodeURIComponent(query)), headers: HEADERS }),
  parseSearch: parseList,

  detailsRequest: (id) => ({
    url: API + "/manga/" + encodeURIComponent(id) + "?includes%5B%5D=cover_art&includes%5B%5D=author&includes%5B%5D=artist",
    headers: HEADERS,
  }),
  parseDetails(res) {
    const m = JSON.parse(res.text).data;
    const a = m.attributes || {};
    const status: any = { ongoing: "ongoing", completed: "completed", hiatus: "hiatus", cancelled: "cancelled" };
    return {
      url: String(m.id),
      title: pick(a.title) || "Untitled",
      cover: coverOf(m),
      author: names(m, "author"),
      artist: names(m, "artist"),
      summary: pick(a.description),
      genres: (a.tags || []).map((t: any) => pick(t.attributes && t.attributes.name)).filter((x: any) => !!x),
      status: status[a.status] || "unknown",
    };
  },

  chaptersRequest: (id) => ({
    url: API + "/manga/" + encodeURIComponent(id) + "/feed?limit=500&translatedLanguage%5B%5D=en" +
      "&order%5Bvolume%5D=desc&order%5Bchapter%5D=desc&includeExternalUrl=0&includeFuturePublishAt=0" +
      "&includes%5B%5D=scanlation_group&contentRating%5B%5D=safe&contentRating%5B%5D=suggestive&contentRating%5B%5D=erotica",
    headers: HEADERS,
  }),
  parseChapters(res) {
    const data: any[] = JSON.parse(res.text).data || [];
    return data.filter((c) => Number((c.attributes || {}).pages || 0) > 0).map((c) => {
      const a = c.attributes;
      const number = a.chapter !== null && a.chapter !== undefined ? parseFloat(a.chapter) : NaN;
      const title = a.title ? " - " + a.title : "";
      const published = Date.parse(a.publishAt || "");
      return {
        url: String(c.id),
        name: isNaN(number) ? (a.title || "Oneshot") : "Ch. " + a.chapter + title,
        number: isNaN(number) ? undefined : number,
        scanlator: names(c, "scanlation_group"),
        dateUpload: isNaN(published) ? undefined : published,
      };
    });
  },

  pagesRequest: (chapterId) => ({ url: API + "/at-home/server/" + encodeURIComponent(chapterId), headers: HEADERS }),
  parsePages(res) {
    const body = JSON.parse(res.text);
    if (!body.chapter || !body.baseUrl) throw new Error("MangaDex returned no pages for this chapter.");
    return (body.chapter.data || []).map((file: string) => ({ url: body.baseUrl + "/data/" + body.chapter.hash + "/" + file }));
  },

  imageHeaders: () => ({ "User-Agent": HEADERS["User-Agent"] }),
};
