// Tests/PurahCoreTests/Phase7SwiftSDKAndIsolationTests.swift
import Testing
import Foundation
import Darwin
import SwiftUI
@testable import PurahCore
@testable import PurahUI
@testable import PurahPluginHostProtocol

@Suite("Phase 7.2 SwiftPM SDK, Track 2 Bridge, Isolation & Console Tests", .serialized)
@MainActor
struct Phase7SwiftSDKAndIsolationTests {

    private static var repoRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    private func makeIsolatedStore(_ suffix: String) -> PurahWorkspaceStore {
        PurahWorkspaceStore(userDefaults: TestDefaults.make(TestDefaults.uniqueName("phase72_\(suffix)")))
    }

    private static nonisolated func runCommand(
        executableURL: URL,
        arguments: [String],
        workingDirectory: URL
    ) async throws -> (status: Int32, output: String) {
        try await withCheckedThrowingContinuation { continuation in
            let process = Process()
            process.executableURL = executableURL
            process.arguments = arguments
            process.currentDirectoryURL = workingDirectory

            let pipe = Pipe()
            let handle = pipe.fileHandleForReading
            process.standardOutput = pipe
            process.standardError = pipe

            final class Box: @unchecked Sendable {
                let lock = NSLock()
                var data = Data()
                func append(_ chunk: Data) {
                    guard !chunk.isEmpty else { return }
                    lock.lock()
                    data.append(chunk)
                    lock.unlock()
                }
                func finish(_ tail: Data) -> String {
                    lock.lock()
                    defer { lock.unlock() }
                    if !tail.isEmpty { data.append(tail) }
                    return String(data: data, encoding: .utf8) ?? ""
                }
            }

            let box = Box()
            handle.readabilityHandler = { fh in
                box.append(fh.availableData)
            }
            process.terminationHandler = { proc in
                handle.readabilityHandler = nil
                let tail = handle.readDataToEndOfFile()
                try? handle.close()
                continuation.resume(returning: (proc.terminationStatus, box.finish(tail)))
            }
            do {
                try process.run()
            } catch {
                handle.readabilityHandler = nil
                try? handle.close()
                continuation.resume(throwing: error)
            }
        }
    }

    // MARK: - 1. Versioned SwiftPM SDK & Reference Theme Plugin

    @Test("Packages/PurahPluginSDK declares version 1.1.0, stays byte-identical to canonical SDKs, and builds cleanly")
    func testVersionedSwiftPMSDKParityAndBuild() async throws {
        let canonicalPluginSDK = Self.repoRoot.appendingPathComponent("Sources/PurahUI/Resources/PurahExternalPluginSDK.swift")
        let examplePluginSDK = Self.repoRoot.appendingPathComponent("Examples/PurahExamplePlugin/Sources/PurahExamplePlugin/PurahExternalPluginSDK.swift")
        let packagePluginSDK = Self.repoRoot.appendingPathComponent("Packages/PurahPluginSDK/Sources/PurahPluginSDK/PurahExternalPluginSDK.swift")

        let canonicalPluginData = try Data(contentsOf: canonicalPluginSDK)
        #expect(canonicalPluginData == (try Data(contentsOf: examplePluginSDK)))
        #expect(canonicalPluginData == (try Data(contentsOf: packagePluginSDK)))

        let pluginSDKSource = try String(contentsOf: canonicalPluginSDK, encoding: .utf8)
        #expect(pluginSDKSource.contains("public enum PurahSDKVersion"))
        #expect(pluginSDKSource.contains("public static let current = \"1.1.0\""))

        let canonicalThemeSDK = Self.repoRoot.appendingPathComponent("Sources/PurahUI/Resources/PurahExternalThemeSDK.swift")
        let packageThemeSDK = Self.repoRoot.appendingPathComponent("Packages/PurahPluginSDK/Sources/PurahThemeSDK/PurahExternalThemeSDK.swift")
        let exampleThemeSDK = Self.repoRoot.appendingPathComponent("Examples/PurahExampleThemePlugin/Sources/PurahExampleThemePlugin/PurahExternalThemeSDK.swift")
        let canonicalThemeData = try Data(contentsOf: canonicalThemeSDK)
        #expect(canonicalThemeData == (try Data(contentsOf: packageThemeSDK)))
        #expect(canonicalThemeData == (try Data(contentsOf: exampleThemeSDK)))

        let sdkDir = Self.repoRoot.appendingPathComponent("Packages/PurahPluginSDK", isDirectory: true)
        let invocation = PluginJITCompiler.swiftInvocation(arguments: ["build", "--disable-sandbox"])
        let (status, output) = try await Self.runCommand(
            executableURL: invocation.executableURL,
            arguments: invocation.arguments,
            workingDirectory: sdkDir
        )
        #expect(status == 0, "Packages/PurahPluginSDK failed to build:\n\(output)")

        // Reference Track 2 Theme Plugin also compiles cleanly under Swift 6
        let exampleThemeDir = Self.repoRoot.appendingPathComponent("Examples/PurahExampleThemePlugin", isDirectory: true)
        let (themeStatus, themeOutput) = try await Self.runCommand(
            executableURL: invocation.executableURL,
            arguments: invocation.arguments,
            workingDirectory: exampleThemeDir
        )
        #expect(themeStatus == 0, "Examples/PurahExampleThemePlugin failed to build:\n\(themeOutput)")
    }

    // MARK: - 2. Multi-Track Scaffold Generator (JS + Theme JSON + Theme Swift)

