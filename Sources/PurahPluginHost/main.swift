// Sources/PurahPluginHost/main.swift
// Minimal isolated out-of-process plugin host for Project Purah.
//
// Architectural invariants:
// 1. Runs in its own child process spawned by Purah.app over private stdin/stdout
//    length-prefixed JSON Pipes. Any fatal crash inside a loaded plugin `.dylib`
//    terminates ONLY this helper process — never Purah.app.
// 2. Never imports AppKit windowing, Keychain APIs, or PurahSMC/PurahSMCHelper.
//    Imports Security.framework strictly for SecStaticCode code-signature
//    verification prior to `dlopen`. Because it does not hold
//    `com.rheatin.purah`'s designated SecCode identity, `PurahSMCHelper`
//    automatically rejects any XPC connection from this process.
import Foundation
import Darwin
import CryptoKit
import Security
import PurahPluginHostProtocol

// MARK: - Captured Host Bridge Queue

private typealias HostActionCallback = @convention(c) @Sendable (
    UnsafePointer<CChar>,
    UnsafePointer<CChar>,
    UnsafePointer<CChar>?
) -> Void

private final class CapturedHostActionsBox: @unchecked Sendable {
    static let shared = CapturedHostActionsBox()
    private let lock = NSLock()
    private var queued: [PluginHostBridgeAction] = []

    func enqueue(pluginId: String, action: String, payload: String?) {
        lock.lock()
        queued.append(PluginHostBridgeAction(pluginId: pluginId, action: action, payload: payload))
        lock.unlock()
    }

    func drain() -> [PluginHostBridgeAction] {
        lock.lock()
        defer { lock.unlock() }
        let items = queued
        queued.removeAll(keepingCapacity: true)
        return items
    }
}

private let hostBridgeDispatcher: HostActionCallback = { pluginIdPtr, actionPtr, payloadPtr in
    let pluginId = String(cString: pluginIdPtr)
    let action = String(cString: actionPtr)
    let payload = payloadPtr.map { String(cString: $0) }
    CapturedHostActionsBox.shared.enqueue(pluginId: pluginId, action: action, payload: payload)
}

// MARK: - Loaded Single-Dylib Session

private final class IsolatedDylibSession {
    typealias NoArgCStringFn = @convention(c) () -> UnsafePointer<CChar>?
    typealias OneArgCStringFn = @convention(c) (UnsafePointer<CChar>) -> UnsafePointer<CChar>?
    typealias TwoArgCStringFn = @convention(c) (UnsafePointer<CChar>, UnsafePointer<CChar>) -> UnsafePointer<CChar>?
    typealias ThreeArgOptCStringFn = @convention(c) (UnsafePointer<CChar>, UnsafePointer<CChar>, UnsafePointer<CChar>?) -> UnsafePointer<CChar>?
    typealias ThreeArgCStringFn = @convention(c) (UnsafePointer<CChar>, UnsafePointer<CChar>, UnsafePointer<CChar>) -> UnsafePointer<CChar>?
    typealias OneArgVoidFn = @convention(c) (UnsafePointer<CChar>) -> Void
    typealias TwoArgVoidFn = @convention(c) (UnsafePointer<CChar>, UnsafePointer<CChar>) -> Void
    typealias ThreeArgVoidFn = @convention(c) (UnsafePointer<CChar>, UnsafePointer<CChar>, UnsafePointer<CChar>) -> Void
    typealias TwoArgInt32Fn = @convention(c) (UnsafePointer<CChar>, UnsafePointer<CChar>) -> Int32
    typealias ThreeArgInt32Fn = @convention(c) (UnsafePointer<CChar>, UnsafePointer<CChar>, UnsafePointer<CChar>) -> Int32
    typealias AIResponseFn = @convention(c) (UnsafePointer<CChar>, UnsafePointer<CChar>?, UnsafePointer<CChar>?) -> Void
    typealias VoidFn = @convention(c) () -> Void
    typealias SetBridgeFn = @convention(c) (HostActionCallback) -> Void

    private enum StagingError: Error {
        case digestMismatch(String)
        case unsignedPlugin(String)
    }

    private static let reservedBuiltInIds: Set<String> = [
        "vitals", "notes", "music", "shelf", "scripts",
        "calendar", "todo", "todos", "terminal", "clipboard", "ai"
    ]

