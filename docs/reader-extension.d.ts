/**
 * Reader extension contract, API level 1 (draft).
 *
 * Extensions are plain scripts run by the app inside JavaScriptCore. They describe requests and map
 * responses; the app performs all networking, enforces permissions, and owns cookies, storage and UI.
 * An extension may implement several of the interfaces below; `manifest.json` declares which.
 */
declare namespace Reader {
  type Kind = "manga" | "comic";
  type ExtensionType =
    | "sourceProvider" | "metadataProvider" | "readerEnhancement" | "downloadManager" | "authSync";
  type Permission =
    | "network" | "cookies" | "scopedStorage" | "credentials"
    | "readLibrary" | "writeProgress" | "imagePipeline" | "downloadQueue";

  /** manifest.json */
  interface Manifest {
    id: string;                       // [a-z0-9._-], 1-64 chars, e.g. "com.example.comics"
    name: string;
    lang: string;                     // "en", "multi", ...
    version: number;                  // integer, increases with every release
    kind: Kind;                       // default library section (the user can move it)
    types?: ExtensionType[];          // default ["sourceProvider"]
    permissions?: Permission[];       // default ["network"] when domains are listed
    domains?: string[];               // exact hosts or "*.example.com"; no IPs, no bare TLDs
    capabilities?: string[];          // "filters" | "latest" | "login" | "challenge" ...
    entry?: string;                   // default "source.js"
    minHostAPI?: number;              // default 1
    author?: string;
    homepage?: string;
  }

  // ---- HTTP (the host performs the request; you only describe it) ----
  interface HttpRequest {
    url: string;
    method?: "GET" | "POST";
    headers?: Record<string, string>;
    body?: string;
  }
  interface HttpResponse {
    status: number;
    url: string;                      // final URL after redirects
    headers: Record<string, string>;
    text: string;
  }

  // ---- HTML helpers (backed by the host's parser) ----
  interface Element {
    text(): string;
    html(): string;
    attr(name: string): string | null;
    select(css: string): Element[];
    first(css: string): Element | null;
  }

  // ---- Data ----
  interface SeriesSummary { url: string; title: string; cover?: string; rating?: number }
  interface SeriesPage { items: SeriesSummary[]; hasNext: boolean }
  interface SeriesDetails extends SeriesSummary {
    author?: string; artist?: string; summary?: string; genres?: string[];
    status?: "ongoing" | "completed" | "hiatus" | "cancelled" | "unknown";
  }
  interface ChapterEntry {
    url: string; name: string; number?: number; scanlator?: string;
    dateUpload?: number;              // epoch milliseconds
  }
  interface PageEntry { url: string; headers?: Record<string, string> }

  type FilterDefinition =
    | { type: "select"; key: string; label: string; options: { label: string; value: string }[] }
    | { type: "toggle"; key: string; label: string; default?: boolean }
    | { type: "text"; key: string; label: string };
  type FilterValues = Record<string, string | boolean>;

  // ================= sourceProvider =================
  interface SourceProvider {
    popularRequest(page: number): HttpRequest;
    parsePopular(res: HttpResponse): SeriesPage;

    latestRequest?(page: number): HttpRequest;
    parseLatest?(res: HttpResponse): SeriesPage;

    searchRequest(query: string, page: number, filters: FilterValues): HttpRequest;
    parseSearch(res: HttpResponse): SeriesPage;

    detailsRequest(seriesUrl: string): HttpRequest;
    parseDetails(res: HttpResponse): SeriesDetails;

    /** Defaults to detailsRequest when omitted. */
    chaptersRequest?(seriesUrl: string): HttpRequest;
    parseChapters(res: HttpResponse): ChapterEntry[];

    pagesRequest(chapterUrl: string): HttpRequest;
    parsePages(res: HttpResponse): PageEntry[];

    filters?(): FilterDefinition[];
    /** Headers added to every image request for this source (Referer etc.). */
    imageHeaders?(): Record<string, string>;
    /** Return true if the response is a bot-check page; the host then runs its browser challenge flow. */
    isChallenge?(res: HttpResponse): boolean;
  }

