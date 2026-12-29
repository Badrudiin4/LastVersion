# Extensions

Reader ships with **no content and no source definitions**. Everything it can browse comes from extensions
that you install yourself. This document defines what an extension can be, what it can touch, and how the
app contains it.

> **Compatible formats.** Besides this app's own format, the app installs **Paperback 0.8 source bundles**
> from Paperback repositories (a folder containing `versioning.json`). Paperback's newer 0.9 alpha API is not
> supported, and **Aniyomi/Mihon extensions are Android code and cannot run on iOS**.
> See "Paperback sources" below for how they are sandboxed.
>
> **Status.** The contract (`reader-extension.d.ts`), manifest validation, the permission policy, approval
> storage and the approval UI exist today and are unit-tested. The JavaScriptCore runtime that executes
> extension scripts and enforces the policy at the bridge arrives in the next build phase, as does package
> download and installation from repositories. Until then, no extension code runs.

## Package layout

```
my-extension/
├── manifest.json     # declarative metadata and requested permissions
└── source.js         # the script (compiled from TypeScript, single file, no imports)
```

Author against `docs/reader-extension.d.ts`; `docs/examples/example-source.ts` is a complete source provider.

## Extension types

A manifest lists one or more `types`. Each type can request only the permissions shown.

| Type | What it does | May request |
|---|---|---|
| `sourceProvider` | Lists series, chapters and page images from a website. | network, cookies, scopedStorage, credentials |
| `metadataProvider` | Adds ratings, synopsis, genres from another service. | network, scopedStorage, readLibrary |
| `readerEnhancement` | Declares image operations (crop, sharpen, split spreads) and panel hints. | scopedStorage, imagePipeline |
| `downloadManager` | Chooses file names, filters what is downloaded, observes events. The app performs the transfers. | scopedStorage, downloadQueue |
| `authSync` | Signs in to a service and syncs reading progress. | network, credentials, scopedStorage, readLibrary, writeProgress |

A manifest that requests a permission none of its types may have is rejected at install.

## Permissions

Nothing is available to an extension unless it is **requested in the manifest**, **approved by you**, and
**allowed for one of its declared types**. All three are checked on every call.

| Permission | Grants | Notes |
|---|---|---|
| `network` | HTTPS requests to the manifest's `domains` only | redirects to other hosts are blocked |
| `cookies` | read/write cookies for those domains | highlighted as sensitive |
| `scopedStorage` | private key-value store and temp folder | invisible to other extensions, size-limited |
| `credentials` | keychain item(s) private to this extension | highlighted as sensitive |
| `readLibrary` | read-only list of library titles | highlighted as sensitive |
| `writeProgress` | report reading progress outward | highlighted as sensitive |
| `imagePipeline` | declarative image operations | the script never sees pixel data |
| `downloadQueue` | observe the queue and choose file names | cannot start, stop or move files |

**Domains** must be exact hosts or `*.example.com`. The app rejects `*`, bare TLDs, `localhost`, `.local`,
IP addresses, ports and paths. (A public-suffix list is not bundled, so `*.co.uk` is not rejected. Review
wildcard domains before approving.)

### Approval rules

- Installing never enables. A new source starts **disabled with nothing granted**.
- Enabling shows what the extension does, every permission it requests, and every website it may contact.
- If an update changes the **domains or the requested permissions**, the source is **disabled and its
  approvals are cleared**. It must be approved again. Updates that change neither keep working.
- You can revoke at any time; that disables the source.
- Moving a source between library sections (Manga / Comics) never changes its permissions.

## Paperback sources

Add a Paperback **0.5 to 0.8** repository's folder URL (or its `versioning.json`) on the Repos tab. A folder is probed
for its `0.8/` sub-folder first. Each entry is a compiled JavaScript bundle at `<repo>/<id>/source.js`
(`index.js` is tried too, and so is a `0.8/` folder next to the index). **Paperback 0.9 repositories use a
different extension API and are refused with an explanation** rather than half-installed. Older (0.5/0.6)
bundles call the factories as plain globals (`createRequestManager(...)`) and return slightly different shapes
(`{ id, title: { text } }` tiles, a flat manga object, numeric status); the runtime accepts both. How to
tell the versions apart: 0.9 entries carry `capabilities`/`language`/`badges` and a `1.x` toolchain in
`builtWith`; 0.8 entries carry `intents` (and may also name a `0.8.x` toolchain); 0.5/0.6 entries have neither.

