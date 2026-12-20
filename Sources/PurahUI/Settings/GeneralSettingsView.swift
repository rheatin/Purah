// Sources/PurahUI/Settings/GeneralSettingsView.swift
import SwiftUI
import AppKit
import UniformTypeIdentifiers
import PurahCore

@MainActor
enum GeneralUpdaterStatusSummary {
    enum Tone: Equatable {
        case neutral
        case ok
        case accent
        case warning
    }

    struct Display: Equatable {
        let text: String
        let tone: Tone
        let installRelease: AppReleaseInfo?
        let downloadURL: URL?
    }

    static func resolve(state: UpdateCheckState, isChecking: Bool) -> Display? {
        if isChecking {
            return Display(
                text: SettingsUXCopy.text("general.updater.checking", "Checking for updates…"),
                tone: .neutral,
                installRelease: nil,
                downloadURL: nil
            )
        }
        switch state {
        case .idle:
            return nil
        case .checking:
            return Display(
                text: SettingsUXCopy.text("general.updater.checking", "Checking for updates…"),
                tone: .neutral,
                installRelease: nil,
                downloadURL: nil
            )
        case .upToDate(let version):
            return Display(
                text: SettingsUXCopy.format("general.updater.upToDate", "Up to date (v%@)", version),
                tone: .ok,
                installRelease: nil,
                downloadURL: nil
            )
        case .updateAvailable(let release):
            return Display(
                text: SettingsUXCopy.format("general.updater.available", "Update available: v%@", release.version),
                tone: .accent,
                installRelease: release,
                downloadURL: nil
            )
        case .manualUpdateRequired(let release, _):
            return Display(
                text: SettingsUXCopy.format("general.updater.manualRequired", "v%@ available (manual install required)", release.version),
                tone: .warning,
                installRelease: nil,
                downloadURL: release.downloadURL
            )
        case .downloading(let progress):
            return Display(
                text: SettingsUXCopy.format("general.updater.downloading", "Downloading update (%d%%)…", Int((progress * 100).rounded())),
                tone: .accent,
                installRelease: nil,
                downloadURL: nil
            )
        case .installing:
            return Display(
                text: SettingsUXCopy.text("general.updater.installing", "Installing update…"),
                tone: .accent,
                installRelease: nil,
                downloadURL: nil
            )
        case .failed(let error):
            return Display(
                text: SettingsUXCopy.format("general.updater.failed", "Update check failed: %@", error),
                tone: .warning,
                installRelease: nil,
                downloadURL: nil
            )
        }
    }
}

public struct GeneralSettingsView: View {
    public let store: PurahWorkspaceStore
    private let onBrowseThemesInMarket: (() -> Void)?
    private let previewAppearanceCardOnly: Bool

    @State private var showingResetAlert = false
    @State private var showingOnboardingAlert = false
    @State private var statusMessage: String?
    @State private var lastExportedURL: URL?
    @State private var isErrorMessage = false
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var tokens: PurahSurfaceTokens {
        PurahSurfaceTokens(colorScheme: colorScheme)
    }
    private var theme: ThemeManager {
        ThemeManager.shared
    }

    public init(
        store: PurahWorkspaceStore,
        onBrowseThemesInMarket: (() -> Void)? = nil
    ) {
        self.store = store
        self.onBrowseThemesInMarket = onBrowseThemesInMarket
        self.previewAppearanceCardOnly = false
    }

    internal init(
        store: PurahWorkspaceStore,
        onBrowseThemesInMarket: (() -> Void)? = nil,
        previewAppearanceCardOnly: Bool
    ) {
        self.store = store
        self.onBrowseThemesInMarket = onBrowseThemesInMarket
        self.previewAppearanceCardOnly = previewAppearanceCardOnly
    }

    public var body: some View {
        if previewAppearanceCardOnly {
            appearanceSettingsCard
        } else {
            fullSettingsBody
        }
    }

