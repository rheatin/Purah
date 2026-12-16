// Sources/PurahUI/Plugins/PluginDynamicLoader.swift
import SwiftUI
import AppKit
import Foundation
import CryptoKit
import MachO
import PurahCore
import PurahPluginHostProtocol

/// Polymorphic host controller seam shared by both in-process `DynamicABIPodPlugin`
/// and out-of-process `OutOfProcessPodPluginProxy` instances.
@MainActor
protocol ExternalLoadedPluginControllable: AnyObject {
    nonisolated var manifest: PurahPluginManifest { get }
    func bumpRenderRevision()
    func ownsSubItemId(_ itemId: String, store: PurahWorkspaceStore) -> Bool
    func deliverAIResponse(requestId: String, answer: String?, error: String?)
    func contextMenuItems(contextPayload: PurahABIContextPayload) -> [PurahABIMenuItem]
    func invokeContextMenuAction(actionId: String, store: PurahWorkspaceStore)
}

/// Pure-Swift, strictly bounds-checked Mach-O / Fat binary symbol inspector.
///
/// Inspects a staged `.dylib` on disk (without `dlopen`) to determine whether
/// it exports Track 2 out-of-process declarative rendering entry points
/// (`_purahRenderDeclarativeTreeJSON` or `_purahRenderDrawerJSON`).
enum MachODeclarativeABIInspector: Sendable {
    private static let declarativeSymbolNames: Set<String> = [
        "_\(PurahPluginABISymbols.renderDeclarativeTreeJSON)",
        "_\(PurahPluginABISymbols.renderDrawerJSON)"
    ]

    #if arch(arm64)
    private static let hostCPUType: cpu_type_t = CPU_TYPE_ARM64
    #elseif arch(x86_64)
    private static let hostCPUType: cpu_type_t = CPU_TYPE_X86_64
    #else
    private static let hostCPUType: cpu_type_t = CPU_TYPE_ANY
    #endif

