// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "ReaderKit",
    platforms: [.iOS(.v17), .macOS(.v14)],   // macOS so `swift test` runs on a Mac/CI without a simulator
    products: [
        .library(name: "ReaderCore", targets: ["ReaderCore"]),
        .library(name: "ReaderPersistence", targets: ["ReaderPersistence"]),
        .library(name: "ReaderRuntime", targets: ["ReaderRuntime"]),
    ],
    dependencies: [
        .package(url: "https://github.com/groue/GRDB.swift.git", from: "6.29.0"),
        .package(url: "https://github.com/scinfu/SwiftSoup.git", from: "2.6.0"),
    ],
    targets: [
        // Pure domain types. Imports Foundation only.
        .target(name: "ReaderCore"),
        // The only target that imports GRDB.
        .target(name: "ReaderPersistence",
                dependencies: ["ReaderCore", .product(name: "GRDB", package: "GRDB.swift")]),
        // Extension engine: JavaScriptCore host, networking, repository install. The only target that
        // imports JavaScriptCore and SwiftSoup.
        .target(name: "ReaderRuntime",
                dependencies: ["ReaderCore", "ReaderPersistence",
                               .product(name: "SwiftSoup", package: "SwiftSoup")]),
        .testTarget(name: "ReaderCoreTests", dependencies: ["ReaderCore"]),
        .testTarget(name: "ReaderPersistenceTests", dependencies: ["ReaderPersistence", "ReaderCore"]),
        .testTarget(name: "ReaderRuntimeTests",
                    dependencies: ["ReaderRuntime", "ReaderPersistence", "ReaderCore"]),
    ]
)
