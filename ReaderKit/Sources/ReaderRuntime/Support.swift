import Foundation
import CryptoKit

enum Hashing {
    static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

/// Spaces out requests per source so a scraper cannot hammer a site.
actor RateLimiter {
    private var nextSlot: [String: Date] = [:]
    private let minInterval: TimeInterval

    init(minInterval: TimeInterval) { self.minInterval = minInterval }

    func wait(for id: String) async {
        let now = Date()
        let slot = max(nextSlot[id] ?? now, now)
        nextSlot[id] = slot.addingTimeInterval(minInterval)
        let delay = slot.timeIntervalSince(now)
        if delay > 0 { try? await Task.sleep(for: .seconds(delay)) }
    }
}

final class Once: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false
    func take() -> Bool {
        lock.lock(); defer { lock.unlock() }
        if done { return false }
        done = true
        return true
    }
}
