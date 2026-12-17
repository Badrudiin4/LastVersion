import Foundation

/// `manifest.json` inside an extension package. Declarative only; contains no code.
public struct SourceManifest: Hashable, Codable, Sendable {
    public var id: SourceID
    public var name: String
    public var lang: String
    /// Monotonic integer; the index compares this to decide whether an update exists.
    public var version: Int
    public var kind: SourceKind
    /// Hosts the source may contact (exact host or "*.example.com"). Enforced by the Swift fetch bridge.
    public var domains: [String]
    /// Optional features: "filters", "login", "challenge", "latest", ...
    public var capabilities: [String]
    /// Script file inside the package.
    public var entry: String
    /// Host bridge API level the script was written for (Phase 2 defines level 1).
    public var minHostAPI: Int

    public init(id: SourceID, name: String, lang: String, version: Int, kind: SourceKind,
                domains: [String], capabilities: [String] = [], entry: String = "source.js",
                minHostAPI: Int = 1) {
        self.id = id; self.name = name; self.lang = lang; self.version = version; self.kind = kind
        self.domains = domains.map { $0.lowercased() }.sorted()
        self.capabilities = capabilities; self.entry = entry; self.minHostAPI = minHostAPI
    }
}
