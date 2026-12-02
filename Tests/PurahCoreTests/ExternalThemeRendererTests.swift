// Tests/PurahCoreTests/ExternalThemeRendererTests.swift
import Testing
import Foundation
import SwiftUI
import AppKit
@testable import PurahCore
@testable import PurahUI

@MainActor
private enum QuantizedUpdateProbe {
    static var createCount = 0
    static var updateCount = 0
    static var lastReceivedJSON: String?

    static func reset() {
        createCount = 0
        updateCount = 0
        lastReceivedJSON = nil
    }
}

private struct UnsafeRawPointerSendableBox: @unchecked Sendable {
    let value: UnsafeMutableRawPointer?
}

private let probeCreateOverlay: @convention(c) (UnsafePointer<CChar>) -> UnsafeMutableRawPointer? = { cStr in
    let json = String(cString: cStr)
    return MainActor.assumeIsolated {
        QuantizedUpdateProbe.createCount += 1
        QuantizedUpdateProbe.lastReceivedJSON = json
        let view = NSView(frame: NSRect(x: 0, y: 0, width: 100, height: 40))
        return UnsafeRawPointerSendableBox(value: Unmanaged.passRetained(view).toOpaque())
    }.value
}

private let probeUpdateView: @convention(c) (UnsafeMutableRawPointer, UnsafePointer<CChar>) -> Void = { _, cStr in
    let json = String(cString: cStr)
    MainActor.assumeIsolated {
        QuantizedUpdateProbe.updateCount += 1
        QuantizedUpdateProbe.lastReceivedJSON = json
    }
}

@MainActor
private final class QuantizedProbeModel: ObservableObject {
    @Published var width: CGFloat = 200.0
    @Published var height: CGFloat = 80.0
    @Published var isHovered: Bool = false
    @Published var tick: Int = 0
}

private struct QuantizedProbeHostView: View {
    @ObservedObject var model: QuantizedProbeModel
    let renderer: DynamicABISurfaceRenderer

    var body: some View {
        let _ = model.tick
        let context = PurahThemeSurfaceRenderContext(
            themeId: "probe.theme",
            slot: .drawerContainer,
            width: model.width,
            height: model.height,
            cornerRadius: 10,
            edge: .right,
            isDark: true,
            isHovered: model.isHovered,
            isPressed: false,
            isFocused: false,
            accentColorHex: "#00D1FF",
            primaryInkHex: "#FFFFFF",
            surfaceFillHex: "#141414",
            borderColorHex: "#FFFFFF",
            borderWidth: 1.0,
            glowStrength: 0.2,
            seed: 42,
            params: [:]
        )
        Group {
            if let overlay = renderer.makeSurfaceOverlay(context: context) {
                overlay
            }
        }
        .frame(width: 240, height: 100)
    }
}

@Suite("External Theme Renderer C-ABI Bridge", .serialized)
@MainActor
struct ExternalThemeRendererTests {

    private func repoRoot() -> URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    private func pumpMainRunLoop(_ seconds: TimeInterval = 0.05) {
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
    }

    // MARK: - 1. Hard Click-Through Invariant

    @Test("PassThroughThemeHostContainerView unconditionally returns nil from hitTest even with interactive children")
    func testPassThroughContainerHardClickThrough() {
        let button = NSButton(title: "Click Me", target: nil, action: nil)
        button.frame = NSRect(x: 0, y: 0, width: 140, height: 44)

        let buttonContainer = PassThroughThemeHostContainerView(hostedView: button)
        buttonContainer.frame = NSRect(x: 0, y: 0, width: 140, height: 44)
        buttonContainer.layoutSubtreeIfNeeded()

        #expect(buttonContainer.hitTest(NSPoint(x: 70, y: 22)) == nil)
        #expect(buttonContainer.hitTest(NSPoint(x: 1, y: 1)) == nil)
        #expect(buttonContainer.hitTest(NSPoint(x: 139, y: 43)) == nil)
        #expect(buttonContainer.intrinsicContentSize.width == NSView.noIntrinsicMetric)
        #expect(buttonContainer.intrinsicContentSize.height == NSView.noIntrinsicMetric)

        let swiftUIHosting = NSHostingView(
            rootView: Button("Interactive") {}
                .frame(width: 160, height: 48)
        )
        swiftUIHosting.frame = NSRect(x: 0, y: 0, width: 160, height: 48)

        let hostingContainer = PassThroughThemeHostContainerView(hostedView: swiftUIHosting)
        hostingContainer.frame = NSRect(x: 0, y: 0, width: 160, height: 48)
        hostingContainer.layoutSubtreeIfNeeded()

        #expect(hostingContainer.hitTest(NSPoint(x: 80, y: 24)) == nil)
        #expect(hostingContainer.hitTest(NSPoint(x: 10, y: 10)) == nil)
    }

