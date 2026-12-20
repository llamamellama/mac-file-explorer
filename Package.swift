// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "MacFileExplorer",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "MacFileExplorer", targets: ["MacFileExplorer"]),
    ],
    targets: [
        // Fast directory listing with getattrlistbulk(2).
        .target(name: "CFileScan"),
        // Index, search engine, file-system watcher. No UI code.
        .target(name: "ExplorerCore", dependencies: ["CFileScan"]),
        // The SwiftUI + AppKit app.
        .executableTarget(name: "MacFileExplorer", dependencies: ["ExplorerCore"]),
        // Command-line search and benchmarks: `swift run mfe search report`.
        .executableTarget(name: "mfe", dependencies: ["ExplorerCore"]),
        .testTarget(name: "ExplorerCoreTests", dependencies: ["ExplorerCore"]),
    ],
    swiftLanguageModes: [.v5]
)