    static func exportsDeclarativeSymbols(at url: URL) -> Bool {
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe), !data.isEmpty else {
            return false
        }
        return exportsDeclarativeSymbols(in: data)
    }

    static func exportsDeclarativeSymbols(in data: Data) -> Bool {
        data.withUnsafeBytes { raw in
            guard raw.count >= MemoryLayout<UInt32>.size else { return false }
            guard let magicBE = readUInt32BE(from: raw, at: 0) else { return false }

            if magicBE == FAT_MAGIC {
                return inspectFat32(raw: raw)
            }
            if magicBE == FAT_MAGIC_64 {
                return inspectFat64(raw: raw)
            }
            return inspectMachO64Slice(raw: raw, sliceOffset: 0, sliceSize: raw.count)
        }
    }

    private static func inspectFat32(raw: UnsafeRawBufferPointer) -> Bool {
        guard let header = readBytes(into: fat_header(), from: raw, at: 0) else { return false }
        let archCount = Int(UInt32(bigEndian: header.nfat_arch))
        guard archCount > 0, archCount <= 64 else { return false }

        let archSize = MemoryLayout<fat_arch>.size
        let baseOffset = MemoryLayout<fat_header>.size
        for index in 0..<archCount {
            let (entryDelta, deltaOverflow) = index.multipliedReportingOverflow(by: archSize)
            guard !deltaOverflow else { return false }
            let (entryOffset, offsetOverflow) = baseOffset.addingReportingOverflow(entryDelta)
            guard !offsetOverflow,
                  let arch = readBytes(into: fat_arch(), from: raw, at: entryOffset) else {
                return false
            }
            let cpuType = cpu_type_t(bigEndian: arch.cputype)
            if hostCPUType != CPU_TYPE_ANY && cpuType != hostCPUType {
                continue
            }
            let sliceOffset = Int(UInt32(bigEndian: arch.offset))
            let sliceSize = Int(UInt32(bigEndian: arch.size))
            guard sliceOffset >= 0, sliceSize >= 0,
                  sliceOffset <= raw.count, sliceSize <= raw.count - sliceOffset else {
                return false
            }
            if inspectMachO64Slice(raw: raw, sliceOffset: sliceOffset, sliceSize: sliceSize) {
                return true
            }
        }
        return false
    }

    private static func inspectFat64(raw: UnsafeRawBufferPointer) -> Bool {
        guard let header = readBytes(into: fat_header(), from: raw, at: 0) else { return false }
        let archCount = Int(UInt32(bigEndian: header.nfat_arch))
        guard archCount > 0, archCount <= 64 else { return false }

        let archSize = MemoryLayout<fat_arch_64>.size
        let baseOffset = MemoryLayout<fat_header>.size
        for index in 0..<archCount {
            let (entryDelta, deltaOverflow) = index.multipliedReportingOverflow(by: archSize)
            guard !deltaOverflow else { return false }
            let (entryOffset, offsetOverflow) = baseOffset.addingReportingOverflow(entryDelta)
            guard !offsetOverflow,
                  let arch = readBytes(into: fat_arch_64(), from: raw, at: entryOffset) else {
                return false
            }
            let cpuType = cpu_type_t(bigEndian: arch.cputype)
            if hostCPUType != CPU_TYPE_ANY && cpuType != hostCPUType {
                continue
            }
            let rawSliceOffset = UInt64(bigEndian: arch.offset)
            let rawSliceSize = UInt64(bigEndian: arch.size)
            guard rawSliceOffset <= UInt64(Int.max), rawSliceSize <= UInt64(Int.max) else {
                return false
            }
            let sliceOffset = Int(rawSliceOffset)
            let sliceSize = Int(rawSliceSize)
            guard sliceOffset >= 0, sliceSize >= 0,
                  sliceOffset <= raw.count, sliceSize <= raw.count - sliceOffset else {
                return false
            }
            if inspectMachO64Slice(raw: raw, sliceOffset: sliceOffset, sliceSize: sliceSize) {
                return true
            }
        }
        return false
    }

    private static func inspectMachO64Slice(
        raw: UnsafeRawBufferPointer,
        sliceOffset: Int,
        sliceSize: Int
    ) -> Bool {
        let headerSize = MemoryLayout<mach_header_64>.size
        guard sliceSize >= headerSize,
              sliceOffset >= 0, sliceOffset <= raw.count, sliceSize <= raw.count - sliceOffset,
              let header = readBytes(into: mach_header_64(), from: raw, at: sliceOffset) else {
            return false
        }
        guard header.magic == MH_MAGIC_64 else { return false }
        if hostCPUType != CPU_TYPE_ANY && header.cputype != hostCPUType {
            return false
        }

        let sizeofcmds = Int(header.sizeofcmds)
        guard sizeofcmds >= 0, sizeofcmds <= sliceSize - headerSize else { return false }
        let cmdsStart = sliceOffset + headerSize
        let cmdsEnd = cmdsStart + sizeofcmds

        var cursor = cmdsStart
        let loadCmdHeaderSize = MemoryLayout<load_command>.size
        let ncmds = Int(header.ncmds)

        for _ in 0..<ncmds {
            guard cursor <= cmdsEnd, loadCmdHeaderSize <= cmdsEnd - cursor,
                  let cmd = readBytes(into: load_command(), from: raw, at: cursor) else {
                return false
            }
            let cmdSize = Int(cmd.cmdsize)
            guard cmdSize >= loadCmdHeaderSize, cmdSize <= cmdsEnd - cursor else {
                return false
            }

            if cmd.cmd == UInt32(LC_SYMTAB) {
                guard cmdSize >= MemoryLayout<symtab_command>.size,
                      let symtab = readBytes(into: symtab_command(), from: raw, at: cursor) else {
                    return false
                }
                if symtabContainsDeclarativeSymbol(
                    symtab,
                    raw: raw,
                    sliceOffset: sliceOffset,
                    sliceSize: sliceSize
                ) {
                    return true
                }
            }

            cursor += cmdSize
        }

        return false
    }

    private static func symtabContainsDeclarativeSymbol(
        _ symtab: symtab_command,
        raw: UnsafeRawBufferPointer,
        sliceOffset: Int,
        sliceSize: Int
    ) -> Bool {
        let nsyms = Int(symtab.nsyms)
        let symoff = Int(symtab.symoff)
        let stroff = Int(symtab.stroff)
        let strsize = Int(symtab.strsize)

        guard nsyms > 0, symoff >= 0, stroff >= 0, strsize > 0 else { return false }
        let nlistSize = MemoryLayout<nlist_64>.size
        let (symsByteCount, symsOverflow) = nsyms.multipliedReportingOverflow(by: nlistSize)
        guard !symsOverflow,
              symoff <= sliceSize, symsByteCount <= sliceSize - symoff,
              stroff <= sliceSize, strsize <= sliceSize - stroff else {
            return false
        }

        let symTableBase = sliceOffset + symoff
        let strTableBase = sliceOffset + stroff
        let strTableEnd = strTableBase + strsize
        guard let rawBase = raw.baseAddress else { return false }

        for index in 0..<nsyms {
            let entryOffset = symTableBase + index * nlistSize
            guard let entry = readBytes(into: nlist_64(), from: raw, at: entryOffset) else {
                return false
            }

            let nType = entry.n_type
            // Must be a non-STAB external defined symbol (`N_EXT` + `N_SECT`/`N_INDR`).
            guard (nType & UInt8(N_STAB)) == 0,
                  (nType & UInt8(N_EXT)) != 0 else {
                continue
            }
            let symKind = nType & UInt8(N_TYPE)
            guard symKind == UInt8(N_SECT) || symKind == UInt8(N_INDR) else {
                continue
            }

            let strIndex = Int(entry.n_un.n_strx)
            guard strIndex > 0, strIndex < strsize else { continue }

            let strStart = strTableBase + strIndex
            var strCursor = strStart
            while strCursor < strTableEnd && raw[strCursor] != 0 {
                strCursor += 1
            }
            let byteLen = strCursor - strStart
            guard byteLen > 0, byteLen <= 128 else { continue }

            let slicePtr = UnsafeBufferPointer(
                start: rawBase.advanced(by: strStart).assumingMemoryBound(to: UInt8.self),
                count: byteLen
            )
            if let name = String(bytes: slicePtr, encoding: .utf8),
               declarativeSymbolNames.contains(name) {
                return true
            }
        }
        return false
    }

    private static func readUInt32BE(from buffer: UnsafeRawBufferPointer, at offset: Int) -> UInt32? {
        guard let rawVal = readBytes(into: UInt32(0), from: buffer, at: offset) else { return nil }
        return UInt32(bigEndian: rawVal)
    }

    private static func readBytes<T>(
        into initial: T,
        from buffer: UnsafeRawBufferPointer,
        at offset: Int
    ) -> T? {
        let size = MemoryLayout<T>.size
        guard offset >= 0, offset <= buffer.count, size <= buffer.count - offset,
              let base = buffer.baseAddress else {
            return nil
        }
        var value = initial
        withUnsafeMutableBytes(of: &value) { dest in
            dest.copyBytes(from: UnsafeRawBufferPointer(start: base.advanced(by: offset), count: size))
        }
        return value
    }
}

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

    private struct WeakExternalPluginController {
        weak var value: (any ExternalLoadedPluginControllable)?
    }

    private var loadedHandles: [String: UnsafeMutableRawPointer] = [:]
    private var outOfProcessClients: [String: OutOfProcessPluginHostClient] = [:]
    private var loadedDylibPaths: [String: String] = [:]
    private var stagedDylibPaths: [String: String] = [:]
    private var stagedDylibSHAs: [String: String] = [:]
    private var loadedControllers: [String: WeakExternalPluginController] = [:]
    private var activeExternalAlertIds: [String: Set<String>] = [:]
    /// `unloadPlugin` deliberately keeps images mapped. Track their canonical
    /// paths so a second `dlopen` cannot silently return that cached image.
    private var residentDylibPaths: Set<String> = []
    /// Optional test/override URL for `PurahPluginHost` helper executable.
    internal var hostExecutableURLOverride: URL?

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
    private let diagnosticConsole: PluginDiagnosticConsole
    var hardwareControlPermissionManager: PermissionManager = .shared
    var hardwareControlHandler: (@MainActor (PurahABIHardwareControlRequest) async -> Void)?
    var capabilityRequestHandler: (@MainActor (String, PluginPermission) async -> Bool)?

    /// Last stepped items each dynamic plugin reported. The layout engine needs
    /// a sub-item count before any context exists, so the render pass caches
    /// what it learned here.
    private var steppedItemCache: [String: [PurahPluginSubItem]] = [:]

    /// Production uses `shared` and standard defaults. Tests inject an
    /// isolated domain (and optional staging directory / diagnostic console) so
    /// persistence, staged binaries, and diagnostics stay strictly isolated.
    public init(
        userDefaults: UserDefaults = .standard,
        stagingDirectory: URL? = nil,
        diagnosticConsole: PluginDiagnosticConsole = .shared
    ) {
        self.userDefaults = userDefaults
        self.stagingDirectory = stagingDirectory
        self.diagnosticConsole = diagnosticConsole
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
                diagnosticConsole.record(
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

    private func resolvedController(for pluginId: String) -> (any ExternalLoadedPluginControllable)? {
        (PluginRegistry.shared.plugin(for: pluginId) as? any ExternalLoadedPluginControllable)
            ?? loadedControllers[pluginId]?.value
    }

    private func resolvedManifest(for pluginId: String) -> PurahPluginManifest? {
        PluginRegistry.shared.manifest(for: pluginId)
            ?? loadedControllers[pluginId]?.value?.manifest
    }

    /// Whether this id belongs to a plugin this process actually loaded.
    ///
    /// The action bridge receives the plugin id from inside the dylib, so it
    /// is caller-supplied. Refusing ids the host never loaded stops a plugin
    /// from inventing a pod, and from reaching a built-in that has no dylib
    /// behind it.
    public func isLoadedPlugin(_ pluginId: String) -> Bool {
        if loadedHandles[pluginId] != nil || outOfProcessClients[pluginId] != nil {
            return true
        }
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
        loadedControllers.removeValue(forKey: id)
    }
    #endif

    private func ownsSubItem(_ itemId: String, for pluginId: String, store: PurahWorkspaceStore) -> Bool {
        if itemId == pluginId { return true }
        if itemId == PurahPluginSubItem.moreItemsID(forPod: pluginId) { return true }
        if steppedItemCache[pluginId]?.contains(where: { $0.id == itemId }) == true {
            return true
        }
        if resolvedController(for: pluginId)?.ownsSubItemId(itemId, store: store) == true {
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
            diagnosticConsole.record(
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
                    diagnosticConsole.record(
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
                    diagnosticConsole.record(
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
                    diagnosticConsole.record(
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
            if let proxy = resolvedController(for: pluginId) as? OutOfProcessPodPluginProxy {
                proxy.bumpRenderRevision()
                Task { @MainActor in
                    await proxy.refreshStateSnapshot(store: store)
                    await proxy.refreshDrawerTree(store: store)
                }
            } else {
                resolvedController(for: pluginId)?.bumpRenderRevision()
            }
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
                diagnosticConsole.record(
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
            diagnosticConsole.record(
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
            diagnosticConsole.record(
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
            diagnosticConsole.record(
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
            diagnosticConsole.record(
                pluginId: pluginId,
                level: .warning,
                source: "hostBridge",
                message: "Rejected requestCapability '\(permission.rawValue)': not declared in manifest.permissions."
            )
            return
        }

        let customHandler = capabilityRequestHandler
        let permissionManager = hardwareControlPermissionManager
        let console = diagnosticConsole
        Task { @MainActor [weak self] in
            let granted: Bool
            if let customHandler {
                granted = await customHandler(pluginId, permission)
            } else {
                granted = await permissionManager.requestAccess(for: permission)
            }
            console.record(
                pluginId: pluginId,
                level: granted ? .info : .warning,
                source: "hostBridge",
                message: "Capability request '\(permission.rawValue)' completed (granted=\(granted))."
            )
            self?.resolvedController(for: pluginId)?.bumpRenderRevision()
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
            diagnosticConsole.record(
                pluginId: pluginId,
                level: .warning,
                source: "hostBridge",
                message: "Rejected setHardwareControl: \(error.localizedDescription)"
            )
            return
        }
        guard let request = PurahABIHardwareControlRequest.decode(payload) else {
            diagnosticConsole.record(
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
            diagnosticConsole.record(
                pluginId: pluginId,
                level: .error,
                source: "hostBridge",
                message: "Failed to decode showContextMenu payload JSON."
            )
            return
        }
        let plugin = resolvedController(for: pluginId)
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
              let plugin = resolvedController(for: pluginId)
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

        // Stage into an immutable SHA-256-keyed read-only (`0o444`) copy BEFORE
        // verifying the code signature, inspecting Mach-O symbols, or calling
        // `dlopen`. Both `verifySignature` and the load step operate strictly on
        // the staged copy so a concurrent writer modifying `dylibURL` cannot swap
        // the binary after signature verification.
        let staged = try stageDylib(at: dylibURL)
        try verifySignature(of: staged.url)

        // Track 2 declarative `.dylib` plugins run strictly out-of-process inside
        // an isolated `PurahPluginHost` child process. Zero `dlopen` is ever
        // called in the main `Purah` process, so crashes are isolated and
        // hot-reloading rebuilt dylibs succeeds without requiring an app restart.
        if MachODeclarativeABIInspector.exportsDeclarativeSymbols(at: staged.url) {
            return try loadOutOfProcessDeclarativePlugin(
                sourcePath: path,
                canonicalPath: canonicalPath,
                staged: staged
            )
        }

        guard !residentDylibPaths.contains(canonicalPath) else {
            throw PluginDynamicLoadError.restartRequired(canonicalPath)
        }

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
                        diagnosticConsole.record(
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
                        diagnosticConsole.record(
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
        loadedControllers[plugin.manifest.id] = WeakExternalPluginController(value: plugin)
        return plugin
    }

    private func loadOutOfProcessDeclarativePlugin(
        sourcePath: String,
        canonicalPath: String,
        staged: StagedDylib
    ) throws -> OutOfProcessPodPluginProxy {
        let hostURL = hostExecutableURLOverride ?? OutOfProcessPluginHostClient.defaultHostExecutableURL()
        guard FileManager.default.isExecutableFile(atPath: hostURL.path) else {
            throw PluginDynamicLoadError.dlopenFailed(
                OutOfProcessHostError.hostBinaryNotFound(hostURL.path).localizedDescription
            )
        }

        // Shut down any earlier out-of-process host running from the same source
        // path before spawning the replacement child process.
        let existingIdsForPath = loadedDylibPaths.compactMap { id, existingPath -> String? in
            guard outOfProcessClients[id] != nil else { return nil }
            let existingCanonical = URL(fileURLWithPath: existingPath)
                .resolvingSymlinksInPath()
                .standardizedFileURL
                .path
            return existingCanonical == canonicalPath ? id : nil
        }
        for existingId in existingIdsForPath {
            outOfProcessClients.removeValue(forKey: existingId)?.shutdown()
            loadedControllers.removeValue(forKey: existingId)
            loadedDylibPaths.removeValue(forKey: existingId)
            stagedDylibPaths.removeValue(forKey: existingId)
            stagedDylibSHAs.removeValue(forKey: existingId)
            activeExternalAlertIds.removeValue(forKey: existingId)
        }

        let provisionalId = staged.url.deletingPathExtension().lastPathComponent
        let client = OutOfProcessPluginHostClient(
            pluginId: provisionalId,
            dylibURL: staged.url,
            hostExecutableURL: hostURL,
            diagnosticConsole: diagnosticConsole
        )

        let bootstrap: (manifestJSON: String, snapshot: PluginHostStateSnapshot?)
        do {
            let loadContext = PurahABIContextPayload.forLoadTime(pluginId: provisionalId)
            bootstrap = try client.startAndLoadDylibSync(contextJSON: loadContext.jsonString)
        } catch {
            client.shutdown()
            throw Self.mapOutOfProcessError(error, path: sourcePath)
        }

        guard let jsonData = bootstrap.manifestJSON.data(using: .utf8),
              let manifest = try? JSONDecoder().decode(PurahPluginManifest.self, from: jsonData) else {
            client.shutdown()
            throw PluginDynamicLoadError.invalidPluginType
        }
        guard PurahPluginFileStorage.isValidPluginId(manifest.id) else {
            client.shutdown()
            throw PluginDynamicLoadError.invalidPluginId(manifest.id)
        }
        guard !PurahPluginFileStorage.isReservedBuiltInId(manifest.id) else {
            client.shutdown()
            throw PluginDynamicLoadError.invalidPluginId(manifest.id)
        }

        if let existingClient = outOfProcessClients[manifest.id],
           let existingPath = loadedDylibPaths[manifest.id],
           URL(fileURLWithPath: existingPath).resolvingSymlinksInPath().standardizedFileURL.path == canonicalPath {
            existingClient.shutdown()
            outOfProcessClients.removeValue(forKey: manifest.id)
        } else {
            do {
                try rejectDuplicate(id: manifest.id, path: sourcePath)
            } catch {
                client.shutdown()
                throw error
            }
        }

        client.updateResolvedPluginId(manifest.id)
        let proxy = OutOfProcessPodPluginProxy(
            manifest: manifest,
            client: client,
            initialSnapshot: bootstrap.snapshot,
            loader: self,
            diagnosticConsole: diagnosticConsole
        )

        outOfProcessClients[manifest.id] = client
        loadedControllers[manifest.id] = WeakExternalPluginController(value: proxy)
        loadedDylibPaths[manifest.id] = sourcePath
        stagedDylibPaths[manifest.id] = staged.url.path
        stagedDylibSHAs[manifest.id] = staged.sha256
        return proxy
    }

    private static func mapOutOfProcessError(_ error: Error, path: String) -> PluginDynamicLoadError {
        if let loadError = error as? PluginDynamicLoadError {
            return loadError
        }
        guard let hostError = error as? OutOfProcessHostError else {
            return .dlopenFailed(error.localizedDescription)
        }
        switch hostError {
        case .remoteError(let code, let message):
            switch code {
            case "unsigned_plugin":
                return .unsignedPlugin(message)
            case "file_not_found":
                return .fileNotFound(path)
            case "missing_symbol":
                return .missingEntrySymbol(message)
            case "null_manifest":
                return .nullEntryPoint(PurahPluginABI.manifestSymbol)
            case "invalid_manifest":
                if message.contains("Plugin id") {
                    return .invalidPluginId(message)
                }
                return .invalidPluginType
            case "incompatible_abi", "abi_mismatch", "invalid_abi":
                return .incompatibleABI(found: message, expected: PurahPluginABI.current)
            case "requires_in_process_nsview", "dlopen_failed", "staging_failed":
                return .dlopenFailed(message)
            default:
                return .dlopenFailed("[\(code)] \(message)")
            }
        case .hostBinaryNotFound(let binPath):
            return .dlopenFailed(OutOfProcessHostError.hostBinaryNotFound(binPath).localizedDescription)
        case .timedOut(let seconds):
            return .dlopenFailed("Isolated plugin host timed out after \(String(format: "%.1f", seconds))s.")
        case .hostCrashed(_, let reason):
            return .dlopenFailed("Isolated plugin host crashed during load (\(reason)).")
        default:
            return .dlopenFailed(hostError.localizedDescription)
        }
    }

    /// Unloads a dynamically loaded plugin handle or shuts down its isolated helper process.
    ///
    /// In-process handles are deliberately *not* `dlclose`d. Swift runtime metadata,
    /// dispatch blocks and KVO/notification observers registered by the plugin
    /// can outlive this call, and unmapping the image would turn a stale
    /// callback into a crash. Out-of-process `PurahPluginHost` children are
    /// cleanly terminated so the plugin can be reloaded immediately without
    /// restarting Purah.
    public func unloadPlugin(id: String) {
        if let handle = loadedHandles.removeValue(forKey: id) {
            _ = handle // Intentionally retained: see doc comment.
        }
        if let client = outOfProcessClients.removeValue(forKey: id) {
            client.shutdown()
        }
        loadedDylibPaths.removeValue(forKey: id)
        stagedDylibPaths.removeValue(forKey: id)
        stagedDylibSHAs.removeValue(forKey: id)
        loadedControllers.removeValue(forKey: id)
        activeExternalAlertIds.removeValue(forKey: id)
    }

    /// Cleanly terminates every running out-of-process `PurahPluginHost` child
    /// process (called during application termination).
    public func shutdownAllOutOfProcessHosts() {
        let clients = Array(outOfProcessClients.values)
        outOfProcessClients.removeAll()
        for client in clients {
            client.shutdown()
        }
    }

    /// Returns the active out-of-process host client for a loaded declarative `.dylib` plugin, if any.
    public func outOfProcessClient(for id: String) -> OutOfProcessPluginHostClient? {
        outOfProcessClients[id]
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
        if (loadedHandles[id] != nil || outOfProcessClients[id] != nil || PluginRegistry.shared.catalogPlugin(for: id) != nil),
           loadedDylibPaths[id] != path {
            throw PluginDynamicLoadError.duplicatePluginId(id)
        }
    }

    /// Returns the active dylib path for a loaded dynamic plugin
    public func loadedPath(for id: String) -> String? {
        loadedDylibPaths[id]
    }

    /// Checks if a plugin is dynamically loaded (in-process or out-of-process)
    public func isDynamicallyLoaded(id: String) -> Bool {
        loadedHandles[id] != nil || outOfProcessClients[id] != nil
    }
}