  // ================= metadataProvider =================
  interface MetadataMatch { id: string; title: string; year?: number; cover?: string }
  interface Metadata {
    rating?: number; summary?: string; genres?: string[]; status?: SeriesDetails["status"];
    author?: string; artist?: string;
  }
  interface MetadataProvider {
    search(title: string, kind: Kind): Promise<MetadataMatch[]>;
    fetch(id: string): Promise<Metadata>;
  }

  // ================= readerEnhancement =================
  /** Declarative operations. The host applies them; extensions never see pixels. */
  type ImageOp =
    | { op: "autoCrop"; threshold?: number }
    | { op: "sharpen"; amount: number }
    | { op: "contrast"; amount: number }
    | { op: "brightness"; amount: number }
    | { op: "grayscale" }
    | { op: "invert" }
    | { op: "splitSpreads"; rtl?: boolean };
  interface Rect { x: number; y: number; width: number; height: number }   // 0..1 of the page
  interface PageContext {
    kind: Kind; seriesUrl: string; chapterUrl: string;
    pageIndex: number; width: number; height: number;
  }
  interface ReaderEnhancement {
    operations(ctx: PageContext): ImageOp[];
    /** Optional hint for guided panel-by-panel reading, in reading order. */
    panels?(ctx: PageContext): Rect[];
  }

  // ================= downloadManager =================
  interface DownloadItem { seriesTitle: string; chapterName: string; chapterNumber?: number; pageCount: number }
  type DownloadEvent =
    | { type: "queued" | "started" | "completed" | "failed"; item: DownloadItem; error?: string };
  interface DownloadManager {
    /** Relative file name (no slashes, no ".."). The host sanitises the result. */
    fileName?(item: DownloadItem, pageIndex: number, ext: string): string;
    shouldDownload?(item: DownloadItem): boolean;
    onEvent?(event: DownloadEvent): void;
    /** Requested concurrency; the host clamps it to the source's rate limit. */
    maxConcurrency?(): number;
  }

  // ================= authSync =================
  type LoginFlow =
    | { type: "oauth"; authorizeUrl: string; tokenUrl: string; clientId: string; scopes: string[] }
    | { type: "credentials"; fields: { key: string; label: string; secret?: boolean }[] };
  interface ProgressEntry {
    seriesUrl: string; title: string; chapterNumber?: number; completed: boolean; updatedAt: number;
  }
  interface AuthSyncProvider {
    loginFlow(): LoginFlow;
    pushProgress(entries: ProgressEntry[]): Promise<void>;
    pullProgress(sinceMs: number): Promise<ProgressEntry[]>;
  }

  // ================= host bridge (the only way out of the sandbox) =================
  interface Host {
    log(message: string): void;
    sleep(ms: number): Promise<void>;
    parseHTML(html: string): Element;

    /** Needs "network". Same domain, redirect and rate-limit rules as the request/parse pairs. */
    fetch(req: HttpRequest): Promise<HttpResponse>;

    /** Needs "cookies". Only for the manifest's domains. */
    cookies?: {
      get(url: string): Promise<Record<string, string>>;
      set(url: string, name: string, value: string): Promise<void>;
    };

    /** Needs "scopedStorage". Private to this extension; size-limited. */
    storage?: {
      get(key: string): Promise<string | null>;
      set(key: string, value: string): Promise<void>;
      remove(key: string): Promise<void>;
    };

    /** Needs "credentials". Keychain-backed, private to this extension. */
    credentials?: {
      get(key: string): Promise<string | null>;
      set(key: string, value: string): Promise<void>;
      remove(key: string): Promise<void>;
    };

    /** Needs "readLibrary". Read-only. */
    library?: {
      list(): Promise<{ seriesUrl: string; title: string; sourceId: string }[]>;
    };
  }
}

declare const host: Reader.Host;
