// Sources/PurahUI/Plugins/OutOfProcessPluginHostClient.swift
import SwiftUI
import AppKit
import Foundation
import Observation
import PurahCore
import PurahPluginHostProtocol

/// Observable lifecycle state of an out-of-process `PurahPluginHost` child.
public enum OutOfProcessPluginState: Equatable, Sendable {
    case idle
    case running(pid: Int32)
    case faulted(reason: String, crashCount: Int, canRestart: Bool)
    case terminated
}

/// Errors raised by `OutOfProcessPluginHostClient` during IPC or lifecycle management.
public enum OutOfProcessHostError: Error, LocalizedError, Equatable, Sendable {
    case hostBinaryNotFound(String)
    case processNotRunning
    case timedOut(seconds: TimeInterval)
    case hostCrashed(terminationStatus: Int32, reason: String)
    case remoteError(code: String, message: String)
    case restartBudgetExhausted(maxRestarts: Int)
    case protocolError(String)

    public var errorDescription: String? {
        switch self {
        case .hostBinaryNotFound(let path):
            return "PurahPluginHost helper binary not found at '\(path)'."
        case .processNotRunning:
            return "Isolated plugin host process is not running."
        case .timedOut(let seconds):
            return "Isolated plugin host call timed out after \(String(format: "%.1f", seconds))s."
        case .hostCrashed(let status, let reason):
            return "Isolated plugin host exited unexpectedly (status \(status): \(reason))."
        case .remoteError(let code, let message):
            return "Isolated plugin host error [\(code)]: \(message)"
        case .restartBudgetExhausted(let maxRestarts):
            return "Isolated plugin host exceeded automatic restart budget (\(maxRestarts))."
        case .protocolError(let detail):
            return "Isolated plugin host protocol error: \(detail)"
        }
    }
}

/// Manages a single isolated `PurahPluginHost` child process over private
/// length-prefixed JSON `Pipe` IPC.
///
/// Guarantees:
/// - **Crash isolation**: fatal errors or signals inside the plugin `.dylib`
///   kill only the child process; `Purah.app` catches exit via `terminationHandler`
///   and marks the plugin `.faulted` with bounded automatic restarts.
/// - **Privilege isolation**: the helper process never holds `com.rheatin.purah`'s
///   designated `SecCode` identity, so `PurahSMCHelper` automatically rejects it.
/// - **Finite per-call timeout**: a wedged plugin call is aborted after
///   `requestTimeout` seconds without blocking the main thread.
@MainActor
@Observable
public final class OutOfProcessPluginHostClient {
    public nonisolated let pluginId: String
    public nonisolated let dylibURL: URL?
    public nonisolated let hostExecutableURL: URL
    public nonisolated let hostArguments: [String]
    public nonisolated let requestTimeout: TimeInterval
    public nonisolated let maxAutomaticRestarts: Int
    public nonisolated let autoRestartOnCrash: Bool
    public nonisolated let restartBackoffSeconds: TimeInterval

    public private(set) var state: OutOfProcessPluginState = .idle
    public private(set) var crashCount: Int = 0
    public private(set) var automaticRestartCount: Int = 0
    public private(set) var lastError: String?
    public private(set) var stateRevision: UInt64 = 0

    @ObservationIgnored private let diagnosticConsole: PluginDiagnosticConsole
    @ObservationIgnored public var onHostAction: (@MainActor (PluginHostBridgeAction) -> Void)?
    @ObservationIgnored private let transport = TransportBox()
    @ObservationIgnored private var autoRestartTask: Task<Void, Never>?

    private final class TransportBox: @unchecked Sendable {
        let lock = NSLock()
        let writeQueue = DispatchQueue(label: "com.rheatin.purah.plugin-host-ipc.write", qos: .userInitiated)
        var generation: UInt64 = 0
        var process: Process?
        var stdinHandle: FileHandle?
        var stdoutHandle: FileHandle?
        var stderrHandle: FileHandle?
        var accumulator = PluginHostFrameAccumulator()
        var nextRequestId: UInt64 = 1
        var pending: [UInt64: CheckedContinuation<PluginHostResponseEnvelope, Error>] = [:]
        var isIntentionalShutdown = false

        func allocateRequestId() -> UInt64 {
            lock.lock()
            defer { lock.unlock() }
            let id = nextRequestId
            nextRequestId &+= 1
            return id
        }

        func registerPending(
            id: UInt64,
            continuation: CheckedContinuation<PluginHostResponseEnvelope, Error>
        ) {
            lock.lock()
            pending[id] = continuation
            lock.unlock()
        }

