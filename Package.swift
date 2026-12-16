// swift-tools-version: 6.0
import PackageDescription

// Strict concurrency is the default under `// swift-tools-version: 6.0`, so
// only `-warnings-as-errors` needs to be stated explicitly here. Passing flags
// on the command line with `-Xswiftc` applies them to every target in the
// graph, including the vendored SwiftTerm, which is Swift 5 code that cannot
// satisfy them — CI then reports hundreds of errors in a dependency nobody is
// editing. Declaring `-warnings-as-errors` per target scopes it to the
// first-party targets that must comply, and keeps the build description
// identical no matter which tool invokes the build: a flag passed on the
// command line is part of the build fingerprint, so one bare `swift build`
// (no flag) or an editor's background build re-dirties every module —
// including SwiftTerm — and the next `./build.sh` recompiles it from scratch.
// Note: `.treatAllWarnings(as: .errors)` requires `swift-tools-version: 6.2`,
// so `.unsafeFlags(["-warnings-as-errors"])` is retained under tools-version 6.0.
let firstPartyStrictness: [SwiftSetting] = [
    .unsafeFlags(["-warnings-as-errors"])
]

let package = Package(
    name: "Purah",
    defaultLocalization: "en",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "Purah", targets: ["PurahApp"]),
        .executable(name: "PurahSMCHelper", targets: ["PurahSMCHelper"]),
        .executable(name: "PurahPluginHost", targets: ["PurahPluginHost"]),
        .library(name: "PurahCore", targets: ["PurahCore"]),
        .library(name: "PurahUI", targets: ["PurahUI"])
    ],
    dependencies: [
        .package(path: "Packages/SwiftTerm")
    ],
    targets: [
        .target(
            name: "PurahSMC",
            path: "Sources/PurahSMC",
            publicHeadersPath: "include",
            linkerSettings: [
                .linkedFramework("IOKit")
            ]
        ),
        .target(
            name: "PurahSMCProtocol",
            swiftSettings: firstPartyStrictness
        ),
        .target(
            name: "PurahPluginHostProtocol",
            swiftSettings: firstPartyStrictness
        ),
        .target(
            name: "PurahCore",
            dependencies: ["PurahSMC", "PurahSMCProtocol", "PurahPluginHostProtocol"],
            resources: [
                .process("Resources")
            ],
            swiftSettings: firstPartyStrictness,
            linkerSettings: [
                .linkedLibrary("sqlite3")
            ]
        ),
        .target(
            name: "PurahUI",
            dependencies: [
                "PurahCore",
                "PurahPluginHostProtocol",
                .product(name: "SwiftTerm", package: "SwiftTerm")
            ],
            resources: [
                .copy("Resources")
            ],
            swiftSettings: firstPartyStrictness
        ),
        .executableTarget(
            name: "PurahPluginHost",
            dependencies: ["PurahPluginHostProtocol"],
            exclude: ["PurahPluginHost.entitlements"],
            swiftSettings: firstPartyStrictness,
            linkerSettings: [
                .linkedFramework("Security")
            ]
        ),
        .executableTarget(
            name: "PurahSMCHelper",
            dependencies: ["PurahSMC", "PurahSMCProtocol"],
            swiftSettings: firstPartyStrictness,
            linkerSettings: [
                .linkedFramework("IOKit"),
                .linkedFramework("Security")
            ]
        ),
        .executableTarget(
            name: "PurahApp",
            dependencies: ["PurahCore", "PurahUI"],
            exclude: [
                "Resources/Info.plist",
                "Resources/com.rheatin.purah.smc-helper.plist"
            ],
            resources: [
                .process("Resources")
            ],
            swiftSettings: firstPartyStrictness,
            linkerSettings: [
                .unsafeFlags([
                    "-Xlinker", "-sectcreate",
                    "-Xlinker", "__TEXT",
                    "-Xlinker", "__info_plist",
                    "-Xlinker", "Sources/PurahApp/Resources/Info.plist"
                ])
            ]
        ),
        .testTarget(
            name: "PurahCoreTests",
            dependencies: ["PurahCore", "PurahUI", "PurahApp", "PurahSMCProtocol", "PurahPluginHostProtocol"]
        )
    ]
)
