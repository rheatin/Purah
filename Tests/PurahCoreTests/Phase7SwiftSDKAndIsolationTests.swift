// Tests/PurahCoreTests/Phase7SwiftSDKAndIsolationTests.swift
import Testing
import Foundation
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
