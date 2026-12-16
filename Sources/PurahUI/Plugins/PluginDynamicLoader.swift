// Sources/PurahUI/Plugins/PluginDynamicLoader.swift
import SwiftUI
import AppKit
import Foundation
import CryptoKit
import PurahCore

public enum PluginDynamicLoadError: LocalizedError, Sendable {
    case fileNotFound(String)
    case dlopenFailed(String)
    case missingEntrySymbol(String)
    case invalidPluginType
    case compilationFailed(String)
    /// The dylib declares an ABI the host cannot speak.
    case incompatibleABI(found: String, expected: String)
    /// The dylib or its container is not signed, or the signature is invalid.
    case unsignedPlugin(String)
    /// A plugin with this id is already registered.
    case duplicatePluginId(String)
    /// The current process already mapped this path; `dlopen` would return the
    /// cached image rather than the rebuilt dylib.
    case restartRequired(String)
    case invalidPluginId(String)
    /// A C entry point returned NULL.
    case nullEntryPoint(String)
    /// Pre-execution user consent is required before compiling or loading native code.
    case consentRequired(String)

    public var errorDescription: String? {
        switch self {
        case .fileNotFound(let path):
            return "Dynamic library not found at: \(path)"
        case .dlopenFailed(let msg):
            return "Failed to load dynamic library: \(msg)"
        case .missingEntrySymbol(let sym):
            return "Missing required plugin entry point symbol '\(sym)'."
        case .invalidPluginType:
            return "Exported plugin instance or manifest JSON is invalid."
        case .compilationFailed(let log):
            return "Swift Package compilation failed:\n\(log)"
        case .incompatibleABI(let found, let expected):
            return "Plugin targets ABI \(found) but this version of Purah speaks \(expected)."
        case .unsignedPlugin(let detail):
            return "Plugin is not signed: \(detail)"
        case .duplicatePluginId(let id):
            return "A plugin with id '\(id)' is already loaded."
        case .restartRequired(let path):
            return "Purah already loaded \(path) in this process. Rebuild the plugin, quit Purah, and launch it again to load the new image."
        case .invalidPluginId(let id):
            return "Plugin id '\(id)' is invalid."
        case .nullEntryPoint(let symbol):
            return "Plugin entry point '\(symbol)' returned null."
        case .consentRequired(let artifact):
            return "Explicit user security consent is required before compiling or loading '\(artifact)'."
        }
    }
}

public struct PendingExternalPluginLoad: Codable, Equatable, Sendable {
    public let dylibPath: String
    public let packagePath: String?

    public init(dylibPath: String, packagePath: String? = nil) {
        self.dylibPath = dylibPath
        self.packagePath = packagePath
    }
}

// MARK: - Dynamic Plugin Loader Service
@MainActor
public final class PluginDynamicLoader {
    public static let shared = PluginDynamicLoader()

    /// Store each external plugin was last rendered against.
    ///
    /// There is deliberately no global fallback. A dylib runs in-process, so
    /// the plugin id it sends through the action bridge is attacker-controlled
    /// input, not a capability. Routing an unknown id to "whatever store was
    /// registered last" let one plugin drive another pod on another screen.
    /// An unbound id is now a no-op.
    private var pluginStores: [String: WeakStore] = [:]

    private struct WeakStore {
        weak var value: PurahWorkspaceStore?
    }

    private struct WeakDynamicPlugin {
        weak var value: DynamicABIPodPlugin?
    }

    private var loadedHandles: [String: UnsafeMutableRawPointer] = [:]
    private var loadedDylibPaths: [String: String] = [:]
    private var stagedDylibPaths: [String: String] = [:]
    private var stagedDylibSHAs: [String: String] = [:]
    private var loadedPlugins: [String: WeakDynamicPlugin] = [:]
    private var activeExternalAlertIds: [String: Set<String>] = [:]
    /// `unloadPlugin` deliberately keeps images mapped. Track their canonical
    /// paths so a second `dlopen` cannot silently return that cached image.
    private var residentDylibPaths: Set<String> = []

    /// Persisted `pluginId → dylib path` for plugins loaded through
    /// `Dev: Load Package...`. Without this the plugin existed only for the
    /// current process: the next launch had no implementation for its pod and
    /// `pruneOrphanedPods` deleted the user's layout as if the plugin had been
    /// uninstalled.
    private var installedDylibPaths: [String: String] = [:]
    private var installedPackagePaths: [String: String] = [:]
    private let installedPathsKey = "purah.dynamicPluginPaths"
    private let installedPackagePathsKey = "purah.dynamicPluginPackagePaths"
    private let pendingLoadKey = "purah.pendingDynamicPluginLoad"
    private let userDefaults: UserDefaults
    private let stagingDirectory: URL?
    var hardwareControlPermissionManager: PermissionManager = .shared
    var hardwareControlHandler: (@MainActor (PurahABIHardwareControlRequest) async -> Void)?
    var capabilityRequestHandler: (@MainActor (String, PluginPermission) async -> Bool)?

    /// Last stepped items each dynamic plugin reported. The layout engine needs
    /// a sub-item count before any context exists, so the render pass caches
    /// what it learned here.
    private var steppedItemCache: [String: [PurahPluginSubItem]] = [:]

    /// Production uses `shared` and standard defaults. Tests inject an
    /// isolated domain (and optional staging directory) so persistence and
    /// staged binaries stay strictly isolated.
    public init(userDefaults: UserDefaults = .standard, stagingDirectory: URL? = nil) {
        self.userDefaults = userDefaults
        self.stagingDirectory = stagingDirectory
        installedDylibPaths = userDefaults.dictionary(forKey: installedPathsKey) as? [String: String] ?? [:]
        installedPackagePaths = userDefaults.dictionary(forKey: installedPackagePathsKey) as? [String: String] ?? [:]
    }

    // MARK: - Installation persistence

    /// Records a loaded plugin so it can be re-registered at next launch.
    public func rememberInstalled(path: String, packagePath: String? = nil, for id: String) {
        installedDylibPaths[id] = path
        userDefaults.set(installedDylibPaths, forKey: installedPathsKey)
        if let packagePath {
            installedPackagePaths[id] = packagePath
            userDefaults.set(installedPackagePaths, forKey: installedPackagePathsKey)
        }
    }

    public func installedPackagePath(for id: String) -> String? {
        installedPackagePaths[id]
    }

    public func forgetInstalled(id: String) {
        installedDylibPaths.removeValue(forKey: id)
        userDefaults.set(installedDylibPaths, forKey: installedPathsKey)
        installedPackagePaths.removeValue(forKey: id)
        userDefaults.set(installedPackagePaths, forKey: installedPackagePathsKey)
    }

    public func forgetInstalled(pluginId: String) {
        forgetInstalled(id: pluginId)
    }

    public var installedPluginPaths: [String: String] { installedDylibPaths }