- The bundle runs in the same sandbox as any other extension, on top of a host layer the app implements:
  the `App.create*` factories, a request manager that goes through the app's network layer, an in-memory state
  manager, and a bundled copy of cheerio (MIT). Source settings use the defaults the source declares.
- Such sources fetch from sites nobody can list in advance, so they are approved as **"any public website"**:
  every request still goes through the app's network layer (https only, redirects re-checked, size and rate
  limits). **IP addresses, `localhost` and local-network names are always blocked.** They can request nothing
  but network access.
- Repositories publish **no checksum**. The app downloads the bundle over HTTPS, wraps it in its own package,
  and pins that package's hash, so later tampering with the stored files is detected, but the download itself is
  only as trustworthy as the repository. The Available list marks these entries "No checksum". Adult-rated
  sources are hidden unless you switch "Show adult sources" on.
- Host API coverage was checked against real 0.8 bundles: `requestManager.schedule`, `getDefaultUserAgent`,
  `cookieStore`, `getCloudflareBypassRequestAsync`, and every `App.create*` factory they call.
- Not supported: settings screens, PUT/DELETE requests.

## Verify access (sites that show a browser check)

Some sites answer with a "checking your browser" page (Cloudflare and similar) instead of content.

- The app detects it from the response (status 403/503 with the check's markers, or the `cf-mitigated`
  header) and from the error text Paperback sources throw themselves ("CLOUDFLARE BYPASS ERROR"). Paperback
  sources that declare the Cloudflare intent are badged **Needs verification** before any request is made.
- The person passes the check in an in-app browser (**Verify** on the source, the banner above any screen, or
  **Source Settings → Re-Verify Access**). Nothing is solved automatically. The browser uses a non-persistent
  data store and may only stay on the source's own site, over https.
- When the site hands out its clearance cookie (or the page loads normally), the site's cookies are copied into
  the app's cookie jar and the browser identity (User-Agent) they were earned with is remembered per site. Every
  later request to that site, including covers and downloads, presents that same User-Agent, because the
  clearance does not work for any other. Extension scripts never see the cookies.
- A Paperback source can name its own page and User-Agent with `getCloudflareBypassRequestAsync()`; the app
  uses them when present.
