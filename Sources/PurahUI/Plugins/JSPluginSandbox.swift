// Sources/PurahUI/Plugins/JSPluginSandbox.swift
import Foundation
import JavaScriptCore
import PurahCore

/// Isolated JavaScriptCore runtime for a single Purah JavaScript plugin.
///
/// Each plugin gets its own `JSVirtualMachine` and `JSContext` so globals,
/// prototype chains, and heap memory never leak between plugins. Exceptions
/// are captured via `JSContext.exceptionHandler` into `lastError` and never
/// crash the host. Calling `invalidate()` clears every host closure and drops
/// the VM immediately for zero-restart hot-reload and hot-unload.
@MainActor
public final class JSPluginSandbox {
    public let pluginId: String
    public let storage: ScopedPluginStorage

    /// Quotas enforced at the JS boundary.
    ///
    /// `ScopedPluginStorage` is shared with built-in pods, so the limits live
    /// here instead of in the store. They stop one script from turning the
    /// plugin's `UserDefaults` partition into unbounded disk usage.
    static let maximumStorageValueBytes = 256 * 1024
    static let maximumStorageKeys = 256

    public private(set) var lastError: String?
    public private(set) var didFailInitialLoad: Bool = false
    public private(set) var storageMutationRevision: UInt64 = 0
    public private(set) var errorRevision: UInt64 = 0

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

    private var virtualMachine: JSVirtualMachine?
    private var context: JSContext?
    private var cachedCallJSONInvoker: JSValue?
    private var cachedHasExportInvoker: JSValue?
    private var cachedDeliverAIInvoker: JSValue?
    private var exportAvailability: [String: Bool] = [:]
    private var isInvalidated: Bool = false

    public init(
        pluginId: String,
        source: String,
        sourceURL: URL? = nil,
        userDefaults: UserDefaults = .standard
    ) {
        self.pluginId = pluginId
        self.storage = ScopedPluginStorage(pluginId: pluginId, defaults: userDefaults)

        guard let vm = JSVirtualMachine(), let ctx = JSContext(virtualMachine: vm) else {
            self.lastError = "Failed to initialize JavaScriptCore runtime for '\(pluginId)'."
            self.didFailInitialLoad = true
            return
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
        }
    }

    // MARK: - Error Management

    private func recordRuntimeError(_ message: String) {
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolved = trimmed.isEmpty ? "Unknown JavaScript runtime error" : trimmed
        lastError = resolved
        errorRevision &+= 1
        DiagnosticLogger.shared.warn("JSPlugin", "[\(pluginId)] \(resolved)")
    }

    /// Clears a transient runtime error so the drawer can attempt to re-render.
    /// A syntax/boot failure during initial script evaluation stays latched until reload.
    public func clearError() {
        guard !didFailInitialLoad else { return }
        lastError = nil
    }

    // MARK: - Teardown

    /// Tears down all host callbacks and drops `JSContext` + `JSVirtualMachine`
    /// so memory is freed immediately on hot-unload or hot-reload.
    public func invalidate() {
        guard !isInvalidated else { return }
        isInvalidated = true
        onToast = nil
        onWarning = nil
        onHaptic = nil
        onRefresh = nil
        onOpenSettings = nil
        onDismiss = nil
        onHandoffSend = nil
        onAskAI = nil

        if let ctx = context {
            ctx.exceptionHandler = nil
            ctx.setObject(nil, forKeyedSubscript: "__purahStorageGetRaw" as NSString)
            ctx.setObject(nil, forKeyedSubscript: "__purahStorageSetRaw" as NSString)
            ctx.setObject(nil, forKeyedSubscript: "__purahStorageRemove" as NSString)
            ctx.setObject(nil, forKeyedSubscript: "__purahToast" as NSString)
            ctx.setObject(nil, forKeyedSubscript: "__purahWarning" as NSString)
            ctx.setObject(nil, forKeyedSubscript: "__purahHaptic" as NSString)
            ctx.setObject(nil, forKeyedSubscript: "__purahRefresh" as NSString)
            ctx.setObject(nil, forKeyedSubscript: "__purahOpenSettings" as NSString)
            ctx.setObject(nil, forKeyedSubscript: "__purahDismiss" as NSString)
            ctx.setObject(nil, forKeyedSubscript: "__purahSendHandoff" as NSString)
            ctx.setObject(nil, forKeyedSubscript: "__purahAskAI" as NSString)
            ctx.setObject(nil, forKeyedSubscript: "__purahLog" as NSString)
            ctx.setObject(nil, forKeyedSubscript: "purah" as NSString)
        }
        cachedCallJSONInvoker = nil
        cachedHasExportInvoker = nil
        cachedDeliverAIInvoker = nil
        exportAvailability.removeAll()
        context = nil
        virtualMachine = nil
    }

    // MARK: - Export Inspection & Invocation

    public func hasExport(_ name: String) -> Bool {
        guard !isInvalidated, !didFailInitialLoad else { return false }
        if exportAvailability[name] == true {
            return true
        }
        guard let fn = cachedHasExportInvoker ?? context?.objectForKeyedSubscript("__purahHas"),
              !fn.isUndefined else {
            return false
        }
        let available = fn.call(withArguments: [name])?.toBool() ?? false
        if available {
            exportAvailability[name] = true
        }
        return available
    }

