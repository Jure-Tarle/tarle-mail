// swift-tools-version: 6.4
import PackageDescription

// Dependency edges follow plans/03-gemeinsame-architektur.md section 4.
// Edges only point downwards; only TMDesign and TMFeatures may import SwiftUI.
let grdb: Target.Dependency = .product(name: "GRDB", package: "GRDB.swift")
let swiftSoup: Target.Dependency = .product(name: "SwiftSoup", package: "SwiftSoup")

let modules: [(name: String, dependencies: [Target.Dependency])] = [
    ("TMModel", []),
    ("TMNetworking", ["TMModel"]),
    ("TMAuth", ["TMNetworking"]),
    ("TMJMAP", ["TMNetworking"]),
    ("TMServerAPI", ["TMNetworking"]),
    ("TMStore", ["TMModel", grdb]),
    ("TMSync", ["TMJMAP", "TMStore", "TMServerAPI"]),
    ("TMMailContent", ["TMModel", swiftSoup]),
    ("TMPush", ["TMNetworking"]),
    ("TMFeatures", ["TMModel", "TMNetworking", "TMAuth", "TMJMAP", "TMServerAPI", "TMStore", "TMSync", "TMMailContent", "TMPush"]),
    ("TMDesign", ["TMModel"]),
    ("TMTestSupport", ["TMModel", "TMNetworking", "TMAuth", "TMJMAP", "TMServerAPI", "TMStore", "TMSync", "TMMailContent", "TMPush", "TMFeatures", "TMDesign"]),
]

// Non-Swift helper files kept next to tests.
let testExcludes: [String: [String]] = ["TMPush": ["make-vector.mjs"]]

let strict: [SwiftSetting] = [.treatAllWarnings(as: .error)]

let package = Package(
    name: "TarleMailKit",
    platforms: [.macOS(.v27), .iOS(.v27)],
    products: modules.map { .library(name: $0.name, targets: [$0.name]) },
    dependencies: [
        .package(url: "https://github.com/groue/GRDB.swift.git", exact: "7.12.0"),
        .package(url: "https://github.com/scinfu/SwiftSoup.git", exact: "2.14.4"),
    ],
    targets: modules.flatMap { module -> [Target] in
        [
            .target(name: module.name, dependencies: module.dependencies, swiftSettings: strict),
            .testTarget(name: "\(module.name)Tests", dependencies: [.target(name: module.name)], exclude: testExcludes[module.name] ?? [], swiftSettings: strict),
        ]
    },
    swiftLanguageModes: [.v6]
)