    private let stagingDirectoryURL: URL = FileManager.default.temporaryDirectory
        .appendingPathComponent("purah-plugin-host-\(getpid())", isDirectory: true)

    private var handle: UnsafeMutableRawPointer?
    private var manifestJSON: String?
    private var isMounted = false
    private var hasShutDown = false
    private var lastContextJSON: String = "{}"

    private var renderDeclarativeTreeFn: ThreeArgOptCStringFn?
    private var renderDrawerJSONFn: OneArgCStringFn?
    private var railBarStateFn: OneArgCStringFn?
    private var headerAccessoryFn: OneArgCStringFn?
    private var headerTrailingItemsFn: OneArgCStringFn?
    private var steppedItemsFn: OneArgCStringFn?
    private var decomposedPolicyFn: OneArgCStringFn?
    private var settingsSchemaFn: OneArgCStringFn?
    private var onSettingChangedFn: ThreeArgVoidFn?
    private var dynamicBarColorFn: OneArgCStringFn?
    private var dynamicAccentColorFn: OneArgCStringFn?
    private var activityStateFn: NoArgCStringFn?
    private var contextMenuItemsFn: OneArgCStringFn?
    private var onContextMenuActionFn: TwoArgVoidFn?
    private var acknowledgeAllAlertsFn: VoidFn?
    private var onRailBarTapWithContextFn: TwoArgInt32Fn?
    private var onDeclarativeActionFn: ThreeArgVoidFn?
    private var onHeaderActionFn: TwoArgVoidFn?
    private var onPollingTickFn: OneArgVoidFn?
    private var handleAIResponseFn: AIResponseFn?
    private var getAIContextFn: OneArgCStringFn?
    private var getAIActionsFn: OneArgCStringFn?
    private var executeAIActionFn: ThreeArgCStringFn?
    private var handoffTargetsFn: OneArgCStringFn?
    private var receiveHandoffFn: ThreeArgInt32Fn?
    private var onMountFn: VoidFn?
    private var onUnmountFn: VoidFn?

