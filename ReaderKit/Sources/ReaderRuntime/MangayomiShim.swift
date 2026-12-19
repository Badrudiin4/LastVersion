import Foundation

/// Compatibility layer for sources written against Mangayomi's JavaScript API (`MProvider`, `Client`,
/// `Document`, `SharedPreferences`). It is plain JavaScript that runs inside the same sandboxed context as
/// every other extension and can only reach the world through `host` (fetch is permission-checked in Swift).
///
/// `before` runs ahead of the source script and defines the classes the script extends or instantiates.
/// `after` runs once the script has loaded: it builds the extension and exposes the app's uniform async
/// contract as `source` (popular, latest, search, details, pages, imageHeaders).
enum MangayomiShim {
    static let before = #"""
    (function (g) {
      // ---- DOM: jsoup-flavoured wrappers over host.parseHTML ----
      function Elem(h) { this._h = h; }
      var P = Elem.prototype;
      Object.defineProperties(P, {
        text:      { get: function () { return this._h.text(); } },
        innerHtml: { get: function () { return this._h.html(); } },
        html:      { get: function () { return this._h.html(); } },
        outerHtml: { get: function () { return this._h.outerHtml(); } },
        getHref:   { get: function () { return this._h.attr("href") || ""; } },
        getSrc:    { get: function () { return this._h.attr("src") || this._h.attr("data-src") || ""; } },
        className: { get: function () { return this._h.attr("class") || ""; } },
        parent:    { get: function () { var p = this._h.parent(); return p ? new Elem(p) : null; } },
        children:  { get: function () { return this._h.children().map(function (c) { return new Elem(c); }); } }
      });
      P.attr = function (n) { return this._h.attr(String(n)) || ""; };
      P.hasAttr = function (n) { return this._h.attr(String(n)) !== null; };
      P.hasClass = function (c) { return (" " + this.className + " ").indexOf(" " + c + " ") >= 0; };
      P.select = function (css) { return this._h.select(String(css)).map(function (e) { return new Elem(e); }); };
      P.selectFirst = function (css) { var e = this._h.first(String(css)); return e ? new Elem(e) : null; };
      P.xpath = P.xpathFirst = function () { throw new Error("XPath is not supported by this app."); };

      function Document(html) { Elem.call(this, host.parseHTML(String(html))); }
      Document.prototype = Object.create(P);
      Document.prototype.constructor = Document;
      Object.defineProperties(Document.prototype, {
        body:  { get: function () { return this.selectFirst("body"); } },
        head:  { get: function () { return this.selectFirst("head"); } },
        title: { get: function () { var t = this.selectFirst("title"); return t ? t.text : ""; } }
      });
      g.Document = Document;

      // ---- HTTP ----
      function toResponse(r) { return { body: r.text, statusCode: r.status, headers: r.headers || {}, url: r.url }; }
      function header(h, name) { for (var k in h) { if (k.toLowerCase() === name) return h[k]; } return undefined; }
      function encodeBody(body, headers) {
        if (body === undefined || body === null) return undefined;
        if (typeof body === "string") return body;
        var type = String(header(headers, "content-type") || "");
        if (type.toLowerCase().indexOf("json") >= 0) return JSON.stringify(body);
        if (!type) headers["Content-Type"] = "application/x-www-form-urlencoded";
        return Object.keys(body).map(function (k) {
          return encodeURIComponent(k) + "=" + encodeURIComponent(String(body[k]));
        }).join("&");
      }
      function Client() {}
      Client.prototype.get = function (url, headers) {
        return host.fetch({ url: String(url), method: "GET", headers: headers || {} }).then(toResponse);
      };
      Client.prototype.head = function (url, headers) {
        return host.fetch({ url: String(url), method: "HEAD", headers: headers || {} }).then(toResponse);
      };
      Client.prototype.post = function (url, headers, body) {
        var h = Object.assign({}, headers || {});
        var b = encodeBody(body, h);
        return host.fetch({ url: String(url), method: "POST", headers: h, body: b }).then(toResponse);
      };
      Client.prototype.put = Client.prototype.delete = Client.prototype.patch = function () {
        throw new Error("Only GET, HEAD and POST are supported by this app.");
      };
      g.Client = Client;

      // ---- Preferences: defaults declared by the source (user-edited values are not stored yet) ----
      function prefDefault(key) {
        var ext = g.__ext;
        var list = [];
        try { list = (ext && ext.getSourcePreferences && ext.getSourcePreferences()) || []; } catch (e) {}
        for (var i = 0; i < list.length; i++) {
          if (list[i].key !== key) continue;
          var p = list[i];
          if (p.listPreference) return (p.listPreference.entryValues || [])[p.listPreference.valueIndex || 0];
          if (p.editTextPreference) return p.editTextPreference.value;
          if (p.switchPreferenceCompat) return p.switchPreferenceCompat.value;
          if (p.checkBoxPreference) return p.checkBoxPreference.value;
          if (p.multiSelectListPreference) return p.multiSelectListPreference.values || [];
        }
        return undefined;
      }
      function SharedPreferences() {}
      SharedPreferences.prototype.get = function (key) { var v = prefDefault(key); return v === undefined ? null : v; };
      SharedPreferences.prototype.getString = function (key, d) { var v = prefDefault(key); return v === undefined ? d : String(v); };
      SharedPreferences.prototype.getBool = function (key, d) { var v = prefDefault(key); return v === undefined ? d : !!v; };
      SharedPreferences.prototype.set = function () {};
      g.SharedPreferences = SharedPreferences;

      // ---- Small platform gaps in a bare JavaScriptCore context ----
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
        for (var i = 0; i < s.length; i++) {
          acc = (acc << 6) | B64.indexOf(s[i]); bits += 6;
          if (bits >= 8) { bits -= 8; out += String.fromCharCode((acc >> bits) & 255); }
        }
        return out;
      };
      if (typeof g.console === "undefined") {
        var log = function () { host.log(Array.prototype.slice.call(arguments).map(String).join(" ")); };
        g.console = { log: log, error: log, warn: log, info: log, debug: log };
      }
      g.evaluateJavascript = function (code) { return String((0, eval)(String(code))); };
      g.evaluateJavascriptViaWebview = function () { throw new Error("Browser checks are not supported by this app."); };

      // ---- Base class every Mangayomi source extends ----
      g.MProvider = class MProvider {
        constructor() {
          var list = (typeof mangayomiSources !== "undefined" && mangayomiSources) || [];
          var want = String(g.__mangayomiId || "");
          var found = list.filter(function (s) { return String(s.id) === want; })[0] || list[0] || {};
          this.source = found;
        }
        getHeaders(url) { return {}; }
        getFilterList() { return []; }
        getSourcePreferences() { return []; }
        get supportsLatest() { return true; }
      };
    })(this);
    """#

    static func after(sourceId: String) -> String {
        let digits = sourceId.filter(\.isNumber)       // only ever interpolate digits into script text
        return "var __mangayomiId = \"\(digits)\";\n" + afterBody
    }

    private static let afterBody = #"""
    (function (g) {
      var ext = new DefaultExtension();
      g.__ext = ext;
      var STATUS = { 0: "ongoing", 1: "completed", 2: "hiatus", 3: "cancelled" };

      function toPage(r) {
        r = r || {};
        return {
          items: (r.list || []).map(function (m) {
            return { url: String(m.link), title: String(m.name), cover: m.imageUrl ? String(m.imageUrl) : undefined };
          }),
          hasNext: !!r.hasNextPage
        };
      }
      function filters() { try { return ext.getFilterList() || []; } catch (e) { return []; } }

      g.source = {
        popular: async function (page) { return toPage(await ext.getPopular(page)); },
        latest: async function (page) {
          if (ext.supportsLatest === false) throw new Error("This source has no latest list.");
          return toPage(await ext.getLatestUpdates(page));
        },
        search: async function (query, page) { return toPage(await ext.search(String(query), page, filters())); },
        details: async function (url) {
          var d = await ext.getDetail(url) || {};
          return {
            cover: d.imageUrl ? String(d.imageUrl) : undefined,
            author: d.author || undefined, artist: d.artist || undefined,
            summary: d.description || undefined,
            genres: (d.genre || []).map(String),
            status: STATUS[d.status] || "unknown",
            chapters: (d.chapters || []).map(function (c) {
              var ms = Number(c.dateUpload);
              return { url: String(c.url), name: String(c.name), scanlator: c.scanlator || undefined,
                       dateUpload: isFinite(ms) && ms > 0 ? ms : undefined };
            })
          };
        },
        pages: async function (url) {
          var list = await ext.getPageList(url) || [];
          return list.map(function (p) {
            return typeof p === "string" ? { url: p } : { url: String(p.url), headers: p.headers || undefined };
          });
        },
        imageHeaders: function () {
          try { return ext.getHeaders(ext.source.baseUrl || "") || {}; } catch (e) { return {}; }
        }
      };
    })(this);
    """#
}
