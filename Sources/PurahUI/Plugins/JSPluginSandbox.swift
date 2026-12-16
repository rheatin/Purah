// Sources/PurahUI/Plugins/JSPluginSandbox.swift
import Foundation
import JavaScriptCore
import PurahCore

/// Wire request emitted by JS `purah.http.fetch(url, options)` to the host.
public struct PurahJSHTTPFetchBridgeRequest: Codable, Sendable, Equatable {
    public let id: String
    public let url: String
    public let method: String?
    public let headers: [String: String]?
    public let body: String?
    public let timeoutMs: Double?

    public init(
        id: String,
        url: String,
        method: String? = nil,
        headers: [String: String]? = nil,
        body: String? = nil,
        timeoutMs: Double? = nil
    ) {
        self.id = id
        self.url = url
        self.method = method
        self.headers = headers
        self.body = body
        self.timeoutMs = timeoutMs
    }
}

/// Isolated JavaScriptCore runtime for a single Purah JavaScript plugin.
///
/// Each plugin gets its own `JSVirtualMachine`, `JSContext`, and dedicated
/// background serial `DispatchQueue`, so JavaScript evaluation never executes
/// on `@MainActor` and globals, prototype chains, and heap memory never leak
/// between plugins. Exceptions are captured via `JSContext.exceptionHandler`
/// into `lastError` and never crash the host. Calling `invalidate()` clears
/// every host closure and drops the VM immediately for zero-restart hot-reload
/// and hot-unload.
@MainActor
public final class JSPluginSandbox {
    public nonisolated let pluginId: String
    public nonisolated let storage: ScopedPluginStorage
    public nonisolated let secretStore: any SecretStore
    public nonisolated let allowedDomains: [String]
    public nonisolated let allowedURLSchemes: [String]
    public nonisolated let diagnosticConsole: PluginDiagnosticConsole
    public nonisolated let executionQueueLabel: String

    /// Quotas enforced at the JS boundary.
    ///
    /// `ScopedPluginStorage` is shared with built-in pods, so the limits live
    /// here instead of in the store. They stop one script from turning the
    /// plugin's `UserDefaults` partition into unbounded disk usage.
    nonisolated static let maximumStorageValueBytes = 256 * 1024
    nonisolated static let maximumStorageKeys = 256

    public private(set) var lastError: String?
    public private(set) var didFailInitialLoad: Bool = false
    public private(set) var storageMutationRevision: UInt64 = 0
    public private(set) var errorRevision: UInt64 = 0
    public private(set) var lastExecutionWasOffMainThread: Bool = false

    public var runtimeState: PurahJSPluginRuntimeState {
        if let lastError {
            return .error(lastError)
        }
        return .ready
    }

    // Host bridge callbacks — cleared on `invalidate()` to guarantee zero leaks.
    public var onToast: (@MainActor (String) -> Void)?
    public var onWarning: (@MainActor (String) -> Void)?
    public var onHaptic: (@MainActor (PurahHapticType) -> Void)?
    public var onRefresh: (@MainActor () -> Void)?
    public var onOpenSettings: (@MainActor () -> Void)?
    public var onDismiss: (@MainActor () -> Void)?
    public var onHandoffSend: (@MainActor (String) -> Bool)?
    public var onAskAI: (@MainActor (String) -> Void)?
    public var onHTTPFetch: (@MainActor (PurahJSHTTPFetchBridgeRequest) -> Void)?
    public var onOpenURL: (@MainActor (URL) -> Bool)?
    public var onSetAlert: (@MainActor (String, PurahPluginAlertSeverity) -> Void)?
    public var onClearAlert: (@MainActor () -> Void)?

    private let executionQueue: DispatchQueue
    private let runtime: JSRuntimeState

    public nonisolated static func secretStorageKey(pluginId: String, key: String) -> String {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        return "plugin.\(pluginId).\(trimmed)"
    }

    public init(
        pluginId: String,
        source: String,
        sourceURL: URL? = nil,
        userDefaults: UserDefaults = .standard,
        secretStore: any SecretStore = FileSecretStore(),
        allowedDomains: [String] = [],
        allowedURLSchemes: [String] = [],
        diagnosticConsole: PluginDiagnosticConsole = .shared
    ) {
        self.pluginId = pluginId
        self.storage = ScopedPluginStorage(pluginId: pluginId, defaults: userDefaults)
        self.secretStore = secretStore
        self.allowedDomains = allowedDomains
        self.allowedURLSchemes = allowedURLSchemes
        self.diagnosticConsole = diagnosticConsole
        self.executionQueueLabel = "com.purah.js-plugin.\(pluginId)"
        self.executionQueue = DispatchQueue(
            label: self.executionQueueLabel,
            qos: .userInitiated
        )
        self.runtime = JSRuntimeState(
            pluginId: pluginId,
            storage: self.storage,
            secretStore: secretStore,
            allowedURLSchemes: allowedURLSchemes,
            diagnosticConsole: diagnosticConsole
        )

        let bootOutcome = runOffMainThreadSync { [runtime] in
            runtime.boot(source: source, sourceURL: sourceURL)
        }
        applyOutcome(bootOutcome)
    }

    /// Executes `work` strictly on the dedicated background `executionQueue`
    /// worker thread — never borrowing the calling main thread the way
    /// `DispatchQueue.sync` does on Darwin. Safe from deadlock because
    /// `JSRuntimeState` never synchronously dispatches back to `MainActor`.
    private func runOffMainThreadSync<T: Sendable>(_ work: @escaping @Sendable () -> T) -> T {
        let semaphore = DispatchSemaphore(value: 0)
        let box = SyncResultBox<T>()
        executionQueue.async {
            box.set(work())
            semaphore.signal()
        }
        semaphore.wait()
        return box.take()
    }

    // MARK: - Error Management

    /// Clears a transient runtime error so the drawer can attempt to re-render.
    /// A syntax/boot failure during initial script evaluation stays latched until reload.
    public func clearError() {
        guard !didFailInitialLoad else { return }
        let outcome = runOffMainThreadSync { [runtime] in
            runtime.clearTransientError()
        }
        applyOutcome(outcome)
    }