    func loadDylib(at rawPath: String) -> PluginHostResponseResult {
        guard handle == nil else {
            return .error(
                code: "already_loaded",
                message: "PurahPluginHost isolates exactly one .dylib per child process."
            )
        }
        let sourceURL = URL(fileURLWithPath: rawPath)
        guard FileManager.default.fileExists(atPath: sourceURL.path) else {
            return .error(code: "file_not_found", message: "Dynamic library not found at '\(rawPath)'.")
        }

        let stagedURL: URL
        do {
            stagedURL = try stageImmutableCopy(of: sourceURL)
        } catch StagingError.unsignedPlugin(let message) {
            cleanupStaging()
            return .error(code: "unsigned_plugin", message: message)
        } catch StagingError.digestMismatch(let message) {
            cleanupStaging()
            return .error(code: "staging_failed", message: message)
        } catch {
            cleanupStaging()
            return .error(code: "staging_failed", message: "Failed to stage dylib: \(error.localizedDescription)")
        }

        guard let loadedHandle = dlopen(stagedURL.path, RTLD_NOW | RTLD_LOCAL) else {
            let err = dlerror().map { String(cString: $0) } ?? "Unknown dlopen error"
            cleanupStaging()
            return .error(code: "dlopen_failed", message: err)
        }

        func rejectLoaded(code: String, message: String) -> PluginHostResponseResult {
            dlclose(loadedHandle)
            cleanupStaging()
            return .error(code: code, message: message)
        }

        guard let versionSym = dlsym(loadedHandle, "purahPluginABIVersion") else {
            return rejectLoaded(code: "missing_symbol", message: "Missing required symbol 'purahPluginABIVersion'.")
        }
        let versionFn = unsafeBitCast(versionSym, to: NoArgCStringFn.self)
        guard let versionPtr = versionFn() else {
            return rejectLoaded(code: "invalid_abi", message: "purahPluginABIVersion returned NULL.")
        }
        let declaredABI = String(cString: versionPtr).trimmingCharacters(in: .whitespacesAndNewlines)
        guard let majorText = declaredABI.split(separator: ".").first, Int(majorText) == 1 else {
            return rejectLoaded(
                code: "incompatible_abi",
                message: "Unsupported plugin ABI '\(declaredABI)'; expected major version 1."
            )
        }

        guard let manifestSym = dlsym(loadedHandle, "purahPluginManifestJSON") else {
            return rejectLoaded(code: "missing_symbol", message: "Missing required symbol 'purahPluginManifestJSON'.")
        }
        let manifestFn = unsafeBitCast(manifestSym, to: NoArgCStringFn.self)
        guard let manifestPtr = manifestFn() else {
            return rejectLoaded(code: "null_manifest", message: "purahPluginManifestJSON returned NULL.")
        }
        let manifestText = String(cString: manifestPtr)

        guard let manifestData = manifestText.data(using: .utf8),
              let manifestObject = try? JSONSerialization.jsonObject(with: manifestData) as? [String: Any],
              let pluginId = manifestObject["id"] as? String else {
            return rejectLoaded(
                code: "invalid_manifest",
                message: "purahPluginManifestJSON must return a JSON object with a string 'id' field."
            )
        }
        guard Self.isValidExternalPluginId(pluginId) else {
            return rejectLoaded(
                code: "invalid_manifest",
                message: "Plugin id '\(pluginId)' is invalid or collides with a reserved built-in pod id."
            )
        }

        let resolvedRenderTree = dlsym(loadedHandle, "purahRenderDeclarativeTreeJSON").map {
            unsafeBitCast($0, to: ThreeArgOptCStringFn.self)
        }
        let resolvedRenderDrawer = dlsym(loadedHandle, "purahRenderDrawerJSON").map {
            unsafeBitCast($0, to: OneArgCStringFn.self)
        }
        guard resolvedRenderTree != nil || resolvedRenderDrawer != nil else {
            return rejectLoaded(
                code: "requires_in_process_nsview",
                message: "Plugin does not export declarative rendering symbols for out-of-process hosting."
            )
        }

        if let bridgeSym = dlsym(loadedHandle, "purahSetHostActionBridge") {
            let setBridge = unsafeBitCast(bridgeSym, to: SetBridgeFn.self)
            setBridge(hostBridgeDispatcher)
        }

        self.handle = loadedHandle
        self.manifestJSON = manifestText
        self.renderDeclarativeTreeFn = resolvedRenderTree
        self.renderDrawerJSONFn = resolvedRenderDrawer
        self.railBarStateFn = dlsym(loadedHandle, "purahRailBarStateJSON").map {
            unsafeBitCast($0, to: OneArgCStringFn.self)
        }
        self.headerAccessoryFn = dlsym(loadedHandle, "purahHeaderAccessoryJSON").map {
            unsafeBitCast($0, to: OneArgCStringFn.self)
        }
        self.headerTrailingItemsFn = dlsym(loadedHandle, "purahHeaderTrailingItemsJSON").map {
            unsafeBitCast($0, to: OneArgCStringFn.self)
        }
        self.steppedItemsFn = dlsym(loadedHandle, "purahSteppedItemsJSON").map {
            unsafeBitCast($0, to: OneArgCStringFn.self)
        }
        self.decomposedPolicyFn = dlsym(loadedHandle, "purahDecomposedPolicyJSON").map {
            unsafeBitCast($0, to: OneArgCStringFn.self)
        }
        self.settingsSchemaFn = dlsym(loadedHandle, "purahSettingsSchemaJSON").map {
            unsafeBitCast($0, to: OneArgCStringFn.self)
        }
        self.onSettingChangedFn = dlsym(loadedHandle, "purahOnSettingChanged").map {
            unsafeBitCast($0, to: ThreeArgVoidFn.self)
        }
        self.dynamicBarColorFn = dlsym(loadedHandle, "purahDynamicBarColorHex").map {
            unsafeBitCast($0, to: OneArgCStringFn.self)
        }
        self.dynamicAccentColorFn = dlsym(loadedHandle, "purahDynamicAccentColorHex").map {
            unsafeBitCast($0, to: OneArgCStringFn.self)
        }
        self.activityStateFn = dlsym(loadedHandle, "purahActivityState").map {
            unsafeBitCast($0, to: NoArgCStringFn.self)
        }
        self.contextMenuItemsFn = dlsym(loadedHandle, "purahContextMenuItemsJSON").map {
            unsafeBitCast($0, to: OneArgCStringFn.self)
        }
        self.onContextMenuActionFn = dlsym(loadedHandle, "purahOnContextMenuAction").map {
            unsafeBitCast($0, to: TwoArgVoidFn.self)
        }
        self.acknowledgeAllAlertsFn = dlsym(loadedHandle, "purahAcknowledgeAllAlerts").map {
            unsafeBitCast($0, to: VoidFn.self)
        }
        self.onRailBarTapWithContextFn = dlsym(loadedHandle, "purahOnRailBarTapWithContext").map {
            unsafeBitCast($0, to: TwoArgInt32Fn.self)
        }
        self.onDeclarativeActionFn = dlsym(loadedHandle, "purahOnDeclarativeAction").map {
            unsafeBitCast($0, to: ThreeArgVoidFn.self)
        }
        self.onHeaderActionFn = dlsym(loadedHandle, "purahOnHeaderAction").map {
            unsafeBitCast($0, to: TwoArgVoidFn.self)
        }
        self.onPollingTickFn = dlsym(loadedHandle, "purahOnPollingTick").map {
            unsafeBitCast($0, to: OneArgVoidFn.self)
        }
        self.handleAIResponseFn = dlsym(loadedHandle, "purahHandleAIResponse").map {
            unsafeBitCast($0, to: AIResponseFn.self)
        }
        self.getAIContextFn = dlsym(loadedHandle, "purahGetAIContext").map {
            unsafeBitCast($0, to: OneArgCStringFn.self)
        }
        self.getAIActionsFn = dlsym(loadedHandle, "purahGetAIActions").map {
            unsafeBitCast($0, to: OneArgCStringFn.self)
        }
        self.executeAIActionFn = dlsym(loadedHandle, "purahExecuteAIAction").map {
            unsafeBitCast($0, to: ThreeArgCStringFn.self)
        }
        self.handoffTargetsFn = dlsym(loadedHandle, "purahHandoffTargetsJSON").map {
            unsafeBitCast($0, to: OneArgCStringFn.self)
        }
        self.receiveHandoffFn = dlsym(loadedHandle, "purahReceiveHandoff").map {
            unsafeBitCast($0, to: ThreeArgInt32Fn.self)
        }
        self.onMountFn = dlsym(loadedHandle, "purahOnMount").map {
            unsafeBitCast($0, to: VoidFn.self)
        }
        self.onUnmountFn = dlsym(loadedHandle, "purahOnUnmount").map {
            unsafeBitCast($0, to: VoidFn.self)
        }

        onMountFn?()
        isMounted = true
        return .ok(payloadJSON: manifestText)
    }