    /// Queues a rebuilt `.dylib` (and optional package directory) to be loaded
    /// automatically on the next launch after a restart replaces the resident image.
    public func schedulePendingLoadOnNextLaunch(dylibPath: String, packagePath: String? = nil) {
        let pending = PendingExternalPluginLoad(dylibPath: dylibPath, packagePath: packagePath)
        if let data = try? JSONEncoder().encode(pending) {
            userDefaults.set(data, forKey: pendingLoadKey)
        }
    }

    /// Consumes and clears any pending post-restart plugin load so a broken dylib
    /// can never trap Purah in a relaunch/load loop.
    public func consumePendingLoadOnNextLaunch() -> PendingExternalPluginLoad? {
        guard let data = userDefaults.data(forKey: pendingLoadKey) else { return nil }
        userDefaults.removeObject(forKey: pendingLoadKey)
        return try? JSONDecoder().decode(PendingExternalPluginLoad.self, from: data)
    }

    /// Shell script that waits briefly for the current PID to release the single-instance
    /// lock, then relaunches the app bundle cleanly.
    public static func relaunchShellScript(pid: Int32, bundlePath: String) -> String {
        let escaped = bundlePath.replacingOccurrences(of: "'", with: "'\\''")
        return """
        pid=\(pid)
        i=0
        while kill -0 "$pid" 2>/dev/null && [ "$i" -lt 80 ]; do
            sleep 0.05
            i=$((i + 1))
        done
        open '\(escaped)'
        """
    }

    /// Gracefully terminates the running Purah process and relaunches it once the
    /// current PID exits so freshly rebuilt external `.dylib` images load cleanly.
    public static func relaunchApplication(bundleURL: URL = Bundle.main.bundleURL) {
        let script = relaunchShellScript(
            pid: ProcessInfo.processInfo.processIdentifier,
            bundlePath: bundleURL.path
        )
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/sh")
        proc.arguments = ["-c", script]
        proc.standardInput = FileHandle.nullDevice
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        do {
            try proc.run()
            NSApp.terminate(nil)
        } catch {
            DiagnosticLogger.shared.warn("Plugin", "Failed to schedule relaunch: \(error.localizedDescription)")
        }
    }

    /// Re-loads every persisted external plugin and re-registers it.
    ///
    /// Runs after `PluginRegistry.bindStore`, so the registry already knows
    /// which plugins are built-ins; the pods these plugins own are then
    /// restored rather than pruned. A path that no longer exists (or a dylib
    /// that no longer loads) is forgotten instead of retried forever — the
    /// orphan prune will clean up its pod, which is the correct outcome for a
    /// plugin the developer deleted.
    public func restoreInstalledPlugins(into store: PurahWorkspaceStore) {
        let pendingLoad = consumePendingLoadOnNextLaunch()
        guard !installedDylibPaths.isEmpty || pendingLoad != nil else { return }
        var didRestore = false

        for (pluginId, path) in installedDylibPaths {
            guard FileManager.default.fileExists(atPath: path) else {
                DiagnosticLogger.shared.warn("Plugin", "External plugin path gone, forgetting: \(path)")
                installedDylibPaths.removeValue(forKey: pluginId)
                installedPackagePaths.removeValue(forKey: pluginId)
                continue
            }
            do {
                let plugin = try loadPlugin(from: URL(fileURLWithPath: path))
                PluginRegistry.shared.register(plugin, store: store)
                if !store.marketManager.isInstalled(id: plugin.manifest.id) {
                    store.marketManager.install(id: plugin.manifest.id)
                }
                didRestore = true
                DiagnosticLogger.shared.info("Plugin", "Restored external plugin: \(plugin.manifest.id)")
            } catch {
                // Keep the entry: a compile error or a temporary lock should
                // not silently uninstall the developer's plugin. The pod is
                // pruned this launch and comes back when the build is fixed.
                DiagnosticLogger.shared.warn("Plugin", "External plugin failed to restore: \(pluginId) — \(error.localizedDescription)")
                PluginDiagnosticConsole.shared.record(
                    pluginId: pluginId,
                    level: .error,
                    source: "loader",
                    message: "Failed to restore plugin at '\(path)': \(error.localizedDescription)"
                )
            }
        }

        if let pendingLoad, FileManager.default.fileExists(atPath: pendingLoad.dylibPath) {
            let pendingCanonical = URL(fileURLWithPath: pendingLoad.dylibPath).resolvingSymlinksInPath().path
            let alreadyRestored = loadedDylibPaths.values.contains {
                URL(fileURLWithPath: $0).resolvingSymlinksInPath().path == pendingCanonical
            }
            if !alreadyRestored {
                do {
                    let plugin = try loadPlugin(from: URL(fileURLWithPath: pendingLoad.dylibPath))
                    rememberInstalled(
                        path: pendingLoad.dylibPath,
                        packagePath: pendingLoad.packagePath,
                        for: plugin.manifest.id
                    )
                    PluginRegistry.shared.register(plugin, store: store)
                    if !store.marketManager.isInstalled(id: plugin.manifest.id) {
                        store.marketManager.install(id: plugin.manifest.id)
                    }
                    didRestore = true
                    DiagnosticLogger.shared.info("Plugin", "Loaded pending post-restart plugin: \(plugin.manifest.id)")
                } catch {
                    DiagnosticLogger.shared.warn("Plugin", "Pending post-restart plugin failed to load: \(pendingLoad.dylibPath) — \(error.localizedDescription)")
                }
            }
        }

        userDefaults.set(installedDylibPaths, forKey: installedPathsKey)
        userDefaults.set(installedPackagePaths, forKey: installedPackagePathsKey)

        if didRestore {
            // A restored pod may be missing from the saved layout (first launch
            // after loading a dylib that was never laid out).
            for id in installedDylibPaths.keys
            where !store.pods.contains(where: { $0.id == id }) {
                if let manifest = PluginRegistry.shared.manifest(for: id) {
                    store.pods.append(manifest.makeDefaultSlotPod(isEnabled: true))
                }
            }
            store.invalidateLayoutCache()
            store.savePersistentState()
            store.onWindowsRebuildNeeded?()
        }
    }

    public func cacheSteppedItems(_ items: [PurahPluginSubItem], for pluginId: String) {
        steppedItemCache[pluginId] = items
    }

    public func cachedSteppedItems(for pluginId: String) -> [PurahPluginSubItem] {
        steppedItemCache[pluginId] ?? []
    }

    public func registerStore(_ store: PurahWorkspaceStore, for pluginId: String) {
        self.pluginStores[pluginId] = WeakStore(value: store)
    }

    public func store(for pluginId: String) -> PurahWorkspaceStore? {
        pluginStores[pluginId]?.value
    }

    public func clearTrackedExternalAlerts(for pluginId: String) {
        activeExternalAlertIds.removeValue(forKey: pluginId)
    }

