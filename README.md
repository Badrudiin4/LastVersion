# GreenDot

Open-source manga & comic reader for iOS 17+, built to be sideloaded with SideStore on a free Apple ID.
The app ships **no content and no source definitions**; catalogs come from user-installed extensions
(in-process JavaScriptCore scripts, so no extra App IDs and no JIT).

## Build without a Mac
1. Push this folder to a GitHub repo.
2. Actions > "Build unsigned IPA" > Run workflow. It runs the package tests, builds, and uploads `GreenDot.ipa`.
3. Download the artifact, open it in SideStore (it signs with your free Apple ID).

## Build with a Mac
`brew install xcodegen && xcodegen generate && open Reader.xcodeproj`, or run `swift test` inside `ReaderKit/`.

## Layout
- `ReaderKit/ReaderCore` — domain models (no dependencies)
- `ReaderKit/ReaderPersistence` — GRDB schema, migrations, stores
- `App/` — SwiftUI app (design system, Home, Manga, Comics, Library, Stats, Extensions)

## Docs
- [`docs/EXTENSIONS.md`](docs/EXTENSIONS.md): extension types, permissions, containment, repository format
- [`docs/reader-extension.d.ts`](docs/reader-extension.d.ts): the TypeScript contract for authors
- [`docs/examples/example-source.ts`](docs/examples/example-source.ts): a complete source provider

## Status
Done: models and persistence, UI shell, reader (single / double / continuous, horizontal / vertical, LTR / RTL),
reader settings with live panel preview, chapter list tools, extension types and permission approval, source
sections. Next: JavaScriptCore runtime, one working example source, then downloads and repository install.
Nothing here has been compiled by the author yet: the first CI run is the first compile.
