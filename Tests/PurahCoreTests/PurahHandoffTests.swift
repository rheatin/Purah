// Tests/PurahCoreTests/PurahHandoffTests.swift
import Foundation
import AppKit
import SwiftUI
import UniformTypeIdentifiers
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

        // Oversized metadata (> 16 KiB) rejected
        let hugeMetadata = ["blob": String(repeating: "x", count: PurahHandoffPayload.maximumMetadataBytes + 1)]
        #expect(PurahHandoffPayload.text("ok", metadata: hugeMetadata).validated() == nil)
    }

    @Test("Terminal handoff flattens interior newlines to prevent auto-executing multiline commands")
    func testTerminalHandoffFlattensInteriorNewlines() {
        let multiline = PurahHandoffPayload.text("echo safe\nrm -rf ~\r\nwhoami")
        let formatted = TerminalPlugin.formattedHandoffCommand(for: multiline)
        #expect(formatted == "echo safe rm -rf ~ whoami")
        #expect(formatted?.contains("\n") == false)
        #expect(formatted?.contains("\r") == false)
    }

    @Test("Onboarding rig preset notifies onPodEnabledChanged for disabled and enabled pods")
    func testOnboardingPresetNotifiesPodEnableChanges() {
        let store = makeIsolatedStore()
        var changes: [String: Bool] = [:]
        store.onPodEnabledChanged = { id, enabled in
            changes[id] = enabled
        }

        store.applyOnboardingRigPreset(.starter)

        // Pods disabled by Starter must emit false so PluginRegistry unmounts them.
        #expect(changes["vitals"] == false)
        #expect(changes["terminal"] == false)
        #expect(changes["calendar"] == false)
        #expect(changes["shelf"] == false)
        #expect(changes["scripts"] == false)
    }

    @Test("Rail drop routes file URLs, in-memory image data, and plain text via handleRailDrop")
    func testHandleRailDropCoversFilesImagesAndText() async throws {
        let store = makeIsolatedStore()
        let receiver = MockHandoffPlugin(
            id: "test.handoff.drop.receiver",
            displayName: "Drop Receiver",
            targets: [
                PurahHandoffTarget(
                    id: "any",
                    title: "Accept Any",
                    acceptedKinds: [.file, .image, .text],
                    autoExpandDrawer: false
                )
            ]
        )

        let registry = PluginRegistry.shared
        registry.register(receiver, store: store)
        defer {
            registry.unregister(id: receiver.manifest.id, store: store)
            registry.unregisterCatalog(id: receiver.manifest.id)
        }
        let pod = receiver.manifest.makeDefaultSlotPod(isEnabled: true)
        store.pods = [pod]

        let ctx = PurahPluginContext(
            pod: pod,
            edge: .right,
            railWidth: 8,
            slotHeight: 200,
            drawerWidth: 300,
            isExpanded: false,
            isPinned: false,
            accentColor: .blue,
            palette: ThemeManager.shared.palette,
            store: store,
            requestExpand: {},
            requestDismiss: {},
            togglePin: {}
        )

        // 1. Plain text provider
        let textProvider = NSItemProvider(object: "Hello rail drop" as NSString)
        #expect(PurahHandoffRouter.handleRailDrop(providers: [textProvider], into: receiver, context: ctx, registry: registry))

        // 2. Raw in-memory PNG image provider (no file URL)
        let img = NSImage(size: NSSize(width: 8, height: 8))
        img.lockFocus()
        NSColor.systemBlue.drawSwatch(in: NSRect(x: 0, y: 0, width: 8, height: 8))
        img.unlockFocus()
        let pngData = try #require(
            img.tiffRepresentation.flatMap { NSBitmapImageRep(data: $0)?.representation(using: .png, properties: [:]) }
        )
        let imageProvider = NSItemProvider()
        imageProvider.registerDataRepresentation(forTypeIdentifier: UTType.image.identifier, visibility: .all) { completion in
            completion(pngData, nil)
            return nil
        }
        #expect(PurahHandoffRouter.handleRailDrop(providers: [imageProvider], into: receiver, context: ctx, registry: registry))

        // 3. File URL provider
        let tmpFile = FileManager.default.temporaryDirectory
            .appendingPathComponent("purah-rail-drop-\(UUID().uuidString).txt")
        try "sample".write(to: tmpFile, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: tmpFile) }
        let fileProvider = NSItemProvider(contentsOf: tmpFile)
        #expect(fileProvider != nil)
        if let fileProvider {
            #expect(PurahHandoffRouter.handleRailDrop(providers: [fileProvider], into: receiver, context: ctx, registry: registry))
        }

        // Wait briefly for async NSItemProvider callbacks to land on MainActor
        for _ in 0..<40 where receiver.received.count < 3 {
            try? await Task.sleep(nanoseconds: 25_000_000)
        }

        let kinds = Set(receiver.received.map(\.payload.kind))
        #expect(kinds.contains(.text))
        #expect(kinds.contains(.image))
        #expect(kinds.contains(.file))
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

    // MARK: - C-ABI Plugin Handoff (Deterministic + Compiled Example)

    nonisolated private static var builtExampleDylib: URL? {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let candidates = [
            "Examples/PurahExamplePlugin/.build/release/libPurahExamplePlugin.dylib",
            "Examples/PurahExamplePlugin/.build/debug/libPurahExamplePlugin.dylib"
        ]
        return candidates
            .map { root.appendingPathComponent($0) }
            .first { FileManager.default.fileExists(atPath: $0.path) }
    }

    @Test("DynamicABIPodPlugin exposes C-ABI handoff targets and delivers payload via receiveHandoffFn")
    func testDynamicABIClosureHandoffRoundTrip() {
        let store = makeIsolatedStore()
        let manifest = PurahPluginManifest(
            id: "test.handoff.cabi.plugin",
            displayName: "C-ABI Handoff",
            systemIcon: "cpu",
            description: "C-ABI handoff test double",
            defaultEdge: .right,
            preferredZone: .goldenAction,
            defaultColorHex: "#FF9500"
        )

        CABIHandOffCapture.reset()
        let targetsFn: @convention(c) (UnsafePointer<CChar>) -> UnsafePointer<CChar>? = { _ in
            CABIHandOffCapture.targetsCString
        }
        let receiveFn: @convention(c) (UnsafePointer<CChar>, UnsafePointer<CChar>, UnsafePointer<CChar>) -> Int32 = { _, targetPtr, payloadPtr in
            let target = String(cString: targetPtr)
            let payloadJSON = String(cString: payloadPtr)
            return CABIHandOffCapture.record(targetId: target, payloadJSON: payloadJSON) ? 1 : 0
        }

        let plugin = DynamicABIPodPlugin(
            manifest: manifest,
            handoffTargetsFn: targetsFn,
            receiveHandoffFn: receiveFn
        )
        let registry = PluginRegistry.shared
        registry.register(plugin, store: store)
        defer {
            registry.unregister(id: manifest.id, store: store)
            registry.unregisterCatalog(id: manifest.id)
        }
        store.pods = [manifest.makeDefaultSlotPod(isEnabled: true)]

        #expect(plugin.handoffTargets.count == 1)
        #expect(plugin.handoffTargets.first?.id == "ingest_c")

        let delivered = PurahHandoffRouter.deliver(
            .text("From C-ABI test", sourcePluginId: "clipboard"),
            toPluginId: manifest.id,
            targetId: "ingest_c",
            store: store,
            registry: registry
        )
        #expect(delivered)
        #expect(CABIHandOffCapture.lastTargetId == "ingest_c")
        #expect(CABIHandOffCapture.lastPayloadText == "From C-ABI test")
    }

    @Test(
        "Compiled example C-ABI plugin exposes handoff targets and receives text handoff",
        .enabled(if: PurahHandoffTests.builtExampleDylib != nil, "Build Examples/PurahExamplePlugin first")
    )
    func testCompiledExamplePluginHandoff() throws {
        let sourceDylib = try #require(Self.builtExampleDylib)
        let copyDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("purah-handoff-dylib-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: copyDir, withIntermediateDirectories: true)
        let dylibURL = copyDir.appendingPathComponent(sourceDylib.lastPathComponent)
        try FileManager.default.copyItem(at: sourceDylib, to: dylibURL)
        defer { try? FileManager.default.removeItem(at: copyDir) }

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

    // MARK: - Built-In Pod Handoff Routing

    @Test("Built-in pods receive handoffs without touching user stores and AI stages without auto-sending")
    func testBuiltInPodHandoffReceivers() throws {
        let suite = "com.purah.tests.handoff.builtin.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("purah-handoff-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let store = PurahWorkspaceStore(userDefaults: defaults)

        let aiStorage = ScopedPluginStorage(pluginId: "ai", defaults: defaults)
        let aiFileStorage = PurahPluginFileStorage(pluginId: "ai", customBaseDirectory: tempRoot)
        let aiRepo = PurahDiskRepository<AIChatSession>(pluginId: "ai", customStorage: aiFileStorage)
        let aiState = AIAssistantPluginState(
            storage: aiStorage,
            repository: aiRepo,
            secretStore: InMemorySecretStore()
        )
        let aiPlugin = AIAssistantPlugin(state: aiState)

        let notesStorage = ScopedPluginStorage(pluginId: "notes", defaults: defaults)
        let notesFileStorage = PurahPluginFileStorage(pluginId: "notes", customBaseDirectory: tempRoot)
        let notesState = NotesPluginState(storage: notesStorage, fileStorage: notesFileStorage)
        let notesPlugin = QuickNotesPlugin(state: notesState)

        let shelfStorage = ScopedPluginStorage(pluginId: "shelf", defaults: defaults)
        let shelfFileStorage = PurahPluginFileStorage(pluginId: "shelf", customBaseDirectory: tempRoot)
        let shelfState = ShelfPluginState(storage: shelfStorage, fileStorage: shelfFileStorage)
        let shelfPlugin = DropShelfPlugin(state: shelfState)

        let todoStorage = ScopedPluginStorage(pluginId: "todo", defaults: defaults)
        let todoState = TodoPluginState(storage: todoStorage)
        let todoPlugin = TodoPlugin(state: todoState)

        let terminalStorage = ScopedPluginStorage(pluginId: "terminal", defaults: defaults)
        let terminalState = TerminalPluginState(storage: terminalStorage)
        let terminalPlugin = TerminalPlugin(state: terminalState)

        let registry = PluginRegistry.shared
        let previousAI = registry.plugin(for: "ai")
        let previousNotes = registry.plugin(for: "notes")
        let previousShelf = registry.plugin(for: "shelf")
        let previousTodo = registry.plugin(for: "todo")
        let previousTerminal = registry.plugin(for: "terminal")

        for plugin in [aiPlugin as any PurahPodPlugin, notesPlugin, shelfPlugin, todoPlugin, terminalPlugin] {
            registry.register(plugin, store: store)
        }
        defer {
            for (id, prev) in [("ai", previousAI), ("notes", previousNotes), ("shelf", previousShelf), ("todo", previousTodo), ("terminal", previousTerminal)] {
                if let prev {
                    registry.register(prev, store: store)
                } else {
                    registry.unregister(id: id, store: store)
                    registry.unregisterCatalog(id: id)
                }
            }
        }

        store.pods = [
            aiPlugin.manifest.makeDefaultSlotPod(isEnabled: true),
            notesPlugin.manifest.makeDefaultSlotPod(isEnabled: true),
            shelfPlugin.manifest.makeDefaultSlotPod(isEnabled: true),
            todoPlugin.manifest.makeDefaultSlotPod(isEnabled: true),
            terminalPlugin.manifest.makeDefaultSlotPod(isEnabled: true)
        ]

        // 1. Text -> AI prefills composer & opens drawer without starting a stream
        let aiSent = PurahHandoffRouter.deliver(
            .text("Summarize release notes", sourcePluginId: "clipboard"),
            toPluginId: "ai",
            store: store,
            registry: registry
        )
        #expect(aiSent)
        #expect(aiState.currentInputText == "Summarize release notes")
        #expect(!aiState.isStreaming)
        #expect(store.activeDrawerPodId == "ai")

        // 2. Text -> Notes creates a new note
        let notesBefore = notesState.documents.count
        let noteSent = PurahHandoffRouter.deliver(
            .text("Remember to test rail drop", title: "Release Checklist", sourcePluginId: "clipboard"),
            toPluginId: "notes",
            store: store,
            registry: registry
        )
        #expect(noteSent)
        #expect(notesState.documents.count == notesBefore + 1)
        #expect(notesState.currentDocument?.content.contains("Remember to test rail drop") == true)

        // 3. File -> Shelf stashes file (and AI file handoff does not persist allowPath)
        let sampleFile = tempRoot.appendingPathComponent("spec.txt")
        try "hello".write(to: sampleFile, atomically: true, encoding: .utf8)
        let aiFileSent = PurahHandoffRouter.deliver(
            .files([sampleFile.path], kind: .file, sourcePluginId: "shelf"),
            toPluginId: "ai",
            store: store,
            registry: registry
        )
        #expect(aiFileSent)
        #expect(!aiState.allowedFilePaths.contains(sampleFile.standardizedFileURL.path))

        let shelfSent = PurahHandoffRouter.deliver(
            .files([sampleFile.path], kind: .file, sourcePluginId: "clipboard"),
            toPluginId: "shelf",
            store: store,
            registry: registry
        )
        #expect(shelfSent)
        #expect(shelfState.files.contains(where: { $0.name == "spec.txt" }))

        // 4. Text -> Todo adds first non-empty line
        let todosBefore = todoState.todos.count
        let todoSent = PurahHandoffRouter.deliver(
            .text("Ship Purah v0.10.0\nSecond line details", sourcePluginId: "notes"),
            toPluginId: "todo",
            store: store,
            registry: registry
        )
        #expect(todoSent)
        #expect(todoState.todos.count == todosBefore + 1)
        #expect(todoState.todos.contains(where: { $0.title == "Ship Purah v0.10.0" }))

        // 5. Default PurahPodPlugin supportedDropTypes derives from handoffTargets
        #expect(!notesPlugin.supportedDropTypes.isEmpty)
        #expect(!terminalPlugin.supportedDropTypes.isEmpty)
        #expect(!todoPlugin.supportedDropTypes.isEmpty)

        // 6. Send-to submenu builds one compact entry containing only other enabled targets
        let submenu = PurahHandoffRouter.sendToSubmenuEntry(
            for: .text("Share me", sourcePluginId: "notes"),
            store: store,
            registry: registry
        )
        if case .item(let root)? = submenu {
            let childTitles = root.children.compactMap { entry -> String? in
                if case .item(let item) = entry { return item.title }
                return nil
            }
            #expect(childTitles.contains("handoff.target.ask_ai".localized))
            #expect(childTitles.contains("handoff.target.new_todo".localized))
            #expect(!childTitles.contains("handoff.target.new_note".localized)) // self excluded
        } else {
            Issue.record("Expected Send to… submenu entry")
        }
    }

    // MARK: - Live Runtime Blocker Regression Tests

    @MainActor
    private final class MockSteppedHandoffPlugin: PurahPodPlugin {
        nonisolated let manifest: PurahPluginManifest
        let handoffTargets: [PurahHandoffTarget]
        var chipIds: [String] = ["chip-existing"]

        init(id: String) {
            self.manifest = PurahPluginManifest(
                id: id,
                displayName: "Stepped Target",
                systemIcon: "checklist",
                description: "Mock stepped handoff target",
                defaultEdge: .right,
                preferredZone: .goldenAction,
                defaultColorHex: "#30D158"
            )
            self.handoffTargets = [
                PurahHandoffTarget(
                    id: "add",
                    title: "Add Stepped Item",
                    acceptedKinds: [.text],
                    autoExpandDrawer: true
                )
            ]
        }

        var supportedDrawerModes: Set<PurahDrawerMode> { [.composite, .stepped] }
        func isDecomposed(store: PurahWorkspaceStore) -> Bool { true }
        func subItemCount(store: PurahWorkspaceStore) -> Int { chipIds.count }
        func ownsSubItemId(_ itemId: String, store: PurahWorkspaceStore) -> Bool {
            chipIds.contains(itemId)
        }
        func steppedItems(context: PurahPluginContext) -> [PurahPluginSubItem] {
            chipIds.map { id in
                PurahPluginSubItem(id: id, title: id, systemIcon: "circle")
            }
        }
        func makeDrawerView(context: PurahPluginContext) -> AnyView { AnyView(EmptyView()) }

        func receiveHandoff(
            _ payload: PurahHandoffPayload,
            targetId: String,
            context: PurahPluginContext
        ) -> Bool {
            chipIds.insert("chip-newest", at: 0)
            return true
        }
    }

    private func makeTestNotesTextView(frame: NSRect) -> PurahNotesNSTextView {
        let storage = NSTextStorage()
        let layoutManager = NSLayoutManager()
        storage.addLayoutManager(layoutManager)
        let textContainer = NSTextContainer(containerSize: NSSize(width: frame.width, height: CGFloat.greatestFiniteMagnitude))
        textContainer.widthTracksTextView = true
        layoutManager.addTextContainer(textContainer)
        let textView = PurahNotesNSTextView(frame: frame, textContainer: textContainer)
        textView.isVerticallyResizable = false
        return textView
    }

    @Test("Fallback host context menu catcher yields right-clicks to inner item rows and text editors")
    func testFallbackHostContextMenuYieldsToInnerItemAndEditor() throws {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 280, height: 220),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 280, height: 220))
        window.contentView = container

        let innerCatcher = PurahContextMenuCatcherView(frame: NSRect(x: 10, y: 10, width: 260, height: 44))
        innerCatcher.isFallbackHostMenu = false
        innerCatcher.entries = [
            .item(PurahDropdownItem(id: "inner-send", title: "Send to…", showsCheckmark: false, action: {}))
        ]

        let notesEditor = makeTestNotesTextView(frame: NSRect(x: 10, y: 70, width: 260, height: 80))
        notesEditor.isEditable = true
        notesEditor.isSelectable = true

        let outerFallback = PurahContextMenuCatcherView(frame: NSRect(x: 0, y: 0, width: 280, height: 220))
        outerFallback.isFallbackHostMenu = true
        outerFallback.entries = [
            .item(PurahDropdownItem(id: "host-pin", title: "Pin Drawer", showsCheckmark: false, action: {}))
        ]

        // Mount outer fallback LAST (frontmost in AppKit hitTest order, mirroring SwiftUI .overlay).
        container.addSubview(innerCatcher)
        container.addSubview(notesEditor)
        container.addSubview(outerFallback)

        let rightClick = try #require(
            NSEvent.mouseEvent(
                with: .rightMouseDown,
                location: NSPoint(x: 50, y: 30),
                modifierFlags: [],
                timestamp: 0,
                windowNumber: window.windowNumber,
                context: nil,
                eventNumber: 1,
                clickCount: 1,
                pressure: 1.0
            )
        )
        let ctrlLeftClick = try #require(
            NSEvent.mouseEvent(
                with: .leftMouseDown,
                location: NSPoint(x: 50, y: 30),
                modifierFlags: [.control],
                timestamp: 0,
                windowNumber: window.windowNumber,
                context: nil,
                eventNumber: 2,
                clickCount: 1,
                pressure: 1.0
            )
        )
        let plainLeftClick = try #require(
            NSEvent.mouseEvent(
                with: .leftMouseDown,
                location: NSPoint(x: 50, y: 30),
                modifierFlags: [],
                timestamp: 0,
                windowNumber: window.windowNumber,
                context: nil,
                eventNumber: 3,
                clickCount: 1,
                pressure: 1.0
            )
        )

        defer { PurahContextMenuCatcherView.testingCurrentEventOverride = nil }

        // 1. Right-click over inner row yields from outer fallback to inner catcher
        PurahContextMenuCatcherView.testingCurrentEventOverride = rightClick
        #expect(container.hitTest(NSPoint(x: 60, y: 30)) === innerCatcher)

        // 2. Right-click over notes text editor yields from outer fallback to PurahNotesNSTextView
        #expect(container.hitTest(NSPoint(x: 60, y: 100)) === notesEditor)

        // 3. Right-click over empty header/chrome (outside inner catchers/editors) claims outer fallback
        #expect(container.hitTest(NSPoint(x: 60, y: 195)) === outerFallback)

        // 4. Control-left-click follows the exact same routing
        PurahContextMenuCatcherView.testingCurrentEventOverride = ctrlLeftClick
        #expect(container.hitTest(NSPoint(x: 60, y: 30)) === innerCatcher)
        #expect(container.hitTest(NSPoint(x: 60, y: 195)) === outerFallback)

        // 5. Normal left-click is never intercepted by context menu catchers
        PurahContextMenuCatcherView.testingCurrentEventOverride = plainLeftClick
        #expect(container.hitTest(NSPoint(x: 60, y: 30)) !== innerCatcher)
        #expect(container.hitTest(NSPoint(x: 60, y: 195)) !== outerFallback)
    }

    @Test("Deliver sets transient handoff activation hold and activates first stepped sub-item when target is decomposed")
    func testDeliverSetsHandoffHoldAndActivatesFirstSteppedChip() {
        let store = makeIsolatedStore()
        let steppedPlugin = MockSteppedHandoffPlugin(id: "test.handoff.stepped.target")

        let registry = PluginRegistry.shared
        registry.register(steppedPlugin, store: store)
        defer {
            registry.unregister(id: steppedPlugin.manifest.id, store: store)
            registry.unregisterCatalog(id: steppedPlugin.manifest.id)
        }
        store.pods = [steppedPlugin.manifest.makeDefaultSlotPod(isEnabled: true)]

        let ok = PurahHandoffRouter.deliver(
            .text("New stepped handoff", sourcePluginId: "clipboard"),
            toPluginId: steppedPlugin.manifest.id,
            store: store,
            registry: registry
        )

        #expect(ok)
        #expect(store.activeDrawerPodId == steppedPlugin.manifest.id)
        #expect(store.activeDrawerItemId == "chip-newest")
        #expect(store.handoffActivationHoldUntil != nil)
        #expect(store.isHoldingHandoffDrawer(on: .right))
        #expect(!store.isHoldingHandoffDrawer(on: .left))

        // Dismissing the drawer immediately clears the transient handoff hold
        store.dismissActiveDrawer()
        #expect(store.handoffActivationHoldUntil == nil)
        #expect(!store.isHoldingHandoffDrawer(on: .right))
    }

    @Test("PurahNotesNSTextView suppresses stock AppKit NSMenu and surfaces themed Send to… + edit entries")
    func testNotesEditorMenuSurfacesSendToSubmenu() throws {
        defer { PurahContextMenuController.shared.dismiss() }
        let store = makeIsolatedStore()
        let receiver = MockHandoffPlugin(
            id: "test.handoff.notes.receiver",
            displayName: "Receiver",
            targets: [
                PurahHandoffTarget(
                    id: "ingest",
                    title: "Ingest Note Text",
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

        let textView = makeTestNotesTextView(frame: NSRect(x: 0, y: 0, width: 240, height: 120))
        textView.workspaceStore = store
        textView.string = "Hello from Quick Notes"

        let event = try #require(
            NSEvent.mouseEvent(
                with: .rightMouseDown,
                location: NSPoint(x: 20, y: 20),
                modifierFlags: [],
                timestamp: 0,
                windowNumber: 0,
                context: nil,
                eventNumber: 1,
                clickCount: 1,
                pressure: 1.0
            )
        )

        // Stock AppKit NSMenu must be suppressed so macOS never draws an unthemed menu.
        #expect(textView.menu(for: event) == nil)

        // Without a selection: Send to… uses full note text, Cut/Copy are disabled, Paste/Select All are enabled.
        textView.setSelectedRange(NSRange(location: 0, length: 0))
        let unselectedItems = textView.buildEditorContextMenuEntries().compactMap { entry -> PurahDropdownItem? in
            guard case .item(let item) = entry else { return nil }
            return item
        }
        let sendToItem = try #require(unselectedItems.first(where: { $0.title == "handoff.send_to".localized }))
        let childTitles = sendToItem.children.compactMap { entry -> String? in
            guard case .item(let item) = entry else { return nil }
            return item.title
        }
        #expect(childTitles.contains("Ingest Note Text"))

        let cutItem = try #require(unselectedItems.first(where: { $0.id == "notes-cut" }))
        let copyItem = try #require(unselectedItems.first(where: { $0.id == "notes-copy" }))
        let pasteItem = try #require(unselectedItems.first(where: { $0.id == "notes-paste" }))
        let selectAllItem = try #require(unselectedItems.first(where: { $0.id == "notes-select-all" }))
        #expect(cutItem.isDisabled)
        #expect(copyItem.isDisabled)
        #expect(!pasteItem.isDisabled)
        #expect(!selectAllItem.isDisabled)

        // Selecting text enables Cut and Copy.
        selectAllItem.action()
        #expect(textView.selectedRange().length == (textView.string as NSString).length)
        let selectedItems = textView.buildEditorContextMenuEntries().compactMap { entry -> PurahDropdownItem? in
            guard case .item(let item) = entry else { return nil }
            return item
        }
        #expect(selectedItems.first(where: { $0.id == "notes-cut" })?.isDisabled == false)
        #expect(selectedItems.first(where: { $0.id == "notes-copy" })?.isDisabled == false)

        // Right-clicking presents PurahContextMenuController instead of NSMenu.
        textView.rightMouseDown(with: event)
        #expect(PurahContextMenuController.shared.isVisible)
    }
}

private enum CABIHandOffCapture {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var _lastTargetId: String?
    nonisolated(unsafe) private static var _lastPayloadText: String?

    nonisolated(unsafe) static let targetsCString: UnsafePointer<CChar> = {
        let json = #"[{"id":"ingest_c","title":"Ingest C","systemImage":"cpu","acceptedKinds":["text"],"autoExpandDrawer":false}]"#
        return UnsafePointer(strdup(json)!)
    }()

    static var lastTargetId: String? {
        lock.lock()
        defer { lock.unlock() }
        return _lastTargetId
    }

    static var lastPayloadText: String? {
        lock.lock()
        defer { lock.unlock() }
        return _lastPayloadText
    }

    static func reset() {
        lock.lock()
        _lastTargetId = nil
        _lastPayloadText = nil
        lock.unlock()
    }

    static func record(targetId: String, payloadJSON: String) -> Bool {
        guard let data = payloadJSON.data(using: .utf8),
              let payload = try? JSONDecoder().decode(PurahHandoffPayload.self, from: data) else {
            return false
        }
        lock.lock()
        _lastTargetId = targetId
        _lastPayloadText = payload.text
        lock.unlock()
        return true
    }
}

private final class InMemorySecretStore: SecretStore, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: String] = [:]

    func secret(forKey key: String) -> String? {
        lock.lock()
        defer { lock.unlock() }
        return values[key]
    }

    func setSecret(_ value: String?, forKey key: String) {
        lock.lock()
        values[key] = value
        lock.unlock()
    }
}