    private func resolvedDynamicPlugin(for pluginId: String) -> DynamicABIPodPlugin? {
        (PluginRegistry.shared.plugin(for: pluginId) as? DynamicABIPodPlugin)
            ?? loadedPlugins[pluginId]?.value
    }

    private func resolvedManifest(for pluginId: String) -> PurahPluginManifest? {
        PluginRegistry.shared.manifest(for: pluginId)
            ?? loadedPlugins[pluginId]?.value?.manifest
    }

    /// Whether this id belongs to a plugin this process actually loaded.
    ///
    /// The action bridge receives the plugin id from inside the dylib, so it
    /// is caller-supplied. Refusing ids the host never loaded stops a plugin
    /// from inventing a pod, and from reaching a built-in that has no dylib
    /// behind it.
    public func isLoadedPlugin(_ pluginId: String) -> Bool {
        if loadedHandles[pluginId] != nil { return true }
        #if DEBUG
        return testingLoadedIds.contains(pluginId)
        #else
        return false
        #endif
    }

    #if DEBUG
    private var testingLoadedIds: Set<String> = []

    /// Marks an id as loaded for bridge-routing tests.
    ///
    /// Production only reaches the action bridge through `loadPlugin`, which
    /// records a real handle. A test that exercises routing without compiling
    /// a dylib needs the same precondition without a fake handle, so this hook
    /// is compiled out of release builds.
    func markLoadedForTesting(id: String) {
        testingLoadedIds.insert(id)
    }

    func unmarkLoadedForTesting(id: String) {
        testingLoadedIds.remove(id)
        activeExternalAlertIds.removeValue(forKey: id)
        loadedPlugins.removeValue(forKey: id)
    }
    #endif

    private func ownsSubItem(_ itemId: String, for pluginId: String, store: PurahWorkspaceStore) -> Bool {
        if itemId == pluginId { return true }
        if itemId == PurahPluginSubItem.moreItemsID(forPod: pluginId) { return true }
        if steppedItemCache[pluginId]?.contains(where: { $0.id == itemId }) == true {
            return true
        }
        if resolvedDynamicPlugin(for: pluginId)?.ownsSubItemId(itemId, store: store) == true {
            return true
        }
        if itemId.hasPrefix("\(pluginId)-"),
           !store.pods.contains(where: { $0.id == itemId }) {
            return true
        }
        return false
    }

    public func handleExternalPluginAction(pluginId: String, action: String, payload: String?) {
        guard isLoadedPlugin(pluginId) else {
            DiagnosticLogger.shared.warn(
                "Plugin",
                "Rejected host action '\(action)' for unloaded plugin id '\(pluginId)'."
            )
            PluginDiagnosticConsole.shared.record(
                pluginId: pluginId,
                level: .warning,
                source: "hostBridge",
                message: "Rejected host action '\(action)' for unloaded plugin id '\(pluginId)'."
            )
            return
        }
        guard let store = store(for: pluginId) else { return }
        switch action {
        case "expand":
            let targetItemId = payload?.trimmingCharacters(in: .whitespacesAndNewlines)
            if let targetItemId, !targetItemId.isEmpty {
                guard ownsSubItem(targetItemId, for: pluginId, store: store) else {
                    PluginDiagnosticConsole.shared.record(
                        pluginId: pluginId,
                        level: .warning,
                        source: "hostBridge",
                        message: "Rejected expand for unowned sub-item '\(targetItemId)'."
                    )
                    return
                }
                store.activateDrawer(podId: pluginId, itemId: targetItemId)
            } else {
                store.activateDrawer(podId: pluginId, itemId: nil)
            }
        case "dismiss":
            let targetItemId = payload?.trimmingCharacters(in: .whitespacesAndNewlines)
            if let targetItemId, !targetItemId.isEmpty {
                guard ownsSubItem(targetItemId, for: pluginId, store: store) else {
                    PluginDiagnosticConsole.shared.record(
                        pluginId: pluginId,
                        level: .warning,
                        source: "hostBridge",
                        message: "Rejected dismiss for unowned sub-item '\(targetItemId)'."
                    )
                    return
                }
                if !store.isItemPinned(id: targetItemId) {
                    if store.activeDrawerItemId == targetItemId {
                        store.activeDrawerItemId = nil
                    }
                    if store.activeDrawerItemId == nil {
                        if store.activeDrawerPodId == pluginId {
                            store.activeDrawerPodId = nil
                        }
                        if store.activePodId == pluginId {
                            store.activePodId = nil
                        }
                        if store.hoveredPodId == pluginId {
                            store.hoveredPodId = nil
                        }
                    }
                    store.onDismissPreviewPanel?()
                    store.activePreviewScreenFrame = nil
                    store.activeDropdownScreenFrame = nil
                    store.invalidateLayoutCache()
                }
            } else if !store.isItemPinned(id: pluginId) {
                if store.activeDrawerItemId == pluginId {
                    store.activeDrawerItemId = nil
                }
                if store.activeDrawerPodId == pluginId {
                    store.activeDrawerPodId = nil
                }
                if store.activePodId == pluginId {
                    store.activePodId = nil
                }
                if store.hoveredPodId == pluginId {
                    store.hoveredPodId = nil
                }
                store.onDismissPreviewPanel?()
                store.activePreviewScreenFrame = nil
                store.activeDropdownScreenFrame = nil
                store.invalidateLayoutCache()
            }
        case "togglePin":
            let targetItemId = payload?.trimmingCharacters(in: .whitespacesAndNewlines)
            if let targetItemId, !targetItemId.isEmpty {
                guard ownsSubItem(targetItemId, for: pluginId, store: store) else {
                    PluginDiagnosticConsole.shared.record(
                        pluginId: pluginId,
                        level: .warning,
                        source: "hostBridge",
                        message: "Rejected togglePin for unowned sub-item '\(targetItemId)'."
                    )
                    return
                }
                store.togglePinItem(id: targetItemId)
            } else {
                store.togglePin(for: pluginId)
            }
        case "showToast":
            store.onToast?(payload ?? "", "sparkles")
        case "showWarning":
            store.onCapacityWarningToast?(payload ?? "")
        case "openSettings":
            store.openPluginSettings(id: pluginId)
        case "performHaptic":
            let hapticType: PurahHapticType = (payload == "levelChange") ? .levelChange : .alignment
            SensoryFeedbackService.shared.performControlHapticIfEnabled(hapticType)
        case "playSound":
            handlePlaySound(pluginId: pluginId, payload: payload, store: store)
        case "requestCapability":
            handleRequestCapability(pluginId: pluginId, payload: payload)
        case "requestLayoutRecalculation":
            store.recalculateLayout()
        case "refresh":
            resolvedDynamicPlugin(for: pluginId)?.bumpRenderRevision()
        case "setAlert":
            handleSetAlert(pluginId: pluginId, payload: payload, store: store)
        case "clearAlert":
            handleClearAlert(pluginId: pluginId, payload: payload, store: store)
        case "showContextMenu":
            showExternalContextMenu(pluginId: pluginId, payload: payload, store: store)
        case "setDecomposed":
            // Lets a plugin's own settings page offer the same bar ↔ chips
            // switch the Sculptor dock offers. The host owns persistence.
            let wantsChips = (payload == "true" || payload == "1")
            store.togglePodDecomposedIfNeeded(podId: pluginId, decomposed: wantsChips)
        case "askAI":
            answerAIRequest(pluginId: pluginId, payload: payload)
        case "handoff_send":
            guard let payload,
                  let data = payload.data(using: .utf8),
                  let envelope = try? JSONDecoder().decode(PurahHandoffSendEnvelope.self, from: data) else {
                PluginDiagnosticConsole.shared.record(
                    pluginId: pluginId,
                    level: .error,
                    source: "hostBridge",
                    message: "Failed to decode handoff_send payload JSON."
                )
                return
            }
            _ = PurahHandoffRouter.deliver(
                envelope.payload,
                from: pluginId,
                toPluginId: envelope.targetPluginId,
                targetId: envelope.targetId,
                isUserInitiated: false,
                store: store
            )
        case "setHardwareControl":
            handleSetHardwareControl(pluginId: pluginId, payload: payload)
        default:
            PluginDiagnosticConsole.shared.record(
                pluginId: pluginId,
                level: .warning,
                source: "hostBridge",
                message: "Ignored unsupported host bridge action '\(action)'."
            )
        }
    }

