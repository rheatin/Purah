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
    @ObservationIgnored public var onDidRecover: (@MainActor () -> Void)?
    @ObservationIgnored private let transport: TransportBox
    @ObservationIgnored private var autoRestartTask: Task<Void, Never>?
    @ObservationIgnored private var shouldReloadDylibOnRestart: Bool = false

    private enum PendingWaiter: Sendable {
        case async(CheckedContinuation<PluginHostResponseEnvelope, Error>)
        case sync(@Sendable (Result<PluginHostResponseEnvelope, Error>) -> Void)

        func resume(returning envelope: PluginHostResponseEnvelope) {
            switch self {
            case .async(let continuation):
                continuation.resume(returning: envelope)
            case .sync(let callback):
                callback(.success(envelope))
            }
        }

        func resume(throwing error: Error) {
            switch self {
            case .async(let continuation):
                continuation.resume(throwing: error)
            case .sync(let callback):
                callback(.failure(error))
            }
        }
    }

    private final class TransportBox: @unchecked Sendable {
        let lock = NSLock()
        let writeQueue = DispatchQueue(label: "com.rheatin.purah.plugin-host-ipc.write", qos: .userInitiated)
        let bootstrapQueue = DispatchQueue(label: "com.rheatin.purah.plugin-host-ipc.bootstrap", qos: .userInitiated)
        var resolvedPluginId: String
        var generation: UInt64 = 0
        var process: Process?
        var stdinHandle: FileHandle?
        var stdoutHandle: FileHandle?
        var stderrHandle: FileHandle?
        var accumulator = PluginHostFrameAccumulator()
        var nextRequestId: UInt64 = 1
        var pending: [UInt64: PendingWaiter] = [:]
        var isIntentionalShutdown = false
        var isBootstrapping = false
        var bootstrappingExit: (status: Int32, reason: String)?

        init(pluginId: String) {
            self.resolvedPluginId = pluginId
        }

        func currentPluginId() -> String {
            lock.withLock { resolvedPluginId }
        }

        func setResolvedPluginId(_ id: String) {
            lock.withLock { resolvedPluginId = id }
        }

        func allocateRequestId() -> UInt64 {
            lock.lock()
            defer { lock.unlock() }
            let id = nextRequestId
            nextRequestId &+= 1
            return id
        }

        func registerPending(
            id: UInt64,
            waiter: PendingWaiter
        ) {
            lock.lock()
            pending[id] = waiter
            lock.unlock()
        }

        func removePending(id: UInt64) -> PendingWaiter? {
            lock.lock()
            defer { lock.unlock() }
            return pending.removeValue(forKey: id)
        }

        func failAllPending(with error: Error) {
            lock.lock()
            let waiters = Array(pending.values)
            pending.removeAll()
            lock.unlock()
            for waiter in waiters {
                waiter.resume(throwing: error)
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

        func teardownProcess(intentional: Bool, gracefulWait: TimeInterval = 0) {
            lock.lock()
            isIntentionalShutdown = intentional
            isBootstrapping = false
            bootstrappingExit = nil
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
            if let proc, proc.isRunning {
                if gracefulWait > 0 {
                    let deadline = Date().addingTimeInterval(gracefulWait)
                    while proc.isRunning && Date() < deadline {
                        Thread.sleep(forTimeInterval: 0.005)
                    }
                }
                if proc.isRunning {
                    proc.terminate()
                }
            }
            try? outH?.close()
            try? errH?.close()
        }
    }

    private final class BootstrapOutcomeBox: @unchecked Sendable {
        let lock = NSLock()
        var result: Result<(manifestJSON: String, snapshot: PluginHostStateSnapshot?, actions: [PluginHostBridgeAction]), Error>?

        func set(_ value: Result<(manifestJSON: String, snapshot: PluginHostStateSnapshot?, actions: [PluginHostBridgeAction]), Error>) {
            lock.withLock { result = value }
        }

        func get() -> Result<(manifestJSON: String, snapshot: PluginHostStateSnapshot?, actions: [PluginHostBridgeAction]), Error>? {
            lock.withLock { result }
        }
    }

    private final class SyncResponseBox: @unchecked Sendable {
        let lock = NSLock()
        var result: Result<PluginHostResponseEnvelope, Error>?

        func set(_ value: Result<PluginHostResponseEnvelope, Error>) {
            lock.withLock { result = value }
        }

        func get() -> Result<PluginHostResponseEnvelope, Error>? {
            lock.withLock { result }
        }
    }

    /// Resolves the sibling `PurahPluginHost` executable URL next to the running
    /// app binary or SwiftPM build products directory.
    public static func defaultHostExecutableURL() -> URL {
        let fm = FileManager.default
        if let mainExec = Bundle.main.executableURL {
            let sibling = mainExec.deletingLastPathComponent().appendingPathComponent("PurahPluginHost")
            if fm.isExecutableFile(atPath: sibling.path) {
                return sibling
            }
        }
        if let argv0 = CommandLine.arguments.first, !argv0.isEmpty {
            let candidate = URL(fileURLWithPath: argv0)
                .deletingLastPathComponent()
                .appendingPathComponent("PurahPluginHost")
            if fm.isExecutableFile(atPath: candidate.path) {
                return candidate
            }
        }

        let relativeCandidates = [
            ".build/arm64-apple-macosx/debug/PurahPluginHost",
            ".build/arm64-apple-macosx/release/PurahPluginHost",
            ".build/x86_64-apple-macosx/debug/PurahPluginHost",
            ".build/debug/PurahPluginHost",
            ".build/release/PurahPluginHost"
        ]

        var searchRoots: [URL] = [
            URL(fileURLWithPath: fm.currentDirectoryPath, isDirectory: true)
        ]
        #if DEBUG
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        searchRoots.append(repoRoot)
        #endif

        for root in searchRoots {
            for relative in relativeCandidates {
                let candidate = root.appendingPathComponent(relative)
                if fm.isExecutableFile(atPath: candidate.path) {
                    return candidate
                }
            }
        }

        return URL(fileURLWithPath: fm.currentDirectoryPath)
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
        self.transport = TransportBox(pluginId: pluginId)
    }

    internal func updateResolvedPluginId(_ id: String) {
        transport.setResolvedPluginId(id)
    }

    private var activePluginId: String {
        transport.currentPluginId()
    }

    deinit {
        transport.teardownProcess(intentional: true)
    }

    private struct SpawnedProcessHandles {
        let process: Process
        let generation: UInt64
        let stdinPipe: Pipe
        let stdoutPipe: Pipe
    }

    private func spawnChildProcess(installStdoutHandler: Bool) throws -> SpawnedProcessHandles {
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
            transport.isBootstrapping = !installStdoutHandler
            transport.bootstrappingExit = nil
            transport.process = process
            transport.stdinHandle = stdinPipe.fileHandleForWriting
            transport.stdoutHandle = stdoutPipe.fileHandleForReading
            transport.stderrHandle = stderrPipe.fileHandleForReading
            transport.accumulator = PluginHostFrameAccumulator()
            return transport.generation
        }

        let box = transport
        let console = diagnosticConsole

        if installStdoutHandler {
            installStdoutReadabilityHandler(on: stdoutPipe.fileHandleForReading, generation: generation)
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
                    pluginId: box.currentPluginId(),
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

            let exitDisposition: (intentional: Bool, bootstrapping: Bool) = box.lock.withLock {
                guard box.generation == generation else { return (true, false) }
                let intentional = box.isIntentionalShutdown
                let bootstrapping = box.isBootstrapping
                if bootstrapping && !intentional {
                    box.bootstrappingExit = (status, reasonText)
                }
                box.process = nil
                box.stdinHandle = nil
                box.stdoutHandle = nil
                box.stderrHandle = nil
                return (intentional, bootstrapping)
            }

            stdoutPipe.fileHandleForReading.readabilityHandler = nil
            stderrPipe.fileHandleForReading.readabilityHandler = nil

            if !exitDisposition.intentional && !exitDisposition.bootstrapping {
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

        return SpawnedProcessHandles(
            process: process,
            generation: generation,
            stdinPipe: stdinPipe,
            stdoutPipe: stdoutPipe
        )
    }

    private func installStdoutReadabilityHandler(on stdoutHandle: FileHandle, generation: UInt64) {
        let box = transport
        let console = diagnosticConsole

        stdoutHandle.readabilityHandler = { [weak self] handle in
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
                    pluginId: box.currentPluginId(),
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
                if let waiter = box.removePending(id: envelope.id) {
                    waiter.resume(returning: envelope)
                }
            }
        }
    }

    /// Starts the isolated `PurahPluginHost` child process (without loading a dylib yet).
    public func start() throws {
        let handles = try spawnChildProcess(installStdoutHandler: true)
        state = .running(pid: handles.process.processIdentifier)
        lastError = nil
        stateRevision &+= 1
        diagnosticConsole.record(
            pluginId: activePluginId,
            level: .info,
            source: "pluginHost",
            message: "Started isolated PurahPluginHost process (pid=\(handles.process.processIdentifier))."
        )
    }

    /// Synchronously spawns `PurahPluginHost`, loads `dylibURL`, and fetches the initial
    /// `PluginHostStateSnapshot` on a background queue before installing the async
    /// `readabilityHandler` — never blocking `@MainActor` on a `@MainActor` continuation.
    public func startAndLoadDylibSync(
        contextJSON: String,
        timeout: TimeInterval = 3.0
    ) throws -> (manifestJSON: String, snapshot: PluginHostStateSnapshot?) {
        guard let dylibURL else {
            throw OutOfProcessHostError.protocolError("No dylibURL configured for out-of-process bootstrap.")
        }

        shouldReloadDylibOnRestart = true
        let handles = try spawnChildProcess(installStdoutHandler: false)
        let effectiveTimeout = max(0.05, timeout)

        let loadId = transport.allocateRequestId()
        let snapshotId = transport.allocateRequestId()
        let loadFrame = try PluginHostWireCodec.encodeFrame(
            PluginHostRequestEnvelope(id: loadId, command: .loadDylib(path: dylibURL.path))
        )
        let snapshotFrame = try PluginHostWireCodec.encodeFrame(
            PluginHostRequestEnvelope(id: snapshotId, command: .getStateSnapshot(contextJSON: contextJSON))
        )

        let outcomeBox = BootstrapOutcomeBox()
        let semaphore = DispatchSemaphore(value: 0)
        let stdinHandle = handles.stdinPipe.fileHandleForWriting
        let stdoutHandle = handles.stdoutPipe.fileHandleForReading

        transport.bootstrapQueue.async {
            defer { semaphore.signal() }
            do {
                try PluginHostWireCodec.writeFrame(loadFrame, to: stdinHandle)
                let loadRaw = try PluginHostWireCodec.readNextFrame(from: stdoutHandle)
                let loadEnvelope = try PluginHostWireCodec.decodeMessage(
                    PluginHostResponseEnvelope.self,
                    from: loadRaw
                )
                var collectedActions: [PluginHostBridgeAction] = loadEnvelope.hostActions ?? []

                let manifestJSON: String
                switch loadEnvelope.result {
                case .ok(let payload):
                    guard let payload, !payload.isEmpty else {
                        throw OutOfProcessHostError.protocolError("loadDylib returned an empty manifest payload.")
                    }
                    manifestJSON = payload
                case .error(let code, let message):
                    throw OutOfProcessHostError.remoteError(code: code, message: message)
                }

                try PluginHostWireCodec.writeFrame(snapshotFrame, to: stdinHandle)
                let snapshotRaw = try PluginHostWireCodec.readNextFrame(from: stdoutHandle)
                let snapshotEnvelope = try PluginHostWireCodec.decodeMessage(
                    PluginHostResponseEnvelope.self,
                    from: snapshotRaw
                )
                if let snapActions = snapshotEnvelope.hostActions {
                    collectedActions.append(contentsOf: snapActions)
                }

                var snapshot: PluginHostStateSnapshot?
                if case .ok(let payload) = snapshotEnvelope.result,
                   let payload,
                   let data = payload.data(using: .utf8) {
                    snapshot = try? JSONDecoder().decode(PluginHostStateSnapshot.self, from: data)
                }

                outcomeBox.set(.success((manifestJSON: manifestJSON, snapshot: snapshot, actions: collectedActions)))
            } catch {
                outcomeBox.set(.failure(error))
            }
        }

        let waitResult = semaphore.wait(timeout: .now() + effectiveTimeout)
        if waitResult == .timedOut {
            let err = OutOfProcessHostError.timedOut(seconds: effectiveTimeout)
            transport.teardownProcess(intentional: true)
            recordFault(reason: err.localizedDescription, incrementCrashCount: true)
            throw err
        }

        guard let outcome = outcomeBox.get() else {
            let err = OutOfProcessHostError.protocolError("Bootstrap completed without an IPC result.")
            transport.teardownProcess(intentional: true)
            recordFault(reason: err.localizedDescription, incrementCrashCount: false)
            throw err
        }

        switch outcome {
        case .failure(let error):
            let exitInfo = transport.lock.withLock { transport.bootstrappingExit }
            transport.teardownProcess(intentional: true)
            if let hostErr = error as? OutOfProcessHostError {
                recordFault(reason: hostErr.localizedDescription, incrementCrashCount: false)
                throw hostErr
            }
            if let wireErr = error as? PluginHostWireError,
               wireErr == .endOfStream || wireErr == .truncatedFrame {
                let status = exitInfo?.status ?? (handles.process.isRunning ? -1 : handles.process.terminationStatus)
                let reason = exitInfo?.reason ?? "eof"
                let crashErr = OutOfProcessHostError.hostCrashed(terminationStatus: status, reason: reason)
                recordFault(reason: crashErr.localizedDescription, incrementCrashCount: true)
                throw crashErr
            }
            let protoErr = OutOfProcessHostError.protocolError(error.localizedDescription)
            recordFault(reason: protoErr.localizedDescription, incrementCrashCount: false)
            throw protoErr

        case .success(let payload):
            let transitionError: OutOfProcessHostError? = transport.lock.withLock {
                if let exitInfo = transport.bootstrappingExit {
                    return .hostCrashed(terminationStatus: exitInfo.status, reason: exitInfo.reason)
                }
                guard transport.generation == handles.generation, handles.process.isRunning else {
                    return .processNotRunning
                }
                transport.isBootstrapping = false
                return nil
            }
            if let transitionError {
                transport.teardownProcess(intentional: true)
                recordFault(reason: transitionError.localizedDescription, incrementCrashCount: true)
                throw transitionError
            }

            installStdoutReadabilityHandler(on: stdoutHandle, generation: handles.generation)
            state = .running(pid: handles.process.processIdentifier)
            lastError = nil
            stateRevision &+= 1
            diagnosticConsole.record(
                pluginId: activePluginId,
                level: .info,
                source: "pluginHost",
                message: "Bootstrapped isolated PurahPluginHost process (pid=\(handles.process.processIdentifier))."
            )

            if !payload.actions.isEmpty {
                let bootstrapActions = payload.actions
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    for action in bootstrapActions {
                        self.onHostAction?(action)
                    }
                }
            }

            return (manifestJSON: payload.manifestJSON, snapshot: payload.snapshot)
        }
    }

    /// Starts the helper process and loads `dylibURL` into it.
    public func startAndLoadDylib() async throws -> String? {
        if dylibURL != nil {
            shouldReloadDylibOnRestart = true
        }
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
            box.registerPending(id: requestId, waiter: .async(continuation))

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
                guard let timedOutWaiter = box.removePending(id: requestId) else {
                    return
                }
                let err = OutOfProcessHostError.timedOut(seconds: effectiveTimeout)
                timedOutWaiter.resume(throwing: err)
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
                pluginId: activePluginId,
                level: .error,
                source: "pluginHost",
                message: "Remote host error [\(code)]: \(message)"
            )
            return response.result
        }
    }

    /// Sends a single framed JSON IPC command synchronously on the live transport.
    ///
    /// Safe to call from `@MainActor` without deadlocking because both the frame
    /// write (`transport.writeQueue`) and response read (`stdoutHandle.readabilityHandler`)
    /// execute exclusively on background DispatchQueues and signal the semaphore directly.
    public func sendSync(
        _ command: PluginHostCommand,
        timeout: TimeInterval? = nil
    ) throws -> PluginHostResponseResult {
        guard transport.isRunning(), let stdinHandle = transport.currentStdinHandle() else {
            throw OutOfProcessHostError.processNotRunning
        }

        let effectiveTimeout = max(0.05, timeout ?? requestTimeout)
        let requestId = transport.allocateRequestId()
        let envelope = PluginHostRequestEnvelope(id: requestId, command: command)
        let framedData = try PluginHostWireCodec.encodeFrame(envelope)

        let box = transport
        let responseBox = SyncResponseBox()
        let semaphore = DispatchSemaphore(value: 0)

        box.registerPending(id: requestId, waiter: .sync { result in
            responseBox.set(result)
            semaphore.signal()
        })

        box.writeQueue.async {
            do {
                try PluginHostWireCodec.writeFrame(framedData, to: stdinHandle)
            } catch {
                if let pending = box.removePending(id: requestId) {
                    pending.resume(throwing: error)
                }
            }
        }

        let waitOutcome = semaphore.wait(timeout: .now() + effectiveTimeout)
        if waitOutcome == .timedOut {
            _ = box.removePending(id: requestId)
            handleCallTimeout(seconds: effectiveTimeout)
            throw OutOfProcessHostError.timedOut(seconds: effectiveTimeout)
        }

        guard let result = responseBox.get() else {
            throw OutOfProcessHostError.protocolError("Synchronous IPC call returned without a response.")
        }

        let response = try result.get()
        switch response.result {
        case .ok:
            return response.result
        case .error(let code, let message):
            diagnosticConsole.record(
                pluginId: activePluginId,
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
            pluginId: activePluginId,
            level: .info,
            source: "pluginHost",
            message: "Restarting isolated host (attempt \(automaticRestartCount)/\(maxAutomaticRestarts))."
        )
        if shouldReloadDylibOnRestart {
            _ = try await startAndLoadDylib()
        } else {
            try start()
        }
        onDidRecover?()
    }

    /// Resets the crash budget after explicit user action (e.g. clicking Retry in the UI)
    /// and restarts the child process.
    public func manualRetry() async throws {
        autoRestartTask?.cancel()
        autoRestartTask = nil
        automaticRestartCount = 0
        if shouldReloadDylibOnRestart {
            _ = try await startAndLoadDylib()
        } else {
            try start()
        }
        onDidRecover?()
    }

    /// Cleanly terminates the child process without triggering crash fault state.
    public func shutdown() {
        autoRestartTask?.cancel()
        autoRestartTask = nil
        var sentShutdownFrame = false
        if transport.isRunning(), let stdinHandle = transport.currentStdinHandle() {
            let req = PluginHostRequestEnvelope(id: transport.allocateRequestId(), command: .shutdown)
            if let frame = try? PluginHostWireCodec.encodeFrame(req) {
                do {
                    try PluginHostWireCodec.writeFrame(frame, to: stdinHandle)
                    sentShutdownFrame = true
                } catch {}
            }
        }
        transport.teardownProcess(intentional: true, gracefulWait: sentShutdownFrame ? 0.25 : 0)
        transport.failAllPending(with: OutOfProcessHostError.processNotRunning)
        state = .terminated
        stateRevision &+= 1
    }

    // MARK: - Fault Handling

    private func handleCallTimeout(seconds: TimeInterval) {
        let message = OutOfProcessHostError.timedOut(seconds: seconds).localizedDescription
        diagnosticConsole.record(
            pluginId: activePluginId,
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
                    pluginId: self.activePluginId,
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
            pluginId: activePluginId,
            level: .error,
            source: "pluginHost",
            message: reason
        )
    }
}

