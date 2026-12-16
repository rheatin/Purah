// Sources/PurahUI/Plugins/PurahPluginScaffoldGenerator.swift
import Foundation
import AppKit
import PurahCore

public typealias ScreenEdge = MountEdge

/// Supported template tracks for the Purah Scaffold Generator.
public enum PurahPluginScaffoldTemplate: String, CaseIterable, Identifiable, Sendable {
    /// Track 1: Zero-compile hot-reload JavaScript plugin (`manifest.json` + `main.js`).
    case track1JavaScript = "track1_js"
    /// Track 2: Compiled SwiftPM C-ABI dynamic plugin (`Package.swift` + `PurahExternalPluginSDK.swift`).
    case track2Swift = "track2_swift"
    /// Track 1 Theme Pack: Declarative JSON theme (`theme.json`).
    case track1ThemeJSON = "track1_theme_json"
    /// Track 2 Theme Package: SwiftPM custom surface renderer (`Package.swift` + `PurahExternalThemeSDK.swift` + `theme.json`).
    case track2ThemeSwift = "track2_theme_swift"

    public var id: String { rawValue }

    public var shortBadge: String {
        switch self {
        case .track1JavaScript: return "JS"
        case .track2Swift: return "SWIFT"
        case .track1ThemeJSON: return "THEME"
        case .track2ThemeSwift: return "THEME ABI"
        }
    }

    public var isThemeTemplate: Bool {
        switch self {
        case .track1ThemeJSON, .track2ThemeSwift: return true
        case .track1JavaScript, .track2Swift: return false
        }
    }
}

public struct PurahPluginScaffoldOptions: Sendable, Equatable {
    public var pluginId: String
    public var displayName: String
    public var moduleName: String
    public var author: String
    public var description: String
    public var systemIcon: String
    public var defaultEdge: ScreenEdge
    public var defaultColorHex: String
    public var template: PurahPluginScaffoldTemplate

    public init(
        pluginId: String,
        displayName: String,
        moduleName: String? = nil,
        author: String = NSFullUserName(),
        description: String = "A tactile ambient Purah plugin.",
        systemIcon: String = "puzzlepiece.extension",
        defaultEdge: ScreenEdge = .left,
        defaultColorHex: String = "#00D1FF",
        template: PurahPluginScaffoldTemplate = .track2Swift
    ) {
        self.pluginId = pluginId
        self.displayName = displayName
        self.moduleName = moduleName.map { PurahPluginScaffoldGenerator.sanitizedModuleName(from: $0) }
            ?? PurahPluginScaffoldGenerator.sanitizedModuleName(from: displayName)
        self.author = author.isEmpty ? "Developer" : author
        self.description = description
        self.systemIcon = systemIcon.isEmpty ? "puzzlepiece.extension" : systemIcon
        self.defaultEdge = defaultEdge
        self.defaultColorHex = defaultColorHex.isEmpty ? "#00D1FF" : defaultColorHex
        self.template = template
    }
}

@MainActor
public enum PurahPluginScaffoldGenerator {

    nonisolated public static func sanitizedModuleName(from text: String) -> String {
        let cleaned = text.components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
            .map { $0.prefix(1).uppercased() + $0.dropFirst() }
            .joined()
        if cleaned.isEmpty {
            return "PurahPlugin"
        }
        if let first = cleaned.first, first.isNumber {
            return "P" + cleaned
        }
        return cleaned
    }

    public static func generatePackage(
        options: PurahPluginScaffoldOptions,
        in parentDirectory: URL
    ) throws -> URL {
        switch options.template {
        case .track2Swift:
            return try generateTrack2SwiftPlugin(options: options, in: parentDirectory)
        case .track1JavaScript:
            return try generateTrack1JSPlugin(options: options, in: parentDirectory)
        case .track1ThemeJSON:
            return try generateTrack1ThemePack(options: options, in: parentDirectory)
        case .track2ThemeSwift:
            return try generateTrack2ThemePackage(options: options, in: parentDirectory)
        }
    }

