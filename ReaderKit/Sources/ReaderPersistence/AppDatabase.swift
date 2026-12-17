import Foundation
import GRDB
import ReaderCore

/// Owns the SQLite connection pool and runs migrations before anyone can use it.
public final class AppDatabase: @unchecked Sendable {
    public let writer: any DatabaseWriter
    public var reader: any DatabaseReader { writer }

    public init(_ writer: any DatabaseWriter) throws {
        self.writer = writer
        try Self.migrator.migrate(writer)
    }

    /// On-device database. WAL mode (DatabasePool) lets background download/update writes
    /// proceed while the UI reads.
    public static func open(directory: URL) throws -> AppDatabase {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        #if os(iOS)
        // Background tasks may fire while the device is locked; this level is readable after first unlock.
        try FileManager.default.setAttributes(
            [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
            ofItemAtPath: directory.path)
        #endif
        var config = Configuration()
        config.foreignKeysEnabled = true   // GRDB default; stated because cascade deletes depend on it
        let pool = try DatabasePool(path: directory.appendingPathComponent("reader.sqlite").path,
                                    configuration: config)
        return try AppDatabase(pool)
    }

    public static func inMemory() throws -> AppDatabase {
        try AppDatabase(try DatabaseQueue())
    }
}
