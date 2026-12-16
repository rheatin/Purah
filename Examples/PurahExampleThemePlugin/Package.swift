// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "PurahExampleThemePlugin",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(
            name: "PurahExampleThemePlugin",
            type: .dynamic,
            targets: ["PurahExampleThemePlugin"]
        )
    ],
    targets: [
        .target(
            name: "PurahExampleThemePlugin",
            dependencies: []
        )
    ]
)