    private var fullSettingsBody: some View {
        let palette = theme.palette

        return ScrollView(.vertical, showsIndicators: true) {
            VStack(spacing: 20) {
                // Top Header
                HStack(alignment: .center) {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 8) {
                            Image(systemName: "gearshape.fill")
                                .foregroundColor(tokens.hudSecondaryInk)
                                .font(.title2)
                            Text("general.title".localized)
                                .font(.title3.weight(.bold))
                                .foregroundColor(tokens.hudPrimaryInk)
                                .lineLimit(1)
                        }
                        Text("general.subtitle".localized)
                            .font(.subheadline)
                            .foregroundColor(tokens.hudSecondaryInk)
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
                                .foregroundColor(tokens.hudSecondaryInk)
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
                appearanceSettingsCard

                // 2. Display & Multi-Monitor Card
                PurahSettingsCard(title: "general.display.card".localized, icon: "display.2", usesNeutralIcon: true) {
                    VStack(alignment: .leading, spacing: 14) {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("general.display.title".localized)
                                    .font(tokens.bodyFont(size: 11.5, weight: .medium))
                                    .foregroundColor(tokens.hudPrimaryInk)
                                Text("general.display.subtitle".localized)
                                    .font(.caption2)
                                    .foregroundColor(tokens.hudSecondaryInk)
                            }
                            Spacer()
                            PurahThemedMenuPicker(
                                options: DisplayTargetMode.allCases,
                                selection: Binding(
                                    get: { store.displayTargetMode },
                                    set: {
                                        store.displayTargetMode = $0
                                        store.savePersistentState()
                                        store.onWindowsRebuildNeeded?()
                                    }
                                ),
                                titleForOption: { $0.localizedDisplayName }
                            )
                        }

                        Divider()

                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("general.display.fullScreenSpaces.title".localized)
                                    .font(tokens.bodyFont(size: 11.5, weight: .medium))
                                    .foregroundColor(tokens.hudPrimaryInk)
                                Text("general.display.fullScreenSpaces.subtitle".localized)
                                    .font(.caption2)
                                    .foregroundColor(tokens.hudSecondaryInk)
                            }
                            Spacer()
                            Toggle("", isOn: Binding(
                                get: { store.showInFullScreenSpaces },
                                set: { store.showInFullScreenSpaces = $0 }
                            ))
                            .toggleStyle(.switch)
                            .labelsHidden()
                            .purahRowAccessibility(
                                "general.display.fullScreenSpaces.title".localized,
                                detail: "general.display.fullScreenSpaces.subtitle".localized
                            )
                        }
                    }
                }

                // 3. Startup & Interactive Guide Card
                PurahSettingsCard(title: "general.startup.card".localized, icon: "sparkles", usesNeutralIcon: true) {
                    VStack(alignment: .leading, spacing: 14) {
                        // Launch at Login
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("general.startup.launchAtLogin.title".localized)
                                        .font(tokens.bodyFont(size: 11.5, weight: .medium))
                                        .foregroundColor(tokens.hudPrimaryInk)
                                    Text("general.startup.launchAtLogin.subtitle".localized)
                                        .font(.caption2)
                                        .foregroundColor(tokens.hudSecondaryInk)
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

                            if LaunchAtLoginService.shared.statusDescription.hasPrefix("Status:") {
                                HStack(spacing: 8) {
                                    Image(systemName: "exclamationmark.triangle.fill")
                                        .font(.system(size: 9.5))
                                        .foregroundColor(tokens.warningAccent)
                                    Text(LaunchAtLoginService.shared.statusDescription)
                                        .font(.caption2)
                                        .foregroundColor(tokens.warningAccent)
                                        .fixedSize(horizontal: false, vertical: true)
                                    Spacer(minLength: 4)
                                    Button("permissions.action.openLoginItems".localized) {
                                        PermissionManager.shared.openSystemSettings(for: "LoginItems")
                                    }
                                    .buttonStyle(.plain)
                                    .font(tokens.bodyFont(size: 10.5, weight: .semibold))
                                    .foregroundColor(palette.primaryAccent)
                                }
                                .padding(.horizontal, 8)
                                .padding(.vertical, 5)
                                .background(tokens.warningAccent.opacity(0.10))
                                .cornerRadius(6)
                            }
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
                                    .foregroundColor(tokens.hudSecondaryInk)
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
                                    .background(tokens.hudPrimaryInk)
                                    .foregroundColor(tokens.surface1)
                                    .cornerRadius(8)
                            }
                            .buttonStyle(.tactile)
                        }

                        Divider()

                        // Update Check
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(spacing: 10) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("general.startup.autoUpdate.title".localized)
                                        .font(tokens.bodyFont(size: 11.5, weight: .medium))
                                        .foregroundColor(tokens.hudPrimaryInk)
                                    Text("general.startup.autoUpdate.subtitle".localized)
                                        .font(.caption2)
                                        .foregroundColor(tokens.hudSecondaryInk)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                                Spacer(minLength: 8)

                                Button {
                                    Task { @MainActor in
                                        await AppUpdaterManager.shared.checkForUpdates(force: true)
                                    }
                                } label: {
                                    HStack(spacing: 5) {
                                        if AppUpdaterManager.shared.isChecking {
                                            ProgressView()
                                                .controlSize(.mini)
                                        } else {
                                            Image(systemName: "arrow.triangle.2.circlepath")
                                                .font(.system(size: 10, weight: .semibold))
                                        }
                                        Text(SettingsUXCopy.text("general.updater.checkNow", "Check Now"))
                                            .font(tokens.bodyFont(size: 11, weight: .semibold))
                                    }
                                    .foregroundColor(tokens.hudPrimaryInk)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 5)
                                    .background(tokens.controlFill)
                                    .cornerRadius(CGFloat(tokens.geometry.controlRadius))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.controlRadius), style: .continuous)
                                            .stroke(tokens.cardBorder, lineWidth: 1)
                                    )
                                }
                                .buttonStyle(.tactile)
                                .disabled(AppUpdaterManager.shared.isChecking)
                                .help(SettingsUXCopy.text("general.updater.checkNowHelp", "Check for a newer Purah release now"))

                                Toggle("", isOn: Binding(
                                    get: { AppUpdaterManager.shared.isAutoCheckEnabled },
                                    set: { AppUpdaterManager.shared.isAutoCheckEnabled = $0 }
                                ))
                                .toggleStyle(.switch)
                                .labelsHidden()
                                .purahRowAccessibility("general.startup.autoUpdate.title".localized, detail: "general.startup.autoUpdate.subtitle".localized)
                            }

                            if let status = GeneralUpdaterStatusSummary.resolve(
                                state: AppUpdaterManager.shared.state,
                                isChecking: AppUpdaterManager.shared.isChecking
                            ) {
                                let statusTint: Color = {
                                    switch status.tone {
                                    case .neutral: return tokens.hudSecondaryInk
                                    case .ok: return tokens.successAccent
                                    case .accent: return palette.primaryAccent
                                    case .warning: return tokens.warningAccent
                                    }
                                }()

                                HStack(spacing: 6) {
                                    Image(
                                        systemName: status.tone == .ok
                                            ? "checkmark.circle.fill"
                                            : (status.tone == .warning ? "exclamationmark.triangle.fill" : "arrow.down.circle.fill")
                                    )
                                    .font(.system(size: 9.5))
                                    .foregroundColor(statusTint)

                                    Text(status.text)
                                        .font(.caption2)
                                        .foregroundColor(statusTint)
                                        .fixedSize(horizontal: false, vertical: true)

                                    Spacer(minLength: 4)

                                    if let release = status.installRelease {
                                        Button("updater.button.updateRestart".localized) {
                                            Task { @MainActor in
                                                await AppUpdaterManager.shared.downloadAndInstall(release: release)
                                            }
                                        }
                                        .buttonStyle(.plain)
                                        .font(tokens.bodyFont(size: 10.5, weight: .semibold))
                                        .foregroundColor(palette.primaryAccent)
                                    } else if let downloadURL = status.downloadURL {
                                        Button(SettingsUXCopy.text("general.updater.openDownload", "Download…")) {
                                            NSWorkspace.shared.open(downloadURL)
                                        }
                                        .buttonStyle(.plain)
                                        .font(tokens.bodyFont(size: 10.5, weight: .semibold))
                                        .foregroundColor(palette.primaryAccent)
                                    }
                                }
                                .padding(.horizontal, 8)
                                .padding(.vertical, 5)
                                .background(statusTint.opacity(0.09))
                                .cornerRadius(6)
                            }
                        }
                    }
                }

                // 4. Global Hotkeys & Freeze Mode Card
                PurahSettingsCard(title: "interaction.hotkeys.card".localized, icon: "keyboard.fill", usesNeutralIcon: true) {
                    VStack(alignment: .leading, spacing: 14) {
                        Text("interaction.hotkeys.description".localized)
                            .font(.caption)
                            .foregroundColor(tokens.hudSecondaryInk)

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
                            .foregroundColor(tokens.hudSecondaryInk)
                            .lineLimit(nil)

                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 10) {
                                configPrimaryButtons(palette: palette)
                                Spacer(minLength: 8)
                                configResetButton
                            }
                            VStack(alignment: .leading, spacing: 8) {
                                HStack(spacing: 10) {
                                    configPrimaryButtons(palette: palette)
                                }
                                configResetButton
                            }
                        }

                        if let statusMessage {
                            let bannerTint = isErrorMessage ? tokens.dangerAccent : tokens.successAccent
                            HStack(spacing: 8) {
                                Image(systemName: isErrorMessage ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                                    .font(.system(size: 10.5))
                                    .foregroundColor(bannerTint)

                                Text(statusMessage)
                                    .font(.caption2)
                                    .foregroundColor(tokens.hudPrimaryInk)
                                    .fixedSize(horizontal: false, vertical: true)

                                Spacer(minLength: 4)

                                if let exportedURL = lastExportedURL, !isErrorMessage {
                                    Button(SettingsUXCopy.text("general.config.revealInFinder", "Reveal in Finder")) {
                                        NSWorkspace.shared.activateFileViewerSelecting([exportedURL])
                                    }
                                    .buttonStyle(.plain)
                                    .font(tokens.bodyFont(size: 10.5, weight: .semibold))
                                    .foregroundColor(palette.primaryAccent)
                                }

                                Button {
                                    withAnimation(reduceMotion ? nil : PurahMotionPolicy.hover) {
                                        self.statusMessage = nil
                                        self.lastExportedURL = nil
                                    }
                                } label: {
                                    Image(systemName: "xmark")
                                        .font(.system(size: 8.5, weight: .bold))
                                        .foregroundColor(tokens.hudSecondaryInk)
                                }
                                .buttonStyle(.plain)
                                .help(SettingsUXCopy.text("general.config.dismissStatus", "Dismiss status message"))
                                .accessibilityLabel(SettingsUXCopy.text("general.config.dismissStatus", "Dismiss status message"))
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(bannerTint.opacity(0.10))
                            .cornerRadius(6)
                            .overlay(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .stroke(bannerTint.opacity(0.30), lineWidth: 1)
                            )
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
            Button("common.cancel".localized, role: .cancel) {}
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
            Button("common.cancel".localized, role: .cancel) {}
        } message: {
            Text("general.startup.onboarding.confirmMessage".localized)
        }
    }

    @ViewBuilder
    private func configPrimaryButtons(palette: ThemePalette) -> some View {
        Button {
            exportPortableBackup()
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "archivebox.fill")
                Text("general.config.exportArchive".localized)
            }
            .font(tokens.bodyFont(size: 11.5, weight: .medium))
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(palette.primaryAccent.opacity(0.14))
            .foregroundColor(tokens.hudPrimaryInk)
            .cornerRadius(8)
            .overlay(
                RoundedRectangle(cornerRadius: 8)
                    .stroke(palette.primaryAccent.opacity(0.45), lineWidth: 1)
            )
        }
        .buttonStyle(.tactile)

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
            .background(tokens.controlFill)
            .foregroundColor(tokens.hudPrimaryInk)
            .cornerRadius(8)
            .overlay(
                RoundedRectangle(cornerRadius: 8)
                    .stroke(tokens.cardBorder, lineWidth: 1)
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
            .background(tokens.controlFill)
            .foregroundColor(tokens.hudPrimaryInk)
            .cornerRadius(8)
            .overlay(
                RoundedRectangle(cornerRadius: 8)
                    .stroke(tokens.cardBorder, lineWidth: 1)
            )
        }
        .buttonStyle(.tactile)
    }

    private var configResetButton: some View {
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

    private static var portableBackupUTType: UTType {
        UTType(filenameExtension: PurahConfigBackupManager.archiveFileExtension) ?? .zip
    }

    private func exportPortableBackup() {
        let savePanel = NSSavePanel()
        savePanel.allowedContentTypes = [Self.portableBackupUTType]
        PurahExportPathManager.configureSavePanel(
            savePanel,
            suggestedFileName: "Purah-Backup.\(PurahConfigBackupManager.archiveFileExtension)"
        )

        let response = savePanel.runModal()
        guard response == .OK, let url = savePanel.url else { return }

        PurahExportPathManager.updateLastDirectory(from: url)

        do {
            _ = try PurahConfigBackupManager.exportPortableArchive(
                to: url,
                from: store,
                themeStore: ThemeManager.shared.packStore
            )
            withAnimation(reduceMotion ? nil : PurahMotionPolicy.surface) {
                isErrorMessage = false
                lastExportedURL = url
                statusMessage = SettingsUXCopy.format(
                    "general.config.status.exportedArchive",
                    "Portable backup exported to %@",
                    url.lastPathComponent
                )
            }
        } catch {
            withAnimation(reduceMotion ? nil : PurahMotionPolicy.surface) {
                isErrorMessage = true
                lastExportedURL = nil
                statusMessage = SettingsUXCopy.format(
                    "general.config.status.exportFailed",
                    "Export failed: %@",
                    error.localizedDescription
                )
            }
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
            withAnimation(reduceMotion ? nil : PurahMotionPolicy.surface) {
                isErrorMessage = false
                lastExportedURL = url
                statusMessage = SettingsUXCopy.format(
                    "general.config.status.exportedConfig",
                    "Configuration exported to %@",
                    url.lastPathComponent
                )
            }
        } catch {
            withAnimation(reduceMotion ? nil : PurahMotionPolicy.surface) {
                isErrorMessage = true
                lastExportedURL = nil
                statusMessage = SettingsUXCopy.format(
                    "general.config.status.exportFailed",
                    "Export failed: %@",
                    error.localizedDescription
                )
            }
        }
    }

    private func importConfig() {
        let openPanel = NSOpenPanel()
        openPanel.allowedContentTypes = [Self.portableBackupUTType, .json]
        openPanel.canChooseFiles = true
        openPanel.canChooseDirectories = false
        openPanel.allowsMultipleSelection = false
        openPanel.directoryURL = PurahExportPathManager.resolveDefaultDirectory()

        let response = openPanel.runModal()
        guard response == .OK, let url = openPanel.url else { return }

        PurahExportPathManager.updateLastDirectory(from: url)

        do {
            _ = try PurahConfigBackupManager.importBackupFile(
                from: url,
                into: store,
                themeStore: ThemeManager.shared.packStore,
                onRestoreCompleted: {
                    ThemeManager.shared.reloadFromDefaults()
                }
            )
            withAnimation(reduceMotion ? nil : PurahMotionPolicy.surface) {
                isErrorMessage = false
                lastExportedURL = nil
                statusMessage = SettingsUXCopy.format(
                    "general.config.status.importedConfig",
                    "Configuration imported from %@",
                    url.lastPathComponent
                )
            }
        } catch {
            withAnimation(reduceMotion ? nil : PurahMotionPolicy.surface) {
                isErrorMessage = true
                lastExportedURL = nil
                statusMessage = SettingsUXCopy.format(
                    "general.config.status.importFailed",
                    "Import failed: %@",
                    error.localizedDescription
                )
            }
        }
    }

    private func resetToDefaults() {
        PurahConfigBackupManager.resetToFactoryDefaults(store: store, triggerOnboarding: true)
        withAnimation(reduceMotion ? nil : PurahMotionPolicy.surface) {
            isErrorMessage = false
            lastExportedURL = nil
            statusMessage = SettingsUXCopy.text(
                "general.config.status.resetDone",
                "Reset to factory defaults completed"
            )
        }
        ThemeManager.shared.reloadFromDefaults()
    }

    @ViewBuilder
    internal var appearanceSettingsCard: some View {
        PurahSettingsCard(title: "general.appearance.card".localized, icon: "circle.lefthalf.filled", usesNeutralIcon: true) {
            VStack(alignment: .leading, spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("general.appearance.title".localized)
                        .font(tokens.bodyFont(size: 11.5, weight: .medium))
                        .foregroundColor(tokens.hudPrimaryInk)
                    Text("general.appearance.subtitle".localized)
                        .font(.caption2)
                        .foregroundColor(tokens.hudSecondaryInk)
                }
                let fixedAppearance = theme.activeThemePack.fixedAppearanceMode
                PurahThemedSegmentedPicker(
                    options: AppAppearanceMode.allCases,
                    selection: Binding(
                        get: { fixedAppearance ?? ThemeManager.shared.appearanceMode },
                        set: { ThemeManager.shared.appearanceMode = $0 }
                    ),
                    titleForOption: { $0.localizationKey.localized },
                    iconForOption: { $0.systemIcon }
                )
                .disabled(fixedAppearance != nil)
                .opacity(fixedAppearance != nil ? 0.55 : 1.0)

                if fixedAppearance != nil {
                    Text("general.appearance.lockedByTheme".localized)
                        .font(.caption2)
                        .foregroundColor(tokens.hudSecondaryInk)
                        .lineLimit(1)
                }

                Divider()

                themeSelectionSection

                Divider()

                monochromeToggleRow
            }
        }
    }

    @ViewBuilder
    private var themeSelectionSection: some View {
        let activeId = theme.activeThemePack.id
        let columns = [
            GridItem(.flexible(), spacing: 10),
            GridItem(.flexible(), spacing: 10)
        ]

        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 8) {
                Text("general.theme.sectionTitle".localized)
                    .font(tokens.bodyFont(size: 11.5, weight: .semibold))
                    .foregroundColor(tokens.hudPrimaryInk)

                Spacer(minLength: 8)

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

            LazyVGrid(columns: columns, spacing: 10) {
                ForEach(theme.availableThemePacks) { pack in
                    themeSelectionCell(pack: pack, isActive: pack.id == activeId)
                }
            }
        }
        .padding(.top, 2)
    }

    @ViewBuilder
    private func themeSelectionCell(pack: PurahThemePack, isActive: Bool) -> some View {
        let packTokens = PurahSurfaceTokens(
            themePack: pack.id == theme.activeThemePack.id ? theme.activeThemePack : theme.resolvedThemePack(for: pack.id),
            colorScheme: colorScheme
        )
        let cardRadius = CGFloat(tokens.geometry.cardRadius)
        let accentInk = tokens.primaryAccent.adaptiveInk(for: colorScheme)
        let hasCustomRenderer = theme.hasCustomRenderer(for: pack)

        Button {
            withAnimation(PurahMotionPolicy.surface) {
                ThemeManager.shared.selectThemePack(id: pack.id)
            }
        } label: {
            VStack(alignment: .leading, spacing: 8) {
                PurahThemeMiniStageView(pack: pack)

                HStack(alignment: .center, spacing: 6) {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 5) {
                            Text(pack.name)
                                .font(packTokens.displayFont(size: 11.5, weight: .bold))
                                .foregroundColor(tokens.hudPrimaryInk)
                                .lineLimit(1)

                            if hasCustomRenderer {
                                Image(systemName: "wand.and.stars")
                                    .font(.system(size: 9, weight: .semibold))
                                    .foregroundColor(accentInk)
                                    .padding(.horizontal, 4)
                                    .padding(.vertical, 1.5)
                                    .background(accentInk.opacity(0.12))
                                    .clipShape(Capsule())
                                    .help("market.theme.customRendererBadge".localized)
                            }

                        }

                        Text(pack.summary.isEmpty ? pack.materialPreset.displayTitle : pack.summary)
                            .font(.caption2)
                            .foregroundColor(tokens.hudSecondaryInk)
                            .lineLimit(1)
                    }

                    Spacer(minLength: 4)

                    if isActive {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundColor(accentInk)
                    }
                }
            }
            .padding(9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: cardRadius, style: .continuous)
                    .fill(isActive ? tokens.controlElevatedFill : tokens.controlFill.opacity(0.72))
            )
            .overlay(
                RoundedRectangle(cornerRadius: cardRadius, style: .continuous)
                    .strokeBorder(
                        isActive ? accentInk.opacity(0.85) : tokens.cardBorder,
                        lineWidth: isActive ? 1.6 : 1.0
                    )
            )
        }
        .buttonStyle(.tactile)
        .accessibilityLabel(pack.name)
        .accessibilityAddTraits(isActive ? [.isSelected] : [])
    }

    @ViewBuilder
    private var monochromeToggleRow: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("general.theme.monochrome".localized)
                    .font(tokens.bodyFont(size: 11.5, weight: .medium))
                    .foregroundColor(tokens.hudPrimaryInk)
                Text("general.theme.monochrome.subtitle".localized)
                    .font(.caption2)
                    .foregroundColor(tokens.hudSecondaryInk)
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

private extension PurahThemeMaterialPreset {
    var displayTitle: String {
        switch self {
        case .liquidGlass: return "Liquid Glass"
        case .frostedTonal: return "Frosted Tonal"
        case .mattePaper: return "Matte Paper"
        case .slateNeon: return "Slate Neon"
        case .neumorphicSoft: return "Neumorphic Soft"
        }
    }
}