    // MARK: - Track 2 Swift Plugin

    private static func generateTrack2SwiftPlugin(
        options: PurahPluginScaffoldOptions,
        in parentDirectory: URL
    ) throws -> URL {
        let fileManager = FileManager.default
        let moduleName = options.moduleName.isEmpty ? sanitizedModuleName(from: options.displayName) : options.moduleName
        let packageDir = parentDirectory.appendingPathComponent(moduleName, isDirectory: true)
        let sourcesDir = packageDir.appendingPathComponent("Sources/\(moduleName)", isDirectory: true)

        try fileManager.createDirectory(at: sourcesDir, withIntermediateDirectories: true)

        // 1. Package.swift
        let packageSwiftContent = generatePackageSwift(moduleName: moduleName)
        let packageSwiftURL = packageDir.appendingPathComponent("Package.swift")
        try packageSwiftContent.write(to: packageSwiftURL, atomically: true, encoding: .utf8)

        // 2. PurahExternalPluginSDK.swift
        let sdkContent = try canonicalSDKSource()
        let sdkURL = sourcesDir.appendingPathComponent("PurahExternalPluginSDK.swift")
        try sdkContent.write(to: sdkURL, atomically: true, encoding: .utf8)

        // 3. <moduleName>.swift
        let pluginSwiftContent = generatePluginSource(options: options, moduleName: moduleName)
        let pluginSwiftURL = sourcesDir.appendingPathComponent("\(moduleName).swift")
        try pluginSwiftContent.write(to: pluginSwiftURL, atomically: true, encoding: .utf8)

        return packageDir
    }

    // MARK: - Track 1 JavaScript Plugin

    private static func generateTrack1JSPlugin(
        options: PurahPluginScaffoldOptions,
        in parentDirectory: URL
    ) throws -> URL {
        let fileManager = FileManager.default
        let folderName = options.moduleName.isEmpty ? sanitizedModuleName(from: options.displayName) : options.moduleName
        let packageDir = parentDirectory.appendingPathComponent(folderName, isDirectory: true)
        try fileManager.createDirectory(at: packageDir, withIntermediateDirectories: true)

        let manifestJSON = generateJSManifestJSON(options: options)
        try manifestJSON.write(
            to: packageDir.appendingPathComponent("manifest.json"),
            atomically: true,
            encoding: .utf8
        )

        let mainJS = generateJSMainSource(options: options)
        try mainJS.write(
            to: packageDir.appendingPathComponent("main.js"),
            atomically: true,
            encoding: .utf8
        )

        return packageDir
    }

    // MARK: - Track 1 Theme Pack (JSON)

    private static func generateTrack1ThemePack(
        options: PurahPluginScaffoldOptions,
        in parentDirectory: URL
    ) throws -> URL {
        let fileManager = FileManager.default
        let folderName = options.moduleName.isEmpty ? sanitizedModuleName(from: options.displayName) : options.moduleName
        let packageDir = parentDirectory.appendingPathComponent(folderName, isDirectory: true)
        try fileManager.createDirectory(at: packageDir, withIntermediateDirectories: true)

        let themeJSON = generateThemePackJSON(options: options, rendererId: nil)
        try themeJSON.write(
            to: packageDir.appendingPathComponent("theme.json"),
            atomically: true,
            encoding: .utf8
        )

        return packageDir
    }

    // MARK: - Track 2 Theme Package (SwiftPM + PurahExternalThemeSDK)

