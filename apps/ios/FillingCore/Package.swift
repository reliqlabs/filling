// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "FillingCore",
    platforms: [.iOS("16.4")],
    products: [.library(name: "FillingCore", targets: ["FillingCore"])],
    targets: [
        .binaryTarget(name: "FillingFFI", path: "FillingFFI.xcframework"),
        .target(
            name: "FillingCore",
            dependencies: ["FillingFFI"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
    ]
)