    private func handlePlaySound(pluginId: String, payload: String?, store: PurahWorkspaceStore) {
        let trimmed = payload?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let targetSound: ToastNotificationSound
        if trimmed.isEmpty {
            targetSound = store.resolvedAlertSound(forPodId: pluginId)
        } else if let matched = ToastNotificationSound.allCases.first(where: {
            $0.rawValue.caseInsensitiveCompare(trimmed) == .orderedSame
        }) {
            targetSound = matched
        } else {
            PluginDiagnosticConsole.shared.record(
                pluginId: pluginId,
                level: .warning,
                source: "hostBridge",
                message: "Unknown sound '\(trimmed)'; falling back to pod alert sound."
            )
            targetSound = store.resolvedAlertSound(forPodId: pluginId)
        }
        _ = SensoryFeedbackService.shared.playToastSound(targetSound, enabled: store.isToastSoundEnabled)
    }

    private static func resolveRequestedPermission(from payload: String?) -> PluginPermission? {
        guard let payload else { return nil }
        let trimmed = payload.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let rawCandidate: String
        if trimmed.hasPrefix("{"),
           let data = trimmed.data(using: .utf8),
           let dict = try? JSONDecoder().decode([String: String].self, from: data),
           let field = dict["permission"] ?? dict["capability"] {
            rawCandidate = field.trimmingCharacters(in: .whitespacesAndNewlines)
        } else {
            rawCandidate = trimmed
        }

        if let exact = PluginPermission(rawValue: rawCandidate) {
            return exact
        }
        if let caseInsensitive = PluginPermission.allCases.first(where: {
            $0.rawValue.caseInsensitiveCompare(rawCandidate) == .orderedSame
        }) {
            return caseInsensitive
        }
        let compact = rawCandidate
            .lowercased()
            .replacingOccurrences(of: "_", with: "")
            .replacingOccurrences(of: "-", with: "")
            .replacingOccurrences(of: " ", with: "")
        switch compact {
        case "calendar": return .calendar
        case "reminders": return .reminders
        case "applemusic", "music": return .appleMusic
        case "microphone", "audio", "mic": return .microphone
        case "pasteboard", "clipboard": return .pasteboard
        case "machtelemetry", "systemtelemetry", "telemetry": return .machTelemetry
        case "shellexecution", "shell": return .shellExecution
        case "filesystem", "files": return .fileSystem
        case "hardwarecontrol", "smc": return .hardwareControl
        default: return nil
        }
    }

    private func handleRequestCapability(pluginId: String, payload: String?) {
        guard let permission = Self.resolveRequestedPermission(from: payload) else {
            let desc = payload ?? "<nil>"
            DiagnosticLogger.shared.warn(
                "Plugin",
                "Rejected requestCapability for '\(pluginId)': unrecognized permission '\(desc)'."
            )
            PluginDiagnosticConsole.shared.record(
                pluginId: pluginId,
                level: .warning,
                source: "hostBridge",
                message: "Rejected requestCapability: unrecognized permission '\(desc)'."
            )
            return
        }

        let declared = resolvedManifest(for: pluginId)?.permissions ?? []
        guard declared.contains(permission) else {
            DiagnosticLogger.shared.warn(
                "Plugin",
                "Rejected requestCapability '\(permission.rawValue)' for '\(pluginId)': not declared in manifest.permissions."
            )
            PluginDiagnosticConsole.shared.record(
                pluginId: pluginId,
                level: .warning,
                source: "hostBridge",
                message: "Rejected requestCapability '\(permission.rawValue)': not declared in manifest.permissions."
            )
            return
        }

        let customHandler = capabilityRequestHandler
        let permissionManager = hardwareControlPermissionManager
        Task { @MainActor [weak self] in
            let granted: Bool
            if let customHandler {
                granted = await customHandler(pluginId, permission)
            } else {
                granted = await permissionManager.requestAccess(for: permission)
            }
            PluginDiagnosticConsole.shared.record(
                pluginId: pluginId,
                level: granted ? .info : .warning,
                source: "hostBridge",
                message: "Capability request '\(permission.rawValue)' completed (granted=\(granted))."
            )
            self?.resolvedDynamicPlugin(for: pluginId)?.bumpRenderRevision()
        }
    }

    private func handleSetHardwareControl(pluginId: String, payload: String?) {
        let declared = resolvedManifest(for: pluginId)?.permissions ?? []
        do {
            try hardwareControlPermissionManager.enforceCapability(
                pluginId: pluginId,
                permission: .hardwareControl,
                declaredIn: declared
            )
        } catch {
            DiagnosticLogger.shared.warn(
                "Plugin",
                "Rejected setHardwareControl for '\(pluginId)': \(error.localizedDescription)"
            )
            PluginDiagnosticConsole.shared.record(
                pluginId: pluginId,
                level: .warning,
                source: "hostBridge",
                message: "Rejected setHardwareControl: \(error.localizedDescription)"
            )
            return
        }
        guard let request = PurahABIHardwareControlRequest.decode(payload) else {
            PluginDiagnosticConsole.shared.record(
                pluginId: pluginId,
                level: .error,
                source: "hostBridge",
                message: "Failed to decode setHardwareControl JSON payload."
            )
            return
        }
        if let customHandler = hardwareControlHandler {
            Task { @MainActor in
                await customHandler(request)
            }
            return
        }
        Task { @MainActor in
            if request.restoreAllDefaults == true {
                _ = await HardwareControlService.shared.restoreAllDefaults()
                return
            }
            if let chargeMode = request.chargeMode {
                _ = await HardwareControlService.shared.setChargeMode(chargeMode)
            }
            if let fanMode = request.fanMode {
                _ = await HardwareControlService.shared.setFanMode(fanMode)
            }
        }
    }