    private static func generateTrack2ThemePackage(
        options: PurahPluginScaffoldOptions,
        in parentDirectory: URL
    ) throws -> URL {
        let fileManager = FileManager.default
        let moduleName = options.moduleName.isEmpty ? sanitizedModuleName(from: options.displayName) : options.moduleName
        let packageDir = parentDirectory.appendingPathComponent(moduleName, isDirectory: true)
        let sourcesDir = packageDir.appendingPathComponent("Sources/\(moduleName)", isDirectory: true)
        try fileManager.createDirectory(at: sourcesDir, withIntermediateDirectories: true)

        let packageSwift = generatePackageSwift(moduleName: moduleName)
        try packageSwift.write(
            to: packageDir.appendingPathComponent("Package.swift"),
            atomically: true,
            encoding: .utf8
        )

        let themeSDK = try canonicalThemeSDKSource()
        try themeSDK.write(
            to: sourcesDir.appendingPathComponent("PurahExternalThemeSDK.swift"),
            atomically: true,
            encoding: .utf8
        )

        let themeJSON = generateThemePackJSON(options: options, rendererId: options.pluginId)
        try themeJSON.write(
            to: packageDir.appendingPathComponent("theme.json"),
            atomically: true,
            encoding: .utf8
        )

        let rendererSwift = generateThemeRendererSource(
            options: options,
            moduleName: moduleName,
            embeddedThemeJSON: themeJSON
        )
        try rendererSwift.write(
            to: sourcesDir.appendingPathComponent("\(moduleName).swift"),
            atomically: true,
            encoding: .utf8
        )

        return packageDir
    }

    // MARK: - Template Renderers

    private static func jsonEscaped(_ value: String) -> String {
        guard let data = try? JSONEncoder().encode(value),
              let quoted = String(data: data, encoding: .utf8),
              quoted.count >= 2 else {
            return value.replacingOccurrences(of: "\"", with: "\\\"")
        }
        return String(quoted.dropFirst().dropLast())
    }

    private static func generatePackageSwift(moduleName: String) -> String {
        """
        // swift-tools-version: 6.0
        import PackageDescription

        let package = Package(
            name: "\(moduleName)",
            platforms: [
                .macOS(.v14)
            ],
            products: [
                .library(
                    name: "\(moduleName)",
                    type: .dynamic,
                    targets: ["\(moduleName)"]
                )
            ],
            targets: [
                .target(
                    name: "\(moduleName)",
                    dependencies: []
                )
            ]
        )
        """
    }

    private static func generateJSManifestJSON(options: PurahPluginScaffoldOptions) -> String {
        let edgeString = options.defaultEdge == .left ? "left" : "right"
        return """
        {
          "id": "\(jsonEscaped(options.pluginId))",
          "displayName": "\(jsonEscaped(options.displayName))",
          "systemIcon": "\(jsonEscaped(options.systemIcon))",
          "author": "\(jsonEscaped(options.author))",
          "version": "1.0.0",
          "description": "\(jsonEscaped(options.description))",
          "defaultEdge": "\(edgeString)",
          "preferredZone": "glance",
          "ergonomicWeight": 28.0,
          "minLengthRatio": 0.14,
          "defaultColorHex": "\(jsonEscaped(options.defaultColorHex))",
          "defaultDrawerWidth": 290.0,
          "category": "Lightweight",
          "permissions": [],
          "tags": ["JavaScript", "Lightweight"],
          "isCommunity": true,
          "minimumDrawerHeight": 140.0,
          "preferredDrawerHeight": 240.0,
          "defaultDecomposed": false,
          "entry": "main.js",
          "runtime": "js"
        }
        """
    }

