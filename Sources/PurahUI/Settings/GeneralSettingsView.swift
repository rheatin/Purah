// Sources/PurahUI/Settings/GeneralSettingsView.swift
import SwiftUI
import AppKit
import UniformTypeIdentifiers
import PurahCore

public struct GeneralSettingsView: View {
    public let store: PurahWorkspaceStore
    private let onBrowseThemesInMarket: (() -> Void)?

    @State private var showingResetAlert = false
    @State private var showingOnboardingAlert = false
    @State private var statusMessage: String?
    @State private var isErrorMessage = false
    @Environment(\.colorScheme) private var colorScheme
    private var tokens: PurahSurfaceTokens {
        PurahSurfaceTokens(colorScheme: colorScheme)
    }
    /// Bound straight to the updater's key so the toggle and the launch check
    /// can never disagree about whether auto-checking is on.
    @AppStorage(AppUpdaterManager.autoCheckDefaultsKey) private var autoCheckUpdates = true

    private var theme: ThemeManager {
        ThemeManager.shared
    }

    public init(
        store: PurahWorkspaceStore,
        onBrowseThemesInMarket: (() -> Void)? = nil
    ) {
        self.store = store
        self.onBrowseThemesInMarket = onBrowseThemesInMarket
    }

    public var body: some View {
        let palette = theme.palette

        ScrollView(.vertical, showsIndicators: true) {
            VStack(spacing: 20) {
                // Top Header
                HStack(alignment: .center) {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 8) {
                            Image(systemName: "gearshape.fill")
                                .foregroundColor(.secondary)
                                .font(.title2)
                            Text("general.title".localized)
                                .font(.title3.weight(.bold))
                                .foregroundColor(tokens.hudPrimaryInk)
                                .lineLimit(1)
                        }
                        Text("general.subtitle".localized)
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                    }
                    Spacer()
                }
                .padding(.horizontal, 4)

                // 1. Language & Regional Card
                PurahSettingsCard(title: "interaction.language.card".localized, icon: "globe", usesNeutralIcon: true) {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("interaction.language.title".localized)
                                .font(tokens.bodyFont(size: 11.5, weight: .medium))
                                .foregroundColor(tokens.hudPrimaryInk)
                            Text("interaction.language.subtitle".localized)
                                .font(.caption2)
                                .foregroundColor(.secondary)
                        }
                        Spacer()
                        PurahThemedMenuPicker(
                            options: AppLanguage.allCases,
                            selection: Binding(
                                get: { LocalizationManager.shared.currentLanguage },
                                set: { LocalizationManager.shared.currentLanguage = $0 }
                            ),
                            titleForOption: { $0.displayName }
                        )
                    }
                }

                // 1b. Appearance Mode Card (System / Dark / Light)
                PurahSettingsCard(title: "general.appearance.card".localized, icon: "circle.lefthalf.filled", usesNeutralIcon: true) {
                    VStack(alignment: .leading, spacing: 10) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("general.appearance.title".localized)
                                .font(tokens.bodyFont(size: 11.5, weight: .medium))
                                .foregroundColor(tokens.hudPrimaryInk)
                            Text("general.appearance.subtitle".localized)
                                .font(.caption2)
                                .foregroundColor(.secondary)
                        }
                        PurahThemedSegmentedPicker(
                            options: AppAppearanceMode.allCases,
                            selection: Binding(
                                get: { ThemeManager.shared.appearanceMode },
                                set: { ThemeManager.shared.appearanceMode = $0 }
                            ),
                            titleForOption: { $0.localizationKey.localized },
                            iconForOption: { $0.systemIcon }
                        )
                        themeSummaryRow
                    }
                }

                // 2. Display & Multi-Monitor Card
                PurahSettingsCard(title: "general.display.card".localized, icon: "display.2", usesNeutralIcon: true) {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("general.display.title".localized)
                                .font(tokens.bodyFont(size: 11.5, weight: .medium))
                                .foregroundColor(tokens.hudPrimaryInk)
                            Text("general.display.subtitle".localized)
                                .font(.caption2)
                                .foregroundColor(.secondary)
                        }
                        Spacer()
                        PurahThemedMenuPicker(
                            options: DisplayTargetMode.allCases,
                            selection: Binding(
                                get: { store.displayTargetMode },
                                set: {
                                    store.displayTargetMode = $0
                                    store.savePersistentState()
                                }
                            ),
                            titleForOption: { $0.localizedDisplayName }
                        )
                    }
                }

                // 3. Startup & Interactive Guide Card
                PurahSettingsCard(title: "general.startup.card".localized, icon: "sparkles", usesNeutralIcon: true) {
                    VStack(alignment: .leading, spacing: 14) {
                        // Launch at Login
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("general.startup.launchAtLogin.title".localized)
                                    .font(tokens.bodyFont(size: 11.5, weight: .medium))
                                    .foregroundColor(tokens.hudPrimaryInk)
                                Text("general.startup.launchAtLogin.subtitle".localized)
                                    .font(.caption2)
                                    .foregroundColor(.secondary)
                            }
                            Spacer()
                            Toggle("", isOn: Binding(
                                get: { LaunchAtLoginService.shared.isEnabled },
                                set: { LaunchAtLoginService.shared.setEnabled($0) }
                            ))
                            .toggleStyle(.switch)
                            .labelsHidden()
                            .purahRowAccessibility("general.startup.launchAtLogin.title".localized, detail: "general.startup.launchAtLogin.subtitle".localized)
                        }

                        Divider()

                        // Interactive Panoramic Guide
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("general.startup.onboarding.title".localized)
                                    .font(tokens.bodyFont(size: 11.5, weight: .medium))
                                    .foregroundColor(tokens.hudPrimaryInk)
                                Text("general.startup.onboarding.subtitle".localized)
                                    .font(.caption2)
                                    .foregroundColor(.secondary)
                            }
                            Spacer()
                            Button {
                                // The guide turns every pod off and the current
                                // layout is not kept, so this is not a "replay".
                                showingOnboardingAlert = true
                            } label: {
                                Text("general.startup.onboarding.button".localized)
                                    .font(.system(size: 12, weight: .semibold))
                                    .padding(.horizontal, 11)
                                    .padding(.vertical, 6)
                                    .background(Color.primary)
                                    .foregroundColor(Color(nsColor: .windowBackgroundColor))
                                    .cornerRadius(8)
                            }
                            .buttonStyle(.tactile)
                        }

                        Divider()

                        // Update Check
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("general.startup.autoUpdate.title".localized)
                                    .font(tokens.bodyFont(size: 11.5, weight: .medium))
                                    .foregroundColor(tokens.hudPrimaryInk)
                                Text("general.startup.autoUpdate.subtitle".localized)
                                    .font(.caption2)
                                    .foregroundColor(.secondary)
                            }
                            Spacer()
                            Toggle("", isOn: $autoCheckUpdates)
                                .toggleStyle(.switch)
                                .labelsHidden()
                                .purahRowAccessibility("general.startup.autoUpdate.title".localized, detail: "general.startup.autoUpdate.subtitle".localized)
                        }
                    }
                }

                // 4. Global Hotkeys & Freeze Mode Card
                PurahSettingsCard(title: "interaction.hotkeys.card".localized, icon: "keyboard.fill", usesNeutralIcon: true) {
                    VStack(alignment: .leading, spacing: 14) {
                        Text("interaction.hotkeys.description".localized)
                            .font(.caption)
                            .foregroundColor(.secondary)

                        KeyboardShortcutRecorderView(store: store)

                        Divider()

                        KeyboardShortcutRecorderView(store: store, target: .sculptor)
                    }
                }

                // 4. Configuration & Backup Card
                PurahSettingsCard(title: "general.config.card".localized, icon: "slider.horizontal.2.gobackward", usesNeutralIcon: true) {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("general.config.subtitle".localized)
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .lineLimit(nil)

                        HStack(spacing: 10) {
                            Button {
                                exportConfig()
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: "square.and.arrow.up")
                                    Text("general.config.export".localized)
                                }
                                .font(tokens.bodyFont(size: 11.5, weight: .medium))
                                .padding(.horizontal, 12)
                                .padding(.vertical, 7)
                                .background(palette.surfaceBackground.opacity(0.8))
                                .foregroundColor(tokens.hudPrimaryInk)
                                .cornerRadius(8)
                                .overlay(
                                    RoundedRectangle(cornerRadius: 8)
                                        .stroke(palette.borderColor.opacity(0.5), lineWidth: 1)
                                )
                            }
                            .buttonStyle(.tactile)

                            Button {
                                importConfig()
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: "square.and.arrow.down")
                                    Text("general.config.import".localized)
                                }
                                .font(tokens.bodyFont(size: 11.5, weight: .medium))
                                .padding(.horizontal, 12)
                                .padding(.vertical, 7)
                                .background(palette.surfaceBackground.opacity(0.8))
                                .foregroundColor(tokens.hudPrimaryInk)
                                .cornerRadius(8)
                                .overlay(
                                    RoundedRectangle(cornerRadius: 8)
                                        .stroke(palette.borderColor.opacity(0.5), lineWidth: 1)
                                )
                            }
                            .buttonStyle(.tactile)

                            Spacer()

                            Button {
                                showingResetAlert = true
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: "arrow.counterclockwise")
                                    Text("general.config.reset".localized)
                                }
                                .font(tokens.bodyFont(size: 11.5, weight: .medium))
                                .padding(.horizontal, 12)
                                .padding(.vertical, 7)
                                .background(tokens.dangerAccent.opacity(0.12))
                                .foregroundColor(tokens.dangerAccent)
                                .cornerRadius(8)
                                .overlay(
                                    RoundedRectangle(cornerRadius: 8)
                                        .stroke(tokens.dangerAccent.opacity(0.4), lineWidth: 1)
                                )
                            }
                            .buttonStyle(.tactile)
                        }

                        if let statusMessage {
                            Text(statusMessage)
                                .font(.caption2)
                                .foregroundColor(isErrorMessage ? tokens.dangerAccent : palette.primaryAccent)
                                .transition(.opacity)
                        }
                    }
                }
            }
            .padding(24)
            .frame(maxWidth: 900, alignment: .topLeading)
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .frame(minHeight: 560)
        .alert(
            "general.config.resetConfirmTitle".localized,
            isPresented: $showingResetAlert
        ) {
            Button("general.config.reset".localized, role: .destructive) {
                resetToDefaults()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("general.config.resetConfirmMessage".localized)
        }
        .alert(
            "general.startup.onboarding.confirmTitle".localized,
            isPresented: $showingOnboardingAlert
        ) {
            Button("general.startup.onboarding.button".localized) {
                store.startInteractiveOnboarding(clearAllPods: false)
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("general.startup.onboarding.confirmMessage".localized)
        }
    }

    private func exportConfig() {
        let savePanel = NSSavePanel()
        savePanel.allowedContentTypes = [.json]
        PurahExportPathManager.configureSavePanel(savePanel, suggestedFileName: "Purah-Config.json")

        let response = savePanel.runModal()
        guard response == .OK, let url = savePanel.url else { return }

        PurahExportPathManager.updateLastDirectory(from: url)

        do {
            let data = try PurahConfigBackupManager.exportBackupData(
                from: store,
                themeStore: ThemeManager.shared.packStore
            )
            try data.write(to: url, options: .atomic)
            withAnimation {
                isErrorMessage = false
                statusMessage = "Configuration exported successfully to \(url.lastPathComponent)"
            }
        } catch {
            withAnimation {
                isErrorMessage = true
                statusMessage = "Export failed: \(error.localizedDescription)"
            }
        }
    }

    private func importConfig() {
        let openPanel = NSOpenPanel()
        openPanel.allowedContentTypes = [.json]
        openPanel.canChooseFiles = true
        openPanel.canChooseDirectories = false
        openPanel.allowsMultipleSelection = false
        openPanel.directoryURL = PurahExportPathManager.resolveDefaultDirectory()

        let response = openPanel.runModal()
        guard response == .OK, let url = openPanel.url else { return }

        PurahExportPathManager.updateLastDirectory(from: url)

        do {
            let data = try Data(contentsOf: url)
            try PurahConfigBackupManager.importBackupData(
                data,
                into: store,
                themeStore: ThemeManager.shared.packStore
            )
            ThemeManager.shared.reloadFromDefaults()
            withAnimation {
                isErrorMessage = false
                statusMessage = "Configuration successfully imported from \(url.lastPathComponent)"
            }
        } catch {
            withAnimation {
                isErrorMessage = true
                statusMessage = "Import failed: \(error.localizedDescription)"
            }
        }
    }

    private func resetToDefaults() {
        PurahConfigBackupManager.resetToFactoryDefaults(store: store, triggerOnboarding: true)
        withAnimation {
            isErrorMessage = false
            statusMessage = "Reset to factory defaults completed"
        }
        ThemeManager.shared.reloadFromDefaults()
    }

    @ViewBuilder
    private var themeSummaryRow: some View {
        let pack = ThemeManager.shared.activeThemePack

        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(pack.name)
                    .font(.system(size: 11.5, weight: .semibold, design: tokens.fontDesign))
                    .foregroundColor(tokens.hudPrimaryInk)
                if !pack.summary.isEmpty {
                    Text(pack.summary)
                        .font(.caption2)
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            HStack(spacing: 5) {
                ForEach([tokens.surface0, tokens.surface2, tokens.primaryAccent, tokens.warningAccent].indices, id: \.self) { index in
                    let color = [tokens.surface0, tokens.surface2, tokens.primaryAccent, tokens.warningAccent][index]
                    Circle()
                        .fill(color)
                        .frame(width: 10, height: 10)
                        .overlay(Circle().stroke(Color.primary.opacity(0.24), lineWidth: 1))
                }
            }
            if onBrowseThemesInMarket != nil {
                Button {
                    onBrowseThemesInMarket?()
                } label: {
                    HStack(spacing: 4) {
                        Text("general.theme.browseMarket".localized)
                            .font(tokens.bodyFont(size: 10.5, weight: .semibold))
                        Image(systemName: "chevron.right")
                            .font(.system(size: 8.5, weight: .bold))
                    }
                    .foregroundColor(tokens.primaryAccent.adaptiveInk(for: colorScheme))
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4.5)
                    .background(tokens.controlFill)
                    .clipShape(RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.controlRadius), style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.controlRadius), style: .continuous)
                            .stroke(tokens.cardBorder, lineWidth: 1)
                    )
                }
                .buttonStyle(.tactile)
            }
        }
        .padding(.top, 2)

        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("general.theme.monochrome".localized)
                    .font(tokens.bodyFont(size: 11.5, weight: .medium))
                    .foregroundColor(tokens.hudPrimaryInk)
                Text("general.theme.monochrome.subtitle".localized)
                    .font(.caption2)
                    .foregroundColor(.secondary)
                    .lineLimit(2)
            }
            Spacer(minLength: 16)
            Toggle("", isOn: Binding(
                get: { ThemeManager.shared.forceMonochromePods },
                set: { ThemeManager.shared.forceMonochromePods = $0 }
            ))
            .labelsHidden()
            .toggleStyle(.switch)
            .tint(tokens.primaryAccent)
            .accessibilityLabel("general.theme.monochrome".localized)
        }
    }

}
