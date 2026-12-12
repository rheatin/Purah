// Tests/PurahCoreTests/ExternalPluginABITests.swift
import Testing
import Foundation
import SwiftUI
import AppKit
@testable import PurahCore
@testable import PurahUI

/// Pins the contract `Examples/PurahExamplePlugin` is built against.
///
/// The ABI is discovered purely through `dlsym` at runtime, so a host-side
/// rename (`purahCreateDrawerViewWithContext` → something else) would not fail
/// to compile — it would silently load a plugin that draws nothing. These
/// tests keep the documented symbol names and the context payload honest.
///
/// Serialized: two tests each compile and `dlopen` the same example plugin, and
/// a cold JIT cache makes both compile — loading two copies puts the same
/// Objective-C classes in the process twice, and the second copy's casts fail,
/// so its header accessory comes back nil. That is a property of the loader,
/// not of a plugin, so the tests must not run side by side.
@Suite("External Plugin ABI Contract", .serialized)
struct ExternalPluginABITests {

    private static let exampleRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .appendingPathComponent("Examples/PurahExamplePlugin/Sources/PurahExamplePlugin")

    private static let sdkFile = exampleRoot.appendingPathComponent("PurahExternalPluginSDK.swift")
    private static let pluginFile = exampleRoot.appendingPathComponent("PurahExamplePlugin.swift")
    private static let hostSDKFile = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .appendingPathComponent("Sources/PurahUI/Resources/PurahExternalPluginSDK.swift")
    private static let guides = ["docs/PLUGIN_DEVELOPMENT_GUIDE.md", "docs/PLUGIN_DEVELOPMENT_GUIDE_EN.md"]
        .map { URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent($0) }

    /// Pulls the string literals out of the SDK's `capabilities` array so the
    /// two vocabularies can be compared without compiling the copied SDK.
    private static func sdkCapabilities(at url: URL) throws -> [String] {
        let source = try String(contentsOf: url, encoding: .utf8)
        let marker = "public static let capabilities: [String] = ["
        let start = try #require(source.range(of: marker), "SDK has no capabilities array")
        let tail = source[start.upperBound...]
        let end = try #require(tail.range(of: "]"), "SDK capabilities array is unterminated")
        return tail[..<end.lowerBound]
            .split(separator: "\n")
            .compactMap { line in
                guard let open = line.firstIndex(of: "\""),
                      let close = line.lastIndex(of: "\""),
                      open < close else { return nil }
                return String(line[line.index(after: open)..<close])
            }
    }

    /// Derived from the loader's own table so a symbol cannot be added to one
    /// side and forgotten on the other.
    private static var requiredSymbols: [String] {
        PurahPluginABISymbols.all
            .filter { $0.requirement == .required && $0.exampleExports }
            .map(\.name)
    }

    /// Optional capability symbols. A plugin without them has no stepped mode
    /// and a static bar colour; the example exports them so the contract stays
    /// exercised end to end.
    private static var capabilitySymbols: [String] {
        PurahPluginABISymbols.all
            .filter { $0.requirement != .required && $0.exampleExports }
            .map(\.name)
    }