    private static func generateJSMainSource(options: PurahPluginScaffoldOptions) -> String {
        let escapedTitle = jsonEscaped(options.displayName)
        let escapedColor = jsonEscaped(options.defaultColorHex)
        return """
        // main.js
        // Track 1 (JavaScript Lightweight Plugin) generated by Purah Scaffold Generator.

        function readCount() {
            var stored = purah.storage.get("count");
            if (typeof stored === "number" && isFinite(stored)) {
                return Math.max(0, Math.round(stored));
            }
            return 0;
        }

        function readGoal() {
            var stored = purah.storage.get("goal");
            if (typeof stored === "number" && isFinite(stored) && stored >= 1) {
                return Math.round(stored);
            }
            return 10;
        }

        function handleAction(actionId) {
            var count = readCount();
            if (actionId === "increment" || actionId === "quick-add") {
                purah.storage.set("count", count + 1);
                purah.haptic("alignment");
                purah.refresh();
                return;
            }
            if (actionId === "reset") {
                purah.storage.set("count", 0);
                purah.haptic("levelChange");
                purah.toast("\(escapedTitle) counter reset");
                purah.refresh();
            }
        }

        module.exports = {
            railBarState: function(ctx) {
                var count = readCount();
                var goal = readGoal();
                var ratio = Math.min(1, Math.max(0, count / goal));
                return {
                    style: "gauge",
                    colorHex: "\(escapedColor)",
                    ratio: ratio,
                    minimumVisibleFill: 4.0,
                    accessibilityValueLabel: count + " of " + goal
                };
            },

            headerAccessory: function(ctx) {
                var count = readCount();
                var goal = readGoal();
                return {
                    text: count + "/" + goal,
                    isSelected: count >= goal
                };
            },

            headerTrailingItems: function(ctx) {
                return [
                    {
                        id: "quick-add",
                        systemIcon: "plus.circle.fill",
                        help: "Increment counter",
                        isActive: false,
                        isEmphasized: true,
                        isDestructive: false
                    }
                ];
            },

            onHeaderAction: function(actionId, ctx) {
                handleAction(actionId);
            },

            renderDrawer: function(ctx) {
                var count = readCount();
                var goal = readGoal();
                var ratio = Math.min(1, Math.max(0, count / goal));
                return {
                    type: "vstack",
                    spacing: 8,
                    alignment: "leading",
                    children: [
                        {
                            type: "card",
                            title: "\(escapedTitle)",
                            children: [
                                {
                                    type: "metricRing",
                                    value: String(count),
                                    unit: "of " + goal,
                                    subtitle: Math.round(ratio * 100) + "% complete",
                                    progress: ratio,
                                    rightTitle: count >= goal ? "Target Reached" : "In Progress",
                                    rightSubtitle: "Hot-reload Track 1 JS",
                                    tone: count >= goal ? "success" : "accent"
                                }
                            ]
                        },
                        {
                            type: "buttonRow",
                            items: [
                                {
                                    id: "increment",
                                    title: "+1",
                                    systemIcon: "plus",
                                    style: "accent",
                                    help: "Increment counter"
                                },
                                {
                                    id: "reset",
                                    title: "Reset",
                                    systemIcon: "arrow.counterclockwise",
                                    style: "ghost",
                                    help: "Reset counter to 0"
                                }
                            ]
                        }
                    ]
                };
            },

            settingsSchema: function(ctx) {
                var goal = readGoal();
                return [
                    {
                        id: "general",
                        title: "General",
                        icon: "slider.horizontal.3",
                        items: [
                            {
                                id: "goal",
                                title: "Daily Target",
                                subtitle: "Goal value for the rail gauge",
                                type: "stepper",
                                doubleValue: goal,
                                minValue: 1,
                                maxValue: 100,
                                step: 1,
                                badgeText: String(goal)
                            }
                        ]
                    }
                ];
            },

            onSettingChanged: function(key, value, ctx) {
                if (key === "goal") {
                    var parsed = Math.round(Number(value));
                    if (isFinite(parsed) && parsed >= 1 && parsed <= 100) {
                        purah.storage.set("goal", parsed);
                    }
                }
                purah.refresh();
            },

            onAction: function(actionId, ctx) {
                handleAction(actionId);
            }
        };
        """
    }