    // MARK: - Teardown

    /// Tears down all host callbacks and drops `JSContext` + `JSVirtualMachine`
    /// so memory is freed immediately on hot-unload or hot-reload.
    public func invalidate() {
        onToast = nil
        onWarning = nil
        onHaptic = nil
        onRefresh = nil
        onOpenSettings = nil
        onDismiss = nil
        onHandoffSend = nil
        onAskAI = nil
        onHTTPFetch = nil
        onOpenURL = nil
        onSetAlert = nil
        onClearAlert = nil

        runOffMainThreadSync { [runtime] in
            runtime.invalidate()
        }
    }

    // MARK: - Export Inspection & Synchronous Invocation (Off-MainThread Serial Queue)

    public func hasExport(_ name: String) -> Bool {
        let result = runOffMainThreadSync { [runtime] in
            runtime.hasExport(name)
        }
        applyOutcome(result.outcome)
        return result.value
    }

    /// Invokes an exported JS function on the dedicated background execution queue
    /// and returns its result as a JSON string (or raw string if already a string).
    public func callJSON(
        _ name: String,
        extraArgs: [Any] = [],
        contextPayload: PurahABIContextPayload? = nil,
        actionValue: String? = nil
    ) -> String? {
        let extraArgsJSON = Self.encodeExtraArgsJSON(extraArgs)
        let ctxJSON = contextPayload?.jsonString
        let result = runOffMainThreadSync { [runtime] in
            runtime.callJSON(
                name,
                ctxJSON: ctxJSON,
                extraArgsJSON: extraArgsJSON,
                actionValue: actionValue
            )
        }
        applyOutcome(result.outcome)
        return result.value
    }

    public func callVoid(
        _ name: String,
        extraArgs: [Any] = [],
        contextPayload: PurahABIContextPayload? = nil,
        actionValue: String? = nil
    ) {
        _ = callJSON(
            name,
            extraArgs: extraArgs,
            contextPayload: contextPayload,
            actionValue: actionValue
        )
    }

    public func callBool(
        _ name: String,
        extraArgs: [Any] = [],
        contextPayload: PurahABIContextPayload? = nil
    ) -> Bool {
        guard let raw = callJSON(name, extraArgs: extraArgs, contextPayload: contextPayload) else {
            return false
        }
        let normalized = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return normalized == "true" || normalized == "1"
    }