    @Test("Scaffold generator produces valid Track 1 JS, Track 1 Theme JSON, and Track 2 Theme Swift templates")
    func testMultiTrackScaffoldGeneration() throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("purah-phase72-scaffold-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        // 1. Track 1 JS Plugin
        let jsOptions = PurahPluginScaffoldOptions(
            pluginId: "com.example.js.pulse",
            displayName: "Pulse Meter",
            author: "Purah Tests",
            description: "Track 1 JS scaffold verification",
            systemIcon: "waveform.path.ecg",
            defaultEdge: .right,
            defaultColorHex: "#38BDF8",
            template: .track1JavaScript
        )
        let jsDir = try PurahPluginScaffoldGenerator.generatePackage(options: jsOptions, in: tempRoot)
        #expect(JSPluginLoader.isJSPluginDirectory(jsDir))
        let validated = try JSPluginLoader.validatePackage(at: jsDir)
        #expect(validated.manifest.id == "com.example.js.pulse")
        #expect(validated.manifest.runtime == "js")

        let jsDefaults = TestDefaults.make(TestDefaults.uniqueName("phase72_scaffold_js"))
        let entrySource = try String(contentsOf: validated.entryScriptURL, encoding: .utf8)
        let sandbox = JSPluginSandbox(
            pluginId: validated.manifest.id,
            source: entrySource,
            sourceURL: validated.entryScriptURL,
            userDefaults: jsDefaults
        )
        #expect(sandbox.runtimeState == .ready)
        let ctx = PurahABIContextPayload.forLoadTime(pluginId: validated.manifest.id)
        let rendered = sandbox.renderNode("renderDrawer", contextPayload: ctx)
        #expect(rendered != nil)
        sandbox.invalidate()

        // 2. Track 1 Theme JSON
        let themeJSONOptions = PurahPluginScaffoldOptions(
            pluginId: "com.example.theme.midnight",
            displayName: "Midnight Tint",
            author: "Purah Tests",
            description: "Track 1 declarative JSON theme",
            defaultColorHex: "#A855F7",
            template: .track1ThemeJSON
        )
        let themeJSONDir = try PurahPluginScaffoldGenerator.generatePackage(options: themeJSONOptions, in: tempRoot)
        let themeFile = themeJSONDir.appendingPathComponent("theme.json")
        #expect(FileManager.default.fileExists(atPath: themeFile.path))
        let decodedPack = try JSONDecoder().decode(PurahThemePack.self, from: try Data(contentsOf: themeFile))
        #expect(decodedPack.id == "com.example.theme.midnight")
        #expect(decodedPack.name == "Midnight Tint")
        #expect(decodedPack.dark?.primaryAccentHex == "#A855F7")

        // 3. Track 2 Theme Swift Package
        let themeSwiftOptions = PurahPluginScaffoldOptions(
            pluginId: "com.example.theme.crystal",
            displayName: "Crystal Surface",
            author: "Purah Tests",
            description: "Track 2 Swift Theme Package",
            defaultColorHex: "#22D3EE",
            template: .track2ThemeSwift
        )
        let themeSwiftDir = try PurahPluginScaffoldGenerator.generatePackage(options: themeSwiftOptions, in: tempRoot)
        #expect(FileManager.default.fileExists(atPath: themeSwiftDir.appendingPathComponent("Package.swift").path))
        #expect(FileManager.default.fileExists(atPath: themeSwiftDir.appendingPathComponent("theme.json").path))
        let sdkFile = themeSwiftDir.appendingPathComponent("Sources/CrystalSurface/PurahExternalThemeSDK.swift")
        let rendererFile = themeSwiftDir.appendingPathComponent("Sources/CrystalSurface/CrystalSurface.swift")
        #expect(FileManager.default.fileExists(atPath: sdkFile.path))
        #expect(FileManager.default.fileExists(atPath: rendererFile.path))
        let rendererSrc = try String(contentsOf: rendererFile, encoding: .utf8)
        #expect(rendererSrc.contains("@_cdecl(\"purahThemeABIVersion\")"))
        #expect(rendererSrc.contains("@_cdecl(\"purahThemeCreateSurfaceOverlayView\")"))
    }

    // MARK: - 3. Track 2 Host Bridge Closure

    @Test("Track 2 host bridge handles playSound, sub-item togglePin/dismiss ownership, and manifest-gated requestCapability")
    func testTrack2HostBridgeActions() async throws {
        let pluginId = "com.test.bridge.\(UUID().uuidString.prefix(8).lowercased())"
        let otherPodId = "com.test.other.\(UUID().uuidString.prefix(8).lowercased())"
        let subItemId = "\(pluginId)-alpha"

        let store = makeIsolatedStore("bridge")
        store.isToastSoundEnabled = true

        let manifest = PurahPluginManifest(
            id: pluginId,
            displayName: "Bridge Tester",
            systemIcon: "bolt.fill",
            description: "Verifies Track 2 host bridge closure",
            defaultEdge: .right,
            preferredZone: .glance,
            defaultColorHex: "#00D1FF",
            permissions: [.calendar]
        )
        let plugin = DynamicABIPodPlugin(manifest: manifest)
        store.pods.append(manifest.makeDefaultSlotPod(isEnabled: true))
        PluginRegistry.shared.register(plugin, store: store)

        let loader = PluginDynamicLoader.shared
        loader.registerStore(store, for: pluginId)
        loader.markLoadedForTesting(id: pluginId)
        loader.cacheSteppedItems(
            [PurahPluginSubItem(id: subItemId, title: "Alpha", systemIcon: "circle.fill")],
            for: pluginId
        )
        let previousCapHandler = loader.capabilityRequestHandler
        defer {
            loader.capabilityRequestHandler = previousCapHandler
            loader.cacheSteppedItems([], for: pluginId)
            loader.unmarkLoadedForTesting(id: pluginId)
            PluginRegistry.shared.unregister(id: pluginId, store: store)
            PluginDiagnosticConsole.shared.clear(pluginId: pluginId)
        }

        // 1. playSound
        SensoryFeedbackService.shared.resetForTesting()
        loader.handleExternalPluginAction(pluginId: pluginId, action: "playSound", payload: "Tink")
        #expect(SensoryFeedbackService.shared.lastPlayedSoundName == ToastNotificationSound.tink.rawValue)

        SensoryFeedbackService.shared.resetForTesting()
        store.isToastSoundEnabled = false
        loader.handleExternalPluginAction(pluginId: pluginId, action: "playSound", payload: "Glass")
        #expect(SensoryFeedbackService.shared.lastPlayedSoundName == nil)
        store.isToastSoundEnabled = true

        // 2. Sub-item togglePin (owned succeeds, unowned rejected)
        #expect(!store.isItemPinned(id: subItemId))
        loader.handleExternalPluginAction(pluginId: pluginId, action: "togglePin", payload: subItemId)
        #expect(store.isItemPinned(id: subItemId))

        loader.handleExternalPluginAction(pluginId: pluginId, action: "togglePin", payload: otherPodId)
        #expect(!store.isItemPinned(id: otherPodId))

        // 3. Sub-item dismiss respects pin state, then dismisses once unpinned
        store.activeDrawerPodId = pluginId
        store.activeDrawerItemId = subItemId
        loader.handleExternalPluginAction(pluginId: pluginId, action: "dismiss", payload: subItemId)
        #expect(store.activeDrawerItemId == subItemId, "Pinned sub-item must not be dismissed")

        loader.handleExternalPluginAction(pluginId: pluginId, action: "togglePin", payload: subItemId)
        #expect(!store.isItemPinned(id: subItemId))
        loader.handleExternalPluginAction(pluginId: pluginId, action: "dismiss", payload: subItemId)
        #expect(store.activeDrawerItemId == nil)
        #expect(store.activeDrawerPodId == nil)

        // Unowned sub-item dismiss must not touch another pod's active drawer
        store.activeDrawerPodId = otherPodId
        store.activeDrawerItemId = "\(otherPodId)-chip"
        loader.handleExternalPluginAction(pluginId: pluginId, action: "dismiss", payload: "\(otherPodId)-chip")
        #expect(store.activeDrawerItemId == "\(otherPodId)-chip")

        // 4. requestCapability: undeclared permission rejected, declared permission forwarded
        var requestedPermissions: [PluginPermission] = []
        loader.capabilityRequestHandler = { _, perm in
            requestedPermissions.append(perm)
            return true
        }

        loader.handleExternalPluginAction(pluginId: pluginId, action: "requestCapability", payload: "Microphone")
        try await Task.sleep(for: .milliseconds(30))
        #expect(requestedPermissions.isEmpty, "Undeclared Microphone capability must be rejected without prompting")

        loader.handleExternalPluginAction(pluginId: pluginId, action: "requestCapability", payload: "Calendar")
        try await Task.sleep(for: .milliseconds(40))
        #expect(requestedPermissions == [.calendar])
    }

