// Sources/PurahUI/Plugins/JSPluginLoader.swift
import Foundation
import PurahCore

public enum JSPluginLoadError: LocalizedError, Sendable, Equatable {
    case directoryNotFound(String)
    case manifestNotFound(String)
    case invalidManifest(String)
    case invalidPluginId(String)
    case entryScriptNotFound(String)
    case invalidEntryPath(String)
    case unreadableScript(String)
    case duplicatePluginId(String)
    case pluginNotInstalled(String)

    public var errorDescription: String? {
        switch self {
        case .directoryNotFound(let path):
            return "JavaScript plugin directory not found at: \(path)"
        case .manifestNotFound(let path):
            return "Missing manifest.json in JavaScript plugin directory: \(path)"
        case .invalidManifest(let detail):
            return "Invalid manifest.json: \(detail)"
        case .invalidPluginId(let id):
            return "JavaScript plugin id '\(id)' is invalid."
        case .entryScriptNotFound(let path):
            return "Entry script not found in JavaScript plugin directory: \(path)"
        case .invalidEntryPath(let entry):
            return "Entry script path '\(entry)' must stay strictly inside the plugin directory."
        case .unreadableScript(let path):
            return "Could not read JavaScript entry script at: \(path)"
        case .duplicatePluginId(let id):
            return "A plugin with id '\(id)' is already loaded."
        case .pluginNotInstalled(let id):
            return "JavaScript plugin '\(id)' is not currently installed."
        }
    }
}

/// Validated on-disk layout of a Purah JavaScript plugin folder.
public struct PurahJSPluginPackage: Equatable, Sendable {
    public let directoryURL: URL
    public let manifestURL: URL
    public let entryScriptURL: URL
    public let manifest: PurahPluginManifest

    public init(
        directoryURL: URL,
        manifestURL: URL,
        entryScriptURL: URL,
        manifest: PurahPluginManifest
    ) {
        self.directoryURL = directoryURL
        self.manifestURL = manifestURL
        self.entryScriptURL = entryScriptURL
        self.manifest = manifest
    }
}

/// Loads, validates, persists, hot-reloads, and hot-unloads JavaScript plugins
/// with zero process restart required.
@MainActor
public final class JSPluginLoader {
    public static let shared = JSPluginLoader()

    private let installedPathsKey = "purah.jsPluginPaths"
    private let userDefaults: UserDefaults
    private let pluginStorageDefaults: UserDefaults

    private var installedFolderPaths: [String: String] = [:]
    private var loadedPlugins: [String: JSBackedPodPlugin] = [:]

    /// Production uses `.shared` (`.standard` defaults). Tests inject an
    /// isolated `UserDefaults` domain so persistence and plugin storage never
    /// touch `UserDefaults.standard`.
    public init(userDefaults: UserDefaults = .standard, pluginStorageDefaults: UserDefaults? = nil) {
        self.userDefaults = userDefaults
        self.pluginStorageDefaults = pluginStorageDefaults ?? userDefaults
        self.installedFolderPaths = userDefaults.dictionary(forKey: installedPathsKey) as? [String: String] ?? [:]
    }

    // MARK: - Package Detection & Validation

    /// Returns `true` when `url` is a folder containing `manifest.json` and
    /// not a SwiftPM package (`Package.swift`).
    nonisolated public static func isJSPluginDirectory(_ url: URL) -> Bool {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue else {
            return false
        }
        let hasManifest = FileManager.default.fileExists(atPath: url.appendingPathComponent("manifest.json").path)
        let hasPackageSwift = FileManager.default.fileExists(atPath: url.appendingPathComponent("Package.swift").path)
        return hasManifest && !hasPackageSwift
    }

    /// Validates `manifest.json`, plugin ID, and entry script location (rejecting
    /// path traversal or symlink escapes outside the plugin folder).
    nonisolated public static func validatePackage(at directoryURL: URL) throws -> PurahJSPluginPackage {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: directoryURL.path, isDirectory: &isDir), isDir.boolValue else {
            throw JSPluginLoadError.directoryNotFound(directoryURL.path)
        }

        let canonicalDir = directoryURL.standardizedFileURL.resolvingSymlinksInPath()
        let canonicalPrefix = canonicalDir.path.hasSuffix("/") ? canonicalDir.path : canonicalDir.path + "/"

        let manifestURL = canonicalDir.appendingPathComponent("manifest.json")
        guard fm.fileExists(atPath: manifestURL.path) else {
            throw JSPluginLoadError.manifestNotFound(canonicalDir.path)
        }
        let resolvedManifestURL = manifestURL.standardizedFileURL.resolvingSymlinksInPath()
        guard resolvedManifestURL.path.hasPrefix(canonicalPrefix) else {
            throw JSPluginLoadError.invalidEntryPath("manifest.json")
        }