    func getManifest() -> PluginHostResponseResult {
        guard let manifestJSON else {
            return .error(code: "not_loaded", message: "No plugin dylib has been loaded yet.")
        }
        return .ok(payloadJSON: manifestJSON)
    }

    func renderDeclarativeTree(
        surface: String,
        subItemId: String?,
        contextJSON: String
    ) -> PluginHostResponseResult {
        guard handle != nil else {
            return .error(code: "not_loaded", message: "No plugin dylib has been loaded yet.")
        }
        lastContextJSON = contextJSON

        if let fn = renderDeclarativeTreeFn {
            let output: String? = contextJSON.withCString { ctxPtr in
                surface.withCString { surfacePtr in
                    if let subItemId {
                        return subItemId.withCString { subPtr in
                            fn(ctxPtr, surfacePtr, subPtr).map { String(cString: $0) }
                        }
                    } else {
                        return fn(ctxPtr, surfacePtr, nil).map { String(cString: $0) }
                    }
                }
            }
            return .ok(payloadJSON: output)
        }

        // Fall back to standard C-ABI JSON surface exports when the plugin does not
        // implement the unified `purahRenderDeclarativeTreeJSON` hook.
        let surfaceFn: OneArgCStringFn?
        switch surface {
        case "drawer": surfaceFn = renderDrawerJSONFn
        case "railBarState": surfaceFn = railBarStateFn
        case "headerAccessory": surfaceFn = headerAccessoryFn
        case "headerTrailingItems": surfaceFn = headerTrailingItemsFn
        case "steppedItems": surfaceFn = steppedItemsFn
        case "settingsSchema": surfaceFn = settingsSchemaFn
        default: surfaceFn = nil
        }

        guard let surfaceFn else {
            return .ok(payloadJSON: nil)
        }
        let output = callOneArg(surfaceFn, contextJSON: contextJSON)
        return .ok(payloadJSON: output)
    }