    // MARK: - 2. Quantized Context Diffing (Zero Redundant Updates)

    @Test("DynamicABISurfaceRenderer quantizes geometry to 0.5pt and suppresses redundant C-ABI updates")
    func testQuantizedContextDiffingSuppressesRedundantUpdates() {
        QuantizedUpdateProbe.reset()

        let renderer = DynamicABISurfaceRenderer(
            id: "probe.renderer",
            underlaySlotsMask: 0,
            overlaySlotsMask: PurahThemeABI.slotBit(for: .drawerContainer),
            createOverlayFn: probeCreateOverlay,
            updateViewFn: probeUpdateView
        )

        #expect(renderer.rendersCustomChrome(for: .drawerContainer))
        #expect(!renderer.rendersCustomChrome(for: .elevatedCard))
        #expect(!renderer.rendersCustomChrome(for: .recessedWell))
        #expect(!renderer.rendersCustomChrome(for: .tactileButton))
        #expect(!renderer.rendersCustomChrome(for: .railBar))

        let model = QuantizedProbeModel()
        let hosting = NSHostingView(rootView: QuantizedProbeHostView(model: model, renderer: renderer))
        hosting.frame = NSRect(x: 0, y: 0, width: 240, height: 100)

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 240, height: 100),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        window.layoutIfNeeded()
        hosting.layoutSubtreeIfNeeded()
        pumpMainRunLoop()

        #expect(QuantizedUpdateProbe.createCount == 1)
        #expect(QuantizedUpdateProbe.updateCount == 0)

        // Identical re-render triggered by unrelated tick -> zero C-ABI update
        model.tick += 1
        hosting.layoutSubtreeIfNeeded()
        pumpMainRunLoop()
        #expect(QuantizedUpdateProbe.updateCount == 0)

        // Sub-0.1pt jitter (rounds to exact same 200.0 x 80.0) -> zero C-ABI update
        model.width = 200.08
        model.height = 79.94
        hosting.layoutSubtreeIfNeeded()
        pumpMainRunLoop()
        #expect(QuantizedUpdateProbe.updateCount == 0)

        // Genuine >= 0.5pt width change -> fires exactly 1 C-ABI update
        model.width = 201.0
        hosting.layoutSubtreeIfNeeded()
        pumpMainRunLoop()
        #expect(QuantizedUpdateProbe.updateCount == 1)

        // Another sub-0.1pt jitter around 201.0 -> still 1
        model.width = 201.09
        hosting.layoutSubtreeIfNeeded()
        pumpMainRunLoop()
        #expect(QuantizedUpdateProbe.updateCount == 1)

        // Genuine state change (isHovered) -> fires 2nd C-ABI update
        model.isHovered = true
        hosting.layoutSubtreeIfNeeded()
        pumpMainRunLoop()
        #expect(QuantizedUpdateProbe.updateCount == 2)

