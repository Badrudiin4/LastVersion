import Foundation
import ReaderCore

struct CatalogSection: Identifiable, Sendable {
    var id: String { title }
    var title: String
    var items: [Manga]
}

struct Catalog: Sendable {
    var featured: [Manga] = []
    var sections: [CatalogSection] = []
    /// Sources that failed while others worked.
    var warnings: [String] = []
}

/// The only way UI code talks to extensions and downloads.
protocol SourceGateway: Sendable {
    /// `sources` limits the request to those source ids (nil = every enabled source in the section).
    func catalog(kind: SourceKind, sources: Set<SourceID>?) async throws -> Catalog
    func search(kind: SourceKind, query: String, sources: Set<SourceID>?) async throws -> [Manga]
    func details(of key: ItemKey) async throws -> (manga: Manga, chapters: [Chapter])
    func pages(of chapter: ItemKey) async throws -> [Page]
    /// nil = blocked (unknown source, non-https, or a host the extension never declared).
    func imageRequest(url: URL, sourceId: SourceID, headers: [String: String]) -> URLRequest?
}

extension SourceGateway {
    func imageRequest(url: URL, sourceId: SourceID) -> URLRequest? {
        imageRequest(url: url, sourceId: sourceId, headers: [:])
    }
}

func describe(_ error: Error) -> String { error.localizedDescription }