    public func callString(
        _ name: String,
        extraArgs: [Any] = [],
        contextPayload: PurahABIContextPayload? = nil
    ) -> String? {
        guard let raw = callJSON(name, extraArgs: extraArgs, contextPayload: contextPayload) else {
            return nil
        }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    public func renderNode(
        _ name: String,
        extraArgs: [Any] = [],
        contextPayload: PurahABIContextPayload? = nil
    ) -> PurahDeclarativeNode? {
        let extraArgsJSON = Self.encodeExtraArgsJSON(extraArgs)
        let ctxJSON = contextPayload?.jsonString
        let result: JSInvocationResult<PurahDeclarativeNode?> = runOffMainThreadSync { [runtime] in
            let raw = runtime.callJSON(
                name,
                ctxJSON: ctxJSON,
                extraArgsJSON: extraArgsJSON,
                actionValue: nil
            )
            let node = raw.value.flatMap { PurahDeclarativeNode.decode($0) }
            return JSInvocationResult(value: node, outcome: raw.outcome)
        }
        applyOutcome(result.outcome)
        return result.value
    }

    /// Delivers the asynchronous result of a host-mediated `purah.askAI(prompt, options)` call
    /// back into the JavaScript sandbox (resolving/rejecting its Promise, calling any
    /// `options.onResponse` callback, and invoking exported `onAIResponse` if present).
    public func deliverAIResponse(requestId: String, answer: String?, error: String?) {
        let outcome = runOffMainThreadSync { [runtime] in
            runtime.deliverAIResponse(requestId: requestId, answer: answer, error: error)
        }
        applyOutcome(outcome)
    }

    /// Delivers the asynchronous result of a host-mediated `purah.http.fetch(url, options)` call
    /// back into the JavaScript sandbox.
    public func deliverHTTPResponse(
        requestId: String,
        response: PurahJSHTTPResponse?,
        error: String?
    ) {
        let responseJSON = response.flatMap { Self.encodeHTTPResponseJSON($0) }
        let outcome = runOffMainThreadSync { [runtime] in
            runtime.deliverHTTPResponse(
                requestId: requestId,
                responseJSON: responseJSON,
                error: error
            )
        }
        applyOutcome(outcome)
    }

    // MARK: - Non-Blocking Async Off-MainActor Invocation

    public func hasExportAsync(_ name: String) async -> Bool {
        let queue = executionQueue
        let runtime = self.runtime
        let result: JSInvocationResult<Bool> = await withCheckedContinuation { continuation in
            queue.async {
                continuation.resume(returning: runtime.hasExport(name))
            }
        }
        applyOutcome(result.outcome)
        return result.value
    }

    public func callJSONAsync(
        _ name: String,
        extraArgs: [Any] = [],
        contextPayload: PurahABIContextPayload? = nil,
        actionValue: String? = nil
    ) async -> String? {
        let extraArgsJSON = Self.encodeExtraArgsJSON(extraArgs)
        let ctxJSON = contextPayload?.jsonString
        let queue = executionQueue
        let runtime = self.runtime
        let result: JSInvocationResult<String?> = await withCheckedContinuation { continuation in
            queue.async {
                continuation.resume(returning: runtime.callJSON(
                    name,
                    ctxJSON: ctxJSON,
                    extraArgsJSON: extraArgsJSON,
                    actionValue: actionValue
                ))
            }
        }
        applyOutcome(result.outcome)
        return result.value
    }

    public func callVoidAsync(
        _ name: String,
        extraArgs: [Any] = [],
        contextPayload: PurahABIContextPayload? = nil,
        actionValue: String? = nil
    ) async {
        _ = await callJSONAsync(
            name,
            extraArgs: extraArgs,
            contextPayload: contextPayload,
            actionValue: actionValue
        )
    }

    public func callBoolAsync(
        _ name: String,
        extraArgs: [Any] = [],
        contextPayload: PurahABIContextPayload? = nil
    ) async -> Bool {
        guard let raw = await callJSONAsync(name, extraArgs: extraArgs, contextPayload: contextPayload) else {
            return false
        }
        let normalized = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return normalized == "true" || normalized == "1"
    }

    public func callStringAsync(
        _ name: String,
        extraArgs: [Any] = [],
        contextPayload: PurahABIContextPayload? = nil
    ) async -> String? {
        guard let raw = await callJSONAsync(name, extraArgs: extraArgs, contextPayload: contextPayload) else {
            return nil
        }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// Evaluates a declarative render hook off `@MainActor` and parses the JSON
    /// tree off `@MainActor`, delivering only an immutable `Sendable` snapshot
    /// back to `@MainActor`.
    public func renderNodeAsync(
        _ name: String,
        extraArgs: [Any] = [],
        contextPayload: PurahABIContextPayload? = nil
    ) async -> PurahDeclarativeNode? {
        let extraArgsJSON = Self.encodeExtraArgsJSON(extraArgs)
        let ctxJSON = contextPayload?.jsonString
        let queue = executionQueue
        let runtime = self.runtime
        let result: JSInvocationResult<PurahDeclarativeNode?> = await withCheckedContinuation { continuation in
            queue.async {
                let raw = runtime.callJSON(
                    name,
                    ctxJSON: ctxJSON,
                    extraArgsJSON: extraArgsJSON,
                    actionValue: nil
                )
                let decoded = raw.value.flatMap { PurahDeclarativeNode.decode($0) }
                continuation.resume(returning: JSInvocationResult(value: decoded, outcome: raw.outcome))
            }
        }
        applyOutcome(result.outcome)
        return result.value
    }

    public func deliverAIResponseAsync(requestId: String, answer: String?, error: String?) async {
        let queue = executionQueue
        let runtime = self.runtime
        let outcome: JSExecutionOutcome = await withCheckedContinuation { continuation in
            queue.async {
                continuation.resume(returning: runtime.deliverAIResponse(
                    requestId: requestId,
                    answer: answer,
                    error: error
                ))
            }
        }
        applyOutcome(outcome)
    }

    public func deliverHTTPResponseAsync(
        requestId: String,
        response: PurahJSHTTPResponse?,
        error: String?
    ) async {
        let responseJSON = response.flatMap { Self.encodeHTTPResponseJSON($0) }
        let queue = executionQueue
        let runtime = self.runtime
        let outcome: JSExecutionOutcome = await withCheckedContinuation { continuation in
            queue.async {
                continuation.resume(returning: runtime.deliverHTTPResponse(
                    requestId: requestId,
                    responseJSON: responseJSON,
                    error: error
                ))
            }
        }
        applyOutcome(outcome)
    }

    // MARK: - MainActor Outcome Application

    private func applyOutcome(_ outcome: JSExecutionOutcome) {
        lastError = outcome.lastError
        didFailInitialLoad = outcome.didFailInitialLoad
        storageMutationRevision = outcome.storageMutationRevision
        errorRevision = outcome.errorRevision
        lastExecutionWasOffMainThread = outcome.ranOffMainThread

        for effect in outcome.sideEffects {
            switch effect {
            case .toast(let message):
                onToast?(message)
            case .warning(let message):
                onWarning?(message)
            case .haptic(let type):
                onHaptic?(type)
            case .refresh:
                onRefresh?()
            case .openSettings:
                onOpenSettings?()
            case .dismiss:
                onDismiss?()
            case .handoffSend(let envelopeJSON):
                _ = onHandoffSend?(envelopeJSON)
            case .askAI(let requestJSON):
                onAskAI?(requestJSON)
            case .httpFetch(let request):
                onHTTPFetch?(request)
            case .openURL(let url):
                _ = onOpenURL?(url)
            case .setAlert(let title, let severity):
                onSetAlert?(title, severity)
            case .clearAlert:
                onClearAlert?()
            }
        }
    }

    // MARK: - Encoding Helpers

    private nonisolated static func encodeExtraArgsJSON(_ args: [Any]) -> String? {
        guard !args.isEmpty else { return nil }
        guard JSONSerialization.isValidJSONObject(args),
              let data = try? JSONSerialization.data(withJSONObject: args),
              let json = String(data: data, encoding: .utf8) else {
            return "[]"
        }
        return json
    }

    private nonisolated static func encodeHTTPResponseJSON(_ response: PurahJSHTTPResponse) -> String? {
        struct WireResponse: Encodable {
            let ok: Bool
            let status: Int
            let headers: [String: String]
            let text: String
            let url: String
        }
        let wire = WireResponse(
            ok: (200...299).contains(response.status),
            status: response.status,
            headers: response.headers,
            text: response.text,
            url: response.finalURL.absoluteString
        )
        guard let data = try? JSONEncoder().encode(wire) else { return nil }
        return String(data: data, encoding: .utf8)
    }
}

// MARK: - Off-MainActor Execution State (Strictly Serialized on `executionQueue`)

private enum JSHostSideEffect: Sendable {
    case toast(String)
    case warning(String)
    case haptic(PurahHapticType)
    case refresh
    case openSettings
    case dismiss
    case handoffSend(String)
    case askAI(String)
    case httpFetch(PurahJSHTTPFetchBridgeRequest)
    case openURL(URL)
    case setAlert(String, PurahPluginAlertSeverity)
    case clearAlert
}

private struct JSExecutionOutcome: Sendable {
    let lastError: String?
    let didFailInitialLoad: Bool
    let storageMutationRevision: UInt64
    let errorRevision: UInt64
    let ranOffMainThread: Bool
    let sideEffects: [JSHostSideEffect]
}

private struct JSInvocationResult<Value: Sendable>: Sendable {
    let value: Value
    let outcome: JSExecutionOutcome
}

private final class SyncResultBox<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value?

    func set(_ newValue: Value) {
        lock.lock()
        value = newValue
        lock.unlock()
    }

    func take() -> Value {
        lock.lock()
        defer { lock.unlock() }
        return value!
    }
}

private final class JSRuntimeState: @unchecked Sendable {
    private let pluginId: String
    private let storage: ScopedPluginStorage
    private let secretStore: any SecretStore
    private let allowedURLSchemes: [String]
    private let diagnosticConsole: PluginDiagnosticConsole
    private let logLimiter = JSLogLimiter()