    private func handleSetAlert(pluginId: String, payload: String?, store: PurahWorkspaceStore) {
        guard let manifest = resolvedManifest(for: pluginId), manifest.supportsAlerts else {
            return
        }
        let alertPayload = PurahABIAlertPayload.decode(payload)
        let alertKey = (alertPayload?.id?.isEmpty == false) ? alertPayload!.id! : pluginId
        activeExternalAlertIds[pluginId, default: []].insert(alertKey)
        if alertKey != pluginId {
            store.resetAlertAcknowledgment(id: alertKey)
        }
        store.setPluginAlert(id: pluginId, isAlerting: true)
        if let message = alertPayload?.composedMessage {
            store.deliverAlert(
                forPodId: pluginId,
                id: pluginId,
                message: message,
                icon: manifest.systemIcon
            )
        }
    }

    private func handleClearAlert(pluginId: String, payload: String?, store: PurahWorkspaceStore) {
        let alertPayload = PurahABIAlertPayload.decode(payload)
        if let specificId = alertPayload?.id, !specificId.isEmpty, specificId != pluginId {
            activeExternalAlertIds[pluginId]?.remove(specificId)
            store.acknowledgeAlert(id: specificId)
            if activeExternalAlertIds[pluginId]?.isEmpty ?? true {
                activeExternalAlertIds.removeValue(forKey: pluginId)
                store.setPluginAlert(id: pluginId, isAlerting: false)
                store.acknowledgeAllAlerts(forPodId: pluginId)
            }
        } else {
            activeExternalAlertIds.removeValue(forKey: pluginId)
            store.setPluginAlert(id: pluginId, isAlerting: false)
            store.acknowledgeAllAlerts(forPodId: pluginId)
        }
    }

    private func showExternalContextMenu(
        pluginId: String,
        payload: String?,
        store: PurahWorkspaceStore
    ) {
        guard let payload,
              let data = payload.data(using: .utf8),
              let request = try? JSONDecoder().decode(PurahABIShowContextMenuRequest.self, from: data),
              !request.items.isEmpty else {
            PluginDiagnosticConsole.shared.record(
                pluginId: pluginId,
                level: .error,
                source: "hostBridge",
                message: "Failed to decode showContextMenu payload JSON."
            )
            return
        }
        let plugin = resolvedDynamicPlugin(for: pluginId)
        let entries: [PurahDropdownEntry] = request.items.enumerated().compactMap { index, item in
            if item.isSeparator == true {
                let sepId = item.id.isEmpty ? "sep-\(index)" : item.id
                return .separator(sepId)
            }
            guard !item.id.isEmpty, !item.title.isEmpty else { return nil }
            return .item(PurahDropdownItem(
                id: item.id,
                title: item.title,
                systemImage: item.systemImage,
                isDestructive: item.isDestructive ?? false,
                showsCheckmark: false,
                action: { [weak plugin, weak store] in
                    MainActor.assumeIsolated {
                        guard let plugin, let store else { return }
                        plugin.invokeContextMenuAction(actionId: item.id, store: store)
                    }
                }
            ))
        }
        guard !entries.isEmpty else { return }
        let screenPoint: NSPoint
        if let x = request.x, let y = request.y, x.isFinite, y.isFinite {
            screenPoint = NSPoint(x: x, y: y)
        } else {
            screenPoint = NSEvent.mouseLocation
        }
        let colorScheme: ColorScheme = PurahABIContextPayload.resolvedIsDark() ? .dark : .light
        PurahContextMenuController.shared.show(
            entries: entries,
            at: screenPoint,
            store: store,
            colorScheme: colorScheme
        )
    }

    /// One `askAI` bridge call in, one `purahHandleAIResponse` call out.
    ///
    /// The manifest is the only gate: a plugin that did not declare
    /// `"usesAI": true` gets an error reply, not an answer, so third-party
    /// code cannot spend the person's API credits unannounced. The person's
    /// own provider, credentials and on-device preference still decide where
    /// the text goes — a plugin cannot route around them through this seam.
    private func answerAIRequest(pluginId: String, payload: String?) {
        guard let payload,
              let data = payload.data(using: .utf8),
              let request = try? JSONDecoder().decode(PurahABIAIRequest.self, from: data),
              !request.id.isEmpty,
              let plugin = PluginRegistry.shared.plugin(for: pluginId) as? DynamicABIPodPlugin
        else { return }

        guard plugin.manifest.usesAI else {
            plugin.deliverAIResponse(
                requestId: request.id,
                answer: nil,
                error: "\(plugin.manifest.displayName) did not declare AI use in its manifest."
            )
            return
        }

        Task { @MainActor in
            do {
                let answer = try await PurahAIService.ask(
                    request.prompt,
                    system: request.system,
                    privacy: request.privacyMode
                )
                plugin.deliverAIResponse(requestId: request.id, answer: answer, error: nil)
            } catch {
                plugin.deliverAIResponse(
                    requestId: request.id,
                    answer: nil,
                    error: error.localizedDescription
                )
            }
        }
    }

    /// Inspects static metadata alongside a `.dylib` WITHOUT staging or `dlopen`.
    public static func inspectStaticReviewRequest(forDylibAt dylibURL: URL) -> ExternalExecutionReviewRequest {
        ExternalExecutionPreConsentInspector.inspectPluginDylib(at: dylibURL)
    }

    /// Presents a pre-execution consent gate from static metadata BEFORE
    /// staging, signature checking, or `dlopen`-ing an external `.dylib`.
    public func loadPluginWithConsent(
        from dylibURL: URL,
        symbol: String = "createPlugin",
        requestConsent: (@MainActor (ExternalExecutionReviewRequest) async -> Bool)? = nil
    ) async throws -> any PurahPodPlugin {
        let review = Self.inspectStaticReviewRequest(forDylibAt: dylibURL)
        let approved: Bool
        if let requestConsent {
            approved = await requestConsent(review)
        } else {
            approved = await ExternalPluginWorkflowCoordinator.presentModalSecurityConfirmation(for: review)
        }
        guard approved else {
            throw PluginDynamicLoadError.consentRequired(dylibURL.lastPathComponent)
        }
        return try loadPlugin(from: dylibURL, symbol: symbol)
    }

