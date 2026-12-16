// Sources/PurahUI/Plugins/ExternalPluginWorkflowCoordinator.swift
import Foundation
import AppKit
import SwiftUI
import PurahCore

/// Executable external artifact categories that require static pre-consent
/// review BEFORE any `swift build` or `dlopen` is executed.
public enum ExternalArtifactKind: Equatable, Sendable {
    case swiftPluginPackage(packageURL: URL)
    case pluginDylib(dylibURL: URL)
    case swiftPluginRebuild(packageURL: URL, pluginDisplayName: String?)
    case track2ThemeBundle(bundleURL: URL)
    case track2ThemePackage(packageURL: URL)

    public var sourceURL: URL {
        switch self {
        case .swiftPluginPackage(let url),
             .pluginDylib(let url),
             .swiftPluginRebuild(let url, _),
             .track2ThemeBundle(let url),
             .track2ThemePackage(let url):
            return url
        }
    }

    public var requiresCompilation: Bool {
        switch self {
        case .swiftPluginPackage, .swiftPluginRebuild, .track2ThemePackage:
            return true
        case .pluginDylib, .track2ThemeBundle:
            return false
        }
    }
}

/// Static pre-execution security review payload constructed purely from disk
/// metadata (never via `swift build` or `dlopen`).
public struct ExternalExecutionReviewRequest: Identifiable, Equatable, Sendable {
    public let id: String
    public let kind: ExternalArtifactKind
    public let manifest: PurahPluginManifest
    public let hasVerifiedStaticManifest: Bool
    public let nativeCodeWarning: String

    public init(
        id: String = UUID().uuidString,
        kind: ExternalArtifactKind,
        manifest: PurahPluginManifest,
        hasVerifiedStaticManifest: Bool,
        nativeCodeWarning: String
    ) {
        self.id = id
        self.kind = kind
        self.manifest = manifest
        self.hasVerifiedStaticManifest = hasVerifiedStaticManifest
        self.nativeCodeWarning = nativeCodeWarning
    }
}

/// Pure static metadata inspector used to build `SecurityConfirmationSheet`
/// review payloads BEFORE executing `swift build`, `git pull`, or `dlopen`.
@MainActor
public enum ExternalExecutionPreConsentInspector {
    private static let maxStaticManifestBytes = 1 * 1024 * 1024

    public static func inspectPluginPackage(
        at packageURL: URL,
        isRebuild: Bool = false,
        displayNameOverride: String? = nil
    ) -> ExternalExecutionReviewRequest {
        let kind: ExternalArtifactKind = isRebuild
            ? .swiftPluginRebuild(packageURL: packageURL, pluginDisplayName: displayNameOverride)
            : .swiftPluginPackage(packageURL: packageURL)

        if var staticManifest = loadStaticPluginManifest(
            named: "manifest.json",
            inside: packageURL
        ) {
            staticManifest.isCommunity = true
            let actionVerb = isRebuild ? "Rebuilding and loading" : "Compiling and loading"
            return ExternalExecutionReviewRequest(
                kind: kind,
                manifest: staticManifest,
                hasVerifiedStaticManifest: true,
                nativeCodeWarning: "\(actionVerb) '\(packageURL.lastPathComponent)' executes Package.swift build steps (swift build) and loads native code (dlopen) with your full user privileges."
            )
        }

        let folderName = packageURL.lastPathComponent.isEmpty ? "SwiftPackage" : packageURL.lastPathComponent
        let sanitizedId = sanitizedIdentifierComponent(from: folderName)
        let title = displayNameOverride.map { "\($0) (Unverified Native Code)" }
            ?? "\(folderName) (Unverified Native Code)"
        let actionVerb = isRebuild ? "Rebuilding" : "Compiling"
        let manifest = PurahPluginManifest(
            id: "unverified.native.plugin.\(sanitizedId)",
            displayName: title,
            systemIcon: "exclamationmark.shield.fill",
            author: "Unverified Author",
            version: "Unverified",
            description: "No static manifest.json was found in '\(folderName)'. \(actionVerb) this Swift package (swift build) and loading its dynamic library (dlopen) executes unverified native code with your full user privileges.",
            defaultEdge: .right,
            preferredZone: .glance,
            defaultColorHex: "#FF453A",
            category: .systemService,
            permissions: [.shellExecution, .fileSystem],
            isCommunity: true
        )
        return ExternalExecutionReviewRequest(
            kind: kind,
            manifest: manifest,
            hasVerifiedStaticManifest: false,
            nativeCodeWarning: "Unverified / Native Code Execution: no static manifest.json was found. Running swift build and dlopen executes arbitrary native code with your full user privileges. Only proceed if you authored or audited this package."
        )
    }

