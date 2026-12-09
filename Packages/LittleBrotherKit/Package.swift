// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "LittleBrotherKit",
    defaultLocalization: "de",
    platforms: [.iOS("26.5"), .macOS(.v26)],
    products: [
        .library(name: "LBDomain", targets: ["LBDomain"]),
        .library(name: "LBData", targets: ["LBData"]),
        .library(name: "LBAppCore", targets: ["LBAppCore"]),
        .library(name: "LBLiveActivity", targets: ["LBLiveActivity"]),
    ],
    dependencies: [
        .package(url: "https://github.com/groue/GRDB.swift.git", exact: "7.11.1"),
    ],
    targets: [
        // Fachlicher Kern: nur Foundation, kein SwiftUI/MapKit/GRDB/CoreLocation.
        .target(
            name: "LBDomain",
            resources: [.process("Resources")]
        ),
        // Pack-Verifikation, -Installation und SQLite/R-Tree-Abfragen.
        .target(
            name: "LBData",
            dependencies: ["LBDomain", .product(name: "GRDB", package: "GRDB.swift")]
        ),
        // Vertrag der Live Activity (App und Widget-Extension); ohne Abhängigkeiten, damit die
        // Extension klein bleibt.
        .target(name: "LBLiveActivity"),
        // Feature-Modelle, Warn-Engine und Service-Protokolle; plattformneutral testbar.
        .target(name: "LBAppCore", dependencies: ["LBDomain", "LBData", "LBLiveActivity"]),
        .testTarget(name: "LBDomainTests", dependencies: ["LBDomain"]),
        .testTarget(name: "LBDataTests", dependencies: ["LBData"]),
        .testTarget(name: "LBAppCoreTests", dependencies: ["LBAppCore"]),
    ],
    swiftLanguageModes: [.v6]
)
