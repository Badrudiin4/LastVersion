import Foundation

public typealias SourceID = String

public enum SourceKind: String, Codable, Sendable, CaseIterable {
    case manga
    case comic
}

/// Composite identity for anything a source returns.
/// `url` is an opaque, extension-supplied identifier (a path, a slug, an absolute URL).
/// The host never parses it; it only stores it and hands it back to the same source.
public struct ItemKey: Hashable, Codable, Sendable {
    public let sourceId: SourceID
    public let url: String

    public init(sourceId: SourceID, url: String) {
        self.sourceId = sourceId
        self.url = url
    }
}

public enum PublicationStatus: String, Codable, Sendable {
    case unknown, ongoing, completed, hiatus, cancelled
}