    private var virtualMachine: JSVirtualMachine?
    private var context: JSContext?
    private var cachedCallJSONInvoker: JSValue?
    private var cachedHasExportInvoker: JSValue?
    private var cachedDeliverAIInvoker: JSValue?
    private var cachedDeliverHTTPInvoker: JSValue?
    private var exportAvailability: [String: Bool] = [:]

    private var isInvalidated: Bool = false
    private var lastError: String?
    private var didFailInitialLoad: Bool = false
    private var storageMutationRevision: UInt64 = 0
    private var errorRevision: UInt64 = 0
    private var pendingSideEffects: [JSHostSideEffect] = []

    /// Upper bound on one synchronous JavaScript entry point on the background queue.
    private static let executionTimeLimit: TimeInterval = 2.0

    init(
        pluginId: String,
        storage: ScopedPluginStorage,
        secretStore: any SecretStore,
        allowedURLSchemes: [String],
        diagnosticConsole: PluginDiagnosticConsole
    ) {
        self.pluginId = pluginId
        self.storage = storage
        self.secretStore = secretStore
        self.allowedURLSchemes = allowedURLSchemes
        self.diagnosticConsole = diagnosticConsole
    }

    func boot(source: String, sourceURL: URL?) -> JSExecutionOutcome {
        pendingSideEffects.removeAll(keepingCapacity: true)
        guard let vm = JSVirtualMachine(), let ctx = JSContext(virtualMachine: vm) else {
            recordRuntimeError("Failed to initialize JavaScriptCore runtime for '\(pluginId)'.")
            didFailInitialLoad = true
            return snapshotOutcome()
        }

        ctx.name = "PurahJSPlugin.\(pluginId)"
        self.virtualMachine = vm
        self.context = ctx

        Self.installExecutionTimeLimit(on: ctx, pluginId: pluginId)
        installExceptionHandler(on: ctx)
        installHostBridge(on: ctx)
        installRuntimePrelude(on: ctx)

        if let sourceURL {
            ctx.evaluateScript(source, withSourceURL: sourceURL)
        } else {
            ctx.evaluateScript(source)
        }

        if lastError != nil {
            didFailInitialLoad = true
        } else {
            cachedCallJSONInvoker = ctx.objectForKeyedSubscript("__purahCallJSON")
            cachedHasExportInvoker = ctx.objectForKeyedSubscript("__purahHas")
            cachedDeliverAIInvoker = ctx.objectForKeyedSubscript("__purahDeliverAIResponse")
            cachedDeliverHTTPInvoker = ctx.objectForKeyedSubscript("__purahDeliverHTTPResponse")
        }

        return snapshotOutcome()
    }

    func clearTransientError() -> JSExecutionOutcome {
        pendingSideEffects.removeAll(keepingCapacity: true)
        if !didFailInitialLoad {
            lastError = nil
        }
        return snapshotOutcome()
    }

    func invalidate() {
        guard !isInvalidated else { return }
        isInvalidated = true
        pendingSideEffects.removeAll()

        if let ctx = context {
            ctx.exceptionHandler = nil
            let bridgedNames = [
                "__purahStorageGetRaw",
                "__purahStorageSetRaw",
                "__purahStorageRemove",
                "__purahSecretGet",
                "__purahSecretHas",
                "__purahSecretSet",
                "__purahSecretRemove",
                "__purahToast",
                "__purahWarning",
                "__purahHaptic",
                "__purahRefresh",
                "__purahOpenSettings",
                "__purahDismiss",
                "__purahSendHandoff",
                "__purahAskAI",
                "__purahHTTPFetch",
                "__purahOpenURL",
                "__purahSetAlert",
                "__purahClearAlert",
                "__purahLog",
                "purah"
            ]
            for key in bridgedNames {
                ctx.setObject(nil, forKeyedSubscript: key as NSString)
            }
        }
        cachedCallJSONInvoker = nil
        cachedHasExportInvoker = nil
        cachedDeliverAIInvoker = nil
        cachedDeliverHTTPInvoker = nil
        exportAvailability.removeAll()
        context = nil
        virtualMachine = nil
    }

    func hasExport(_ name: String) -> JSInvocationResult<Bool> {
        pendingSideEffects.removeAll(keepingCapacity: true)
        guard !isInvalidated, !didFailInitialLoad else {
            return JSInvocationResult(value: false, outcome: snapshotOutcome())
        }
        if exportAvailability[name] == true {
            return JSInvocationResult(value: true, outcome: snapshotOutcome())
        }
        guard let fn = cachedHasExportInvoker ?? context?.objectForKeyedSubscript("__purahHas"),
              !fn.isUndefined else {
            return JSInvocationResult(value: false, outcome: snapshotOutcome())
        }
        let available = fn.call(withArguments: [name])?.toBool() ?? false
        if available {
            exportAvailability[name] = true
        }
        return JSInvocationResult(value: available, outcome: snapshotOutcome())
    }

    func callJSON(
        _ name: String,
        ctxJSON: String?,
        extraArgsJSON: String?,
        actionValue: String?
    ) -> JSInvocationResult<String?> {
        pendingSideEffects.removeAll(keepingCapacity: true)
        guard !isInvalidated, !didFailInitialLoad else {
            return JSInvocationResult(value: nil, outcome: snapshotOutcome())
        }
        guard let invoker = cachedCallJSONInvoker ?? context?.objectForKeyedSubscript("__purahCallJSON"),
              !invoker.isUndefined else {
            return JSInvocationResult(value: nil, outcome: snapshotOutcome())
        }

        let ctxArg: Any = ctxJSON ?? NSNull()
        let extraArg: Any = extraArgsJSON ?? NSNull()
        let valueArg: Any = actionValue ?? NSNull()

        let errorBefore = errorRevision
        let value = invoker.call(withArguments: [name, ctxArg, extraArg, valueArg])
        if errorRevision != errorBefore {
            return JSInvocationResult(value: nil, outcome: snapshotOutcome())
        }
        guard let value, !value.isNull, !value.isUndefined else {
            return JSInvocationResult(value: nil, outcome: snapshotOutcome())
        }
        return JSInvocationResult(value: value.toString(), outcome: snapshotOutcome())
    }

