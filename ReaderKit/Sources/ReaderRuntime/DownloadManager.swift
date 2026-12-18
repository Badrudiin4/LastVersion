import Foundation
import ReaderCore
import ReaderPersistence

/// Downloads chapter pages to disk, one chapter at a time per source, a few pages in parallel.
/// Resumable: pages already on disk are skipped when a chapter is retried or the app restarts.
/// Runs while the app is alive (a long-running background session is a later step).
public actor DownloadManager {
    public static let pagesInFlight = 3

    private let db: AppDatabase
    private let runtime: SourceRuntime
    public nonisolated let root: URL
    private var workers: [SourceID: Task<Void, Never>] = [:]

    public init(db: AppDatabase, runtime: SourceRuntime, root: URL) {
        self.db = db; self.runtime = runtime; self.root = root
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        var values = URLResourceValues(); values.isExcludedFromBackup = true
        var mutableRoot = root
        try? mutableRoot.setResourceValues(values)
    }

    // MARK: Control

    public func start() async {
        try? await db.resetStuckDownloads()
        await kick()
    }

    public func enqueue(_ keys: [ItemKey]) async {
        try? await db.enqueueDownloads(keys)
        await kick()
    }

    public func retry(_ keys: [ItemKey]? = nil) async {
        try? await db.retryFailedDownloads(keys)
        await kick()
    }

    public func delete(_ keys: [ItemKey]) async {
        let paths = (try? await db.downloadPaths(keys)) ?? []
        for p in paths { try? FileManager.default.removeItem(at: root.appendingPathComponent(p, isDirectory: true)) }
        try? await db.removeDownloadRows(keys)
    }

    /// Call before removing a source: deletes its files (the database rows go with the source).
    public func deleteFiles(sourceId: SourceID) async {
        let paths = (try? await db.downloadPaths(sourceId: sourceId)) ?? []
        for p in paths { try? FileManager.default.removeItem(at: root.appendingPathComponent(p, isDirectory: true)) }
    }

    /// Local page files for a fully downloaded chapter, or nil.
    public func localPages(for chapter: ItemKey) async -> [Page]? {
        guard let info = try? await db.downloadInfo(chapter), info.state == .done, let path = info.path else { return nil }
        let dir = root.appendingPathComponent(path, isDirectory: true)
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: dir.path), !names.isEmpty else { return nil }
        let sorted = names.filter { !$0.hasPrefix(".") }.sorted()
        return sorted.enumerated().map { Page(index: $0.offset, imageURL: dir.appendingPathComponent($0.element)) }
    }

    // MARK: Workers

    private func kick() async {
        guard let sources = try? await db.queuedDownloadSources() else { return }
        for id in sources where workers[id] == nil {
            workers[id] = Task { await self.work(id) }
        }
    }

    private func work(_ id: SourceID) async {
        while let key = try? await db.claimNextDownload(sourceId: id) {
            await download(key)
        }
        workers[id] = nil
        if let queued = try? await db.queuedDownloadSources(), queued.contains(id) { await kick() }
    }

    private func download(_ key: ItemKey) async {
        do {
            let pages = try await runtime.pages(of: key)
            guard !pages.isEmpty else { throw SourceError.runtime("This chapter has no pages.") }
            let relative = "\(key.sourceId)/\(Hashing.sha256Hex(Data(key.url.utf8)).prefix(16))"
            let dir = root.appendingPathComponent(relative, isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try await db.updateDownload(key, total: pages.count, done: 0, path: relative)

            var done = 0, bytes = 0
            var index = 0
            while index < pages.count {
                let batch = Array(pages[index..<min(index + Self.pagesInFlight, pages.count)])
                let sizes = try await withThrowingTaskGroup(of: Int.self) { group -> [Int] in
                    for page in batch {
                        group.addTask { try await self.fetchPage(page, sourceId: key.sourceId, dir: dir) }
                    }
                    var out: [Int] = []
                    for try await size in group { out.append(size) }
                    return out
                }
                done += batch.count
                bytes += sizes.reduce(0, +)
                index += batch.count
                try await db.updateDownload(key, done: done, bytes: bytes)
            }
            try await db.updateDownload(key, state: .done, total: pages.count, done: pages.count, bytes: bytes, path: relative)
        } catch {
            try? await db.updateDownload(key, state: .failed)
        }
    }

    private func fetchPage(_ page: Page, sourceId: SourceID, dir: URL) async throws -> Int {
        let prefix = String(format: "%04d", page.index)
        if let existing = (try? FileManager.default.contentsOfDirectory(atPath: dir.path))?.first(where: { $0.hasPrefix(prefix + ".") }),
           let size = (try? FileManager.default.attributesOfItem(atPath: dir.appendingPathComponent(existing).path))?[.size] as? Int,
           size > 0 { return size }

        guard let request = runtime.imageGuard.request(for: page.imageURL, sourceId: sourceId, headers: page.headers) else {
            throw SourceError.domainNotAllowed(page.imageURL.host ?? page.imageURL.absoluteString)
        }
        var lastError: Error = SourceError.network("Download failed.")
        for attempt in 0..<3 {
            if attempt > 0 { try? await Task.sleep(for: .seconds(Double(attempt))) }
            do {
                let (tmp, response) = try await URLSession.shared.download(for: request)
                defer { try? FileManager.default.removeItem(at: tmp) }
                if let http = response as? HTTPURLResponse, http.statusCode >= 400 {
                    throw SourceError.network("HTTP \(http.statusCode) while downloading a page.")
                }
                let size = (try? FileManager.default.attributesOfItem(atPath: tmp.path))?[.size] as? Int ?? 0
                guard size > 0, size <= 80_000_000 else { throw SourceError.network("Unexpected page size.") }
                let dest = dir.appendingPathComponent("\(prefix).\(Self.fileExtension(response, page.imageURL))")
                try? FileManager.default.removeItem(at: dest)
                try FileManager.default.moveItem(at: tmp, to: dest)
                return size
            } catch { lastError = error }
        }
        throw lastError
    }

    private static func fileExtension(_ response: URLResponse, _ url: URL) -> String {
        switch response.mimeType {
        case "image/jpeg": return "jpg"
        case "image/png": return "png"
        case "image/webp": return "webp"
        case "image/gif": return "gif"
        case "image/avif": return "avif"
        default:
            let ext = url.pathExtension.lowercased()
            return ["jpg", "jpeg", "png", "webp", "gif", "avif"].contains(ext) ? ext : "img"
        }
    }
}