    func getStateSnapshot(contextJSON: String) -> PluginHostResponseResult {
        guard handle != nil else {
            return .error(code: "not_loaded", message: "No plugin dylib has been loaded yet.")
        }
        lastContextJSON = contextJSON

        let resolvedActivity: Int32? = activityStateFn.flatMap { fn in
            guard let ptr = fn() else { return nil }
            let cleaned = String(cString: ptr)
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .trimmingCharacters(in: CharacterSet(charactersIn: "\""))
                .lowercased()
            return cleaned == "working" ? Int32(1) : Int32(0)
        }

        let snapshot = PluginHostStateSnapshot(
            railBarStateJSON: callOneArg(railBarStateFn, contextJSON: contextJSON),
            headerAccessoryJSON: callOneArg(headerAccessoryFn, contextJSON: contextJSON),
            headerTrailingItemsJSON: callOneArg(headerTrailingItemsFn, contextJSON: contextJSON),
            steppedItemsJSON: callOneArg(steppedItemsFn, contextJSON: contextJSON),
            decomposedPolicyJSON: callOneArg(decomposedPolicyFn, contextJSON: contextJSON),
            settingsSchemaJSON: callOneArg(settingsSchemaFn, contextJSON: contextJSON),
            dynamicBarColorHex: callOneArg(dynamicBarColorFn, contextJSON: contextJSON),
            dynamicAccentColorHex: callOneArg(dynamicAccentColorFn, contextJSON: contextJSON),
            activityState: resolvedActivity,
            contextMenuItemsJSON: callOneArg(contextMenuItemsFn, contextJSON: contextJSON),
            aiActionsJSON: callOneArg(getAIActionsFn, contextJSON: contextJSON),
            handoffTargetsJSON: callOneArg(handoffTargetsFn, contextJSON: contextJSON)
        )

        guard let data = try? JSONEncoder().encode(snapshot),
              let encoded = String(data: data, encoding: .utf8) else {
            return .error(code: "encode_error", message: "Failed to encode PluginHostStateSnapshot.")
        }
        return .ok(payloadJSON: encoded)
    }

    func handleAction(
        actionId: String,
        payloadJSON: String?,
        contextJSON: String
    ) -> PluginHostResponseResult {
        guard handle != nil else {
            return .error(code: "not_loaded", message: "No plugin dylib has been loaded yet.")
        }
        lastContextJSON = contextJSON

        if let fn = onDeclarativeActionFn {
            let body = payloadJSON ?? ""
            contextJSON.withCString { ctxPtr in
                actionId.withCString { actPtr in
                    body.withCString { bodyPtr in
                        fn(ctxPtr, actPtr, bodyPtr)
                    }
                }
            }
            return .ok(payloadJSON: nil)
        }
        if let fn = onHeaderActionFn {
            contextJSON.withCString { ctxPtr in
                actionId.withCString { actPtr in
                    fn(ctxPtr, actPtr)
                }
            }
            return .ok(payloadJSON: nil)
        }
        return .ok(payloadJSON: nil)
    }

    func setSetting(key: String, value: String) -> PluginHostResponseResult {
        guard handle != nil else {
            return .error(code: "not_loaded", message: "No plugin dylib has been loaded yet.")
        }
        if let fn = onSettingChangedFn {
            lastContextJSON.withCString { ctxPtr in
                key.withCString { keyPtr in
                    value.withCString { valPtr in
                        fn(ctxPtr, keyPtr, valPtr)
                    }
                }
            }
        }
        return .ok(payloadJSON: nil)
    }

    func headerAction(actionId: String, contextJSON: String) -> PluginHostResponseResult {
        guard handle != nil else {
            return .error(code: "not_loaded", message: "No plugin dylib has been loaded yet.")
        }
        lastContextJSON = contextJSON
        if let fn = onHeaderActionFn {
            contextJSON.withCString { ctxPtr in
                actionId.withCString { actPtr in
                    fn(ctxPtr, actPtr)
                }
            }
        }
        return .ok(payloadJSON: nil)
    }

    func contextMenuAction(actionId: String, contextJSON: String) -> PluginHostResponseResult {
        guard handle != nil else {
            return .error(code: "not_loaded", message: "No plugin dylib has been loaded yet.")
        }
        lastContextJSON = contextJSON
        if let fn = onContextMenuActionFn {
            contextJSON.withCString { ctxPtr in
                actionId.withCString { actPtr in
                    fn(ctxPtr, actPtr)
                }
            }
        }
        return .ok(payloadJSON: nil)
    }