        let manifestData: Data
        do {
            manifestData = try Data(contentsOf: resolvedManifestURL)
        } catch {
            throw JSPluginLoadError.invalidManifest(error.localizedDescription)
        }

        let manifest: PurahPluginManifest
        do {
            manifest = try JSONDecoder().decode(PurahPluginManifest.self, from: manifestData)
        } catch {
            throw JSPluginLoadError.invalidManifest(error.localizedDescription)
        }

        guard PurahPluginFileStorage.isValidPluginId(manifest.id) else {
            throw JSPluginLoadError.invalidPluginId(manifest.id)
        }
        guard !PurahPluginFileStorage.isReservedBuiltInId(manifest.id) else {
            throw JSPluginLoadError.invalidPluginId(manifest.id)
        }

        let entryScriptURL: URL
        if let declared = manifest.entry?.trimmingCharacters(in: .whitespacesAndNewlines), !declared.isEmpty {
            if declared.hasPrefix("/")
                || declared.hasPrefix("~")
                || declared.contains("\\")
                || declared.contains("\0")
                || declared.split(separator: "/").contains("..") {
                throw JSPluginLoadError.invalidEntryPath(declared)
            }
            let candidate = canonicalDir.appendingPathComponent(declared)
            let resolvedCandidate = candidate.standardizedFileURL.resolvingSymlinksInPath()
            guard resolvedCandidate.path.hasPrefix(canonicalPrefix) else {
                throw JSPluginLoadError.invalidEntryPath(declared)
            }
            var entryIsDir: ObjCBool = false
            guard fm.fileExists(atPath: resolvedCandidate.path, isDirectory: &entryIsDir), !entryIsDir.boolValue else {
                throw JSPluginLoadError.entryScriptNotFound(candidate.path)
            }
            entryScriptURL = resolvedCandidate
        } else {
            let defaults = ["main.js", "index.js"]
            var foundURL: URL?
            for filename in defaults {
                let candidate = canonicalDir.appendingPathComponent(filename)
                var entryIsDir: ObjCBool = false
                if fm.fileExists(atPath: candidate.path, isDirectory: &entryIsDir), !entryIsDir.boolValue {
                    let resolved = candidate.standardizedFileURL.resolvingSymlinksInPath()
                    guard resolved.path.hasPrefix(canonicalPrefix) else {
                        throw JSPluginLoadError.invalidEntryPath(filename)
                    }
                    foundURL = resolved
                    break
                }
            }
            guard let resolved = foundURL else {
                throw JSPluginLoadError.entryScriptNotFound(canonicalDir.appendingPathComponent("main.js").path)
            }
            entryScriptURL = resolved
        }

