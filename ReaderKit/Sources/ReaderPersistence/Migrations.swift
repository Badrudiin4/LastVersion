import GRDB

extension AppDatabase {
    /// Rules: migrations are append-only and never edited once released. Do NOT enable
    /// `eraseDatabaseOnSchemaChange` (it would wipe a user's library on a dev-build refresh).
    static var migrator: DatabaseMigrator {
        var m = DatabaseMigrator()

        m.registerMigration("v1_initial") { db in
            try db.execute(sql: """
            CREATE TABLE repo (
                url TEXT PRIMARY KEY NOT NULL,
                name TEXT NOT NULL,
                addedAt DATETIME NOT NULL,
                lastFetchedAt DATETIME,
                trustedKeyFingerprint TEXT           -- Ed25519 key the user approved (Phase 3)
            );

            CREATE TABLE source (
                id TEXT PRIMARY KEY NOT NULL,
                name TEXT NOT NULL,
                lang TEXT NOT NULL,
                kind TEXT NOT NULL,
                version INTEGER NOT NULL,
                domains TEXT NOT NULL,               -- JSON [String], mirrored from manifest for change detection
                manifestJSON TEXT NOT NULL,
                packageSHA256 TEXT NOT NULL,
                repoURL TEXT REFERENCES repo(url) ON DELETE SET NULL,
                enabled BOOLEAN NOT NULL DEFAULT 0,  -- "no auto-enable": installs always start at 0
                installedAt DATETIME NOT NULL,
                updatedAt DATETIME NOT NULL
            );

            CREATE TABLE manga (
                sourceId TEXT NOT NULL REFERENCES source(id) ON DELETE CASCADE,
                url TEXT NOT NULL,
                title TEXT NOT NULL,
                coverURL TEXT,
                author TEXT,
                artist TEXT,
                summary TEXT,
                rating DOUBLE,
                genres TEXT NOT NULL DEFAULT '[]',
                status TEXT NOT NULL DEFAULT 'unknown',
                inLibrary BOOLEAN NOT NULL DEFAULT 0,
                libraryAddedAt DATETIME,
                lastUpdateCheckAt DATETIME,
                lastSeenAt DATETIME NOT NULL,
                PRIMARY KEY (sourceId, url)
            );
            CREATE INDEX manga_inLibrary ON manga(inLibrary);

            CREATE TABLE chapter (
                sourceId TEXT NOT NULL,
                url TEXT NOT NULL,
                mangaUrl TEXT NOT NULL,
                name TEXT NOT NULL,
                number DOUBLE,
                scanlator TEXT,
                dateUpload DATETIME,
                position INTEGER NOT NULL,           -- order as returned by the source (0 = first element)
                firstSeenAt DATETIME NOT NULL,
                PRIMARY KEY (sourceId, url),
                FOREIGN KEY (sourceId, mangaUrl) REFERENCES manga(sourceId, url) ON DELETE CASCADE
            );
            CREATE INDEX chapter_byManga ON chapter(sourceId, mangaUrl, position);

            CREATE TABLE chapterProgress (
                sourceId TEXT NOT NULL,
                chapterUrl TEXT NOT NULL,
                pageIndex INTEGER NOT NULL,
                pageCount INTEGER NOT NULL,
                completed BOOLEAN NOT NULL DEFAULT 0,
                updatedAt DATETIME NOT NULL,
                PRIMARY KEY (sourceId, chapterUrl),
                FOREIGN KEY (sourceId, chapterUrl) REFERENCES chapter(sourceId, url) ON DELETE CASCADE
            );

            -- One row per (day, series): feeds the Stats screen. `day` is the local calendar day, yyyy-MM-dd.
            CREATE TABLE readingSession (
                day TEXT NOT NULL,
                sourceId TEXT NOT NULL REFERENCES source(id) ON DELETE CASCADE,
                mangaUrl TEXT NOT NULL,
                seconds INTEGER NOT NULL DEFAULT 0,
                chaptersCompleted INTEGER NOT NULL DEFAULT 0,
                PRIMARY KEY (day, sourceId, mangaUrl)
            );

            CREATE TABLE category (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                name TEXT NOT NULL COLLATE NOCASE UNIQUE,
                position INTEGER NOT NULL
            );

            -- Polymorphic (manga or anime), so no FK to the item; rows are cleaned up by the store
            -- when an item or source is removed.
            CREATE TABLE entryCategory (
                categoryId INTEGER NOT NULL REFERENCES category(id) ON DELETE CASCADE,
                kind TEXT NOT NULL,
                sourceId TEXT NOT NULL,
                url TEXT NOT NULL,
                PRIMARY KEY (categoryId, kind, sourceId, url)
            );

            -- Polymorphic item (chapter or episode). Files on disk are removed by DownloadManager
            -- BEFORE the source row is deleted (the cascade only removes rows).
            CREATE TABLE download (
                sourceId TEXT NOT NULL REFERENCES source(id) ON DELETE CASCADE,
                itemUrl TEXT NOT NULL,
                kind TEXT NOT NULL,
                state TEXT NOT NULL,                 -- queued | running | paused | done | failed
                pagesTotal INTEGER NOT NULL DEFAULT 0,
                pagesDone INTEGER NOT NULL DEFAULT 0,
                bytes INTEGER NOT NULL DEFAULT 0,
                relativePath TEXT,                   -- relative to Application Support/Downloads
                createdAt DATETIME NOT NULL,
                updatedAt DATETIME NOT NULL,
                PRIMARY KEY (sourceId, kind, itemUrl)
            );
            CREATE INDEX download_state ON download(state);
            """)
        }

        m.registerMigration("v2_sections_permissions_reader") { db in
            try db.execute(sql: """
            -- Library section is independent of the manifest's default kind, so users can regroup sources.
            ALTER TABLE source ADD COLUMN section TEXT NOT NULL DEFAULT 'manga';
            UPDATE source SET section = kind;
            -- Mirrors of the manifest's permission list and the user's approvals (JSON [String]).
            ALTER TABLE source ADD COLUMN permissions TEXT NOT NULL DEFAULT '[]';
            ALTER TABLE source ADD COLUMN grantedPermissions TEXT NOT NULL DEFAULT '[]';

            -- Per-series reader settings override (JSON of ReaderSettings).
            CREATE TABLE readerPreference (
                sourceId TEXT NOT NULL,
                mangaUrl TEXT NOT NULL,
                json TEXT NOT NULL,
                updatedAt DATETIME NOT NULL,
                PRIMARY KEY (sourceId, mangaUrl),
                FOREIGN KEY (sourceId, mangaUrl) REFERENCES manga(sourceId, url) ON DELETE CASCADE
            );
            """)
        }

        m.registerMigration("v3_drop_mangayomi_sources") { db in
            // Mangayomi support was removed; its sources (and their series, chapters, progress, downloads) go with them.
            try db.execute(sql: "DELETE FROM source WHERE manifestJSON LIKE '%\"engine\":\"mangayomi\"%'")
        }

        // Future schema changes: m.registerMigration("v2_...") { db in ... }
        return m
    }
}
