// Sources/PurahUI/Plugins/RemoteMarketPluginInstaller.swift
import Foundation
import PurahCore

/// Coordinates end-to-end installation of remote catalog plugins from the
/// Market UI:
/// 1. `downloadAndStage(manifest:)` downloads through `ReleaseMirror`, checks
///    `sha256` when present, and statically inspects/stages the payload without
///    executing any plugin code.
/// 2. After the user approves `SecurityConfirmationSheet`, `commitAndActivate`
///    installs the payload into `InstalledPlugins/<id>/` (or an injected test
///    base directory), loads/compiles it, registers it, and mounts it via
///    `PluginMarketManager.install(id:)`.
@MainActor
public final class RemoteMarketPluginInstaller {
    public let packageInstaller: RemotePluginPackageInstaller
    private let jsLoader: JSPluginLoader
    private let dynamicLoader: PluginDynamicLoader
    private let jitCompiler: PluginJITCompiler
    private let registry: PluginRegistry

    public init(
        packageInstaller: RemotePluginPackageInstaller = RemotePluginPackageInstaller(),
        jsLoader: JSPluginLoader = .shared,
        dynamicLoader: PluginDynamicLoader = .shared,
        jitCompiler: PluginJITCompiler = .shared,
        registry: PluginRegistry = .shared
    ) {
        self.packageInstaller = packageInstaller
        self.jsLoader = jsLoader
        self.dynamicLoader = dynamicLoader
        self.jitCompiler = jitCompiler
        self.registry = registry
    }

    public func downloadAndStage(manifest: PurahPluginManifest) async throws -> StagedRemotePluginDownload {
        try await packageInstaller.downloadAndStage(manifest: manifest)
    }

    public func discardStagedDownload(_ staged: StagedRemotePluginDownload) {
        packageInstaller.discardStagedDownload(staged)
    }

    @discardableResult
    public func commitAndActivate(
        _ staged: StagedRemotePluginDownload,
        store: PurahWorkspaceStore,
        marketManager: PluginMarketManager? = nil
    ) async throws -> InstalledRemotePlugin {
        let installed = try packageInstaller.commitStagedInstall(staged)
        let targetMarket = marketManager ?? store.marketManager
        let wasAlreadyInstalled = targetMarket.isInstalled(id: installed.pluginId)

        do {
            switch installed.kind {
            case .javaScriptBundle:
                let jsPlugin = try jsLoader.loadPlugin(
                    from: installed.artifactURL,
                    allowReplaceExisting: true,
                    registry: registry
                )
                jsLoader.rememberInstalled(folderPath: jsPlugin.packageURL.path, for: jsPlugin.manifest.id)
                registry.register(jsPlugin, store: store)
                let didInstall = targetMarket.install(id: jsPlugin.manifest.id)
                guard didInstall else {
                    jsLoader.forgetInstalled(id: jsPlugin.manifest.id)
                    jsLoader.unloadPlugin(id: jsPlugin.manifest.id)
                    registry.unregister(id: jsPlugin.manifest.id, store: store)
                    throw RemotePluginInstallError.installationFailed(
                        "Plugin market refused to activate '\(jsPlugin.manifest.id)'."
                    )
                }
                store.autoLayoutAll()

            case .dynamicLibrary:
                let plugin = try dynamicLoader.loadPlugin(from: installed.artifactURL)
                dynamicLoader.rememberInstalled(
                    path: installed.artifactURL.path,
                    packagePath: nil,
                    for: plugin.manifest.id
                )
                registry.register(plugin, store: store)
                let didInstall = targetMarket.install(id: plugin.manifest.id)
                guard didInstall else {
                    dynamicLoader.forgetInstalled(id: plugin.manifest.id)
                    dynamicLoader.unloadPlugin(id: plugin.manifest.id)
                    registry.unregister(id: plugin.manifest.id, store: store)
                    throw RemotePluginInstallError.installationFailed(
                        "Plugin market refused to activate '\(plugin.manifest.id)'."
                    )
                }
                store.autoLayoutAll()

            case .swiftPackage:
                let dylibURL = try await jitCompiler.compilePackage(packageDir: installed.artifactURL)
                let plugin = try dynamicLoader.loadPlugin(from: dylibURL)
                dynamicLoader.rememberInstalled(
                    path: dylibURL.path,
                    packagePath: installed.artifactURL.path,
                    for: plugin.manifest.id
                )
                registry.register(plugin, store: store)
                let didInstall = targetMarket.install(id: plugin.manifest.id)
                guard didInstall else {
                    dynamicLoader.forgetInstalled(id: plugin.manifest.id)
                    dynamicLoader.unloadPlugin(id: plugin.manifest.id)
                    registry.unregister(id: plugin.manifest.id, store: store)
                    throw RemotePluginInstallError.installationFailed(
                        "Plugin market refused to activate '\(plugin.manifest.id)'."
                    )
                }
                store.autoLayoutAll()
            }

            return installed
        } catch let err as PluginDynamicLoadError {
            if case .restartRequired = err {
                throw err
            }
            if !wasAlreadyInstalled {
                try? FileManager.default.removeItem(at: installed.installDirectory)
            }
            throw err
        } catch {
            if !wasAlreadyInstalled {
                try? FileManager.default.removeItem(at: installed.installDirectory)
            }
            throw error
        }
    }
}