        func removePending(id: UInt64) -> CheckedContinuation<PluginHostResponseEnvelope, Error>? {
            lock.lock()
            defer { lock.unlock() }
            return pending.removeValue(forKey: id)
        }

        func failAllPending(with error: Error) {
            lock.lock()
            let continuations = Array(pending.values)
            pending.removeAll()
            lock.unlock()
            for continuation in continuations {
                continuation.resume(throwing: error)
            }
        }

        func currentStdinHandle() -> FileHandle? {
            lock.lock()
            defer { lock.unlock() }
            return stdinHandle
        }

        func isRunning() -> Bool {
            lock.lock()
            defer { lock.unlock() }
            return process?.isRunning ?? false
        }

        func teardownProcess(intentional: Bool) {
            lock.lock()
            isIntentionalShutdown = intentional
            let proc = process
            let inH = stdinHandle
            let outH = stdoutHandle
            let errH = stderrHandle
            process = nil
            stdinHandle = nil
            stdoutHandle = nil
            stderrHandle = nil
            accumulator = PluginHostFrameAccumulator()
            lock.unlock()

            outH?.readabilityHandler = nil
            errH?.readabilityHandler = nil
            try? inH?.close()
            try? outH?.close()
            try? errH?.close()
            if let proc, proc.isRunning {
                proc.terminate()
            }
        }
    }

    /// Resolves the sibling `PurahPluginHost` executable URL next to the running
    /// app binary or SwiftPM build products directory.
    public static func defaultHostExecutableURL() -> URL {
        if let mainExec = Bundle.main.executableURL {
            let sibling = mainExec.deletingLastPathComponent().appendingPathComponent("PurahPluginHost")
            if FileManager.default.isExecutableFile(atPath: sibling.path) {
                return sibling
            }
        }
        let argv0 = CommandLine.arguments.first.map { URL(fileURLWithPath: $0).deletingLastPathComponent() }
        if let argvDir = argv0 {
            let candidate = argvDir.appendingPathComponent("PurahPluginHost")
            if FileManager.default.isExecutableFile(atPath: candidate.path) {
                return candidate
            }
        }
        return URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent(".build/debug/PurahPluginHost")
    }

    public init(
        pluginId: String,
        dylibURL: URL? = nil,
        hostExecutableURL: URL? = nil,
        hostArguments: [String] = [],
        requestTimeout: TimeInterval = 3.0,
        maxAutomaticRestarts: Int = 3,
        autoRestartOnCrash: Bool = true,
        restartBackoffSeconds: TimeInterval = 0.25,
        diagnosticConsole: PluginDiagnosticConsole = .shared,
        onHostAction: (@MainActor (PluginHostBridgeAction) -> Void)? = nil
    ) {
        self.pluginId = pluginId
        self.dylibURL = dylibURL
        self.hostExecutableURL = hostExecutableURL ?? Self.defaultHostExecutableURL()
        self.hostArguments = hostArguments
        self.requestTimeout = max(0.05, requestTimeout)
        self.maxAutomaticRestarts = max(0, maxAutomaticRestarts)
        self.autoRestartOnCrash = autoRestartOnCrash
        self.restartBackoffSeconds = max(0, restartBackoffSeconds)
        self.diagnosticConsole = diagnosticConsole
        self.onHostAction = onHostAction
    }

    deinit {
        transport.teardownProcess(intentional: true)
    }