    // MARK: - 4. PurahPluginHostProtocol Length-Prefixed Framing

    @Test("PurahPluginHostProtocol encodes, decodes, streams, and bounds length-prefixed JSON frames")
    func testHostProtocolFramingRoundTrip() throws {
        let requests: [PluginHostRequestEnvelope] = [
            .init(id: 1, command: .ping),
            .init(id: 2, command: .loadDylib(path: "/tmp/libDemo.dylib")),
            .init(id: 3, command: .getManifest),
            .init(id: 4, command: .renderDeclarativeTree(surface: "drawer", subItemId: "sub-1", contextJSON: "{\"pluginId\":\"demo\"}")),
            .init(id: 5, command: .handleAction(actionId: "add", payloadJSON: "{\"n\":1}", contextJSON: "{}")),
            .init(id: 6, command: .tick(contextJSON: "{}")),
            .init(id: 7, command: .getAIContext(contextJSON: "{}")),
            .init(id: 8, command: .executeAIAction(actionId: "run", parameters: ["k": "v"], contextJSON: "{}")),
            .init(id: 9, command: .shutdown)
        ]

        var concatenated = Data()
        for req in requests {
            let framed = try PluginHostWireCodec.encodeFrame(req)
            let (decoded, consumed) = try PluginHostWireCodec.decodeFrame(PluginHostRequestEnvelope.self, from: framed)
            #expect(decoded == req)
            #expect(consumed == framed.count)
            concatenated.append(framed)
        }

        // Verify streaming chunk-by-chunk accumulation across arbitrary split points
        var accumulator = PluginHostFrameAccumulator()
        var recovered: [PluginHostRequestEnvelope] = []
        var offset = 0
        while offset < concatenated.count {
            let end = min(offset + 7, concatenated.count)
            accumulator.append(concatenated.subdata(in: offset..<end))
            offset = end
            while let payload = try accumulator.popNextPayload() {
                recovered.append(try PluginHostWireCodec.decodeMessage(PluginHostRequestEnvelope.self, from: payload))
            }
        }
        #expect(recovered == requests)
        #expect(accumulator.bufferedByteCount == 0)

        // Response envelope round-trip with hostActions
        let response = PluginHostResponseEnvelope(
            id: 42,
            result: .ok(payloadJSON: "{\"type\":\"text\",\"text\":\"hi\"}"),
            hostActions: [PluginHostBridgeAction(pluginId: "com.demo.pod", action: "showToast", payload: "Saved")]
        )
        let responseFrame = try PluginHostWireCodec.encodeFrame(response)
        let (decodedResponse, _) = try PluginHostWireCodec.decodeFrame(PluginHostResponseEnvelope.self, from: responseFrame)
        #expect(decodedResponse == response)

        // Truncated & oversized frame errors
        #expect(throws: PluginHostWireError.truncatedFrame) {
            _ = try PluginHostWireCodec.decodeFrame(PluginHostRequestEnvelope.self, from: Data([0x00, 0x00, 0x00, 0x20, 0x7B]))
        }
        var oversizedHeader = Data([0x7F, 0x00, 0x00, 0x00])
        oversizedHeader.append(Data(repeating: 0x20, count: 8))
        #expect(throws: PluginHostWireError.self) {
            _ = try PluginHostWireCodec.decodeFrame(PluginHostRequestEnvelope.self, from: oversizedHeader)
        }
    }

    // MARK: - 5. Out-of-Process Child Crash Isolation, Timeout & Recovery

    @Test("OutOfProcessPluginHostClient isolates child process crash, transitions to faulted/restartable, and enforces bounded restarts")
    func testChildProcessCrashIsolationAndFaultRecovery() async throws {
        let console = PluginDiagnosticConsole(maxEventsPerPlugin: 50)
        let pluginId = "com.test.crasher"

        // Spawn a real child process that immediately crashes/exits with non-zero code (exit 42)
        let client = OutOfProcessPluginHostClient(
            pluginId: pluginId,
            hostExecutableURL: URL(fileURLWithPath: "/bin/sh"),
            hostArguments: ["-c", "exit 42"],
            requestTimeout: 1.0,
            maxAutomaticRestarts: 2,
            autoRestartOnCrash: false,
            diagnosticConsole: console
        )
        defer { client.shutdown() }

        try client.start()

        // Wait for terminationHandler to observe exit on MainActor
        for _ in 0..<40 {
            if case .faulted = client.state { break }
            try await Task.sleep(for: .milliseconds(25))
        }

        guard case .faulted(let reason, let crashCount, let canRestart) = client.state else {
            Issue.record("Expected client state .faulted after child exit, got \(client.state)")
            return
        }
        #expect(reason.contains("42"))
        #expect(crashCount == 1)
        #expect(canRestart == true)
        #expect(console.events(for: pluginId, minimumLevel: .error).isEmpty == false)

        // Bounded automatic restarts: with autoRestartOnCrash=true & maxAutomaticRestarts=2,
        // the client must stop cleanly after exhausting its restart budget rather than looping forever.
        let boundedClient = OutOfProcessPluginHostClient(
            pluginId: "com.test.bounded",
            hostExecutableURL: URL(fileURLWithPath: "/bin/sh"),
            hostArguments: ["-c", "exit 13"],
            requestTimeout: 1.0,
            maxAutomaticRestarts: 2,
            autoRestartOnCrash: true,
            restartBackoffSeconds: 0.01,
            diagnosticConsole: console
        )
        defer { boundedClient.shutdown() }

        try boundedClient.start()
        for _ in 0..<80 {
            if case .faulted(_, _, let canRestartNow) = boundedClient.state, !canRestartNow {
                break
            }
            try await Task.sleep(for: .milliseconds(25))
        }

        #expect(boundedClient.automaticRestartCount == 2)
        #expect(boundedClient.crashCount == 3)
        guard case .faulted(_, _, let exhaustedCanRestart) = boundedClient.state else {
            Issue.record("Expected exhausted .faulted state, got \(boundedClient.state)")
            return
        }
        #expect(exhaustedCanRestart == false)

        await #expect(throws: OutOfProcessHostError.restartBudgetExhausted(maxRestarts: 2)) {
            try await boundedClient.restart()
        }

        // Finite per-call timeout against a wedged child process
        let hungClient = OutOfProcessPluginHostClient(
            pluginId: "com.test.hung",
            hostExecutableURL: URL(fileURLWithPath: "/bin/sleep"),
            hostArguments: ["30"],
            requestTimeout: 0.15,
            maxAutomaticRestarts: 1,
            autoRestartOnCrash: false,
            diagnosticConsole: console
        )
        defer { hungClient.shutdown() }

        try hungClient.start()
        await #expect(throws: OutOfProcessHostError.timedOut(seconds: 0.15)) {
            _ = try await hungClient.send(.ping, timeout: 0.15)
        }
        if case .faulted(let timeoutReason, _, _) = hungClient.state {
            #expect(timeoutReason.localizedCaseInsensitiveContains("timed out"))
        } else {
            Issue.record("Expected .faulted after timeout, got \(hungClient.state)")
        }
    }

    @Test("PurahPluginHost executable responds to ping and shutdown over real length-prefixed Pipe IPC")
    func testRealPurahPluginHostPingAndShutdown() async throws {
        // Locate PurahPluginHost binary built alongside PurahCoreTests (or build it on demand if needed)
        let candidateDirs = [
            Self.repoRoot.appendingPathComponent(".build/debug"),
            Self.repoRoot.appendingPathComponent(".build/arm64-apple-macosx/debug"),
            Self.repoRoot.appendingPathComponent(".build/x86_64-apple-macosx/debug")
        ]
        let binaryURL = candidateDirs
            .map { $0.appendingPathComponent("PurahPluginHost") }
            .first { FileManager.default.isExecutableFile(atPath: $0.path) }

        let hostBinary: URL
        if let existing = binaryURL {
            hostBinary = existing
        } else {
            let inv = PluginJITCompiler.swiftInvocation(arguments: ["build", "--disable-sandbox", "--product", "PurahPluginHost"])
            let (status, output) = try await Self.runCommand(
                executableURL: inv.executableURL,
                arguments: inv.arguments,
                workingDirectory: Self.repoRoot
            )
            #expect(status == 0, "Failed to build PurahPluginHost:\n\(output)")
            hostBinary = try #require(
                candidateDirs
                    .map { $0.appendingPathComponent("PurahPluginHost") }
                    .first { FileManager.default.isExecutableFile(atPath: $0.path) }
            )
        }

        let console = PluginDiagnosticConsole(maxEventsPerPlugin: 20)
        let client = OutOfProcessPluginHostClient(
            pluginId: "com.test.realhost",
            hostExecutableURL: hostBinary,
            requestTimeout: 2.0,
            autoRestartOnCrash: false,
            diagnosticConsole: console
        )
        defer { client.shutdown() }

        try client.start()
        let pingResult = try await client.send(.ping)
        guard case .ok(let payloadJSON) = pingResult else {
            Issue.record("Expected .ok pong from PurahPluginHost, got \(pingResult)")
            return
        }
        #expect(payloadJSON?.contains("\"pong\"") == true)

        let manifestResult = try await client.send(.getManifest)
        if case .error(let code, _) = manifestResult {
            #expect(code == "not_loaded")
        } else {
            Issue.record("Expected not_loaded error before loadDylib, got \(manifestResult)")
        }

        client.shutdown()
        #expect(client.state == .terminated)
    }

    @Test("PurahPluginHostProtocol round-trips Phase A state snapshot and extended commands, and PurahPluginHost rejects unsigned dylibs with clean temp dir teardown")
    func testPhaseAProtocolAndHostHardening() async throws {
        // 1. PluginHostStateSnapshot & all 8 extended PluginHostCommand cases round-trip cleanly
        let snapshot = PluginHostStateSnapshot(
            railBarStateJSON: #"{"style":"solid","hasContent":true}"#,
            headerAccessoryJSON: #"{"text":"Live"}"#,
            headerTrailingItemsJSON: "[]",
            steppedItemsJSON: "[]",
            decomposedPolicyJSON: #"{"maxRailItems":3}"#,
            settingsSchemaJSON: "[]",
            dynamicBarColorHex: "#00D1FF",
            dynamicAccentColorHex: "#38BDF8",
            activityState: 1,
            contextMenuItemsJSON: "[]",
            aiActionsJSON: "[]",
            handoffTargetsJSON: "[]"
        )
        let snapshotData = try JSONEncoder().encode(snapshot)
        let decodedSnapshot = try JSONDecoder().decode(PluginHostStateSnapshot.self, from: snapshotData)
        #expect(decodedSnapshot == snapshot)

        let extendedCommands: [PluginHostRequestEnvelope] = [
            .init(id: 10, command: .getStateSnapshot(contextJSON: "{}")),
            .init(id: 11, command: .setSetting(key: "unit", value: "metric")),
            .init(id: 12, command: .headerAction(actionId: "refresh", contextJSON: "{}")),
            .init(id: 13, command: .contextMenuAction(actionId: "copy", contextJSON: "{}")),
            .init(id: 14, command: .railBarTap(subItemId: "sub-1", contextJSON: "{}")),
            .init(id: 15, command: .acknowledgeAlerts),
            .init(id: 16, command: .deliverAIResponse(requestId: "req-1", answer: "42", error: nil)),
            .init(id: 17, command: .receiveHandoff(payloadJSON: #"{"targetId":"t1","kind":"text","text":"hi"}"#, contextJSON: "{}"))
        ]
        for req in extendedCommands {
            let framed = try PluginHostWireCodec.encodeFrame(req)
            let (decoded, _) = try PluginHostWireCodec.decodeFrame(PluginHostRequestEnvelope.self, from: framed)
            #expect(decoded == req)
        }

        // 2. Real PurahPluginHost rejects unsigned dylibs with `unsigned_plugin` and leaves no staging dir behind
        let candidateDirs = [
            Self.repoRoot.appendingPathComponent(".build/debug"),
            Self.repoRoot.appendingPathComponent(".build/arm64-apple-macosx/debug"),
            Self.repoRoot.appendingPathComponent(".build/x86_64-apple-macosx/debug")
        ]
        let hostBinary: URL
        if let existing = candidateDirs.map({ $0.appendingPathComponent("PurahPluginHost") }).first(where: { FileManager.default.isExecutableFile(atPath: $0.path) }) {
            hostBinary = existing
        } else {
            let inv = PluginJITCompiler.swiftInvocation(arguments: ["build", "--disable-sandbox", "--product", "PurahPluginHost"])
            let (status, output) = try await Self.runCommand(
                executableURL: inv.executableURL,
                arguments: inv.arguments,
                workingDirectory: Self.repoRoot
            )
            #expect(status == 0, "Failed to build PurahPluginHost:\n\(output)")
            hostBinary = try #require(
                candidateDirs
                    .map { $0.appendingPathComponent("PurahPluginHost") }
                    .first { FileManager.default.isExecutableFile(atPath: $0.path) }
            )
        }

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("purah-phasea-unsigned-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let fakeDylib = tempDir.appendingPathComponent("libUnsigned.dylib")
        try Data("not-a-valid-signed-macho".utf8).write(to: fakeDylib)

        let console = PluginDiagnosticConsole(maxEventsPerPlugin: 20)
        let client = OutOfProcessPluginHostClient(
            pluginId: "com.test.phasea.hardening",
            hostExecutableURL: hostBinary,
            requestTimeout: 2.0,
            autoRestartOnCrash: false,
            diagnosticConsole: console
        )
        defer { client.shutdown() }

        try client.start()
        let pingResult = try await client.send(.ping)
        var childPID: Int32?
        if case .ok(let pongJSON) = pingResult,
           let data = pongJSON?.data(using: .utf8),
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let pid = obj["pid"] as? Int {
            childPID = Int32(pid)
        }

        let loadResult = try await client.send(.loadDylib(path: fakeDylib.path))
        if case .error(let code, _) = loadResult {
            #expect(code == "unsigned_plugin")
        } else {
            Issue.record("Expected unsigned_plugin error, got \(loadResult)")
        }

        let snapshotBeforeLoad = try await client.send(.getStateSnapshot(contextJSON: "{}"))
        if case .error(let code, _) = snapshotBeforeLoad {
            #expect(code == "not_loaded")
        } else {
            Issue.record("Expected not_loaded for getStateSnapshot, got \(snapshotBeforeLoad)")
        }

        client.shutdown()
        #expect(client.state == .terminated)

        if let childPID {
            let leakedStagingDir = FileManager.default.temporaryDirectory
                .appendingPathComponent("purah-plugin-host-\(childPID)", isDirectory: true)
            #expect(!FileManager.default.fileExists(atPath: leakedStagingDir.path), "PurahPluginHost leaked temp staging dir \(leakedStagingDir.path)")
        }
    }

    private static func resolveOrBuildPurahPluginHostBinary() async throws -> URL {
        let candidateDirs = [
            repoRoot.appendingPathComponent(".build/debug"),
            repoRoot.appendingPathComponent(".build/arm64-apple-macosx/debug"),
            repoRoot.appendingPathComponent(".build/x86_64-apple-macosx/debug")
        ]
        if let existing = candidateDirs
            .map({ $0.appendingPathComponent("PurahPluginHost") })
            .first(where: { FileManager.default.isExecutableFile(atPath: $0.path) }) {
            return existing
        }

        let inv = PluginJITCompiler.swiftInvocation(arguments: ["build", "--disable-sandbox", "--product", "PurahPluginHost"])
        let (status, output) = try await runCommand(
            executableURL: inv.executableURL,
            arguments: inv.arguments,
            workingDirectory: repoRoot
        )
        #expect(status == 0, "Failed to build PurahPluginHost:\n\(output)")
        return try #require(
            candidateDirs
                .map { $0.appendingPathComponent("PurahPluginHost") }
                .first { FileManager.default.isExecutableFile(atPath: $0.path) }
        )
    }

    private static func makeDeclarativeTestDylibSource(
        pluginId: String,
        versionTag: String
    ) throws -> String {
        let manifest = PurahPluginManifest(
            id: pluginId,
            displayName: "OOP Test Pod \(versionTag)",
            systemIcon: "bolt.shield.fill",
            author: "Purah Tests",
            version: versionTag == "v1" ? "1.0.0" : "2.0.0",
            description: "Compiled Track 2 declarative dylib for out-of-process integration testing (\(versionTag))",
            defaultEdge: .right,
            preferredZone: .glance,
            defaultColorHex: "#00D1FF",
            pollingInterval: 5.0,
            supportsAlerts: true
        )
        let manifestData = try JSONEncoder().encode(manifest)
        let manifestJSON = try #require(String(data: manifestData, encoding: .utf8))

        return #"""
        import Foundation
        import Darwin

        public typealias PurahTestHostActionCallback = @convention(c) (
            UnsafePointer<CChar>,
            UnsafePointer<CChar>,
            UnsafePointer<CChar>?
        ) -> Void

        private final class DeclarativePluginState: @unchecked Sendable {
            static let shared = DeclarativePluginState()
            private let lock = NSLock()
            private var cStringCache: [String: UnsafeMutablePointer<CChar>] = [:]

            let pluginId = "__PLUGIN_ID__"
            let versionTag = "__VERSION_TAG__"
            let manifestJSON = ###"__MANIFEST_JSON__"###

            var counter: Int = 0
            var unit: String = "metric"
            var ticks: Int = 0
            var bridge: PurahTestHostActionCallback?

            func cachedCString(_ text: String, key: String) -> UnsafePointer<CChar> {
                lock.lock()
                defer { lock.unlock() }
                if let old = cStringCache[key] {
                    free(old)
                }
                let copy = strdup(text)!
                cStringCache[key] = copy
                return UnsafePointer(copy)
            }

            func setBridge(_ callback: PurahTestHostActionCallback) {
                lock.lock()
                bridge = callback
                lock.unlock()
            }

            func emitHostAction(action: String, payload: String?) {
                lock.lock()
                let cb = bridge
                let id = pluginId
                lock.unlock()
                guard let cb else { return }
                id.withCString { idPtr in
                    action.withCString { actPtr in
                        if let payload {
                            payload.withCString { payPtr in
                                cb(idPtr, actPtr, payPtr)
                            }
                        } else {
                            cb(idPtr, actPtr, nil)
                        }
                    }
                }
            }

            func increment() -> Int {
                lock.lock()
                counter += 1
                let value = counter
                lock.unlock()
                return value
            }

            func recordTick() -> Int {
                lock.lock()
                ticks += 1
                let value = ticks
                lock.unlock()
                return value
            }

            func updateSetting(key: String, value: String) -> String {
                lock.lock()
                if key == "unit" {
                    unit = value
                }
                let currentUnit = unit
                lock.unlock()
                return currentUnit
            }

            func snapshotValues() -> (counter: Int, unit: String, ticks: Int) {
                lock.lock()
                defer { lock.unlock() }
                return (counter, unit, ticks)
            }
        }

        @_cdecl("purahPluginABIVersion")
        public func purahPluginABIVersion() -> UnsafePointer<CChar> {
            DeclarativePluginState.shared.cachedCString("1", key: "abiVersion")
        }

        @_cdecl("purahPluginManifestJSON")
        public func purahPluginManifestJSON() -> UnsafePointer<CChar> {
            let state = DeclarativePluginState.shared
            return state.cachedCString(state.manifestJSON, key: "manifest")
        }

        @_cdecl("purahSetHostActionBridge")
        public func purahSetHostActionBridge(_ callback: PurahTestHostActionCallback) {
            DeclarativePluginState.shared.setBridge(callback)
        }

        @_cdecl("purahRenderDeclarativeTreeJSON")
        public func purahRenderDeclarativeTreeJSON(
            _ contextJSON: UnsafePointer<CChar>,
            _ surface: UnsafePointer<CChar>,
            _ subItemId: UnsafePointer<CChar>?
        ) -> UnsafePointer<CChar> {
            let state = DeclarativePluginState.shared
            let vals = state.snapshotValues()
            let surfaceName = String(cString: surface)
            let summary = "\(state.versionTag)|surface=\(surfaceName)|count=\(vals.counter)|unit=\(vals.unit)|ticks=\(vals.ticks)"
            let tree: [String: Any] = [
                "type": "vstack",
                "spacing": 6,
                "children": [
                    [
                        "type": "text",
                        "text": summary,
                        "style": "body"
                    ],
                    [
                        "type": "button",
                        "id": "increment",
                        "title": "Increment",
                        "style": "accent"
                    ]
                ]
            ]
            let data = (try? JSONSerialization.data(withJSONObject: tree)) ?? Data("{}".utf8)
            let json = String(data: data, encoding: .utf8) ?? "{}"
            return state.cachedCString(json, key: "renderTree")
        }

        @_cdecl("purahOnDeclarativeAction")
        public func purahOnDeclarativeAction(
            _ contextJSON: UnsafePointer<CChar>,
            _ actionId: UnsafePointer<CChar>,
            _ payloadJSON: UnsafePointer<CChar>
        ) {
            let state = DeclarativePluginState.shared
            let action = String(cString: actionId)
            switch action {
            case "increment":
                let updated = state.increment()
                state.emitHostAction(action: "showToast", payload: "Count=\(updated)")
            case "raiseAlert":
                let vals = state.snapshotValues()
                let alertPayload = "{\"id\":\"oop-alert\",\"title\":\"OOP\",\"message\":\"Threshold \(vals.counter)\"}"
                state.emitHostAction(action: "setAlert", payload: alertPayload)
            default:
                break
            }
        }

        @_cdecl("purahRailBarStateJSON")
        public func purahRailBarStateJSON(_ contextJSON: UnsafePointer<CChar>) -> UnsafePointer<CChar> {
            let state = DeclarativePluginState.shared
            let vals = state.snapshotValues()
            let ratio = min(1.0, max(0.1, Double(vals.counter + 1) / 10.0))
            let obj: [String: Any] = [
                "style": "gauge",
                "ratio": ratio,
                "hasContent": true,
                "accessibilityValueLabel": "Count \(vals.counter)"
            ]
            let data = (try? JSONSerialization.data(withJSONObject: obj)) ?? Data("{}".utf8)
            let json = String(data: data, encoding: .utf8) ?? "{}"
            return state.cachedCString(json, key: "railBarState")
        }

        @_cdecl("purahHeaderAccessoryJSON")
        public func purahHeaderAccessoryJSON(_ contextJSON: UnsafePointer<CChar>) -> UnsafePointer<CChar> {
            let state = DeclarativePluginState.shared
            let vals = state.snapshotValues()
            let obj: [String: Any] = [
                "text": "\(state.versionTag) #\(vals.counter) [\(vals.unit)]"
            ]
            let data = (try? JSONSerialization.data(withJSONObject: obj)) ?? Data("{}".utf8)
            let json = String(data: data, encoding: .utf8) ?? "{}"
            return state.cachedCString(json, key: "headerAccessory")
        }

        @_cdecl("purahSettingsSchemaJSON")
        public func purahSettingsSchemaJSON(_ contextJSON: UnsafePointer<CChar>) -> UnsafePointer<CChar> {
            let state = DeclarativePluginState.shared
            let vals = state.snapshotValues()
            let sections: [[String: Any]] = [
                [
                    "id": "general",
                    "title": "OOP Settings",
                    "icon": "gearshape.fill",
                    "items": [
                        [
                            "id": "unit",
                            "title": "Measurement Unit",
                            "type": "pills",
                            "stringValue": vals.unit,
                            "options": [
                                ["id": "metric", "title": "Metric"],
                                ["id": "imperial", "title": "Imperial"]
                            ]
                        ]
                    ]
                ]
            ]
            let data = (try? JSONSerialization.data(withJSONObject: sections)) ?? Data("[]".utf8)
            let json = String(data: data, encoding: .utf8) ?? "[]"
            return state.cachedCString(json, key: "settingsSchema")
        }

        @_cdecl("purahOnSettingChanged")
        public func purahOnSettingChanged(
            _ contextJSON: UnsafePointer<CChar>,
            _ key: UnsafePointer<CChar>,
            _ value: UnsafePointer<CChar>
        ) {
            let state = DeclarativePluginState.shared
            let k = String(cString: key)
            let v = String(cString: value)
            let updatedUnit = state.updateSetting(key: k, value: v)
            state.emitHostAction(action: "showToast", payload: "Unit=\(updatedUnit)")
        }

        @_cdecl("purahOnPollingTick")
        public func purahOnPollingTick(_ contextJSON: UnsafePointer<CChar>) {
            _ = DeclarativePluginState.shared.recordTick()
        }
        """#
        .replacingOccurrences(of: "__PLUGIN_ID__", with: pluginId)
        .replacingOccurrences(of: "__VERSION_TAG__", with: versionTag)
        .replacingOccurrences(of: "__MANIFEST_JSON__", with: manifestJSON)
    }

    private static func compileAndAdHocSignDeclarativeDylib(
        source: String,
        outputDylibURL: URL,
        workingDirectory: URL
    ) async throws {
        let sourceURL = workingDirectory.appendingPathComponent("DeclarativePlugin-\(UUID().uuidString).swift")
        try source.write(to: sourceURL, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: sourceURL) }

        let (compileStatus, compileOutput) = try await runCommand(
            executableURL: URL(fileURLWithPath: "/usr/bin/swiftc"),
            arguments: [
                "-swift-version", "6",
                "-emit-library",
                sourceURL.path,
                "-o", outputDylibURL.path
            ],
            workingDirectory: workingDirectory
        )
        #expect(compileStatus == 0, "swiftc failed to build declarative test dylib:\n\(compileOutput)")

        let (signStatus, signOutput) = try await runCommand(
            executableURL: URL(fileURLWithPath: "/usr/bin/codesign"),
            arguments: ["-f", "-s", "-", outputDylibURL.path],
            workingDirectory: workingDirectory
        )
        #expect(signStatus == 0, "codesign failed for declarative test dylib:\n\(signOutput)")
    }

    private static func extractRenderedText(from node: PurahDeclarativeNode?) -> [String] {
        guard let node else { return [] }
        switch node {
        case .text(let text, _, _, _, _):
            return [text]
        case .vstack(_, _, let children),
             .hstack(_, _, let children),
             .card(_, _, let children):
            return children.flatMap { extractRenderedText(from: $0) }
        default:
            return []
        }
    }

    @Test("End-to-end compiled declarative .dylib runs out-of-process with host bridge actions, SIGKILL recovery, hot-reload without restartRequired, and clean staging teardown")
    func testCompiledDeclarativeDylibOutOfProcessEndToEnd() async throws {
        let hostBinary = try await Self.resolveOrBuildPurahPluginHostBinary()

        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("purah-phasec-oop-e2e-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)

        let pluginId = "com.test.oop.e2e.\(UUID().uuidString.prefix(8).lowercased())"
        let stagingDir = tempRoot.appendingPathComponent("loader-staging", isDirectory: true)
        let dylibURL = tempRoot.appendingPathComponent("libDeclarativeOOPTest.dylib")

        let defaults = TestDefaults.make(TestDefaults.uniqueName("phasec_oop_loader"))
        let console = PluginDiagnosticConsole(maxEventsPerPlugin: 100)
        let loader = PluginDynamicLoader(
            userDefaults: defaults,
            stagingDirectory: stagingDir,
            diagnosticConsole: console
        )
        loader.hostExecutableURLOverride = hostBinary

        let store = makeIsolatedStore("phasec_oop_e2e")
        store.isAlertMasterEnabled = true
        store.alertChannels = Set(AlertChannel.allCases)
        var capturedToasts: [String] = []
        var capturedAlertToasts: [String] = []
        store.onToast = { message, _ in capturedToasts.append(message) }
        store.onAlertToast = { message, _ in capturedAlertToasts.append(message) }

        var killedPIDsToCleanup: [Int32] = []
        defer {
            loader.unloadPlugin(id: pluginId)
            for pid in killedPIDsToCleanup {
                let dir = FileManager.default.temporaryDirectory
                    .appendingPathComponent("purah-plugin-host-\(pid)", isDirectory: true)
                try? FileManager.default.removeItem(at: dir)
            }
            try? FileManager.default.removeItem(at: tempRoot)
        }

        // 1. Compile and ad-hoc sign a real Swift declarative `.dylib` (v1)
        let v1Source = try Self.makeDeclarativeTestDylibSource(pluginId: pluginId, versionTag: "v1")
        try await Self.compileAndAdHocSignDeclarativeDylib(
            source: v1Source,
            outputDylibURL: dylibURL,
            workingDirectory: tempRoot
        )

        // 2. Mach-O static symbol inspector identifies declarative ABI without dlopen
        #expect(MachODeclarativeABIInspector.exportsDeclarativeSymbols(at: dylibURL) == true)

        // 3. Load through isolated PluginDynamicLoader — must return OutOfProcessPodPluginProxy
        let loaded = try loader.loadPlugin(from: dylibURL)
        #expect(!(loaded is DynamicABIPodPlugin), "Declarative dylib must not load in-process via DynamicABIPodPlugin")
        let proxy = try #require(loaded as? OutOfProcessPodPluginProxy)
        #expect(proxy.manifest.id == pluginId)
        #expect(proxy.manifest.displayName == "OOP Test Pod v1")
        #expect(loader.outOfProcessClient(for: pluginId) === proxy.client)
        #expect(loader.isLoadedPlugin(pluginId) == true)
        #expect(loader.isDynamicallyLoaded(id: pluginId) == true)

        // Verify the host process itself NEVER called dlopen on the staged `.dylib`
        let v1StagedPath = try #require(loader.stagedPath(for: pluginId))
        #expect(dlopen(v1StagedPath, RTLD_NOLOAD) == nil, "Host process must not map out-of-process declarative dylib via dlopen")

        guard case .running(let oldPid) = proxy.client.state else {
            Issue.record("Expected initial out-of-process client state .running, got \(proxy.client.state)")
            return
        }
        let oldStagingDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("purah-plugin-host-\(oldPid)", isDirectory: true)
        #expect(FileManager.default.fileExists(atPath: oldStagingDir.path))

        // 4. Bind isolated store and verify initial state snapshot hydrated descriptors
        let pod = proxy.manifest.makeDefaultSlotPod(isEnabled: true)
        store.pods.append(pod)
        loader.registerStore(store, for: pluginId)
        let context = PurahPluginContext(
            pod: pod,
            edge: .right,
            railWidth: 8,
            slotHeight: 140,
            drawerWidth: 280,
            isExpanded: true,
            isPinned: false,
            accentColor: .cyan,
            palette: ThemeManager.shared.palette,
            store: store,
            requestExpand: {},
            requestDismiss: {},
            togglePin: {}
        )

        if case .gauge(let segments, _, _, let accessibilityLabel) = proxy.railBarDescriptor(context: context) {
            #expect(segments.count == 1)
            #expect(abs((segments.first?.ratio ?? 0) - 0.1) < 0.001)
            #expect(accessibilityLabel == "Count 0")
        } else {
            Issue.record("Expected initial railBarDescriptor to be hydrated .gauge from snapshot")
        }
        #expect(proxy.headerAccessory(context: context)?.text == "v1 #0 [metric]")
        let initialSettings = proxy.settingsSections(store: store)
        #expect(initialSettings.count == 1)
        #expect(initialSettings.first?.id == "general")
        #expect(initialSettings.first?.items.first?.id == "unit")
        #expect(initialSettings.first?.items.first?.stringValue == "metric")

        // 5. Render declarative drawer tree from child process
        await proxy.refreshDrawerTree(context: context)
        let initialTexts = Self.extractRenderedText(from: proxy.cachedDrawerNode)
        #expect(initialTexts.contains("v1|surface=drawer|count=0|unit=metric|ticks=0"))

        // 6. Dispatch declarative action -> mutates child state, emits hostActions -> updates isolated store
        await proxy.performAction("increment", context: context)
        for _ in 0..<40 {
            if capturedToasts.contains("Count=1") { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(capturedToasts.contains("Count=1"), "Expected showToast hostAction from child process")
        #expect(proxy.headerAccessory(context: context)?.text == "v1 #1 [metric]")
        #expect(Self.extractRenderedText(from: proxy.cachedDrawerNode).contains("v1|surface=drawer|count=1|unit=metric|ticks=0"))

        // Emit setAlert bridge action and verify isolated store receives pod alert state + alert toast
        await proxy.performAction("raiseAlert", context: context)
        for _ in 0..<40 {
            if store.isPodAlerting(podId: pluginId) && capturedAlertToasts.contains("OOP: Threshold 1") { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(store.isPodAlerting(podId: pluginId) == true)
        #expect(capturedAlertToasts.contains("OOP: Threshold 1"))

        // Dispatch onSettingChanged -> mutates setting in child, hydrates snapshot, emits showToast
        proxy.onSettingChanged(key: "unit", value: "imperial", store: store)
        for _ in 0..<60 {
            if proxy.settingsSections(store: store).first?.items.first?.stringValue == "imperial"
                && capturedToasts.contains("Unit=imperial") {
                break
            }
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(proxy.settingsSections(store: store).first?.items.first?.stringValue == "imperial")
        #expect(proxy.headerAccessory(context: context)?.text == "v1 #1 [imperial]")
        #expect(capturedToasts.contains("Unit=imperial"))

        // Dispatch polling tick -> increments tick counter in child and refreshes declarative tree
        await proxy.onPollingTick(store: store)
        #expect(Self.extractRenderedText(from: proxy.cachedDrawerNode).contains("v1|surface=drawer|count=1|unit=imperial|ticks=1"))

        // 7. Crash isolation: SIGKILL child PurahPluginHost -> automatic restart + .loadDylib reload
        killedPIDsToCleanup.append(oldPid)
        #expect(kill(oldPid, SIGKILL) == 0)

        var recoveredPid: Int32?
        for _ in 0..<120 {
            if proxy.client.crashCount >= 1,
               case .running(let currentPid) = proxy.client.state,
               currentPid != oldPid {
                recoveredPid = currentPid
                break
            }
            try await Task.sleep(for: .milliseconds(25))
        }
        let newPid = try #require(recoveredPid, "Expected child host to auto-restart after SIGKILL, state=\(proxy.client.state)")
        #expect(proxy.client.crashCount >= 1)
        #expect(newPid != oldPid)

        // Subsequent RPC succeeds on the restarted child process with reloaded dylib
        let pingAfterCrash = try await proxy.client.send(.ping)
        guard case .ok(let pongJSON) = pingAfterCrash else {
            Issue.record("Expected .ok pong after crash recovery, got \(pingAfterCrash)")
            return
        }
        #expect(pongJSON?.contains("\(newPid)") == true)

        await proxy.performAction("increment", context: context)
        #expect(proxy.headerAccessory(context: context)?.text == "v1 #1 [metric]")
        #expect(Self.extractRenderedText(from: proxy.cachedDrawerNode).contains("v1|surface=drawer|count=1|unit=metric|ticks=0"))

        let recoveredStagingDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("purah-plugin-host-\(newPid)", isDirectory: true)
        #expect(FileManager.default.fileExists(atPath: recoveredStagingDir.path))

        // 8. Hot-reload a rebuilt `.dylib` (v2) at the exact same path for the same plugin ID — NO restartRequired!
        let v2Source = try Self.makeDeclarativeTestDylibSource(pluginId: pluginId, versionTag: "v2")
        try await Self.compileAndAdHocSignDeclarativeDylib(
            source: v2Source,
            outputDylibURL: dylibURL,
            workingDirectory: tempRoot
        )
        #expect(MachODeclarativeABIInspector.exportsDeclarativeSymbols(at: dylibURL) == true)

        let reloaded = try loader.loadPlugin(from: dylibURL)
        let reloadedProxy = try #require(reloaded as? OutOfProcessPodPluginProxy)
        #expect(reloadedProxy.manifest.id == pluginId)
        #expect(reloadedProxy.manifest.displayName == "OOP Test Pod v2")
        #expect(reloadedProxy.headerAccessory(context: context)?.text == "v2 #0 [metric]")
        #expect(!FileManager.default.fileExists(atPath: recoveredStagingDir.path), "Previous child staging dir must be cleaned up on hot-reload")

        guard case .running(let reloadedPid) = reloadedProxy.client.state else {
            Issue.record("Expected reloaded client state .running, got \(reloadedProxy.client.state)")
            return
        }
        #expect(reloadedPid != newPid)

        let v2StagedPath = try #require(loader.stagedPath(for: pluginId))
        #expect(v2StagedPath != v1StagedPath)
        #expect(dlopen(v2StagedPath, RTLD_NOLOAD) == nil, "Host process must not map rebuilt declarative dylib via dlopen")

        await reloadedProxy.refreshDrawerTree(context: context)
        #expect(Self.extractRenderedText(from: reloadedProxy.cachedDrawerNode).contains("v2|surface=drawer|count=0|unit=metric|ticks=0"))

        let reloadedStagingDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("purah-plugin-host-\(reloadedPid)", isDirectory: true)
        #expect(FileManager.default.fileExists(atPath: reloadedStagingDir.path))

        // 9. Unloading shuts down PurahPluginHost and cleans up its `<TMPDIR>/purah-plugin-host-<pid>` staging dir
        loader.unloadPlugin(id: pluginId)
        #expect(reloadedProxy.client.state == .terminated)
        #expect(loader.outOfProcessClient(for: pluginId) == nil)
        #expect(loader.isLoadedPlugin(pluginId) == false)
        #expect(!FileManager.default.fileExists(atPath: reloadedStagingDir.path), "PurahPluginHost leaked staging dir \(reloadedStagingDir.path) after unloadPlugin")
    }

    // MARK: - 6. PluginDiagnosticConsole & DynamicABIPodPlugin Error Capture

    @Test("PluginDiagnosticConsole enforces per-plugin ring-buffer bounds, filtering, formatting, and DynamicABIPodPlugin decode logging")
    func testDiagnosticConsoleRingBufferFilteringAndABIDecodeCapture() {
        let console = PluginDiagnosticConsole(maxEventsPerPlugin: 3)

        for i in 1...5 {
            console.record(
                pluginId: "com.example.noisy",
                level: i == 5 ? .error : .info,
                source: "tick",
                message: "Event #\(i)"
            )
        }
        console.record(
            pluginId: "com.example.quiet",
            level: .warning,
            source: "railBarState",
            message: "Malformed ratio field"
        )

        // Ring buffer cap applies strictly per plugin without evicting quiet plugin
        let noisyEvents = console.events(for: "com.example.noisy")
        #expect(noisyEvents.count == 3)
        #expect(noisyEvents.map(\.message) == ["Event #5", "Event #4", "Event #3"])
        #expect(console.eventCount(for: "com.example.quiet") == 1)
        #expect(console.trackedPluginIds() == ["com.example.noisy", "com.example.quiet"])

        // Level & search filtering
        #expect(console.events(for: nil, minimumLevel: .error).count == 1)
        #expect(console.events(for: nil, minimumLevel: .warning).count == 2)
        #expect(console.events(for: nil, searchQuery: "ratio").count == 1)

        // Formatted text & per-plugin clear
        let formatted = console.formattedLogText(for: "com.example.quiet")
        #expect(formatted.contains("[WARN]"))
        #expect(formatted.contains("[com.example.quiet]"))
        #expect(formatted.contains("Malformed ratio field"))

        console.clear(pluginId: "com.example.noisy")
        #expect(console.eventCount(for: "com.example.noisy") == 0)
        #expect(console.eventCount(for: "com.example.quiet") == 1)

        // Verify DynamicABIPodPlugin logs invalid JSON decode failures into PluginDiagnosticConsole.shared
        let brokenId = "com.test.brokenjson.\(UUID().uuidString.prefix(8).lowercased())"
        PluginDiagnosticConsole.shared.clear(pluginId: brokenId)
        defer { PluginDiagnosticConsole.shared.clear(pluginId: brokenId) }

        let badJSON: @convention(c) (UnsafePointer<CChar>) -> UnsafePointer<CChar>? = { _ in
            struct StaticHolder {
                nonisolated(unsafe) static let ptr: UnsafePointer<CChar> = UnsafePointer(strdup("{not-valid-json")!)
            }
            return StaticHolder.ptr
        }

        let manifest = PurahPluginManifest(
            id: brokenId,
            displayName: "Broken JSON Pod",
            systemIcon: "exclamationmark.triangle",
            description: "Returns malformed JSON to verify developer console capture",
            defaultEdge: .right,
            preferredZone: .glance,
            defaultColorHex: "#FF453A"
        )
        let store = makeIsolatedStore("brokenjson")
        let pod = manifest.makeDefaultSlotPod(isEnabled: true)
        store.pods.append(pod)
        let plugin = DynamicABIPodPlugin(
            manifest: manifest,
            railBarStateFn: badJSON,
            steppedItemsFn: badJSON,
            settingsSchemaJSONFn: badJSON,
            headerAccessoryJSONFn: badJSON
        )
        let context = PurahPluginContext(
            pod: pod,
            edge: .right,
            railWidth: 8,
            slotHeight: 120,
            drawerWidth: 280,
            isExpanded: true,
            isPinned: false,
            accentColor: .red,
            palette: ThemeManager.shared.palette,
            store: store,
            requestExpand: {},
            requestDismiss: {},
            togglePin: {}
        )

        _ = plugin.railBarDescriptor(context: context)
        _ = plugin.steppedItems(context: context)
        _ = plugin.settingsSections(store: store)
        _ = plugin.headerAccessory(context: context)

        let capturedErrors = PluginDiagnosticConsole.shared.events(for: brokenId, minimumLevel: .error)
        let sources = Set(capturedErrors.map(\.source))
        #expect(sources.contains("railBarState"))
        #expect(sources.contains("steppedItems"))
        #expect(sources.contains("settingsSchema"))
        #expect(sources.contains("headerAccessory"))
    }
}