    /// Invokes an exported JS function and returns its result as a JSON string
    /// (or raw string if the JS function already returned a string).
    public func callJSON(
        _ name: String,
        extraArgs: [Any] = [],
        contextPayload: PurahABIContextPayload? = nil
    ) -> String? {
        guard !isInvalidated, !didFailInitialLoad else { return nil }
        guard let invoker = cachedCallJSONInvoker ?? context?.objectForKeyedSubscript("__purahCallJSON"),
              !invoker.isUndefined else {
            return nil
        }

        let ctxArg: Any = contextPayload?.jsonString ?? NSNull()
        let extraArg: Any
        if extraArgs.isEmpty {
            extraArg = NSNull()
        } else if let encoded = Self.encodeExtraArgsJSON(extraArgs) {
            extraArg = encoded
        } else {
            extraArg = "[]"
        }

        let errorBefore = errorRevision
        let value = invoker.call(withArguments: [name, ctxArg, extraArg])
        if errorRevision != errorBefore {
            return nil
        }
        guard let value, !value.isNull, !value.isUndefined else {
            return nil
        }
        return value.toString()
    }

    public func callVoid(
        _ name: String,
        extraArgs: [Any] = [],
        contextPayload: PurahABIContextPayload? = nil
    ) {
        _ = callJSON(name, extraArgs: extraArgs, contextPayload: contextPayload)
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
        guard let json = callJSON(name, extraArgs: extraArgs, contextPayload: contextPayload) else {
            return nil
        }
        return PurahDeclarativeNode.decode(json)
    }

    /// Delivers the asynchronous result of a host-mediated `purah.askAI(prompt, options)` call
    /// back into the JavaScript sandbox (resolving/rejecting its Promise, calling any
    /// `options.onResponse` callback, and invoking exported `onAIResponse` if present).
    public func deliverAIResponse(requestId: String, answer: String?, error: String?) {
        guard !isInvalidated, !didFailInitialLoad else { return }
        guard let invoker = cachedDeliverAIInvoker ?? context?.objectForKeyedSubscript("__purahDeliverAIResponse"),
              !invoker.isUndefined else {
            return
        }
        let answerArg: Any = answer ?? NSNull()
        let errorArg: Any = error ?? NSNull()
        _ = invoker.call(withArguments: [requestId, answerArg, errorArg])
    }

    // MARK: - Private Setup

    /// Upper bound on one synchronous JavaScript entry point.
    ///
    /// A plugin runs in-process on the main actor, so `while (true) {}` in an
    /// exported render function hangs the whole app with no exception to
    /// catch. `JSContextGroupSetExecutionTimeLimit` is not in the public
    /// JavaScriptCore headers, but it is present in every shipping macOS
    /// build, so it is resolved at runtime rather than linked. When it is
    /// unavailable the sandbox keeps the old behaviour instead of refusing to
    /// load plugins.
    private static let executionTimeLimit: TimeInterval = 2.0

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
                "[\(pluginId)] JavaScript execution time limit is unavailable; a runaway script can block the host."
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

