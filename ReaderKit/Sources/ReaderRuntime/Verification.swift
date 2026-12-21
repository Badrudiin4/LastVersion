import Foundation
import ReaderCore

// MARK: - Verified sessions

/// A site the person has passed a browser check for ("Verify access"). The clearance cookie itself lives in
/// `HTTPCookieStorage.shared`; this record keeps what that cookie is tied to (the User-Agent it was earned
/// with) and when it runs out, so every later request to the site can present the same identity.
public struct VerifiedSession: Codable, Sendable, Equatable {
    /// Registrable domain, lower-case (`example.com`). Covers its subdomains too.
    public var domain: String
    public var userAgent: String
    public var verifiedAt: Date
    public var expiresAt: Date?

    public init(domain: String, userAgent: String, verifiedAt: Date = Date(), expiresAt: Date? = nil) {
        self.domain = domain; self.userAgent = userAgent; self.verifiedAt = verifiedAt; self.expiresAt = expiresAt
    }

    public var isValid: Bool { expiresAt.map { $0 > Date() } ?? true }
}

/// Where and as whom the in-app browser should open to verify a source.
public struct VerificationTarget: Sendable, Equatable {
    public var url: URL
    public var userAgent: String
    /// Registrable domain the clearance will cover.
    public var domain: String

    public init(url: URL, userAgent: String, domain: String) {
        self.url = url; self.userAgent = userAgent; self.domain = domain
    }
}

public enum VerificationStatus: Equatable, Sendable {
    case none
    case verified(until: Date?)
    case expired
}

/// Remembers verified sites and which sources are currently blocked by a browser check.
/// Thread-safe; the UI listens for `didChange`.
public final class VerificationStore: @unchecked Sendable {
    public static let shared = VerificationStore()
    public static let didChange = Notification.Name("reader.verification.didChange")

    private static let defaultsKey = "verification.sessions.v1"

    private let lock = NSLock()
    private let defaults: UserDefaults
    private var sessions: [String: VerifiedSession]
    private var pending: [SourceID: URL] = [:]

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey: Self.defaultsKey),
           let decoded = try? JSONDecoder().decode([String: VerifiedSession].self, from: data) {
            sessions = decoded
        } else {
            sessions = [:]
        }
    }

    // MARK: Sessions

    /// The unexpired session covering `host`, if any.
    public func session(forHost host: String) -> VerifiedSession? {
        let domain = Self.baseDomain(of: host)
        lock.lock(); defer { lock.unlock() }
        guard let found = sessions[domain], found.isValid else { return nil }
        return found
    }

    /// The User-Agent every request to `host` must use so the site's clearance cookie keeps working.
    public func userAgent(forHost host: String) -> String? { session(forHost: host)?.userAgent }

    public func status(forHost host: String) -> VerificationStatus {
        let domain = Self.baseDomain(of: host)
        lock.lock(); defer { lock.unlock() }
        guard let found = sessions[domain] else { return .none }
        return found.isValid ? .verified(until: found.expiresAt) : .expired
    }

    public func record(_ session: VerifiedSession) {
        lock.lock()
        sessions[session.domain] = session
        pending = pending.filter { Self.baseDomain(of: $0.value.host ?? "") != session.domain }
        saveLocked()
        lock.unlock()
        notify()
    }

    public func remove(domain: String) {
        lock.lock()
        sessions[domain] = nil
        saveLocked()
        lock.unlock()
        notify()
    }

    // MARK: Pending challenges

    public func noteChallenge(sourceId: SourceID, url: URL) {
        lock.lock()
        let changed = pending[sourceId] != url
        pending[sourceId] = url
        lock.unlock()
        if changed { notify() }
    }

    public func clearChallenge(sourceId: SourceID) {
        lock.lock()
        let had = pending.removeValue(forKey: sourceId) != nil
        lock.unlock()
        if had { notify() }
    }

    public func pendingChallenges() -> [SourceID: URL] {
        lock.lock(); defer { lock.unlock() }
        return pending
    }

    // MARK: Helpers

    private func saveLocked() {
        if let data = try? JSONEncoder().encode(sessions) { defaults.set(data, forKey: Self.defaultsKey) }
    }

    private func notify() { NotificationCenter.default.post(name: Self.didChange, object: nil) }

    /// `www.batcave.biz` -> `batcave.biz`; `a.b.example.co.uk` -> `example.co.uk`. Good enough for scoping
    /// a clearance cookie; it is not a public-suffix list.
    public static func baseDomain(of host: String) -> String {
        let clean = host.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
        let parts = clean.split(separator: ".").map(String.init)
        guard parts.count > 2 else { return clean }
        let secondLevel: Set<String> = ["co", "com", "org", "net", "ac", "gov", "edu", "or", "ne"]
        if let tld = parts.last, tld.count == 2, secondLevel.contains(parts[parts.count - 2]) {
            return parts.suffix(3).joined(separator: ".")
        }
        return parts.suffix(2).joined(separator: ".")
    }

    /// True when `host` is the domain itself or one of its subdomains.
    public static func host(_ host: String, isCoveredBy domain: String) -> Bool {
        let h = host.lowercased()
        let d = domain.lowercased()
        return h == d || h.hasSuffix("." + d)
    }
}