    public static func inspectPluginDylib(at dylibURL: URL) -> ExternalExecutionReviewRequest {
        let parentDir = dylibURL.deletingLastPathComponent()
        if var staticManifest = loadStaticPluginManifest(
            named: "manifest.json",
            inside: parentDir
        ) {
            staticManifest.isCommunity = true
            return ExternalExecutionReviewRequest(
                kind: .pluginDylib(dylibURL: dylibURL),
                manifest: staticManifest,
                hasVerifiedStaticManifest: true,
                nativeCodeWarning: "Loading '\(dylibURL.lastPathComponent)' via dlopen executes native Mach-O initializers directly inside Purah with your full user privileges."
            )
        }

        let fileName = dylibURL.lastPathComponent.isEmpty ? "plugin.dylib" : dylibURL.lastPathComponent
        let sanitizedId = sanitizedIdentifierComponent(from: dylibURL.deletingPathExtension().lastPathComponent)
        let manifest = PurahPluginManifest(
            id: "unverified.native.dylib.\(sanitizedId)",
            displayName: "\(fileName) (Unverified Native Code)",
            systemIcon: "exclamationmark.shield.fill",
            author: "Unverified Author",
            version: "Unverified",
            description: "No static manifest.json was found alongside '\(fileName)'. Loading this native binary via dlopen executes unverified code directly inside Purah with your full user privileges.",
            defaultEdge: .right,
            preferredZone: .glance,
            defaultColorHex: "#FF453A",
            category: .systemService,
            permissions: [.shellExecution, .fileSystem],
            isCommunity: true
        )
        return ExternalExecutionReviewRequest(
            kind: .pluginDylib(dylibURL: dylibURL),
            manifest: manifest,
            hasVerifiedStaticManifest: false,
            nativeCodeWarning: "Unverified / Native Code Execution: no static manifest.json was found. Loading this .dylib via dlopen immediately executes native Mach-O code inside Purah with your full user privileges."
        )
    }

    public static func inspectTrack2ThemeBundle(at bundleURL: URL) -> ExternalExecutionReviewRequest {
        if let pack = loadStaticThemePack(inside: bundleURL) {
            let manifest = PurahPluginManifest(
                id: "theme.track2.\(sanitizedIdentifierComponent(from: pack.id))",
                displayName: pack.name,
                systemIcon: "paintpalette.fill",
                author: pack.author,
                version: pack.version,
                description: pack.summary.isEmpty
                    ? "Track 2 theme bundle containing a native renderer.dylib."
                    : pack.summary,
                defaultEdge: .right,
                preferredZone: .glance,
                defaultColorHex: "#FF9F0A",
                category: .systemService,
                permissions: [.fileSystem],
                isCommunity: true
            )
            return ExternalExecutionReviewRequest(
                kind: .track2ThemeBundle(bundleURL: bundleURL),
                manifest: manifest,
                hasVerifiedStaticManifest: true,
                nativeCodeWarning: "Track 2 Theme bundle '\(bundleURL.lastPathComponent)' contains an executable native library (renderer.dylib). Loading it via dlopen executes native code inside Purah with your full user privileges."
            )
        }

        let name = bundleURL.lastPathComponent.isEmpty ? "ThemeBundle" : bundleURL.lastPathComponent
        let manifest = PurahPluginManifest(
            id: "unverified.native.theme.\(sanitizedIdentifierComponent(from: name))",
            displayName: "\(name) (Unverified Native Theme)",
            systemIcon: "exclamationmark.shield.fill",
            author: "Unverified Author",
            version: "Unverified",
            description: "No valid static theme.json was found in '\(name)'. This Track 2 theme bundle contains a native renderer.dylib that executes code inside Purah via dlopen.",
            defaultEdge: .right,
            preferredZone: .glance,
            defaultColorHex: "#FF453A",
            category: .systemService,
            permissions: [.shellExecution, .fileSystem],
            isCommunity: true
        )
        return ExternalExecutionReviewRequest(
            kind: .track2ThemeBundle(bundleURL: bundleURL),
            manifest: manifest,
            hasVerifiedStaticManifest: false,
            nativeCodeWarning: "Unverified / Native Code Execution: no valid static theme.json was found. Loading renderer.dylib via dlopen executes arbitrary native code inside Purah with your full user privileges."
        )
    }