            if Thread.isMainThread {
                MainActor.assumeIsolated {
                    self?.recordRuntimeError(message)
                }
            } else {
                Task { @MainActor [weak self] in
                    self?.recordRuntimeError(message)
                }
            }
        }
    }

    private func installHostBridge(on ctx: JSContext) {
        let storage = self.storage
        let pluginId = self.pluginId
        let logLimiter = JSLogLimiter()

        let storageGetRaw: @convention(block) (String) -> Any = { key in
            if let value = storage.string(forKey: key) {
                return value
            }
            return NSNull()
        }
        let storageSetRaw: @convention(block) (String, String) -> Void = { [weak self] key, value in
            guard value.utf8.count <= Self.maximumStorageValueBytes else {
                Self.runOnMainActor {
                    self?.recordRuntimeError(
                        "Storage value for '\(key)' exceeds the \(Self.maximumStorageValueBytes) byte limit."
                    )
                }
                return
            }
            if storage.string(forKey: key) == nil,
               storage.allKeys().count >= Self.maximumStorageKeys {
                Self.runOnMainActor {
                    self?.recordRuntimeError(
                        "Storage key limit of \(Self.maximumStorageKeys) reached; '\(key)' was not written."
                    )
                }
                return
            }
            storage.set(value, forKey: key)
            Self.runOnMainActor {
                self?.storageMutationRevision &+= 1
            }
        }
        let storageRemove: @convention(block) (String) -> Void = { [weak self] key in
            storage.removeObject(forKey: key)
            Self.runOnMainActor {
                self?.storageMutationRevision &+= 1
            }
        }

        let toastBlock: @convention(block) (String) -> Void = { [weak self] message in
            Self.runOnMainActor {
                self?.onToast?(message)
            }
        }
        let warningBlock: @convention(block) (String) -> Void = { [weak self] message in
            Self.runOnMainActor {
                self?.onWarning?(message)
            }
        }
        let hapticBlock: @convention(block) (String) -> Void = { [weak self] kind in
            let haptic: PurahHapticType = (kind == "levelChange") ? .levelChange : .alignment
            Self.runOnMainActor {
                self?.onHaptic?(haptic)
            }
        }
        let refreshBlock: @convention(block) () -> Void = { [weak self] in
            Self.runOnMainActor {
                self?.onRefresh?()
            }
        }
        let openSettingsBlock: @convention(block) () -> Void = { [weak self] in
            Self.runOnMainActor {
                self?.onOpenSettings?()
            }
        }
        let dismissBlock: @convention(block) () -> Void = { [weak self] in
            Self.runOnMainActor {
                self?.onDismiss?()
            }
        }
        let sendHandoffBlock: @convention(block) (String) -> Bool = { [weak self] envelopeJSON in
            guard let self else { return false }
            if Thread.isMainThread {
                return MainActor.assumeIsolated {
                    self.onHandoffSend?(envelopeJSON) ?? false
                }
            }
            Task { @MainActor [weak self] in
                _ = self?.onHandoffSend?(envelopeJSON)
            }
            return true
        }
        let askAIBlock: @convention(block) (String) -> Void = { [weak self] requestJSON in
            Self.runOnMainActor {
                self?.onAskAI?(requestJSON)
            }
        }
        let logBlock: @convention(block) (String) -> Void = { message in
            guard logLimiter.consume() else {
                if logLimiter.consumeSuppressionNotice() {
                    DiagnosticLogger.shared.warn(
                        "JSPlugin.\(pluginId)",
                        "Log rate limit reached; further messages from this plugin are suppressed for this minute."
                    )
                }
                return
            }
            DiagnosticLogger.shared.info("JSPlugin.\(pluginId)", message)
        }

        ctx.setObject(unsafeBitCast(storageGetRaw, to: AnyObject.self), forKeyedSubscript: "__purahStorageGetRaw" as NSString)
        ctx.setObject(unsafeBitCast(storageSetRaw, to: AnyObject.self), forKeyedSubscript: "__purahStorageSetRaw" as NSString)
        ctx.setObject(unsafeBitCast(storageRemove, to: AnyObject.self), forKeyedSubscript: "__purahStorageRemove" as NSString)
        ctx.setObject(unsafeBitCast(toastBlock, to: AnyObject.self), forKeyedSubscript: "__purahToast" as NSString)
        ctx.setObject(unsafeBitCast(warningBlock, to: AnyObject.self), forKeyedSubscript: "__purahWarning" as NSString)
        ctx.setObject(unsafeBitCast(hapticBlock, to: AnyObject.self), forKeyedSubscript: "__purahHaptic" as NSString)
        ctx.setObject(unsafeBitCast(refreshBlock, to: AnyObject.self), forKeyedSubscript: "__purahRefresh" as NSString)
        ctx.setObject(unsafeBitCast(openSettingsBlock, to: AnyObject.self), forKeyedSubscript: "__purahOpenSettings" as NSString)
        ctx.setObject(unsafeBitCast(dismissBlock, to: AnyObject.self), forKeyedSubscript: "__purahDismiss" as NSString)
        ctx.setObject(unsafeBitCast(sendHandoffBlock, to: AnyObject.self), forKeyedSubscript: "__purahSendHandoff" as NSString)
        ctx.setObject(unsafeBitCast(askAIBlock, to: AnyObject.self), forKeyedSubscript: "__purahAskAI" as NSString)
        ctx.setObject(unsafeBitCast(logBlock, to: AnyObject.self), forKeyedSubscript: "__purahLog" as NSString)
    }

    private func installRuntimePrelude(on ctx: JSContext) {
        let prelude = """
        var module = { exports: {} };
        var exports = module.exports;

        var __purahAIReqCounter = 0;
        var __purahPendingAIRequests = {};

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

        function __purahCallJSON(name, ctxJSON, extraArgsJSON) {
            var fn = __purahResolve(name);
            if (!fn) return null;
            var args = [];
            if (extraArgsJSON !== null && extraArgsJSON !== undefined) {
                var parsedExtra = JSON.parse(extraArgsJSON);
                for (var i = 0; i < parsedExtra.length; i++) {
                    args.push(parsedExtra[i]);
                }
            }
            if (ctxJSON !== null && ctxJSON !== undefined) {
                args.push(JSON.parse(ctxJSON));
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
        """
        ctx.evaluateScript(prelude)
    }

    nonisolated private static func runOnMainActor(_ work: @escaping @MainActor @Sendable () -> Void) {
        if Thread.isMainThread {
            MainActor.assumeIsolated {
                work()
            }
        } else {
            Task { @MainActor in
                work()
            }
        }
    }

    private static func encodeExtraArgsJSON(_ args: [Any]) -> String? {
        guard JSONSerialization.isValidJSONObject(args),
              let data = try? JSONSerialization.data(withJSONObject: args),
              let json = String(data: data, encoding: .utf8) else {
            return nil
        }
        return json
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
