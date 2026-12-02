// swift-tools-version: 6.0
import PackageDescription

/// lofu's business logic, shared by the macOS app (and later iOS): models, the
/// API client, the SQLite mirror with its outbox, sync, the offline article
/// cache and the ports of `packages/shared`. No SwiftUI or AppKit here.
let package = Package(
  name: "LofuCore",
  platforms: [.macOS(.v15), .iOS(.v18)],
  products: [.library(name: "LofuCore", targets: ["LofuCore"])],
  targets: [
    .target(
      name: "LofuCore",
      linkerSettings: [.linkedLibrary("sqlite3")]
    ),
    .testTarget(name: "LofuCoreTests", dependencies: ["LofuCore"]),
  ]
)
