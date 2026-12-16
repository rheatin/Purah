// Sources/PurahPluginHost/main.swift
// Minimal isolated out-of-process plugin host for Project Purah.
//
// Architectural invariants:
// 1. Runs in its own child process spawned by Purah.app over private stdin/stdout
//    length-prefixed JSON Pipes. Any fatal crash inside a loaded plugin `.dylib`
//    terminates ONLY this helper process — never Purah.app.
// 2. Never imports AppKit windowing, Security/Keychain, or PurahSMC/PurahSMCHelper.
//    Because it does not hold `com.rheatin.purah`'s designated SecCode identity,
//    `PurahSMCHelper` automatically rejects any XPC connection from this process.
import Foundation
import Darwin
import CryptoKit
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
    typealias VoidFn = @convention(c) () -> Void
    typealias SetBridgeFn = @convention(c) (HostActionCallback) -> Void

    private var handle: UnsafeMutableRawPointer?
    private var manifestJSON: String?

    private var renderDeclarativeTreeFn: ThreeArgOptCStringFn?
    private var renderDrawerJSONFn: OneArgCStringFn?
    private var railBarStateFn: OneArgCStringFn?
    private var headerAccessoryFn: OneArgCStringFn?
    private var headerTrailingItemsFn: OneArgCStringFn?
    private var steppedItemsFn: OneArgCStringFn?
    private var settingsSchemaFn: OneArgCStringFn?
    private var onDeclarativeActionFn: ThreeArgVoidFn?
    private var onHeaderActionFn: TwoArgVoidFn?
    private var onPollingTickFn: OneArgVoidFn?
    private var getAIContextFn: OneArgCStringFn?
    private var executeAIActionFn: ThreeArgCStringFn?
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
        } catch {
            return .error(code: "staging_failed", message: "Failed to stage dylib: \(error.localizedDescription)")
        }

        guard let loadedHandle = dlopen(stagedURL.path, RTLD_NOW | RTLD_LOCAL) else {
            let err = dlerror().map { String(cString: $0) } ?? "Unknown dlopen error"
            return .error(code: "dlopen_failed", message: err)
        }

        guard let versionSym = dlsym(loadedHandle, "purahPluginABIVersion") else {
            return .error(code: "missing_symbol", message: "Missing required symbol 'purahPluginABIVersion'.")
        }
        let versionFn = unsafeBitCast(versionSym, to: NoArgCStringFn.self)
        guard let versionPtr = versionFn() else {
            return .error(code: "invalid_abi", message: "purahPluginABIVersion returned NULL.")
        }
        let declaredABI = String(cString: versionPtr).trimmingCharacters(in: .whitespacesAndNewlines)
        guard let majorText = declaredABI.split(separator: ".").first, Int(majorText) == 1 else {
            return .error(code: "incompatible_abi", message: "Unsupported plugin ABI '\(declaredABI)'; expected major version 1.")
        }

        guard let manifestSym = dlsym(loadedHandle, "purahPluginManifestJSON") else {
            return .error(code: "missing_symbol", message: "Missing required symbol 'purahPluginManifestJSON'.")
        }
        let manifestFn = unsafeBitCast(manifestSym, to: NoArgCStringFn.self)
        guard let manifestPtr = manifestFn() else {
            return .error(code: "null_manifest", message: "purahPluginManifestJSON returned NULL.")
        }
        let manifestText = String(cString: manifestPtr)

        if let bridgeSym = dlsym(loadedHandle, "purahSetHostActionBridge") {
            let setBridge = unsafeBitCast(bridgeSym, to: SetBridgeFn.self)
            setBridge(hostBridgeDispatcher)
        }

        self.handle = loadedHandle
        self.manifestJSON = manifestText
        self.renderDeclarativeTreeFn = dlsym(loadedHandle, "purahRenderDeclarativeTreeJSON").map {
            unsafeBitCast($0, to: ThreeArgOptCStringFn.self)
        }
        self.renderDrawerJSONFn = dlsym(loadedHandle, "purahRenderDrawerJSON").map {
            unsafeBitCast($0, to: OneArgCStringFn.self)
        }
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
        self.settingsSchemaFn = dlsym(loadedHandle, "purahSettingsSchemaJSON").map {
            unsafeBitCast($0, to: OneArgCStringFn.self)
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
        self.getAIContextFn = dlsym(loadedHandle, "purahGetAIContext").map {
            unsafeBitCast($0, to: OneArgCStringFn.self)
        }
        self.executeAIActionFn = dlsym(loadedHandle, "purahExecuteAIAction").map {
            unsafeBitCast($0, to: ThreeArgCStringFn.self)
        }
        self.onMountFn = dlsym(loadedHandle, "purahOnMount").map {
            unsafeBitCast($0, to: VoidFn.self)
        }
        self.onUnmountFn = dlsym(loadedHandle, "purahOnUnmount").map {
            unsafeBitCast($0, to: VoidFn.self)
        }

        onMountFn?()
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
        let output = contextJSON.withCString { ctxPtr in
            surfaceFn(ctxPtr).map { String(cString: $0) }
        }
        return .ok(payloadJSON: output)
    }

    func handleAction(
        actionId: String,
        payloadJSON: String?,
        contextJSON: String
    ) -> PluginHostResponseResult {
        guard handle != nil else {
            return .error(code: "not_loaded", message: "No plugin dylib has been loaded yet.")
        }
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

    func tick(contextJSON: String) -> PluginHostResponseResult {
        guard handle != nil else {
            return .error(code: "not_loaded", message: "No plugin dylib has been loaded yet.")
        }
        if let fn = onPollingTickFn {
            contextJSON.withCString { fn($0) }
        }
        return .ok(payloadJSON: nil)
    }

    func getAIContext(contextJSON: String) -> PluginHostResponseResult {
        guard handle != nil else {
            return .error(code: "not_loaded", message: "No plugin dylib has been loaded yet.")
        }
        guard let fn = getAIContextFn else {
            return .ok(payloadJSON: nil)
        }
        let out = contextJSON.withCString { fn($0).map { String(cString: $0) } }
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
        onUnmountFn?()
    }

    private func stageImmutableCopy(of sourceURL: URL) throws -> URL {
        let stagingDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("purah-plugin-host-\(getpid())", isDirectory: true)
        try FileManager.default.createDirectory(
            at: stagingDir,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        let incoming = stagingDir.appendingPathComponent("incoming-\(UUID().uuidString).tmp")
        defer { try? FileManager.default.removeItem(at: incoming) }
        try FileManager.default.copyItem(at: sourceURL, to: incoming)

        let digest = try sha256Hex(of: incoming)
        let staged = stagingDir.appendingPathComponent("\(digest).dylib")
        if !FileManager.default.fileExists(atPath: staged.path) {
            try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: incoming.path)
            try FileManager.default.moveItem(at: incoming, to: staged)
        }
        return staged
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

private let stdinHandle = FileHandle.standardInput
private let stdoutHandle = FileHandle.standardOutput
private let session = IsolatedDylibSession()

while true {
    let rawPayload: Data
    do {
        rawPayload = try PluginHostWireCodec.readNextFrame(from: stdinHandle)
    } catch PluginHostWireError.endOfStream {
        session.shutdown()
        exit(0)
    } catch {
        let errEnvelope = PluginHostResponseEnvelope(
            id: 0,
            result: .error(code: "wire_error", message: error.localizedDescription)
        )
        if let encoded = try? PluginHostWireCodec.encodeFrame(errEnvelope) {
            try? PluginHostWireCodec.writeFrame(encoded, to: stdoutHandle)
        }
        session.shutdown()
        exit(1)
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
        session.shutdown()
        exit(1)
    }

    if shouldExit {
        exit(0)
    }
}