    func railBarTap(subItemId: String?, contextJSON: String) -> PluginHostResponseResult {
        guard handle != nil else {
            return .error(code: "not_loaded", message: "No plugin dylib has been loaded yet.")
        }
        lastContextJSON = contextJSON
        guard let fn = onRailBarTapWithContextFn else {
            return .ok(payloadJSON: "{\"handled\":false}")
        }
        let targetId = subItemId ?? ""
        let handled = contextJSON.withCString { ctxPtr in
            targetId.withCString { idPtr in
                fn(ctxPtr, idPtr) != 0
            }
        }
        return .ok(payloadJSON: handled ? "{\"handled\":true}" : "{\"handled\":false}")
    }

    func acknowledgeAlerts() -> PluginHostResponseResult {
        guard handle != nil else {
            return .error(code: "not_loaded", message: "No plugin dylib has been loaded yet.")
        }
        acknowledgeAllAlertsFn?()
        return .ok(payloadJSON: nil)
    }

    func deliverAIResponse(requestId: String, answer: String?, error: String?) -> PluginHostResponseResult {
        guard handle != nil else {
            return .error(code: "not_loaded", message: "No plugin dylib has been loaded yet.")
        }
        if let fn = handleAIResponseFn {
            requestId.withCString { idPtr in
                if let answer {
                    answer.withCString { ansPtr in
                        if let error {
                            error.withCString { errPtr in fn(idPtr, ansPtr, errPtr) }
                        } else {
                            fn(idPtr, ansPtr, nil)
                        }
                    }
                } else if let error {
                    error.withCString { errPtr in fn(idPtr, nil, errPtr) }
                } else {
                    fn(idPtr, nil, nil)
                }
            }
        }
        return .ok(payloadJSON: nil)
    }

    func receiveHandoff(payloadJSON: String, contextJSON: String) -> PluginHostResponseResult {
        guard handle != nil else {
            return .error(code: "not_loaded", message: "No plugin dylib has been loaded yet.")
        }
        lastContextJSON = contextJSON
        guard let fn = receiveHandoffFn else {
            return .ok(payloadJSON: "{\"handled\":false}")
        }

        // `purahReceiveHandoff(contextJSON, targetId, payloadJSON) -> Int32` accepts
        // a separate `targetId`. Support either a wrapped envelope
        // `{"targetId":"...","payload":{...}}`, a top-level `"targetId"` field on the
        // payload JSON, or a bare handoff payload (passing `""` as targetId).
        var targetId = ""
        var effectivePayloadJSON = payloadJSON
        if let data = payloadJSON.data(using: .utf8),
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let extractedTarget = obj["targetId"] as? String {
            targetId = extractedTarget
            if let nested = obj["payload"],
               JSONSerialization.isValidJSONObject(nested),
               let nestedData = try? JSONSerialization.data(withJSONObject: nested),
               let nestedStr = String(data: nestedData, encoding: .utf8) {
                effectivePayloadJSON = nestedStr
            }
        }

        let handled = contextJSON.withCString { ctxPtr in
            targetId.withCString { targetPtr in
                effectivePayloadJSON.withCString { bodyPtr in
                    fn(ctxPtr, targetPtr, bodyPtr) != 0
                }
            }
        }
        return .ok(payloadJSON: handled ? "{\"handled\":true}" : "{\"handled\":false}")
    }

    func tick(contextJSON: String) -> PluginHostResponseResult {
        guard handle != nil else {
            return .error(code: "not_loaded", message: "No plugin dylib has been loaded yet.")
        }
        lastContextJSON = contextJSON
        if let fn = onPollingTickFn {
            contextJSON.withCString { fn($0) }
        }
        return .ok(payloadJSON: nil)
    }

    func getAIContext(contextJSON: String) -> PluginHostResponseResult {
        guard handle != nil else {
            return .error(code: "not_loaded", message: "No plugin dylib has been loaded yet.")
        }
        lastContextJSON = contextJSON
        guard let fn = getAIContextFn else {
            return .ok(payloadJSON: nil)
        }
        let out = callOneArg(fn, contextJSON: contextJSON)
        return .ok(payloadJSON: out)
    }