    func deliverAIResponse(requestId: String, answer: String?, error: String?) -> JSExecutionOutcome {
        pendingSideEffects.removeAll(keepingCapacity: true)
        guard !isInvalidated, !didFailInitialLoad else {
            return snapshotOutcome()
        }
        guard let invoker = cachedDeliverAIInvoker ?? context?.objectForKeyedSubscript("__purahDeliverAIResponse"),
              !invoker.isUndefined else {
            return snapshotOutcome()
        }
        let answerArg: Any = answer ?? NSNull()
        let errorArg: Any = error ?? NSNull()
        _ = invoker.call(withArguments: [requestId, answerArg, errorArg])
        return snapshotOutcome()
    }

    func deliverHTTPResponse(
        requestId: String,
        responseJSON: String?,
        error: String?
    ) -> JSExecutionOutcome {
        pendingSideEffects.removeAll(keepingCapacity: true)
        guard !isInvalidated, !didFailInitialLoad else {
            return snapshotOutcome()
        }
        guard let invoker = cachedDeliverHTTPInvoker ?? context?.objectForKeyedSubscript("__purahDeliverHTTPResponse"),
              !invoker.isUndefined else {
            return snapshotOutcome()
        }
        let respArg: Any = responseJSON ?? NSNull()
        let errorArg: Any = error ?? NSNull()
        _ = invoker.call(withArguments: [requestId, respArg, errorArg])
        return snapshotOutcome()
    }

    private func recordRuntimeError(_ message: String) {
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolved = trimmed.isEmpty ? "Unknown JavaScript runtime error" : trimmed
        lastError = resolved
        errorRevision &+= 1
        DiagnosticLogger.shared.warn("JSPlugin", "[\(pluginId)] \(resolved)")
        diagnosticConsole.record(
            pluginId: pluginId,
            level: .error,
            source: "js.runtime",
            message: resolved
        )
    }

    private func snapshotOutcome() -> JSExecutionOutcome {
        let effects = pendingSideEffects
        pendingSideEffects.removeAll(keepingCapacity: true)
        return JSExecutionOutcome(
            lastError: lastError,
            didFailInitialLoad: didFailInitialLoad,
            storageMutationRevision: storageMutationRevision,
            errorRevision: errorRevision,
            ranOffMainThread: !Thread.isMainThread,
            sideEffects: effects
        )
    }

    // MARK: - Private JSContext Setup

    private static func installExecutionTimeLimit(on ctx: JSContext, pluginId: String) {
        typealias SetTimeLimit = @convention(c) (
            JSContextGroupRef,
            Double,
            UnsafeMutableRawPointer?,
            UnsafeMutableRawPointer?
        ) -> Bool

        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "JSContextGroupSetExecutionTimeLimit") else {
            DiagnosticLogger.shared.warn(
                "JSPlugin",
                "[\(pluginId)] JavaScript execution time limit is unavailable; a runaway script can block its worker queue."
            )
            return
        }

        let setLimit = unsafeBitCast(symbol, to: SetTimeLimit.self)
        guard let group = JSContextGetGroup(ctx.jsGlobalContextRef) else { return }
        guard setLimit(group, executionTimeLimit, nil, nil) else {
            DiagnosticLogger.shared.warn(
                "JSPlugin",
                "[\(pluginId)] Failed to install the JavaScript execution time limit."
            )
            return
        }
    }

    private func installExceptionHandler(on ctx: JSContext) {
        ctx.exceptionHandler = { [weak self] _, exception in
            let message: String
            if let exception {
                let text = exception.toString() ?? "JavaScript exception"
                if let line = exception.objectForKeyedSubscript("line"),
                   !line.isUndefined, !line.isNull {
                    message = "\(text) (line \(line.toInt32()))"
                } else {
                    message = text
                }
            } else {
                message = "Unknown JavaScript exception"
            }
            self?.recordRuntimeError(message)
        }
    }

