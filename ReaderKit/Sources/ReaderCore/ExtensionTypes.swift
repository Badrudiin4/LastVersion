import Foundation

/// What an extension package does. A package may declare several types.
public enum ExtensionType: String, Codable, Sendable, CaseIterable, Hashable {
    case sourceProvider       // supplies catalogs, chapters and page images
    case metadataProvider     // enriches series (ratings, synopsis, genres)
    case readerEnhancement    // declarative image operations / panel hints for the reader
    case downloadManager      // influences download naming, selection and events (the app performs transfers)
    case authSync             // account login + progress sync with an external service

    public var title: String {
        switch self {
        case .sourceProvider: return "Source provider"
        case .metadataProvider: return "Metadata provider"
        case .readerEnhancement: return "Reader enhancement"
        case .downloadManager: return "Download manager"
        case .authSync: return "Account & sync"
        }
    }

    public var summary: String {
        switch self {
        case .sourceProvider: return "Lists series, chapters and pages from a website."
        case .metadataProvider: return "Adds ratings, descriptions and genres from another service."
        case .readerEnhancement: return "Adjusts how pages are displayed (crop, sharpen, split spreads)."
        case .downloadManager: return "Customises file names and which chapters are downloaded."
        case .authSync: return "Signs in to a service and syncs your reading progress."
        }
    }

    /// Permissions an extension of this type is allowed to request. Anything else fails manifest validation.
    public var allowedPermissions: Set<ExtensionPermission> {
        switch self {
        case .sourceProvider: return [.network, .cookies, .scopedStorage, .credentials]
        case .metadataProvider: return [.network, .scopedStorage, .readLibrary]
        case .readerEnhancement: return [.scopedStorage, .imagePipeline]
        case .downloadManager: return [.scopedStorage, .downloadQueue]
        case .authSync: return [.network, .credentials, .scopedStorage, .readLibrary, .writeProgress]
        }
    }
}

/// Capabilities the host can lend to an extension. Requested in the manifest, approved by the user,
/// enforced by the host bridge. Nothing is available unless both are true.
public enum ExtensionPermission: String, Codable, Sendable, CaseIterable, Hashable {
    case network          // HTTP(S) to the manifest's declared domains only
    case cookies          // read/write cookies for the declared domains
    case scopedStorage    // private key-value store and temp directory for this extension
    case credentials      // keychain-backed secrets scoped to this extension
    case readLibrary      // read-only titles and progress of the user's library
    case writeProgress    // report reading progress to the host / external service
    case imagePipeline    // declarative image operations on pages (no raw pixel access)
    case downloadQueue    // observe and influence the download queue

    public var title: String {
        switch self {
        case .network: return "Network access"
        case .cookies: return "Cookies"
        case .scopedStorage: return "Private storage"
        case .credentials: return "Stored credentials"
        case .readLibrary: return "Read your library"
        case .writeProgress: return "Update reading progress"
        case .imagePipeline: return "Adjust page images"
        case .downloadQueue: return "Download queue"
        }
    }

    public var detail: String {
        switch self {
        case .network: return "Can contact only the websites listed below."
        case .cookies: return "Can read and set cookies for those websites, for logins and site checks."
        case .scopedStorage: return "Can keep small settings and temporary files that no other extension can see."
        case .credentials: return "Can save and read a sign-in secret in the keychain, visible only to this extension."
        case .readLibrary: return "Can see titles and progress in your library. Cannot change them."
        case .writeProgress: return "Can send your reading progress to an external service."
        case .imagePipeline: return "Can ask the reader to crop, sharpen or split pages. Never sees raw image data."
        case .downloadQueue: return "Can see queued downloads and choose file names."
        }
    }

    public var icon: String {
        switch self {
        case .network: return "network"
        case .cookies: return "birthday.cake"
        case .scopedStorage: return "internaldrive"
        case .credentials: return "key"
        case .readLibrary: return "books.vertical"
        case .writeProgress: return "arrow.triangle.2.circlepath"
        case .imagePipeline: return "wand.and.stars"
        case .downloadQueue: return "arrow.down.circle"
        }
    }

    /// Highlighted in the approval sheet.
    public var isSensitive: Bool {
        switch self {
        case .cookies, .credentials, .readLibrary, .writeProgress: return true
        default: return false
        }
    }
}

/// Pure decision logic for the host bridge: "may this extension do X right now?".
public struct PermissionPolicy: Sendable {
    public let manifest: SourceManifest
    public let granted: Set<ExtensionPermission>

    public init(manifest: SourceManifest, granted: Set<ExtensionPermission>) {
        self.manifest = manifest
        self.granted = granted
    }

    /// Declared by the manifest, approved by the user, and permitted for at least one declared type.
    public func allows(_ permission: ExtensionPermission) -> Bool {
        guard manifest.permissions.contains(permission), granted.contains(permission) else { return false }
        return manifest.types.contains { $0.allowedPermissions.contains(permission) }
    }

    public func allowsNetwork(to host: String) -> Bool {
        allows(.network) && Self.matches(host: host, patterns: manifest.domains)
    }

    public func allowsCookies(for host: String) -> Bool {
        allows(.cookies) && Self.matches(host: host, patterns: manifest.domains)
    }

    /// Exact host, or `*.example.com` (matches example.com and any subdomain).
    public static func matches(host: String, patterns: [String]) -> Bool {
        let h = host.lowercased()
        for pattern in patterns {
            if pattern == "*" {
                if !isLocalOrLiteralIP(h) { return true }       // any public host, never IPs or local names
            } else if pattern.hasPrefix("*.") {
                let base = String(pattern.dropFirst(2))
                if h == base || h.hasSuffix("." + base) { return true }
            } else if h == pattern {
                return true
            }
        }
        return false
    }

    static func isLocalOrLiteralIP(_ host: String) -> Bool {
        if host == "localhost" || host.hasSuffix(".local") || host.hasSuffix(".localhost") || host.hasSuffix(".internal") { return true }
        if host.contains(":") { return true }                               // IPv6 literal
        return !host.isEmpty && host.allSatisfy { $0.isNumber || $0 == "." } // IPv4 literal
    }
}