    /// Starts the isolated `PurahPluginHost` child process (without loading a dylib yet).
    public func start() throws {
        guard FileManager.default.isExecutableFile(atPath: hostExecutableURL.path) else {
            let error = OutOfProcessHostError.hostBinaryNotFound(hostExecutableURL.path)
            recordFault(reason: error.localizedDescription, incrementCrashCount: false)
            throw error
        }

        autoRestartTask?.cancel()
        autoRestartTask = nil
        transport.teardownProcess(intentional: true)

        let process = Process()
        process.executableURL = hostExecutableURL
        process.arguments = hostArguments
        process.environment = ProcessLaunchSanitizer.environment([
            "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
            "HOME": NSHomeDirectory(),
            "TMPDIR": NSTemporaryDirectory()
        ])

        let stdinPipe = Pipe()
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardInput = stdinPipe
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        let generation: UInt64 = transport.lock.withLock {
            transport.generation &+= 1
            transport.isIntentionalShutdown = false
            transport.process = process
            transport.stdinHandle = stdinPipe.fileHandleForWriting
            transport.stdoutHandle = stdoutPipe.fileHandleForReading
            transport.stderrHandle = stderrPipe.fileHandleForReading
            transport.accumulator = PluginHostFrameAccumulator()
            return transport.generation
        }

        let box = transport
        let console = diagnosticConsole
        let pidLabel = pluginId

        stdoutPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let chunk = handle.availableData
            if chunk.isEmpty {
                handle.readabilityHandler = nil
                return
            }

            var decodedResponses: [PluginHostResponseEnvelope] = []
            var wireFailure: Error?

            box.lock.lock()
            if box.generation == generation {
                box.accumulator.append(chunk)
                while true {
                    do {
                        guard let payload = try box.accumulator.popNextPayload() else { break }
                        let envelope = try PluginHostWireCodec.decodeMessage(
                            PluginHostResponseEnvelope.self,
                            from: payload
                        )
                        decodedResponses.append(envelope)
                    } catch {
                        wireFailure = error
                        break
                    }
                }
            }
            box.lock.unlock()

            if let wireFailure {
                console.record(
                    pluginId: pidLabel,
                    level: .error,
                    source: "pluginHost",
                    message: "IPC framing failure: \(wireFailure.localizedDescription)"
                )
                box.failAllPending(with: OutOfProcessHostError.protocolError(wireFailure.localizedDescription))
                return
            }

            for envelope in decodedResponses {
                if let actions = envelope.hostActions, !actions.isEmpty {
                    Task { @MainActor [weak self] in
                        guard let self else { return }
                        for action in actions {
                            self.onHostAction?(action)
                        }
                    }
                }
                if let continuation = box.removePending(id: envelope.id) {
                    continuation.resume(returning: envelope)
                }
            }
        }

        stderrPipe.fileHandleForReading.readabilityHandler = { handle in
            let chunk = handle.availableData
            if chunk.isEmpty {
                handle.readabilityHandler = nil
                return
            }
            if let text = String(data: chunk, encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines),
               !text.isEmpty {
                console.record(
                    pluginId: pidLabel,
                    level: .warning,
                    source: "pluginHost.stderr",
                    message: text
                )
            }
        }

        process.terminationHandler = { [weak self] proc in
            let status = proc.terminationStatus
            let reasonText: String
            switch proc.terminationReason {
            case .exit:
                reasonText = "exit(\(status))"
            case .uncaughtSignal:
                reasonText = "signal(\(status))"
            @unknown default:
                reasonText = "terminated(\(status))"
            }

            let wasIntentional: Bool = box.lock.withLock {
                guard box.generation == generation else { return true }
                let intentional = box.isIntentionalShutdown
                box.process = nil
                box.stdinHandle = nil
                box.stdoutHandle = nil
                box.stderrHandle = nil
                return intentional
            }

            stdoutPipe.fileHandleForReading.readabilityHandler = nil
            stderrPipe.fileHandleForReading.readabilityHandler = nil

            if !wasIntentional {
                let crashErr = OutOfProcessHostError.hostCrashed(
                    terminationStatus: status,
                    reason: reasonText
                )
                box.failAllPending(with: crashErr)
                Task { @MainActor [weak self] in
                    self?.handleUnexpectedExit(status: status, reason: reasonText)
                }
            }
        }

        do {
            try process.run()
        } catch {
            transport.teardownProcess(intentional: true)
            recordFault(reason: error.localizedDescription, incrementCrashCount: false)
            throw error
        }