    /// Dynamically loads a compiled .dylib into the running process and resolves its PurahPodPlugin instance.
    ///
    /// Stages the binary into an immutable SHA-256-keyed `0o444` copy inside an
    /// owner-only (`0o700`) staging directory BEFORE signature validation and
    /// `dlopen`, eliminating TOCTOU swap races between `verifySignature` and `dlopen`.
    public func loadPlugin(from dylibURL: URL, symbol: String = "createPlugin") throws -> any PurahPodPlugin {
        let path = dylibURL.path
        guard FileManager.default.fileExists(atPath: path) else {
            throw PluginDynamicLoadError.fileNotFound(path)
        }
        let canonicalPath = URL(fileURLWithPath: path)
            .resolvingSymlinksInPath()
            .standardizedFileURL
            .path
        guard !residentDylibPaths.contains(canonicalPath) else {
            throw PluginDynamicLoadError.restartRequired(canonicalPath)
        }

        // Stage into an immutable SHA-256-keyed read-only (`0o444`) copy BEFORE
        // verifying the code signature or calling `dlopen`. Both `verifySignature`
        // and `dlopen` operate strictly on the staged copy so a concurrent writer
        // modifying `dylibURL` cannot swap the binary after signature verification.
        let staged = try stageDylib(at: dylibURL)
        try verifySignature(of: staged.url)

        // `RTLD_LOCAL` matches the theme loader. A plugin has no reason to
        // publish symbols into the host's global namespace, and doing so let
        // one plugin interpose another plugin's or the app's symbols.
        guard let handle = dlopen(staged.url.path, RTLD_NOW | RTLD_LOCAL) else {
            let errorMsg = dlerror().map { String(cString: $0) } ?? "Unknown dlopen error"
            throw PluginDynamicLoadError.dlopenFailed(errorMsg)
        }
        residentDylibPaths.insert(canonicalPath)

        try verifyABIVersion(handle: handle, path: path)

        // Zero-dependency C-ABI bridge (`purahPluginManifestJSON` + `purahCreateDrawerViewWithContext`)
        guard let manifestSym = dlsym(handle, PurahPluginABI.manifestSymbol) else {
            throw PluginDynamicLoadError.missingEntrySymbol(PurahPluginABI.manifestSymbol)
        }
        typealias ManifestFunc = @convention(c) () -> UnsafePointer<CChar>?
        let manifestFn = unsafeBitCast(manifestSym, to: ManifestFunc.self)
        guard let cString = manifestFn() else {
            throw PluginDynamicLoadError.nullEntryPoint(PurahPluginABI.manifestSymbol)
        }
        let jsonString = String(cString: cString)
        guard let jsonData = jsonString.data(using: .utf8),
              let manifest = try? JSONDecoder().decode(PurahPluginManifest.self, from: jsonData) else {
            throw PluginDynamicLoadError.invalidPluginType
        }
        guard PurahPluginFileStorage.isValidPluginId(manifest.id) else {
            throw PluginDynamicLoadError.invalidPluginId(manifest.id)
        }
        guard !PurahPluginFileStorage.isReservedBuiltInId(manifest.id) else {
            throw PluginDynamicLoadError.invalidPluginId(manifest.id)
        }
        try rejectDuplicate(id: manifest.id, path: path)

        if let bridgeSym = dlsym(handle, PurahPluginABISymbols.hostActionBridge) {
            typealias SetBridgeFunc = @convention(c) (PurahABIHostActionCallback) -> Void
            let setBridgeFn = unsafeBitCast(bridgeSym, to: SetBridgeFunc.self)
            setBridgeFn(purahHostActionBridgeDispatcher)
        }

        typealias ContextViewFunc = @convention(c) (UnsafePointer<CChar>) -> UnsafeMutableRawPointer
        typealias VoidFunc = @convention(c) () -> Void

        guard let drawerViewSym = dlsym(handle, PurahPluginABISymbols.createDrawerViewWithContext) else {
            throw PluginDynamicLoadError.missingEntrySymbol(PurahPluginABISymbols.createDrawerViewWithContext)
        }
        let drawerViewWithContextFn = unsafeBitCast(drawerViewSym, to: ContextViewFunc.self)
        let settingsViewWithContextFn = dlsym(handle, PurahPluginABISymbols.createSettingsViewWithContext).map { unsafeBitCast($0, to: ContextViewFunc.self) }
        let mountFn = dlsym(handle, PurahPluginABISymbols.onMount).map { unsafeBitCast($0, to: VoidFunc.self) }
        let unmountFn = dlsym(handle, PurahPluginABISymbols.onUnmount).map { unsafeBitCast($0, to: VoidFunc.self) }

        // Optional capability symbols. Their absence is meaningful: a plugin
        // that exports no stepped symbols has no stepped mode, and one with
        // no colour symbols keeps the static manifest colour.
        typealias JSONOutFunc = @convention(c) (UnsafePointer<CChar>) -> UnsafePointer<CChar>?
        typealias ContextOptionalViewFunc = @convention(c) (UnsafePointer<CChar>) -> UnsafeMutableRawPointer?
        typealias SteppedViewFunc = @convention(c) (UnsafePointer<CChar>, UnsafePointer<CChar>) -> UnsafeMutableRawPointer?

        let steppedItemsFn = dlsym(handle, PurahPluginABISymbols.steppedItems).map { unsafeBitCast($0, to: JSONOutFunc.self) }
        let steppedDrawerViewFn = dlsym(handle, PurahPluginABISymbols.createSteppedDrawerContentWithContext)
            .map { unsafeBitCast($0, to: SteppedViewFunc.self) }
        let steppedRowAccessoryFn = dlsym(handle, PurahPluginABISymbols.createSteppedRowAccessoryWithContext).map { unsafeBitCast($0, to: SteppedViewFunc.self) }
        let overviewContentFn = dlsym(handle, PurahPluginABISymbols.createOverviewDrawerContentWithContext).map { unsafeBitCast($0, to: ContextOptionalViewFunc.self) }
        let policyFn = dlsym(handle, PurahPluginABISymbols.decomposedPolicy).map { unsafeBitCast($0, to: JSONOutFunc.self) }
        let settingsSchemaJSONFn = dlsym(handle, PurahPluginABISymbols.settingsSchema).map { unsafeBitCast($0, to: JSONOutFunc.self) }
        typealias SettingChangedFunc = @convention(c) (UnsafePointer<CChar>, UnsafePointer<CChar>, UnsafePointer<CChar>) -> Void
        let onSettingChangedFn = dlsym(handle, PurahPluginABISymbols.onSettingChanged).map { unsafeBitCast($0, to: SettingChangedFunc.self) }

        let headerAccessoryJSONFn = dlsym(handle, PurahPluginABISymbols.headerAccessory).map { unsafeBitCast($0, to: JSONOutFunc.self) }
        let headerTrailingItemsJSONFn = dlsym(handle, PurahPluginABISymbols.headerTrailingItems).map { unsafeBitCast($0, to: JSONOutFunc.self) }
        typealias HeaderActionFunc = @convention(c) (UnsafePointer<CChar>, UnsafePointer<CChar>) -> Void
        let onHeaderActionFn = dlsym(handle, PurahPluginABISymbols.onHeaderAction).map { unsafeBitCast($0, to: HeaderActionFunc.self) }

        let railBarStateFn = dlsym(handle, PurahPluginABISymbols.railBarState).map { unsafeBitCast($0, to: JSONOutFunc.self) }
        let barColorFn = dlsym(handle, PurahPluginABISymbols.dynamicBarColor).map { unsafeBitCast($0, to: JSONOutFunc.self) }
        let accentColorFn = dlsym(handle, PurahPluginABISymbols.dynamicAccentColor).map { unsafeBitCast($0, to: JSONOutFunc.self) }

        typealias ActivityStateFunc = @convention(c) () -> UnsafePointer<CChar>?
        let activityStateFn = dlsym(handle, PurahPluginABISymbols.activityState).map { unsafeBitCast($0, to: ActivityStateFunc.self) }
        let contextMenuItemsJSONFn = dlsym(handle, PurahPluginABISymbols.contextMenuItems).map { unsafeBitCast($0, to: JSONOutFunc.self) }
        let onContextMenuActionFn = dlsym(handle, PurahPluginABISymbols.onContextMenuAction).map { unsafeBitCast($0, to: HeaderActionFunc.self) }
        let acknowledgeAllAlertsFn = dlsym(handle, PurahPluginABISymbols.acknowledgeAllAlerts).map { unsafeBitCast($0, to: VoidFunc.self) }

        typealias UpdateViewFunc = @convention(c) (UnsafeMutableRawPointer, UnsafePointer<CChar>) -> Void
        typealias TapWithContextFunc = @convention(c) (UnsafePointer<CChar>, UnsafePointer<CChar>) -> Int32
        typealias PollingFunc = @convention(c) (UnsafePointer<CChar>) -> Void

        let updateViewFn = dlsym(handle, PurahPluginABISymbols.updateContext).map { unsafeBitCast($0, to: UpdateViewFunc.self) }
        let tapWithContextFn = dlsym(handle, PurahPluginABISymbols.onRailBarTapWithContext).map { unsafeBitCast($0, to: TapWithContextFunc.self) }
        let pollingFn = dlsym(handle, PurahPluginABISymbols.onPollingTick).map { unsafeBitCast($0, to: PollingFunc.self) }

        typealias AIResponseFunc = @convention(c) (UnsafePointer<CChar>, UnsafePointer<CChar>?, UnsafePointer<CChar>?) -> Void
        let aiResponseFn = dlsym(handle, PurahPluginABISymbols.handleAIResponse).map { unsafeBitCast($0, to: AIResponseFunc.self) }

        typealias ExecuteAIActionFunc = @convention(c) (UnsafePointer<CChar>, UnsafePointer<CChar>, UnsafePointer<CChar>) -> UnsafePointer<CChar>?
        let getAIContextFn = dlsym(handle, PurahPluginABISymbols.getAIContext).map { unsafeBitCast($0, to: JSONOutFunc.self) }
        let getAIActionsFn = dlsym(handle, PurahPluginABISymbols.getAIActions).map { unsafeBitCast($0, to: JSONOutFunc.self) }
        let executeAIActionFn = dlsym(handle, PurahPluginABISymbols.executeAIAction).map { unsafeBitCast($0, to: ExecuteAIActionFunc.self) }

        typealias ReceiveHandoffFunc = @convention(c) (UnsafePointer<CChar>, UnsafePointer<CChar>, UnsafePointer<CChar>) -> Int32
        let handoffTargetsFn = dlsym(handle, PurahPluginABISymbols.handoffTargets).map { unsafeBitCast($0, to: JSONOutFunc.self) }
        let receiveHandoffFn = dlsym(handle, PurahPluginABISymbols.receiveHandoff).map { unsafeBitCast($0, to: ReceiveHandoffFunc.self) }

        let declaredHandoffTargets: [PurahHandoffTarget]? = handoffTargetsFn.flatMap { fn in
            PurahABIContextPayload.forLoadTime(pluginId: manifest.id)
                .withJSONCString { cStr -> [PurahHandoffTarget]? in
                    guard let out = fn(cStr) else { return nil }
                    let json = String(cString: out)
                    guard let data = json.data(using: .utf8) else { return nil }
                    do {
                        return try JSONDecoder().decode([PurahHandoffTarget].self, from: data)
                    } catch {
                        PluginDiagnosticConsole.shared.record(
                            pluginId: manifest.id,
                            level: .error,
                            source: "loader",
                            message: "Failed to decode purahHandoffTargetsJSON: \(error.localizedDescription)"
                        )
                        return nil
                    }
                } ?? nil
        }

        // The policy is static, so resolve it once at load rather than
        // calling into the plugin on every layout pass.
        let declaredPolicy: PurahDecomposedPolicy? = policyFn.flatMap { fn in
            PurahABIContextPayload.forLoadTime(pluginId: manifest.id)
                .withJSONCString { cStr -> PurahDecomposedPolicy? in
                    guard let out = fn(cStr) else { return nil }
                    let json = String(cString: out)
                    guard let decoded = PurahABIDecomposedPolicy.decode(json) else {
                        PluginDiagnosticConsole.shared.record(
                            pluginId: manifest.id,
                            level: .error,
                            source: "loader",
                            message: "Failed to decode purahDecomposedPolicyJSON."
                        )
                        return nil
                    }
                    return decoded
                } ?? nil
        }

        let plugin = DynamicABIPodPlugin(
            manifest: manifest,
            railBarStateFn: railBarStateFn,
            makeDrawerViewWithContextFn: drawerViewWithContextFn,
            makeSettingsViewWithContextFn: settingsViewWithContextFn,
            onMountFn: mountFn,
            onUnmountFn: unmountFn,
            steppedItemsFn: steppedItemsFn,
            makeSteppedDrawerViewFn: steppedDrawerViewFn,
            makeSteppedRowAccessoryFn: steppedRowAccessoryFn,
            makeOverviewDrawerContentFn: overviewContentFn,
            decomposedPolicyFn: policyFn,
            settingsSchemaJSONFn: settingsSchemaJSONFn,
            onSettingChangedFn: onSettingChangedFn,
            headerAccessoryJSONFn: headerAccessoryJSONFn,
            headerTrailingItemsJSONFn: headerTrailingItemsJSONFn,
            onHeaderActionFn: onHeaderActionFn,
            dynamicBarColorFn: barColorFn,
            dynamicAccentColorFn: accentColorFn,
            activityStateFn: activityStateFn,
            contextMenuItemsJSONFn: contextMenuItemsJSONFn,
            onContextMenuActionFn: onContextMenuActionFn,
            acknowledgeAllAlertsFn: acknowledgeAllAlertsFn,
            updateViewFn: updateViewFn,
            onRailTapWithContextFn: tapWithContextFn,
            onPollingTickFn: pollingFn,
            aiResponseFn: aiResponseFn,
            getAIContextFn: getAIContextFn,
            getAIActionsFn: getAIActionsFn,
            executeAIActionFn: executeAIActionFn,
            handoffTargetsFn: handoffTargetsFn,
            receiveHandoffFn: receiveHandoffFn,
            declaredHandoffTargets: declaredHandoffTargets,
            declaredDecomposedPolicy: declaredPolicy
        )

        loadedHandles[plugin.manifest.id] = handle
        loadedDylibPaths[plugin.manifest.id] = path
        stagedDylibPaths[plugin.manifest.id] = staged.url.path
        stagedDylibSHAs[plugin.manifest.id] = staged.sha256
        loadedPlugins[plugin.manifest.id] = WeakDynamicPlugin(value: plugin)
        return plugin
    }