        return PurahJSPluginPackage(
            directoryURL: canonicalDir,
            manifestURL: manifestURL,
            entryScriptURL: entryScriptURL,
            manifest: manifest
        )
    }

    // MARK: - Load, Unload, Hot-Reload

    public func loadPlugin(
        from directoryURL: URL,
        allowReplaceExisting: Bool = false,
        registry: PluginRegistry? = nil
    ) throws -> JSBackedPodPlugin {
        let package = try Self.validatePackage(at: directoryURL)
        let id = package.manifest.id

        if !allowReplaceExisting {
            if let existing = loadedPlugins[id],
               existing.packageURL.standardizedFileURL.resolvingSymlinksInPath().path != package.directoryURL.path {
                throw JSPluginLoadError.duplicatePluginId(id)
            }
            if let registry, registry.catalogPlugin(for: id) != nil, loadedPlugins[id] == nil {
                throw JSPluginLoadError.duplicatePluginId(id)
            }
        }

        let source: String
        do {
            source = try String(contentsOf: package.entryScriptURL, encoding: .utf8)
        } catch {
            throw JSPluginLoadError.unreadableScript(package.entryScriptURL.path)
        }

        if let previous = loadedPlugins.removeValue(forKey: id) {
            previous.invalidate()
        }

        let sandbox = JSPluginSandbox(
            pluginId: id,
            source: source,
            sourceURL: package.entryScriptURL,
            userDefaults: pluginStorageDefaults
        )
        let plugin = JSBackedPodPlugin(
            manifest: package.manifest,
            packageURL: package.directoryURL,
            sandbox: sandbox
        )
        loadedPlugins[id] = plugin
        return plugin
    }

    public func unloadPlugin(id: String) {
        if let plugin = loadedPlugins.removeValue(forKey: id) {
            plugin.invalidate()
        }
    }

    public func activateReviewedPlugin(
        _ plugin: JSBackedPodPlugin,
        store: PurahWorkspaceStore,
        registry: PluginRegistry = .shared
    ) {
        rememberInstalled(folderPath: plugin.packageURL.path, for: plugin.manifest.id)
        registry.register(plugin, store: store)
        if !store.marketManager.isInstalled(id: plugin.manifest.id) {
            store.marketManager.install(id: plugin.manifest.id)
        }
        store.autoLayoutAll()
    }

    /// Tears down the active `JSPluginSandbox` for `id`, re-reads `manifest.json`
    /// and the JS entry file from disk into a fresh `JSContext`, and re-mounts
    /// it into `store` with zero process restart.
    @discardableResult
    public func reloadPlugin(
        id: String,
        store: PurahWorkspaceStore,
        registry: PluginRegistry = .shared
    ) throws -> JSBackedPodPlugin {
        guard let folderPath = installedFolderPaths[id] ?? loadedPlugins[id]?.packageURL.path else {
            throw JSPluginLoadError.pluginNotInstalled(id)
        }

        let folderURL = URL(fileURLWithPath: folderPath)
        let validated = try Self.validatePackage(at: folderURL)
        guard validated.manifest.id == id else {
            throw JSPluginLoadError.invalidPluginId(validated.manifest.id)
        }

        registry.unmountPlugin(id: id, store: store)
        unloadPlugin(id: id)

        let freshPlugin = try loadPlugin(
            from: folderURL,
            allowReplaceExisting: true,
            registry: registry
        )
        rememberInstalled(folderPath: freshPlugin.packageURL.path, for: freshPlugin.manifest.id)
        registry.register(freshPlugin, store: store)
        if !store.marketManager.isInstalled(id: freshPlugin.manifest.id) {
            store.marketManager.install(id: freshPlugin.manifest.id)
        }
        store.invalidateLayoutCache()
        store.onWindowsRebuildNeeded?()
        return freshPlugin
    }

    // MARK: - Persistence & Restore

    public func rememberInstalled(folderPath: String, for id: String) {
        installedFolderPaths[id] = folderPath
        userDefaults.set(installedFolderPaths, forKey: installedPathsKey)
    }

    public func forgetInstalled(id: String) {
        installedFolderPaths.removeValue(forKey: id)
        userDefaults.set(installedFolderPaths, forKey: installedPathsKey)
    }

    public func forgetInstalled(pluginId: String) {
        forgetInstalled(id: pluginId)
    }

    public var installedPluginPaths: [String: String] {
        installedFolderPaths
    }

    public func installedFolderPath(for id: String) -> String? {
        installedFolderPaths[id]
    }

    public func isJSPlugin(id: String) -> Bool {
        loadedPlugins[id] != nil || installedFolderPaths[id] != nil
    }

    public func loadedPlugin(for id: String) -> JSBackedPodPlugin? {
        loadedPlugins[id]
    }

    public func restoreInstalledPlugins(
        into store: PurahWorkspaceStore,
        registry: PluginRegistry = .shared
    ) {
        guard !installedFolderPaths.isEmpty else { return }
        var didRestore = false

        for (pluginId, path) in installedFolderPaths {
            guard FileManager.default.fileExists(atPath: path) else {
                DiagnosticLogger.shared.warn("JSPlugin", "JS plugin folder gone, forgetting: \(path)")
                installedFolderPaths.removeValue(forKey: pluginId)
                continue
            }
            do {
                let plugin = try loadPlugin(
                    from: URL(fileURLWithPath: path),
                    allowReplaceExisting: true,
                    registry: registry
                )
                registry.register(plugin, store: store)
                if !store.marketManager.isInstalled(id: plugin.manifest.id) {
                    store.marketManager.install(id: plugin.manifest.id)
                }
                didRestore = true
                DiagnosticLogger.shared.info("JSPlugin", "Restored JS plugin: \(plugin.manifest.id)")
            } catch {
                DiagnosticLogger.shared.warn("JSPlugin", "JS plugin failed to restore: \(pluginId) — \(error.localizedDescription)")
            }
        }

        userDefaults.set(installedFolderPaths, forKey: installedPathsKey)

        if didRestore {
            for id in installedFolderPaths.keys
            where !store.pods.contains(where: { $0.id == id }) {
                if let manifest = registry.manifest(for: id) {
                    store.pods.append(manifest.makeDefaultSlotPod(isEnabled: true))
                }
            }
            store.invalidateLayoutCache()
            store.savePersistentState()
            store.onWindowsRebuildNeeded?()
        }
    }
}
