import Testing
import Foundation
import SwiftUI
import AppKit
@testable import PurahCore
@testable import PurahUI

private final class Phase1ObservationFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var stored = false

    var isSet: Bool {
        lock.lock()
        defer { lock.unlock() }
        return stored
    }

    func set() {
        lock.lock()
        stored = true
        lock.unlock()
    }
}

private struct Phase1ToolResult {
    let status: Int32
    let output: String
}

private let phase1RepoRoot = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()
    .deletingLastPathComponent()
    .deletingLastPathComponent()

private func runPhase1Tool(
    executable: URL,
    arguments: [String],
    workingDirectory: URL
) throws -> Phase1ToolResult {
    let process = Process()
    process.executableURL = executable
    process.arguments = arguments
    process.currentDirectoryURL = workingDirectory
    let pipe = Pipe()
    process.standardOutput = pipe
    process.standardError = pipe
    try process.run()
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    return Phase1ToolResult(
        status: process.terminationStatus,
        output: String(data: data, encoding: .utf8) ?? ""
    )
}

@Suite("Theme Microkernel Phase 1", .serialized)
@MainActor
struct ThemeMicrokernelPhase1Tests {
    private func makeStore(named name: String, defaults: UserDefaults) -> ThemePackStore {
        let directory = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("PurahThemeMicrokernelTests", isDirectory: true)
            .appendingPathComponent(name, isDirectory: true)
        try? FileManager.default.removeItem(at: directory)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return ThemePackStore(themesDirectory: directory, defaults: defaults)
    }

    @discardableResult
    private func writeThemeBundle(
        _ directory: URL,
        id: String,
        accentHex: String
    ) throws -> URL {
        let manifest = """
        {
          "schemaVersion": 3,
          "id": "\(id)",
          "name": "\(id)",
          "materialPreset": "frostedTonal",
          "borderStyle": "razorHairline",
          "typographyStyle": "sans",
          "podAccentPolicy": "perPod",
          "dark": {"primaryAccentHex": "\(accentHex)", "drawerFillHex": "#111111"},
          "light": {"primaryAccentHex": "\(accentHex)", "drawerFillHex": "#EEEEEE"}
        }
        """
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try manifest.write(to: directory.appendingPathComponent(ThemePackStore.bundleManifestFilename), atomically: true, encoding: .utf8)
        return directory
    }

    @Test("Revision-backed store makes resolved packs identity-stable until mutation")
    func testResolvedPackCacheAndRevision() {
        let defaults = TestDefaults.make(TestDefaults.uniqueName("theme_revision"))
        let store = makeStore(named: "revision", defaults: defaults)
        let before = store.activeThemePack
        let revisionBefore = store.stateRevision
        #expect(store.resolvedPack(for: BuiltInThemePacks.liquidNative.id) == before)

        store.setOverride(0.75, for: .drawerFillOpacity, themeId: BuiltInThemePacks.liquidNative.id)
        #expect(store.stateRevision > revisionBefore)
        #expect(store.resolvedPack(for: BuiltInThemePacks.liquidNative.id).dark?.drawerFillOpacity == 0.75)
        store.resetOverrides(for: BuiltInThemePacks.liquidNative.id)
        #expect(store.resolvedPack(for: BuiltInThemePacks.liquidNative.id) == before)
    }

    @Test("resolvedPack(for:) participates in Observation so views invalidate on override changes")
    func testResolvedPackObservationTracksOverrides() {
        let defaults = TestDefaults.make(TestDefaults.uniqueName("theme_observation"))
        let store = makeStore(named: "observation", defaults: defaults)
        let flag = Phase1ObservationFlag()

        withObservationTracking {
            _ = store.resolvedPack(for: BuiltInThemePacks.liquidNative.id)
        } onChange: {
            flag.set()
        }

        #expect(!flag.isSet)
        store.setOverride(0.6, for: .drawerFillOpacity, themeId: BuiltInThemePacks.liquidNative.id)
        #expect(flag.isSet)
        #expect(store.resolvedPack(for: BuiltInThemePacks.liquidNative.id).dark?.drawerFillOpacity == 0.6)
    }

