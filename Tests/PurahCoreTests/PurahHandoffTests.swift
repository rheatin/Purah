// Tests/PurahCoreTests/PurahHandoffTests.swift
import Foundation
import SwiftUI
import Testing
@testable import PurahCore
@testable import PurahUI

@Suite("Cross-Pod Handoff Protocol & ABI")
@MainActor
struct PurahHandoffTests {

    // MARK: - Test Double

    @MainActor
    private final class MockHandoffPlugin: PurahPodPlugin {
        nonisolated let manifest: PurahPluginManifest
        let handoffTargets: [PurahHandoffTarget]
        var received: [(targetId: String, payload: PurahHandoffPayload)] = []
        var acceptResult: Bool = true

        init(
            id: String,
            displayName: String,
            targets: [PurahHandoffTarget]
        ) {
            self.manifest = PurahPluginManifest(
                id: id,
                displayName: displayName,
                systemIcon: "sparkles",
                description: "Mock handoff plugin",
                defaultEdge: .right,
                preferredZone: .goldenAction,
                defaultColorHex: "#0A84FF"
            )
            self.handoffTargets = targets
        }

        func makeDrawerView(context: PurahPluginContext) -> AnyView { AnyView(EmptyView()) }

        func receiveHandoff(
            _ payload: PurahHandoffPayload,
            targetId: String,
            context: PurahPluginContext
        ) -> Bool {
            received.append((targetId, payload))
            return acceptResult
        }
    }

    private func makeIsolatedStore() -> PurahWorkspaceStore {
        let suite = "com.purah.tests.handoff.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        return PurahWorkspaceStore(userDefaults: defaults)
    }

    // MARK: - Payload Boundary Validation

    @Test("Payload validation rejects empty text, oversized text, and path traversal")
    func testPayloadBoundaryValidation() {
        // Empty text rejected
        #expect(PurahHandoffPayload.text("   \n  ").validated() == nil)

        // Oversized text (> 256 KiB) rejected
        let oversized = String(repeating: "a", count: PurahHandoffPayload.maximumTextBytes + 1)
        #expect(PurahHandoffPayload.text(oversized).validated() == nil)

        // Valid text passes
        let validText = PurahHandoffPayload.text("Hello Purah", sourcePluginId: "clipboard").validated()
        #expect(validText?.text == "Hello Purah")
        #expect(validText?.sourcePluginId == "clipboard")

        // Relative path rejected
        #expect(PurahHandoffPayload.files(["relative/path.txt"]).validated() == nil)

        // Path traversal rejected
        #expect(PurahHandoffPayload.files(["/tmp/../etc/passwd"]).validated() == nil)
        #expect(PurahHandoffPayload.files(["/Users/test/../../secret"]).validated() == nil)

        // Safe absolute path passes and normalizes
        let validFile = PurahHandoffPayload.files(["/tmp//example.txt"]).validated()
        #expect(validFile?.filePaths == ["/tmp/example.txt"])

        // Invalid URL without scheme rejected
        #expect(PurahHandoffPayload.url("not a url").validated() == nil)
        #expect(PurahHandoffPayload.url("https://example.com/docs").validated()?.url == "https://example.com/docs")
    }

    // MARK: - Destination Filtering & Delivery