    public static func inspectTrack2ThemePackage(at packageURL: URL) -> ExternalExecutionReviewRequest {
        if let pack = loadStaticThemePack(inside: packageURL) {
            let manifest = PurahPluginManifest(
                id: "theme.track2.package.\(sanitizedIdentifierComponent(from: pack.id))",
                displayName: pack.name,
                systemIcon: "paintpalette.fill",
                author: pack.author,
                version: pack.version,
                description: pack.summary.isEmpty
                    ? "Track 2 Swift Theme package compiled locally into renderer.dylib."
                    : pack.summary,
                defaultEdge: .right,
                preferredZone: .glance,
                defaultColorHex: "#FF9F0A",
                category: .systemService,
                permissions: [.shellExecution, .fileSystem],
                isCommunity: true
            )
            return ExternalExecutionReviewRequest(
                kind: .track2ThemePackage(packageURL: packageURL),
                manifest: manifest,
                hasVerifiedStaticManifest: true,
                nativeCodeWarning: "Track 2 Swift Theme package '\(packageURL.lastPathComponent)' runs swift build and loads the compiled renderer.dylib via dlopen with your full user privileges."
            )
        }

        let name = packageURL.lastPathComponent.isEmpty ? "ThemePackage" : packageURL.lastPathComponent
        let manifest = PurahPluginManifest(
            id: "unverified.native.theme.package.\(sanitizedIdentifierComponent(from: name))",
            displayName: "\(name) (Unverified Native Theme Package)",
            systemIcon: "exclamationmark.shield.fill",
            author: "Unverified Author",
            version: "Unverified",
            description: "No static theme.json was found in '\(name)'. Compiling this Swift Theme package (swift build) and loading its renderer.dylib (dlopen) executes unverified native code with your full user privileges.",
            defaultEdge: .right,
            preferredZone: .glance,
            defaultColorHex: "#FF453A",
            category: .systemService,
            permissions: [.shellExecution, .fileSystem],
            isCommunity: true
        )
        return ExternalExecutionReviewRequest(
            kind: .track2ThemePackage(packageURL: packageURL),
            manifest: manifest,
            hasVerifiedStaticManifest: false,
            nativeCodeWarning: "Unverified / Native Code Execution: no static theme.json was found. Compiling (swift build) and loading (dlopen) this Swift Theme package executes arbitrary native code with your full user privileges."
        )
    }

    private static func loadStaticPluginManifest(named filename: String, inside directory: URL) -> PurahPluginManifest? {
        guard let data = readBoundedStaticFile(named: filename, inside: directory, maxBytes: maxStaticManifestBytes) else {
            return nil
        }
        return try? JSONDecoder().decode(PurahPluginManifest.self, from: data)
    }

    private static func loadStaticThemePack(inside directory: URL) -> PurahThemePack? {
        guard let data = readBoundedStaticFile(
            named: ThemePackStore.bundleManifestFilename,
            inside: directory,
            maxBytes: ThemePackStore.maxThemePackBytes
        ) else {
            return nil
        }
        return try? JSONDecoder().decode(PurahThemePack.self, from: data)
    }