    /// Unloads a dynamically loaded plugin handle.
    ///
    /// The handle is deliberately *not* `dlclose`d. Swift runtime metadata,
    /// dispatch blocks and KVO/notification observers registered by the plugin
    /// can outlive this call, and unmapping the image would turn a stale
    /// callback into a crash. The plugin's views are torn down by the registry;
    /// the image stays resident until the next launch.
    public func unloadPlugin(id: String) {
        if let handle = loadedHandles.removeValue(forKey: id) {
            _ = handle // Intentionally retained: see doc comment.
        }
        loadedDylibPaths.removeValue(forKey: id)
        stagedDylibPaths.removeValue(forKey: id)
        stagedDylibSHAs.removeValue(forKey: id)
        loadedPlugins.removeValue(forKey: id)
        activeExternalAlertIds.removeValue(forKey: id)
    }

    // MARK: - Immutable SHA-256 Read-Only Staging

    struct StagedDylib: Equatable, Sendable {
        let url: URL
        let sha256: String
    }

    /// Copies `sourceURL` into an owner-only staging directory under its
    /// SHA-256 hex digest with read-only (`0o444`) permissions before any
    /// signature check or `dlopen`.
    func stageDylib(at sourceURL: URL) throws -> StagedDylib {
        let directory = stagingDirectory ?? FileManager.default.temporaryDirectory
            .appendingPathComponent("purah-plugin-dylibs", isDirectory: true)
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )

