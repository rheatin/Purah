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
        let manifest = PluginRegistry.shared.manifest(for: pluginId)
        VStack(spacing: 0) {
            // Header
            HStack(spacing: 10) {
                if let manifest {
                    let accent = palette.podColor(for: manifest.id, store: store)
                    ZStack {
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(accent.opacity(0.16))
                            .frame(width: 28, height: 28)
                            .overlay(
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .stroke(accent.opacity(0.45), lineWidth: 1)
                            )
                        Image(systemName: manifest.systemIcon)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundColor(accent)
                    }

                    VStack(alignment: .leading, spacing: 1) {
                        HStack(spacing: 6) {
                            Text(manifest.displayName)
                                .font(.system(size: 14, weight: .bold))
                                .foregroundColor(tokens.hudPrimaryInk)
                                .lineLimit(1)
                            Text("v\(manifest.version)")
                                .font(tokens.monoFont(size: 9.5, weight: .medium))
                                .foregroundColor(tokens.hudSecondaryInk)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(Capsule().fill(tokens.controlFill))
                        }
                        Text(SettingsUXCopy.text("marketplace.configure.title", "Plugin Configuration"))
                            .font(.caption2)
                            .foregroundColor(tokens.hudSecondaryInk)
                    }
                } else {
                    Label(
                        SettingsUXCopy.text("marketplace.configure.title", "Plugin Configuration"),
                        systemImage: "gearshape.2.fill"
                    )
                    .font(.system(size: 14, weight: .bold))
                    .foregroundColor(tokens.hudPrimaryInk)
                }

                Spacer()

                Button(SettingsUXCopy.text("marketplace.configure.done", "Done")) {
                    onDismiss()
                }
                .buttonStyle(.tactile)
                .font(.system(size: 11, weight: .semibold))
                .keyboardShortcut(.cancelAction)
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
