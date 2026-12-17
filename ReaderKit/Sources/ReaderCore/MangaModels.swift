import Foundation

/// A series. Used for both manga and comics: the owning source's `SourceKind` tells them apart.
public struct Manga: Hashable, Codable, Sendable, Identifiable {
    public var key: ItemKey
    public var id: ItemKey { key }
    public var title: String
    public var coverURL: URL?
    public var author: String?
    public var artist: String?
    public var summary: String?
    public var genres: [String]
    public var status: PublicationStatus
    /// 0...10 if the source provides one.
    public var rating: Double?

    public init(key: ItemKey, title: String, coverURL: URL? = nil, author: String? = nil,
                artist: String? = nil, summary: String? = nil, genres: [String] = [],
                status: PublicationStatus = .unknown, rating: Double? = nil) {
        self.key = key; self.title = title; self.coverURL = coverURL; self.author = author
        self.artist = artist; self.summary = summary; self.genres = genres
        self.status = status; self.rating = rating
    }
}

public struct Chapter: Hashable, Codable, Sendable, Identifiable {
    public var key: ItemKey
    public var id: ItemKey { key }
    /// `url` of the parent series (same sourceId).
    public var mangaUrl: String
    public var name: String
    public var number: Double?
    public var scanlator: String?
    public var dateUpload: Date?

    public init(key: ItemKey, mangaUrl: String, name: String, number: Double? = nil,
                scanlator: String? = nil, dateUpload: Date? = nil) {
        self.key = key; self.mangaUrl = mangaUrl; self.name = name
        self.number = number; self.scanlator = scanlator; self.dateUpload = dateUpload
    }
}

/// Ephemeral: produced by `fetchPages`, never persisted (downloads store files on disk instead).
public struct Page: Hashable, Codable, Sendable {
    public var index: Int
    public var imageURL: URL
    /// Per-page request headers (Referer, etc.). Merged over the source defaults by the host.
    public var headers: [String: String]

    public init(index: Int, imageURL: URL, headers: [String: String] = [:]) {
        self.index = index; self.imageURL = imageURL; self.headers = headers
    }
}

public enum ReaderMode: String, Codable, Sendable, CaseIterable {
    case pagedRTL, pagedLTR, webtoon

    public var title: String {
        switch self {
        case .pagedRTL: return "Right to left"
        case .pagedLTR: return "Left to right"
        case .webtoon: return "Vertical (webtoon)"
        }
    }

    public static func defaultMode(for kind: SourceKind) -> ReaderMode {
        kind == .manga ? .pagedRTL : .pagedLTR
    }
}
