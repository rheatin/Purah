// Sources/PurahUI/Settings/Marketplace/PluginConfigureModalView.swift
import SwiftUI
import AppKit
import PurahCore

/// The configure sheet for an installed plugin, and the staged-review model that
/// feeds it.
///
/// Split out of `PluginMarketplaceView`; the review model is what the sheet
/// renders from, so the two travel together.

// MARK: - Plugin Configure Modal Sheet
@MainActor
public struct PluginConfigureModalView: View {
    public let pluginId: String
    public let store: PurahWorkspaceStore
    public let palette: ThemePalette
    public let onDismiss: () -> Void
    @Environment(\.colorScheme) private var colorScheme

    private var tokens: PurahSurfaceTokens {
        PurahSurfaceTokens(colorScheme: colorScheme)
    }

    public var body: some View {
        VStack(spacing: 0) {
            // Header
            HStack {
                Label("Plugin Configuration", systemImage: "gearshape.2.fill")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundColor(tokens.hudPrimaryInk)
                Spacer()
                Button("Done") {
                    onDismiss()
                }
                .buttonStyle(.tactile)
                .font(.system(size: 11, weight: .semibold))
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)

            Divider()
                .background(palette.borderColor.opacity(0.4))

            // The rail is the index; this sheet is only the pod's detail page.
            PodSettingsPage(store: store, pluginId: pluginId)
        }
        .frame(width: 580, height: 500)
        .background(palette.background)
    }
}

// MARK: - Staged External Plugin Review Model
public struct StagedPluginReview: Identifiable {
    public var id: String { plugin.manifest.id }
    public let plugin: any PurahPodPlugin
    public let dylibURL: URL?
    public let packageDir: URL?
    public let isJavaScriptPlugin: Bool
    public let stagedArchiveInstall: StagedRemotePluginDownload?

    public var manifest: PurahPluginManifest { plugin.manifest }

    public init(
        plugin: any PurahPodPlugin,
        dylibURL: URL? = nil,
        packageDir: URL?,
        isJavaScriptPlugin: Bool = false,
        stagedArchiveInstall: StagedRemotePluginDownload? = nil
    ) {
        self.plugin = plugin
        self.dylibURL = dylibURL
        self.packageDir = packageDir
        self.isJavaScriptPlugin = isJavaScriptPlugin
        self.stagedArchiveInstall = stagedArchiveInstall
    }
}
