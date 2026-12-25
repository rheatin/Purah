// Tests/PurahCoreTests/Phase7JSRuntimeAndDeclarativeUITests.swift
import Testing
import Foundation
import AppKit
import SwiftUI
@testable import PurahCore
@testable import PurahUI

@Suite("Phase 7.1 JS Runtime & Declarative UI", .serialized)
@MainActor
struct Phase7JSRuntimeAndDeclarativeUITests {

    // MARK: - Helpers

    private static var repoRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // PurahCoreTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // repo root
    }

    private func makeTempDir(prefix: String = "purah-p7-js") throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func waitUntil(
        timeout: Duration = .seconds(2),
        poll: Duration = .milliseconds(15),
        _ condition: @MainActor () -> Bool
    ) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now + timeout
        while !condition() && clock.now < deadline {
            try await Task.sleep(for: poll)
        }
    }

    private func makeContext(
        for plugin: JSBackedPodPlugin,
        store: PurahWorkspaceStore
    ) -> PurahPluginContext {
        let pod = plugin.manifest.makeDefaultSlotPod()
        return PurahPluginContext(
            pod: pod,
            edge: pod.edge,
            railWidth: 8,
            slotHeight: 180,
            drawerWidth: CGFloat(plugin.manifest.defaultDrawerWidth),
            isExpanded: true,
            isPinned: false,
            accentColor: Color(hex: plugin.manifest.defaultColorHex),
            palette: ThemeManager.shared.palette,
            storage: plugin.sandbox.storage,
            store: store,
            requestExpand: {},
            requestDismiss: {},
            togglePin: {}
        )
    }

    private func makeManifest(
        id: String,
        displayName: String = "Phase7JS",
        supportsAlerts: Bool = false,
        pollingInterval: Double? = nil,
        allowedDomains: [String]? = nil,
        allowedURLSchemes: [String]? = nil,
        entry: String? = "index.js"
    ) -> PurahPluginManifest {
        PurahPluginManifest(
            id: id,
            displayName: displayName,
            systemIcon: "sparkles",
            author: "Test Author",
            version: "1.0.0",
            description: "Phase 7.1 test plugin",
            defaultEdge: .right,
            preferredZone: .glance,
            defaultColorHex: "#0A84FF",
            defaultDrawerWidth: 290,
            pollingInterval: pollingInterval,
            supportsAlerts: supportsAlerts,
            entry: entry,
            allowedDomains: allowedDomains,
            allowedURLSchemes: allowedURLSchemes,
            runtime: "js"
        )
    }

    private func zipDirectory(_ sourceDir: URL, to archiveURL: URL) throws {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        proc.arguments = ["-c", "-k", "--keepParent", sourceDir.path, archiveURL.path]
        try proc.run()
        proc.waitUntilExit()
        #expect(proc.terminationStatus == 0, "Expected ditto to create ZIP archive cleanly")
    }

    /// Minimal valid 1x1 PNG bytes for safe local image asset tests.
    private static let minimalPNGData: Data = Data([
        0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A,
        0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52,
        0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
        0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4,
        0x89, 0x00, 0x00, 0x00, 0x0D, 0x49, 0x44, 0x41,
        0x54, 0x78, 0x9C, 0x63, 0x60, 0x60, 0x60, 0x60,
        0x00, 0x00, 0x00, 0x05, 0x00, 0x01, 0xA5, 0xF6,
        0x45, 0x40, 0x00, 0x00, 0x00, 0x00, 0x49, 0x45,
        0x4E, 0x44, 0xAE, 0x42, 0x60, 0x82
    ])

    // MARK: - 1. Off-MainActor JS Execution Queue

    @Test("JS evaluation runs strictly off MainActor across render, action, tick, settings, AI, and contextMenu without blocking MainActor")
    func testOffMainActorExecutionAndNonBlockingSlowScript() async throws {
        let defaults = TestDefaults.make(TestDefaults.uniqueName("p7_off_main"))
        let store = PurahWorkspaceStore(userDefaults: defaults)
        let secrets = InMemorySecretStore()
        let tempDir = try makeTempDir(prefix: "p7-off-main")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let script = """
        module.exports = {
            render: function(ctx) {
                var ticks = purah.storage.get("ticks") || 0;
                var note = purah.storage.get("note") || "idle";
                return { type: "text", text: note + ":" + ticks, style: "body" };
            },
            onAction: function(actionId, ctx, value) {
                purah.storage.set("note", actionId + "=" + (value || ctx.value || ""));
            },
            onTick: function(ctx) {
                var t = (purah.storage.get("ticks") || 0) + 1;
                purah.storage.set("ticks", t);
            },
            onSettingsChanged: function(key, value, ctx) {
                purah.storage.set("setting_" + key, value);
            },
            getAIContext: function(ctx) {
                return { summary: "Ticks=" + (purah.storage.get("ticks") || 0) };
            },
            executeAIAction: function(actionId, params, ctx) {
                purah.storage.set("note", "ai:" + actionId);
                return { succeeded: true, message: "ok" };
            },
            contextMenu: function(subItemId, ctx) {
                return [{ id: "quick-ping", title: "Quick Ping", systemImage: "bolt" }];
            },
            slowWork: function() {
                var end = Date.now() + 180;
                while (Date.now() < end) {}
                return "done";
            }
        };
        """

        let manifest = makeManifest(id: "com.test.p7.offmain", pollingInterval: 2.0)
        let sandbox = JSPluginSandbox(
            pluginId: manifest.id,
            source: script,
            userDefaults: defaults,
            secretStore: secrets
        )
        let plugin = JSBackedPodPlugin(manifest: manifest, packageURL: tempDir, sandbox: sandbox)
        defer { plugin.invalidate() }

        #expect(sandbox.lastExecutionWasOffMainThread == true)

        let ctx = makeContext(for: plugin, store: store)

        // All async entry points run off MainActor and deliver immutable snapshots
        await plugin.onPollingTick(store: store)
        #expect(sandbox.lastExecutionWasOffMainThread == true)

        await plugin.performActionAsync("save", value: "hello", context: ctx)
        #expect(sandbox.lastExecutionWasOffMainThread == true)

        let node = await plugin.renderNodeAsync(context: ctx)
        #expect(sandbox.lastExecutionWasOffMainThread == true)
        #expect(node == .text(text: "save=hello:1", style: .body))

        await plugin.onSettingChangedAsync(key: "mode", value: "turbo", store: store)
        #expect(sandbox.lastExecutionWasOffMainThread == true)
        #expect(sandbox.storage.string(forKey: "setting_mode") == "\"turbo\"")

        let aiCtx = await plugin.provideAIContextAsync(store: store)
        #expect(sandbox.lastExecutionWasOffMainThread == true)
        #expect(aiCtx?.summary == "Ticks=1")

        let aiResult = await plugin.executeAIActionAsync(actionId: "boost", parameters: [:], store: store)
        #expect(sandbox.lastExecutionWasOffMainThread == true)
        #expect(aiResult.succeeded)

        let menu = await plugin.contextMenuActionsAsync(subItemId: nil, context: ctx)
        #expect(sandbox.lastExecutionWasOffMainThread == true)
        #expect(menu.map(\.id) == ["quick-ping"])

        // Slow JS script on callJSONAsync must NOT freeze MainActor
        let slowTask = Task {
            await sandbox.callStringAsync("slowWork")
        }
        let mainActorPingStart = Date()
        await Task.yield()
        let mainActorPingElapsed = Date().timeIntervalSince(mainActorPingStart)
        #expect(mainActorPingElapsed < 0.10, "MainActor must remain unblocked while JS runs slowWork")

        let slowResult = await slowTask.value
        #expect(slowResult == "done")
        #expect(sandbox.lastExecutionWasOffMainThread == true)
    }

    // MARK: - 2. Manifest Capability Fields Backward Compatibility

    @Test("PurahPluginManifest preserves backward compatibility and round-trips allowedDomains & allowedURLSchemes")
    func testManifestAllowedDomainsAndSchemesRoundTrip() throws {
        let legacyJSON = """
        {
          "id": "com.test.legacy",
          "displayName": "Legacy",
          "systemIcon": "star",
          "author": "Test",
          "version": "1.0.0",
          "description": "Legacy manifest",
          "defaultEdge": "right",
          "preferredZone": "glance",
          "ergonomicWeight": 25.0,
          "minLengthRatio": 0.14,
          "defaultColorHex": "#0A84FF"
        }
        """
        let legacy = try JSONDecoder().decode(PurahPluginManifest.self, from: Data(legacyJSON.utf8))
        #expect(legacy.allowedDomains == nil)
        #expect(legacy.allowedURLSchemes == nil)

        let modern = makeManifest(
            id: "com.test.modern",
            allowedDomains: ["api.github.com", "*.open-meteo.com"],
            allowedURLSchemes: ["https", "slack"]
        )
        let encoded = try JSONEncoder().encode(modern)
        let decoded = try JSONDecoder().decode(PurahPluginManifest.self, from: encoded)
        #expect(decoded.allowedDomains == ["api.github.com", "*.open-meteo.com"])
        #expect(decoded.allowedURLSchemes == ["https", "slack"])
    }

    // MARK: - 3. purah.http.fetch Allowlist, Redirect & 512 KB Caps

    @Test("purah.http.fetch enforces HTTPS, domain allowlist, redirect blocking, and 512 KB cap with mock fetcher")
    func testHTTPFetchAllowlistRedirectAndSizeCap() async throws {
        let defaults = TestDefaults.make(TestDefaults.uniqueName("p7_http"))
        let store = PurahWorkspaceStore(userDefaults: defaults)
        let tempDir = try makeTempDir(prefix: "p7-http")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let script = """
        module.exports = {
            runFetch: function(url) {
                purah.storage.remove("okBody");
                purah.storage.remove("errMsg");
                purah.http.fetch(url, {
                    method: "GET",
                    headers: { "X-Plugin-Test": "1" },
                    onResponse: function(resp, err) {
                        if (err) {
                            purah.storage.set("errMsg", String(err));
                        } else {
                            purah.storage.set("okBody", resp.json().message);
                        }
                    }
                });
            }
        };
        """

        let manifest = makeManifest(
            id: "com.test.p7.http",
            allowedDomains: ["api.example.com", "*.trusted.dev"]
        )
        let sandbox = JSPluginSandbox(
            pluginId: manifest.id,
            source: script,
            userDefaults: defaults,
            secretStore: InMemorySecretStore(),
            allowedDomains: manifest.allowedDomains ?? []
        )
        let plugin = JSBackedPodPlugin(manifest: manifest, packageURL: tempDir, sandbox: sandbox)
        plugin.bindStore(store)
        defer { plugin.invalidate() }

        let fetchCount = LockedTestCounter()
        plugin.httpFetcher = { request, _ in
            fetchCount.increment()
            if request.url.path == "/ok" {
                #expect(request.headers["X-Plugin-Test"] == "1")
                return PurahJSHTTPResponse(
                    status: 200,
                    headers: ["content-type": "application/json"],
                    body: Data(#"{"message":"hello-allowlisted"}"#.utf8),
                    finalURL: request.url
                )
            }
            if request.url.path == "/redirect-evil" {
                let evil = URL(string: "https://evil.attacker.net/leak")!
                return PurahJSHTTPResponse(
                    status: 200,
                    body: Data(#"{"message":"should-be-blocked"}"#.utf8),
                    finalURL: evil,
                    redirectURLs: [evil]
                )
            }
            if request.url.path == "/huge" {
                return PurahJSHTTPResponse(
                    status: 200,
                    body: Data(repeating: 0x41, count: PurahJSCapabilityPolicy.maximumHTTPResponseBytes + 1),
                    finalURL: request.url
                )
            }
            return PurahJSHTTPResponse(status: 404, body: Data(), finalURL: request.url)
        }

        // 1. Allowed exact domain succeeds
        sandbox.callVoid("runFetch", extraArgs: ["https://api.example.com/ok"])
        try await waitUntil {
            sandbox.storage.string(forKey: "okBody") != nil || sandbox.storage.string(forKey: "errMsg") != nil
        }
        #expect(sandbox.storage.string(forKey: "okBody") == "\"hello-allowlisted\"")
        #expect(sandbox.storage.string(forKey: "errMsg") == nil)
        #expect(fetchCount.value == 1)

        // 2. Allowed wildcard subdomain succeeds
        sandbox.callVoid("runFetch", extraArgs: ["https://sub.trusted.dev/ok"])
        try await waitUntil {
            sandbox.storage.string(forKey: "okBody") != nil || sandbox.storage.string(forKey: "errMsg") != nil
        }
        #expect(sandbox.storage.string(forKey: "okBody") == "\"hello-allowlisted\"")
        #expect(fetchCount.value == 2)

        // 3. Disallowed domain is rejected BEFORE fetcher runs
        sandbox.callVoid("runFetch", extraArgs: ["https://evil.example.com/ok"])
        try await waitUntil {
            sandbox.storage.string(forKey: "okBody") != nil || sandbox.storage.string(forKey: "errMsg") != nil
        }
        #expect(sandbox.storage.string(forKey: "errMsg")?.contains("not listed in manifest.allowedDomains") == true)
        #expect(fetchCount.value == 2)

        // 4. Plain HTTP (non-HTTPS) is rejected BEFORE fetcher runs
        sandbox.callVoid("runFetch", extraArgs: ["http://api.example.com/ok"])
        try await waitUntil {
            sandbox.storage.string(forKey: "okBody") != nil || sandbox.storage.string(forKey: "errMsg") != nil
        }
        #expect(sandbox.storage.string(forKey: "errMsg")?.contains("https://") == true)
        #expect(fetchCount.value == 2)

        // 5. Redirect to non-allowlisted domain is blocked
        sandbox.callVoid("runFetch", extraArgs: ["https://api.example.com/redirect-evil"])
        try await waitUntil {
            sandbox.storage.string(forKey: "okBody") != nil || sandbox.storage.string(forKey: "errMsg") != nil
        }
        #expect(sandbox.storage.string(forKey: "okBody") == nil)
        #expect(sandbox.storage.string(forKey: "errMsg")?.contains("Redirect to 'evil.attacker.net' blocked") == true)

        // 6. Response > 512 KB is blocked
        sandbox.callVoid("runFetch", extraArgs: ["https://api.example.com/huge"])
        try await waitUntil {
            sandbox.storage.string(forKey: "okBody") != nil || sandbox.storage.string(forKey: "errMsg") != nil
        }
        #expect(sandbox.storage.string(forKey: "okBody") == nil)
        #expect(sandbox.storage.string(forKey: "errMsg")?.contains("512 KB") == true)

        // 7. Wildcard edge cases directly via PurahJSCapabilityPolicy
        #expect(!PurahJSCapabilityPolicy.isValidDomainPattern("*"))
        #expect(!PurahJSCapabilityPolicy.isValidDomainPattern("*.com"))
        #expect(!PurahJSCapabilityPolicy.isHostAllowed("evil-trusted.dev", allowedDomains: ["*.trusted.dev"]))
        #expect(!PurahJSCapabilityPolicy.isHostAllowed("127.0.0.1", allowedDomains: ["127.0.0.1"]))
    }

    // MARK: - 4. purah.openURL Scheme Gating

    @Test("purah.openURL allows https/mailto/declared custom schemes and hard-blocks file/javascript/data")
    func testOpenURLSchemeBlocking() throws {
        let defaults = TestDefaults.make(TestDefaults.uniqueName("p7_openurl"))
        let tempDir = try makeTempDir(prefix: "p7-openurl")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let script = """
        module.exports = {
            tryOpen: function(url) {
                return purah.openURL(url);
            }
        };
        """
        // Even if a manifest tries to list file/javascript/data, hard blocks must win!
        let manifest = makeManifest(
            id: "com.test.p7.openurl",
            allowedURLSchemes: ["slack", "file", "javascript", "data"]
        )
        let sandbox = JSPluginSandbox(
            pluginId: manifest.id,
            source: script,
            userDefaults: defaults,
            secretStore: InMemorySecretStore(),
            allowedURLSchemes: manifest.allowedURLSchemes ?? []
        )
        let plugin = JSBackedPodPlugin(manifest: manifest, packageURL: tempDir, sandbox: sandbox)
        defer { plugin.invalidate() }

        var opened: [String] = []
        plugin.urlOpener = { url in
            opened.append(url.absoluteString)
            return true
        }

        #expect(sandbox.callBool("tryOpen", extraArgs: ["https://github.com/rheatin/Purah"]) == true)
        #expect(sandbox.callBool("tryOpen", extraArgs: ["mailto:dev@example.com"]) == true)
        #expect(sandbox.callBool("tryOpen", extraArgs: ["slack://channel?id=C123"]) == true)

        // Hard-blocked dangerous schemes
        #expect(sandbox.callBool("tryOpen", extraArgs: ["file:///etc/passwd"]) == false)
        #expect(sandbox.callBool("tryOpen", extraArgs: ["javascript:alert(1)"]) == false)
        #expect(sandbox.callBool("tryOpen", extraArgs: ["data:text/html,<script>alert(1)</script>"]) == false)
        // Undeclared custom scheme
        #expect(sandbox.callBool("tryOpen", extraArgs: ["ssh://root@example.com"]) == false)

        #expect(opened == [
            "https://github.com/rheatin/Purah",
            "mailto:dev@example.com",
            "slack://channel?id=C123"
        ])
    }

    // MARK: - 5. purah.setAlert / clearAlert & contextMenu

    @Test("purah.setAlert / clearAlert wires into PurahAlertStore and honors supportsAlerts; contextMenu dispatches actions")
    func testSetAlertClearAlertAndContextMenu() throws {
        let defaults = TestDefaults.make(TestDefaults.uniqueName("p7_alerts_menu"))
        let store = PurahWorkspaceStore(userDefaults: defaults)
        var alertToasts: [String] = []
        store.onAlertToast = { message, _ in alertToasts.append(message) }

        let tempDir = try makeTempDir(prefix: "p7-alerts")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let script = """
        module.exports = {
            raiseAlert: function() { purah.setAlert("Build failed on main", "critical"); },
            dropAlert: function() { purah.clearAlert(); },
            contextMenu: function(subItemId, ctx) {
                return [
                    { id: "retry-build", title: "Retry Build", systemImage: "arrow.clockwise" },
                    { id: "sep-1", isSeparator: true },
                    { id: "purge-cache", title: "Purge Cache", systemImage: "trash", isDestructive: true }
                ];
            },
            onContextMenuAction: function(actionId, subItemId, ctx) {
                purah.storage.set("lastMenuAction", actionId);
            }
        };
        """

        // A. Plugin with supportsAlerts: true
        let alertManifest = makeManifest(id: "com.test.p7.alerts", supportsAlerts: true)
        let alertSandbox = JSPluginSandbox(
            pluginId: alertManifest.id,
            source: script,
            userDefaults: defaults,
            secretStore: InMemorySecretStore()
        )
        let alertPlugin = JSBackedPodPlugin(manifest: alertManifest, packageURL: tempDir, sandbox: alertSandbox)
        defer { alertPlugin.invalidate() }
        store.pods.append(alertManifest.makeDefaultSlotPod(isEnabled: true))
        alertPlugin.bindStore(store)

        alertSandbox.callVoid("raiseAlert")
        #expect(store.activePluginAlertIds.contains(alertManifest.id))
        #expect(store.activePluginAlerts[alertManifest.id]?.title == "Build failed on main")
        #expect(store.activePluginAlerts[alertManifest.id]?.severity == .critical)
        #expect(alertToasts == ["Build failed on main"])

        alertSandbox.callVoid("dropAlert")
        #expect(!store.activePluginAlertIds.contains(alertManifest.id))
        #expect(store.activePluginAlerts[alertManifest.id] == nil)

        // B. Context menu returns declarative actions (skipping separators) and dispatches
        let ctx = makeContext(for: alertPlugin, store: store)
        let actions = alertPlugin.contextMenuActions(subItemId: nil, context: ctx)
        #expect(actions.count == 2)
        #expect(actions[0].id == "retry-build")
        #expect(actions[0].isDestructive == false)
        #expect(actions[1].id == "purge-cache")
        #expect(actions[1].isDestructive == true)

        actions[0].action()
        #expect(alertSandbox.storage.string(forKey: "lastMenuAction") == "\"retry-build\"")

        // C. Plugin with supportsAlerts: false is gated
        let silentManifest = makeManifest(id: "com.test.p7.silent", supportsAlerts: false)
        let silentSandbox = JSPluginSandbox(
            pluginId: silentManifest.id,
            source: script,
            userDefaults: defaults,
            secretStore: InMemorySecretStore()
        )
        let silentPlugin = JSBackedPodPlugin(manifest: silentManifest, packageURL: tempDir, sandbox: silentSandbox)
        defer { silentPlugin.invalidate() }
        silentPlugin.bindStore(store)
        silentSandbox.callVoid("raiseAlert")
        #expect(!store.activePluginAlertIds.contains(silentManifest.id))
    }

    // MARK: - 6. Settings textField & secretField -> SecretStore Isolation

    @Test("secretField routes strictly through SecretStore and NEVER writes secrets into UserDefaults")
    func testSecretFieldSecretStoreIsolationAndSettingsRendering() throws {
        let defaults = TestDefaults.make(TestDefaults.uniqueName("p7_secrets"))
        let store = PurahWorkspaceStore(userDefaults: defaults)
        let secretStore = InMemorySecretStore()
        let tempDir = try makeTempDir(prefix: "p7-secrets")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let script = """
        module.exports = {
            settingsSchema: function(ctx) {
                return [
                    {
                        id: "auth",
                        title: "Credentials",
                        icon: "key.fill",
                        items: [
                            {
                                id: "repo",
                                title: "Repository",
                                type: "textField",
                                stringValue: purah.storage.get("repo") || "",
                                placeholder: "owner/repo"
                            },
                            {
                                id: "apiToken",
                                title: "API Token",
                                subtitle: "Never stored in UserDefaults",
                                type: "secretField",
                                boolValue: purah.secrets.has("apiToken"),
                                placeholder: "ghp_..."
                            }
                        ]
                    }
                ];
            },
            onSettingChanged: function(key, value, ctx) {
                purah.storage.set(key, value);
            },
            onSecretChanged: function(key, isConfigured, ctx) {
                purah.storage.set("secretConfigured_" + key, isConfigured);
            },
            readToken: function() {
                return purah.secrets.get("apiToken");
            }
        };
        """

        let manifest = makeManifest(id: "com.test.p7.secrets")
        let sandbox = JSPluginSandbox(
            pluginId: manifest.id,
            source: script,
            userDefaults: defaults,
            secretStore: secretStore
        )
        let plugin = JSBackedPodPlugin(manifest: manifest, packageURL: tempDir, sandbox: sandbox)
        defer { plugin.invalidate() }

        // Save ordinary textField -> stored in ScopedPluginStorage
        plugin.onSettingChanged(key: "repo", value: "rheatin/Purah", store: store)
        #expect(sandbox.storage.string(forKey: "repo") == "\"rheatin/Purah\"")

        // Save secretField -> intercepted & routed strictly to SecretStore (never UserDefaults!)
        let secretValue = "ghp_super_secret_token_987654321"
        plugin.onSettingChanged(key: "apiToken", value: secretValue, store: store)

        let expectedKey = JSPluginSandbox.secretStorageKey(pluginId: manifest.id, key: "apiToken")
        #expect(secretStore.secret(forKey: expectedKey) == secretValue)
        #expect(sandbox.callString("readToken") == secretValue)
        #expect(sandbox.storage.string(forKey: "secretConfigured_apiToken") == "true")

        // Audit every single key/value in UserDefaults to prove zero secret leakage!
        for (k, v) in defaults.dictionaryRepresentation() {
            let text = String(describing: v)
            #expect(!text.contains(secretValue), "Secret leaked into UserDefaults under key '\(k)'!")
        }

        // Clearing secret removes it from SecretStore
        plugin.setSecretSetting(key: "apiToken", value: nil, store: store)
        #expect(secretStore.secret(forKey: expectedKey) == nil)
        #expect(sandbox.callString("readToken") == nil)

        // Settings view renders non-zero NSHostingView cleanly
        let settingsView = try #require(plugin.makeSettingsView(store: store))
        let hosting = NSHostingView(rootView: settingsView.frame(width: 420))
        #expect(hosting.fittingSize.width > 0)
        #expect(hosting.fittingSize.height > 80)
    }

    // MARK: - 7. All 7 New PurahDeclarativeNode Primitives + Path Traversal Blocking

    @Test("All 7 new PurahDeclarativeNode primitives round-trip, render cleanly, and block image path traversal")
    func testSevenNewDeclarativePrimitivesAndAssetSecurity() throws {
        let tempDir = try makeTempDir(prefix: "p7-nodes")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let assetsDir = tempDir.appendingPathComponent("assets", isDirectory: true)
        try FileManager.default.createDirectory(at: assetsDir, withIntermediateDirectories: true)
        let validPNG = assetsDir.appendingPathComponent("badge.png")
        try Self.minimalPNGData.write(to: validPNG)

        let outsideFile = tempDir.deletingLastPathComponent()
            .appendingPathComponent("outside-\(UUID().uuidString).png")
        try Self.minimalPNGData.write(to: outsideFile)
        defer { try? FileManager.default.removeItem(at: outsideFile) }

        let symlinkEscape = assetsDir.appendingPathComponent("escape.png")
        try FileManager.default.createSymbolicLink(at: symlinkEscape, withDestinationURL: outsideFile)

        // Safe asset path checks
        #expect(PurahJSCapabilityPolicy.resolveSafePluginAssetURL(relativePath: "assets/badge.png", in: tempDir) != nil)
        #expect(PurahJSCapabilityPolicy.resolveSafePluginAssetURL(relativePath: "../\(outsideFile.lastPathComponent)", in: tempDir) == nil)
        #expect(PurahJSCapabilityPolicy.resolveSafePluginAssetURL(relativePath: "/etc/passwd", in: tempDir) == nil)
        #expect(PurahJSCapabilityPolicy.resolveSafePluginAssetURL(relativePath: "assets/escape.png", in: tempDir) == nil)
        #expect(PurahJSCapabilityPolicy.resolveSafePluginAssetURL(relativePath: "manifest.json", in: tempDir) == nil)

        // Malformed image node fails closed
        #expect(PurahDeclarativeNode.decode(#"{"type":"image"}"#) == nil)

        let tree: PurahDeclarativeNode = .vstack(
            spacing: 8,
            alignment: "leading",
            children: [
                .textField(id: "search", value: "swift", placeholder: "Filter...", label: "Query", submitActionId: "submit-search"),
                .toggle(id: "live", title: "Live Updates", subtitle: "Poll automatically", isOn: true, tone: .accent),
                .slider(id: "interval", title: "Interval", value: 30, min: 5, max: 60, step: 5, trailing: "30s", tone: .success),
                .picker(
                    id: "region",
                    title: "Region",
                    selectedId: "tokyo",
                    options: [
                        .init(id: "sf", title: "San Francisco", systemIcon: "sun.max.fill"),
                        .init(id: "tokyo", title: "Tokyo", systemIcon: "sparkles")
                    ],
                    help: "Select region"
                ),
                .image(systemIcon: "sparkles", assetPath: "assets/badge.png", width: 24, height: 24, tone: .accent, accessibilityLabel: "Plugin badge"),
                .markdown(text: "## Release Notes\n- **Bold** item with `code` and [safe](https://example.com) and [bad](file:///etc/passwd)", tone: .neutral),
                .link(title: "Open Docs", url: "https://example.com/docs", systemIcon: "safari", tone: .accent, help: "Open documentation")
            ]
        )

        let data = try JSONEncoder().encode(tree)
        let json = try #require(String(data: data, encoding: .utf8))
        let decoded = try #require(PurahDeclarativeNode.decode(json))
        #expect(decoded == tree)

        let savedTheme = ThemeManager.shared.activeThemePackId
        defer { ThemeManager.shared.selectThemePack(id: savedTheme) }

        for themeId in [
            BuiltInThemePacks.liquidNative.id,
            BuiltInThemePacks.daylightPaper.id,
            BuiltInThemePacks.tactileStudio.id
        ] {
            ThemeManager.shared.selectThemePack(id: themeId)
            let renderer = PurahDeclarativeViewRenderer(
                node: decoded,
                runtimeState: .ready,
                pluginDirectoryURL: tempDir,
                allowedURLSchemes: ["https"]
            )
            let hosting = NSHostingView(rootView: renderer.frame(width: 290))
            let size = hosting.fittingSize
            #expect(size.width > 0)
            #expect(size.height > 120)
        }
    }

    // MARK: - 8. .purahplugin Archive Install & Directory Watcher Hot-Reload

    @Test(".purahplugin ZIP archive installs cleanly (local + remote) and directory watcher auto-reloads on edit")
    func testPurahPluginArchiveInstallAndFileWatcherHotReload() async throws {
        let workDir = try makeTempDir(prefix: "p7-archive")
        defer { try? FileManager.default.removeItem(at: workDir) }

        let srcDir = workDir.appendingPathComponent("my-plugin-src", isDirectory: true)
        try FileManager.default.createDirectory(at: srcDir, withIntermediateDirectories: true)

        let pluginId = "com.test.p7.packed"
        let manifest = makeManifest(id: pluginId, displayName: "PackedJS", entry: "index.js")
        try JSONEncoder().encode(manifest).write(to: srcDir.appendingPathComponent("manifest.json"))
        let v1Script = """
        module.exports = {
            renderDrawer: function(ctx) {
                return { type: "text", text: "Archive V1" };
            }
        };
        """
        try v1Script.write(to: srcDir.appendingPathComponent("index.js"), atomically: true, encoding: .utf8)

        let archiveURL = workDir.appendingPathComponent("packed.purahplugin")
        try zipDirectory(srcDir, to: archiveURL)
        #expect(JSPluginLoader.isPurahPluginArchive(archiveURL))

        // A. Remote download & install of `.purahplugin` with SHA-256 verification
        let archiveData = try Data(contentsOf: archiveURL)
        let sha = RemotePluginPackageInstaller.sha256Hex(of: archiveData)
        var remoteManifest = manifest
        remoteManifest.downloadUrl = "https://market.example.com/plugins/packed.purahplugin"
        remoteManifest.sha256 = sha

        let remoteInstallDir = workDir.appendingPathComponent("remote-installed", isDirectory: true)
        let remoteStagingDir = workDir.appendingPathComponent("remote-staging", isDirectory: true)
        let remoteInstaller = RemotePluginPackageInstaller(
            installedPluginsDirectory: remoteInstallDir,
            stagingRootDirectory: remoteStagingDir,
            fetcher: StaticMockRemoteFetcher(data: archiveData)
        )
        let stagedRemote = try await remoteInstaller.downloadAndStage(manifest: remoteManifest)
        #expect(stagedRemote.kind == .javaScriptBundle)
        #expect(stagedRemote.reviewManifest.id == pluginId)
        let committedRemote = try remoteInstaller.commitStagedInstall(stagedRemote)
        #expect(FileManager.default.fileExists(atPath: committedRemote.artifactURL.appendingPathComponent("index.js").path))

        // B. Local `JSPluginLoader.installAndLoadArchive`
        let defaults = TestDefaults.make(TestDefaults.uniqueName("p7_archive_watch"))
        let store = PurahWorkspaceStore(userDefaults: defaults)
        let registry = PluginRegistry()
        let loader = JSPluginLoader(userDefaults: defaults, secretStore: InMemorySecretStore())
        defer {
            loader.stopAllWatchers()
            loader.unloadPlugin(id: pluginId)
        }

        let localInstallDir = workDir.appendingPathComponent("local-installed", isDirectory: true)
        let localStagingDir = workDir.appendingPathComponent("local-staging", isDirectory: true)
        let loaded = try await loader.installAndLoadArchive(
            from: archiveURL,
            installedPluginsDirectory: localInstallDir,
            stagingRootDirectory: localStagingDir,
            registry: registry
        )
        loader.activateReviewedPlugin(loaded, store: store, registry: registry)

        let payload = PurahABIContextPayload.from(store: store, pluginId: pluginId)
        #expect(loaded.sandbox.renderNode("renderDrawer", contextPayload: payload) == .text(text: "Archive V1"))

        // C. Opt-in `DispatchSourceFileSystemObject` watcher hot-reloads on edit
        let reloadedBox = LockedTestBox<JSBackedPodPlugin?>(nil)
        loader.onHotReload = { id, result in
            if id == pluginId, case .success(let fresh) = result {
                reloadedBox.set(fresh)
            }
        }
        try loader.startWatching(
            pluginId: pluginId,
            store: store,
            registry: registry,
            debounceInterval: 0.05
        )
        #expect(loader.isWatching(pluginId: pluginId))

        let v2Script = """
        module.exports = {
            renderDrawer: function(ctx) {
                return { type: "text", text: "Watcher Hot Reload V2" };
            }
        };
        """
        let installedEntry = loaded.packageURL.appendingPathComponent("index.js")
        try v2Script.write(to: installedEntry, atomically: true, encoding: .utf8)

        let deadline = Date().addingTimeInterval(2.5)
        while reloadedBox.get() == nil && Date() < deadline {
            try await Task.sleep(for: .milliseconds(30))
        }

        let freshPlugin = try #require(reloadedBox.get(), "Expected file watcher to auto-reload modified JS plugin")
        #expect(freshPlugin !== loaded)
        #expect(freshPlugin.sandbox.renderNode("renderDrawer", contextPayload: payload) == .text(text: "Watcher Hot Reload V2"))

        loader.stopWatching(pluginId: pluginId)
        #expect(!loader.isWatching(pluginId: pluginId))
    }

    // MARK: - 9. Curated Starter JS Plugins & Catalog Validator CI Script

    @Test("All 5 curated starter JS plugins in Examples/PurahMarketStarterPlugins load, render, and exercise Phase 7.1 capabilities")
    func testCuratedStarterJSPluginsEndToEnd() async throws {
        let starterRoot = Self.repoRoot.appendingPathComponent("Examples/PurahMarketStarterPlugins", isDirectory: true)
        let expectedFolders = [
            "world-clock",
            "pomodoro-timer",
            "weather-pulse",
            "github-pr-radar",
            "rss-feed-pulse"
        ]

        let defaults = TestDefaults.make(TestDefaults.uniqueName("p7_starters"))
        let store = PurahWorkspaceStore(userDefaults: defaults)
        let secretStore = InMemorySecretStore()
        let loader = JSPluginLoader(userDefaults: defaults, secretStore: secretStore)
        var loadedIds: [String] = []
        defer {
            for id in loadedIds { loader.unloadPlugin(id: id) }
        }

        for folder in expectedFolders {
            let dir = starterRoot.appendingPathComponent(folder, isDirectory: true)
            #expect(JSPluginLoader.isJSPluginDirectory(dir), "Missing JS starter plugin folder: \(folder)")
            #expect(FileManager.default.fileExists(atPath: dir.appendingPathComponent("README.md").path))

            let pkg = try JSPluginLoader.validatePackage(at: dir)
            let plugin = try loader.loadPlugin(from: dir)
            loadedIds.append(plugin.manifest.id)
            store.pods.append(plugin.manifest.makeDefaultSlotPod(isEnabled: true))
            plugin.bindStore(store)

            let ctx = makeContext(for: plugin, store: store)
            let renderedNode = await plugin.renderNodeAsync(context: ctx)
            #expect(renderedNode != nil, "Starter plugin '\(folder)' returned nil renderDrawer")
            #expect(plugin.runtimeState == .ready, "Starter plugin '\(folder)' failed: \(plugin.runtimeState)")

            let hosting = NSHostingView(rootView: plugin.makeDrawerView(context: ctx).frame(width: 295))
            #expect(hosting.fittingSize.width > 0)
            #expect(hosting.fittingSize.height > 60)

            let aiContext = await plugin.provideAIContextAsync(store: store)
            #expect(aiContext != nil, "Starter plugin '\(folder)' must provide getAIContext()")
            #expect(pkg.manifest.runtime == "js")
        }

        // Exercise github-pr-radar SecretStore PAT + mock HTTPS fetch + alert
        let prPlugin = try #require(loader.loadedPlugin(for: "com.purah.market.github-pr-radar"))
        let prCtx = makeContext(for: prPlugin, store: store)
        prPlugin.onSettingChanged(key: "githubToken", value: "ghp_starter_pat_xyz", store: store)

        let capturedAuth = LockedTestBox<String?>(nil)
        prPlugin.httpFetcher = { request, _ in
            capturedAuth.set(request.headers["Authorization"])
            let body = #"[{"number":42,"title":"Ship Phase 7","user":{"login":"purah"},"draft":false,"html_url":"https://github.com/rheatin/Purah/pull/42"}]"#
            return PurahJSHTTPResponse(
                status: 200,
                headers: ["content-type": "application/json"],
                body: Data(body.utf8),
                finalURL: request.url
            )
        }
        prPlugin.performAction("refresh-prs", context: prCtx)
        try await waitUntil {
            capturedAuth.get() != nil && store.activePluginAlertIds.contains("com.purah.market.github-pr-radar")
        }
        #expect(capturedAuth.get() == "Bearer ghp_starter_pat_xyz")
        #expect(store.activePluginAlertIds.contains("com.purah.market.github-pr-radar"))

        // Exercise weather-pulse mock HTTPS fetch
        let weatherPlugin = try #require(loader.loadedPlugin(for: "com.purah.market.weather-pulse"))
        let weatherCtx = makeContext(for: weatherPlugin, store: store)
        weatherPlugin.httpFetcher = { request, _ in
            let body = #"{"current":{"temperature_2m":23.4,"wind_speed_10m":14.2},"hourly":{"temperature_2m":[20,21,23,24,22,19]}}"#
            return PurahJSHTTPResponse(status: 200, body: Data(body.utf8), finalURL: request.url)
        }
        weatherPlugin.performAction("refresh-weather", context: weatherCtx)
        try await waitUntil {
            weatherPlugin.headerAccessory(context: weatherCtx)?.text == "23°C"
        }
        #expect(weatherPlugin.headerAccessory(context: weatherCtx)?.text == "23°C")

        // Exercise pomodoro-timer AI action + tick alert
        let pomoPlugin = try #require(loader.loadedPlugin(for: "com.purah.market.pomodoro-timer"))
        pomoPlugin.sandbox.storage.set("1", forKey: "remainingSeconds")
        let startRes = await pomoPlugin.executeAIActionAsync(actionId: "start", parameters: [:], store: store)
        #expect(startRes.succeeded)
        await pomoPlugin.onPollingTick(store: store)
        #expect(store.activePluginAlertIds.contains("com.purah.market.pomodoro-timer"))
    }

    @Test("scripts/validate_market_catalog.py passes valid starter catalog and rejects invalid catalogs")
    func testMarketCatalogValidatorScript() throws {
        let scriptURL = Self.repoRoot.appendingPathComponent("scripts/validate_market_catalog.py")
        let starterRoot = Self.repoRoot.appendingPathComponent("Examples/PurahMarketStarterPlugins", isDirectory: true)
        let tempDir = try makeTempDir(prefix: "p7-catalog-validator")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        // Build a valid catalog from all 5 real starter plugin manifests
        let fakeSHA = String(repeating: "a", count: 64)
        var pluginEntries: [[String: Any]] = []
        for folder in ["world-clock", "pomodoro-timer", "weather-pulse", "github-pr-radar", "rss-feed-pulse"] {
            let manifestURL = starterRoot.appendingPathComponent(folder).appendingPathComponent("manifest.json")
            let raw = try Data(contentsOf: manifestURL)
            var obj = try #require(JSONSerialization.jsonObject(with: raw) as? [String: Any])
            obj["downloadUrl"] = "https://github.com/rheatin/Purah-Market/releases/download/v1.0.0/\(folder).purahplugin"
            obj["sha256"] = fakeSHA
            pluginEntries.append(obj)
        }
        let validCatalog: [String: Any] = [
            "schemaVersion": 1,
            "plugins": pluginEntries,
            "themes": []
        ]
        let validURL = tempDir.appendingPathComponent("valid-catalog.json")
        try JSONSerialization.data(withJSONObject: validCatalog, options: [.prettyPrinted]).write(to: validURL)

        let passProc = Process()
        passProc.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        passProc.arguments = [scriptURL.path, validURL.path, "--plugins-dir", starterRoot.path, "--strict"]
        try passProc.run()
        passProc.waitUntilExit()
        #expect(passProc.terminationStatus == 0)

        // Invalid catalog: bad sha256 + reserved built-in ID + forbidden file scheme
        let invalidCatalog: [String: Any] = [
            "schemaVersion": 1,
            "plugins": [
                [
                    "id": "vitals",
                    "displayName": "Fake",
                    "systemIcon": "star",
                    "author": "Bad",
                    "version": "1.0.0",
                    "description": "Collision",
                    "defaultEdge": "right",
                    "preferredZone": "glance",
                    "ergonomicWeight": 20.0,
                    "minLengthRatio": 0.14,
                    "defaultColorHex": "#0A84FF",
                    "downloadUrl": "https://example.com/fake.purahplugin",
                    "sha256": "not-a-valid-sha256",
                    "allowedURLSchemes": ["file"]
                ]
            ]
        ]
        let invalidURL = tempDir.appendingPathComponent("invalid-catalog.json")
        try JSONSerialization.data(withJSONObject: invalidCatalog).write(to: invalidURL)

        let failProc = Process()
        failProc.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        failProc.arguments = [scriptURL.path, invalidURL.path, "--strict"]
        failProc.standardError = FileHandle.nullDevice
        try failProc.run()
        failProc.waitUntilExit()
        #expect(failProc.terminationStatus != 0)
    }

    // MARK: - 10. Track 1 Wiring: Diagnostics Console, Watcher Lifecycle, Local .purahplugin Review

    @Test("JSPluginSandbox and JSBackedPodPlugin forward console logs, runtime exceptions, openURL blocks, HTTP rejections, and askAI blocks to PluginDiagnosticConsole")
    func testJSRuntimeDiagnosticsForwardedToConsole() async throws {
        let workDir = try makeTempDir(prefix: "p7-diag")
        defer { try? FileManager.default.removeItem(at: workDir) }

        let pluginId = "com.test.p7.diagnostics"
        let manifest = makeManifest(
            id: pluginId,
            displayName: "DiagJS",
            allowedDomains: ["api.allowed.example"],
            allowedURLSchemes: ["https"],
            entry: "index.js"
        )
        try JSONEncoder().encode(manifest).write(to: workDir.appendingPathComponent("manifest.json"))

        let script = """
        module.exports = {
            renderDrawer: function(ctx) {
                return { type: "text", text: "Diag" };
            },
            onAction: function(actionId, ctx) {
                if (actionId === "logs") {
                    purah.log("hello purah log");
                    console.log("hello console log");
                    console.warn("careful warning");
                    console.error("fatal console error");
                } else if (actionId === "throw-err") {
                    throw new Error("boom diagnostic exception");
                } else if (actionId === "bad-url") {
                    purah.openURL("file:///etc/passwd");
                } else if (actionId === "bad-fetch") {
                    purah.http.fetch("https://blocked.example.com/secret");
                } else if (actionId === "bad-ai") {
                    purah.askAI("summarize workspace");
                }
            }
        };
        """
        try script.write(to: workDir.appendingPathComponent("index.js"), atomically: true, encoding: .utf8)

        let defaults = TestDefaults.make(TestDefaults.uniqueName("p7_diag"))
        let store = PurahWorkspaceStore(userDefaults: defaults)
        let console = PluginDiagnosticConsole()
        let loader = JSPluginLoader(
            userDefaults: defaults,
            secretStore: InMemorySecretStore(),
            diagnosticConsole: console
        )
        let plugin = try loader.loadPlugin(from: workDir)
        defer { loader.unloadPlugin(id: pluginId) }
        plugin.bindStore(store)
        let ctx = makeContext(for: plugin, store: store)

        // 1. purah.log / console.log / console.warn / console.error
        plugin.performAction("logs", context: ctx)

        // 2. Runtime exception
        plugin.performAction("throw-err", context: ctx)
        plugin.retryAfterError()

        // 3. openURL scheme blocks (JS sandbox + JSBackedPodPlugin.openExternalURL)
        plugin.performAction("bad-url", context: ctx)
        let blockedDirect = plugin.openExternalURL(try #require(URL(string: "javascript:alert(1)")))
        #expect(!blockedDirect)

        // 4. http.fetch allowlist block (async detached task)
        plugin.performAction("bad-fetch", context: ctx)

        // 5. askAI capability block (!manifest.usesAI)
        plugin.performAction("bad-ai", context: ctx)

        // Wait up to 2s for async http.fetch allowlist warning to land
        let deadline = Date().addingTimeInterval(2.0)
        while !console.events(for: pluginId).contains(where: { $0.source == "js.http" }) && Date() < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }

        let events = console.events(for: pluginId)
        let hasPurahLog = events.contains(where: { $0.source == "js.console" && $0.level == .info && $0.message.contains("hello purah log") })
        let hasConsoleLog = events.contains(where: { $0.source == "js.console" && $0.level == .info && $0.message.contains("hello console log") })
        let hasCarefulWarning = events.contains(where: { $0.source == "js.console" && $0.level == .warning && $0.message.contains("careful warning") })
        let hasFatalError = events.contains(where: { $0.source == "js.console" && $0.level == .error && $0.message.contains("fatal console error") })
        let hasRuntimeException = events.contains(where: { $0.source == "js.runtime" && $0.level == .error && $0.message.contains("boom diagnostic exception") })
        #expect(hasPurahLog)
        #expect(hasConsoleLog)
        #expect(hasCarefulWarning)
        #expect(hasFatalError)
        #expect(hasRuntimeException)

        let openURLWarnings = events.filter {
            $0.source == "js.capability" && $0.level == .warning && $0.message.contains("Blocked openURL")
        }
        #expect(openURLWarnings.count == 2)

        let hasHttpWarning = events.contains(where: { $0.source == "js.http" && $0.level == .warning })
        let hasAICapabilityWarning = events.contains(where: {
            $0.source == "js.capability"
                && $0.level == .warning
                && $0.message.contains("did not declare AI use")
        })
        #expect(hasHttpWarning)
        #expect(hasAICapabilityWarning)
    }

    @Test("activateReviewedPlugin and restoreInstalledPlugins start hot-reload watchers and stopAllWatchers/forgetInstalled clean them up")
    func testWatcherLifecycleWiredIntoActivateRestoreAndShutdown() throws {
        let workDir = try makeTempDir(prefix: "p7-watch-lifecycle")
        defer { try? FileManager.default.removeItem(at: workDir) }

        let pluginId = "com.test.p7.watchlifecycle"
        let manifest = makeManifest(id: pluginId, displayName: "WatchLifecycleJS", entry: "index.js")
        try JSONEncoder().encode(manifest).write(to: workDir.appendingPathComponent("manifest.json"))
        let script = """
        module.exports = {
            renderDrawer: function(ctx) {
                return { type: "text", text: "Watching" };
            }
        };
        """
        try script.write(to: workDir.appendingPathComponent("index.js"), atomically: true, encoding: .utf8)

        let defaults = TestDefaults.make(TestDefaults.uniqueName("p7_watch_life"))
        let store = PurahWorkspaceStore(userDefaults: defaults)
        let registry = PluginRegistry()
        let loader = JSPluginLoader(userDefaults: defaults, secretStore: InMemorySecretStore())
        defer {
            loader.stopAllWatchers()
            loader.unloadPlugin(id: pluginId)
        }

        let loaded = try loader.loadPlugin(from: workDir, registry: registry)
        #expect(!loader.isWatching(pluginId: pluginId))

        loader.activateReviewedPlugin(loaded, store: store, registry: registry)
        #expect(loader.isWatching(pluginId: pluginId))

        loader.stopAllWatchers()
        #expect(!loader.isWatching(pluginId: pluginId))

        // Restore into a fresh loader backed by the same isolated defaults
        let relaunchedStore = PurahWorkspaceStore(userDefaults: defaults)
        let relaunchedRegistry = PluginRegistry()
        let relaunchedLoader = JSPluginLoader(userDefaults: defaults, secretStore: InMemorySecretStore())
        defer {
            relaunchedLoader.stopAllWatchers()
            relaunchedLoader.unloadPlugin(id: pluginId)
        }

        relaunchedLoader.restoreInstalledPlugins(into: relaunchedStore, registry: relaunchedRegistry)
        #expect(relaunchedLoader.isWatching(pluginId: pluginId))

        relaunchedLoader.forgetInstalled(pluginId: pluginId)
        #expect(!relaunchedLoader.isWatching(pluginId: pluginId))
    }

    @Test(".purahplugin staged review commits into isolated installedPluginsDirectory on confirm and cleans up staging without installing on cancel")
    func testPurahPluginArchiveStagedReviewCommitAndCancel() async throws {
        let workDir = try makeTempDir(prefix: "p7-archive-review")
        defer { try? FileManager.default.removeItem(at: workDir) }

        let srcDir = workDir.appendingPathComponent("archive-src", isDirectory: true)
        try FileManager.default.createDirectory(at: srcDir, withIntermediateDirectories: true)

        let pluginId = "com.test.p7.archivereview"
        let manifest = makeManifest(id: pluginId, displayName: "ArchiveReviewJS", entry: "index.js")
        try JSONEncoder().encode(manifest).write(to: srcDir.appendingPathComponent("manifest.json"))
        let script = """
        module.exports = {
            renderDrawer: function(ctx) {
                return { type: "text", text: "Archive Review V1" };
            }
        };
        """
        try script.write(to: srcDir.appendingPathComponent("index.js"), atomically: true, encoding: .utf8)

        let archiveURL = workDir.appendingPathComponent("review.purahplugin")
        try zipDirectory(srcDir, to: archiveURL)
        #expect(JSPluginLoader.isPurahPluginArchive(archiveURL))

        let installedDir = workDir.appendingPathComponent("installed", isDirectory: true)
        let stagingRoot = workDir.appendingPathComponent("staging", isDirectory: true)
        let installer = RemotePluginPackageInstaller(
            installedPluginsDirectory: installedDir,
            stagingRootDirectory: stagingRoot
        )
        let expectedCommittedDir = installedDir.appendingPathComponent(pluginId, isDirectory: true)

        let defaults = TestDefaults.make(TestDefaults.uniqueName("p7_archive_review"))
        let store = PurahWorkspaceStore(userDefaults: defaults)
        let registry = PluginRegistry()
        let loader = JSPluginLoader(userDefaults: defaults, secretStore: InMemorySecretStore())
        let coordinator = ExternalPluginWorkflowCoordinator()
        defer {
            loader.stopAllWatchers()
            loader.unloadPlugin(id: pluginId)
        }

        // A. Cancel path: staging dir is cleaned up and nothing is written to installedPluginsDirectory
        let stagedCancel = try await installer.stageLocalArchive(at: archiveURL)
        #expect(FileManager.default.fileExists(atPath: stagedCancel.stagingDirectory.path))
        #expect(!FileManager.default.fileExists(atPath: expectedCommittedDir.path))

        let previewCancel = try loader.loadPlugin(
            from: stagedCancel.artifactURL,
            allowReplaceExisting: false,
            registry: registry
        )
        let cancelReview = StagedPluginReview(
            plugin: previewCancel,
            dylibURL: nil,
            packageDir: nil,
            isJavaScriptPlugin: true,
            stagedArchiveInstall: stagedCancel
        )
        coordinator.cancelStagedReview(cancelReview, jsLoader: loader, packageInstaller: installer)

        #expect(loader.loadedPlugin(for: pluginId) == nil)
        #expect(!FileManager.default.fileExists(atPath: stagedCancel.stagingDirectory.path))
        #expect(!FileManager.default.fileExists(atPath: expectedCommittedDir.path))
        #expect(loader.installedFolderPath(for: pluginId) == nil)
        #expect(!loader.isWatching(pluginId: pluginId))

        // B. Commit path: installs into isolated installedPluginsDirectory, replaces staged preview, and activates
        let stagedCommit = try await installer.stageLocalArchive(at: archiveURL)
        #expect(FileManager.default.fileExists(atPath: stagedCommit.stagingDirectory.path))
        #expect(!FileManager.default.fileExists(atPath: expectedCommittedDir.path))

        let previewCommit = try loader.loadPlugin(
            from: stagedCommit.artifactURL,
            allowReplaceExisting: false,
            registry: registry
        )
        let commitReview = StagedPluginReview(
            plugin: previewCommit,
            dylibURL: nil,
            packageDir: nil,
            isJavaScriptPlugin: true,
            stagedArchiveInstall: stagedCommit
        )
        let didActivate = coordinator.activateReviewedPlugin(
            commitReview,
            store: store,
            jsLoader: loader,
            registry: registry,
            packageInstaller: installer
        )
        #expect(didActivate)

        #expect(!FileManager.default.fileExists(atPath: stagedCommit.stagingDirectory.path))
        #expect(FileManager.default.fileExists(atPath: expectedCommittedDir.appendingPathComponent("index.js").path))

        let rememberedPath = try #require(loader.installedFolderPath(for: pluginId))
        let canonicalCommittedPath = expectedCommittedDir.standardizedFileURL.resolvingSymlinksInPath().path
        #expect(rememberedPath == canonicalCommittedPath)
        #expect(!rememberedPath.hasPrefix(stagingRoot.standardizedFileURL.resolvingSymlinksInPath().path))

        let activePlugin = try #require(registry.plugin(for: pluginId) as? JSBackedPodPlugin)
        #expect(activePlugin !== previewCommit)
        #expect(activePlugin.packageURL.standardizedFileURL.resolvingSymlinksInPath().path == canonicalCommittedPath)
        #expect(loader.isWatching(pluginId: pluginId))

        let payload = PurahABIContextPayload.from(store: store, pluginId: pluginId)
        #expect(activePlugin.sandbox.renderNode("renderDrawer", contextPayload: payload) == .text(text: "Archive Review V1"))
    }
}

private struct StaticMockRemoteFetcher: RemotePluginDataFetching {
    let data: Data
    func fetchData(from url: URL, timeout: TimeInterval, maxBytes: Int) async throws -> Data {
        data
    }
}

private final class LockedTestCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var _value = 0
    var value: Int {
        lock.lock(); defer { lock.unlock() }
        return _value
    }
    func increment() {
        lock.lock(); defer { lock.unlock() }
        _value += 1
    }
}

private final class LockedTestBox<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var _value: T
    init(_ value: T) { self._value = value }
    func get() -> T {
        lock.lock(); defer { lock.unlock() }
        return _value
    }
    func set(_ newValue: T) {
        lock.lock(); defer { lock.unlock() }
        _value = newValue
    }
}