    @Test("Router lists enabled compatible targets only and excludes source pod")
    func testAvailableDestinationsFiltersEnabledAndSelf() {
        let store = makeIsolatedStore()
        let sender = MockHandoffPlugin(
            id: "test.handoff.sender",
            displayName: "Sender",
            targets: [PurahHandoffTarget(id: "recv", title: "Self Target", acceptedKinds: [.text])]
        )
        let enabledReceiver = MockHandoffPlugin(
            id: "test.handoff.receiver.enabled",
            displayName: "Receiver",
            targets: [PurahHandoffTarget(id: "ingest", title: "Ingest Text", acceptedKinds: [.text, .url])]
        )
        let disabledReceiver = MockHandoffPlugin(
            id: "test.handoff.receiver.disabled",
            displayName: "Disabled",
            targets: [PurahHandoffTarget(id: "ingest", title: "Disabled Target", acceptedKinds: [.text])]
        )
        let filesOnlyReceiver = MockHandoffPlugin(
            id: "test.handoff.receiver.files",
            displayName: "Files",
            targets: [PurahHandoffTarget(id: "files", title: "Add Files", acceptedKinds: [.file])]
        )

        let registry = PluginRegistry.shared
        for plugin in [sender, enabledReceiver, disabledReceiver, filesOnlyReceiver] {
            registry.register(plugin, store: store)
        }
        defer {
            for plugin in [sender, enabledReceiver, disabledReceiver, filesOnlyReceiver] {
                registry.unregister(id: plugin.manifest.id, store: store)
                registry.unregisterCatalog(id: plugin.manifest.id)
            }
        }

        store.pods = [
            sender.manifest.makeDefaultSlotPod(isEnabled: true),
            enabledReceiver.manifest.makeDefaultSlotPod(isEnabled: true),
            disabledReceiver.manifest.makeDefaultSlotPod(isEnabled: false),
            filesOnlyReceiver.manifest.makeDefaultSlotPod(isEnabled: true)
        ]

        let textDests = PurahHandoffRouter.availableDestinations(
            for: .text,
            excluding: sender.manifest.id,
            store: store,
            registry: registry
        )
        #expect(textDests.count == 1)
        #expect(textDests.first?.pluginId == enabledReceiver.manifest.id)
        #expect(textDests.first?.target.id == "ingest")

        let fileDests = PurahHandoffRouter.availableDestinations(
            for: .file,
            excluding: sender.manifest.id,
            store: store,
            registry: registry
        )
        #expect(fileDests.count == 1)
        #expect(fileDests.first?.pluginId == filesOnlyReceiver.manifest.id)
    }

    @Test("Deliver routes payload to enabled target and auto-expands drawer")
    func testDeliverRoutesAndAutoExpands() {
        let store = makeIsolatedStore()
        let receiver = MockHandoffPlugin(
            id: "test.handoff.deliver.target",
            displayName: "Target",
            targets: [
                PurahHandoffTarget(
                    id: "open",
                    title: "Open Item",
                    acceptedKinds: [.text],
                    autoExpandDrawer: true
                )
            ]
        )

        let registry = PluginRegistry.shared
        registry.register(receiver, store: store)
        defer {
            registry.unregister(id: receiver.manifest.id, store: store)
            registry.unregisterCatalog(id: receiver.manifest.id)
        }
        store.pods = [receiver.manifest.makeDefaultSlotPod(isEnabled: true)]

        let payload = PurahHandoffPayload.text("Route me", sourcePluginId: "notes")
        let ok = PurahHandoffRouter.deliver(
            payload,
            toPluginId: receiver.manifest.id,
            targetId: "open",
            store: store,
            registry: registry
        )

        #expect(ok)
        #expect(receiver.received.count == 1)
        #expect(receiver.received.first?.targetId == "open")
        #expect(receiver.received.first?.payload.text == "Route me")
        #expect(store.activeDrawerPodId == receiver.manifest.id)
    }

    // MARK: - JS Plugin Handoff Round-Trip

