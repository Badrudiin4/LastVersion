// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "ReaderKit",
    platforms: [.iOS(.v17), .macOS(.v14)],   // macOS so `swift test` runs on a Mac/CI without a simulator
    products: [
        .library(name: "ReaderCore", targets: ["ReaderCore"]),
        .library(name: "ReaderPersistence", targets: ["ReaderPersistence"]),
    ],
    dependencies: [
        .package(url: "https://github.com/groue/GRDB.swift.git", from: "6.29.0"),
    ],
    targets: [
        // Pure domain types. Imports Foundation only.
        .target(name: "ReaderCore"),
        // The only target that imports GRDB.
        .target(name: "ReaderPersistence",
                dependencies: ["ReaderCore", .product(name: "GRDB", package: "GRDB.swift")]),
        .testTarget(name: "ReaderCoreTests", dependencies: ["ReaderCore"]),
        .testTarget(name: "ReaderPersistenceTests", dependencies: ["ReaderPersistence", "ReaderCore"]),
    ]
)
