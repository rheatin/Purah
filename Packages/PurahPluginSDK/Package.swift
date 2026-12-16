// swift-tools-version: 6.0
import PackageDescription

/// Zero-dependency versioned SwiftPM SDK for Project Purah Track 2 plugins
/// (`PurahPluginSDK`) and Track 2 custom theme surface renderers (`PurahThemeSDK`).
let package = Package(
    name: "PurahPluginSDK",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(
            name: "PurahPluginSDK",
            targets: ["PurahPluginSDK"]
        ),
        .library(
            name: "PurahThemeSDK",
            targets: ["PurahThemeSDK"]
        )
    ],
    targets: [
        .target(
            name: "PurahPluginSDK",
            dependencies: []
        ),
        .target(
            name: "PurahThemeSDK",
            dependencies: []
        )
    ]
)