    @Test("Theme and override mutations invalidate ThemeManager token cache")
    func testSurfaceTokensCacheInvalidation() {
        let defaults = TestDefaults.make(TestDefaults.uniqueName("theme_manager_cache"))
        let store = makeStore(named: "cache_invalidation", defaults: defaults)
        let manager = ThemeManager(defaults: defaults, packStore: store)
        manager.selectThemePack(id: BuiltInThemePacks.liquidNative.id)

        let darkBefore = manager.surfaceTokens(for: .dark)
        let lightBefore = manager.surfaceTokens(for: .light)
        #expect(darkBefore.isDark)
        #expect(!lightBefore.isDark)

        manager.setOverride(0.85, for: .drawerFillOpacity, themeId: BuiltInThemePacks.liquidNative.id)
        let darkAfterOverride = manager.surfaceTokens(for: .dark)
        let lightAfterOverride = manager.surfaceTokens(for: .light)
        #expect(darkAfterOverride.variant.drawerFillOpacity == 0.85)
        #expect(lightAfterOverride.variant.drawerFillOpacity == 0.85)

        manager.resetOverrides(for: BuiltInThemePacks.liquidNative.id)
        #expect(manager.surfaceTokens(for: .dark).variant.drawerFillOpacity == darkBefore.variant.drawerFillOpacity)

        manager.selectThemePack(id: BuiltInThemePacks.obsidianMono.id)
        let darkAfterThemeChange = manager.surfaceTokens(for: .dark)
        #expect(darkAfterThemeChange.themeId == BuiltInThemePacks.obsidianMono.id)
        #expect(darkAfterThemeChange.themePack != darkAfterOverride.themePack)

        // Verify PurahSurfaceTokens(colorScheme:) delegates directly to ThemeManager.shared without mutating global state.
        let sharedDark = ThemeManager.shared.surfaceTokens(for: .dark)
        let directDark = PurahSurfaceTokens(colorScheme: .dark)
        #expect(directDark.themeId == sharedDark.themeId)
        #expect(directDark.surface0 == sharedDark.surface0)
        #expect(directDark.variant.drawerFillOpacity == sharedDark.variant.drawerFillOpacity)

        let sharedLight = ThemeManager.shared.surfaceTokens(for: .light)
        let directLight = PurahSurfaceTokens(colorScheme: .light)
        #expect(directLight.themeId == sharedLight.themeId)
        #expect(directLight.surface0 == sharedLight.surface0)
        #expect(directLight.variant.drawerFillOpacity == sharedLight.variant.drawerFillOpacity)
    }

