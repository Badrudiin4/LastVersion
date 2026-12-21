import Foundation
import ReaderCore

/// Synchronous answer to "may this image be fetched for this source, and with which headers?"
/// Filled when a source is loaded; read from the UI thread, so it is lock-based rather than an actor.
public final class ImageGuard: @unchecked Sendable {
    private struct Entry { let policy: PermissionPolicy; let headers: [String: String] }
    private let lock = NSLock()
    private var entries: [SourceID: Entry] = [:]

    func set(_ id: SourceID, policy: PermissionPolicy, headers: [String: String]) {
        lock.lock(); entries[id] = Entry(policy: policy, headers: headers); lock.unlock()
    }

    func remove(_ id: SourceID) { lock.lock(); entries[id] = nil; lock.unlock() }

    /// nil means blocked: unknown/disabled source, non-https, or a host the extension never declared.
    public func request(for url: URL, sourceId: SourceID, headers extra: [String: String] = [:]) -> URLRequest? {
        lock.lock(); let entry = entries[sourceId]; lock.unlock()
        guard let entry, url.scheme == "https", let host = url.host, entry.policy.allowsNetwork(to: host) else { return nil }
        var request = URLRequest(url: url, cachePolicy: .returnCacheDataElseLoad, timeoutInterval: 30)
        request.setValue(URLSessionHTTPClient.userAgent, forHTTPHeaderField: "User-Agent")
        for (name, value) in entry.headers { request.setValue(value, forHTTPHeaderField: name) }
        for (name, value) in extra { request.setValue(value, forHTTPHeaderField: name) }
        if let verified = VerificationStore.shared.userAgent(forHost: host) {
            request.setValue(verified, forHTTPHeaderField: "User-Agent")   // must match the verified browser identity
        }
        return request
    }
}