    private static func readBoundedStaticFile(named filename: String, inside directory: URL, maxBytes: Int) -> Data? {
        let fm = FileManager.default
        let canonicalDir = directory.standardizedFileURL.resolvingSymlinksInPath()
        let canonicalPrefix = canonicalDir.path.hasSuffix("/") ? canonicalDir.path : canonicalDir.path + "/"
        let candidate = canonicalDir.appendingPathComponent(filename, isDirectory: false)
        guard fm.fileExists(atPath: candidate.path) else { return nil }
        let resolved = candidate.standardizedFileURL.resolvingSymlinksInPath()
        guard resolved.path.hasPrefix(canonicalPrefix) else { return nil }
        if let fileSize = try? resolved.resourceValues(forKeys: [.fileSizeKey]).fileSize,
           fileSize > maxBytes {
            return nil
        }
        guard let data = try? Data(contentsOf: resolved), data.count <= maxBytes else {
            return nil
        }
        return data
    }

    private static func sanitizedIdentifierComponent(from raw: String) -> String {
        let allowed = raw.lowercased().map { ch -> Character in
            (ch.isASCII && (ch.isLetter || ch.isNumber || ch == "-" || ch == ".")) ? ch : "-"
        }
        let collapsed = String(allowed).trimmingCharacters(in: CharacterSet(charactersIn: "-."))
        return collapsed.isEmpty ? "artifact" : collapsed
    }
}

/// Headless external-plugin lifecycle used by Marketplace and Storage.
/// Shared because “rebuild from source” and “activate a reviewed build” are
/// state transitions, not view logic.
@MainActor
public final class ExternalPluginWorkflowCoordinator {
    public static let shared = ExternalPluginWorkflowCoordinator()

    /// Optional override for pre-execution consent (primarily for tests or custom hosts).
    public var defaultConsentHandler: (@MainActor (ExternalExecutionReviewRequest) async -> Bool)?

    public init(defaultConsentHandler: (@MainActor (ExternalExecutionReviewRequest) async -> Bool)? = nil) {
        self.defaultConsentHandler = defaultConsentHandler
    }