    func executeAIAction(
        actionId: String,
        parameters: [String: String],
        contextJSON: String
    ) -> PluginHostResponseResult {
        guard handle != nil else {
            return .error(code: "not_loaded", message: "No plugin dylib has been loaded yet.")
        }
        lastContextJSON = contextJSON
        guard let fn = executeAIActionFn else {
            return .error(code: "unsupported", message: "Plugin does not export purahExecuteAIAction.")
        }
        let paramsJSON: String
        if let data = try? JSONEncoder().encode(parameters),
           let str = String(data: data, encoding: .utf8) {
            paramsJSON = str
        } else {
            paramsJSON = "{}"
        }
        let out = contextJSON.withCString { ctxPtr in
            actionId.withCString { actPtr in
                paramsJSON.withCString { paramsPtr in
                    fn(ctxPtr, actPtr, paramsPtr).map { String(cString: $0) }
                }
            }
        }
        return .ok(payloadJSON: out)
    }

    func shutdown() {
        guard !hasShutDown else { return }
        hasShutDown = true
        if isMounted {
            isMounted = false
            onUnmountFn?()
        }
        if let loadedHandle = handle {
            handle = nil
            dlclose(loadedHandle)
        }
        cleanupStaging()
    }

    private func cleanupStaging() {
        try? FileManager.default.removeItem(at: stagingDirectoryURL)
    }

    private func callOneArg(_ fn: OneArgCStringFn?, contextJSON: String) -> String? {
        guard let fn else { return nil }
        return contextJSON.withCString { fn($0).map { String(cString: $0) } }
    }

    private static func isValidExternalPluginId(_ id: String) -> Bool {
        guard !id.isEmpty, id.count <= 64, !id.contains("..") else { return false }
        let scalars = Array(id.unicodeScalars)
        guard let first = scalars.first else { return false }
        let isFirstValid = (first >= "a" && first <= "z") || (first >= "0" && first <= "9")
        guard isFirstValid else { return false }
        for scalar in scalars.dropFirst() {
            let valid = (scalar >= "a" && scalar <= "z")
                || (scalar >= "0" && scalar <= "9")
                || scalar == "."
                || scalar == "_"
                || scalar == "-"
            if !valid { return false }
        }
        return !reservedBuiltInIds.contains(id.lowercased())
    }

    private func stageImmutableCopy(of sourceURL: URL) throws -> URL {
        let sourceDigest = try sha256Hex(of: sourceURL)

        try FileManager.default.createDirectory(
            at: stagingDirectoryURL,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        let incoming = stagingDirectoryURL.appendingPathComponent("incoming-\(UUID().uuidString).tmp")
        defer { try? FileManager.default.removeItem(at: incoming) }
        try FileManager.default.copyItem(at: sourceURL, to: incoming)

        let incomingDigest = try sha256Hex(of: incoming)
        guard incomingDigest == sourceDigest else {
            throw StagingError.digestMismatch("Source dylib changed during staging copy.")
        }

        let staged = stagingDirectoryURL.appendingPathComponent("\(incomingDigest).dylib")
        if !FileManager.default.fileExists(atPath: staged.path) {
            try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: incoming.path)
            try FileManager.default.moveItem(at: incoming, to: staged)
        }

        let stagedDigest = try sha256Hex(of: staged)
        guard stagedDigest == sourceDigest else {
            try? FileManager.default.removeItem(at: staged)
            throw StagingError.digestMismatch("Staged dylib SHA-256 digest mismatch.")
        }

        try verifyCodeSignature(of: staged)
        return staged
    }

