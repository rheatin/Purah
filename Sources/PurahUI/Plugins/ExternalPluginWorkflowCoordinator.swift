// Sources/PurahUI/Plugins/ExternalPluginWorkflowCoordinator.swift
import Foundation
import PurahCore

/// Headless external-plugin lifecycle used by Marketplace and Storage.
/// Shared because “rebuild from source” and “activate a reviewed build” are
/// state transitions, not view logic.
@MainActor
public final class ExternalPluginWorkflowCoordinator {
    public static let shared = ExternalPluginWorkflowCoordinator()

    public init() {}

    @discardableResult
    public func rebuildFromSource(
        packagePath: String,
        pullUpdates: Bool = true,
        store: PurahWorkspaceStore? = nil
    ) async throws -> any PurahPodPlugin {
        let packageURL = URL(fileURLWithPath: packagePath)
        if pullUpdates {
            await PluginJITCompiler.shared.gitPullIfRepository(packageDir: packageURL)
        }
        let targetStore = store ?? PluginRegistry.shared.currentStore
        guard let targetStore else {
            throw PluginDynamicLoadError.fileNotFound("PurahWorkspaceStore")
        }
        if JSPluginLoader.isJSPluginDirectory(packageURL) {
            let validated = try JSPluginLoader.validatePackage(at: packageURL)
            if JSPluginLoader.shared.isJSPlugin(id: validated.manifest.id) {
                return try JSPluginLoader.shared.reloadPlugin(id: validated.manifest.id, store: targetStore)
            }
            let plugin = try JSPluginLoader.shared.loadPlugin(from: packageURL, allowReplaceExisting: true)
            JSPluginLoader.shared.activateReviewedPlugin(plugin, store: targetStore)
            return plugin
        }
        return try await PluginJITCompiler.shared.buildAndLoad(packageDir: packageURL, store: targetStore)
    }

    public func activateReviewedPlugin(
        _ staged: StagedPluginReview,
        store: PurahWorkspaceStore
    ) {
        if staged.isJavaScriptPlugin, let jsPlugin = staged.plugin as? JSBackedPodPlugin {
            JSPluginLoader.shared.activateReviewedPlugin(jsPlugin, store: store)
            return
        }
        guard let dylibURL = staged.dylibURL else { return }
        PluginJITCompiler.shared.activateReviewedPlugin(
            staged.plugin,
            dylibURL: dylibURL,
            packageDir: staged.packageDir,
            store: store
        )
    }

    public func cancelStagedReview(_ staged: StagedPluginReview) {
        if staged.isJavaScriptPlugin {
            JSPluginLoader.shared.unloadPlugin(id: staged.manifest.id)
        } else {
            PluginDynamicLoader.shared.unloadPlugin(id: staged.manifest.id)
        }
    }
}