    /// Presents `SecurityConfirmationSheet` modally when running interactively.
    /// Fails closed (`false`) in headless or automated test environments when no
    /// explicit consent handler is supplied.
    public static func presentModalSecurityConfirmation(
        for request: ExternalExecutionReviewRequest
    ) async -> Bool {
        guard !PurahWorkspaceStore.isTestingEnvironment, let app = NSApp else {
            return false
        }
        var didConfirm = false
        let confirmTitle = request.kind.requiresCompilation
            ? "marketplace.review.trustAndBuild".localized
            : "marketplace.review.trustAndLoad".localized
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 480, height: 480),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.title = "marketplace.review.title".localized
        window.isReleasedWhenClosed = false
        let sheetView = SecurityConfirmationSheet(
            manifest: request.manifest,
            palette: ThemeManager.shared.palette,
            nativeCodeWarning: request.nativeCodeWarning,
            confirmButtonTitle: confirmTitle,
            onConfirm: {
                didConfirm = true
                app.stopModal(withCode: .OK)
                window.orderOut(nil)
            },
            onCancel: {
                didConfirm = false
                app.stopModal(withCode: .cancel)
                window.orderOut(nil)
            }
        )
        window.contentView = NSHostingView(rootView: sheetView)
        window.center()
        let response = app.runModal(for: window)
        window.orderOut(nil)
        return didConfirm && response == .OK
    }

    @discardableResult
    public func rebuildFromSource(
        packagePath: String,
        pullUpdates: Bool = true,
        store: PurahWorkspaceStore? = nil,
        requestConsent: (@MainActor (ExternalExecutionReviewRequest) async -> Bool)? = nil
    ) async throws -> any PurahPodPlugin {
        let packageURL = URL(fileURLWithPath: packagePath)
        let targetStore = store ?? PluginRegistry.shared.currentStore
        guard let targetStore else {
            throw PluginDynamicLoadError.fileNotFound("PurahWorkspaceStore")
        }

        if JSPluginLoader.isJSPluginDirectory(packageURL) {
            if pullUpdates {
                await PluginJITCompiler.shared.gitPullIfRepository(packageDir: packageURL)
            }
            let validated = try JSPluginLoader.validatePackage(at: packageURL)
            if JSPluginLoader.shared.isJSPlugin(id: validated.manifest.id) {
                return try JSPluginLoader.shared.reloadPlugin(id: validated.manifest.id, store: targetStore)
            }
            let plugin = try JSPluginLoader.shared.loadPlugin(from: packageURL, allowReplaceExisting: true)
            JSPluginLoader.shared.activateReviewedPlugin(plugin, store: targetStore)
            return plugin
        }

        // Static pre-consent gate BEFORE any `git pull`, `swift build`, or `dlopen`.
        let review = ExternalExecutionPreConsentInspector.inspectPluginPackage(
            at: packageURL,
            isRebuild: true
        )
        let approved: Bool
        if let requestConsent {
            approved = await requestConsent(review)
        } else if let defaultConsentHandler {
            approved = await defaultConsentHandler(review)
        } else {
            approved = await Self.presentModalSecurityConfirmation(for: review)
        }
        guard approved else {
            throw PluginDynamicLoadError.consentRequired(packageURL.lastPathComponent)
        }

        if pullUpdates {
            await PluginJITCompiler.shared.gitPullIfRepository(packageDir: packageURL)
        }
        return try await PluginJITCompiler.shared.buildAndLoad(
            packageDir: packageURL,
            store: targetStore,
            requestConsent: { _ in true }
        )
    }

    @discardableResult
    public func activateReviewedPlugin(
        _ staged: StagedPluginReview,
        store: PurahWorkspaceStore,
        jsLoader: JSPluginLoader = .shared,
        registry: PluginRegistry = .shared,
        packageInstaller: RemotePluginPackageInstaller = RemotePluginPackageInstaller()
    ) -> Bool {
        if staged.isJavaScriptPlugin, let jsPlugin = staged.plugin as? JSBackedPodPlugin {
            if let stagedArchive = staged.stagedArchiveInstall {
                do {
                    let installed = try packageInstaller.commitStagedInstall(stagedArchive)
                    let committedPlugin = try jsLoader.loadPlugin(
                        from: installed.artifactURL,
                        allowReplaceExisting: true,
                        registry: registry
                    )
                    jsLoader.activateReviewedPlugin(
                        committedPlugin,
                        store: store,
                        registry: registry
                    )
                    return true
                } catch {
                    jsLoader.unloadPlugin(id: jsPlugin.manifest.id)
                    packageInstaller.discardStagedDownload(stagedArchive)
                    DiagnosticLogger.shared.warn(
                        "JSPlugin",
                        "Failed to commit staged .purahplugin archive '\(jsPlugin.manifest.id)': \(error.localizedDescription)"
                    )
                    return false
                }
            }
            jsLoader.activateReviewedPlugin(jsPlugin, store: store, registry: registry)
            return true
        }
        guard let dylibURL = staged.dylibURL else { return false }
        PluginJITCompiler.shared.activateReviewedPlugin(
            staged.plugin,
            dylibURL: dylibURL,
            packageDir: staged.packageDir,
            store: store
        )
        return true
    }

    public func cancelStagedReview(
        _ staged: StagedPluginReview,
        jsLoader: JSPluginLoader = .shared,
        packageInstaller: RemotePluginPackageInstaller = RemotePluginPackageInstaller()
    ) {
        if staged.isJavaScriptPlugin {
            jsLoader.unloadPlugin(id: staged.manifest.id)
            if let stagedArchive = staged.stagedArchiveInstall {
                packageInstaller.discardStagedDownload(stagedArchive)
            }
        } else {
            PluginDynamicLoader.shared.unloadPlugin(id: staged.manifest.id)
        }
    }
}
