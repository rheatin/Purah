// Sources/PurahUI/Plugins/PluginRegistry.swift
import SwiftUI
import PurahCore

@MainActor
public final class PluginRegistry: PluginMarketLifecycleDelegate, Sendable {
    public static let shared = PluginRegistry()

    private var registeredPlugins: [String: any PurahPodPlugin] = [:]
    public var plugins: [String: any PurahPodPlugin] { registeredPlugins }
    private var catalogPlugins: [String: any PurahPodPlugin] = [:]
    private var pollingTasks: [String: Task<Void, Never>] = [:]
    private var mountedPluginIds: Set<String> = []
    private weak var boundStore: PurahWorkspaceStore?
    public var currentStore: PurahWorkspaceStore? { boundStore }

    public init() {
        registerBuiltInPlugins()
        PluginMarketManager.globalLifecycleDelegate = self
    }

    public func registerBuiltInPlugins() {
        register(HardwareVitalsPlugin())
        register(ScriptRunwayPlugin())
        register(TerminalPlugin())
        register(QuickNotesPlugin())
        register(DropShelfPlugin())
        register(MusicPlugin())
        register(CalendarPlugin())
        register(TodoPlugin())
        register(ClipboardPlugin())
        register(AIAssistantPlugin())
    }

    public func register(_ plugin: any PurahPodPlugin, store: PurahWorkspaceStore? = nil) {
        let id = plugin.manifest.id
        catalogPlugins[id] = plugin
        registeredPlugins[id] = plugin
        PurahPluginAIBridge.shared.register(plugin)
        if let store {
            self.boundStore = store
            // A registered implementation has to be reachable by the market
            // that is about to install it. `bindStore` sets this, but a plugin
            // registered later — or a store created after the registry — would
            // otherwise leave `install(id:)` unable to confirm the implementation
            // exists and refuse a plugin that is sitting right there.
            if store.marketManager.lifecycleDelegate == nil {
                store.marketManager.lifecycleDelegate = self
            }
            store.marketManager.addCatalogManifest(plugin.manifest)
            store.registerCapabilityProvider(plugin)
            mountPlugin(id: id, store: store)
        }
    }

    public func bindStore(_ store: PurahWorkspaceStore, marketManager: PluginMarketManager? = nil) {
        self.boundStore = store
        let market = marketManager ?? store.marketManager
        store.setMarketManager(market)
        market.lifecycleDelegate = self
        PluginMarketManager.globalLifecycleDelegate = self

        for plugin in catalogPlugins.values {
            let id = plugin.manifest.id
            if market.isInstalled(id: id) {
                registeredPlugins[id] = plugin
                store.registerCapabilityProvider(plugin)
                // Strict on-demand mount: only mount if the pod is actually enabled on an active rail!
                // Disabled plugins (e.g. terminal, clipboard by default) remain 100% idle with 0 resource footprint.
                let isEnabledOnRail = store.pods.contains(where: { $0.id == id && $0.isEnabled })
                if isEnabledOnRail {
                    mountPlugin(id: id, store: store)
                } else {
                    unmountPlugin(id: id, store: store)
                    PurahPluginAIBridge.shared.unregister(podId: id)
                }
            } else {
                PurahPluginAIBridge.shared.unregister(podId: id)
                if let _ = registeredPlugins.removeValue(forKey: id) {
                    store.unregisterCapabilityProvider(for: id)
                    unmountPlugin(id: id, store: store)
                }
            }
        }

        // A saved layout outlives the code that produced it. Once every real
        // implementation is registered, any remaining pod with no plugin behind
        // it is an orphan — a dynamically loaded plugin that was unloaded or
        // deleted from the project. Left alone it reserves rail space and draws
        // a bar whose drawer can never open, so it is pruned here rather than in
        // the store, which cannot see plugin code.
        store.pruneOrphanedPods { [weak self] id in
            self?.catalogPlugins[id] != nil
        }
    }

    public func mountPlugin(id: String, store: PurahWorkspaceStore) {
        guard !mountedPluginIds.contains(id), let plugin = registeredPlugins[id] else { return }
        mountedPluginIds.insert(id)
        PurahPluginAIBridge.shared.register(plugin)
        plugin.onMount(store: store)
        if let plugin = plugins[id] {
            startPollingIfNeeded(for: plugin, store: store)
        }
        DiagnosticLogger.shared.info("Plugin", "Plugin mounted: \(id) (\(plugin.manifest.displayName))")
    }