    private static func generateThemePackJSON(
        options: PurahPluginScaffoldOptions,
        rendererId: String?
    ) -> String {
        let escapedId = jsonEscaped(options.pluginId)
        let escapedName = jsonEscaped(options.displayName)
        let escapedAuthor = jsonEscaped(options.author)
        let escapedSummary = jsonEscaped(options.description)
        let escapedAccent = jsonEscaped(options.defaultColorHex)

        let surfaceSpecSection: String
        if let rendererId {
            surfaceSpecSection = """
              "surfaceSpec": {
                "backdropMode": "hudGlass",
                "topLightSheenStrength": 0.42,
                "sheenSpecularCrispness": 0.42,
                "recessedFillStyle": "darkenedCutout",
                "hudPillElevated": true,
                "renderer": {
                  "rendererId": "\(jsonEscaped(rendererId))"
                }
              },
            """
        } else {
            surfaceSpecSection = ""
        }

        return """
        {
          "schemaVersion": 2,
          "id": "\(escapedId)",
          "name": "\(escapedName)",
          "author": "\(escapedAuthor)",
          "version": "1.0.0",
          "summary": "\(escapedSummary)",
          "materialPreset": "liquidGlass",
          "borderStyle": "refractiveDoubleRim",
          "typographyStyle": "rounded",
          "podAccentPolicy": "perPod",
          "geometry": {
            "drawerOuterRadius": 12,
            "steppedOuterRadius": 9,
            "drawerPadding": 10,
            "cardRadius": 8,
            "controlRadius": 6,
            "borderWidth": 0.85
          },
        \(surfaceSpecSection)  "dark": {
            "surface0Hex": "#11161F",
            "surface1Hex": "#171E2A",
            "surface2Hex": "#1E2736",
            "surface3Hex": "#263144",
            "surface4Hex": "#2F3D54",
            "drawerFillHex": "#141B26",
            "drawerFillOpacity": 0.80,
            "cardFillHex": "#1B2433",
            "cardFillOpacity": 0.86,
            "controlFillHex": "#222D40",
            "controlFillOpacity": 0.82,
            "controlElevatedFillHex": "#2A374E",
            "controlElevatedFillOpacity": 0.88,
            "hairlineBorderHex": "#FFFFFF",
            "hairlineBorderOpacity": 0.16,
            "specularBorderHex": "#FFFFFF",
            "specularBorderOpacity": 0.28,
            "primaryInkHex": "#EEF3F7",
            "secondaryInkHex": "#A3B1C2",
            "primaryAccentHex": "\(escapedAccent)",
            "warningAccentHex": "#FF9F0A",
            "dangerAccentHex": "#FF453A",
            "successAccentHex": "#30D158",
            "auroraEnabled": true,
            "auroraStrength": 0.42,
            "glowEnabled": true,
            "glowStrength": 0.28,
            "shadowOpacity": 0.45,
            "shadowRadius": 26,
            "podPalette": {}
          },
          "light": {
            "surface0Hex": "#F9FAFC",
            "surface1Hex": "#F2F4F8",
            "surface2Hex": "#E8ECF2",
            "surface3Hex": "#DCE2EC",
            "surface4Hex": "#CED6E4",
            "drawerFillHex": "#FFFFFF",
            "drawerFillOpacity": 0.80,
            "cardFillHex": "#F6F8FB",
            "cardFillOpacity": 0.90,
            "controlFillHex": "#ECEFF5",
            "controlFillOpacity": 0.86,
            "controlElevatedFillHex": "#FFFFFF",
            "controlElevatedFillOpacity": 0.92,
            "hairlineBorderHex": "#17212B",
            "hairlineBorderOpacity": 0.14,
            "specularBorderHex": "#FFFFFF",
            "specularBorderOpacity": 0.72,
            "primaryInkHex": "#17212B",
            "secondaryInkHex": "#556371",
            "primaryAccentHex": "\(escapedAccent)",
            "warningAccentHex": "#A05A00",
            "dangerAccentHex": "#B3261E",
            "successAccentHex": "#146C43",
            "auroraEnabled": true,
            "auroraStrength": 0.24,
            "glowEnabled": false,
            "glowStrength": 0.12,
            "shadowOpacity": 0.18,
            "shadowRadius": 22,
            "podPalette": {}
          }
        }
        """
    }

