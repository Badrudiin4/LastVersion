import Foundation

/// Host layer for Paperback 0.8 sources (compiled JavaScript bundles that expect an `App` object with
/// `create*` factories, a request manager, and a cheerio instance). Runs in the same sandbox as every other
/// extension; the only way out is `host.fetch`, which the app permission-checks.
///
/// `before` runs ahead of the bundle. `after(bundleId:)` runs once the bundle has loaded: it instantiates the
/// source and exposes the app's uniform async contract as `source`.
enum PaperbackShim {
    /// The shim runs ahead of the bundle. `getDefaultUserAgent()` returns the same User-Agent the app sends by default.
    static var before: String {
        let agent = (try? JSONSerialization.data(withJSONObject: [URLSessionHTTPClient.userAgent]))
            .map { String(decoding: $0, as: UTF8.self) } ?? "[\"\"]"
        return "var __defaultUA = \(agent)[0];\n" + beforeBody
    }

    private static let beforeBody = #"""
    (function (g) {
      var B64 = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
      if (typeof g.btoa !== "function") g.btoa = function (s) {
        s = String(s); var out = "";
        for (var i = 0; i < s.length; i += 3) {
          var a = s.charCodeAt(i), b = s.charCodeAt(i + 1), c = s.charCodeAt(i + 2);
          out += B64[a >> 2] + B64[((a & 3) << 4) | (b >> 4 || 0)] +
                 (isNaN(b) ? "=" : B64[((b & 15) << 2) | (c >> 6 || 0)]) + (isNaN(c) ? "=" : B64[c & 63]);
        }
        return out;
      };
      if (typeof g.atob !== "function") g.atob = function (s) {
        s = String(s).replace(/[^A-Za-z0-9+\/]/g, ""); var out = "", bits = 0, acc = 0;
        for (var i = 0; i < s.length; i += 1) {
          acc = (acc << 6) | B64.indexOf(s[i]); bits += 6;
          if (bits >= 8) { bits -= 8; out += String.fromCharCode((acc >> bits) & 255); }
        }
        return out;
      };
      if (typeof g.console === "undefined") {
        var log = function () { host.log(Array.prototype.slice.call(arguments).map(String).join(" ")); };
        g.console = { log: log, error: log, warn: log, info: log, debug: log, trace: log };
      }
      // Delays are not honoured (the app rate-limits requests itself); callbacks just run asynchronously.
      g.setTimeout = function (fn) { var a = Array.prototype.slice.call(arguments, 2); Promise.resolve().then(function () { fn.apply(null, a); }); return 0; };
      g.clearTimeout = function () {};

      // ---- cookie store: what sources set by hand (the app's own cookie jar is applied by the network layer) ----
      function createCookieStore() {
        var jar = [];
        return {
          getAllCookies: function () { return jar.slice(); },
          getCookie: function (name) { return jar.filter(function (c) { return c.name === name; })[0]; },
          setCookie: function (c) {
            if (!c || !c.name) return;
            jar = jar.filter(function (x) { return x.name !== c.name; });
            jar.push(c);
          },
          removeCookie: function (c) {
            var name = (c && c.name) || c;
            jar = jar.filter(function (x) { return x.name !== name; });
          }
        };
      }

      // ---- request manager: interceptors -> host.fetch -> interceptors ----
      function createRequestManager(info) {
        info = info || {};
        var interceptor = info.interceptor;
        var cookieStore = createCookieStore();
        return {
          interceptor: interceptor,
          cookieStore: cookieStore,
          requestsPerSecond: info.requestsPerSecond,
          requestTimeout: info.requestTimeout,
          getDefaultUserAgent: async function () { return __defaultUA; },
          schedule: async function (request, retryCount) {
            var req = Object.assign({}, request, { headers: Object.assign({}, request.headers || {}) });
            if (interceptor && interceptor.interceptRequest) req = (await interceptor.interceptRequest(req)) || req;
            var url = String(req.url) + (req.param ? String(req.param) : "");
            var headers = Object.assign({}, req.headers || {});
            var cookies = (req.cookies && req.cookies.length) ? req.cookies : cookieStore.getAllCookies();
            if (cookies.length && !headers.Cookie && !headers.cookie) {
              headers.Cookie = cookies.map(function (c) { return c.name + "=" + c.value; }).join("; ");
            }
            var body = req.data;
            if (body !== undefined && body !== null && typeof body !== "string") body = JSON.stringify(body);
            var raw = await host.fetch({ url: url, method: String(req.method || "GET").toUpperCase(), headers: headers, body: body });
            var response = { status: raw.status, data: raw.text, headers: raw.headers || {}, request: req };
            if (interceptor && interceptor.interceptResponse) response = (await interceptor.interceptResponse(response)) || response;
            return response;
          }
        };
      }

      // ---- in-memory state manager (settings are not persisted yet; sources fall back to their defaults) ----
      function createSourceStateManager() {
        var values = {}, secrets = {};
        return {
          store: async function (k, v) { values[k] = v; },
          retrieve: async function (k) { return values[k]; },
          keychain: {
            store: async function (k, v) { secrets[k] = v; },
            retrieve: async function (k) { return secrets[k]; }
          }
        };
      }

      var factories = {
        createRequestManager: createRequestManager,
        createSourceStateManager: createSourceStateManager,
        createRequest: function (r) { return r; }
      };
      // Every other create* factory (models, settings UI widgets) just returns the object it is given.
      g.App = new Proxy(factories, {
        get: function (t, k) {
          if (k in t) return t[k];
          if (typeof k === "string" && k.indexOf("create") === 0) return function (x) { return x; };
          return undefined;
        }
      });

      // Paperback 0.5/0.6 bundles call the same factories as bare globals (`createRequestManager(...)`).
      g.createRequestManager = factories.createRequestManager;
      g.createSourceStateManager = factories.createSourceStateManager;
      ["createRequest", "createRequestObject", "createManga", "createChapter", "createChapterDetails",
       "createMangaTile", "createIconText", "createHomeSection", "createPagedResults", "createTag",
       "createTagSection", "createMangaUpdates", "createCookie", "createSourceManga", "createPartialSourceManga",
       "createMangaInfo", "createSearchRequest", "createTagSection"].forEach(function (name) {
        if (typeof g[name] === "undefined") g[name] = function (x) { return x; };
      });
    })(this);
    """#

    static func after(bundleId: String) -> String {
        let safe = bundleId.filter { $0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" }
        return "var __paperbackId = \"\(safe)\";\n" + afterBody
    }

    private static let afterBody = #"""
    (function (g) {
      var exportsMap = g.Sources || {};
      var Cls = exportsMap[g.__paperbackId];
      if (typeof Cls !== "function") {
        Cls = Object.keys(exportsMap).map(function (k) { return exportsMap[k]; })
          .filter(function (v) { return typeof v === "function" && v.prototype && typeof v.prototype.getMangaDetails === "function"; })[0];
      }
      if (typeof Cls !== "function") throw new Error("This bundle does not contain a Paperback source.");
      var ext = new Cls(g.cheerio);
      g.__ext = ext;

      // 0.8 tiles are { mangaId, title: "..." }; 0.5/0.6 ones are { id, title: { text: "..." } }.
      function tile(t) {
        var id = t.mangaId !== undefined ? t.mangaId : t.id;
        var title = typeof t.title === "string" ? t.title : (t.title && t.title.text);
        return { url: String(id), title: String(title || ""), cover: t.image ? String(t.image) : undefined };
      }
      function tiles(list) { return (list || []).map(tile); }

      async function sections() {
        var byId = {}, order = [];
        await ext.getHomePageSections(function (s) {
          if (!s) return;
          var id = String(s.id);
          if (!(id in byId)) order.push(id);
          byId[id] = s;                      // sources report a section twice: first empty, then filled
        });
        return order.map(function (id) { return byId[id]; }).filter(function (s) { return s.items && s.items.length; });
      }

      var STATUS = { ongoing: "ongoing", completed: "completed", complete: "completed", hiatus: "hiatus", cancelled: "cancelled", canceled: "cancelled" };
      var STATUS_NUMBER = { 0: "completed", 1: "ongoing", 3: "cancelled", 4: "hiatus" };     // 0.5/0.6 used numbers
      function chapterUrl(mangaId, chapterId) { return JSON.stringify([String(mangaId), String(chapterId)]); }

      g.source = {
        home: async function () {
          return (await sections()).map(function (s) {
            return { title: String(s.title || "Featured"), items: tiles(s.items), hasNext: !!(s.containsMoreItems || s.view_more) };
          });
        },
        search: async function (query) {
          var r = await ext.getSearchResults({ title: String(query), parameters: {}, includedTags: [], excludedTags: [], includeOperator: "AND", excludeOperator: "OR" }, undefined);
          return { items: tiles(r && r.results), hasNext: false };
        },
        details: async function (mangaId) {
          var m = await ext.getMangaDetails(mangaId);
          var info = (m && (m.mangaInfo || m)) || {};
          var chapters = await ext.getChapters(mangaId);
          var genres = [];
          (info.tags || []).forEach(function (sec) {
            if (sec && sec.tags) sec.tags.forEach(function (t) { if (t && t.label) genres.push(String(t.label)); });
            else if (sec && sec.label) genres.push(String(sec.label));
          });
          var status = typeof info.status === "number" ? STATUS_NUMBER[info.status] : String(info.status || "").toLowerCase();
          return {
            title: (info.titles && info.titles[0]) ? String(info.titles[0]) : undefined,
            cover: info.image ? String(info.image) : undefined,
            author: info.author || undefined, artist: info.artist || undefined,
            summary: info.desc || undefined, genres: genres, status: (typeof info.status === "number" ? status : STATUS[status]) || "unknown",
            chapters: (chapters || []).map(function (c) {
              var n = Number(c.chapNum), ms = c.time ? new Date(c.time).getTime() : NaN;
              return {
                url: chapterUrl(mangaId, c.id),
                name: String(c.name || (isFinite(n) ? "Chapter " + c.chapNum : "Chapter")),
                number: isFinite(n) ? n : undefined, scanlator: c.group || undefined,
                dateUpload: isFinite(ms) && ms > 0 ? ms : undefined
              };
            })
          };
        },
        pages: async function (url) {
          var ids = JSON.parse(url);
          var d = await ext.getChapterDetails(ids[0], ids[1]);
          return ((d && d.pages) || []).map(function (u) { return { url: String(u) }; });
        },
        // Where (and as which browser) the person should pass a site's browser check, if the source says so.
        bypass: async function () {
          try {
            var r = null;
            if (typeof ext.getCloudflareBypassRequestAsync === "function") r = await ext.getCloudflareBypassRequestAsync();
            else if (typeof ext.getCloudflareBypassRequest === "function") r = await ext.getCloudflareBypassRequest();   // 0.5/0.6
            if (r && r.url) return { url: String(r.url), headers: r.headers || {} };
          } catch (e) {}
          return {};
        },
        imageHeaders: async function () {
          try {
            var rm = ext.requestManager;
            if (rm && rm.interceptor && rm.interceptor.interceptRequest) {
              var r = await rm.interceptor.interceptRequest({ url: String(ext.baseUrl || "https://example.com/"), method: "GET", headers: {} });
              return (r && r.headers) || {};
            }
          } catch (e) {}
          return {};
        }
      };
    })(this);
    """#
}