- Clearances expire (the cookie's own expiry, or 6 hours when it has none). **Source Settings** shows the state
  and offers **Clear Source Cache** and **Reset Settings** (which also forgets the verification).
- A site can still refuse the app after verification (for example by judging the connection itself). Verification
  is a best effort, not a guarantee.

## Library sections

Each source belongs to one section: **Manga** or **Comics**. The manifest's `kind` is only the default.
You can move any source (for example, file a comics site under Comics) from Extensions → the source's
Section menu. Its series, history, stats and reading defaults follow the section. A repository update
never undoes your choice.

## What the host exposes (and what it doesn't)

The script runs in its own JavaScriptCore context with a single global, `host`:

`log`, `sleep`, `parseHTML`, and, only with the matching permission, `fetch`, `cookies`, `storage`,
`credentials`, `library`.

The script **cannot**: touch the file system, open sockets, read other extensions' data, call app
internals, open URLs or apps, spawn threads/workers, load other scripts, or reach any host not in its
manifest. There is no `require`, no `import`, no dynamic code loading from the network.

## Containment

| Threat | Control |
|---|---|
| Contacts an undeclared server | Swift fetch bridge checks every request and every redirect against `domains` |
| Hammers a site | per-source rate limiter owned by the app; response size and requests-per-call caps |
| Infinite loop / hang | every call from Swift has a timeout; the context is discarded on expiry; repeated hangs disable the source |
| Steals credentials | secrets live in the keychain, scoped to the extension id; no `credentials` permission, no access |
| Reads your library | needs `readLibrary`, read-only, titles only |
| Tampered package | SHA-256 from the repository index is verified before install |
| Malicious repository | repositories are added only by you (or after you confirm a link); optional Ed25519 signatures, key shown for approval |
| Silent privilege growth | permission or domain changes on update clear approval and disable the source |
| Updates after approval | the approved package hash is stored with the source |

**Honest limits.** JavaScriptCore runs in the app's process, so a memory-safety bug in JavaScriptCore
itself is outside this model. A script stuck in a pure-CPU loop cannot be killed by the OS API alone;
the runtime uses a best-effort execution limit and otherwise abandons the context and disables the source.
Approving `network` to a domain means the extension, and anyone controlling that domain, can see requests
the extension makes to it.

## Distribution: `index.json`

```json
{
  "name": "Example repository",
  "signingKey": "ed25519:BASE64KEY",
  "extensions": [
    {
      "id": "com.example.demo", "name": "Demo Source", "lang": "en", "version": 3, "kind": "comic",
      "types": ["sourceProvider"], "permissions": ["network"], "domains": ["example.com"],
      "package": "https://example.com/packages/demo-3.zip",
      "sha256": "HEX",
      "signature": "BASE64"
    }
  ]
}
```

- `sha256` is required. `signature`/`signingKey` are optional but recommended.
- The index's permission list is a hint. The **manifest inside the verified package is authoritative**.
- Update flow: fetch index → compare `version` → download → verify hash → validate manifest →
  install disabled (or keep the state per the approval rules above).

## External access

- **Adding repositories from outside the app.** `reader://add-repo?url=https://…` opens a confirmation
  ("Add repository?") with the full URL. Only `https` is accepted. Nothing is installed or enabled by the link.
- Extensions cannot launch other apps or open links, and there is no inter-app extension API.
- Reading data leaves the device only through an `authSync` extension you approved, to the domains it declared.

## Versioning

`minHostAPI` is the host bridge level the script targets (currently `1`). The host refuses extensions that
need a newer level than it supports. Level 1 is a draft and may change before the runtime ships.

## Reader: zoom and Smart Panel

- **Zoom** (pinch, drag, double-tap) wraps the whole page area; see `PinchZoom.swift`.
- **Smart Panel** moves a "camera" from panel to panel. Pieces, all in `ReaderKit/Sources/ReaderCore` and covered
  by tests with synthetic pages:
  - `PanelDetector` reads a small greyscale copy of the page with two independent methods: **gutters** (strips of
    paper that run across a region split it, recursively) and **components** (paper connected to the page edge
    is removed and the art falls apart into one shape per panel: pinwheel, staggered, diagonal-ish layouts). Each
    candidate gets a confidence from coverage, ink left out, overlap, leftover gutter inside a box (panels
    merged) and cut quality; agreement of both methods raises it. Two pages side by side are split at the fold
    and read page by page. Paper level is estimated from the page, so yellowed scans and black-paper books work.
  - `PanelOrdering` puts boxes in reading order: rows, then columns from the reading side (reversed for
    right-to-left), then a row-clustering fallback for layouts with no straight cut.
  - `SmartPlanner` turns an analysis into steps. Below the confidence threshold (0.65) the detected boxes are
    **not used**; `PanelFallback` walks the page instead (whole page, screen-sized strips, halves or quarters, all
    overlapping so nothing on a seam is cut). Boxes set by hand win over everything.
  - `SmartNavigator` owns "which page, which step". It never guesses when a page is not analysed yet (it asks for
    the plan), ignores a plan for a page that is no longer current, and passes over blank pages.
  - `SmartPosition` / `PanelOverride` are what gets saved. The app keeps them per chapter in `SmartPanelStore`.
- Known limits: panels separated only by a diagonal gutter are not split (the page is shown whole or in strips);
  pages that bleed off all four edges are read only by their straight gutters; hand-drawn "panels" with no gap
  at all between them look like one panel.
