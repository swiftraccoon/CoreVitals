// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "CoreVitalsKit",
    platforms: [.iOS(.v18), .macOS(.v14)],
    products: [
        .library(name: "CoreVitalsKit", targets: ["CoreVitalsKit"])
    ],
    targets: [
        .target(name: "CoreVitalsKit"),
        .testTarget(name: "CoreVitalsKitTests", dependencies: ["CoreVitalsKit"])
    ]
)
