import Foundation
import ReaderCore

/// A single-file extension package: `manifest` plus the script text. The whole file is what gets hashed
/// (and signed), so manifest and script cannot be swapped independently.
public struct ExtensionPackage: Codable, Sendable {
    public var manifest: SourceManifest
    public var script: String
    public init(manifest: SourceManifest, script: String) { self.manifest = manifest; self.script = script }
}

/// Where installed packages live on disk: `<root>/<id>/package.json`.
public struct ExtensionFiles: Sendable {
    public let root: URL
    public init(root: URL) { self.root = root }

    private func directory(_ id: String) -> URL { root.appendingPathComponent(id, isDirectory: true) }
    private func packageURL(_ id: String) -> URL { directory(id).appendingPathComponent("package.json") }
    private func stagingURL(_ id: String) -> URL { directory(id).appendingPathComponent("package.json.staging") }

    public func readPackage(_ id: String) throws -> Data {
        do { return try Data(contentsOf: packageURL(id)) }
        catch { throw SourceError.runtime("The extension's files are missing. Reinstall it.") }
    }

    func stage(_ data: Data, id: String) throws {
        try FileManager.default.createDirectory(at: directory(id), withIntermediateDirectories: true)
        try data.write(to: stagingURL(id), options: .atomic)
    }

    func commit(id: String) throws {
        let fm = FileManager.default
        if fm.fileExists(atPath: packageURL(id).path) { try fm.removeItem(at: packageURL(id)) }
        try fm.moveItem(at: stagingURL(id), to: packageURL(id))
    }

    func discardStaged(id: String) { try? FileManager.default.removeItem(at: stagingURL(id)) }

    /// Deletes package folders that no installed source refers to (e.g. after removing an unsupported format).
    public func prune(keeping ids: Set<String>) {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: root.path) else { return }
        for name in names where !ids.contains(name) && !name.hasPrefix(".") {
            try? FileManager.default.removeItem(at: root.appendingPathComponent(name, isDirectory: true))
        }
    }

    public func remove(_ id: String) { try? FileManager.default.removeItem(at: directory(id)) }
}