        state = .running(pid: process.processIdentifier)
        lastError = nil
        stateRevision &+= 1
        diagnosticConsole.record(
            pluginId: pluginId,
            level: .info,
            source: "pluginHost",
            message: "Started isolated PurahPluginHost process (pid=\(process.processIdentifier))."
        )
    }

    /// Starts the helper process and loads `dylibURL` into it.
    public func startAndLoadDylib() async throws -> String? {
        try start()
        guard let dylibURL else { return nil }
        let result = try await send(.loadDylib(path: dylibURL.path))
        switch result {
        case .ok(let payload):
            return payload
        case .error(let code, let message):
            throw OutOfProcessHostError.remoteError(code: code, message: message)
        }
    }

    /// Sends a single length-prefixed JSON IPC command with a finite timeout.
    public func send(
        _ command: PluginHostCommand,
        timeout: TimeInterval? = nil
    ) async throws -> PluginHostResponseResult {
        guard transport.isRunning(), let stdinHandle = transport.currentStdinHandle() else {
            throw OutOfProcessHostError.processNotRunning
        }

        let effectiveTimeout = max(0.05, timeout ?? requestTimeout)
        let requestId = transport.allocateRequestId()
        let envelope = PluginHostRequestEnvelope(id: requestId, command: command)
        let framedData = try PluginHostWireCodec.encodeFrame(envelope)

        let box = transport
        let response: PluginHostResponseEnvelope = try await withCheckedThrowingContinuation { continuation in
            box.registerPending(id: requestId, continuation: continuation)

            box.writeQueue.async {
                do {
                    try PluginHostWireCodec.writeFrame(framedData, to: stdinHandle)
                } catch {
                    if let pending = box.removePending(id: requestId) {
                        pending.resume(throwing: error)
                    }
                }
            }

            let timeoutNs = UInt64(effectiveTimeout * 1_000_000_000)
            Task.detached { [weak self] in
                try? await Task.sleep(nanoseconds: timeoutNs)
                guard let timedOutContinuation = box.removePending(id: requestId) else {
                    return
                }
                let err = OutOfProcessHostError.timedOut(seconds: effectiveTimeout)
                timedOutContinuation.resume(throwing: err)
                await MainActor.run { [weak self] in
                    self?.handleCallTimeout(seconds: effectiveTimeout)
                }
            }
        }

        switch response.result {
        case .ok:
            return response.result
        case .error(let code, let message):
            diagnosticConsole.record(
                pluginId: pluginId,
                level: .error,
                source: "pluginHost",
                message: "Remote host error [\(code)]: \(message)"
            )
            return response.result
        }
    }

    /// Attempts a bounded restart within `maxAutomaticRestarts`.
    public func restart() async throws {
        guard automaticRestartCount < maxAutomaticRestarts else {
            let err = OutOfProcessHostError.restartBudgetExhausted(maxRestarts: maxAutomaticRestarts)
            state = .faulted(reason: err.localizedDescription, crashCount: crashCount, canRestart: false)
            lastError = err.localizedDescription
            stateRevision &+= 1
            throw err
        }
        automaticRestartCount += 1
        diagnosticConsole.record(
            pluginId: pluginId,
            level: .info,
            source: "pluginHost",
            message: "Restarting isolated host (attempt \(automaticRestartCount)/\(maxAutomaticRestarts))."
        )
        _ = try await startAndLoadDylib()
    }

    /// Resets the crash budget after explicit user action (e.g. clicking Retry in the UI)
    /// and restarts the child process.
    public func manualRetry() async throws {
        autoRestartTask?.cancel()
        autoRestartTask = nil
        automaticRestartCount = 0
        _ = try await startAndLoadDylib()
    }

    /// Cleanly terminates the child process without triggering crash fault state.
    public func shutdown() {
        autoRestartTask?.cancel()
        autoRestartTask = nil
        if transport.isRunning(), let stdinHandle = transport.currentStdinHandle() {
            let req = PluginHostRequestEnvelope(id: transport.allocateRequestId(), command: .shutdown)
            if let frame = try? PluginHostWireCodec.encodeFrame(req) {
                try? PluginHostWireCodec.writeFrame(frame, to: stdinHandle)
            }
        }
        transport.teardownProcess(intentional: true)
        transport.failAllPending(with: OutOfProcessHostError.processNotRunning)
        state = .terminated
        stateRevision &+= 1
    }

    // MARK: - Fault Handling

    private func handleCallTimeout(seconds: TimeInterval) {
        let message = OutOfProcessHostError.timedOut(seconds: seconds).localizedDescription
        diagnosticConsole.record(
            pluginId: pluginId,
            level: .error,
            source: "pluginHost",
            message: message
        )
        transport.teardownProcess(intentional: true)
        transport.failAllPending(with: OutOfProcessHostError.timedOut(seconds: seconds))
        recordFault(reason: message, incrementCrashCount: true)
    }

    private func handleUnexpectedExit(status: Int32, reason: String) {
        let message = OutOfProcessHostError.hostCrashed(
            terminationStatus: status,
            reason: reason
        ).localizedDescription
        recordFault(reason: message, incrementCrashCount: true)

        guard autoRestartOnCrash, automaticRestartCount < maxAutomaticRestarts else {
            return
        }
        let backoffNs = UInt64(restartBackoffSeconds * 1_000_000_000)
        autoRestartTask?.cancel()
        autoRestartTask = Task { @MainActor [weak self] in
            if backoffNs > 0 {
                try? await Task.sleep(nanoseconds: backoffNs)
            }
            guard !Task.isCancelled, let self else { return }
            do {
                try await self.restart()
            } catch {
                self.diagnosticConsole.record(
                    pluginId: self.pluginId,
                    level: .error,
                    source: "pluginHost",
                    message: "Automatic restart failed: \(error.localizedDescription)"
                )
            }
        }
    }

    private func recordFault(reason: String, incrementCrashCount: Bool) {
        if incrementCrashCount {
            crashCount += 1
        }
        let canRestart = automaticRestartCount < maxAutomaticRestarts
        state = .faulted(reason: reason, crashCount: crashCount, canRestart: canRestart)
        lastError = reason
        stateRevision &+= 1
        diagnosticConsole.record(
            pluginId: pluginId,
            level: .error,
            source: "pluginHost",
            message: reason
        )
    }
}