        let incomingURL = directory.appendingPathComponent("incoming-\(UUID().uuidString).tmp")
        defer { try? FileManager.default.removeItem(at: incomingURL) }
        try FileManager.default.copyItem(at: sourceURL, to: incomingURL)

        let digest = try Self.sha256(of: incomingURL)
        let hexDigest = digest.map { String(format: "%02x", $0) }.joined()
        let stagedURL = directory.appendingPathComponent("\(hexDigest).dylib", isDirectory: false)

        if !FileManager.default.fileExists(atPath: stagedURL.path) {
            // Lock permissions to read-only BEFORE moving into the canonical
            // SHA-256 slot so the staged file is never observable as writable.
            try FileManager.default.setAttributes(
                [.posixPermissions: 0o444],
                ofItemAtPath: incomingURL.path
            )
            do {
                try FileManager.default.moveItem(at: incomingURL, to: stagedURL)
            } catch {
                guard FileManager.default.fileExists(atPath: stagedURL.path) else { throw error }
            }
        } else {
            let existingDigest = try Self.sha256(of: stagedURL).map { String(format: "%02x", $0) }.joined()
            guard existingDigest == hexDigest else {
                throw PluginDynamicLoadError.unsignedPlugin("staged binary digest mismatch for \(hexDigest)")
            }
            try FileManager.default.setAttributes(
                [.posixPermissions: 0o444],
                ofItemAtPath: stagedURL.path
            )
        }
        return StagedDylib(url: stagedURL, sha256: hexDigest)
    }

    private static func sha256(of url: URL) throws -> SHA256Digest {
        let fileHandle = try FileHandle(forReadingFrom: url)
        defer { try? fileHandle.close() }
        var digest = SHA256()
        while let chunk = try fileHandle.read(upToCount: 1 << 20), !chunk.isEmpty {
            digest.update(data: chunk)
        }
        return digest.finalize()
    }

    /// Returns the immutable staged `0o444` dylib path for a loaded plugin.
    public func stagedPath(for id: String) -> String? {
        stagedDylibPaths[id]
    }

    /// Returns the verified SHA-256 hex digest of a loaded plugin's staged dylib.
    public func stagedSHA256(for id: String) -> String? {
        stagedDylibSHAs[id]
    }

    // MARK: - Trust gates

    /// Requires the dylib to carry a valid code signature.
    ///
    /// This authenticates *integrity*, not publisher identity — a developer
    /// building locally produces an ad-hoc signature, which is accepted. It
    /// stops a tampered or downloaded unsigned binary from being mapped.
    private func verifySignature(of url: URL) throws {
        var staticCode: SecStaticCode?
        let status = SecStaticCodeCreateWithPath(url as CFURL, [], &staticCode)
        guard status == errSecSuccess, let code = staticCode else {
            throw PluginDynamicLoadError.unsignedPlugin("cannot read code signature (OSStatus \(status))")
        }
        let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures)
        let validity = SecStaticCodeCheckValidity(code, flags, nil)
        guard validity == errSecSuccess else {
            throw PluginDynamicLoadError.unsignedPlugin("signature invalid (OSStatus \(validity))")
        }
    }

    /// Requires plugins to export `purahPluginABIVersion` matching `PurahPluginABI.supportedMajorVersions`.
    private func verifyABIVersion(handle: UnsafeMutableRawPointer, path: String) throws {
        guard let sym = dlsym(handle, PurahPluginABI.versionSymbol) else {
            throw PluginDynamicLoadError.missingEntrySymbol(PurahPluginABI.versionSymbol)
        }
        typealias VersionFunc = @convention(c) () -> UnsafePointer<CChar>?
        let versionFn = unsafeBitCast(sym, to: VersionFunc.self)
        guard let declared = versionFn().map({ String(cString: $0) }), !declared.isEmpty else {
            throw PluginDynamicLoadError.nullEntryPoint(PurahPluginABI.versionSymbol)
        }
        guard PurahPluginABI.isCompatible(declared) else {
            throw PluginDynamicLoadError.incompatibleABI(found: declared, expected: PurahPluginABI.current)
        }
    }

    private func rejectDuplicate(id: String, path: String) throws {
        if (loadedHandles[id] != nil || PluginRegistry.shared.catalogPlugin(for: id) != nil),
           loadedDylibPaths[id] != path {
            throw PluginDynamicLoadError.duplicatePluginId(id)
        }
    }

    /// Returns the active dylib path for a loaded dynamic plugin
    public func loadedPath(for id: String) -> String? {
        loadedDylibPaths[id]
    }

    /// Checks if a plugin is dynamically loaded
    public func isDynamicallyLoaded(id: String) -> Bool {
        loadedHandles[id] != nil
    }
}
