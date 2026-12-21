import Foundation
import ReaderCore
import ReaderRuntime

struct RuntimeGateway: SourceGateway {
    let runtime: SourceRuntime
    let downloads: DownloadManager

    func catalog(kind: SourceKind, sources: Set<SourceID>?) async throws -> Catalog {
        let data = try await runtime.catalog(section: kind, sources: sources)
        return Catalog(featured: data.featured,
                       sections: data.sections.map { CatalogSection(title: $0.title, items: $0.items) },
                       warnings: data.warnings)
    }

    func search(kind: SourceKind, query: String, sources: Set<SourceID>?) async throws -> [Manga] {
        try await runtime.search(section: kind, query: query, sources: sources)
    }

    func details(of key: ItemKey) async throws -> (manga: Manga, chapters: [Chapter]) {
        try await runtime.details(of: key)
    }

    /// Downloaded chapters are read from disk; everything else goes through the extension.
    func pages(of chapter: ItemKey) async throws -> [Page] {
        if let local = await downloads.localPages(for: chapter) { return local }
        return try await runtime.pages(of: chapter)
    }

    func imageRequest(url: URL, sourceId: SourceID, headers: [String: String]) -> URLRequest? {
        if url.isFileURL { return URLRequest(url: url) }
        return runtime.imageGuard.request(for: url, sourceId: sourceId, headers: headers)
    }
}