// MARK: - Out-of-Process PurahPodPlugin Proxy

/// A `PurahPodPlugin` backed by an isolated `OutOfProcessPluginHostClient` that
/// renders declarative UI trees via Purah's native `PurahDeclarativeViewRenderer`.
@MainActor
@Observable
public final class OutOfProcessPodPluginProxy: PurahPodPlugin {
    @ObservationIgnored public nonisolated let manifest: PurahPluginManifest
    @ObservationIgnored public let client: OutOfProcessPluginHostClient
    @ObservationIgnored private weak var boundStore: PurahWorkspaceStore?

    public private(set) var cachedDrawerNode: PurahDeclarativeNode?
    public private(set) var cachedRailBarState: PurahABIRailBarState?
    public private(set) var cachedHeaderAccessory: PurahHeaderAccessoryDescriptor?
    public private(set) var cachedHeaderTrailingItems: [PurahHeaderTrailingItem] = []
    public private(set) var cachedSteppedItems: [PurahPluginSubItem] = []
    public private(set) var renderRevision: UInt64 = 0

    public var runtimeState: PurahJSPluginRuntimeState {
        _ = client.stateRevision
        switch client.state {
        case .faulted(let reason, _, _):
            return .error(reason)
        case .idle, .running, .terminated:
            return .ready
        }
    }

    public init(
        manifest: PurahPluginManifest,
        client: OutOfProcessPluginHostClient
    ) {
        self.manifest = manifest
        self.client = client
        client.onHostAction = { [weak self] bridgeAction in
            guard let self else { return }
            PluginDynamicLoader.shared.handleExternalPluginAction(
                pluginId: self.manifest.id,
                action: bridgeAction.action,
                payload: bridgeAction.payload
            )
        }
    }

    public func bumpRenderRevision() {
        renderRevision &+= 1
    }

    public func onMount(store: PurahWorkspaceStore) {
        boundStore = store
        PluginDynamicLoader.shared.registerStore(store, for: manifest.id)
        if case .idle = client.state {
            Task { @MainActor [weak self] in
                guard let self else { return }
                _ = try? await self.client.startAndLoadDylib()
                await self.refreshDrawerTree(store: store)
            }
        }
    }

    public func onUnmount(store: PurahWorkspaceStore) {
        client.shutdown()
        boundStore = nil
    }

    public func railBarDescriptor(context: PurahPluginContext) -> PurahRailBarDescriptor {
        _ = renderRevision
        _ = client.stateRevision
        boundStore = context.store
        if let state = cachedRailBarState {
            return state.toDescriptor(defaultColor: context.accentColor, pluginId: manifest.id)
        }
        return .solid(color: context.accentColor, hasContent: true)
    }

    public func headerAccessory(context: PurahPluginContext) -> PurahHeaderAccessoryDescriptor? {
        _ = renderRevision
        return cachedHeaderAccessory
    }

    public func headerTrailingItems(context: PurahPluginContext) -> [PurahHeaderTrailingItem] {
        _ = renderRevision
        return cachedHeaderTrailingItems
    }

    public func steppedItems(context: PurahPluginContext) -> [PurahPluginSubItem] {
        _ = renderRevision
        return cachedSteppedItems
    }

    public func makeDrawerView(context: PurahPluginContext) -> AnyView {
        boundStore = context.store
        return AnyView(
            OutOfProcessDeclarativeSurfaceView(
                proxy: self,
                context: context
            )
        )
    }

    public func onHeaderAction(actionId: String, context: PurahPluginContext) {
        boundStore = context.store
        Task { @MainActor [weak self] in
            await self?.performAction(actionId, context: context)
        }
    }

