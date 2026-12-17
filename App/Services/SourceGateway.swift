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
}

/// The only way UI code talks to extensions. Phase 2 provides the JavaScriptCore-backed implementation;
/// until then `UnavailableGateway` keeps the app honest instead of showing fake content.
protocol SourceGateway: Sendable {
    func catalog(kind: SourceKind) async throws -> Catalog
    func search(kind: SourceKind, query: String) async throws -> [Manga]
    func details(of key: ItemKey) async throws -> (manga: Manga, chapters: [Chapter])
    func pages(of chapter: ItemKey) async throws -> [Page]
    func imageHeaders(for sourceId: SourceID) -> [String: String]
}

struct UnavailableGateway: SourceGateway {
    private let error = SourceError.unsupported("The extension runtime arrives in the next build phase.")
    func catalog(kind: SourceKind) async throws -> Catalog { throw error }
    func search(kind: SourceKind, query: String) async throws -> [Manga] { throw error }
    func details(of key: ItemKey) async throws -> (manga: Manga, chapters: [Chapter]) { throw error }
    func pages(of chapter: ItemKey) async throws -> [Page] { throw error }
    func imageHeaders(for sourceId: SourceID) -> [String: String] { [:] }
}

func describe(_ error: Error) -> String {
    switch error as? SourceError {
    case .unsupported(let m)?, .network(let m)?, .parse(let m)?, .runtime(let m)?: return m
    case .timeout?: return "The source took too long to respond."
    case .notEnabled?: return "This source is not enabled."
    case .domainNotAllowed(let d)?: return "Blocked request to \(d), which the source did not declare."
    case .challengeRequired?: return "The site requires a browser check."
    case nil: return error.localizedDescription
    }
}
