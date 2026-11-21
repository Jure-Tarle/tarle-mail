// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "TarleMailKit",
    platforms: [.iOS("18.0"), .macOS("15.0")],
    products: [.library(name: "TarleMailKit", targets: ["TarleMailKit"])],
    targets: [
        .target(name: "TarleMailKit"),
        .testTarget(name: "TarleMailKitTests", dependencies: ["TarleMailKit"])
    ]
)