    public func unmountPlugin(id: String, store: PurahWorkspaceStore) {
        guard mountedPluginIds.contains(id), let plugin = registeredPlugins[id] ?? catalogPlugins[id] else { return }
        mountedPluginIds.remove(id)
        PurahPluginAIBridge.shared.unregister(podId: id)
        pollingTasks[id]?.cancel()
        pollingTasks.removeValue(forKey: id)
        stopPolling(for: id)
        plugin.onUnmount(store: store)
        DiagnosticLogger.shared.info("Plugin", "Plugin unmounted: \(id)")
    }

    public func isPluginMounted(id: String) -> Bool {
        mountedPluginIds.contains(id)
    }

    public func unregister(id: String, store: PurahWorkspaceStore? = nil) {
        let isDynamicallyLoaded = PluginDynamicLoader.shared.isDynamicallyLoaded(id: id)
        let isJSPlugin = JSPluginLoader.shared.isJSPlugin(id: id)
        stopPolling(for: id)
        PurahPluginAIBridge.shared.unregister(podId: id)
        PluginDynamicLoader.shared.forgetInstalled(pluginId: id)
        PluginDynamicLoader.shared.unloadPlugin(id: id)
        if let _ = registeredPlugins.removeValue(forKey: id) {
            let targetStore = store ?? boundStore
            if let targetStore {
                targetStore.unregisterCapabilityProvider(for: id)
                unmountPlugin(id: id, store: targetStore)
            } else {
                mountedPluginIds.remove(id)
            }
        }
        if isJSPlugin {
            JSPluginLoader.shared.forgetInstalled(pluginId: id)
            JSPluginLoader.shared.unloadPlugin(id: id)
        }
        // A built-in implementation stays in the catalog so the market can
        // install it again in this session. A dynamic or JS implementation is
        // tied to the runtime we just retired, so its catalog entry must go.
        if isDynamicallyLoaded || isJSPlugin {
            unregisterCatalog(id: id)
        }
    }

    private func startPollingIfNeeded(for plugin: any PurahPodPlugin, store: PurahWorkspaceStore) {
        stopPolling(for: plugin.manifest.id)
        guard let declared = plugin.preferredPollingInterval, declared > 0 else { return }
        let interval = max(declared, PurahPluginManifest.minimumPollingInterval)
        let pluginId = plugin.manifest.id
        guard store.pods.first(where: { $0.id == pluginId })?.isEnabled ?? true else { return }
        pollingTasks[pluginId] = Task { [weak store] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: UInt64(interval * 1_000_000_000))
                guard let store, !Task.isCancelled else { break }
                guard store.pods.first(where: { $0.id == pluginId })?.isEnabled ?? true else { break }
                let isEnabled = store.pods.contains(where: { $0.id == pluginId && $0.isEnabled })
                if isEnabled && !store.isRailsFrozen {
                    await plugin.onPollingTick(store: store)
                }
            }
        }
    }

    private func stopPolling(for id: String) {
        pollingTasks[id]?.cancel()
        pollingTasks.removeValue(forKey: id)
    }

    /// How many polling tasks are live right now.
    ///
    /// Exposed because a leaked polling task is invisible in use: the plugin
    /// looks disabled, its drawer never opens, and the only symptom is a core
    /// that never idles. A count is something a test can assert on.
    public var activePollingTaskCount: Int {
        pollingTasks.count
    }

    public func plugin(for id: String) -> (any PurahPodPlugin)? {
        registeredPlugins[id]
    }

    public func catalogPlugin(for id: String) -> (any PurahPodPlugin)? {
        catalogPlugins[id]
    }

    public func unregisterCatalog(id: String) {
        catalogPlugins.removeValue(forKey: id)
    }

    public var allPlugins: [any PurahPodPlugin] {
        Array(registeredPlugins.values)
    }

    public var allCatalogPlugins: [any PurahPodPlugin] {
        Array(catalogPlugins.values)
    }

    // MARK: - PluginMarketLifecycleDelegate
    public func manifest(for id: String) -> PurahPluginManifest? {
        catalogPlugins[id]?.manifest
    }

    public func hasImplementation(for id: String) -> Bool {
        catalogPlugins[id] != nil
    }

    public func pluginMarketDidInstall(id: String, store: PurahWorkspaceStore) {
        // Installing a manifest never conjures a plugin: the store's catalog is
        // exactly the set of plugins that registered real code, so a pod can
        // only reach the rail with views behind it.
        guard let plugin = catalogPlugins[id] else {
            DiagnosticLogger.shared.info("Plugin", "Install ignored: no implementation registered for \(id)")
            return
        }
        register(plugin, store: store)
    }

    public func pluginMarketDidUninstall(id: String, store: PurahWorkspaceStore) {
        unregister(id: id, store: store)
    }
}