        window.orderOut(nil)
    }

    // MARK: - 3. External Pod SDK Parametric SurfaceSpec Sync

    @Test("PurahABIThemeTokens includes parametric surfaceSpec and External Plugin SDK has zero legacy style flags")
    func testExternalPodSDKParametricSurfaceSpecSync() throws {
        let tactileTokens = PurahABIThemeTokens.resolve(
            pack: BuiltInThemePacks.tactileStudio,
            isDark: false
        )
        let spec = try #require(tactileTokens.surfaceSpec)
        #expect(spec.recessedFillStyle == PurahRecessedFillStyle.tintedSameSurface.rawValue)
        #expect(!spec.cardOuterShadows.isEmpty)
        #expect(!spec.cardInnerShadows.isEmpty)
        #expect(!spec.wellInnerShadows.isEmpty)

        let data = try JSONEncoder().encode(tactileTokens)
        let roundTripped = try JSONDecoder().decode(PurahABIThemeTokens.self, from: data)
        #expect(roundTripped == tactileTokens)

        let sdkURL = repoRoot().appendingPathComponent("Sources/PurahUI/Resources/PurahExternalPluginSDK.swift")
        let exampleSDKURL = repoRoot().appendingPathComponent("Examples/PurahExamplePlugin/Sources/PurahExamplePlugin/PurahExternalPluginSDK.swift")
        let sdkText = try String(contentsOf: sdkURL, encoding: .utf8)
        let exampleSDKData = try Data(contentsOf: exampleSDKURL)
        #expect(Data(sdkText.utf8) == exampleSDKData)
        #expect(!sdkText.contains("isNeumorphic"))
        #expect(!sdkText.contains("isHandDrawn"))
        #expect(!sdkText.contains("borderStyle == \"runeAccent\""))
        #expect(sdkText.contains("PurahExternalSurfaceSpec"))
    }

    // MARK: - 4. End-to-End Compile, Load, 2x Retina Render & Lifecycle Cleanup

    @Test("End-to-end Swift Theme Package compiles, renders visible C-ABI overlay at 2x Retina, and cleans up on delete")
    func testEndToEndSwiftThemePackageCompileRenderAndCleanup() async throws {
        let uniqueSuffix = UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(8).lowercased()
        let rendererId = "test.external.crimson.\(uniqueSuffix)"
        let themeId = "test.external.theme.\(uniqueSuffix)"

        let workDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("purah-ext-theme-e2e-\(uniqueSuffix)", isDirectory: true)
        let packageDir = workDir.appendingPathComponent("CrimsonFrameTheme", isDirectory: true)
        let sourcesDir = packageDir.appendingPathComponent("Sources/CrimsonFrameTheme", isDirectory: true)
        let themesDir = workDir.appendingPathComponent("InstalledThemes", isDirectory: true)

        try FileManager.default.createDirectory(at: sourcesDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: themesDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: workDir) }

        // Copy zero-dependency PurahExternalThemeSDK.swift into the temp package
        let sdkSourceURL = repoRoot().appendingPathComponent("Sources/PurahUI/Resources/PurahExternalThemeSDK.swift")
        try FileManager.default.copyItem(
            at: sdkSourceURL,
            to: sourcesDir.appendingPathComponent("PurahExternalThemeSDK.swift")
        )

        let packageSwift = """
        // swift-tools-version: 6.0
        import PackageDescription

        let package = Package(
            name: "CrimsonFrameTheme",
            platforms: [.macOS(.v14)],
            products: [
                .library(name: "CrimsonFrameTheme", type: .dynamic, targets: ["CrimsonFrameTheme"])
            ],
            targets: [
                .target(name: "CrimsonFrameTheme")
            ]
        )
        """
        try packageSwift.write(
            to: packageDir.appendingPathComponent("Package.swift"),
            atomically: true,
            encoding: .utf8
        )

        let packJSON = """
        {
          "schemaVersion": 3,
          "id": "\(themeId)",
          "name": "Crimson Test Theme",
          "author": "Test Suite",
          "version": "1.0.0",
          "summary": "External C-ABI overlay verification theme",
          "materialPreset": "mattePaper",
          "borderStyle": "razorHairline",
          "typographyStyle": "sans",
          "podAccentPolicy": "perPod",
          "surfaceSpec": {
            "backdropMode": "opaqueMatte",
            "topLightSheenStrength": 0.1,
            "sheenSpecularCrispness": 0.4,
            "recessedFillStyle": "darkenedCutout",
            "hudPillElevated": false,
            "renderer": {
              "rendererId": "\(rendererId)",
              "chromeModes": {
                "drawerContainer": "augment"
              },
              "params": {
                "stripeColor": "#FF00AA"
              }
            }
          },
          "dark": {
            "surface0Hex": "#101216",
            "surface1Hex": "#14171D",
            "surface2Hex": "#1A1E26",
            "surface3Hex": "#20252E",
            "surface4Hex": "#282E3A",
            "drawerFillHex": "#14171D",
            "drawerFillOpacity": 0.96,
            "cardFillHex": "#1C2028",
            "cardFillOpacity": 0.95,
            "controlFillHex": "#222731",
            "controlFillOpacity": 0.92,
            "controlElevatedFillHex": "#2B313E",
            "controlElevatedFillOpacity": 0.95,
            "hairlineBorderHex": "#3A4252",
            "hairlineBorderOpacity": 0.60,
            "specularBorderHex": "#FFFFFF",
            "specularBorderOpacity": 0.18,
            "primaryInkHex": "#F2F4F8",
            "secondaryInkHex": "#9AA4B6",
            "primaryAccentHex": "#3B82F6",
            "warningAccentHex": "#F59E0B",
            "dangerAccentHex": "#EF4444",
            "successAccentHex": "#10B981",
            "auroraEnabled": false,
            "auroraStrength": 0.0,
            "glowEnabled": false,
            "glowStrength": 0.0,
            "shadowOpacity": 0.25,
            "shadowRadius": 12
          }
        }
        """

        let themeSource = """
        import SwiftUI
        import AppKit

        struct CrimsonFrameRenderer: PurahExternalThemeRenderer {
            nonisolated var id: String { \(rendererId.debugDescription) }
            nonisolated var themePackJSON: String? {
                \(packJSON.debugDescription)
            }
            nonisolated var overlaySlots: Set<PurahExternalSurfaceSlot> {
                [.drawerContainer]
            }

            func makeOverlay(context: PurahExternalSurfaceContext) -> some View {
                let stripeHex = context.params["stripeColor"] ?? "#FF00AA"
                VStack(spacing: 0) {
                    Rectangle()
                        .fill(Color(purahHex: stripeHex))
                        .frame(height: 8)
                    Spacer(minLength: 0)
                    Rectangle()
                        .fill(Color(purahHex: stripeHex))
                        .frame(height: 8)
                }
                .allowsHitTesting(false)
            }
        }

        private let sharedRenderer = CrimsonFrameRenderer()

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

        @_cdecl("purahThemeSupportedOverlaySlotsMask")
        public func purahThemeSupportedOverlaySlotsMask() -> UInt32 {
            PurahExternalThemeBridge.overlayMask(sharedRenderer)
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

        try themeSource.write(
            to: sourcesDir.appendingPathComponent("CrimsonFrameTheme.swift"),
            atomically: true,
            encoding: .utf8
        )

        // Isolated store & loader (never touches ~/Library/Application Support/Purah)
        let isolatedDefaults = TestDefaults.make(TestDefaults.uniqueName("ext_theme_e2e"))
        let isolatedStore = ThemePackStore(directoryURL: themesDir, userDefaults: isolatedDefaults)
        let isolatedLoader = ThemeDynamicLoader()
        let isolatedManager = ThemeManager(defaults: isolatedDefaults, packStore: isolatedStore)
        let registry = ThemeRendererRegistry.shared
        defer {
            isolatedLoader.unloadRenderer(id: rendererId, registry: registry)
        }

        let (installedPack, loadedRenderer) = try await ThemeJITCompiler.shared.compileAndInstallThemePackage(
            packageDir: packageDir,
            into: isolatedStore,
            loader: isolatedLoader,
            registry: registry,
            configuration: "debug",
            disableSandbox: true
        )

        #expect(installedPack.id == themeId)
        #expect(loadedRenderer.id == rendererId)
        #expect(loadedRenderer.rendersCustomChrome(for: .drawerContainer))
        #expect(!loadedRenderer.rendersCustomChrome(for: .tactileButton))
        #expect(registry.renderer(for: rendererId) != nil)
        #expect(isolatedStore.resolveBundleAssetURL(themeId: themeId, relativePath: "renderer.dylib") != nil)

        // Render PurahThemeMiniStageView at 2x Retina and verify vivid #FF00AA overlay pixels appear
        let renderedWithOverlay = try renderRetinaBitmap(
            PurahThemeMiniStageView(pack: installedPack),
            size: CGSize(width: 220, height: 64),
            isDark: true
        )
        let magentaPixelsWithOverlay = countVividMagentaPixels(in: renderedWithOverlay)
        #expect(
            magentaPixelsWithOverlay > 100,
            "Expected custom C-ABI overlay to paint vivid #FF00AA pixels at 2x Retina, found \(magentaPixelsWithOverlay)"
        )

        // Delete imported theme and verify atomic cleanup of bundle + ThemeRendererRegistry
        try isolatedManager.deleteImportedThemePack(
            id: themeId,
            loader: isolatedLoader,
            registry: registry
        )

        #expect(!isolatedStore.importedPacks.contains { $0.id == themeId })
        #expect(isolatedStore.resolveBundleAssetURL(themeId: themeId, relativePath: "renderer.dylib") == nil)
        #expect(registry.renderer(for: rendererId) == nil)
        #expect(!isolatedLoader.isLoaded(id: rendererId))

        // Re-rendering without the unregistered renderer must paint 0 magenta pixels
        let renderedAfterDelete = try renderRetinaBitmap(
            PurahThemeMiniStageView(pack: installedPack),
            size: CGSize(width: 220, height: 64),
            isDark: true
        )
        let magentaPixelsAfterDelete = countVividMagentaPixels(in: renderedAfterDelete)
        #expect(magentaPixelsAfterDelete == 0)
    }

    // MARK: - 5. All 5 Built-In Themes Parity & Distinct 2x Retina Audit

    @Test("All 5 built-in themes declare explicit surfaceSpecs, Sheikah resolves its rune renderer, and all render distinct 2x Retina Dark & Light snapshots")
    func testAllBuiltInThemesCompleteParityAndDistinctRetinaSnapshots() async throws {
        let builtIns = BuiltInThemePacks.all
        #expect(builtIns.map(\.id) == [
            "liquid-native",
            "obsidian-mono",
            "sheikah-slate",
            "daylight-paper",
            "tactile-studio"
        ])

        for pack in builtIns {
            let spec = try #require(
                pack.surfaceSpec,
                "Built-in theme '\(pack.id)' must declare an explicit non-nil surfaceSpec"
            )
            #expect(!spec.drawerStrokes.isEmpty, "\(pack.id) must declare explicit drawerStrokes")
            #expect(!spec.cardStrokes.isEmpty, "\(pack.id) must declare explicit cardStrokes")
            #expect(!spec.wellStrokes.isEmpty, "\(pack.id) must declare explicit wellStrokes")
            #expect(!spec.buttonStrokes.isEmpty, "\(pack.id) must declare explicit buttonStrokes")
        }

        // Verify Sheikah Slate resolves its registered SheikahRuneSurfaceRenderer across all 4 rune slots
        let sheikahSpec = try #require(BuiltInThemePacks.sheikahSlate.surfaceSpec)
        let sheikahBinding = try #require(sheikahSpec.renderer)
        #expect(sheikahBinding.rendererId == SheikahRuneSurfaceRenderer.rendererId)
        let sheikahRenderer = try #require(
            ThemeRendererRegistry.shared.renderer(for: sheikahBinding.rendererId)
        )
        #expect(sheikahRenderer is SheikahRuneSurfaceRenderer)
        let expectedRuneSlots: [PurahThemeSurfaceSlot] = [
            .drawerContainer, .elevatedCard, .recessedWell, .railBar
        ]
        for slot in expectedRuneSlots {
            #expect(
                sheikahRenderer.rendersCustomChrome(for: slot),
                "SheikahRuneSurfaceRenderer must render custom chrome for \(slot.rawValue)"
            )
            let sampleCtx = PurahThemeSurfaceRenderContext(
                themeId: BuiltInThemePacks.sheikahSlate.id,
                slot: slot,
                width: 180,
                height: 60,
                cornerRadius: 8,
                edge: slot == .drawerContainer ? .right : nil,
                isDark: true,
                isFocused: slot == .recessedWell,
                accentColorHex: "#00F5D4",
                primaryInkHex: "#EDF4F2",
                surfaceFillHex: "#0E1219",
                borderColorHex: "#D9A94E",
                borderWidth: 1.2,
                glowStrength: 0.48,
                seed: PurahThemeSurfaceRenderContext.deterministicSeed(
                    themeId: BuiltInThemePacks.sheikahSlate.id,
                    slot: slot
                )
            )
            #expect(
                sheikahRenderer.makeSurfaceOverlay(context: sampleCtx) != nil,
                "SheikahRuneSurfaceRenderer must produce an overlay view for \(slot.rawValue)"
            )
        }
        #expect(!sheikahRenderer.rendersCustomChrome(for: .tactileButton))

        // Render 2x Retina snapshots for all 5 built-in themes in both Dark and Light modes
        var darkSignatures: [String: UInt64] = [:]
        var lightSignatures: [String: UInt64] = [:]

        for pack in builtIns {
            let (darkStats, lightStats) = try autoreleasepool { () -> (BitmapStats, BitmapStats) in
                let darkRep = try renderRetinaBitmap(
                    PurahThemeMiniStageView(pack: pack),
                    size: CGSize(width: 220, height: 64),
                    isDark: true
                )
                let lightRep = try renderRetinaBitmap(
                    PurahThemeMiniStageView(pack: pack),
                    size: CGSize(width: 220, height: 64),
                    isDark: false
                )

                #expect(darkRep.pixelsWide == 440 && darkRep.pixelsHigh == 128)
                #expect(lightRep.pixelsWide == 440 && lightRep.pixelsHigh == 128)
                return (bitmapStats(in: darkRep), bitmapStats(in: lightRep))
            }

            #expect(darkStats.opaquePixelCount > 1_000, "\(pack.id) dark snapshot must be non-empty")
            #expect(lightStats.opaquePixelCount > 1_000, "\(pack.id) light snapshot must be non-empty")
            #expect(darkStats.distinctQuantizedColors > 4, "\(pack.id) dark snapshot must contain rich rendered chrome")
            #expect(lightStats.distinctQuantizedColors > 4, "\(pack.id) light snapshot must contain rich rendered chrome")
            #expect(
                darkStats.hash != lightStats.hash,
                "\(pack.id) Dark and Light snapshots must be visually distinct"
            )

            darkSignatures[pack.id] = darkStats.hash
            lightSignatures[pack.id] = lightStats.hash
            await Task.yield()
        }

        #expect(
            Set(darkSignatures.values).count == builtIns.count,
            "All 5 built-in themes must render distinct 2x Retina Dark snapshots"
        )
        #expect(
            Set(lightSignatures.values).count == builtIns.count,
            "All 5 built-in themes must render distinct 2x Retina Light snapshots"
        )
    }

    // MARK: - 6. Zero-Overhead Fast-Path, O(1) Texture Cache & 100-Pass Render Stability

    @Test("Parametric surfaces skip renderer lookup cleanly, texture cache preserves O(1) pointer identity, and DynamicABISurfaceRenderer executes 0 updates across 100 sub-0.1pt layout passes")
    func testZeroOverheadFastPathTextureCacheAnd100PassStability() throws {
        // 1. Fast-path custom renderer skip for parametric built-in packs
        let parametricPacks: [PurahThemePack] = [
            BuiltInThemePacks.liquidNative,
            BuiltInThemePacks.obsidianMono,
            BuiltInThemePacks.daylightPaper,
            BuiltInThemePacks.tactileStudio
        ]
        for pack in parametricPacks {
            let spec = try #require(pack.surfaceSpec)
            #expect(spec.renderer == nil, "\(pack.id) must stay on the zero-overhead parametric fast path")
            for isDark in [true, false] {
                let tokens = PurahSurfaceTokens(themePack: pack, colorScheme: isDark ? .dark : .light)
                #expect(tokens.surfaceSpec.renderer == nil)
                for slot in PurahThemeSurfaceSlot.allCases {
                    #expect(PurahSurfaceChromePolicy.activeChromeMode(tokens: tokens, slot: slot) == nil)
                    #expect(!PurahSurfaceChromePolicy.skipsParametricStrokes(tokens: tokens, slot: slot))
                    #expect(!PurahSurfaceChromePolicy.replacesAllChrome(tokens: tokens, slot: slot))
                }
            }
        }

        // 2. O(1) pointer identity (===) across repeated PurahMaterialTextureCache lookups
        #expect(PurahMaterialTextureCache.shared.tileImage(for: PurahNoiseGeneratorKind.none, isDark: true) == nil)
        #expect(PurahMaterialTextureCache.shared.tileImage(for: PurahNoiseGeneratorKind.none, isDark: false) == nil)

        for generator in PurahNoiseGeneratorKind.allCases where generator != .none {
            for isDark in [true, false] {
                let first = try #require(
                    PurahMaterialTextureCache.shared.tileImage(for: generator, isDark: isDark)
                )
                for _ in 0..<25 {
                    let repeated = try #require(
                        PurahMaterialTextureCache.shared.tileImage(for: generator, isDark: isDark)
                    )
                    #expect(
                        first === repeated,
                        "Expected O(1) CGImage pointer identity for \(generator.rawValue) (isDark: \(isDark))"
                    )
                }
            }
        }

        for pack in [BuiltInThemePacks.tactileStudio, BuiltInThemePacks.obsidianMono] {
            let textureSpec = try #require(pack.surfaceSpec?.texture)
            let initial = try #require(
                PurahMaterialTextureCache.shared.textureImage(
                    for: textureSpec,
                    themeId: pack.id,
                    isDark: true
                )
            )
            for _ in 0..<50 {
                let cached = try #require(
                    PurahMaterialTextureCache.shared.textureImage(
                        for: textureSpec,
                        themeId: pack.id,
                        isDark: true
                    )
                )
                #expect(initial.image === cached.image)
                #expect(!cached.isBundledAsset)
            }
        }

        // 3. DynamicABISurfaceRenderer executes 0 updates across 100 identical / sub-0.1pt layout passes
        QuantizedUpdateProbe.reset()

        let renderer = DynamicABISurfaceRenderer(
            id: "probe.stability.100",
            underlaySlotsMask: 0,
            overlaySlotsMask: PurahThemeABI.slotBit(for: .drawerContainer),
            createOverlayFn: probeCreateOverlay,
            updateViewFn: probeUpdateView
        )

        let model = QuantizedProbeModel()
        let hosting = NSHostingView(rootView: QuantizedProbeHostView(model: model, renderer: renderer))
        hosting.frame = NSRect(x: 0, y: 0, width: 240, height: 100)

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 240, height: 100),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        window.layoutIfNeeded()
        hosting.layoutSubtreeIfNeeded()
        pumpMainRunLoop(0.05)

        #expect(QuantizedUpdateProbe.createCount == 1)
        #expect(QuantizedUpdateProbe.updateCount == 0)

        for iteration in 1...100 {
            // Alternate between exact identical geometry and sub-0.1pt jitter (rounds to 200.0 x 80.0)
            let jitter: CGFloat = (iteration % 3 == 0)
                ? 0.0
                : (iteration % 2 == 0 ? 0.08 : -0.07)
            model.width = 200.0 + jitter
            model.height = 80.0 - jitter * 0.5
            model.tick = iteration
            hosting.needsLayout = true
            hosting.layoutSubtreeIfNeeded()
            if iteration % 10 == 0 {
                pumpMainRunLoop(0.005)
            }
        }
        pumpMainRunLoop(0.03)

        #expect(QuantizedUpdateProbe.createCount == 1)
        #expect(
            QuantizedUpdateProbe.updateCount == 0,
            "Expected 0 C-ABI updates across 100 identical/sub-0.1pt layout passes, got \(QuantizedUpdateProbe.updateCount)"
        )

        // Confirm genuine >= 0.5pt resize still propagates cleanly after the 100-pass burst
        model.width = 202.0
        hosting.layoutSubtreeIfNeeded()
        pumpMainRunLoop(0.05)
        #expect(QuantizedUpdateProbe.updateCount == 1)

        window.orderOut(nil)
    }

    // MARK: - 2x Retina Snapshot Helper

    private struct BitmapStats {
        let opaquePixelCount: Int
        let distinctQuantizedColors: Int
        let hash: UInt64
    }

    private func bitmapStats(in rep: NSBitmapImageRep) -> BitmapStats {
        var opaqueCount = 0
        var quantizedColors = Set<UInt32>()
        var fnvHash: UInt64 = 0xcbf29ce484222325

        // Sample on a 2px stride across the 2x Retina bitmap for fast, deterministic verification
        for y in stride(from: 0, to: rep.pixelsHigh, by: 2) {
            for x in stride(from: 0, to: rep.pixelsWide, by: 2) {
                guard let color = rep.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { continue }
                let r = UInt32((color.redComponent * 255.0).rounded())
                let g = UInt32((color.greenComponent * 255.0).rounded())
                let b = UInt32((color.blueComponent * 255.0).rounded())
                let a = UInt32((color.alphaComponent * 255.0).rounded())
                if a > 20 {
                    opaqueCount += 1
                    let qKey = ((r >> 3) << 10) | ((g >> 3) << 5) | (b >> 3)
                    quantizedColors.insert(qKey)
                }
                let packed = (r << 24) | (g << 16) | (b << 8) | a
                fnvHash ^= UInt64(packed)
                fnvHash = fnvHash &* 0x100000001b3
            }
        }
        return BitmapStats(
            opaquePixelCount: opaqueCount,
            distinctQuantizedColors: quantizedColors.count,
            hash: fnvHash
        )
    }

    private func renderRetinaBitmap<V: View>(
        _ view: V,
        size: CGSize,
        isDark: Bool
    ) throws -> NSBitmapImageRep {
        let appearance = try #require(NSAppearance(named: isDark ? .darkAqua : .aqua))
        let rootView = view
            .environment(\.colorScheme, isDark ? .dark : .light)
            .frame(width: size.width, height: size.height)

        let hosting = NSHostingView(rootView: rootView)
        hosting.frame = NSRect(origin: .zero, size: size)
        hosting.appearance = appearance

        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.isOpaque = false
        window.backgroundColor = .clear
        window.appearance = appearance
        window.contentView = hosting
        window.layoutIfNeeded()
        hosting.layoutSubtreeIfNeeded()
        pumpMainRunLoop(0.08)
        hosting.layoutSubtreeIfNeeded()

        let scale: CGFloat = 2.0
        let pixelW = Int((size.width * scale).rounded())
        let pixelH = Int((size.height * scale).rounded())
        let rep = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: pixelW,
            pixelsHigh: pixelH,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ))
        rep.size = size
        appearance.performAsCurrentDrawingAppearance {
            hosting.cacheDisplay(in: hosting.bounds, to: rep)
        }
        window.orderOut(nil)
        window.contentView = nil
        return rep
    }

    private func countVividMagentaPixels(in rep: NSBitmapImageRep) -> Int {
        var count = 0
        for y in 0..<rep.pixelsHigh {
            for x in 0..<rep.pixelsWide {
                guard let color = rep.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { continue }
                if color.alphaComponent > 0.7 &&
                    color.redComponent > 0.75 &&
                    color.greenComponent < 0.25 &&
                    color.blueComponent > 0.45 {
                    count += 1
                }
            }
        }
        return count
    }
}