    public func onPollingTick(store: PurahWorkspaceStore) async {
        boundStore = store
        let payload = PurahABIContextPayload.from(store: store, pluginId: manifest.id)
        do {
            _ = try await client.send(.tick(contextJSON: payload.jsonString))
            await refreshDrawerTree(store: store)
        } catch {
            PluginDiagnosticConsole.shared.record(
                pluginId: manifest.id,
                level: .error,
                source: "pluginHost",
                message: "Polling tick failed: \(error.localizedDescription)"
            )
        }
    }

    public func refreshDrawerTree(context: PurahPluginContext) async {
        boundStore = context.store
        let payload = PurahABIContextPayload.from(context: context)
        await fetchDeclarativeDrawer(contextJSON: payload.jsonString)
    }

    public func refreshDrawerTree(store: PurahWorkspaceStore) async {
        boundStore = store
        let payload = PurahABIContextPayload.from(store: store, pluginId: manifest.id)
        await fetchDeclarativeDrawer(contextJSON: payload.jsonString)
    }

    private func fetchDeclarativeDrawer(contextJSON: String) async {
        do {
            let result = try await client.send(
                .renderDeclarativeTree(surface: "drawer", subItemId: nil, contextJSON: contextJSON)
            )
            switch result {
            case .ok(let json):
                if let json, !json.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    if let decoded = PurahDeclarativeNode.decode(json) {
                        cachedDrawerNode = decoded
                    } else {
                        PluginDiagnosticConsole.shared.record(
                            pluginId: manifest.id,
                            level: .error,
                            source: "pluginHost",
                            message: "Failed to decode declarative drawer node tree JSON."
                        )
                    }
                }
                bumpRenderRevision()
            case .error(let code, let message):
                PluginDiagnosticConsole.shared.record(
                    pluginId: manifest.id,
                    level: .error,
                    source: "pluginHost",
                    message: "renderDeclarativeTree failed [\(code)]: \(message)"
                )
            }
        } catch {
            PluginDiagnosticConsole.shared.record(
                pluginId: manifest.id,
                level: .error,
                source: "pluginHost",
                message: "renderDeclarativeTree IPC failed: \(error.localizedDescription)"
            )
        }
    }

    public func performAction(_ actionId: String, context: PurahPluginContext) async {
        boundStore = context.store
        let payload = PurahABIContextPayload.from(context: context)
        do {
            _ = try await client.send(
                .handleAction(actionId: actionId, payloadJSON: nil, contextJSON: payload.jsonString)
            )
            await fetchDeclarativeDrawer(contextJSON: payload.jsonString)
        } catch {
            PluginDiagnosticConsole.shared.record(
                pluginId: manifest.id,
                level: .error,
                source: "pluginHost",
                message: "handleAction '\(actionId)' failed: \(error.localizedDescription)"
            )
        }
    }

    public func retryHost(context: PurahPluginContext? = nil) async {
        do {
            try await client.manualRetry()
            if let context {
                await refreshDrawerTree(context: context)
            } else if let store = boundStore {
                await refreshDrawerTree(store: store)
            }
            bumpRenderRevision()
        } catch {
            PluginDiagnosticConsole.shared.record(
                pluginId: manifest.id,
                level: .error,
                source: "pluginHost",
                message: "Manual retry failed: \(error.localizedDescription)"
            )
        }
    }
}

@MainActor
private struct OutOfProcessDeclarativeSurfaceView: View {
    let proxy: OutOfProcessPodPluginProxy
    let context: PurahPluginContext

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let _ = proxy.renderRevision
        let _ = proxy.client.stateRevision
        let _ = ThemeManager.shared.activeThemePackId
        let _ = colorScheme

        let rendered = PurahDeclarativeViewRenderer(
            node: proxy.cachedDrawerNode,
            runtimeState: proxy.runtimeState,
            accentColor: context.accentColor,
            onAction: { actionId in
                Task { @MainActor in
                    await proxy.performAction(actionId, context: context)
                }
            },
            onRetry: {
                Task { @MainActor in
                    await proxy.retryHost(context: context)
                }
            }
        )

        PurahScrollableBody(
            .vertical,
            indicators: .hidden,
            contentInsets: EdgeInsets(top: 1, leading: 2, bottom: 4, trailing: 2)
        ) {
            rendered
                .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .task {
            if proxy.cachedDrawerNode == nil, case .running = proxy.client.state {
                await proxy.refreshDrawerTree(context: context)
            }
        }
    }
}
