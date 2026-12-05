// Tests/PurahCoreTests/JSPluginRuntimeTests.swift
import Testing
import Foundation
import AppKit
import SwiftUI
@testable import PurahCore
@testable import PurahUI

@Suite("JS Plugin Runtime", .serialized)
@MainActor
struct JSPluginRuntimeTests {

    // MARK: - Helpers

    private func makeTempDir(prefix: String = "purah-js-plugin") throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func writeJSPlugin(
        into dir: URL,
        id: String,
        displayName: String = "Hydration",
        entry: String? = nil,
        scriptFilename: String = "main.js",
        defaultDecomposed: Bool? = nil,
        pollingInterval: Double? = nil,
        script: String
    ) throws {
        let manifest = PurahPluginManifest(
            id: id,
            displayName: displayName,
            systemIcon: "drop.fill",
            author: "Test Author",
            version: "1.0.0",
            description: "JS test plugin",
            defaultEdge: .right,
            preferredZone: .glance,
            defaultColorHex: "#0A84FF",
            defaultDrawerWidth: 280,
            defaultDecomposed: defaultDecomposed,
            pollingInterval: pollingInterval,
            entry: entry
        )
        let manifestData = try JSONEncoder().encode(manifest)
        try manifestData.write(to: dir.appendingPathComponent("manifest.json"))

        let scriptURL = dir.appendingPathComponent(scriptFilename)
        try FileManager.default.createDirectory(
            at: scriptURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try script.write(to: scriptURL, atomically: true, encoding: .utf8)
    }

    private func makeContext(
        for plugin: JSBackedPodPlugin,
        store: PurahWorkspaceStore,
        visibleSubItemIds: Set<String> = []
    ) -> PurahPluginContext {
        let pod = plugin.manifest.makeDefaultSlotPod()
        return PurahPluginContext(
            pod: pod,
            edge: pod.edge,
            railWidth: 8,
            slotHeight: 160,
            drawerWidth: CGFloat(plugin.manifest.defaultDrawerWidth),
            isExpanded: true,
            isPinned: false,
            accentColor: Color(hex: plugin.manifest.defaultColorHex),
            palette: ThemeManager.shared.palette,
            storage: plugin.sandbox.storage,
            store: store,
            visibleSubItemIds: visibleSubItemIds,
            requestExpand: {},
            requestDismiss: {},
            togglePin: {}
        )
    }

    // MARK: - 1. Schema Decoding & Validation

    @Test("Decodes and round-trips every PurahDeclarativeNode variant")
    func testDeclarativeNodeAllVariantsRoundTrip() throws {
        let root: PurahDeclarativeNode = .vstack(
            spacing: 10,
            alignment: "leading",
            children: [
                .hstack(
                    spacing: 8,
                    alignment: "center",
                    children: [
                        .text(text: "Hydration", style: .title, colorHex: "#00D1FF", lineLimit: 1),
                        .spacer(minLength: 4),
                        .badge(text: "75%", colorHex: "#30D158")
                    ]
                ),
                .card(
                    title: "Daily Goal",
                    subtitle: "6 of 8 cups",
                    children: [
                        .metricRing(
                            value: "1.5",
                            unit: "L",
                            subtitle: "Today",
                            progress: 0.75,
                            rightTitle: "On Track",
                            rightSubtitle: "0.5L left",
                            colorHex: "#0A84FF"
                        ),
                        .divider,
                        .barChart(
                            bars: [
                                .init(id: "mon", label: "M", ratio: 0.6, isHighlighted: false, colorHex: nil),
                                .init(id: "tue", label: "T", ratio: 0.9, isHighlighted: true, colorHex: "#30D158")
                            ],
                            height: 44
                        ),
                        .progressRow(
                            title: "Morning Target",
                            subtitle: "Before noon",
                            trailing: "100%",
                            progress: 1.0,
                            colorHex: "#30D158",
                            actionId: "row-morning"
                        ),
                        .button(
                            id: "add-cup",
                            title: "+250 ml",
                            systemIcon: "drop.fill",
                            subtitle: "Quick log",
                            style: .accent,
                            colorHex: "#0A84FF",
                            help: "Log one cup of water"
                        ),
                        .buttonRow(items: [
                            .init(id: "undo", title: "Undo", systemIcon: "arrow.uturn.backward", style: .ghost, help: "Undo last"),
                            .init(id: "reset", title: "Reset", systemIcon: "trash", style: .destructive, help: "Reset day")
                        ])
                    ]
                )
            ]
        )

        let data = try JSONEncoder().encode(root)
        let json = try #require(String(data: data, encoding: .utf8))
        let decoded = try #require(PurahDeclarativeNode.decode(json))
        #expect(decoded == root)

        let listJSON = "[\(json), {\"type\": \"divider\"}]"
        let list = PurahDeclarativeNode.decodeList(listJSON)
        #expect(list.count == 2)
        #expect(list[0] == root)
        #expect(list[1] == .divider)
    }

    @Test("Rejects malformed JSON and unknown node types at the boundary")
    func testDeclarativeNodeRejectsMalformedPayloads() {
        #expect(PurahDeclarativeNode.decode("not json") == nil)
        #expect(PurahDeclarativeNode.decode("{}") == nil)
        #expect(PurahDeclarativeNode.decode(#"{"type":"script","code":"alert(1)"}"#) == nil)
        #expect(PurahDeclarativeNode.decode(#"{"type":"text"}"#) == nil)
        #expect(PurahDeclarativeNode.decode(#"{"type":"metricRing","value":"42"}"#) == nil)
        #expect(PurahDeclarativeNode.decode(#"{"type":"button","title":"Missing ID"}"#) == nil)
        #expect(PurahDeclarativeNode.decode(#"{"type":"text","text":"Hi","style":"unknownStyle"}"#) == nil)
        #expect(PurahDeclarativeNode.decodeList("not an array").isEmpty)
        #expect(PurahDeclarativeNode.decodeList(#"[{"type":"unknown"}]"#).isEmpty)
    }

    @Test("Declarative node boundary rejects oversized and deeply nested payloads")
    func testDeclarativeNodeBoundaryLimits() {
        // 32 arrays plus the node object is one past the documented ceiling.
        let tooDeep = String(repeating: "[", count: 32)
            + #"{"type":"divider"}"#
            + String(repeating: "]", count: 32)
        #expect(PurahDeclarativeNode.decodeList(tooDeep).isEmpty)

        // At the ceiling the raw boundary still accepts the payload. Nested
        // arrays are not node types, so this checks the depth scan itself.
        let atLimit = String(repeating: "[", count: 31)
            + #"{"type":"divider"}"#
            + String(repeating: "]", count: 31)
        #expect(PurahDeclarativeNode.isWithinBoundary(atLimit))
        #expect(!PurahDeclarativeNode.isWithinBoundary(tooDeep))

        // Brackets inside a string are text, not nesting.
        let quoted = "{\"type\":\"text\",\"text\":\""
            + String(repeating: "[", count: 64)
            + "\"}"
        #expect(PurahDeclarativeNode.decode(quoted) != nil)

        let oversized = String(
            repeating: "x",
            count: PurahDeclarativeNode.maximumPayloadBytes + 1
        )
        #expect(PurahDeclarativeNode.decode(oversized) == nil)
        #expect(PurahDeclarativeNode.decodeList(oversized).isEmpty)
    }

    @Test("A runaway JavaScript loop is terminated instead of blocking the host")
    func testRunawayScriptHitsExecutionTimeLimit() {
        let defaults = TestDefaults.make("test_js_runaway")
        let sandbox = JSPluginSandbox(
            pluginId: "com.test.runaway",
            source: "module.exports = { spin: function() { while (true) {} } };",
            userDefaults: defaults
        )
        defer { sandbox.invalidate() }

        let start = Date()
        let result = sandbox.callJSON("spin")
        let elapsed = Date().timeIntervalSince(start)

        #expect(result == nil)
        #expect(elapsed < 5.0)
        #expect(sandbox.lastError != nil)
    }

    @Test("Sandbox storage quotas reject oversized values without touching the store")
    func testSandboxStorageQuota() {
        let defaults = TestDefaults.make("test_js_storage_quota")
        let sandbox = JSPluginSandbox(
            pluginId: "com.test.quota",
            source: """
            module.exports = {
                write: function(size) { purah.storage.set("blob", new Array(size + 1).join("x")); },
                read: function() { return purah.storage.get("blob"); }
            };
            """,
            userDefaults: defaults
        )
        defer { sandbox.invalidate() }

        _ = sandbox.callJSON("write", extraArgs: [JSPluginSandbox.maximumStorageValueBytes + 1])
        #expect(sandbox.storage.string(forKey: "blob") == nil)
        #expect(sandbox.lastError?.contains("byte limit") == true)

        _ = sandbox.callJSON("write", extraArgs: [16])
        #expect(sandbox.storage.string(forKey: "blob") != nil)
    }
    @Test("PurahJSPluginRuntimeState distinguishes ready and error states")
    func testRuntimeStateEquatable() {
        #expect(PurahJSPluginRuntimeState.ready == .ready)
        #expect(PurahJSPluginRuntimeState.error("boom") == .error("boom"))
        #expect(PurahJSPluginRuntimeState.ready != .error("boom"))
    }

    // MARK: - 2. Theme-Adapted Rendering via NSHostingView

    @Test("Loads real JS plugin folder and renders non-zero NSHostingView across Liquid Native, Daylight Paper, and Tactile Studio")
    func testRenderDrawerAcrossThemes() throws {
        let tempDir = try makeTempDir(prefix: "purah-js-themes")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let script = """
        module.exports = {
            renderDrawer: function(ctx) {
                return {
                    type: "vstack",
                    spacing: 8,
                    children: [
                        {
                            type: "card",
                            title: "Focus Pulse",
                            subtitle: ctx.isDark ? "Dark Surface" : "Light Surface",
                            children: [
                                {
                                    type: "metricRing",
                                    value: "42",
                                    unit: "min",
                                    progress: 0.7,
                                    rightTitle: "Deep Work",
                                    rightSubtitle: "18m left"
                                },
                                {
                                    type: "barChart",
                                    bars: [
                                        { id: "b1", label: "M", ratio: 0.4, isHighlighted: false },
                                        { id: "b2", label: "T", ratio: 0.85, isHighlighted: true }
                                    ],
                                    height: 40
                                },
                                {
                                    type: "progressRow",
                                    title: "Sprint",
                                    trailing: "70%",
                                    progress: 0.7,
                                    actionId: "ping"
                                },
                                {
                                    type: "buttonRow",
                                    items: [
                                        { id: "start", title: "Start", systemIcon: "play.fill", style: "accent", help: "Start timer" },
                                        { id: "reset", title: "Reset", style: "ghost", help: "Reset timer" }
                                    ]
                                }
                            ]
                        }
                    ]
                };
            }
        };
        """
        try writeJSPlugin(into: tempDir, id: "com.test.js.themes", displayName: "Focus", script: script)

        let defaults = TestDefaults.make(TestDefaults.uniqueName("js_themes"))
        let store = PurahWorkspaceStore(userDefaults: defaults)
        let loader = JSPluginLoader(userDefaults: defaults)
        let plugin = try loader.loadPlugin(from: tempDir)
        defer { loader.unloadPlugin(id: plugin.manifest.id) }

        let savedThemeId = ThemeManager.shared.activeThemePackId
        defer { ThemeManager.shared.selectThemePack(id: savedThemeId) }

        let themeIds = [
            BuiltInThemePacks.liquidNative.id,
            BuiltInThemePacks.daylightPaper.id,
            BuiltInThemePacks.tactileStudio.id
        ]

        for themeId in themeIds {
            ThemeManager.shared.selectThemePack(id: themeId)
            let ctx = makeContext(for: plugin, store: store)
            let drawerView = plugin.makeDrawerView(context: ctx)
                .frame(width: 280)
            let hosting = NSHostingView(rootView: drawerView)
            let fitting = hosting.fittingSize
            #expect(fitting.width > 0, "Expected non-zero fitting width under theme \(themeId)")
            #expect(fitting.height > 80, "Expected meaningful fitting height under theme \(themeId), got \(fitting.height)")
            #expect(plugin.runtimeState == .ready)
        }
    }

    // MARK: - 3. Action -> Isolated ScopedPluginStorage -> Updated Render & Rail Bar -> Reload Persistence

    @Test("onAction mutates isolated ScopedPluginStorage, updates renderDrawer and railBarDescriptor, and persists across fresh sandbox")
    func testActionMutatesStorageAndSurvivesFreshSandbox() throws {
        let tempDir = try makeTempDir(prefix: "purah-js-storage")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let script = """
        globalThis.purahPlugin = {
            _getCups: function() {
                var val = purah.storage.get("cups");
                return typeof val === "number" ? val : 0;
            },
            railBarState: function(ctx) {
                var cups = globalThis.purahPlugin._getCups();
                return {
                    style: "gauge",
                    ratio: Math.min(1.0, cups / 8.0),
                    accessibilityValueLabel: cups + " of 8 cups"
                };
            },
            renderDrawer: function(ctx) {
                var cups = globalThis.purahPlugin._getCups();
                return {
                    type: "vstack",
                    children: [
                        { type: "text", text: "Cups: " + cups, style: "metric" },
                        { type: "button", id: "drink", title: "+1 Cup", style: "accent" }
                    ]
                };
            },
            onAction: function(actionId, ctx) {
                if (actionId === "drink") {
                    var next = globalThis.purahPlugin._getCups() + 1;
                    purah.storage.set("cups", next);
                    purah.storage.set("meta", { lastAction: actionId, count: next });
                    purah.toast("Logged cup " + next);
                }
            }
        };
        """
        try writeJSPlugin(into: tempDir, id: "com.test.js.hydrate", displayName: "Hydrate", script: script)

        let defaults = TestDefaults.make(TestDefaults.uniqueName("js_storage"))
        let store = PurahWorkspaceStore(userDefaults: defaults)
        var capturedToasts: [String] = []
        store.onToast = { message, _ in capturedToasts.append(message) }

        let loader = JSPluginLoader(userDefaults: defaults)
        let plugin = try loader.loadPlugin(from: tempDir)
        let ctx = makeContext(for: plugin, store: store)
        let payload = PurahABIContextPayload.from(context: ctx)

        // Initial render: 0 cups, 0.0 ratio
        let initialNode = plugin.sandbox.renderNode("renderDrawer", contextPayload: payload)
        #expect(initialNode == .vstack(children: [
            .text(text: "Cups: 0", style: .metric),
            .button(id: "drink", title: "+1 Cup", style: .accent)
        ]))
        let initialRevision = plugin.renderRevision

        // Trigger action twice
        plugin.performAction("drink", context: ctx)
        plugin.performAction("drink", context: ctx)

        #expect(plugin.renderRevision == initialRevision + 2)
        #expect(capturedToasts == ["Logged cup 1", "Logged cup 2"])

        let updatedNode = plugin.sandbox.renderNode("renderDrawer", contextPayload: payload)
        #expect(updatedNode == .vstack(children: [
            .text(text: "Cups: 2", style: .metric),
            .button(id: "drink", title: "+1 Cup", style: .accent)
        ]))

        // Verify railBarDescriptor reflects 2/8 = 0.25 gauge ratio
        let railDesc = plugin.railBarDescriptor(context: ctx)
        if case .gauge(let segments, _, _, let a11y) = railDesc {
            #expect(segments.count == 1)
            #expect(abs(segments[0].ratio - 0.25) < 0.0001)
            #expect(a11y == "2 of 8 cups")
        } else {
            Issue.record("Expected .gauge railBarDescriptor after action")
        }

        // Verify isolated storage key in injected defaults (never UserDefaults.standard)
        #expect(defaults.string(forKey: "purah.plugin.com.test.js.hydrate.cups") == "2")

        // Spin up a brand-new sandbox on the same isolated UserDefaults domain
        loader.unloadPlugin(id: plugin.manifest.id)
        let freshPlugin = try loader.loadPlugin(from: tempDir)
        defer { loader.unloadPlugin(id: freshPlugin.manifest.id) }

        let restoredNode = freshPlugin.sandbox.renderNode("renderDrawer", contextPayload: payload)
        #expect(restoredNode == .vstack(children: [
            .text(text: "Cups: 2", style: .metric),
            .button(id: "drink", title: "+1 Cup", style: .accent)
        ]))
    }

    // MARK: - 4. Stepped Chips, Header Accessory/Trailing, Overview & Declarative Settings

    @Test("Stepped chips, header controls, overview drawer, and declarative settings work end-to-end")
    func testSteppedHeaderOverviewAndSettingsEndToEnd() throws {
        let tempDir = try makeTempDir(prefix: "purah-js-full")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let script = """
        function steppedItems(ctx) {
            return [
                {
                    id: "com.test.js.full-water",
                    title: "Water",
                    subtitle: "Daily",
                    systemIcon: "drop.fill",
                    badge: "75%",
                    gaugeRatio: 0.75,
                    gaugeStyle: "bar",
                    showsRowFill: true,
                    tintColorHex: "#0A84FF"
                },
                {
                    id: "com.test.js.full-tea",
                    title: "Tea",
                    systemIcon: "cup.and.saucer.fill",
                    badge: "1",
                    gaugeRatio: 0.25,
                    showsRowFill: false
                }
            ];
        }

        function renderSteppedBody(subItemId, ctx) {
            return {
                type: "card",
                title: "Chip Detail",
                children: [{ type: "text", text: "Selected: " + subItemId, style: "body" }]
            };
        }

        function renderSteppedRowAccessory(subItemId, ctx) {
            return {
                type: "badge",
                text: subItemId.endsWith("water") ? "+1" : "OK"
            };
        }

        function renderOverview(ctx) {
            return {
                type: "vstack",
                children: [
                    { type: "text", text: "Visible: " + ctx.visibleSubItemIds.length, style: "caption" }
                ]
            };
        }

        function headerAccessory(ctx) {
            var mode = purah.storage.get("mode") || "auto";
            return { text: "Mode: " + mode, isSelected: true };
        }

        function headerTrailingItems(ctx) {
            return [
                { id: "cycle-mode", systemIcon: "sparkles", help: "Cycle mode", isActive: true, isEmphasized: false, isDestructive: false }
            ];
        }

        function onHeaderAction(actionId, ctx) {
            if (actionId === "cycle-mode") {
                purah.storage.set("mode", "focus");
            }
        }

        function settingsSchema(ctx) {
            var enabled = purah.storage.get("reminders");
            if (enabled === null) enabled = true;
            return [
                {
                    id: "general",
                    title: "Hydration Settings",
                    icon: "drop.fill",
                    items: [
                        { id: "reminders", title: "Reminders", type: "toggle", boolValue: !!enabled }
                    ]
                }
            ];
        }

        function onSettingChanged(key, value, ctx) {
            if (key === "reminders") {
                purah.storage.set("reminders", value === "true");
            }
        }
        """
        try writeJSPlugin(
            into: tempDir,
            id: "com.test.js.full",
            displayName: "FullJS",
            defaultDecomposed: true,
            script: script
        )

        let defaults = TestDefaults.make(TestDefaults.uniqueName("js_full"))
        let store = PurahWorkspaceStore(userDefaults: defaults)
        let loader = JSPluginLoader(userDefaults: defaults)
        let plugin = try loader.loadPlugin(from: tempDir)
        defer { loader.unloadPlugin(id: plugin.manifest.id) }

        #expect(plugin.supportedDrawerModes == [.composite, .stepped])
        #expect(plugin.isDecomposed(store: store) == true)

        // Toggle decomposition via host store
        plugin.setDecomposed(false, store: store)
        #expect(plugin.isDecomposed(store: store) == false)
        plugin.setDecomposed(true, store: store)
        #expect(plugin.isDecomposed(store: store) == true)

        let ctx = makeContext(for: plugin, store: store, visibleSubItemIds: ["com.test.js.full-water"])

        // Stepped chips
        let items = plugin.steppedItems(context: ctx)
        #expect(items.count == 2)
        #expect(items[0].showsRowFill == true)
        #expect(items[0].gaugeRatio == 0.75)
        #expect(items[0].badge == "75%")
        #expect(items[0].tintColorHex == "#0A84FF")
        #expect(plugin.subItemCount(store: store) == 2)
        #expect(plugin.ownsSubItemId("com.test.js.full-water", store: store))

        // Stepped body, row accessory, and overview render non-zero views
        let bodyView = try #require(plugin.makeSteppedDrawerContent(subItemId: "com.test.js.full-water", context: ctx))
        #expect(NSHostingView(rootView: bodyView.frame(width: 260)).fittingSize.height > 20)

        let accessoryView = try #require(plugin.makeSteppedRowAccessory(subItemId: "com.test.js.full-water", context: ctx))
        #expect(NSHostingView(rootView: accessoryView).fittingSize.width > 0)

        let overviewView = try #require(plugin.makeOverviewDrawerContent(context: ctx))
        #expect(NSHostingView(rootView: overviewView.frame(width: 260)).fittingSize.height > 10)

        // Header accessory & trailing action
        #expect(plugin.headerAccessory(context: ctx)?.text == "Mode: auto")
        #expect(plugin.headerTrailingItems(context: ctx).map(\.id) == ["cycle-mode"])
        plugin.onHeaderAction(actionId: "cycle-mode", context: ctx)
        #expect(plugin.headerAccessory(context: ctx)?.text == "Mode: focus")

        // Declarative settings
        let sectionsBefore = plugin.settingsSections(store: store)
        #expect(sectionsBefore.count == 1)
        #expect(sectionsBefore[0].items.first?.boolValue == true)
        #expect(plugin.makeSettingsView(store: store) != nil)

        plugin.onSettingChanged(key: "reminders", value: "false", store: store)
        let sectionsAfter = plugin.settingsSections(store: store)
        #expect(sectionsAfter[0].items.first?.boolValue == false)
    }

    // MARK: - 5. Runtime Exception Safety

    @Test("JS exception in renderDrawer or onAction enters error state and renders a safe error view without crashing")
    func testRuntimeExceptionSafeErrorState() throws {
        let tempDir = try makeTempDir(prefix: "purah-js-error")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let script = """
        module.exports = {
            renderDrawer: function(ctx) {
                if (purah.storage.get("explodeRender")) {
                    throw new Error("render explosion");
                }
                return { type: "text", text: "Healthy" };
            },
            onAction: function(actionId, ctx) {
                if (actionId === "boom") {
                    throw new Error("action explosion");
                }
            }
        };
        """
        try writeJSPlugin(into: tempDir, id: "com.test.js.err", displayName: "ErrJS", script: script)

        let defaults = TestDefaults.make(TestDefaults.uniqueName("js_err"))
        let store = PurahWorkspaceStore(userDefaults: defaults)
        let loader = JSPluginLoader(userDefaults: defaults)
        let plugin = try loader.loadPlugin(from: tempDir)
        defer { loader.unloadPlugin(id: plugin.manifest.id) }

        let ctx = makeContext(for: plugin, store: store)
        #expect(plugin.runtimeState == .ready)

        // Case A: exception inside onAction
        plugin.performAction("boom", context: ctx)
        if case .error(let msg) = plugin.runtimeState {
            #expect(msg.contains("action explosion"))
        } else {
            Issue.record("Expected .error state after onAction exception")
        }

        // Error view renders safely with non-zero dimensions
        let errorHosting = NSHostingView(rootView: plugin.makeDrawerView(context: ctx).frame(width: 260))
        #expect(errorHosting.fittingSize.height > 30)

        // Retry clears transient error
        plugin.retryAfterError()
        #expect(plugin.runtimeState == .ready)

        // Case B: exception inside renderDrawer
        plugin.sandbox.storage.set("true", forKey: "explodeRender")
        let renderErrorHosting = NSHostingView(rootView: plugin.makeDrawerView(context: ctx).frame(width: 260))
        #expect(renderErrorHosting.fittingSize.height > 30)
        if case .error(let msg) = plugin.runtimeState {
            #expect(msg.contains("render explosion"))
        } else {
            Issue.record("Expected .error state after renderDrawer exception")
        }
    }

    // MARK: - 6. True Zero-Restart Hot-Reload & Restore

    @Test("Hot-reload overwrites main.js on disk and immediately reflects new behavior in the same process with zero restart")
    func testZeroRestartHotReloadAndRestore() throws {
        let tempDir = try makeTempDir(prefix: "purah-js-hotreload")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let v1 = """
        module.exports = {
            renderDrawer: function(ctx) {
                return { type: "text", text: "Version 1" };
            }
        };
        """
        let v2 = """
        module.exports = {
            renderDrawer: function(ctx) {
                return { type: "text", text: "Version 2 Hot Reloaded" };
            }
        };
        """
        let pluginId = "com.test.js.hotreload"
        try writeJSPlugin(into: tempDir, id: pluginId, displayName: "HotJS", script: v1)

        let defaults = TestDefaults.make(TestDefaults.uniqueName("js_hotreload"))
        let store = PurahWorkspaceStore(userDefaults: defaults)
        let registry = PluginRegistry()
        let loader = JSPluginLoader(userDefaults: defaults)

        let initialPlugin = try loader.loadPlugin(from: tempDir, registry: registry)
        loader.activateReviewedPlugin(initialPlugin, store: store, registry: registry)

        let payload = PurahABIContextPayload.from(store: store, pluginId: pluginId)
        #expect(initialPlugin.sandbox.renderNode("renderDrawer", contextPayload: payload) == .text(text: "Version 1"))

        // Overwrite main.js on disk and hot-reload inside the SAME process
        try v2.write(to: tempDir.appendingPathComponent("main.js"), atomically: true, encoding: .utf8)
        let reloaded = try loader.reloadPlugin(id: pluginId, store: store, registry: registry)

        #expect(reloaded !== initialPlugin)
        #expect(reloaded.sandbox.renderNode("renderDrawer", contextPayload: payload) == .text(text: "Version 2 Hot Reloaded"))
        #expect(registry.plugin(for: pluginId) as? JSBackedPodPlugin === reloaded)

        // Verify persistence restore in a fresh loader sharing the same isolated defaults
        let relaunchedLoader = JSPluginLoader(userDefaults: defaults)
        let relaunchedStore = PurahWorkspaceStore(userDefaults: defaults)
        let relaunchedRegistry = PluginRegistry()
        relaunchedLoader.restoreInstalledPlugins(into: relaunchedStore, registry: relaunchedRegistry)

        let restored = try #require(relaunchedRegistry.plugin(for: pluginId) as? JSBackedPodPlugin)
        #expect(restored.sandbox.renderNode("renderDrawer", contextPayload: payload) == .text(text: "Version 2 Hot Reloaded"))

        loader.unloadPlugin(id: pluginId)
        relaunchedLoader.unloadPlugin(id: pluginId)
    }

    // MARK: - 7. Loader Boundary Security & Validation

    @Test("Rejects path traversal, missing entry script, invalid manifest, and invalid plugin ID at loader boundary")
    func testLoaderBoundaryRejectsInvalidPackages() throws {
        let baseDir = try makeTempDir(prefix: "purah-js-security")
        defer { try? FileManager.default.removeItem(at: baseDir) }

        // A. Missing main.js / index.js
        let missingScriptDir = baseDir.appendingPathComponent("missing-script", isDirectory: true)
        try FileManager.default.createDirectory(at: missingScriptDir, withIntermediateDirectories: true)
        let validManifest = PurahPluginManifest(
            id: "com.test.js.missing",
            displayName: "Missing",
            systemIcon: "drop.fill",
            description: "Missing script",
            defaultEdge: .right,
            preferredZone: .glance,
            defaultColorHex: "#0A84FF"
        )
        try JSONEncoder().encode(validManifest).write(to: missingScriptDir.appendingPathComponent("manifest.json"))
        #expect(throws: JSPluginLoadError.self) {
            _ = try JSPluginLoader.validatePackage(at: missingScriptDir)
        }

        // B. Path traversal via manifest.entry ("../escape.js")
        let escapeFile = baseDir.appendingPathComponent("escape.js")
        try "module.exports = {};".write(to: escapeFile, atomically: true, encoding: .utf8)

        let traversalDir = baseDir.appendingPathComponent("traversal", isDirectory: true)
        try FileManager.default.createDirectory(at: traversalDir, withIntermediateDirectories: true)
        try writeJSPlugin(
            into: traversalDir,
            id: "com.test.js.traversal",
            entry: "../escape.js",
            script: "module.exports = {};"
        )
        do {
            _ = try JSPluginLoader.validatePackage(at: traversalDir)
            Issue.record("Expected path traversal to be rejected")
        } catch let err as JSPluginLoadError {
            #expect(err == .invalidEntryPath("../escape.js"))
        }

        // C. Symlink escape inside plugin folder pointing outside
        let symlinkDir = baseDir.appendingPathComponent("symlink-escape", isDirectory: true)
        try FileManager.default.createDirectory(at: symlinkDir, withIntermediateDirectories: true)
        let symlinkManifest = PurahPluginManifest(
            id: "com.test.js.symlink",
            displayName: "Symlink",
            systemIcon: "drop.fill",
            description: "Symlink escape",
            defaultEdge: .right,
            preferredZone: .glance,
            defaultColorHex: "#0A84FF"
        )
        try JSONEncoder().encode(symlinkManifest).write(to: symlinkDir.appendingPathComponent("manifest.json"))
        try FileManager.default.createSymbolicLink(
            at: symlinkDir.appendingPathComponent("main.js"),
            withDestinationURL: escapeFile
        )
        do {
            _ = try JSPluginLoader.validatePackage(at: symlinkDir)
            Issue.record("Expected symlink escape to be rejected")
        } catch let err as JSPluginLoadError {
            #expect(err == .invalidEntryPath("main.js"))
        }

        // D. Malformed manifest.json
        let badManifestDir = baseDir.appendingPathComponent("bad-manifest", isDirectory: true)
        try FileManager.default.createDirectory(at: badManifestDir, withIntermediateDirectories: true)
        try "{ not valid json".write(to: badManifestDir.appendingPathComponent("manifest.json"), atomically: true, encoding: .utf8)
        try "module.exports = {};".write(to: badManifestDir.appendingPathComponent("main.js"), atomically: true, encoding: .utf8)
        do {
            _ = try JSPluginLoader.validatePackage(at: badManifestDir)
            Issue.record("Expected malformed manifest to be rejected")
        } catch let err as JSPluginLoadError {
            if case .invalidManifest = err {
                // expected
            } else {
                Issue.record("Expected .invalidManifest, got \(err)")
            }
        }

        // E. Invalid plugin ID
        let badIdDir = baseDir.appendingPathComponent("bad-id", isDirectory: true)
        try FileManager.default.createDirectory(at: badIdDir, withIntermediateDirectories: true)
        try writeJSPlugin(into: badIdDir, id: "../evil", script: "module.exports = {};")
        do {
            _ = try JSPluginLoader.validatePackage(at: badIdDir)
            Issue.record("Expected invalid plugin ID to be rejected")
        } catch let err as JSPluginLoadError {
            #expect(err == .invalidPluginId("../evil"))
        }

        // F. Valid custom relative entry inside subdirectory succeeds
        let nestedDir = baseDir.appendingPathComponent("valid-nested", isDirectory: true)
        try FileManager.default.createDirectory(at: nestedDir, withIntermediateDirectories: true)
        try writeJSPlugin(
            into: nestedDir,
            id: "com.test.js.nested",
            entry: "src/index.js",
            scriptFilename: "src/index.js",
            script: "module.exports = {};"
        )
        let validated = try JSPluginLoader.validatePackage(at: nestedDir)
        #expect(validated.entryScriptURL.lastPathComponent == "index.js")
        #expect(validated.manifest.id == "com.test.js.nested")
    }

    // MARK: - 8. Real-Disk Example Verification (Examples/PurahExampleJSPlugin)

    private static var repoRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // PurahCoreTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // repo root
    }

    @Test("Loads real-disk Examples/PurahExampleJSPlugin, executes actions, persists state, and renders cleanly across Liquid Native and Daylight Paper")
    func testRealDiskExampleJSPluginEndToEnd() throws {
        let exampleDir = Self.repoRoot.appendingPathComponent("Examples/PurahExampleJSPlugin", isDirectory: true)
        #expect(JSPluginLoader.isJSPluginDirectory(exampleDir))

        let pkg = try JSPluginLoader.validatePackage(at: exampleDir)
        #expect(pkg.manifest.id == "com.example.js.hydration")
        #expect(pkg.manifest.displayName == "Hydration")
        #expect(pkg.manifest.defaultDecomposed == false)
        #expect(pkg.manifest.minimumDrawerHeight == 180.0)
        #expect(pkg.manifest.preferredDrawerHeight == 260.0)
        #expect(pkg.manifest.defaultDrawerWidth == 290.0)
        #expect(pkg.manifest.isCommunity == true)
        #expect(pkg.manifest.category == .lightweight)

        let defaults = TestDefaults.make(TestDefaults.uniqueName("js_example_disk"))
        let store = PurahWorkspaceStore(userDefaults: defaults)
        var toasts: [String] = []
        store.onToast = { msg, _ in toasts.append(msg) }

        let loader = JSPluginLoader(userDefaults: defaults)
        let plugin = try loader.loadPlugin(from: exampleDir)
        defer { loader.unloadPlugin(id: plugin.manifest.id) }

        let ctx = makeContext(for: plugin, store: store, visibleSubItemIds: ["com.example.js.hydration-water"])
        let payload = PurahABIContextPayload.from(context: ctx)

        // Non-empty drawer, stepped items, header controls, and settings schema
        let initialDrawer = try #require(plugin.sandbox.renderNode("renderDrawer", contextPayload: payload))
        if case .vstack(_, _, let children) = initialDrawer {
            #expect(children.count == 4)
        } else {
            Issue.record("Expected vstack root from Examples/PurahExampleJSPlugin renderDrawer")
        }

        let stepped = plugin.steppedItems(context: ctx)
        #expect(stepped.count == 3)
        #expect(stepped[0].showsRowFill == true)
        #expect(stepped[0].badge == "0/8")
        #expect(stepped.allSatisfy { $0.tintColorHex == nil })

        let rowAccessory = try #require(plugin.makeSteppedRowAccessory(subItemId: stepped[0].id, context: ctx))
        let rowAccessoryHost = NSHostingView(rootView: rowAccessory)
        rowAccessoryHost.layoutSubtreeIfNeeded()
        #expect(rowAccessoryHost.fittingSize.width > 0)
        #expect(!Self.containsScrollView(rowAccessoryHost))

        let overview = try #require(plugin.makeOverviewDrawerContent(context: ctx))
        let overviewHost = NSHostingView(rootView: overview.frame(width: 260, height: 140))
        overviewHost.frame = NSRect(x: 0, y: 0, width: 260, height: 140)
        overviewHost.layoutSubtreeIfNeeded()
        #expect(Self.containsScrollView(overviewHost))

        let steppedBody = try #require(plugin.makeSteppedDrawerContent(subItemId: stepped[0].id, context: ctx))
        let steppedBodyHost = NSHostingView(rootView: steppedBody.frame(width: 260, height: 90))
        steppedBodyHost.frame = NSRect(x: 0, y: 0, width: 260, height: 90)
        steppedBodyHost.layoutSubtreeIfNeeded()
        #expect(Self.containsScrollView(steppedBodyHost))

        let sections = plugin.settingsSections(store: store)
        #expect(!sections.isEmpty)
        #expect(sections[0].items.count == 3)

        #expect(plugin.headerAccessory(context: ctx)?.text == "0 ml")
        #expect(plugin.headerTrailingItems(context: ctx).map(\.id) == ["quick-cup"])

        // Action execution updates railBarDescriptor and persists to isolated defaults
        plugin.performAction("add-cup", context: ctx)
        plugin.onHeaderAction(actionId: "quick-cup", context: ctx)
        #expect(toasts.count == 2)
        #expect(plugin.headerAccessory(context: ctx)?.text == "500 ml")

        if case .gauge(let segments, _, _, let a11y) = plugin.railBarDescriptor(context: ctx) {
            #expect(segments.count == 1)
            #expect(abs(segments[0].ratio - 0.25) < 0.0001)
            #expect(a11y == "2 of 8 cups")
        } else {
            Issue.record("Expected .gauge railBarDescriptor after add-cup actions")
        }

        // Setting change updates goal and rail ratio (2 / 4 = 0.50)
        plugin.onSettingChanged(key: "dailyGoal", value: "4", store: store)
        if case .gauge(let segments, _, _, let a11y) = plugin.railBarDescriptor(context: ctx) {
            #expect(abs(segments[0].ratio - 0.5) < 0.0001)
            #expect(a11y == "2 of 4 cups")
        } else {
            Issue.record("Expected updated .gauge railBarDescriptor after dailyGoal change")
        }

        // Clean NSHostingView rendering and scrollability across all built-in themes
        let savedThemeId = ThemeManager.shared.activeThemePackId
        defer { ThemeManager.shared.selectThemePack(id: savedThemeId) }

        for themeId in [
            BuiltInThemePacks.liquidNative.id,
            BuiltInThemePacks.sheikahSlate.id,
            BuiltInThemePacks.daylightPaper.id,
            BuiltInThemePacks.tactileStudio.id
        ] {
            ThemeManager.shared.selectThemePack(id: themeId)
            let themedCtx = makeContext(for: plugin, store: store)
            let drawerView = plugin.makeDrawerView(context: themedCtx).frame(width: 290, height: 180)
            let hosting = NSHostingView(rootView: drawerView)
            hosting.frame = NSRect(x: 0, y: 0, width: 290, height: 180)
            hosting.layoutSubtreeIfNeeded()
            #expect(hosting.fittingSize.width > 0)
            #expect(Self.containsScrollView(hosting))
            #expect(plugin.runtimeState == .ready)
        }

        // Persistence across fresh sandbox on the same isolated defaults
        loader.unloadPlugin(id: plugin.manifest.id)
        let reloaded = try loader.loadPlugin(from: exampleDir)
        defer { loader.unloadPlugin(id: reloaded.manifest.id) }
        #expect(reloaded.headerAccessory(context: makeContext(for: reloaded, store: store))?.text == "500 ml")
    }

    @Test("JS query caches invalidate on appearance, accent color, decompose toggles, and late exports")
    func testQueryCacheInvalidationAndLateExports() throws {
        let tempDir = try makeTempDir(prefix: "purah-js-cache-inv")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let script = """
        function headerAccessory(ctx) {
            return {
                text: (ctx.isDark ? "dark" : "light")
                    + "|" + ctx.accentColorHex
                    + "|" + (ctx.isDecomposed ? "stepped" : "composite")
            };
        }

        function railBarState(ctx) {
            return {
                style: "solid",
                colorHex: ctx.isDark ? "#112233" : "#DDEEFF",
                accessibilityLabel: ctx.isDark ? "dark-bar" : "light-bar"
            };
        }

        function steppedItems(ctx) {
            return [
                {
                    id: "com.test.js.cache-item",
                    title: ctx.isDark ? "Dark Chip" : "Light Chip",
                    systemIcon: "circle.fill"
                }
            ];
        }

        function onAction(actionId, ctx) {
            if (actionId === "register-late") {
                module.exports.headerTrailingItems = function() {
                    return [{ id: "late-btn", systemIcon: "star.fill", help: "Late", isActive: true, isEmphasized: false, isDestructive: false }];
                };
            }
        }

        module.exports = {
            headerAccessory: headerAccessory,
            railBarState: railBarState,
            steppedItems: steppedItems,
            onAction: onAction
        };
        """
        try writeJSPlugin(into: tempDir, id: "com.test.js.cache", script: script)

        let defaults = TestDefaults.make(TestDefaults.uniqueName("js_cache_inv"))
        let store = PurahWorkspaceStore(userDefaults: defaults)
        let loader = JSPluginLoader(userDefaults: defaults)
        let plugin = try loader.loadPlugin(from: tempDir)
        defer { loader.unloadPlugin(id: plugin.manifest.id) }
        store.registerCapabilityProvider(plugin)

        let savedAppearance = ThemeManager.shared.appearanceMode
        let savedPackId = ThemeManager.shared.activeThemePackId
        defer {
            ThemeManager.shared.selectThemePack(id: savedPackId)
            ThemeManager.shared.appearanceMode = savedAppearance
        }
        // Use a dual-mode theme pack so appearanceMode toggles dark <-> light directly.
        ThemeManager.shared.selectThemePack(id: BuiltInThemePacks.liquidNative.id)
        ThemeManager.shared.appearanceMode = .dark

        let pod = plugin.manifest.makeDefaultSlotPod()
        func contextWithAccent(_ hex: String) -> PurahPluginContext {
            PurahPluginContext(
                pod: pod,
                edge: pod.edge,
                railWidth: 8,
                slotHeight: 160,
                drawerWidth: 280,
                isExpanded: true,
                isPinned: false,
                accentColor: Color(hex: hex),
                palette: ThemeManager.shared.palette,
                storage: plugin.sandbox.storage,
                store: store,
                visibleSubItemIds: [],
                requestExpand: {},
                requestDismiss: {},
                togglePin: {}
            )
        }

        let darkCtx = contextWithAccent("#0A84FF")
        #expect(plugin.headerAccessory(context: darkCtx)?.text == "dark|#0A84FF|composite")
        #expect(plugin.steppedItems(context: darkCtx).first?.title == "Dark Chip")
        if case .solid(let color, _, _) = plugin.railBarDescriptor(context: darkCtx) {
            #expect(color?.toHex() == "#112233")
        } else {
            Issue.record("Expected .solid rail bar in dark mode")
        }

        // 1. Dark -> Light appearance toggle invalidates all cached query surfaces immediately
        ThemeManager.shared.appearanceMode = .light
        #expect(plugin.headerAccessory(context: darkCtx)?.text == "light|#0A84FF|composite")
        #expect(plugin.steppedItems(context: darkCtx).first?.title == "Light Chip")
        if case .solid(let color, _, _) = plugin.railBarDescriptor(context: darkCtx) {
            #expect(color?.toHex() == "#DDEEFF")
        } else {
            Issue.record("Expected .solid rail bar in light mode")
        }

        // 2. Per-pod accent color change invalidates query cache
        let pinkCtx = contextWithAccent("#FF2D55")
        #expect(plugin.headerAccessory(context: pinkCtx)?.text == "light|#FF2D55|composite")

        // 3. Decompose state toggle invalidates query cache
        plugin.setDecomposed(true, store: store)
        #expect(plugin.headerAccessory(context: pinkCtx)?.text == "light|#FF2D55|stepped")

        // 4. Missing export is not cached as false forever; registering it later becomes visible
        #expect(plugin.sandbox.hasExport("headerTrailingItems") == false)
        #expect(plugin.headerTrailingItems(context: pinkCtx).isEmpty)
        plugin.performAction("register-late", context: pinkCtx)
        #expect(plugin.sandbox.hasExport("headerTrailingItems") == true)
        #expect(plugin.headerTrailingItems(context: pinkCtx).map(\.id) == ["late-btn"])
    }

    private static func containsScrollView(_ view: NSView) -> Bool {
        if view is NSScrollView {
            return true
        }
        return view.subviews.contains { containsScrollView($0) }
    }
}