    private static func generateThemeRendererSource(
        options: PurahPluginScaffoldOptions,
        moduleName: String,
        embeddedThemeJSON: String
    ) -> String {
        """
        // \(moduleName).swift
        // Track 2 Swift Theme Renderer generated by Purah Scaffold Generator.
        import SwiftUI
        import AppKit

        public struct \(moduleName)ThemeRenderer: PurahExternalThemeRenderer {
            public nonisolated let id: String = "\(jsonEscaped(options.pluginId))"

            public nonisolated let underlaySlots: Set<PurahExternalSurfaceSlot> = [
                .drawerContainer,
                .elevatedCard
            ]

            public nonisolated let overlaySlots: Set<PurahExternalSurfaceSlot> = [
                .drawerContainer,
                .railBar
            ]

            public nonisolated var themePackJSON: String? {
                embeddedThemePackJSON
            }

            public nonisolated init() {}

            public func makeUnderlay(context: PurahExternalSurfaceContext) -> some View {
                LinearGradient(
                    colors: [
                        context.accentColor.opacity(context.isDark ? 0.14 : 0.09),
                        Color.clear
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
                .clipShape(context.drawerShape)
            }

            public func makeOverlay(context: PurahExternalSurfaceContext) -> some View {
                context.drawerShape
                    .strokeBorder(
                        context.accentColor.opacity(context.isHovered ? 0.48 : 0.26),
                        lineWidth: max(0.75, context.borderWidth)
                    )
            }
        }

        private let embeddedThemePackJSON = \"\"\"
        \(embeddedThemeJSON)
        \"\"\"

        private let sharedRenderer = \(moduleName)ThemeRenderer()

        @_cdecl("purahThemeABIVersion")
        public func purahThemeABIVersion() -> UnsafePointer<CChar> {
            PurahExternalThemeBridge.abiVersion()
        }

        @_cdecl("purahThemeRendererId")
        public func purahThemeRendererId() -> UnsafePointer<CChar> {
            PurahExternalThemeBridge.rendererId(sharedRenderer)
        }

        @_cdecl("purahThemePackJSON")
        public func purahThemePackJSON() -> UnsafePointer<CChar>? {
            PurahExternalThemeBridge.themePackJSON(sharedRenderer)
        }

        @_cdecl("purahThemeSupportedUnderlaySlotsMask")
        public func purahThemeSupportedUnderlaySlotsMask() -> UInt32 {
            PurahExternalThemeBridge.underlayMask(sharedRenderer)
        }

        @_cdecl("purahThemeSupportedOverlaySlotsMask")
        public func purahThemeSupportedOverlaySlotsMask() -> UInt32 {
            PurahExternalThemeBridge.overlayMask(sharedRenderer)
        }

        @_cdecl("purahThemeCreateSurfaceUnderlayView")
        @MainActor
        public func purahThemeCreateSurfaceUnderlayView(
            _ contextJSON: UnsafePointer<CChar>
        ) -> UnsafeMutableRawPointer? {
            PurahExternalThemeBridge.createUnderlayView(sharedRenderer, json: contextJSON)
        }

        @_cdecl("purahThemeCreateSurfaceOverlayView")
        @MainActor
        public func purahThemeCreateSurfaceOverlayView(
            _ contextJSON: UnsafePointer<CChar>
        ) -> UnsafeMutableRawPointer? {
            PurahExternalThemeBridge.createOverlayView(sharedRenderer, json: contextJSON)
        }

        @_cdecl("purahThemeUpdateSurfaceView")
        @MainActor
        public func purahThemeUpdateSurfaceView(
            _ viewPtr: UnsafeMutableRawPointer,
            _ contextJSON: UnsafePointer<CChar>
        ) {
            PurahExternalThemeBridge.updateView(viewPtr, json: contextJSON)
        }
        """
    }

