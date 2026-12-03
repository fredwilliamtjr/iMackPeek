// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "iMackPeekBookmarks",
    platforms: [.macOS(.v13)],
    products: [.library(name: "BookmarkSyncCore", targets: ["BookmarkSyncCore"])],
    targets: [
        .target(name: "BookmarkSyncCore", path: "Core/Bookmarks", linkerSettings: [.linkedLibrary("sqlite3")]),
        .testTarget(name: "BookmarkSyncCoreTests", dependencies: ["BookmarkSyncCore"], path: "Tests/Bookmarks")
    ]
)