    private func verifyCodeSignature(of stagedURL: URL) throws {
        var staticCode: SecStaticCode?
        let createStatus = SecStaticCodeCreateWithPath(stagedURL as CFURL, [], &staticCode)
        guard createStatus == errSecSuccess, let code = staticCode else {
            try? FileManager.default.removeItem(at: stagedURL)
            throw StagingError.unsignedPlugin("Cannot read code signature (OSStatus \(createStatus)).")
        }
        let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures)
        let validity = SecStaticCodeCheckValidity(code, flags, nil)
        guard validity == errSecSuccess else {
            try? FileManager.default.removeItem(at: stagedURL)
            throw StagingError.unsignedPlugin("Plugin code signature is invalid or missing (OSStatus \(validity)).")
        }
    }

    private func sha256Hex(of url: URL) throws -> String {
        let fh = try FileHandle(forReadingFrom: url)
        defer { try? fh.close() }
        var hasher = SHA256()
        while let chunk = try fh.read(upToCount: 1 << 20), !chunk.isEmpty {
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

// MARK: - Main IPC Loop

signal(SIGPIPE, SIG_IGN)

private func runMainLoop() -> Int32 {
    let stdinHandle = FileHandle.standardInput
    let stdoutHandle = FileHandle.standardOutput
    let session = IsolatedDylibSession()
    defer { session.shutdown() }

    while true {
        let rawPayload: Data
        do {
            rawPayload = try PluginHostWireCodec.readNextFrame(from: stdinHandle)
        } catch PluginHostWireError.endOfStream {
            return 0
        } catch {
            let errEnvelope = PluginHostResponseEnvelope(
                id: 0,
                result: .error(code: "wire_error", message: error.localizedDescription)
            )
            if let encoded = try? PluginHostWireCodec.encodeFrame(errEnvelope) {
                try? PluginHostWireCodec.writeFrame(encoded, to: stdoutHandle)
            }
            return 1
        }

        let request: PluginHostRequestEnvelope
        do {
            request = try PluginHostWireCodec.decodeMessage(PluginHostRequestEnvelope.self, from: rawPayload)
        } catch {
            let errEnvelope = PluginHostResponseEnvelope(
                id: 0,
                result: .error(code: "decode_error", message: error.localizedDescription)
            )
            if let encoded = try? PluginHostWireCodec.encodeFrame(errEnvelope) {
                try? PluginHostWireCodec.writeFrame(encoded, to: stdoutHandle)
            }
            continue
        }

        var shouldExit = false
        let result: PluginHostResponseResult
        switch request.command {
        case .ping:
            result = .ok(payloadJSON: "{\"status\":\"pong\",\"pid\":\(getpid())}")
        case .loadDylib(let path):
            result = session.loadDylib(at: path)
        case .getManifest:
            result = session.getManifest()
        case .renderDeclarativeTree(let surface, let subItemId, let contextJSON):
            result = session.renderDeclarativeTree(
                surface: surface,
                subItemId: subItemId,
                contextJSON: contextJSON
            )
        case .handleAction(let actionId, let payloadJSON, let contextJSON):
            result = session.handleAction(
                actionId: actionId,
                payloadJSON: payloadJSON,
                contextJSON: contextJSON
            )
        case .tick(let contextJSON):
            result = session.tick(contextJSON: contextJSON)
        case .getAIContext(let contextJSON):
            result = session.getAIContext(contextJSON: contextJSON)
        case .executeAIAction(let actionId, let parameters, let contextJSON):
            result = session.executeAIAction(
                actionId: actionId,
                parameters: parameters,
                contextJSON: contextJSON
            )
        case .getStateSnapshot(let contextJSON):
            result = session.getStateSnapshot(contextJSON: contextJSON)
        case .setSetting(let key, let value):
            result = session.setSetting(key: key, value: value)
        case .headerAction(let actionId, let contextJSON):
            result = session.headerAction(actionId: actionId, contextJSON: contextJSON)
        case .contextMenuAction(let actionId, let contextJSON):
            result = session.contextMenuAction(actionId: actionId, contextJSON: contextJSON)
        case .railBarTap(let subItemId, let contextJSON):
            result = session.railBarTap(subItemId: subItemId, contextJSON: contextJSON)
        case .acknowledgeAlerts:
            result = session.acknowledgeAlerts()
        case .deliverAIResponse(let requestId, let answer, let error):
            result = session.deliverAIResponse(requestId: requestId, answer: answer, error: error)
        case .receiveHandoff(let payloadJSON, let contextJSON):
            result = session.receiveHandoff(payloadJSON: payloadJSON, contextJSON: contextJSON)
        case .shutdown:
            session.shutdown()
            result = .ok(payloadJSON: "{\"status\":\"bye\"}")
            shouldExit = true
        }

        let drainedActions = CapturedHostActionsBox.shared.drain()
        let response = PluginHostResponseEnvelope(
            id: request.id,
            result: result,
            hostActions: drainedActions.isEmpty ? nil : drainedActions
        )
        do {
            let frame = try PluginHostWireCodec.encodeFrame(response)
            try PluginHostWireCodec.writeFrame(frame, to: stdoutHandle)
        } catch {
            return 1
        }

        if shouldExit {
            return 0
        }
    }
}

exit(runMainLoop())