    private static func generatePluginSource(options: PurahPluginScaffoldOptions, moduleName: String) -> String {
        let edgeString = options.defaultEdge == .left ? "left" : "right"
        return """
        // \(moduleName).swift
        // Generated by Purah Plugin Scaffold Generator
        import SwiftUI
        import AppKit

        // MARK: - State Container
        @MainActor
        final class \(moduleName)State: ObservableObject {
            static let shared = \(moduleName)State()

            @Published var count: Int = 0
            @Published var statusMessage: String = "Ready"
            @Published var latestContext: PurahExternalContext?

            init() {}

            func increment() {
                count += 1
            }

            func reset() {
                count = 0
            }
        }

        // MARK: - Drawer View
        struct \(moduleName)DrawerView: View {
            @ObservedObject private var state = \(moduleName)State.shared

            var body: some View {
                VStack(spacing: 12) {
                    Spacer()

                    PurahExternalElevatedCard(context: state.latestContext) {
                        HStack(spacing: 12) {
                            ZStack {
                                Circle()
                                    .fill(Color(hex: "\(options.defaultColorHex)").opacity(0.18))
                                    .frame(width: 44, height: 44)
                                Image(systemName: "\(options.systemIcon)")
                                    .font(.system(size: 20, weight: .semibold))
                                    .foregroundColor(Color(hex: "\(options.defaultColorHex)"))
                            }

                            VStack(alignment: .leading, spacing: 2) {
                                Text("\(options.displayName)")
                                    .font(.system(size: 14, weight: .bold, design: .rounded))
                                    .foregroundColor(state.latestContext?.theme?.primaryInk ?? .primary)
                                Text("Counter: \\(state.count)")
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundColor(state.latestContext?.theme?.secondaryInk ?? .secondary)
                            }

                            Spacer()
                        }
                    }

                    HStack(spacing: 8) {
                        PurahExternalTactileButton(context: state.latestContext) {
                            state.increment()
                            PurahHostBridge.shared.performHaptic(pluginId: "\(options.pluginId)", type: "alignment")
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "plus")
                                Text("Increment")
                            }
                            .font(.system(size: 11, weight: .semibold))
                            .frame(maxWidth: .infinity)
                            .foregroundColor(state.latestContext?.theme?.primaryAccent ?? Color(hex: "\(options.defaultColorHex)"))
                        }

                        PurahExternalTactileButton(context: state.latestContext) {
                            state.reset()
                        } label: {
                            Text("Reset")
                                .font(.system(size: 11, weight: .medium))
                                .padding(.horizontal, 6)
                                .foregroundColor(state.latestContext?.theme?.secondaryInk ?? .secondary)
                        }
                    }

                    Spacer()
                }
                .padding(12)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }

        // MARK: - C-ABI Entry Points

        private let manifestJSON = \"\"\"
        {
            "id": "\(options.pluginId)",
            "displayName": "\(options.displayName)",
            "author": "\(options.author)",
            "description": "\(options.description)",
            "version": "1.0.0",
            "systemIcon": "\(options.systemIcon)",
            "defaultColorHex": "\(options.defaultColorHex)",
            "defaultEdge": "\(edgeString)",
            "preferredZone": "glance",
            "ergonomicWeight": 28.0,
            "minLengthRatio": 0.14,
            "category": "Lightweight",
            "minimumDrawerHeight": 120.0,
            "preferredDrawerHeight": 280.0
        }
        \"\"\"

        @MainActor
        @_cdecl("purahPluginABIVersion")
        public func purahPluginABIVersion() -> UnsafePointer<CChar> {
            return PurahExternalPluginABI.abiVersion()
        }

        @MainActor
        @_cdecl("purahPluginManifestJSON")
        public func purahPluginManifestJSON() -> UnsafePointer<CChar> {
            return PurahCStringPool.internStatic(manifestJSON)
        }

        // Note: `purahSetHostActionBridge` is already exported by PurahExternalPluginSDK.swift.

        @MainActor
        @_cdecl("purahRailBarStateJSON")
        public func purahRailBarStateJSON(contextJSON: UnsafePointer<CChar>) -> UnsafePointer<CChar>? {
            _ = PurahExternalContext.decode(from: contextJSON)
            return PurahExternalRailBarState(
                style: "solid",
                colorHex: "\(options.defaultColorHex)",
                hasContent: true,
                ratio: 1.0
            ).toCString()
        }

        @MainActor
        @_cdecl("purahHeaderAccessoryJSON")
        public func purahHeaderAccessoryJSON(contextJSON: UnsafePointer<CChar>) -> UnsafePointer<CChar>? {
            _ = PurahExternalContext.decode(from: contextJSON)
            return PurahExternalHeaderAccessory.badge("Active", colorHex: "\(options.defaultColorHex)").toCString()
        }

        @MainActor
        @_cdecl("purahSettingsSchemaJSON")
        public func purahSettingsSchemaJSON(contextJSON: UnsafePointer<CChar>) -> UnsafePointer<CChar>? {
            _ = PurahExternalContext.decode(from: contextJSON)
            let sections: [PurahExternalSettingSection] = [
                PurahExternalSettingSection(
                    id: "general",
                    title: "General Settings",
                    icon: "gearshape.fill",
                    items: [
                        PurahExternalSettingItem.toggle(
                            id: "enable_haptics",
                            title: "Haptic Feedback",
                            subtitle: "Play sensory haptic when clicking buttons",
                            isOn: true
                        )
                    ]
                )
            ]
            return PurahExternalSettingSection.encodeListToCString(sections)
        }

        @MainActor
        @_cdecl("purahOnSettingChanged")
        public func purahOnSettingChanged(contextJSON: UnsafePointer<CChar>, key: UnsafePointer<CChar>, value: UnsafePointer<CChar>) {
            _ = PurahExternalContext.decode(from: contextJSON)
            let k = String(cString: key)
            let v = String(cString: value)
            _ = (k, v)
        }

        @MainActor
        @_cdecl("purahCreateDrawerViewWithContext")
        public func purahCreateDrawerViewWithContext(contextJSON: UnsafePointer<CChar>) -> UnsafeMutableRawPointer {
            if let ctx = PurahExternalContext.decode(from: contextJSON) {
                \(moduleName)State.shared.latestContext = ctx
            }
            return PurahViewHost.retain(\(moduleName)DrawerView())
        }

        @MainActor
        @_cdecl("purahUpdateContext")
        public func purahUpdateContext(viewPtr: UnsafeMutableRawPointer, contextJSON: UnsafePointer<CChar>) {
            if let ctx = PurahExternalContext.decode(from: contextJSON) {
                \(moduleName)State.shared.latestContext = ctx
            }
        }
        """
    }

    static func canonicalSDKSource() throws -> String {
        let bundleURL = Bundle.module.url(
            forResource: "PurahExternalPluginSDK",
            withExtension: "swift",
            subdirectory: "Resources"
        )
        guard let bundleURL else {
            throw PluginDynamicLoadError.fileNotFound("PurahExternalPluginSDK.swift in PurahUI resources")
        }
        return try String(contentsOf: bundleURL, encoding: .utf8)
    }

    static func canonicalThemeSDKSource() throws -> String {
        if let bundleURL = Bundle.module.url(
            forResource: "PurahExternalThemeSDK",
            withExtension: "swift",
            subdirectory: "Resources"
        ) {
            return try String(contentsOf: bundleURL, encoding: .utf8)
        }
        throw PluginDynamicLoadError.fileNotFound("PurahExternalThemeSDK.swift in PurahUI resources")
    }
}
