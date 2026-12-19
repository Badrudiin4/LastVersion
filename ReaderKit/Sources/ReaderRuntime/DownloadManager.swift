import Foundation
import Network
import ReaderCore
import ReaderPersistence

public struct DownloadSettings: Codable, Equatable, Sendable {
    /// Pages fetched in parallel per chapter (1...6).
    public var pagesInFlight = 3
    public var wifiOnly = false
    /// Remove a downloaded chapter once it has been read to the end and the reader is closed.
    public var deleteAfterReading = false
    /// 0 = no limit. When exceeded, chapters you have already read are removed, oldest first.
    public var storageLimitMB = 0
    public var notifyWhenDone = true
    public init() {}
}

/// Downloads chapter pages to disk, one chapter at a time per source. Resumable: pages already on disk are
/// skipped when a chapter is retried or the app restarts. Runs while the app is alive (the app asks iOS for
/// extra background time while the queue is busy).
public actor DownloadManager {
    public typealias PageLoader = @Sendable (URLRequest) async throws -> (URL, URLResponse)

    private let db: AppDatabase
    private let runtime: SourceRuntime
    private let loader: PageLoader
    public nonisolated let root: URL

    private var settings = DownloadSettings()
    private var paused: Bool
    private var unmetered = true
    private var monitor: NWPathMonitor?
    private var workers: [SourceID: Task<Void, Never>] = [:]
    private var completedSinceIdle = 0
    private var idleHandler: (@Sendable (_ completed: Int, _ shouldNotify: Bool) -> Void)?

    public init(db: AppDatabase, runtime: SourceRuntime, root: URL,
                loader: @escaping PageLoader = { try await URLSession.shared.download(for: $0) }) {
        self.db = db; self.runtime = runtime; self.root = root; self.loader = loader
        self.paused = UserDefaults.standard.bool(forKey: "downloads.paused")
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        var values = URLResourceValues(); values.isExcludedFromBackup = true
        var mutableRoot = root
        try? mutableRoot.setResourceValues(values)
    }

    // MARK: Control

    public func start() async {
        try? await db.resetStuckDownloads()
        if monitor == nil {
            let m = NWPathMonitor()
            m.pathUpdateHandler = { [weak self] path in
                let free = !path.isExpensive
                Task { await self?.networkChanged(unmetered: free) }
            }
            m.start(queue: DispatchQueue(label: "reader.downloads.path"))
            monitor = m
        }
        await kick()
    }

    public func apply(_ new: DownloadSettings) async {
        settings = new
        await kick()
    }

    public func setPaused(_ value: Bool) async {
        paused = value
        UserDefaults.standard.set(value, forKey: "downloads.paused")
        if !value { await kick() }
    }

    public func isPaused() -> Bool { paused }

    public func setIdleHandler(_ handler: @escaping @Sendable (_ completed: Int, _ shouldNotify: Bool) -> Void) {
        idleHandler = handler
    }

    /// True while something is queued or running and the queue is allowed to run.
    public func hasWork() async -> Bool {
        guard canRun else { return false }
        if !workers.isEmpty { return true }
        return (try? await db.hasActiveDownloads()) ?? false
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

    public func deleteAll() async {
        let keys = ((try? await db.downloadRows()) ?? []).map(\.key)
        await delete(keys)
    }

    /// Removes every downloaded chapter that has been read. Returns how many were removed.
    @discardableResult
    public func clearRead() async -> Int {
        let read = (try? await db.readDownloads()) ?? []
        await delete(read.map(\.key))
        return read.count
    }

    /// Removes read chapters, oldest first, until the downloads fit in `limitBytes`. Unread chapters are never touched.
    @discardableResult
    public func evictRead(toFit limitBytes: Int) async -> Int {
        var total = (try? await db.downloadedBytes()) ?? 0
        guard total > limitBytes else { return 0 }
        var removed = 0
        for candidate in (try? await db.readDownloads()) ?? [] {
            if total <= limitBytes { break }
            await delete([candidate.key])
            total -= candidate.bytes
            removed += 1
        }
        return removed
    }

    /// Called by the reader when it closes a chapter.
    public func chapterClosed(_ key: ItemKey, finished: Bool) async {
        guard settings.deleteAfterReading, finished,
              let info = try? await db.downloadInfo(key), info.state == .done else { return }
        await delete([key])
    }

    /// Local page files for a fully downloaded chapter, or nil.
    public func localPages(for chapter: ItemKey) async -> [Page]? {
        guard let info = try? await db.downloadInfo(chapter), info.state == .done, let path = info.path else { return nil }
        let dir = root.appendingPathComponent(path, isDirectory: true)
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: dir.path), !names.isEmpty else { return nil }
        let sorted = names.filter { !$0.hasPrefix(".") }.sorted()
        return sorted.enumerated().map { Page(index: $0.offset, imageURL: dir.appendingPathComponent($0.element)) }
    }

    /// Call before removing a source: deletes its files (the database rows go with the source).
    public func deleteFiles(sourceId: SourceID) async {
        let paths = (try? await db.downloadPaths(sourceId: sourceId)) ?? []
        for p in paths { try? FileManager.default.removeItem(at: root.appendingPathComponent(p, isDirectory: true)) }
    }

    // MARK: Queue

    private var canRun: Bool { !paused && (!settings.wifiOnly || unmetered) }

    private func networkChanged(unmetered free: Bool) async {
        unmetered = free
        if canRun { await kick() }
    }

    private func kick() async {
        guard canRun, let sources = try? await db.queuedDownloadSources() else { return }
        for id in sources where workers[id] == nil {
            workers[id] = Task { await self.work(id) }
        }
    }

    private func work(_ id: SourceID) async {
        while canRun, let key = try? await db.claimNextDownload(sourceId: id) {
            await download(key)
        }
        workers[id] = nil
        if canRun, let queued = try? await db.queuedDownloadSources(), queued.contains(id) { await kick() }
        if workers.isEmpty { finishIdle() }
    }

    private func finishIdle() {
        let completed = completedSinceIdle
        completedSinceIdle = 0
        idleHandler?(completed, completed > 0 && settings.notifyWhenDone)
    }

    private func download(_ key: ItemKey) async {
        do {
            let pages = try await runtime.pages(of: key)
            guard !pages.isEmpty else { throw SourceError.runtime("This chapter has no pages.") }
            let relative = "\(key.sourceId)/\(Hashing.sha256Hex(Data(key.url.utf8)).prefix(16))"
            let dir = root.appendingPathComponent(relative, isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try await db.updateDownload(key, total: pages.count, done: 0, path: relative)

            let width = max(1, min(settings.pagesInFlight, 6))
            var done = 0, bytes = 0, index = 0
            while index < pages.count {
                if !canRun {                                   // paused or off Wi-Fi mid-chapter: finish later
                    try await db.updateDownload(key, state: .queued, done: done, bytes: bytes)
                    return
                }
                let batch = Array(pages[index..<min(index + width, pages.count)])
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
            completedSinceIdle += 1
            if settings.storageLimitMB > 0 { await evictRead(toFit: settings.storageLimitMB * 1_000_000) }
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
                let (tmp, response) = try await loader(request)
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
