import Foundation

public enum DownloadState: String, Codable, Sendable {
    case queued, running, paused, done, failed
}

public struct ChapterRow: Identifiable, Hashable, Sendable {
    public var chapter: Chapter
    /// Order the source returned the chapter in (0 = first element).
    public var position: Int
    public var isRead: Bool
    public var lastPage: Int?
    public var downloadState: DownloadState?
    public var id: ItemKey { chapter.key }
    public var isDownloaded: Bool { downloadState == .done }

    public init(chapter: Chapter, position: Int, isRead: Bool = false, lastPage: Int? = nil,
                downloadState: DownloadState? = nil) {
        self.chapter = chapter; self.position = position; self.isRead = isRead
        self.lastPage = lastPage; self.downloadState = downloadState
    }

    public var numberLabel: String? {
        guard let n = chapter.number else { return nil }
        return n == n.rounded() ? String(Int(n)) : String(n)
    }
}

public enum ChapterSort: String, Codable, Sendable, CaseIterable {
    case number, date, source
    public var title: String {
        switch self {
        case .number: return "Chapter number"
        case .date: return "Upload date"
        case .source: return "Source order"
        }
    }
}

public enum ChapterFilter: String, Codable, Sendable, CaseIterable {
    case all, unread, read, downloaded
    public var title: String { rawValue.capitalized }
}

public struct ChapterListOptions: Equatable, Sendable {
    public var sort: ChapterSort
    public var ascending: Bool
    public var filter: ChapterFilter
    public var query: String

    public init(sort: ChapterSort = .number, ascending: Bool = false,
                filter: ChapterFilter = .all, query: String = "") {
        self.sort = sort; self.ascending = ascending; self.filter = filter; self.query = query
    }

    public func apply(_ rows: [ChapterRow]) -> [ChapterRow] {
        var out = rows.filter { matchesFilter($0) && matchesQuery($0) }
        out.sort { a, b in ascending ? precedes(a, b) : precedes(b, a) }
        return out
    }

    /// Oldest chapter first. Assumes sources list newest-first when numbers are missing.
    public static func readingOrder(_ rows: [ChapterRow]) -> [ChapterRow] {
        ChapterListOptions(sort: .number, ascending: true).apply(rows)
    }

    private func matchesFilter(_ r: ChapterRow) -> Bool {
        switch filter {
        case .all: return true
        case .unread: return !r.isRead
        case .read: return r.isRead
        case .downloaded: return r.isDownloaded
        }
    }

    private func matchesQuery(_ r: ChapterRow) -> Bool {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return true }
        return r.chapter.name.localizedCaseInsensitiveContains(q)
            || (r.numberLabel?.contains(q) ?? false)
            || (r.chapter.scanlator?.localizedCaseInsensitiveContains(q) ?? false)
    }

    /// Strict total order: ties always resolve by source position, so sorting is deterministic.
    private func precedes(_ a: ChapterRow, _ b: ChapterRow) -> Bool {
        switch sort {
        case .source:
            return a.position < b.position
        case .number:
            switch (a.chapter.number, b.chapter.number) {
            case let (x?, y?) where x != y: return x < y
            case (nil, _?): return true
            case (_?, nil): return false
            default: return a.position > b.position
            }
        case .date:
            switch (a.chapter.dateUpload, b.chapter.dateUpload) {
            case let (x?, y?) where x != y: return x < y
            case (nil, _?): return true
            case (_?, nil): return false
            default: return a.position > b.position
            }
        }
    }
}