    @Test("Reload rejects bundles that escape the canonical themes directory")
    func testReloadRejectsEscapingThemeBundle() throws {
        let defaults = TestDefaults.make(TestDefaults.uniqueName("theme_escape"))
        let store = makeStore(named: "escape", defaults: defaults)
        let outside = FileManager.default.temporaryDirectory
            .appendingPathComponent("PurahEscapedTheme-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: outside) }
        _ = try writeThemeBundle(outside, id: "com.example.escaped", accentHex: "#FF3B30")

        let escapedLink = store.themesDirectory.appendingPathComponent("escaped.purahtheme")
        try FileManager.default.createSymbolicLink(at: escapedLink, withDestinationURL: outside)
        try Data("{bad".utf8).write(to: store.themesDirectory.appendingPathComponent("bad.purahtheme"))

        store.reloadImportedThemes()
        #expect(!store.importedPacks.contains { $0.id == "com.example.escaped" })
        let canonicalOutside = outside.resolvingSymlinksInPath().standardizedFileURL
        let canonicalThemes = store.themesDirectory.resolvingSymlinksInPath().standardizedFileURL
        #expect(canonicalOutside.path.hasPrefix(canonicalThemes.path) == false)
    }

    @Test("Decoded theme geometry clamps non-finite and excessive values")
    func testNonFiniteThemeJSONClamping() throws {
        let json = """
        {
          "schemaVersion": 3,
          "id": "com.example.finite",
          "name": "Finite",
          "materialPreset": "frostedTonal",
          "borderStyle": "razorHairline",
          "typographyStyle": "sans",
          "podAccentPolicy": "perPod",
          "geometry": {
            "drawerOuterRadius": 1.7976931348623157e308,
            "steppedOuterRadius": -8,
            "drawerPadding": 10000,
            "cardRadius": 8,
            "controlRadius": 6,
            "borderWidth": -1.7976931348623157e308
          },
          "dark": {"primaryAccentHex": "#2F6FED"},
          "light": {"primaryAccentHex": "#2F6FED"}
        }
        """
        let pack = try JSONDecoder().decode(PurahThemePack.self, from: Data(json.utf8))
        #expect(pack.geometry.drawerOuterRadius.isFinite)
        #expect(pack.geometry.drawerOuterRadius >= 0)
        #expect(pack.geometry.steppedOuterRadius == 0)
        #expect(pack.geometry.drawerPadding <= 512)
        #expect(pack.geometry.borderWidth.isFinite)
    }

    @Test("Built-in renderers cannot be replaced or unregistered")
    func testBuiltInRendererProtection() throws {
        let registry = ThemeRendererRegistry.shared
        let sheikahId = PurahThemeRendererBinding.sheikahRuneRendererId
        let replacement = DynamicABISurfaceRenderer(
            id: sheikahId,
            underlaySlotsMask: 0,
            overlaySlotsMask: 0
        )
        registry.register(replacement)
        #expect(registry.isBuiltInRenderer(id: sheikahId))
        registry.unregister(id: sheikahId)
        let renderer = try #require(registry.renderer(for: sheikahId))
        #expect(renderer is SheikahRuneSurfaceRenderer)
    }

    @Test("External SDKs typecheck in Swift 6 and the example plugin SDK stays byte-identical")
    func testExternalSDKTypecheckAndByteIdentity() throws {
        let pluginSDK = phase1RepoRoot
            .appendingPathComponent("Sources/PurahUI/Resources/PurahExternalPluginSDK.swift")
        let themeSDK = phase1RepoRoot
            .appendingPathComponent("Sources/PurahUI/Resources/PurahExternalThemeSDK.swift")
        let exampleSDK = phase1RepoRoot
            .appendingPathComponent("Examples/PurahExamplePlugin/Sources/PurahExamplePlugin/PurahExternalPluginSDK.swift")

        for sdk in [pluginSDK, themeSDK] {
            let result = try runPhase1Tool(
                executable: URL(fileURLWithPath: "/usr/bin/swiftc"),
                arguments: ["-swift-version", "6", "-typecheck", sdk.path],
                workingDirectory: phase1RepoRoot
            )
            #expect(result.status == 0, "\(sdk.lastPathComponent) failed Swift 6 typecheck:\n\(result.output)")
        }

        #expect(try Data(contentsOf: pluginSDK) == Data(contentsOf: exampleSDK))
    }

    @Test("External theme SDK slot masks and ABI version match the host, and hosted containers rebuild")
    func testExternalThemeSDKMaskAndHostRebuildContract() throws {
        let sdkURL = phase1RepoRoot
            .appendingPathComponent("Sources/PurahUI/Resources/PurahExternalThemeSDK.swift")
        let workDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("PurahThemeSDKParity-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: workDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: workDirectory) }

        let harnessURL = workDirectory.appendingPathComponent("main.swift")
        let executableURL = workDirectory.appendingPathComponent("parity-harness")
        let harness = """
        import Foundation

        let slots: [(String, UInt32)] = [
            ("drawerContainer", PurahExternalSurfaceSlot.drawerContainer.bitMask),
            ("elevatedCard", PurahExternalSurfaceSlot.elevatedCard.bitMask),
            ("recessedWell", PurahExternalSurfaceSlot.recessedWell.bitMask),
            ("tactileButton", PurahExternalSurfaceSlot.tactileButton.bitMask),
            ("railBar", PurahExternalSurfaceSlot.railBar.bitMask)
        ]
        for (name, mask) in slots {
            print("slot:\\(name):\\(mask)")
        }
        print("all:\\(PurahExternalSurfaceSlot.mask(for: Set(PurahExternalSurfaceSlot.allCases)))")
        let abi = PurahExternalThemeBridge.abiVersion()
        print("abi:\\(String(cString: abi))")
        """
        try harness.write(to: harnessURL, atomically: true, encoding: .utf8)

        let compile = try runPhase1Tool(
            executable: URL(fileURLWithPath: "/usr/bin/swiftc"),
            arguments: ["-swift-version", "6", sdkURL.path, harnessURL.path, "-o", executableURL.path],
            workingDirectory: phase1RepoRoot
        )
        #expect(compile.status == 0, "External theme SDK parity harness failed to compile:\n\(compile.output)")
        let run = try runPhase1Tool(
            executable: executableURL,
            arguments: [],
            workingDirectory: workDirectory
        )
        #expect(run.status == 0, "External theme SDK parity harness failed to run:\n\(run.output)")

        let slots = Dictionary(
            uniqueKeysWithValues: run.output.split(separator: "\n").compactMap { line -> (String, UInt32)? in
                let parts = line.split(separator: ":")
                guard parts.count == 3, parts[0] == "slot", let mask = UInt32(parts[2]) else { return nil }
                return (String(parts[1]), mask)
            }
        )
        let expectedSlots: [(PurahThemeSurfaceSlot, String)] = [
            (.drawerContainer, "drawerContainer"),
            (.elevatedCard, "elevatedCard"),
            (.recessedWell, "recessedWell"),
            (.tactileButton, "tactileButton"),
            (.railBar, "railBar")
        ]
        for (slot, name) in expectedSlots {
            #expect(slots[name] == PurahThemeABI.slotBit(for: slot), "Slot mask parity failed for \(name)")
        }
        let abiLine = run.output.split(separator: "\n").first { $0.hasPrefix("abi:") }
        let abi = abiLine.map { String($0.dropFirst("abi:".count)) }
        #expect(abi == PurahThemeABI.current)
        let allLine = run.output.split(separator: "\n").first { $0.hasPrefix("all:") }
        let allMask = allLine.flatMap { UInt32(String($0.dropFirst("all:".count))) }
        #expect(allMask == PurahThemeABI.allSlotsMask)

        let first = NSView(frame: NSRect(x: 0, y: 0, width: 40, height: 10))
        let second = NSView(frame: NSRect(x: 0, y: 0, width: 40, height: 10))
        let container = PassThroughThemeHostContainerView(hostedView: first)
        container.frame = NSRect(x: 0, y: 0, width: 60, height: 20)
        container.replaceHostedView(second)
        container.layoutSubtreeIfNeeded()
        #expect(container.hostedView === second)
        #expect(first.superview == nil)
        #expect(second.frame.size == container.bounds.size)
        #expect(container.hitTest(NSPoint(x: 10, y: 10)) == nil)
    }

    @Test("Plugin ABI C strings stay valid across autorelease drains and the 64-slot ring")
    func testPluginCStringPoolSurvivesAutoreleaseDrain() throws {
        let sdkURL = phase1RepoRoot
            .appendingPathComponent("Sources/PurahUI/Resources/PurahExternalPluginSDK.swift")
        let workDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("PurahCStringPoolProbe-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: workDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: workDirectory) }

        let harnessURL = workDirectory.appendingPathComponent("main.swift")
        let executableURL = workDirectory.appendingPathComponent("cstring-pool-probe")
        let harness = """
        import Foundation

        func require(_ condition: Bool, _ message: String) {
            if !condition { fatalError(message) }
        }

        let staticA = PurahCStringPool.internStatic("phase1-static")
        let staticB = PurahCStringPool.internStatic("phase1-static")
        require(staticA == staticB, "internStatic must be idempotent")
        require(String(cString: staticA) == "phase1-static", "interned string corrupted")

        guard let first = PurahCStringPool.publishTransient("phase1-first") else {
            fatalError("publishTransient returned nil")
        }
        autoreleasepool {
            require(String(cString: first) == "phase1-first", "first string died in autoreleasepool")
            guard let second = PurahCStringPool.publishTransient("phase1-second") else {
                fatalError("second publishTransient returned nil")
            }
            require(String(cString: second) == "phase1-second", "second string corrupted")
            require(String(cString: first) == "phase1-first", "first string overwritten too early")
        }
        require(String(cString: first) == "phase1-first", "first string died after autoreleasepool drain")

        for index in 0..<62 {
            _ = PurahCStringPool.publishTransient("phase1-filler-\\(index)")
        }
        require(String(cString: first) == "phase1-first", "first string overwritten before 64-slot wrap")
        print("ok")
        """
        try harness.write(to: harnessURL, atomically: true, encoding: .utf8)

        let compile = try runPhase1Tool(
            executable: URL(fileURLWithPath: "/usr/bin/swiftc"),
            arguments: ["-swift-version", "6", sdkURL.path, harnessURL.path, "-o", executableURL.path],
            workingDirectory: phase1RepoRoot
        )
        #expect(compile.status == 0, "Plugin SDK C-string harness failed to compile:\n\(compile.output)")
        let run = try runPhase1Tool(executable: executableURL, arguments: [], workingDirectory: workDirectory)
        #expect(run.status == 0, "Plugin SDK C-string harness failed at runtime:\n\(run.output)")
        #expect(run.output.contains("ok"))
    }

    @Test("Dynamic ABI contexts quantize NaN and infinite values safely")
    func testQuantizedABIRejectsNonFiniteValues() {
        let context = PurahThemeSurfaceRenderContext(
            themeId: "phase1",
            slot: .drawerContainer,
            width: .nan,
            height: .infinity,
            cornerRadius: -.infinity,
            edge: .left,
            isDark: true,
            accentColorHex: "#2F6FED",
            primaryInkHex: "#FFFFFF",
            surfaceFillHex: "#111111",
            borderColorHex: "#FFFFFF",
            borderWidth: .nan,
            glowStrength: .nan,
            seed: 7
        )
        let quantized = context.quantizedForABI()
        #expect(quantized.width == 0)
        #expect(quantized.height == 0)
        #expect(quantized.cornerRadius == 0)
        #expect(quantized.borderWidth == 0)
        #expect(quantized.glowStrength == 0)
        #expect(quantized.encodedSortedJSONString() != nil)
    }

    @Test("ABI quantization preserves sub-half-point border widths and finite glow values")
    func testQuantizedABIPreservesBorderWidthPrecision() {
        let context = PurahThemeSurfaceRenderContext(
            themeId: "phase1",
            slot: .drawerContainer,
            width: 100.25,
            height: 40.75,
            cornerRadius: 10.24,
            edge: .right,
            isDark: true,
            accentColorHex: "#2F6FED",
            primaryInkHex: "#FFFFFF",
            surfaceFillHex: "#111111",
            borderColorHex: "#FFFFFF",
            borderWidth: 0.8,
            glowStrength: 0.35,
            seed: 7
        )
        let quantized = context.quantizedForABI()
        #expect(quantized.width == 100.5)
        #expect(quantized.height == 41.0)
        #expect(quantized.cornerRadius == 10.0)
        #expect(abs(quantized.borderWidth - 0.8) < 0.000_001)
        #expect(abs(quantized.glowStrength - 0.35) < 0.000_001)
    }

    @Test("PostScript font names such as Menlo-Regular resolve through CoreText")
    func testPostScriptFontNameResolution() {
        #expect(PurahFontResolver.isFontInstalled("Menlo-Regular"))
        #expect(PurahFontResolver.isFontInstalled("Menlo"))
        #expect(!PurahFontResolver.isFontInstalled("Purah-Phase1-Not-A-Real-Font"))
    }

    @Test("Theme A and Theme B dynamic surface identities never collapse into one view")
    func testThemeABSwitchIdentity() {
        QuantizedUpdateProbe.reset()
        let first = DynamicABISurfaceRenderer(
            id: "phase1.theme.a",
            underlaySlotsMask: 0,
            overlaySlotsMask: PurahThemeABI.slotBit(for: .drawerContainer),
            createOverlayFn: probeCreateOverlay
        )
        let second = DynamicABISurfaceRenderer(
            id: "phase1.theme.b",
            underlaySlotsMask: 0,
            overlaySlotsMask: PurahThemeABI.slotBit(for: .drawerContainer),
            createOverlayFn: probeCreateOverlay
        )
        let context = PurahThemeSurfaceRenderContext(
            themeId: "phase1",
            slot: .drawerContainer,
            width: 100,
            height: 40,
            cornerRadius: 10,
            edge: .right,
            isDark: true,
            accentColorHex: "#2F6FED",
            primaryInkHex: "#FFFFFF",
            surfaceFillHex: "#111111",
            borderColorHex: "#FFFFFF",
            borderWidth: 1,
            glowStrength: 0,
            seed: 7
        )
        #expect(first.makeSurfaceOverlay(context: context) != nil)
        #expect(second.makeSurfaceOverlay(context: context) != nil)
        #expect(first.id != second.id)
        #expect(PurahThemeABI.slotBit(for: .drawerContainer) == 1)
        #expect(first.rendersCustomChrome(for: .drawerContainer, placement: .overlay))
        #expect(!first.rendersCustomChrome(for: .drawerContainer, placement: .underlay))
    }
}
