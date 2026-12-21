import Foundation

/// How an extension's script is executed.
public enum SourceEngine: String, Codable, Sendable {
    /// This app's own contract (`docs/reader-extension.d.ts`): request/parse pairs, sites declared up front.
    case native
    /// Paperback 0.8 source bundles (`App.create*` factories, cheerio, a request manager), run through a
    /// compatibility layer. They fetch from sites nobody can list in advance, so they may declare `"*"`
    /// (any public https host).
    case paperback
}

/// `manifest.json` inside an extension package. Declarative only; contains no code.
public struct SourceManifest: Hashable, Codable, Sendable {
    public var id: SourceID
    public var name: String
    public var lang: String
    /// Monotonic integer; the index compares this to decide whether an update exists.
    public var version: Int
    /// Default library section for a source provider. The user can reassign it after install.
    public var kind: SourceKind
    /// Hosts the extension may contact (exact host or "*.example.com"). Enforced by the Swift fetch bridge.
    public var domains: [String]
    /// Optional features inside a type: "filters", "login", "challenge", "latest", ...
    public var capabilities: [String]
    /// Script file inside the package.
    public var entry: String
    /// Host bridge API level the script was written for.
    public var minHostAPI: Int
    public var types: [ExtensionType]
    public var permissions: [ExtensionPermission]
    public var author: String?
    public var homepage: String?
    public var engine: SourceEngine

    public init(id: SourceID, name: String, lang: String, version: Int, kind: SourceKind,
                domains: [String], capabilities: [String] = [], entry: String = "source.js",
                minHostAPI: Int = 1, types: [ExtensionType] = [.sourceProvider],
                permissions: [ExtensionPermission]? = nil, author: String? = nil, homepage: String? = nil,
                engine: SourceEngine = .native) {
        self.id = id; self.name = name; self.lang = lang; self.version = version; self.kind = kind
        self.domains = domains.map { $0.lowercased() }.sorted()
        self.capabilities = capabilities; self.entry = entry; self.minHostAPI = minHostAPI
        self.types = types
        self.permissions = Self.normalized(permissions ?? (domains.isEmpty ? [] : [.network]))
        self.author = author; self.homepage = homepage; self.engine = engine
    }

    enum CodingKeys: String, CodingKey {
        case id, name, lang, version, kind, domains, capabilities, entry, minHostAPI
        case types, permissions, author, homepage, engine
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let domains = try c.decodeIfPresent([String].self, forKey: .domains) ?? []
        self.init(
            id: try c.decode(String.self, forKey: .id),
            name: try c.decode(String.self, forKey: .name),
            lang: try c.decode(String.self, forKey: .lang),
            version: try c.decode(Int.self, forKey: .version),
            kind: try c.decode(SourceKind.self, forKey: .kind),
            domains: domains,
            capabilities: try c.decodeIfPresent([String].self, forKey: .capabilities) ?? [],
            entry: try c.decodeIfPresent(String.self, forKey: .entry) ?? "source.js",
            minHostAPI: try c.decodeIfPresent(Int.self, forKey: .minHostAPI) ?? 1,
            types: try c.decodeIfPresent([ExtensionType].self, forKey: .types) ?? [.sourceProvider],
            permissions: try c.decodeIfPresent([ExtensionPermission].self, forKey: .permissions),
            author: try c.decodeIfPresent(String.self, forKey: .author),
            homepage: try c.decodeIfPresent(String.self, forKey: .homepage),
            engine: try c.decodeIfPresent(SourceEngine.self, forKey: .engine) ?? .native)
    }

    private static func normalized(_ p: [ExtensionPermission]) -> [ExtensionPermission] {
        Array(Set(p)).sorted { $0.rawValue < $1.rawValue }
    }

    /// Human-readable problems; empty means the manifest may be installed.
    public func validate() -> [String] {
        var issues: [String] = []
        if id.range(of: "^[a-z0-9][a-z0-9._-]{0,63}$", options: .regularExpression) == nil {
            issues.append("id must be 1-64 characters of a-z, 0-9, '.', '_' or '-'")
        }
        if name.trimmingCharacters(in: .whitespaces).isEmpty { issues.append("name is empty") }
        if types.isEmpty { issues.append("at least one extension type is required") }
        if minHostAPI < 1 { issues.append("minHostAPI must be 1 or higher") }
        if entry.contains("/") || entry.contains("..") { issues.append("entry must be a file name inside the package") }

        let allowed = types.reduce(into: Set<ExtensionPermission>()) { $0.formUnion($1.allowedPermissions) }
        for p in permissions where !allowed.contains(p) {
            issues.append("permission '\(p.rawValue)' is not allowed for the declared types")
        }
        if (permissions.contains(.network) || permissions.contains(.cookies)) && domains.isEmpty {
            issues.append("network and cookie access require at least one declared domain")
        }
        if !permissions.contains(.network) && !domains.isEmpty {
            issues.append("domains are declared but the network permission is not requested")
        }
        for d in domains {
            if d == "*" && engine != .native { continue }     // any public https host; IPs and local names stay blocked
            if let problem = Self.domainProblem(d) { issues.append(problem) }
        }
        if engine != .native {
            if types != [.sourceProvider] { issues.append("compatibility extensions can only be source providers") }
            if Set(permissions) != [.network] { issues.append("compatibility extensions may only request network access") }
        }
        return issues
    }

    static func domainProblem(_ domain: String) -> String? {
        var host = domain
        if host.hasPrefix("*.") { host = String(host.dropFirst(2)) }
        if host.contains("/") || host.contains(":") || host.contains(" ") || host.contains("*") {
            return "'\(domain)' must be a bare host name"
        }
        if !host.contains(".") { return "'\(domain)' is too broad" }
        if host.hasSuffix(".local") || host.hasSuffix(".internal") || host.hasSuffix(".localhost") {
            return "'\(domain)' points at a local network name"
        }
        if host.allSatisfy({ $0.isNumber || $0 == "." }) { return "'\(domain)': IP addresses are not allowed" }
        return nil
    }
}