// MARK: - Out-of-Process PurahPodPlugin Proxy

/// A `PurahPodPlugin` backed by an isolated `OutOfProcessPluginHostClient` that
/// renders declarative UI trees via Purah's native `PurahDeclarativeViewRenderer`
/// with full `PurahPodPlugin` capability parity.
@MainActor
@Observable
public final class OutOfProcessPodPluginProxy: PurahPodPlugin, ExternalLoadedPluginControllable {
    @ObservationIgnored public nonisolated let manifest: PurahPluginManifest
    @ObservationIgnored public let client: OutOfProcessPluginHostClient
    @ObservationIgnored private weak var owningLoader: PluginDynamicLoader?
    @ObservationIgnored private let diagnosticConsole: PluginDiagnosticConsole
    @ObservationIgnored private weak var boundStore: PurahWorkspaceStore?
    @ObservationIgnored private var lastActiveSurface: (surface: String, subItemId: String?) = ("drawer", nil)
    @ObservationIgnored private var lastSteppedItemsJSON: String?

    private var effectiveLoader: PluginDynamicLoader {
        owningLoader ?? .shared
    }

    public private(set) var cachedDrawerNode: PurahDeclarativeNode?
    public private(set) var cachedOverviewNode: PurahDeclarativeNode?
    public private(set) var cachedSteppedNodes: [String: PurahDeclarativeNode] = [:]
    public private(set) var cachedRailBarState: PurahABIRailBarState?
    public private(set) var cachedHeaderAccessory: PurahHeaderAccessoryDescriptor?
    public private(set) var cachedHeaderTrailingItems: [PurahHeaderTrailingItem] = []
    public private(set) var cachedSteppedItems: [PurahPluginSubItem] = []
    public private(set) var cachedDecomposedPolicy: PurahDecomposedPolicy?
    public private(set) var cachedSettingsSections: [PurahPluginSettingSection] = []
    public private(set) var cachedDynamicBarColorHex: String?
    public private(set) var cachedDynamicAccentColorHex: String?
    public private(set) var cachedActivityState: Int32 = 0
    public private(set) var cachedContextMenuItems: [PurahABIMenuItem] = []
    public private(set) var cachedAIActions: [PurahAIActionDescriptor] = []
    public private(set) var cachedHandoffTargets: [PurahHandoffTarget]?
    public private(set) var cachedAIContext: PurahAIContextContribution?
    public private(set) var supportsSteppedMode: Bool = false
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
        client: OutOfProcessPluginHostClient,
        initialSnapshot: PluginHostStateSnapshot? = nil,
        loader: PluginDynamicLoader = .shared,
        diagnosticConsole: PluginDiagnosticConsole = .shared
    ) {
        self.manifest = manifest
        self.client = client
        self.owningLoader = loader
        self.diagnosticConsole = diagnosticConsole
        if let initialSnapshot {
            applySnapshot(initialSnapshot, notifyChange: false)
        }
        client.onHostAction = { [weak self] bridgeAction in
            guard let self else { return }
            self.effectiveLoader.handleExternalPluginAction(
                pluginId: self.manifest.id,
                action: bridgeAction.action,
                payload: bridgeAction.payload
            )
        }
        client.onDidRecover = { [weak self] in
            guard let self else { return }
            Task { @MainActor [weak self] in
                await self?.handleHostRecovered()
            }
        }
    }

    public func bumpRenderRevision() {
        renderRevision &+= 1
    }

    private func recordDiagnostic(
        level: PluginDiagnosticLevel,
        source: String,
        message: String
    ) {
        diagnosticConsole.record(
            pluginId: manifest.id,
            level: level,
            source: source,
            message: message
        )
    }

    // MARK: - Snapshot Hydration & Refresh

    public func applySnapshot(
        _ snapshot: PluginHostStateSnapshot,
        notifyChange: Bool = true
    ) {
        var didChange = false

        let newPolicy = snapshot.decomposedPolicyJSON.flatMap { PurahABIDecomposedPolicy.decode($0) }
        if cachedDecomposedPolicy != newPolicy {
            cachedDecomposedPolicy = newPolicy
            didChange = true
        }

        let newRailBar = snapshot.railBarStateJSON.flatMap { PurahABIRailBarState.decode($0) }
        if cachedRailBarState != newRailBar {
            cachedRailBarState = newRailBar
            didChange = true
        }

        let newHeaderAccessory = snapshot.headerAccessoryJSON.flatMap { PurahHeaderAccessoryDescriptor.decode($0) }
        if cachedHeaderAccessory != newHeaderAccessory {
            cachedHeaderAccessory = newHeaderAccessory
            didChange = true
        }

        let newHeaderTrailing = snapshot.headerTrailingItemsJSON.map { PurahHeaderTrailingItem.decodeList($0) } ?? []
        if cachedHeaderTrailingItems != newHeaderTrailing {
            cachedHeaderTrailingItems = newHeaderTrailing
            didChange = true
        }

        if let steppedJSON = snapshot.steppedItemsJSON {
            if !supportsSteppedMode {
                supportsSteppedMode = true
                didChange = true
            }
            if lastSteppedItemsJSON != steppedJSON {
                lastSteppedItemsJSON = steppedJSON
                let newSteppedItems = PurahABISubItem.decodeList(steppedJSON)
                cachedSteppedItems = newSteppedItems
                effectiveLoader.cacheSteppedItems(newSteppedItems, for: manifest.id)
                didChange = true
            }
        } else if lastSteppedItemsJSON != nil || !cachedSteppedItems.isEmpty {
            lastSteppedItemsJSON = nil
            cachedSteppedItems = []
            effectiveLoader.cacheSteppedItems([], for: manifest.id)
            didChange = true
        }

        let newSettings = snapshot.settingsSchemaJSON.map { PurahPluginSettingSection.decodeList($0) } ?? []
        if cachedSettingsSections != newSettings {
            cachedSettingsSections = newSettings
            didChange = true
        }

        let newBarColor = snapshot.dynamicBarColorHex?.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedBarColor = (newBarColor?.isEmpty == false) ? newBarColor : nil
        if cachedDynamicBarColorHex != normalizedBarColor {
            cachedDynamicBarColorHex = normalizedBarColor
            didChange = true
        }

        let newAccentColor = snapshot.dynamicAccentColorHex?.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedAccentColor = (newAccentColor?.isEmpty == false) ? newAccentColor : nil
        if cachedDynamicAccentColorHex != normalizedAccentColor {
            cachedDynamicAccentColorHex = normalizedAccentColor
            didChange = true
        }

        let newActivity = snapshot.activityState ?? 0
        if cachedActivityState != newActivity {
            cachedActivityState = newActivity
            didChange = true
        }

        let newMenuItems = snapshot.contextMenuItemsJSON.map { PurahABIMenuItem.decodeList($0) } ?? []
        if cachedContextMenuItems != newMenuItems {
            cachedContextMenuItems = newMenuItems
            didChange = true
        }

        let newAIActions: [PurahAIActionDescriptor]
        if let aiActionsJSON = snapshot.aiActionsJSON,
           let data = aiActionsJSON.data(using: .utf8),
           let decoded = try? JSONDecoder().decode([PurahAIActionDescriptor].self, from: data) {
            newAIActions = decoded.map { $0.normalized(podId: manifest.id) }
        } else {
            newAIActions = []
        }
        if cachedAIActions != newAIActions {
            cachedAIActions = newAIActions
            didChange = true
        }

        let newHandoffTargets: [PurahHandoffTarget]?
        if let handoffJSON = snapshot.handoffTargetsJSON,
           let data = handoffJSON.data(using: .utf8),
           let decoded = try? JSONDecoder().decode([PurahHandoffTarget].self, from: data) {
            newHandoffTargets = decoded
        } else {
            newHandoffTargets = nil
        }
        if cachedHandoffTargets != newHandoffTargets {
            cachedHandoffTargets = newHandoffTargets
            didChange = true
        }

        if notifyChange && didChange {
            bumpRenderRevision()
        }
    }

    public func refreshStateSnapshot(contextJSON: String) async {
        do {
            let result = try await client.send(.getStateSnapshot(contextJSON: contextJSON))
            switch result {
            case .ok(let json):
                guard let json, let data = json.data(using: .utf8) else { return }
                let snapshot = try JSONDecoder().decode(PluginHostStateSnapshot.self, from: data)
                applySnapshot(snapshot, notifyChange: true)
            case .error(let code, let message):
                recordDiagnostic(
                    level: .error,
                    source: "stateSnapshot",
                    message: "getStateSnapshot failed [\(code)]: \(message)"
                )
            }
        } catch {
            recordDiagnostic(
                level: .error,
                source: "stateSnapshot",
                message: "getStateSnapshot IPC failed: \(error.localizedDescription)"
            )
        }
    }

    public func refreshStateSnapshot(store: PurahWorkspaceStore) async {
        boundStore = store
        let payload = PurahABIContextPayload.from(store: store, pluginId: manifest.id)
        await refreshStateSnapshot(contextJSON: payload.jsonString)
    }

    public func refreshStateSnapshot(context: PurahPluginContext) async {
        boundStore = context.store
        let payload = PurahABIContextPayload.from(context: context)
        await refreshStateSnapshot(contextJSON: payload.jsonString)
    }

    private func handleHostRecovered() async {
        let contextJSON: String
        if let store = boundStore {
            contextJSON = PurahABIContextPayload.from(store: store, pluginId: manifest.id).jsonString
        } else {
            contextJSON = PurahABIContextPayload.forLoadTime(pluginId: manifest.id).jsonString
        }
        await refreshStateSnapshot(contextJSON: contextJSON)
        await fetchDeclarativeSurface(
            surface: lastActiveSurface.surface,
            subItemId: lastActiveSurface.subItemId,
            contextJSON: contextJSON
        )
        if lastActiveSurface.surface != "drawer" {
            await fetchDeclarativeSurface(surface: "drawer", subItemId: nil, contextJSON: contextJSON)
        }
        bumpRenderRevision()
    }

    // MARK: - Lifecycle

    public func onMount(store: PurahWorkspaceStore) {
        boundStore = store
        effectiveLoader.registerStore(store, for: manifest.id)
        switch client.state {
        case .idle, .terminated:
            Task { @MainActor [weak self] in
                guard let self else { return }
                if self.client.dylibURL != nil {
                    _ = try? await self.client.startAndLoadDylib()
                }
                await self.refreshStateSnapshot(store: store)
                await self.refreshDrawerTree(store: store)
            }
        case .running:
            Task { @MainActor [weak self] in
                guard let self else { return }
                await self.refreshStateSnapshot(store: store)
            }
        case .faulted:
            break
        }
    }

    public func onUnmount(store: PurahWorkspaceStore) {
        client.shutdown()
        boundStore = nil
    }

    // MARK: - Dimensions & Decomposition

    public func adaptiveDrawerWidth(store: PurahWorkspaceStore) -> CGFloat? {
        CGFloat(manifest.defaultDrawerWidth)
    }

    public func drawerWidthBounds(store: PurahWorkspaceStore) -> PurahDrawerWidthBounds? {
        PurahDrawerWidthBounds.resolve(
            declaredMinimum: manifest.minimumDrawerWidth.map { CGFloat($0) },
            declaredMaximum: manifest.maximumDrawerWidth.map { CGFloat($0) },
            defaultWidth: CGFloat(manifest.defaultDrawerWidth)
        )
    }

    public func minimumDrawerHeight(store: PurahWorkspaceStore) -> CGFloat {
        guard !isDecomposed(store: store) else {
            return decomposedPolicy(store: store)
                .calculateMinimumHeight(activeCount: subItemCount(store: store))
        }
        let declared = manifest.minimumDrawerHeight.map { CGFloat($0) }
        return max(declared ?? 120.0, 120.0)
    }

    public func preferredDrawerHeight(store: PurahWorkspaceStore) -> CGFloat {
        let floor = minimumDrawerHeight(store: store)
        guard !isDecomposed(store: store) else {
            return max(floor, floor * 1.5)
        }
        let declared = manifest.preferredDrawerHeight.map { CGFloat($0) }
        return max(declared ?? (floor * 1.5), floor + 24.0)
    }

    public var supportedDrawerModes: Set<PurahDrawerMode> {
        supportsSteppedMode ? [.composite, .stepped] : [.composite]
    }

    public var decomposedPolicy: PurahDecomposedPolicy {
        cachedDecomposedPolicy ?? .standardComposite
    }

    public func decomposedPolicy(store: PurahWorkspaceStore) -> PurahDecomposedPolicy {
        decomposedPolicy
    }

    public func isDecomposed(store: PurahWorkspaceStore) -> Bool {
        guard supportsSteppedMode else { return false }
        if store.isInSharedMajorPod(podId: manifest.id) { return false }
        return store.externalPodDecomposed(manifest.id) ?? manifest.defaultDecomposed ?? false
    }

    public func setDecomposed(_ decomposed: Bool, store: PurahWorkspaceStore) {
        store.setExternalPodDecomposed(manifest.id, decomposed)
    }

    public func steppedItems(context: PurahPluginContext) -> [PurahPluginSubItem] {
        _ = renderRevision
        boundStore = context.store
        effectiveLoader.registerStore(context.store, for: manifest.id)
        return cachedSteppedItems
    }

    public func subItemCount(store: PurahWorkspaceStore) -> Int {
        _ = renderRevision
        return cachedSteppedItems.count
    }

    public func subItemId(at index: Int, store: PurahWorkspaceStore) -> String? {
        guard cachedSteppedItems.indices.contains(index) else { return nil }
        return cachedSteppedItems[index].id
    }

    public func hasPinnedChild(store: PurahWorkspaceStore) -> Bool {
        cachedSteppedItems.contains { store.isItemPinned(id: $0.id) }
    }

    public func ownsSubItemId(_ itemId: String, store: PurahWorkspaceStore) -> Bool {
        cachedSteppedItems.contains { $0.id == itemId }
    }

    public func steppedDrawerMinimumBodyHeight(subItemId: String) -> CGFloat {
        supportsSteppedMode ? 48.0 : .infinity
    }

    // MARK: - Rail Bar, Colors & Activity

    public var usesAdaptiveTelemetryColor: Bool {
        cachedDynamicBarColorHex != nil
    }

    public func dynamicBarColor(context: PurahPluginContext) -> Color? {
        _ = renderRevision
        guard let hex = cachedDynamicBarColorHex, !hex.isEmpty else { return nil }
        return Color(hex: hex)
    }

    public func dynamicAccentColor(store: PurahWorkspaceStore?) -> Color? {
        _ = renderRevision
        guard let hex = cachedDynamicAccentColorHex, !hex.isEmpty else { return nil }
        return Color(hex: hex)
    }

    public func activity(store: PurahWorkspaceStore) -> PurahPodActivity {
        _ = renderRevision
        return cachedActivityState == 1 ? .working : .idle
    }

    public func railBarDescriptor(context: PurahPluginContext) -> PurahRailBarDescriptor {
        _ = renderRevision
        _ = client.stateRevision
        boundStore = context.store
        effectiveLoader.registerStore(context.store, for: manifest.id)
        let defaultColor = dynamicBarColor(context: context) ?? context.accentColor
        if let state = cachedRailBarState {
            return state.toDescriptor(defaultColor: defaultColor, pluginId: manifest.id)
        }
        return .solid(color: defaultColor, hasContent: true)
    }

    // MARK: - Header Controls

    public func headerAccessory(context: PurahPluginContext) -> PurahHeaderAccessoryDescriptor? {
        _ = renderRevision
        boundStore = context.store
        effectiveLoader.registerStore(context.store, for: manifest.id)
        return cachedHeaderAccessory
    }

    public func headerTrailingItems(context: PurahPluginContext) -> [PurahHeaderTrailingItem] {
        _ = renderRevision
        boundStore = context.store
        effectiveLoader.registerStore(context.store, for: manifest.id)
        return cachedHeaderTrailingItems
    }

    public func onHeaderAction(actionId: String, context: PurahPluginContext) {
        boundStore = context.store
        effectiveLoader.registerStore(context.store, for: manifest.id)
        let payload = PurahABIContextPayload.from(context: context)
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                _ = try await self.client.send(
                    .headerAction(actionId: actionId, contextJSON: payload.jsonString)
                )
                await self.refreshStateSnapshot(contextJSON: payload.jsonString)
                await self.fetchDeclarativeSurface(
                    surface: self.lastActiveSurface.surface,
                    subItemId: self.lastActiveSurface.subItemId,
                    contextJSON: payload.jsonString
                )
                if self.lastActiveSurface.surface != "drawer" {
                    await self.fetchDeclarativeSurface(
                        surface: "drawer",
                        subItemId: nil,
                        contextJSON: payload.jsonString
                    )
                }
                context.store.invalidateLayoutCache()
                context.store.onWindowsRebuildNeeded?()
            } catch {
                self.recordDiagnostic(
                    level: .error,
                    source: "headerAction",
                    message: "headerAction '\(actionId)' failed: \(error.localizedDescription)"
                )
            }
        }
    }

    // MARK: - Settings Schema

    public func settingsSections(store: PurahWorkspaceStore) -> [PurahPluginSettingSection] {
        _ = renderRevision
        boundStore = store
        effectiveLoader.registerStore(store, for: manifest.id)
        return cachedSettingsSections
    }

    public func onSettingChanged(key: String, value: String, store: PurahWorkspaceStore) {
        boundStore = store
        effectiveLoader.registerStore(store, for: manifest.id)
        let payload = PurahABIContextPayload.from(store: store, pluginId: manifest.id)
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                _ = try await self.client.send(.setSetting(key: key, value: value))
                await self.refreshStateSnapshot(contextJSON: payload.jsonString)
                await self.fetchDeclarativeSurface(surface: "drawer", subItemId: nil, contextJSON: payload.jsonString)
                store.invalidateLayoutCache()
                store.onWindowsRebuildNeeded?()
            } catch {
                self.recordDiagnostic(
                    level: .error,
                    source: "settings",
                    message: "setSetting '\(key)' failed: \(error.localizedDescription)"
                )
            }
        }
    }

    // MARK: - Declarative Surfaces (Composite Drawer, Stepped Body, Overview)

    public func makeDrawerView(context: PurahPluginContext) -> AnyView {
        boundStore = context.store
        effectiveLoader.registerStore(context.store, for: manifest.id)
        lastActiveSurface = ("drawer", nil)
        return AnyView(
            OutOfProcessDeclarativeSurfaceView(
                proxy: self,
                surface: "drawer",
                subItemId: nil,
                context: context
            )
        )
    }

    public func makeSteppedDrawerContent(subItemId: String, context: PurahPluginContext) -> AnyView? {
        guard !PurahPluginSubItem.isMoreItemsID(subItemId) else { return nil }
        guard ownsSubItemId(subItemId, store: context.store) else { return nil }
        boundStore = context.store
        effectiveLoader.registerStore(context.store, for: manifest.id)
        lastActiveSurface = ("stepped", subItemId)
        return AnyView(
            OutOfProcessDeclarativeSurfaceView(
                proxy: self,
                surface: "stepped",
                subItemId: subItemId,
                context: context
            )
        )
    }

    public func makeOverviewDrawerContent(context: PurahPluginContext) -> AnyView? {
        guard supportsSteppedMode else { return nil }
        boundStore = context.store
        effectiveLoader.registerStore(context.store, for: manifest.id)
        lastActiveSurface = ("overview", nil)
        return AnyView(
            OutOfProcessDeclarativeSurfaceView(
                proxy: self,
                surface: "overview",
                subItemId: nil,
                context: context
            )
        )
    }

    fileprivate func cachedNode(for surface: String, subItemId: String?) -> PurahDeclarativeNode? {
        switch surface {
        case "stepped":
            guard let subItemId else { return nil }
            return cachedSteppedNodes[subItemId]
        case "overview":
            return cachedOverviewNode
        default:
            return cachedDrawerNode
        }
    }

    // MARK: - Polling

    public var preferredPollingInterval: TimeInterval? {
        guard let interval = manifest.pollingInterval, interval > 0 else {
            return nil
        }
        return max(interval, PurahPluginManifest.minimumPollingInterval)
    }

    public func onPollingTick(store: PurahWorkspaceStore) async {
        boundStore = store
        effectiveLoader.registerStore(store, for: manifest.id)
        let payload = PurahABIContextPayload.from(store: store, pluginId: manifest.id)
        do {
            _ = try await client.send(.tick(contextJSON: payload.jsonString))
            await refreshStateSnapshot(contextJSON: payload.jsonString)

            let isExpandedOrPinned = store.activePodId == manifest.id
                || store.activeDrawerPodId == manifest.id
                || store.isItemPinned(id: manifest.id)
                || hasPinnedChild(store: store)

            if isExpandedOrPinned || cachedDrawerNode != nil {
                if let activeItem = store.activeDrawerItemId, store.activeDrawerPodId == manifest.id {
                    if PurahPluginSubItem.isMoreItemsID(activeItem) {
                        await fetchDeclarativeSurface(
                            surface: "overview",
                            subItemId: nil,
                            contextJSON: payload.jsonString
                        )
                    } else if activeItem != manifest.id {
                        await fetchDeclarativeSurface(
                            surface: "stepped",
                            subItemId: activeItem,
                            contextJSON: payload.jsonString
                        )
                    } else {
                        await fetchDeclarativeSurface(
                            surface: "drawer",
                            subItemId: nil,
                            contextJSON: payload.jsonString
                        )
                    }
                } else {
                    await fetchDeclarativeSurface(
                        surface: "drawer",
                        subItemId: nil,
                        contextJSON: payload.jsonString
                    )
                }
            }
        } catch {
            recordDiagnostic(
                level: .error,
                source: "pluginHost",
                message: "Polling tick failed: \(error.localizedDescription)"
            )
        }
    }

    // MARK: - Rail Tap, Alerts & Context Menus

    public func onRailBarTap(subItemId: String?, context: PurahPluginContext) {
        boundStore = context.store
        effectiveLoader.registerStore(context.store, for: manifest.id)
        let payload = PurahABIContextPayload.from(context: context, subItemId: subItemId)
        Task { @MainActor [weak self] in
            guard let self else { return }
            var handled = false
            do {
                let result = try await self.client.send(
                    .railBarTap(subItemId: subItemId, contextJSON: payload.jsonString)
                )
                if case .ok(let json) = result,
                   let json,
                   let data = json.data(using: .utf8),
                   let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                   let flag = obj["handled"] as? Bool {
                    handled = flag
                }
                await self.refreshStateSnapshot(contextJSON: payload.jsonString)
            } catch {
                self.recordDiagnostic(
                    level: .error,
                    source: "railBarTap",
                    message: "railBarTap failed: \(error.localizedDescription)"
                )
            }
            if !handled {
                context.performHaptic(.levelChange)
                context.requestExpand(subItemId)
            }
        }
    }

    public func acknowledgeAllAlerts(context: PurahPluginContext) {
        boundStore = context.store
        effectiveLoader.registerStore(context.store, for: manifest.id)
        effectiveLoader.clearTrackedExternalAlerts(for: manifest.id)
        context.store.setPluginAlert(id: manifest.id, isAlerting: false)
        context.store.acknowledgeAllAlerts(forPodId: manifest.id)
        Task { @MainActor [weak self] in
            guard let self else { return }
            _ = try? await self.client.send(.acknowledgeAlerts)
        }
    }

    public func contextMenuActions(subItemId: String?, context: PurahPluginContext) -> [PurahMenuAction] {
        _ = renderRevision
        boundStore = context.store
        effectiveLoader.registerStore(context.store, for: manifest.id)
        return cachedContextMenuItems.compactMap { item in
            guard item.isSeparator != true, !item.id.isEmpty, !item.title.isEmpty else {
                return nil
            }
            return PurahMenuAction(
                id: item.id,
                title: item.title,
                systemImage: item.systemImage,
                isDestructive: item.isDestructive ?? false,
                action: { [weak self] in
                    self?.invokeContextMenuAction(actionId: item.id, subItemId: subItemId, context: context)
                }
            )
        }
    }

    func contextMenuItems(contextPayload: PurahABIContextPayload) -> [PurahABIMenuItem] {
        cachedContextMenuItems
    }

    public func invokeContextMenuAction(
        actionId: String,
        subItemId: String? = nil,
        context: PurahPluginContext
    ) {
        boundStore = context.store
        effectiveLoader.registerStore(context.store, for: manifest.id)
        let payload = PurahABIContextPayload.from(context: context, subItemId: subItemId)
        dispatchContextMenuAction(actionId: actionId, contextJSON: payload.jsonString)
    }

    public func invokeContextMenuAction(
        actionId: String,
        store: PurahWorkspaceStore
    ) {
        boundStore = store
        effectiveLoader.registerStore(store, for: manifest.id)
        let payload = PurahABIContextPayload.from(store: store, pluginId: manifest.id)
        dispatchContextMenuAction(actionId: actionId, contextJSON: payload.jsonString)
    }

    private func dispatchContextMenuAction(actionId: String, contextJSON: String) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                _ = try await self.client.send(
                    .contextMenuAction(actionId: actionId, contextJSON: contextJSON)
                )
                await self.refreshStateSnapshot(contextJSON: contextJSON)
                await self.fetchDeclarativeSurface(
                    surface: self.lastActiveSurface.surface,
                    subItemId: self.lastActiveSurface.subItemId,
                    contextJSON: contextJSON
                )
            } catch {
                self.recordDiagnostic(
                    level: .error,
                    source: "contextMenu",
                    message: "contextMenuAction '\(actionId)' failed: \(error.localizedDescription)"
                )
            }
        }
    }

    // MARK: - Cross-Pod Handoff

    public var handoffTargets: [PurahHandoffTarget] {
        cachedHandoffTargets ?? manifest.handoffTargets ?? []
    }

    public func receiveHandoff(
        _ payload: PurahHandoffPayload,
        targetId: String,
        context: PurahPluginContext
    ) -> Bool {
        boundStore = context.store
        effectiveLoader.registerStore(context.store, for: manifest.id)
        let ctxPayload = PurahABIContextPayload.from(context: context)
        return sendHandoffSync(payload, targetId: targetId, contextJSON: ctxPayload.jsonString, store: context.store)
    }

    public func receiveHandoff(
        _ payload: PurahHandoffPayload,
        targetId: String,
        store: PurahWorkspaceStore
    ) -> Bool {
        boundStore = store
        effectiveLoader.registerStore(store, for: manifest.id)
        let ctxPayload = PurahABIContextPayload.from(store: store, pluginId: manifest.id)
        return sendHandoffSync(payload, targetId: targetId, contextJSON: ctxPayload.jsonString, store: store)
    }

    private func sendHandoffSync(
        _ payload: PurahHandoffPayload,
        targetId: String,
        contextJSON: String,
        store: PurahWorkspaceStore
    ) -> Bool {
        struct WrappedHandoff: Encodable {
            let targetId: String
            let payload: PurahHandoffPayload
        }
        guard let encodedData = try? JSONEncoder().encode(WrappedHandoff(targetId: targetId, payload: payload)),
              let wrappedJSON = String(data: encodedData, encoding: .utf8) else {
            return false
        }
        do {
            let result = try client.sendSync(
                .receiveHandoff(payloadJSON: wrappedJSON, contextJSON: contextJSON)
            )
            guard case .ok(let json) = result,
                  let json,
                  let data = json.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let handled = obj["handled"] as? Bool else {
                return false
            }
            if handled {
                bumpRenderRevision()
                store.invalidateLayoutCache()
                Task { @MainActor [weak self] in
                    await self?.refreshStateSnapshot(contextJSON: contextJSON)
                    await self?.fetchDeclarativeSurface(surface: "drawer", subItemId: nil, contextJSON: contextJSON)
                }
            }
            return handled
        } catch {
            recordDiagnostic(
                level: .error,
                source: "handoff",
                message: "receiveHandoff failed: \(error.localizedDescription)"
            )
            return false
        }
    }

    // MARK: - Open Plugin <-> AI Capability Bridge

    public func provideAIContext(store: PurahWorkspaceStore) -> PurahAIContextContribution? {
        boundStore = store
        effectiveLoader.registerStore(store, for: manifest.id)
        let ctxPayload = PurahABIContextPayload.from(store: store, pluginId: manifest.id)
        do {
            let result = try client.sendSync(
                .getAIContext(contextJSON: ctxPayload.jsonString),
                timeout: min(client.requestTimeout, 1.5)
            )
            guard case .ok(let json) = result,
                  let json,
                  !json.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  let data = json.data(using: .utf8) else {
                return nil
            }
            let decoded = try JSONDecoder().decode(PurahAIContextContribution.self, from: data)
            let normalized = decoded.normalized(podId: manifest.id, displayTitle: manifest.displayName)
            cachedAIContext = normalized.isEmpty ? nil : normalized
            return cachedAIContext
        } catch {
            recordDiagnostic(
                level: .error,
                source: "aiContext",
                message: "getAIContext failed: \(error.localizedDescription)"
            )
            return cachedAIContext
        }
    }

    public func declaredAIActions() -> [PurahAIActionDescriptor] {
        cachedAIActions
    }

    public func executeAIAction(
        actionId: String,
        parameters: [String: String],
        store: PurahWorkspaceStore
    ) -> PurahAIActionExecutionResult {
        boundStore = store
        effectiveLoader.registerStore(store, for: manifest.id)
        let ctxPayload = PurahABIContextPayload.from(store: store, pluginId: manifest.id)
        do {
            let ipcResult = try client.sendSync(
                .executeAIAction(
                    actionId: actionId,
                    parameters: parameters,
                    contextJSON: ctxPayload.jsonString
                )
            )
            let outcome: PurahAIActionExecutionResult
            switch ipcResult {
            case .ok(let raw):
                guard let raw, !raw.isEmpty else {
                    return .failure("Plugin '\(manifest.displayName)' returned no result for action '\(actionId)'.")
                }
                let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed.hasPrefix("{"), let data = trimmed.data(using: .utf8),
                   let decoded = try? JSONDecoder().decode(PurahAIActionExecutionResult.self, from: data) {
                    outcome = decoded
                } else {
                    outcome = .success(raw)
                }
            case .error(_, let message):
                outcome = .failure(message)
            }

            if outcome.succeeded {
                bumpRenderRevision()
                store.invalidateLayoutCache()
                Task { @MainActor [weak self] in
                    await self?.refreshStateSnapshot(contextJSON: ctxPayload.jsonString)
                    await self?.fetchDeclarativeSurface(
                        surface: "drawer",
                        subItemId: nil,
                        contextJSON: ctxPayload.jsonString
                    )
                }
            }
            return outcome
        } catch {
            recordDiagnostic(
                level: .error,
                source: "executeAIAction",
                message: "executeAIAction '\(actionId)' failed: \(error.localizedDescription)"
            )
            return .failure(error.localizedDescription)
        }
    }

    public func deliverAIResponse(requestId: String, answer: String?, error: String?) {
        let contextJSON: String
        if let store = boundStore {
            contextJSON = PurahABIContextPayload.from(store: store, pluginId: manifest.id).jsonString
        } else {
            contextJSON = PurahABIContextPayload.forLoadTime(pluginId: manifest.id).jsonString
        }
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                _ = try await self.client.send(
                    .deliverAIResponse(requestId: requestId, answer: answer, error: error)
                )
                await self.refreshStateSnapshot(contextJSON: contextJSON)
                await self.fetchDeclarativeSurface(
                    surface: self.lastActiveSurface.surface,
                    subItemId: self.lastActiveSurface.subItemId,
                    contextJSON: contextJSON
                )
            } catch {
                self.recordDiagnostic(
                    level: .error,
                    source: "aiResponse",
                    message: "deliverAIResponse '\(requestId)' failed: \(error.localizedDescription)"
                )
            }
        }
    }

    // MARK: - Declarative Tree Fetching & Actions

    public func refreshDrawerTree(context: PurahPluginContext) async {
        boundStore = context.store
        let payload = PurahABIContextPayload.from(context: context)
        await fetchDeclarativeSurface(surface: "drawer", subItemId: nil, contextJSON: payload.jsonString)
    }

    public func refreshDrawerTree(store: PurahWorkspaceStore) async {
        boundStore = store
        let payload = PurahABIContextPayload.from(store: store, pluginId: manifest.id)
        await fetchDeclarativeSurface(surface: "drawer", subItemId: nil, contextJSON: payload.jsonString)
    }

    public func refreshSurface(
        surface: String,
        subItemId: String? = nil,
        context: PurahPluginContext
    ) async {
        boundStore = context.store
        let payload = PurahABIContextPayload.from(context: context, subItemId: subItemId)
        await fetchDeclarativeSurface(surface: surface, subItemId: subItemId, contextJSON: payload.jsonString)
    }

    private func fetchDeclarativeSurface(
        surface: String,
        subItemId: String?,
        contextJSON: String
    ) async {
        do {
            let result = try await client.send(
                .renderDeclarativeTree(surface: surface, subItemId: subItemId, contextJSON: contextJSON)
            )
            switch result {
            case .ok(let json):
                if let json, !json.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    if let decoded = PurahDeclarativeNode.decode(json) {
                        switch surface {
                        case "stepped":
                            if let subItemId {
                                cachedSteppedNodes[subItemId] = decoded
                            }
                        case "overview":
                            cachedOverviewNode = decoded
                        default:
                            cachedDrawerNode = decoded
                        }
                    } else {
                        recordDiagnostic(
                            level: .error,
                            source: "pluginHost",
                            message: "Failed to decode declarative '\(surface)' node tree JSON."
                        )
                    }
                }
                bumpRenderRevision()
            case .error(let code, let message):
                recordDiagnostic(
                    level: .error,
                    source: "pluginHost",
                    message: "renderDeclarativeTree('\(surface)') failed [\(code)]: \(message)"
                )
            }
        } catch {
            recordDiagnostic(
                level: .error,
                source: "pluginHost",
                message: "renderDeclarativeTree('\(surface)') IPC failed: \(error.localizedDescription)"
            )
        }
    }

    public func performAction(
        _ actionId: String,
        payloadJSON: String? = nil,
        surface: String = "drawer",
        subItemId: String? = nil,
        context: PurahPluginContext
    ) async {
        boundStore = context.store
        let payload = PurahABIContextPayload.from(context: context, subItemId: subItemId)
        do {
            _ = try await client.send(
                .handleAction(actionId: actionId, payloadJSON: payloadJSON, contextJSON: payload.jsonString)
            )
            await refreshStateSnapshot(contextJSON: payload.jsonString)
            await fetchDeclarativeSurface(
                surface: surface,
                subItemId: subItemId,
                contextJSON: payload.jsonString
            )
        } catch {
            recordDiagnostic(
                level: .error,
                source: "pluginHost",
                message: "handleAction '\(actionId)' failed: \(error.localizedDescription)"
            )
        }
    }

    public func retryHost(
        surface: String = "drawer",
        subItemId: String? = nil,
        context: PurahPluginContext? = nil
    ) async {
        do {
            try await client.manualRetry()
            if let context {
                await refreshStateSnapshot(context: context)
                await refreshSurface(surface: surface, subItemId: subItemId, context: context)
            } else if let store = boundStore {
                await refreshStateSnapshot(store: store)
                await refreshDrawerTree(store: store)
            }
            bumpRenderRevision()
        } catch {
            recordDiagnostic(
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
    let surface: String
    let subItemId: String?
    let context: PurahPluginContext

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let _ = proxy.renderRevision
        let _ = proxy.client.stateRevision
        let _ = ThemeManager.shared.activeThemePackId
        let _ = colorScheme

        let node = proxy.cachedNode(for: surface, subItemId: subItemId)
        let rendered = PurahDeclarativeViewRenderer(
            node: node,
            runtimeState: proxy.runtimeState,
            accentColor: context.accentColor,
            allowedURLSchemes: proxy.manifest.allowedURLSchemes ?? [],
            onAction: { actionId in
                Task { @MainActor in
                    await proxy.performAction(
                        actionId,
                        payloadJSON: nil,
                        surface: surface,
                        subItemId: subItemId,
                        context: context
                    )
                }
            },
            onValueAction: { actionId, value in
                let encodedPayload: String?
                if let data = try? JSONEncoder().encode(["value": value]) {
                    encodedPayload = String(data: data, encoding: .utf8)
                } else {
                    encodedPayload = value
                }
                Task { @MainActor in
                    await proxy.performAction(
                        actionId,
                        payloadJSON: encodedPayload,
                        surface: surface,
                        subItemId: subItemId,
                        context: context
                    )
                }
            },
            onRetry: {
                Task { @MainActor in
                    await proxy.retryHost(surface: surface, subItemId: subItemId, context: context)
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
        .task(id: "\(surface)::\(subItemId ?? "")") {
            if proxy.cachedNode(for: surface, subItemId: subItemId) == nil,
               case .running = proxy.client.state {
                await proxy.refreshSurface(surface: surface, subItemId: subItemId, context: context)
            }
        }
    }
}