// MARK: - Detecting a browser check

public enum ChallengeDetector {
    private static let pageMarkers = [
        "just a moment", "cf-browser-verification", "challenge-platform", "_cf_chl_opt", "cf-chl-", "cf_chl",
        "attention required! | cloudflare", "checking your browser", "enable javascript and cookies to continue",
        "verify you are human", "ddos-guard", "sucuri website firewall",
    ]

    /// True when an HTTP response is a "checking your browser" page rather than the content that was asked for.
    /// `headers` must have lower-cased names (as `HTTPResult` provides).
    public static func isChallenge(status: Int, headers: [String: String], body: String) -> Bool {
        if headers["cf-mitigated"]?.lowercased() == "challenge" { return true }
        guard status == 403 || status == 503 else { return false }
        let head = String(body.prefix(6000)).lowercased()
        if pageMarkers.contains(where: { head.contains($0) }) { return true }
        let server = (headers["server"] ?? "").lowercased()
        return server.contains("cloudflare") && head.contains("cloudflare")
    }

    /// For text that was read out of a loaded page (title + first words): does it still show the check?
    public static func looksLikeChallengePage(_ text: String) -> Bool {
        let lower = text.lowercased()
        return pageMarkers.contains { lower.contains($0) }
    }

    /// Paperback sources report a blocked request as a plain error message
    /// ("CLOUDFLARE BYPASS ERROR: Please go to the homepage of ... and press the cloud icon.").
    public static func looksLikeChallengeMessage(_ message: String) -> Bool {
        let lower = message.lowercased()
        return lower.contains("cloudflare") || lower.contains("browser check") || lower.contains("cf_clearance")
    }
}

// MARK: - Carrying a challenge across the JavaScript bridge

/// Errors thrown by `host.fetch` reach the script as a message string. A challenge is tagged with a marker
/// so it can be turned back into `SourceError.challengeRequired` on the way out, even if the script wraps
/// the message in its own text.
enum JSChallenge {
    static let marker = "reader.challenge:"

    static func message(for url: URL) -> String {
        "The site is showing a browser check. \(marker)\(url.absoluteString)"
    }

    static func url(in text: String) -> URL? {
        guard let range = text.range(of: marker) else { return nil }
        let rest = text[range.upperBound...]
        let token = rest.prefix(while: { !$0.isWhitespace && $0 != "\"" && $0 != "'" && $0 != ")" })
        guard let url = URL(string: String(token)), url.scheme == "https", url.host != nil else { return nil }
        return url
    }
}
