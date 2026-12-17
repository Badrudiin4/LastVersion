# Reader

Open-source manga & comic reader for iOS 17+, built to be sideloaded with SideStore on a free Apple ID.
The app ships **no content and no source definitions**; catalogs come from user-installed extensions
(in-process JavaScriptCore scripts, so no extra App IDs and no JIT).

## Build without a Mac
1. Push this folder to a GitHub repo.
2. Actions > "Build unsigned IPA" > Run workflow. It runs the package tests, builds, and uploads `Reader.ipa`.
3. Download the artifact, open it in SideStore (it signs with your free Apple ID).

## Build with a Mac
`brew install xcodegen && xcodegen generate && open Reader.xcodeproj`, or run `swift test` inside `ReaderKit/`.

## Layout
- `ReaderKit/ReaderCore` — domain models (no dependencies)
- `ReaderKit/ReaderPersistence` — GRDB schema, migrations, stores
- `App/` — SwiftUI app (design system, Home, Manga, Comics, Library, Stats, Extensions)

## Status
Phase 1 (models + persistence) and the full UI shell are in. Source runtime, reader, downloads: next phases.
None of this has been compiled by the author yet: the first CI run is the first compile.
