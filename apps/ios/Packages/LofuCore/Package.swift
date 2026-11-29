// swift-tools-version: 6.0
import PackageDescription

// lofu's business logic: models, the API client, the SQLite store and sync,
// and the ports of packages/shared (URL keys, share-text links, highlight
// anchoring). No SwiftUI or UIKit here, so `swift test` runs it on the Mac
// and the macOS app can share it.
let package = Package(
  name: "LofuCore",
  platforms: [.iOS(.v17), .macOS(.v14)],
  products: [.library(name: "LofuCore", targets: ["LofuCore"])],
  targets: [
    .target(name: "LofuCore", linkerSettings: [.linkedLibrary("sqlite3")]),
    .testTarget(name: "LofuCoreTests", dependencies: ["LofuCore"]),
  ]
)