    private func installHostBridge(on ctx: JSContext) {
        let storage = self.storage
        let secretStore = self.secretStore
        let pluginId = self.pluginId
        let allowedURLSchemes = self.allowedURLSchemes
        let diagnosticConsole = self.diagnosticConsole
        let logLimiter = self.logLimiter

        let storageGetRaw: @convention(block) (String) -> Any = { key in
            if let value = storage.string(forKey: key) {
                return value
            }
            return NSNull()
        }
        let storageSetRaw: @convention(block) (String, String) -> Void = { [weak self] key, value in
            guard let self else { return }
            guard value.utf8.count <= JSPluginSandbox.maximumStorageValueBytes else {
                self.recordRuntimeError(
                    "Storage value for '\(key)' exceeds the \(JSPluginSandbox.maximumStorageValueBytes) byte limit."
                )
                return
            }
            if storage.string(forKey: key) == nil,
               storage.allKeys().count >= JSPluginSandbox.maximumStorageKeys {
                self.recordRuntimeError(
                    "Storage key limit of \(JSPluginSandbox.maximumStorageKeys) reached; '\(key)' was not written."
                )
                return
            }
            storage.set(value, forKey: key)
            self.storageMutationRevision &+= 1
        }
        let storageRemove: @convention(block) (String) -> Void = { [weak self] key in
            storage.removeObject(forKey: key)
            self?.storageMutationRevision &+= 1
        }

        let secretGet: @convention(block) (String) -> Any = { key in
            let scoped = JSPluginSandbox.secretStorageKey(pluginId: pluginId, key: key)
            if let value = secretStore.secret(forKey: scoped) {
                return value
            }
            return NSNull()
        }
        let secretHas: @convention(block) (String) -> Bool = { key in
            let scoped = JSPluginSandbox.secretStorageKey(pluginId: pluginId, key: key)
            return secretStore.secret(forKey: scoped) != nil
        }
        let secretSet: @convention(block) (String, String) -> Void = { key, value in
            let scoped = JSPluginSandbox.secretStorageKey(pluginId: pluginId, key: key)
            secretStore.setSecret(value, forKey: scoped)
        }
        let secretRemove: @convention(block) (String) -> Void = { key in
            let scoped = JSPluginSandbox.secretStorageKey(pluginId: pluginId, key: key)
            secretStore.setSecret(nil, forKey: scoped)
        }

        let toastBlock: @convention(block) (String) -> Void = { [weak self] message in
            self?.pendingSideEffects.append(.toast(message))
        }
        let warningBlock: @convention(block) (String) -> Void = { [weak self] message in
            self?.pendingSideEffects.append(.warning(message))
        }
        let hapticBlock: @convention(block) (String) -> Void = { [weak self] kind in
            let haptic: PurahHapticType = (kind == "levelChange") ? .levelChange : .alignment
            self?.pendingSideEffects.append(.haptic(haptic))
        }
        let refreshBlock: @convention(block) () -> Void = { [weak self] in
            self?.pendingSideEffects.append(.refresh)
        }
        let openSettingsBlock: @convention(block) () -> Void = { [weak self] in
            self?.pendingSideEffects.append(.openSettings)
        }
        let dismissBlock: @convention(block) () -> Void = { [weak self] in
            self?.pendingSideEffects.append(.dismiss)
        }
        let sendHandoffBlock: @convention(block) (String) -> Bool = { [weak self] envelopeJSON in
            guard let self,
                  let data = envelopeJSON.data(using: .utf8),
                  (try? JSONDecoder().decode(PurahHandoffSendEnvelope.self, from: data)) != nil else {
                return false
            }
            self.pendingSideEffects.append(.handoffSend(envelopeJSON))
            return true
        }
        let askAIBlock: @convention(block) (String) -> Void = { [weak self] requestJSON in
            self?.pendingSideEffects.append(.askAI(requestJSON))
        }
        let httpFetchBlock: @convention(block) (String) -> Void = { [weak self] requestJSON in
            guard let data = requestJSON.data(using: .utf8),
                  let request = try? JSONDecoder().decode(PurahJSHTTPFetchBridgeRequest.self, from: data) else {
                return
            }
            self?.pendingSideEffects.append(.httpFetch(request))
        }
        let openURLBlock: @convention(block) (String) -> Bool = { [weak self] rawURL in
            switch PurahJSCapabilityPolicy.validateOpenURL(rawURL, allowedURLSchemes: allowedURLSchemes) {
            case .success(let validURL):
                self?.pendingSideEffects.append(.openURL(validURL))
                return true
            case .failure(let error):
                let detail = "Blocked openURL: \(error.localizedDescription)"
                DiagnosticLogger.shared.warn("JSPlugin.\(pluginId)", detail)
                diagnosticConsole.record(
                    pluginId: pluginId,
                    level: .warning,
                    source: "js.capability",
                    message: detail
                )
                return false
            }
        }
        let setAlertBlock: @convention(block) (String, String) -> Void = { [weak self] title, severity in
            self?.pendingSideEffects.append(.setAlert(title, PurahPluginAlertSeverity.parse(severity)))
        }
        let clearAlertBlock: @convention(block) () -> Void = { [weak self] in
            self?.pendingSideEffects.append(.clearAlert)
        }
        let logBlock: @convention(block) (String) -> Void = { message in
            guard logLimiter.consume() else {
                if logLimiter.consumeSuppressionNotice() {
                    let notice = "Log rate limit reached; further messages from this plugin are suppressed for this minute."
                    DiagnosticLogger.shared.warn(
                        "JSPlugin.\(pluginId)",
                        notice
                    )
                    diagnosticConsole.record(
                        pluginId: pluginId,
                        level: .warning,
                        source: "js.console",
                        message: notice
                    )
                }
                return
            }
            DiagnosticLogger.shared.info("JSPlugin.\(pluginId)", message)
            let level: PluginDiagnosticLevel
            let consoleMessage: String
            if message.hasPrefix("[warn] ") {
                level = .warning
                consoleMessage = String(message.dropFirst("[warn] ".count))
            } else if message.hasPrefix("[error] ") {
                level = .error
                consoleMessage = String(message.dropFirst("[error] ".count))
            } else {
                level = .info
                consoleMessage = message
            }
            diagnosticConsole.record(
                pluginId: pluginId,
                level: level,
                source: "js.console",
                message: consoleMessage
            )
        }

        ctx.setObject(unsafeBitCast(storageGetRaw, to: AnyObject.self), forKeyedSubscript: "__purahStorageGetRaw" as NSString)
        ctx.setObject(unsafeBitCast(storageSetRaw, to: AnyObject.self), forKeyedSubscript: "__purahStorageSetRaw" as NSString)
        ctx.setObject(unsafeBitCast(storageRemove, to: AnyObject.self), forKeyedSubscript: "__purahStorageRemove" as NSString)
        ctx.setObject(unsafeBitCast(secretGet, to: AnyObject.self), forKeyedSubscript: "__purahSecretGet" as NSString)
        ctx.setObject(unsafeBitCast(secretHas, to: AnyObject.self), forKeyedSubscript: "__purahSecretHas" as NSString)
        ctx.setObject(unsafeBitCast(secretSet, to: AnyObject.self), forKeyedSubscript: "__purahSecretSet" as NSString)
        ctx.setObject(unsafeBitCast(secretRemove, to: AnyObject.self), forKeyedSubscript: "__purahSecretRemove" as NSString)
        ctx.setObject(unsafeBitCast(toastBlock, to: AnyObject.self), forKeyedSubscript: "__purahToast" as NSString)
        ctx.setObject(unsafeBitCast(warningBlock, to: AnyObject.self), forKeyedSubscript: "__purahWarning" as NSString)
        ctx.setObject(unsafeBitCast(hapticBlock, to: AnyObject.self), forKeyedSubscript: "__purahHaptic" as NSString)
        ctx.setObject(unsafeBitCast(refreshBlock, to: AnyObject.self), forKeyedSubscript: "__purahRefresh" as NSString)
        ctx.setObject(unsafeBitCast(openSettingsBlock, to: AnyObject.self), forKeyedSubscript: "__purahOpenSettings" as NSString)
        ctx.setObject(unsafeBitCast(dismissBlock, to: AnyObject.self), forKeyedSubscript: "__purahDismiss" as NSString)
        ctx.setObject(unsafeBitCast(sendHandoffBlock, to: AnyObject.self), forKeyedSubscript: "__purahSendHandoff" as NSString)
        ctx.setObject(unsafeBitCast(askAIBlock, to: AnyObject.self), forKeyedSubscript: "__purahAskAI" as NSString)
        ctx.setObject(unsafeBitCast(httpFetchBlock, to: AnyObject.self), forKeyedSubscript: "__purahHTTPFetch" as NSString)
        ctx.setObject(unsafeBitCast(openURLBlock, to: AnyObject.self), forKeyedSubscript: "__purahOpenURL" as NSString)
        ctx.setObject(unsafeBitCast(setAlertBlock, to: AnyObject.self), forKeyedSubscript: "__purahSetAlert" as NSString)
        ctx.setObject(unsafeBitCast(clearAlertBlock, to: AnyObject.self), forKeyedSubscript: "__purahClearAlert" as NSString)
        ctx.setObject(unsafeBitCast(logBlock, to: AnyObject.self), forKeyedSubscript: "__purahLog" as NSString)
    }