    @Test("The example plugin exports every symbol the host looks up")
    func testExamplePluginExportsABI() throws {
        // `purahSetHostActionBridge` ships in the SDK file, the rest in the plugin.
        let sources = [
            try String(contentsOf: Self.pluginFile, encoding: .utf8),
            try String(contentsOf: Self.sdkFile, encoding: .utf8)
        ]
        for symbol in Self.requiredSymbols + Self.capabilitySymbols {
            #expect(sources.contains { $0.contains("@_cdecl(\"\(symbol)\")") },
                    "Example plugin is missing @_cdecl(\"\(symbol)\")")
        }
    }

    @Test("ABI version negotiation accepts only current clean ABI v1")
    func testABIVersionCompatibility() {
        #expect(PurahPluginABI.current == "1")
        #expect(PurahPluginABI.isCompatible("1"))
        #expect(PurahPluginABI.isCompatible("1.0"))
        #expect(PurahPluginABI.isCompatible("1.7.2"))
        #expect(!PurahPluginABI.isCompatible("2"))
        #expect(!PurahPluginABI.isCompatible("3"))
        #expect(!PurahPluginABI.isCompatible("0"))
        #expect(!PurahPluginABI.isCompatible("abc"))
        #expect(!PurahPluginABI.isCompatible(""))
    }

    @Test("External plugins cannot claim a built-in id or poll faster than the floor")
    func testReservedIdsAndPollingFloor() {
        for id in PurahPluginFileStorage.reservedBuiltInIds {
            #expect(PurahPluginFileStorage.isValidPluginId(id))
            #expect(PurahPluginFileStorage.isReservedBuiltInId(id))
        }
        #expect(PurahPluginFileStorage.isReservedBuiltInId("VITALS"))
        #expect(!PurahPluginFileStorage.isReservedBuiltInId("com.example.focus"))
        #expect(PurahPluginManifest.minimumPollingInterval == 1.0)
    }

    /// The plugin decodes its own copy of the payload; if the host changes a
    /// field name the plugin's `PurahExternalContext` silently loses it.
    @Test("Context payload round-trips through the JSON the plugin decodes")
    func testContextPayloadShape() throws {
        let payload = PurahABIContextPayload(
            pluginId: "com.example.focus",
            edge: "right",
            railWidth: 8,
            slotHeight: 140,
            drawerWidth: 290,
            isExpanded: true,
            isPinned: false,
            isDark: true,
            accentColorHex: "#FF6B6B",
            storageDirectoryPath: "/tmp/purah-focus"
        )

        let data = try JSONEncoder().encode(payload)
        let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])

        for field in [
            "pluginId", "edge", "railWidth", "slotHeight", "drawerWidth",
            "isExpanded", "isPinned", "isDark", "accentColorHex", "storageDirectoryPath",
            "hostABIVersion", "capabilities"
        ] {
            #expect(object[field] != nil, "payload lost the '\(field)' field")
        }
        #expect(object["pluginId"] as? String == "com.example.focus")
        #expect(object["edge"] as? String == "right")
        #expect(object["hostABIVersion"] as? String == PurahPluginABI.current)
        #expect((object["capabilities"] as? [String])?.isEmpty == false)
    }

    /// The copied SDK must stay in step with the host's payload: the plugin is
    /// compiled against its own struct, so a drift here is a silent data loss.
    @Test("Copied SDK declares the same payload fields as the host")
    func testSDKMatchesHostPayload() throws {
        let sdk = try String(contentsOf: Self.sdkFile, encoding: .utf8)
        for field in [
            "pluginId", "edge", "railWidth", "slotHeight", "drawerWidth",
            "isExpanded", "isPinned", "isDark", "accentColorHex", "storageDirectoryPath",
            "visibleSubItemIds", "isDecomposed", "paletteStyle",
            "primaryAccentHex", "borderColorHex", "grantedPermissions",
            "hostABIVersion", "capabilities"
        ] {
            #expect(sdk.contains("let \(field):"),
                    "PurahExternalPluginSDK.swift is missing '\(field)'")
        }
        #expect(sdk.contains("PurahExternalThemeTokens"))
    }

    @Test("SDK copies remain byte-identical")
    func testSDKCopiesAreByteIdentical() throws {
        let hostData = try Data(contentsOf: Self.hostSDKFile)
        let exampleData = try Data(contentsOf: Self.sdkFile)
        #expect(hostData == exampleData)
    }

    @Test("The SDK's compile-time capability list matches the host's")
    func testCapabilityVocabularyMatchesSDK() throws {
        let host = try Self.sdkCapabilities(at: Self.hostSDKFile)
        let example = try Self.sdkCapabilities(at: Self.sdkFile)
        #expect(host == PurahPluginABI.capabilities)
        #expect(example == PurahPluginABI.capabilities)
        #expect(Set(host).count == host.count, "duplicate capability name")
    }

    @Test("The symbol table has no duplicate entries")
    func testSymbolTableIsUnique() {
        let names = PurahPluginABISymbols.all.map(\.name)
        #expect(Set(names).count == names.count)
        for descriptor in PurahPluginABISymbols.all {
            #expect(descriptor.name.hasPrefix("purah"))
        }
    }

    /// The guides are the only place a third-party developer sees the contract,
    /// so a symbol that exists in the table but not in a guide is effectively
    /// undocumented.
    @Test("Both development guides document every symbol and capability")
    func testGuidesTrackTheContract() throws {
        for guide in Self.guides {
            let text = try String(contentsOf: guide, encoding: .utf8)
            for symbol in PurahPluginABISymbols.all.map(\.name) {
                #expect(text.contains(symbol), "\(guide.lastPathComponent) omits '\(symbol)'")
            }
            for capability in PurahPluginABI.capabilities {
                #expect(text.contains(capability),
                        "\(guide.lastPathComponent) omits capability '\(capability)'")
            }
        }
    }

    @Test("Theme tokens resolve active packs and round-trip through JSON")
    @MainActor
    func testThemeTokensResolveAndRoundTrip() throws {
        let obsidian = PurahABIThemeTokens.resolve(
            pack: BuiltInThemePacks.obsidianMono,
            isDark: true
        )
        #expect(obsidian.themeId == "obsidian-mono")
        #expect(obsidian.cardRadius == 5)
        #expect(obsidian.uppercaseSectionLabels)
        #expect(obsidian.backdropMode == "opaqueMatte")
        #expect(obsidian.grainKind == "anodizedMetal")
        #expect(obsidian.railFinish == "machinedMetal")
        #expect(obsidian.elevatedSpecularStrength == BuiltInThemePacks.obsidianMono.physics.elevatedSpecularStrength)

        let tactile = PurahABIThemeTokens.resolve(
            pack: BuiltInThemePacks.tactileStudio,
            isDark: false
        )
        #expect(tactile.themeId == "tactile-studio")
        #expect(tactile.materialPreset == "neumorphicSoft")
        #expect(tactile.borderStyle == "neumorphicExtruded")
        #expect(tactile.backdropMode == "opaqueMatte")
        #expect(tactile.grainKind == "ceramicMatte")
        #expect(tactile.railFinish == "moldedSilicone")

        let daylight = PurahABIThemeTokens.resolve(
            pack: BuiltInThemePacks.daylightPaper,
            isDark: false
        )
        #expect(daylight.cjkFontFamily == "Songti SC")
        #expect(daylight.borderStyle == "bevelTactile")
        #expect(daylight.backdropMode == "opaqueMatte")
        #expect(daylight.grainKind == "cottonPaper")
        #expect(daylight.railFinish == "paperBookmark")
        #expect(daylight.specularBorderHex == "#FFFDF8")

        let data = try JSONEncoder().encode(daylight)
        let decoded = try JSONDecoder().decode(PurahABIThemeTokens.self, from: data)
        #expect(decoded == daylight)

        // Legacy ABI v1 token payload without v2 physics keys still decodes cleanly
        let legacyTokensJSON = """
        {"themeId":"custom","materialPreset":"frostedTonal","borderStyle":"razorHairline","typographyStyle":"sans","surface0Hex":"#101010","cardFillHex":"#181818","cardFillOpacity":0.9,"controlFillHex":"#202020","controlFillOpacity":0.8,"hairlineBorderHex":"#FFFFFF","hairlineBorderOpacity":0.1,"primaryInkHex":"#FFFFFF","secondaryInkHex":"#AAAAAA","primaryAccentHex":"#FFFFFF","warningAccentHex":"#FF9F0A","dangerAccentHex":"#FF3B30","successAccentHex":"#30D158","cardRadius":8,"controlRadius":5,"borderWidth":1,"titleTracking":0,"labelTracking":0,"uppercaseSectionLabels":false}
        """
        let legacyDecoded = try JSONDecoder().decode(PurahABIThemeTokens.self, from: Data(legacyTokensJSON.utf8))
        #expect(legacyDecoded.themeId == "custom")
        #expect(legacyDecoded.backdropMode == nil)
        #expect(legacyDecoded.railFinish == nil)
    }

    @Test("Legacy context JSON without theme decodes with nil theme")
    func testLegacyContextJSONDecodesWithoutTheme() throws {
        let payload = PurahABIContextPayload(
            pluginId: "com.example.focus",
            edge: "right",
            railWidth: 8,
            slotHeight: 140,
            drawerWidth: 290,
            isExpanded: true,
            isPinned: false,
            isDark: true,
            accentColorHex: "#FF6B6B",
            storageDirectoryPath: "/tmp/purah-focus"
        )
        let data = try JSONEncoder().encode(payload)
        let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(object["theme"] == nil)
        let decoded = try JSONDecoder().decode(PurahABIContextPayload.self, from: data)
        #expect(decoded.theme == nil)
    }

    @Test("Host action names used by the SDK are all handled by the loader")
    func testHostActionCoverage() throws {
        let sdk = try String(contentsOf: Self.sdkFile, encoding: .utf8)
        let loaderSource = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Sources/PurahUI/Plugins/PluginDynamicLoader.swift")
        let loader = try String(contentsOf: loaderSource, encoding: .utf8)

        // Actions the SDK can dispatch: `action: "<name>"` in PurahHostBridge.
        let actions = ["expand", "dismiss", "togglePin", "showToast",
                       "showWarning", "openSettings", "performHaptic",
                       "requestLayoutRecalculation", "refresh", "setAlert",
                       "clearAlert", "showContextMenu", "setDecomposed",
                       "askAI", "handoff_send"]
        for action in actions {
            #expect(sdk.contains("action: \"\(action)\""),
                    "SDK no longer dispatches '\(action)' — update this list")
            #expect(loader.contains("case \"\(action)\""),
                    "Host does not handle the '\(action)' action the SDK can send")
        }
    }

    private static var builtExampleDylib: URL? {
        let candidates = [
            "Examples/PurahExamplePlugin/.build/release/libPurahExamplePlugin.dylib",
            "Examples/PurahExamplePlugin/.build/debug/libPurahExamplePlugin.dylib"
        ]
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        return candidates
            .map { root.appendingPathComponent($0) }
            .first { FileManager.default.fileExists(atPath: $0.path) }
    }

    private static func isolatedDylibCopy(_ source: URL) throws -> (url: URL, directory: URL) {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("purah-abi-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let copy = directory.appendingPathComponent(source.lastPathComponent)
        try FileManager.default.copyItem(at: source, to: copy)
        return (copy, directory)
    }

    /// End-to-end through the host loader, minus the `swift build` step. Each
    /// test loads a unique copy because the loader deliberately refuses a
    /// second load of a path already resident in the process. Skips when the
    /// example has not been compiled yet
    /// (`cd Examples/PurahExamplePlugin && swift build -c release`).
    @Test("The compiled example plugin dlopens and builds both views",
          .enabled(if: ExternalPluginABITests.builtExampleDylib != nil,
                   "Build Examples/PurahExamplePlugin first"))
    @MainActor
    func testExamplePluginLoadsThroughHostLoader() async throws {
        let sourceDylib = try #require(Self.builtExampleDylib)
        let isolated = try Self.isolatedDylibCopy(sourceDylib)
        defer { try? FileManager.default.removeItem(at: isolated.directory) }
        let plugin = try PluginDynamicLoader.shared.loadPlugin(from: isolated.url)
        defer { PluginDynamicLoader.shared.unloadPlugin(id: plugin.manifest.id) }

        #expect(plugin.manifest.id == "com.example.focus")
        #expect(plugin.manifest.displayName == "Zen Counter")
        #expect(plugin.manifest.defaultEdge == .right)

        let store = PurahWorkspaceStore()
        let pod = plugin.manifest.makeDefaultSlotPod(isEnabled: true)
        store.pods.append(pod)
        PluginDynamicLoader.shared.registerStore(store, for: plugin.manifest.id)
        store.registerCapabilityProvider(plugin)

        let context = PurahPluginContext(
            pod: pod,
            edge: .right,
            railWidth: 8,
            slotHeight: 140,
            drawerWidth: 290,
            isExpanded: true,
            isPinned: false,
            accentColor: .blue,
            palette: ThemeManager.shared.palette,
            store: store,
            requestExpand: {},
            requestDismiss: {},
            togglePin: {}
        )

        // Both factories cross the C boundary and must return real NSViews —
        // a NULL return is exactly what a broken ABI looks like at runtime.
        _ = plugin.makeRailBarView(context: context)
        _ = plugin.makeDrawerView(context: context)

        #expect(store.minimumDrawerHeight(for: plugin.manifest.id) > 0)
    }

    /// End-to-end stepped mode: the chips come from the plugin's own JSON, and
    /// the policy it declared at load time is what the container uses.
    @Test("A dynamic plugin contributes stepped items and its own policy",
          .enabled(if: ExternalPluginABITests.builtExampleDylib != nil,
                   "Build Examples/PurahExamplePlugin first"))
    @MainActor
    func testDynamicSteppedMode() async throws {
        let sourceDylib = try #require(Self.builtExampleDylib)
        let isolated = try Self.isolatedDylibCopy(sourceDylib)
        defer { try? FileManager.default.removeItem(at: isolated.directory) }
        let plugin = try PluginDynamicLoader.shared.loadPlugin(from: isolated.url)
        defer { PluginDynamicLoader.shared.unloadPlugin(id: plugin.manifest.id) }

        let store = PurahWorkspaceStore(
            userDefaults: TestDefaults.make("test_abi_stepped")
        )
        let pod = plugin.manifest.makeDefaultSlotPod(isEnabled: true)
        store.pods.append(pod)
        PluginDynamicLoader.shared.registerStore(store, for: plugin.manifest.id)
        store.registerCapabilityProvider(plugin)

        let context = PurahPluginContext(
            pod: pod,
            edge: .right,
            railWidth: 8,
            slotHeight: 140,
            drawerWidth: 290,
            isExpanded: true,
            isPinned: false,
            accentColor: .blue,
            palette: ThemeManager.shared.palette,
            store: store,
            requestExpand: {},
            requestDismiss: {},
            togglePin: {}
        )

        #expect(plugin.supportedDrawerModes.contains(.stepped))

        let items = plugin.steppedItems(context: context)
        #expect(items.count == 3)
        #expect(items.allSatisfy { !$0.id.isEmpty && !$0.title.isEmpty })
        #expect(items.first?.gaugeRatio != nil)

        // The declared policy is read at load time, not from the manifest.
        #expect(plugin.decomposedPolicy.maxRailItems == 3)
        #expect(plugin.decomposedPolicy.minChipHeight == 56.0)

        // External plugins never own the stepped card shell (`makeSteppedDrawerView` is nil);
        // instead they provide `makeSteppedDrawerContent` and `makeSteppedRowAccessory` inside the host card.
        let firstId = try #require(items.first?.id)
        #expect(plugin.makeSteppedDrawerView(subItemId: firstId, context: context) == nil)
        #expect(plugin.makeSteppedDrawerContent(subItemId: firstId, context: context) != nil)
        #expect(plugin.makeSteppedRowAccessory(subItemId: firstId, context: context) != nil)
        #expect(plugin.makeSteppedDrawerContent(subItemId: "nope", context: context) == nil)

        // The cache lets the layout engine answer before any render happens.
        #expect(plugin.subItemCount(store: store) == 3)
        #expect(plugin.subItemId(at: 0, store: store) == firstId)

        // Capabilities the host answers itself, from the cached chips and the
        // manifest — no extra ABI symbols required.
        #expect(plugin.hasPinnedChild(store: store) == false)
        store.togglePinItem(id: firstId)
        #expect(plugin.hasPinnedChild(store: store) == true)
        #expect(plugin.ownsSubItemId(firstId, store: store))

        // Manifest-declared dimensions reach the plugin.
        #expect(plugin.minimumDrawerHeight(store: store) > 0)

        // The host owns polling: the example declares an interval and exports
        // the tick, so the registry will schedule it.
        #expect(plugin.preferredPollingInterval == 5.0)
        await plugin.onPollingTick(store: store)

        // Declarative host-owned header accessory & trailing items.
        #expect(plugin.headerAccessory(context: context) != nil)
        #expect(!plugin.headerTrailingItems(context: context).isEmpty)
    }

    @Test("A plugin with no stepped symbols reports composite only")
    @MainActor
    func testNoSteppedSymbolsMeansComposite() {
        let plugin = DynamicABIPodPlugin(manifest: PurahPluginManifest(
            id: "com.example.composite",
            displayName: "Composite Only",
            systemIcon: "square",
            description: "No stepped symbols",
            defaultEdge: .right,
            preferredZone: .glance,
            defaultColorHex: "#888888"
        ))

        #expect(plugin.supportedDrawerModes == [.composite])
        #expect(plugin.decomposedPolicy == .standardComposite)
        #expect(plugin.usesAdaptiveTelemetryColor == false)
        #expect(!plugin.isDecomposed)
    }

    @Test("Declarative settings schema decodes from JSON and models construct accurately")
    @MainActor
    func testDeclarativeSettingsSchema() throws {
        let sampleJSON = """
        [
            {
                "id": "general",
                "title": "General Settings",
                "subtitle": "Basic configurations",
                "icon": "gearshape.fill",
                "iconColorHex": "#00B4D8",
                "items": [
                    {
                        "id": "enableSound",
                        "title": "Sound Effects",
                        "type": "toggle",
                        "boolValue": true
                    },
                    {
                        "id": "dailyGoal",
                        "title": "Daily Goal",
                        "type": "stepper",
                        "doubleValue": 2000.0,
                        "minValue": 500.0,
                        "maxValue": 5000.0,
                        "step": 250.0,
                        "badgeText": "2000 ml"
                    },
                    {
                        "id": "themeMode",
                        "title": "Theme Style",
                        "type": "pills",
                        "stringValue": "dark",
                        "options": [
                            {"id": "dark", "title": "Dark Mode"},
                            {"id": "light", "title": "Light Mode"}
                        ]
                    }
                ]
            }
        ]
        """
        let sections = PurahPluginSettingSection.decodeList(sampleJSON)
        #expect(sections.count == 1)
        #expect(sections.first?.items.count == 3)
        #expect(sections.first?.items[0].type == "toggle")
        #expect(sections.first?.items[0].boolValue == true)
        #expect(sections.first?.items[1].type == "stepper")
        #expect(sections.first?.items[1].doubleValue == 2000.0)
        #expect(sections.first?.items[2].type == "pills")
        #expect(sections.first?.items[2].options?.count == 2)
    }

    @Test("Scaffold generator exports 3-arg purahOnSettingChanged and loads canonical SDK from PurahUI resources")
    @MainActor
    func testScaffoldCanonicalSDKAndThreeArgSettingCallback() throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("purah-scaffold-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let options = PurahPluginScaffoldOptions(
            pluginId: "demo-abi-check",
            displayName: "Demo ABI Check",
            author: "Purah Tests",
            description: "Verifies canonical SDK and 3-arg setting callback",
            systemIcon: "bolt.fill",
            defaultColorHex: "#00B4D8"
        )
        let packageDir = try PurahPluginScaffoldGenerator.generatePackage(options: options, in: tempRoot)

        let pluginSwift = try String(
            contentsOf: packageDir.appendingPathComponent("Sources/DemoABICheck/DemoABICheck.swift"),
            encoding: .utf8
        )
        #expect(pluginSwift.contains("public func purahOnSettingChanged(contextJSON: UnsafePointer<CChar>, key: UnsafePointer<CChar>, value: UnsafePointer<CChar>)"))

        let generatedSDK = try String(
            contentsOf: packageDir.appendingPathComponent("Sources/DemoABICheck/PurahExternalPluginSDK.swift"),
            encoding: .utf8
        )
        let canonicalSDK = try PurahPluginScaffoldGenerator.canonicalSDKSource()
        #expect(generatedSDK == canonicalSDK)
        #expect(canonicalSDK.contains("PurahHostBridge"))

        // Pin that Examples/PurahExamplePlugin's SDK copy stays byte-identical to PurahUI's canonical resource.
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let exampleSDKURL = repoRoot.appendingPathComponent(
            "Examples/PurahExamplePlugin/Sources/PurahExamplePlugin/PurahExternalPluginSDK.swift"
        )
        let exampleSDK = try String(contentsOf: exampleSDKURL, encoding: .utf8)
        #expect(canonicalSDK == exampleSDK)
    }

    @Test("PluginDynamicLoader isolates installed path persistence to injected UserDefaults")
    @MainActor
    func testPluginDynamicLoaderIsolatedUserDefaults() {
        let suiteName = "purah.test.dynamic-loader.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let loader = PluginDynamicLoader(userDefaults: defaults)
        loader.rememberInstalled(path: "/tmp/libDemo.dylib", packagePath: "/tmp/DemoPkg", for: "demo-plugin")
        #expect(loader.installedPackagePath(for: "demo-plugin") == "/tmp/DemoPkg")

        let reloaded = PluginDynamicLoader(userDefaults: defaults)
        #expect(reloaded.installedPackagePath(for: "demo-plugin") == "/tmp/DemoPkg")

        reloaded.forgetInstalled(id: "demo-plugin")
        #expect(reloaded.installedPackagePath(for: "demo-plugin") == nil)
    }

    @Test("PluginStorageScanner measures plugin roots directly from PurahCore")
    func testPluginStorageScannerInPurahCore() throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("purah-storage-scan-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let pluginsBase = tempRoot.appendingPathComponent("Plugins", isDirectory: true)
        let dataDir = pluginsBase.appendingPathComponent("sample-pod/data", isDirectory: true)
        try FileManager.default.createDirectory(at: dataDir, withIntermediateDirectories: true)
        try Data("hello".utf8).write(to: dataDir.appendingPathComponent("state.json"))

        let roots = PluginStorageRoots(
            pluginsBase: pluginsBase,
            clipboard: tempRoot.appendingPathComponent("Clipboard", isDirectory: true),
            vitals: tempRoot.appendingPathComponent("Vitals", isDirectory: true)
        )
        let measurement = try #require(PluginStorageScanner.measure(pluginId: "sample-pod", roots: roots))
        #expect(measurement.dataBytes > 0)
        #expect(measurement.cacheBytes == 0)
    }

    // MARK: - C-ABI v1.1 Capabilities & SDK Parity

    private final class ABIV11CallbackBox {
        nonisolated(unsafe) static var activityCString: UnsafeMutablePointer<CChar>?
        nonisolated(unsafe) static var menuItemsCString: UnsafeMutablePointer<CChar>?
        nonisolated(unsafe) static var lastMenuContextJSON: String?
        nonisolated(unsafe) static var receivedMenuActionIds: [String] = []
        nonisolated(unsafe) static var acknowledgeCallCount: Int = 0

        static func reset() {
            if let p = activityCString { free(p); activityCString = nil }
            if let p = menuItemsCString { free(p); menuItemsCString = nil }
            lastMenuContextJSON = nil
            receivedMenuActionIds = []
            acknowledgeCallCount = 0
        }

        static func setActivity(_ raw: String?) {
            if let p = activityCString { free(p); activityCString = nil }
            if let raw { activityCString = strdup(raw) }
        }

        static func setMenuItemsJSON(_ json: String?) {
            if let p = menuItemsCString { free(p); menuItemsCString = nil }
            if let json { menuItemsCString = strdup(json) }
        }
    }

    private static let testActivityFn: @convention(c) () -> UnsafePointer<CChar>? = {
        ABIV11CallbackBox.activityCString.map { UnsafePointer($0) }
    }

    private static let testMenuItemsFn: @convention(c) (UnsafePointer<CChar>) -> UnsafePointer<CChar>? = { ctxPtr in
        ABIV11CallbackBox.lastMenuContextJSON = String(cString: ctxPtr)
        return ABIV11CallbackBox.menuItemsCString.map { UnsafePointer($0) }
    }

    private static let testOnMenuActionFn: @convention(c) (UnsafePointer<CChar>, UnsafePointer<CChar>) -> Void = { ctxPtr, actionPtr in
        ABIV11CallbackBox.lastMenuContextJSON = String(cString: ctxPtr)
        ABIV11CallbackBox.receivedMenuActionIds.append(String(cString: actionPtr))
    }

    private static let testAcknowledgeAlertsFn: @convention(c) () -> Void = {
        ABIV11CallbackBox.acknowledgeCallCount += 1
    }

    @MainActor
    private static func makeTestContext(
        pod: SlotPod,
        store: PurahWorkspaceStore
    ) -> PurahPluginContext {
        PurahPluginContext(
            pod: pod,
            edge: .right,
            railWidth: 8,
            slotHeight: 140,
            drawerWidth: 290,
            isExpanded: true,
            isPinned: false,
            accentColor: .blue,
            palette: ThemeManager.shared.palette,
            store: store,
            requestExpand: {},
            requestDismiss: {},
            togglePin: {}
        )
    }

    @Test("ABI v1.1 registers additive optional symbols, capabilities, and SDK helpers")
    func testABIV11SymbolAndSDKParity() throws {
        let symbolNames = Set(PurahPluginABISymbols.all.map(\.name))
        for symbol in [
            PurahPluginABISymbols.activityState,
            PurahPluginABISymbols.contextMenuItems,
            PurahPluginABISymbols.onContextMenuAction,
            PurahPluginABISymbols.acknowledgeAllAlerts
        ] {
            #expect(symbolNames.contains(symbol), "Missing ABI v1.1 symbol '\(symbol)'")
        }

        for capability in ["rail.activity", "rail.refresh", "alerts.pod", "contextMenu.custom"] {
            #expect(PurahPluginABI.capabilities.contains(capability), "Missing capability '\(capability)'")
        }

        let hostSDK = try String(contentsOf: Self.hostSDKFile, encoding: .utf8)
        let exampleSDK = try String(contentsOf: Self.sdkFile, encoding: .utf8)
        #expect(hostSDK == exampleSDK)
        for token in [
            "struct PurahExternalMenuItem",
            "func refresh(pluginId:",
            "func setAlert(",
            "func clearAlert(",
            "func showContextMenu(",
            "func purahExternalAutoFocusTextField(trigger: Int, selectAll: Bool = false)",
            "struct PurahExternalTwoTapConfirmButton"
        ] {
            #expect(hostSDK.contains(token), "PurahExternalPluginSDK.swift is missing '\(token)'")
        }
    }

    @Test("Bridge refresh action bumps @Observable renderRevision without rebuilding windows")
    @MainActor
    func testRefreshBumpsRenderRevisionWithoutWindowRebuild() {
        let pluginId = "com.test.abi.refresh.\(UUID().uuidString.prefix(8))"
        let store = PurahWorkspaceStore(userDefaults: TestDefaults.make("test_abi_refresh"))
        let manifest = PurahPluginManifest(
            id: pluginId,
            displayName: "Refresh Test",
            systemIcon: "arrow.clockwise",
            description: "Tests lightweight push refresh",
            defaultEdge: .right,
            preferredZone: .glance,
            defaultColorHex: "#00D1FF"
        )
        let plugin = DynamicABIPodPlugin(manifest: manifest)
        let pod = manifest.makeDefaultSlotPod(isEnabled: true)
        store.pods.append(pod)

        PluginRegistry.shared.register(plugin, store: store)
        PluginDynamicLoader.shared.registerStore(store, for: pluginId)
        PluginDynamicLoader.shared.markLoadedForTesting(id: pluginId)
        defer {
            PluginDynamicLoader.shared.unmarkLoadedForTesting(id: pluginId)
            PluginRegistry.shared.unregister(id: pluginId, store: store)
        }

        var rebuildCount = 0
        store.onWindowsRebuildNeeded = { rebuildCount += 1 }
        let context = Self.makeTestContext(pod: pod, store: store)

        final class ObservationFlags: @unchecked Sendable {
            private let lock = NSLock()
            private var hit: Set<String> = []

            func mark(_ key: String) {
                lock.lock()
                hit.insert(key)
                lock.unlock()
            }

            func contains(_ key: String) -> Bool {
                lock.lock()
                defer { lock.unlock() }
                return hit.contains(key)
            }
        }

        let startRevision = plugin.renderRevision
        let flags = ObservationFlags()

        withObservationTracking {
            _ = plugin.railBarDescriptor(context: context)
        } onChange: { flags.mark("rail") }
        withObservationTracking {
            _ = plugin.dynamicBarColor(context: context)
        } onChange: { flags.mark("color") }
        withObservationTracking {
            _ = plugin.steppedItems(context: context)
        } onChange: { flags.mark("stepped") }
        withObservationTracking {
            _ = plugin.activity(store: store)
        } onChange: { flags.mark("activity") }
        withObservationTracking {
            _ = plugin.headerAccessory(context: context)
        } onChange: { flags.mark("accessory") }
        withObservationTracking {
            _ = plugin.headerTrailingItems(context: context)
        } onChange: { flags.mark("trailing") }

        PluginDynamicLoader.shared.handleExternalPluginAction(
            pluginId: pluginId,
            action: "refresh",
            payload: nil
        )

        #expect(plugin.renderRevision == startRevision + 1)
        #expect(rebuildCount == 0)
        #expect(flags.contains("rail"))
        #expect(flags.contains("color"))
        #expect(flags.contains("stepped"))
        #expect(flags.contains("activity"))
        #expect(flags.contains("accessory"))
        #expect(flags.contains("trailing"))
    }

    @Test("Bridge setAlert, clearAlert, and purahAcknowledgeAllAlerts honor supportsAlerts gate")
    @MainActor
    func testCompositePodAlertLifecycle() throws {
        ABIV11CallbackBox.reset()
        defer { ABIV11CallbackBox.reset() }

        let store = PurahWorkspaceStore(userDefaults: TestDefaults.make("test_abi_alerts"))
        store.isAlertMasterEnabled = true
        store.alertChannels = Set(AlertChannel.allCases)
        var deliveredToasts: [String] = []
        store.onAlertToast = { msg, _ in deliveredToasts.append(msg) }

        // 1. Plugin without supportsAlerts cannot trigger alerts.
        let silentId = "com.test.abi.silent.\(UUID().uuidString.prefix(8))"
        let silentManifest = PurahPluginManifest(
            id: silentId,
            displayName: "Silent",
            systemIcon: "bell.slash",
            description: "No alerts declared",
            defaultEdge: .right,
            preferredZone: .glance,
            defaultColorHex: "#888888",
            supportsAlerts: false
        )
        let silentPlugin = DynamicABIPodPlugin(manifest: silentManifest)
        store.pods.append(silentManifest.makeDefaultSlotPod(isEnabled: true))
        PluginRegistry.shared.register(silentPlugin, store: store)
        PluginDynamicLoader.shared.registerStore(store, for: silentId)
        PluginDynamicLoader.shared.markLoadedForTesting(id: silentId)
        defer {
            PluginDynamicLoader.shared.unmarkLoadedForTesting(id: silentId)
            PluginRegistry.shared.unregister(id: silentId, store: store)
        }

        PluginDynamicLoader.shared.handleExternalPluginAction(
            pluginId: silentId,
            action: "setAlert",
            payload: #"{"id":"a1","title":"Blocked","message":"Should not fire"}"#
        )
        #expect(!store.isPodAlerting(podId: silentId))
        #expect(deliveredToasts.isEmpty)

        // 2. Plugin declaring supportsAlerts == true activates, clears, and acknowledges cleanly.
        let alertId = "com.test.abi.alerting.\(UUID().uuidString.prefix(8))"
        let alertManifest = PurahPluginManifest(
            id: alertId,
            displayName: "Alerting",
            systemIcon: "bell.fill",
            description: "Declares supportsAlerts",
            defaultEdge: .right,
            preferredZone: .glance,
            defaultColorHex: "#FF3B30",
            supportsAlerts: true
        )
        let alertPlugin = DynamicABIPodPlugin(
            manifest: alertManifest,
            acknowledgeAllAlertsFn: Self.testAcknowledgeAlertsFn
        )
        let pod = alertManifest.makeDefaultSlotPod(isEnabled: true)
        store.pods.append(pod)
        PluginRegistry.shared.register(alertPlugin, store: store)
        PluginDynamicLoader.shared.registerStore(store, for: alertId)
        PluginDynamicLoader.shared.markLoadedForTesting(id: alertId)
        defer {
            PluginDynamicLoader.shared.unmarkLoadedForTesting(id: alertId)
            PluginRegistry.shared.unregister(id: alertId, store: store)
        }

        PluginDynamicLoader.shared.handleExternalPluginAction(
            pluginId: alertId,
            action: "setAlert",
            payload: #"{"id":"cpu","title":"CPU","message":"98%"}"#
        )
        #expect(store.isPodAlerting(podId: alertId))
        #expect(deliveredToasts == ["CPU: 98%"])

        PluginDynamicLoader.shared.handleExternalPluginAction(
            pluginId: alertId,
            action: "setAlert",
            payload: #"{"id":"mem","title":"Memory","message":"95%"}"#
        )
        PluginDynamicLoader.shared.handleExternalPluginAction(
            pluginId: alertId,
            action: "clearAlert",
            payload: #"{"id":"cpu"}"#
        )
        #expect(store.isPodAlerting(podId: alertId))

        PluginDynamicLoader.shared.handleExternalPluginAction(
            pluginId: alertId,
            action: "clearAlert",
            payload: #"{"id":"mem"}"#
        )
        #expect(!store.isPodAlerting(podId: alertId))

        // Re-trigger bare alert and acknowledge via DynamicABIPodPlugin.acknowledgeAllAlerts
        PluginDynamicLoader.shared.handleExternalPluginAction(
            pluginId: alertId,
            action: "setAlert",
            payload: nil
        )
        #expect(store.isPodAlerting(podId: alertId))

        let context = Self.makeTestContext(pod: pod, store: store)
        alertPlugin.acknowledgeAllAlerts(context: context)
        #expect(!store.isPodAlerting(podId: alertId))
        #expect(ABIV11CallbackBox.acknowledgeCallCount == 1)
    }

    @Test("purahActivityState bridges idle/working to PurahPodActivity with safe fallback")
    @MainActor
    func testActivityStateBridge() {
        ABIV11CallbackBox.reset()
        defer { ABIV11CallbackBox.reset() }

        let store = PurahWorkspaceStore(userDefaults: TestDefaults.make("test_abi_activity"))
        let manifest = PurahPluginManifest(
            id: "com.test.abi.activity",
            displayName: "Activity",
            systemIcon: "waveform",
            description: "Activity sweep test",
            defaultEdge: .right,
            preferredZone: .glance,
            defaultColorHex: "#00D1FF"
        )

        let noSymbolPlugin = DynamicABIPodPlugin(manifest: manifest)
        #expect(noSymbolPlugin.activity(store: store) == .idle)

        let plugin = DynamicABIPodPlugin(
            manifest: manifest,
            activityStateFn: Self.testActivityFn
        )

        ABIV11CallbackBox.setActivity("working")
        #expect(plugin.activity(store: store) == .working)

        ABIV11CallbackBox.setActivity("idle")
        #expect(plugin.activity(store: store) == .idle)

        ABIV11CallbackBox.setActivity("\"working\"")
        #expect(plugin.activity(store: store) == .working)

        ABIV11CallbackBox.setActivity("unexpected-future-state")
        #expect(plugin.activity(store: store) == .idle)

        ABIV11CallbackBox.setActivity(nil)
        #expect(plugin.activity(store: store) == .idle)
    }

    @Test("Context menu actions and showContextMenu bridge forward clicks to purahOnContextMenuAction")
    @MainActor
    func testContextMenuSymbolsAndBridgeAction() throws {
        ABIV11CallbackBox.reset()
        defer {
            PurahContextMenuController.shared.dismiss()
            ABIV11CallbackBox.reset()
        }

        let pluginId = "com.test.abi.menu.\(UUID().uuidString.prefix(8))"
        let store = PurahWorkspaceStore(userDefaults: TestDefaults.make("test_abi_menu"))
        let manifest = PurahPluginManifest(
            id: pluginId,
            displayName: "Menu Test",
            systemIcon: "list.bullet",
            description: "Context menu test",
            defaultEdge: .right,
            preferredZone: .glance,
            defaultColorHex: "#00D1FF"
        )
        let plugin = DynamicABIPodPlugin(
            manifest: manifest,
            contextMenuItemsJSONFn: Self.testMenuItemsFn,
            onContextMenuActionFn: Self.testOnMenuActionFn
        )
        let pod = manifest.makeDefaultSlotPod(isEnabled: true)
        store.pods.append(pod)
        PluginRegistry.shared.register(plugin, store: store)
        PluginDynamicLoader.shared.registerStore(store, for: pluginId)
        PluginDynamicLoader.shared.markLoadedForTesting(id: pluginId)
        defer {
            PluginDynamicLoader.shared.unmarkLoadedForTesting(id: pluginId)
            PluginRegistry.shared.unregister(id: pluginId, store: store)
        }

        // 1. Symbol-driven rail context menu actions
        let menuItems = [
            PurahABIMenuItem(id: "copy", title: "Copy Value", systemImage: "doc.on.doc"),
            PurahABIMenuItem(id: "sep-1", isSeparator: true),
            PurahABIMenuItem(id: "reset", title: "Reset", systemImage: "trash", isDestructive: true)
        ]
        let menuJSON = try #require(String(data: try JSONEncoder().encode(menuItems), encoding: .utf8))
        ABIV11CallbackBox.setMenuItemsJSON(menuJSON)

        let context = Self.makeTestContext(pod: pod, store: store)
        let actions = plugin.contextMenuActions(subItemId: "chip-cpu", context: context)
        #expect(actions.count == 2)
        #expect(actions[0].id == "copy")
        #expect(actions[0].title == "Copy Value")
        #expect(actions[0].systemImage == "doc.on.doc")
        #expect(!actions[0].isDestructive)
        #expect(actions[1].id == "reset")
        #expect(actions[1].isDestructive)
        #expect(ABIV11CallbackBox.lastMenuContextJSON?.contains("\"subItemId\":\"chip-cpu\"") == true)

        let revisionBefore = plugin.renderRevision
        actions[1].action()
        #expect(ABIV11CallbackBox.receivedMenuActionIds == ["reset"])
        #expect(plugin.renderRevision == revisionBefore + 1)

        // 2. Host bridge "showContextMenu" opens PurahContextMenuController and routes selection back
        let request = PurahABIShowContextMenuRequest(items: menuItems, x: 160, y: 320)
        let requestJSON = try #require(String(data: try JSONEncoder().encode(request), encoding: .utf8))
        PluginDynamicLoader.shared.handleExternalPluginAction(
            pluginId: pluginId,
            action: "showContextMenu",
            payload: requestJSON
        )
        #expect(PurahContextMenuController.shared.isVisible)
        // Down arrow highlights first selectable item ("copy"), Return activates it.
        #expect(PurahContextMenuController.shared.handleKeyCode(125))
        #expect(PurahContextMenuController.shared.handleKeyCode(36))
        #expect(!PurahContextMenuController.shared.isVisible)
        #expect(ABIV11CallbackBox.receivedMenuActionIds == ["reset", "copy"])
    }
}