    @Test("JavaScript plugin declares handoffTargets, receives handoff, and sends outbound handoff")
    func testJSPluginHandoffRoundTrip() {
        let suite = "com.purah.tests.handoff.js.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        let store = PurahWorkspaceStore(userDefaults: defaults)

        let receiverMock = MockHandoffPlugin(
            id: "test.handoff.js.downstream",
            displayName: "Downstream",
            targets: [PurahHandoffTarget(id: "accept", title: "Accept", acceptedKinds: [.text])]
        )

        let jsSource = """
        module.exports = {
            handoffTargets: function(ctx) {
                return [{
                    id: "capture",
                    title: "Capture Text",
                    systemImage: "tray.and.arrow.down",
                    acceptedKinds: ["text"],
                    autoExpandDrawer: false
                }];
            },
            onReceiveHandoff: function(targetId, payload, ctx) {
                if (targetId !== "capture" || !payload || !payload.text) return false;
                purah.storage.set("lastReceived", payload.text);
                return purah.sendHandoff(
                    { kind: "text", text: "echo:" + payload.text },
                    "test.handoff.js.downstream",
                    "accept"
                );
            },
            renderDrawer: function(ctx) {
                return { type: "text", text: String(purah.storage.get("lastReceived") || "") };
            }
        };
        """

        let jsManifest = PurahPluginManifest(
            id: "test.handoff.js.plugin",
            displayName: "JS Handoff",
            systemIcon: "bolt",
            description: "JS handoff test",
            defaultEdge: .right,
            preferredZone: .goldenAction,
            defaultColorHex: "#30D158"
        )
        let sandbox = JSPluginSandbox(pluginId: jsManifest.id, source: jsSource, userDefaults: defaults)
        let jsPlugin = JSBackedPodPlugin(
            manifest: jsManifest,
            packageURL: FileManager.default.temporaryDirectory,
            sandbox: sandbox
        )

        let registry = PluginRegistry.shared
        registry.register(jsPlugin, store: store)
        registry.register(receiverMock, store: store)
        defer {
            jsPlugin.invalidate()
            registry.unregister(id: jsPlugin.manifest.id, store: store)
            registry.unregister(id: receiverMock.manifest.id, store: store)
            registry.unregisterCatalog(id: jsPlugin.manifest.id)
            registry.unregisterCatalog(id: receiverMock.manifest.id)
        }

        store.pods = [
            jsManifest.makeDefaultSlotPod(isEnabled: true),
            receiverMock.manifest.makeDefaultSlotPod(isEnabled: true)
        ]

        #expect(jsPlugin.handoffTargets.count == 1)
        #expect(jsPlugin.handoffTargets.first?.id == "capture")

        let delivered = PurahHandoffRouter.deliver(
            .text("hello from host", sourcePluginId: "clipboard"),
            toPluginId: jsManifest.id,
            targetId: "capture",
            store: store,
            registry: registry
        )

        #expect(delivered)
        #expect(sandbox.storage.string(forKey: "lastReceived") == "\"hello from host\"")
        #expect(receiverMock.received.count == 1)
        #expect(receiverMock.received.first?.payload.text == "echo:hello from host")
        // Host stamped authentic sourcePluginId on JS outbound handoff
        #expect(receiverMock.received.first?.payload.sourcePluginId == jsManifest.id)
    }

    // MARK: - C-ABI Example Plugin Handoff

    @Test("Compiled example C-ABI plugin exposes handoff targets and receives text handoff")
    func testCompiledExamplePluginHandoff() throws {
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let releaseDylib = repoRoot.appendingPathComponent("Examples/PurahExamplePlugin/.build/release/libPurahExamplePlugin.dylib")
        let debugDylib = repoRoot.appendingPathComponent("Examples/PurahExamplePlugin/.build/debug/libPurahExamplePlugin.dylib")
        let dylibURL = FileManager.default.fileExists(atPath: releaseDylib.path) ? releaseDylib : debugDylib
        try #require(FileManager.default.fileExists(atPath: dylibURL.path), "Build Examples/PurahExamplePlugin first")

        let store = makeIsolatedStore()
        let loader = PluginDynamicLoader(userDefaults: UserDefaults(suiteName: "com.purah.tests.handoff.dylib.\(UUID().uuidString)")!)
        let plugin = try loader.loadPlugin(from: dylibURL)

        let registry = PluginRegistry.shared
        registry.register(plugin, store: store)
        defer {
            registry.unregister(id: plugin.manifest.id, store: store)
            registry.unregisterCatalog(id: plugin.manifest.id)
            loader.unloadPlugin(id: plugin.manifest.id)
        }
        store.pods = [plugin.manifest.makeDefaultSlotPod(isEnabled: true)]

        #expect(plugin.handoffTargets.contains(where: { $0.id == "set_intention" && $0.accepts(.text) }))

        let ok = PurahHandoffRouter.deliver(
            .text("Ship v0.10.0 handoff", sourcePluginId: "notes"),
            toPluginId: plugin.manifest.id,
            targetId: "set_intention",
            store: store,
            registry: registry
        )
        #expect(ok)
    }
}