    private func installRuntimePrelude(on ctx: JSContext) {
        let prelude = """
        var module = { exports: {} };
        var exports = module.exports;

        var __purahAIReqCounter = 0;
        var __purahPendingAIRequests = {};
        var __purahHTTPReqCounter = 0;
        var __purahPendingHTTPRequests = {};

        var purah = {
            storage: {
                get: function(key) {
                    var raw = __purahStorageGetRaw(String(key));
                    if (raw === null || raw === undefined) return null;
                    try {
                        return JSON.parse(raw);
                    } catch (_e) {
                        return raw;
                    }
                },
                set: function(key, value) {
                    var k = String(key);
                    if (value === null || value === undefined) {
                        __purahStorageRemove(k);
                        return;
                    }
                    __purahStorageSetRaw(k, JSON.stringify(value));
                },
                remove: function(key) {
                    __purahStorageRemove(String(key));
                }
            },
            secrets: {
                get: function(key) {
                    var raw = __purahSecretGet(String(key));
                    return (raw === null || raw === undefined) ? null : String(raw);
                },
                has: function(key) {
                    return Boolean(__purahSecretHas(String(key)));
                },
                set: function(key, value) {
                    var k = String(key);
                    if (value === null || value === undefined || String(value).length === 0) {
                        __purahSecretRemove(k);
                        return;
                    }
                    __purahSecretSet(k, String(value));
                },
                remove: function(key) {
                    __purahSecretRemove(String(key));
                }
            },
            http: {
                fetch: function(url, options) {
                    var opts = (typeof options === 'function') ? { onResponse: options } : (options || {});
                    var reqId = opts.requestId ? String(opts.requestId) : ('js-http-' + (++__purahHTTPReqCounter));
                    var method = opts.method != null ? String(opts.method) : "GET";
                    var headers = {};
                    if (opts.headers && typeof opts.headers === 'object') {
                        var keys = Object.keys(opts.headers);
                        for (var i = 0; i < keys.length; i++) {
                            var hk = String(keys[i]);
                            var hv = opts.headers[hk];
                            if (hv !== null && hv !== undefined) {
                                headers[hk] = String(hv);
                            }
                        }
                    }
                    var body = null;
                    if (opts.body !== null && opts.body !== undefined) {
                        body = typeof opts.body === 'string' ? opts.body : JSON.stringify(opts.body);
                    }
                    var timeoutMs = (typeof opts.timeoutMs === 'number' && isFinite(opts.timeoutMs)) ? opts.timeoutMs : null;
                    var onResponse = (typeof opts.onResponse === 'function') ? opts.onResponse : null;
                    var promise = new Promise(function(resolve, reject) {
                        __purahPendingHTTPRequests[reqId] = {
                            resolve: resolve,
                            reject: reject,
                            onResponse: onResponse
                        };
                    });
                    promise.requestId = reqId;
                    __purahHTTPFetch(JSON.stringify({
                        id: reqId,
                        url: String(url == null ? "" : url),
                        method: method,
                        headers: headers,
                        body: body,
                        timeoutMs: timeoutMs
                    }));
                    return promise;
                }
            },
            openURL: function(url) {
                if (url === null || url === undefined) return false;
                return Boolean(__purahOpenURL(String(url)));
            },
            setAlert: function(title, severity) {
                __purahSetAlert(
                    String(title == null ? "" : title),
                    String(severity == null ? "warning" : severity)
                );
            },
            clearAlert: function() {
                __purahClearAlert();
            },
            toast: function(message) {
                __purahToast(String(message == null ? "" : message));
            },
            warning: function(message) {
                __purahWarning(String(message == null ? "" : message));
            },
            haptic: function(type) {
                __purahHaptic(String(type == null ? "alignment" : type));
            },
            refresh: function() {
                __purahRefresh();
            },
            openSettings: function() {
                __purahOpenSettings();
            },
            dismiss: function() {
                __purahDismiss();
            },
            sendHandoff: function(payload, targetPluginId, targetId) {
                if (!payload || !targetPluginId) return false;
                var envelope = {
                    payload: payload,
                    targetPluginId: String(targetPluginId),
                    targetId: targetId ? String(targetId) : null
                };
                return Boolean(__purahSendHandoff(JSON.stringify(envelope)));
            },
            askAI: function(prompt, options) {
                var opts = (typeof options === 'function') ? { onResponse: options } : (options || {});
                var reqId = opts.requestId ? String(opts.requestId) : ('js-ai-' + (++__purahAIReqCounter));
                var promptText = String(prompt == null ? "" : prompt);
                var systemPrompt = opts.system != null ? String(opts.system) : null;
                var privacy = opts.privacy != null ? String(opts.privacy) : "remote";
                var onResponse = (typeof opts.onResponse === 'function') ? opts.onResponse : null;
                var promise = new Promise(function(resolve, reject) {
                    __purahPendingAIRequests[reqId] = {
                        resolve: resolve,
                        reject: reject,
                        onResponse: onResponse
                    };
                });
                promise.requestId = reqId;
                __purahAskAI(JSON.stringify({
                    id: reqId,
                    prompt: promptText,
                    system: systemPrompt,
                    privacy: privacy
                }));
                return promise;
            },
            log: function(message) {
                __purahLog(String(message == null ? "" : message));
            }
        };

        var console = {
            log: function() {
                var parts = [];
                for (var i = 0; i < arguments.length; i++) {
                    var arg = arguments[i];
                    parts.push(typeof arg === 'string' ? arg : JSON.stringify(arg));
                }
                __purahLog(parts.join(' '));
            },
            warn: function() {
                var parts = [];
                for (var i = 0; i < arguments.length; i++) {
                    var arg = arguments[i];
                    parts.push(typeof arg === 'string' ? arg : JSON.stringify(arg));
                }
                __purahLog('[warn] ' + parts.join(' '));
            },
            error: function() {
                var parts = [];
                for (var i = 0; i < arguments.length; i++) {
                    var arg = arguments[i];
                    parts.push(typeof arg === 'string' ? arg : JSON.stringify(arg));
                }
                __purahLog('[error] ' + parts.join(' '));
            }
        };

        function __purahResolve(name) {
            if (typeof module !== 'undefined' && module && module.exports && typeof module.exports[name] === 'function') {
                return module.exports[name];
            }
            if (typeof globalThis !== 'undefined' && globalThis.purahPlugin && typeof globalThis.purahPlugin[name] === 'function') {
                return globalThis.purahPlugin[name];
            }
            if (typeof globalThis !== 'undefined' && typeof globalThis[name] === 'function') {
                return globalThis[name];
            }
            return null;
        }

        function __purahHas(name) {
            return __purahResolve(name) !== null;
        }

        function __purahCallJSON(name, ctxJSON, extraArgsJSON, actionValue) {
            var fn = __purahResolve(name);
            if (!fn) return null;
            var args = [];
            if (extraArgsJSON !== null && extraArgsJSON !== undefined) {
                var parsedExtra = JSON.parse(extraArgsJSON);
                for (var i = 0; i < parsedExtra.length; i++) {
                    args.push(parsedExtra[i]);
                }
            }
            var ctxObj = null;
            if (ctxJSON !== null && ctxJSON !== undefined) {
                ctxObj = JSON.parse(ctxJSON);
                if (actionValue !== null && actionValue !== undefined && ctxObj && typeof ctxObj === 'object') {
                    ctxObj.value = actionValue;
                }
                args.push(ctxObj);
            }
            if (actionValue !== null && actionValue !== undefined) {
                args.push(actionValue);
            }
            var result = fn.apply(null, args);
            if (result === undefined || result === null) return null;
            if (typeof result === 'string') return result;
            return JSON.stringify(result);
        }

        function __purahDeliverAIResponse(requestId, answer, error) {
            var pending = __purahPendingAIRequests[requestId];
            if (pending) {
                delete __purahPendingAIRequests[requestId];
                if (pending.onResponse) {
                    try {
                        pending.onResponse(answer, error);
                    } catch (_e) {}
                }
                if (error !== null && error !== undefined) {
                    pending.reject(new Error(String(error)));
                } else {
                    pending.resolve(answer);
                }
            }
            var hook = __purahResolve('onAIResponse');
            if (hook) {
                hook(requestId, answer, error);
            }
        }

        function __purahDeliverHTTPResponse(requestId, responseJSON, error) {
            var responseObj = null;
            if (responseJSON !== null && responseJSON !== undefined) {
                try {
                    responseObj = JSON.parse(responseJSON);
                    responseObj.json = function() {
                        return JSON.parse(this.text);
                    };
                } catch (_e) {
                    responseObj = null;
                }
            }
            var pending = __purahPendingHTTPRequests[requestId];
            if (pending) {
                delete __purahPendingHTTPRequests[requestId];
                if (pending.onResponse) {
                    try {
                        pending.onResponse(responseObj, error);
                    } catch (_e) {}
                }
                if (error !== null && error !== undefined) {
                    pending.reject(new Error(String(error)));
                } else {
                    pending.resolve(responseObj);
                }
            }
            var hook = __purahResolve('onHTTPResponse');
            if (hook) {
                hook(requestId, responseObj, error);
            }
        }
        """
        ctx.evaluateScript(prelude)
    }
}

/// Token bucket for a plugin's `purah.log` / `console.*` output.
///
/// A render function that logs on every frame can otherwise write thousands of
/// lines a second, which fills the diagnostics buffer and hides the message
/// that explains the actual failure. The bucket is per sandbox, refills once a
/// minute, and emits one suppression notice per window.
private final class JSLogLimiter: @unchecked Sendable {
    private let capacity = 200
    private let refillInterval: TimeInterval = 60
    private let lock = NSLock()

    private var tokens = 200
    private var lastRefill = Date()
    private var didEmitSuppressionNotice = false

    func consume() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        refillIfNeeded()
        guard tokens > 0 else { return false }
        tokens -= 1
        return true
    }

    func consumeSuppressionNotice() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        refillIfNeeded()
        guard !didEmitSuppressionNotice else { return false }
        didEmitSuppressionNotice = true
        return true
    }

    private func refillIfNeeded() {
        let now = Date()
        guard now.timeIntervalSince(lastRefill) >= refillInterval else { return }
        tokens = capacity
        lastRefill = now
        didEmitSuppressionNotice = false
    }
}
