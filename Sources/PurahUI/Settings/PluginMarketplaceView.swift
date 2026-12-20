// Sources/PurahUI/Settings/PluginMarketplaceView.swift
import SwiftUI
import AppKit
import CryptoKit
import UniformTypeIdentifiers
import PurahCore

public struct IdentifiablePluginId: Identifiable {
    public let id: String
    public init(id: String) { self.id = id }
}

public enum PurahMarketSegment: String, CaseIterable, Identifiable, Sendable {
    case pods
    case themes

    public var id: String { rawValue }

    @MainActor
    public var localizedTitle: String {
        switch self {
        case .pods: return "market.segment.pods".localized
        case .themes: return "market.segment.themes".localized
        }
    }
}

@MainActor
public struct PluginMarketplaceView: View {
    public let store: PurahWorkspaceStore
    public let marketManager: PluginMarketManager
    private let externalSegment: Binding<PurahMarketSegment>?
    private let onOpenGeneralThemes: (() -> Void)?

    private enum MarketActiveModal: Identifiable {
        case securityReview(PurahPluginManifest)
        case remoteSecurityReview(StagedRemotePluginDownload)
        case stagedReview(StagedPluginReview)
        case preExecutionReview(ExternalExecutionReviewRequest)
        case gitInstall
        case scaffold
        case configure(String)
        case pasteThemeJSON
        case developerConsole(String?)

        var id: String {
            switch self {
            case .securityReview(let m): return "security-\(m.id)"
            case .remoteSecurityReview(let s): return "remote-security-\(s.id)"
            case .stagedReview(let s): return "staged-\(s.id)"
            case .preExecutionReview(let r): return "pre-exec-\(r.id)"
            case .gitInstall: return "git-install"
            case .scaffold: return "scaffold"
            case .configure(let id): return "configure-\(id)"
            case .pasteThemeJSON: return "paste-theme-json"
            case .developerConsole(let id): return "developer-console-\(id ?? "all")"
            }
        }
    }

    @State private var searchFilter: String = ""
    @State private var podFilter: MarketplacePodFilter = .all
    @State private var searchFocusNonce: Int = 0
    @FocusState private var isSearchFocused: Bool
    @State private var activeModal: MarketActiveModal? = nil
    @State private var confirmingUninstallId: String? = nil
    @State private var uninstallArmTask: Task<Void, Never>? = nil
    @State private var feedbackBanner: String? = nil
    @State private var feedbackIsError: Bool = false
    @State private var installingRemotePluginId: String? = nil
    @State private var remotePluginInstallTask: Task<Void, Never>? = nil
    @State private var sideloadError: String? = nil
    @State private var showSideloadAlert: Bool = false
    @State private var pendingRestartLoad: PendingExternalPluginLoad? = nil
    @State private var isCompiling: Bool = false
    @State private var activeDevPackageURL: URL? = nil
    @State private var fallbackSegment: PurahMarketSegment = .pods
    @State private var confirmingDeleteThemeId: String? = nil
    @State private var themeDeleteArmTask: Task<Void, Never>? = nil
    @State private var remoteThemeInstallTask: Task<Void, Never>? = nil

    /// Remote catalog index. Injected so previews and tests can supply a
    /// provider (or none) without touching the network.
    private let catalogService: PluginCatalogService
    private let remotePluginInstaller: RemoteMarketPluginInstaller

    @Environment(\.colorScheme) private var colorScheme

    private var palette: ThemePalette {
        ThemeManager.shared.palette
    }

    private var tokens: PurahSurfaceTokens {
        PurahSurfaceTokens(colorScheme: colorScheme)
    }

    private var segmentBinding: Binding<PurahMarketSegment> {
        externalSegment ?? Binding(
            get: { fallbackSegment },
            set: { fallbackSegment = $0 }
        )
    }

    private var selectedSegment: PurahMarketSegment {
        segmentBinding.wrappedValue
    }

    public init(
        store: PurahWorkspaceStore,
        marketManager: PluginMarketManager? = nil,
        catalogService: PluginCatalogService = .shared,
        remotePluginInstaller: RemoteMarketPluginInstaller = RemoteMarketPluginInstaller(),
        segment: Binding<PurahMarketSegment>? = nil,
        onOpenGeneralThemes: (() -> Void)? = nil
    ) {
        self.store = store
        self.marketManager = marketManager ?? store.marketManager
        self.catalogService = catalogService
        self.remotePluginInstaller = remotePluginInstaller
        self.externalSegment = segment
        self.onOpenGeneralThemes = onOpenGeneralThemes
    }

    private var allCatalog: [PurahPluginManifest] {
        marketManager.availableCatalog
    }

    private var podCatalogResult: MarketplaceCatalogQueryResult {
        MarketplaceCatalogFilter.filterPods(
            allCatalog,
            query: searchFilter,
            filter: podFilter,
            isInstalled: { marketManager.isInstalled(id: $0) }
        )
    }

    private var filteredManifests: [PurahPluginManifest] {
        podCatalogResult.filtered
    }

    public var body: some View {
        VStack(spacing: 0) {
            marketHeader

            Divider()
                .background(palette.borderColor.opacity(0.4))

            catalogView
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(tokens.surface0)
        .task {
            // Adopt whatever the cache already holds, then refresh once. The
            // grid is never empty while the request is in flight.
            marketManager.applyRemoteCatalog(catalogService.remoteEntries)
            if catalogService.hasRemoteSource {
                await catalogService.refresh()
                marketManager.applyRemoteCatalog(catalogService.remoteEntries)
            }
        }
        .onDisappear {
            catalogService.cancel()
            remotePluginInstallTask?.cancel()
            remotePluginInstallTask = nil
            installingRemotePluginId = nil
            remoteThemeInstallTask?.cancel()
            remoteThemeInstallTask = nil
            themeDeleteArmTask?.cancel()
            themeDeleteArmTask = nil
            uninstallArmTask?.cancel()
            uninstallArmTask = nil
        }
        .onChange(of: selectedSegment) { _, _ in
            remotePluginInstallTask?.cancel()
            remotePluginInstallTask = nil
            installingRemotePluginId = nil
            remoteThemeInstallTask?.cancel()
            remoteThemeInstallTask = nil
            themeDeleteArmTask?.cancel()
            themeDeleteArmTask = nil
            uninstallArmTask?.cancel()
            uninstallArmTask = nil
        }
        .sheet(item: $activeModal) { modal in
            switch modal {
            case .securityReview(let manifest):
                SecurityConfirmationSheet(manifest: manifest, palette: palette) {
                    activeModal = nil
                    installRegisteredPlugin(manifest)
                } onCancel: {
                    activeModal = nil
                }

            case .remoteSecurityReview(let staged):
                SecurityConfirmationSheet(manifest: staged.reviewManifest, palette: palette) {
                    activeModal = nil
                    remotePluginInstallTask?.cancel()
                    remotePluginInstallTask = Task {
                        await completeRemotePluginInstall(staged)
                    }
                } onCancel: {
                    remotePluginInstaller.discardStagedDownload(staged)
                    activeModal = nil
                }

            case .stagedReview(let staged):
                SecurityConfirmationSheet(manifest: staged.manifest, palette: palette) {
                    let activated = ExternalPluginWorkflowCoordinator.shared.activateReviewedPlugin(
                        staged,
                        store: store,
                        packageInstaller: remotePluginInstaller.packageInstaller
                    )
                    if activated {
                        if let pkg = staged.packageDir {
                            activeDevPackageURL = pkg
                        }
                        withAnimation(PurahMotionPolicy.hoverSoft) {
                            feedbackIsError = false
                            feedbackBanner = "\(staged.manifest.displayName) installed and added to rail."
                        }
                        store.triggerControlHaptic(.alignment)
                    } else {
                        withAnimation(PurahMotionPolicy.hoverSoft) {
                            feedbackIsError = true
                            feedbackBanner = "Failed to install \(staged.manifest.displayName)."
                        }
                    }
                    activeModal = nil
                } onCancel: {
                    ExternalPluginWorkflowCoordinator.shared.cancelStagedReview(
                        staged,
                        packageInstaller: remotePluginInstaller.packageInstaller
                    )
                    activeModal = nil
                }

            case .preExecutionReview(let review):
                SecurityConfirmationSheet(
                    manifest: review.manifest,
                    palette: palette,
                    nativeCodeWarning: review.nativeCodeWarning,
                    confirmButtonTitle: review.kind.requiresCompilation
                        ? "marketplace.review.trustAndBuild".localized
                        : "marketplace.review.trustAndLoad".localized
                ) {
                    activeModal = nil
                    executeConsentedExternalArtifact(review)
                } onCancel: {
                    activeModal = nil
                }

            case .gitInstall:
                GitPluginInstallSheet(
                    palette: palette,
                    onCancel: { activeModal = nil }
                ) { clonedDir in
                    activeModal = nil
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                        handleSelectedPluginURL(clonedDir)
                    }
                }

            case .scaffold:
                PluginScaffoldGeneratorSheet(
                    palette: palette,
                    onCancel: { activeModal = nil }
                ) { createdPkgDir in
                    activeModal = nil
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                        handleSelectedPluginURL(createdPkgDir)
                    }
                }

            case .configure(let pluginId):
                PluginConfigureModalView(pluginId: pluginId, store: store, palette: palette) {
                    activeModal = nil
                }

            case .pasteThemeJSON:
                ThemePasteImportSheet(palette: palette) { json in
                    importPastedThemeJSON(json)
                    activeModal = nil
                } onCancel: {
                    activeModal = nil
                }

            case .developerConsole(let pluginId):
                PluginConsoleView(
                    initialPluginFilter: pluginId,
                    onClose: { activeModal = nil }
                )
            }
        }
        .alert(isPresented: $showSideloadAlert) {
            if let pending = pendingRestartLoad {
                return Alert(
                    title: Text("marketplace.loadNotice".localized),
                    message: Text(sideloadError ?? "An unexpected event occurred during plugin loading."),
                    primaryButton: .default(Text("marketplace.restartAndLoad".localized)) {
                        PluginDynamicLoader.shared.schedulePendingLoadOnNextLaunch(
                            dylibPath: pending.dylibPath,
                            packagePath: pending.packagePath
                        )
                        store.savePersistentState()
                        pendingRestartLoad = nil
                        PluginDynamicLoader.relaunchApplication()
                    },
                    secondaryButton: .cancel {
                        pendingRestartLoad = nil
                    }
                )
            }
            return Alert(
                title: Text("marketplace.loadNotice".localized),
                message: Text(sideloadError ?? "An unexpected event occurred during plugin loading."),
                dismissButton: .default(Text("OK"))
            )
        }
    }

    private var marketHeader: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 8) {
                Image(systemName: "bag.fill")
                    .font(.title2)
                    .foregroundColor(tokens.hudSecondaryInk)

                VStack(alignment: .leading, spacing: 4) {
                    Text("tab.market".localized)
                        .font(.title3.weight(.bold))
                        .foregroundColor(tokens.hudPrimaryInk)
                        .lineLimit(1)
                    Text(selectedSegment == .themes ? "market.theme.subtitle".localized : "market.subtitle".localized)
                        .font(.subheadline)
                        .foregroundColor(tokens.hudSecondaryInk)
                        .lineLimit(1)
                }

                Spacer(minLength: 12)

                PurahThemedSegmentedPicker(
                    options: PurahMarketSegment.allCases,
                    selection: segmentBinding,
                    titleForOption: { $0.localizedTitle }
                )
                .frame(width: 140)
            }

            HStack(spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .font(.caption)
                        .foregroundColor(tokens.hudSecondaryInk)
                        .contentShape(Rectangle())
                        .onTapGesture {
                            searchFocusNonce &+= 1
                            isSearchFocused = true
                        }
                    TextField(
                        selectedSegment == .themes
                            ? "market.theme.searchPlaceholder".localized
                            : "marketplace.searchPlaceholder".localized,
                        text: $searchFilter
                    )
                        .textFieldStyle(.plain)
                        .font(tokens.bodyFont(size: 11, weight: .regular))
                        .focused($isSearchFocused)
                    if !searchFilter.isEmpty {
                        Button {
                            searchFilter = ""
                            searchFocusNonce &+= 1
                            isSearchFocused = true
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.caption)
                                .foregroundColor(tokens.hudSecondaryInk)
                        }
                        .buttonStyle(.plain)
                        .help("help.clearSearch".localized)
                        .accessibilityLabel("help.clearSearch".localized)
                    } else if !isSearchFocused {
                        Text("⌘F")
                            .font(tokens.monoFont(size: 9, weight: .medium))
                            .foregroundColor(tokens.hudSecondaryInk.opacity(0.65))
                            .padding(.horizontal, 4)
                            .padding(.vertical, 1)
                            .background(tokens.hudPrimaryInk.opacity(0.06))
                            .clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous))
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background {
                    Color.clear
                        .contentShape(Rectangle())
                        .onTapGesture {
                            searchFocusNonce &+= 1
                            isSearchFocused = true
                        }
                }
                .purahRecessedWell(
                    cornerRadius: CGFloat(tokens.geometry.controlRadius),
                    isFocused: isSearchFocused
                )
                .purahAutoFocusTextField(trigger: searchFocusNonce)
                .frame(minWidth: 200, maxWidth: 300)
                .overlay {
                    Button {
                        searchFocusNonce &+= 1
                        isSearchFocused = true
                    } label: {
                        EmptyView()
                    }
                    .keyboardShortcut("f", modifiers: .command)
                    .opacity(0)
                    .allowsHitTesting(false)
                    .accessibilityLabel(SettingsUXCopy.text("marketplace.search.focusHelp", "Focus search (⌘F)"))
                }

                Spacer(minLength: 8)

                if selectedSegment == .themes {
                    PurahDropdown(
                        entries: [
                            .item(PurahDropdownItem(
                                id: "import-theme-file",
                                title: "market.theme.importFile".localized,
                                systemImage: "doc.badge.plus",
                                showsCheckmark: false,
                                action: importThemeFile
                            )),
                            .item(PurahDropdownItem(
                                id: "paste-theme-json",
                                title: "market.theme.pasteJSON".localized,
                                systemImage: "doc.on.clipboard",
                                showsCheckmark: false,
                                action: { activeModal = .pasteThemeJSON }
                            ))
                        ],
                        presentation: .popover(),
                        panelWidth: 210
                    ) {
                        HStack(spacing: 5) {
                            if isCompiling {
                                ProgressView().controlSize(.mini)
                            } else {
                                Image(systemName: "plus.circle.fill")
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundColor(tokens.primaryAccent.adaptiveInk(for: colorScheme))
                            }
                            Text("market.theme.import".localized)
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundColor(tokens.hudPrimaryInk)
                                .lineLimit(1)
                        }
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .background(tokens.controlFill)
                        .cornerRadius(CGFloat(tokens.geometry.controlRadius))
                        .overlay(
                            RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.controlRadius), style: .continuous)
                                .stroke(tokens.cardBorder, lineWidth: 1)
                        )
                    }
                    .disabled(isCompiling)
                    .help("market.theme.import".localized)
                    .accessibilityLabel("market.theme.import".localized)
                } else if let devPkg = activeDevPackageURL {
                    Button {
                        handleSelectedPluginURL(devPkg)
                    } label: {
                        HStack(spacing: 4) {
                            if isCompiling {
                                ProgressView().controlSize(.mini)
                            } else {
                                Image(systemName: "arrow.triangle.2.circlepath")
                            }
                            Text("marketplace.rebuild".localized)
                                .lineLimit(1)
                        }
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(tokens.primaryAccent.adaptiveInk(for: colorScheme))
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .background(tokens.controlFill)
                        .cornerRadius(CGFloat(tokens.geometry.controlRadius))
                        .overlay(
                            RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.controlRadius), style: .continuous)
                                .stroke(tokens.primaryAccent.opacity(0.55), lineWidth: 1)
                        )
                    }
                    .buttonStyle(.tactile)
                    .disabled(isCompiling)
                    .help("help.recompilePackage".localized)
                    .accessibilityLabel("help.recompilePackage".localized)
                }

                if selectedSegment != .themes {
                    PurahDropdown(
                        entries: [
                            .item(PurahDropdownItem(
                                id: "new-plugin-template",
                                title: "marketplace.newTemplate".localized,
                                systemImage: "sparkles.rectangle.stack",
                                showsCheckmark: false,
                                action: { activeModal = .scaffold }
                            )),
                            .item(PurahDropdownItem(
                                id: "install-from-git",
                                title: "marketplace.installFromGit".localized,
                                systemImage: "arrow.down.doc",
                                showsCheckmark: false,
                                action: { activeModal = .gitInstall }
                            )),
                            .separator("plugin-import"),
                            .item(PurahDropdownItem(
                                id: "load-local-plugin",
                                title: "marketplace.loadLocal".localized,
                                systemImage: "folder.badge.gearshape",
                                showsCheckmark: false,
                                action: loadLocalPlugin
                            )),
                            .separator("plugin-developer"),
                            .item(PurahDropdownItem(
                                id: "open-developer-console",
                                title: "pluginConsole.open".localized,
                                systemImage: "terminal",
                                showsCheckmark: false,
                                action: { activeModal = .developerConsole(nil) }
                            ))
                        ],
                        presentation: .popover(),
                        panelWidth: 220
                    ) {
                        HStack(spacing: 5) {
                            Image(systemName: "plus.circle.fill")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundColor(palette.primaryAccent)
                            Text("marketplace.addPlugin".localized)
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundColor(tokens.hudPrimaryInk)
                                .lineLimit(1)
                            Image(systemName: "chevron.down")
                                .font(.system(size: 8, weight: .bold))
                                .foregroundColor(tokens.hudSecondaryInk)
                        }
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .background(palette.surfaceBackground)
                        .cornerRadius(6)
                        .overlay(
                            RoundedRectangle(cornerRadius: 6)
                                .stroke(palette.borderColor.opacity(0.45), lineWidth: 1)
                        )
                    }
                    .disabled(isCompiling)
                    .help("marketplace.addPlugin".localized)
                    .accessibilityLabel("marketplace.addPlugin".localized)
                }

                Button {
                    Task {
                        await catalogService.refresh(force: true)
                        marketManager.applyRemoteCatalog(catalogService.remoteEntries)
                    }
                } label: {
                    HStack(spacing: 4) {
                        if case .loading = catalogService.state {
                            ProgressView().controlSize(.mini)
                        } else {
                            Image(systemName: "arrow.clockwise")
                        }
                        Text("vitals.refresh".localized)
                            .lineLimit(1)
                    }
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(tokens.hudPrimaryInk)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
                    .background(tokens.controlFill)
                    .cornerRadius(CGFloat(tokens.geometry.controlRadius))
                    .overlay(
                        RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.controlRadius), style: .continuous)
                            .stroke(tokens.cardBorder, lineWidth: 1)
                    )
                }
                .buttonStyle(.tactile)
                .disabled(!catalogService.hasRemoteSource || catalogService.state == .loading)
                .help(catalogService.hasRemoteSource
                      ? "help.fetchCatalog".localized
                      : "help.noCatalogSource".localized)
                .accessibilityLabel(catalogService.hasRemoteSource
                      ? "help.fetchCatalog".localized
                      : "help.noCatalogSource".localized)
            }

            if selectedSegment == .pods {
                podFilterStrip
            }
        }
        .padding(.horizontal, 18)
        .padding(.top, 12)
        .padding(.bottom, 10)
    }

    private var podFilterStrip: some View {
        let summary = podCatalogResult
        let filters = MarketplaceCatalogFilter.visiblePodFilters(communityCount: summary.communityCount)
        let controlRadius = CGFloat(tokens.geometry.controlRadius)
        let accentInk = tokens.primaryAccent.adaptiveInk(for: colorScheme)

        return HStack(spacing: 6) {
            ForEach(filters) { option in
                let isSelected = podFilter == option
                let count = summary.count(for: option)
                Button {
                    withAnimation(PurahMotionPolicy.hoverSoft) {
                        podFilter = option
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text(option.localizedTitle)
                            .font(.system(size: 10.5, weight: isSelected ? .semibold : .medium))
                        Text("\(count)")
                            .font(tokens.monoFont(size: 9.5, weight: .semibold))
                            .opacity(isSelected ? 0.9 : 0.72)
                    }
                    .foregroundColor(isSelected ? accentInk : tokens.hudSecondaryInk)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3.5)
                    .background(
                        isSelected
                            ? tokens.primaryAccent.opacity(colorScheme == .dark ? 0.20 : 0.14)
                            : tokens.controlFill
                    )
                    .clipShape(RoundedRectangle(cornerRadius: controlRadius, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                            .stroke(
                                isSelected ? tokens.primaryAccent.opacity(0.45) : tokens.cardBorder,
                                lineWidth: 1
                            )
                    )
                }
                .buttonStyle(.plain)
            }

            Spacer(minLength: 8)

            Text(
                SettingsUXCopy.format(
                    "marketplace.results.summary",
                    "Showing %@ of %@ pods · %@ installed",
                    String(summary.filtered.count),
                    String(summary.totalCount),
                    String(summary.installedCount)
                )
            )
            .font(tokens.monoFont(size: 9.5, weight: .medium))
            .foregroundColor(tokens.hudSecondaryInk)
            .lineLimit(1)
        }
    }

    // MARK: - Catalog View
    private var catalogView: some View {
        VStack(spacing: 0) {
            // A refresh failure is worth saying out loud, but it must never
            // replace the grid: the user still has whatever catalog they last
            // saw, and an offline machine should not look like an empty store.
            if case .failed(let message) = catalogService.state {
                HStack(spacing: 8) {
                    Image(systemName: "wifi.exclamationmark")
                        .foregroundColor(tokens.warningAccent)
                    Text(message)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundColor(tokens.hudPrimaryInk)
                        .lineLimit(2)
                    Spacer()
                    if catalogService.hasRemoteSource {
                        Button {
                            Task {
                                await catalogService.refresh(force: true)
                                marketManager.applyRemoteCatalog(catalogService.remoteEntries)
                            }
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "arrow.clockwise")
                                    .font(.system(size: 9.5, weight: .semibold))
                                Text(SettingsUXCopy.text("marketplace.retry", "Retry"))
                                    .font(.system(size: 10.5, weight: .semibold))
                            }
                            .foregroundColor(tokens.hudPrimaryInk)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3.5)
                            .background(tokens.controlFill)
                            .clipShape(RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.controlRadius), style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.controlRadius), style: .continuous)
                                    .stroke(tokens.warningAccent.opacity(0.45), lineWidth: 1)
                            )
                        }
                        .buttonStyle(.tactile)
                        .help("help.fetchCatalog".localized)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(tokens.warningAccent.opacity(0.12))
                .cornerRadius(7)
                .overlay(
                    RoundedRectangle(cornerRadius: 7)
                        .stroke(tokens.warningAccent.opacity(0.35), lineWidth: 1)
                )
                .padding(.horizontal, 18)
                .padding(.top, 10)
            }

            // 1. Optional Feedback Banner
            if let feedback = feedbackBanner {
                let bannerAccent = feedbackIsError ? tokens.dangerAccent : tokens.successAccent
                HStack(spacing: 8) {
                    Image(systemName: feedbackIsError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                        .foregroundColor(bannerAccent)
                    Text(feedback)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundColor(tokens.hudPrimaryInk)
                        .lineLimit(3)
                    Spacer()
                    Button {
                        withAnimation(PurahMotionPolicy.hoverSoft) {
                            feedbackBanner = nil
                            feedbackIsError = false
                        }
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundColor(tokens.hudSecondaryInk)
                    }
                    .buttonStyle(.plain)
                    .help("help.dismiss".localized)
                    .accessibilityLabel("help.dismiss".localized)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(bannerAccent.opacity(0.12))
                .cornerRadius(7)
                .overlay(
                    RoundedRectangle(cornerRadius: 7)
                        .stroke(bannerAccent.opacity(0.35), lineWidth: 1)
                )
                .padding(.horizontal, 18)
                .padding(.top, 10)
                .transition(.move(edge: .top).combined(with: .opacity))
            }

            // 2. Cards Scroll View
            ScrollView(.vertical, showsIndicators: true) {
                if selectedSegment == .themes {
                    themeMarketContent
                } else {
                    if catalogService.catalogURL == nil {
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: "info.circle.fill")
                                .foregroundColor(tokens.hudSecondaryInk)
                                .font(.system(size: 13))
                                .padding(.top, 1)

                            VStack(alignment: .leading, spacing: 2) {
                                Text("Built-in Core Modules & Open Ecosystem")
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundColor(tokens.hudPrimaryInk)
                                Text("Purah includes 10 built-in core modules below. You can also build, sideload, or install custom external plugins from a local Swift Package, .dylib, or Git repository URL using the actions above. All external plugins require explicit permission review before activation.")
                                    .font(.system(size: 10))
                                    .foregroundColor(tokens.hudSecondaryInk)
                            }
                            Spacer()
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(palette.surfaceBackground.opacity(0.6))
                        .cornerRadius(8)
                        .overlay(
                            RoundedRectangle(cornerRadius: 8)
                                .stroke(palette.borderColor.opacity(0.3), lineWidth: 1)
                        )
                        .padding(.horizontal, 18)
                        .padding(.top, 10)
                    }

                    if filteredManifests.isEmpty {
                        let summary = podCatalogResult
                        let controlRadius = CGFloat(tokens.geometry.controlRadius)
                        VStack(spacing: 10) {
                            Spacer(minLength: 36)
                            Image(systemName: "puzzlepiece.extension")
                                .font(.system(size: 30))
                                .foregroundColor(tokens.hudSecondaryInk.opacity(0.75))
                            Text("marketplace.noMatches".localized)
                                .font(.subheadline.weight(.semibold))
                                .foregroundColor(tokens.hudPrimaryInk)
                            Text(SettingsUXCopy.text(
                                "marketplace.empty.filteredHint",
                                "No pods match your current search or filter."
                            ))
                            .font(.caption)
                            .foregroundColor(tokens.hudSecondaryInk)

                            HStack(spacing: 8) {
                                if summary.hasActiveFilter {
                                    Button {
                                        withAnimation(PurahMotionPolicy.hoverSoft) {
                                            searchFilter = ""
                                            podFilter = .all
                                        }
                                    } label: {
                                        Text(SettingsUXCopy.text("marketplace.filter.clear", "Clear Filters"))
                                            .font(.system(size: 11, weight: .semibold))
                                            .foregroundColor(palette.primaryAccent.contrastingSolidInk)
                                            .padding(.horizontal, 12)
                                            .padding(.vertical, 5)
                                            .background(palette.primaryAccent)
                                            .clipShape(RoundedRectangle(cornerRadius: controlRadius, style: .continuous))
                                    }
                                    .buttonStyle(.tactile)
                                }

                                Button {
                                    activeModal = .gitInstall
                                } label: {
                                    Label("marketplace.installFromGit".localized, systemImage: "arrow.down.doc")
                                        .font(.system(size: 11, weight: .medium))
                                        .foregroundColor(tokens.hudPrimaryInk)
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 5)
                                        .background(tokens.controlFill)
                                        .clipShape(RoundedRectangle(cornerRadius: controlRadius, style: .continuous))
                                        .overlay(
                                            RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                                                .stroke(tokens.cardBorder, lineWidth: 1)
                                        )
                                }
                                .buttonStyle(.tactile)
                            }
                            .padding(.top, 2)
                            Spacer(minLength: 36)
                        }
                        .frame(maxWidth: .infinity)
                    } else {
                        LazyVGrid(
                            columns: [
                                GridItem(.adaptive(minimum: 310, maximum: 380), spacing: 12)
                            ],
                            spacing: 12
                        ) {
                            ForEach(filteredManifests) { manifest in
                                pluginCard(for: manifest)
                            }
                        }
                        .padding(.horizontal, 18)
                        .padding(.top, feedbackBanner == nil ? 14 : 6)
                        .padding(.bottom, 18)
                    }
                }
            }
        }
    }

    // MARK: - Theme Market
    private var themeMarketContent: some View {
        VStack(alignment: .leading, spacing: 12) {
            if !store.customPodColors.isEmpty {
                HStack(spacing: 8) {
                    Image(systemName: "paintpalette")
                        .foregroundColor(tokens.warningAccent)
                    Text("market.theme.customPodNotice".localized)
                        .font(.system(size: 11))
                    Spacer()
                    Button("market.theme.applyThemePodColors".localized) {
                        store.customPodColors.removeAll()
                        store.savePersistentState()
                        feedbackBanner = "market.theme.customPodsCleared".localized
                    }
                    .buttonStyle(.tactile)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(tokens.warningAccent.opacity(0.12))
                .cornerRadius(7)
                .overlay(RoundedRectangle(cornerRadius: 7).stroke(tokens.warningAccent.opacity(0.35), lineWidth: 1))
            }

            let matchedBuiltIn = BuiltInThemePacks.all.filter(matchesThemeSearch)
            let imported = ThemeManager.shared.importedThemePacks.filter(matchesThemeSearch)
            let localIDs = Set(BuiltInThemePacks.all.map(\.id))
                .union(ThemeManager.shared.importedThemePacks.map(\.id))
            let allRemote = catalogService.remoteThemes.filter { !localIDs.contains($0.id) }
            let remote = allRemote.filter(matchesThemeCatalogEntry)
            let themeCounts = MarketplaceCatalogFilter.countThemes(
                builtIn: matchedBuiltIn.count,
                imported: imported.count,
                remote: remote.count,
                totalBuiltIn: BuiltInThemePacks.all.count,
                totalImported: ThemeManager.shared.importedThemePacks.count,
                totalRemote: allRemote.count
            )

            HStack {
                Text(
                    SettingsUXCopy.format(
                        "marketplace.results.themesSummary",
                        "Showing %@ of %@ themes",
                        String(themeCounts.matched),
                        String(themeCounts.total)
                    )
                )
                .font(tokens.monoFont(size: 9.5, weight: .medium))
                .foregroundColor(tokens.hudSecondaryInk)
                Spacer()
            }

            if !matchedBuiltIn.isEmpty {
                themeSection(
                    title: "market.theme.section.builtIn".localized,
                    packs: matchedBuiltIn
                )
            }

            if !imported.isEmpty {
                themeSection(title: "market.theme.section.imported".localized, packs: imported)
            }

            if !remote.isEmpty {
                themeCatalogSection(title: "market.theme.section.remote".localized, entries: remote)
            }

            if themeCounts.matched == 0 {
                let controlRadius = CGFloat(tokens.geometry.controlRadius)
                VStack(spacing: 10) {
                    Image(systemName: "paintpalette")
                        .font(.system(size: 28))
                        .foregroundColor(tokens.hudSecondaryInk.opacity(0.75))
                    Text("market.theme.noMatches".localized)
                        .font(.subheadline.weight(.semibold))
                        .foregroundColor(tokens.hudPrimaryInk)
                    Text(SettingsUXCopy.text(
                        "marketplace.empty.themesHint",
                        "Try a different keyword or import a .purahtheme pack."
                    ))
                    .font(.caption)
                    .foregroundColor(tokens.hudSecondaryInk)

                    HStack(spacing: 8) {
                        if !searchFilter.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            Button {
                                withAnimation(PurahMotionPolicy.hoverSoft) {
                                    searchFilter = ""
                                }
                            } label: {
                                Text("help.clearSearch".localized)
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundColor(palette.primaryAccent.contrastingSolidInk)
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 5)
                                    .background(palette.primaryAccent)
                                    .clipShape(RoundedRectangle(cornerRadius: controlRadius, style: .continuous))
                            }
                            .buttonStyle(.tactile)
                        }

                        Button {
                            importThemeFile()
                        } label: {
                            Label("market.theme.import".localized, systemImage: "doc.badge.plus")
                                .font(.system(size: 11, weight: .medium))
                                .foregroundColor(tokens.hudPrimaryInk)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(tokens.controlFill)
                                .clipShape(RoundedRectangle(cornerRadius: controlRadius, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                                        .stroke(tokens.cardBorder, lineWidth: 1)
                                )
                        }
                        .buttonStyle(.tactile)
                    }
                    .padding(.top, 2)
                }
                .frame(maxWidth: .infinity, alignment: .center)
                .padding(.vertical, 32)
            }
        }
        .padding(.horizontal, 18)
        .padding(.top, feedbackBanner == nil ? 14 : 6)
        .padding(.bottom, 18)
    }

    private func themeSection(title: String, packs: [PurahThemePack]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(tokens.hudSecondaryInk)
            LazyVGrid(
                columns: [
                    GridItem(.adaptive(minimum: 310, maximum: 380), spacing: 12)
                ],
                spacing: 12
            ) {
                ForEach(packs) { pack in
                    themePackCard(pack)
                }
            }
        }
    }

    private func themeCatalogSection(title: String, entries: [PurahThemeCatalogEntry]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(tokens.hudSecondaryInk)
            LazyVGrid(
                columns: [
                    GridItem(.adaptive(minimum: 310, maximum: 380), spacing: 12)
                ],
                spacing: 12
            ) {
                ForEach(entries) { entry in
                    remoteThemeCard(entry)
                }
            }
        }
    }

    private func matchesThemeSearch(_ pack: PurahThemePack) -> Bool {
        matchesQuery([pack.name, pack.author, pack.summary, pack.id])
    }

    private func matchesThemeCatalogEntry(_ entry: PurahThemeCatalogEntry) -> Bool {
        matchesQuery([entry.name, entry.author, entry.summary, entry.id])
    }

    private func matchesQuery(_ values: [String]) -> Bool {
        let query = searchFilter.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return true }
        return values.contains { $0.localizedCaseInsensitiveContains(query) }
    }

    private func themePackCard(_ pack: PurahThemePack) -> some View {
        ThemePackMarketCard(
            pack: pack,
            isActive: ThemeManager.shared.activeThemePack.id == pack.id,
            isImported: ThemeManager.shared.importedThemePacks.contains { $0.id == pack.id },
            hasCustomRenderer: ThemeManager.shared.hasCustomRenderer(for: pack),
            confirmingDelete: confirmingDeleteThemeId == pack.id,
            onOpenGeneralThemes: onOpenGeneralThemes,
            onExport: {
                exportThemePack(pack)
            },
            onDelete: {
                if confirmingDeleteThemeId == pack.id {
                    themeDeleteArmTask?.cancel()
                    themeDeleteArmTask = nil
                    deleteImportedTheme(pack)
                } else {
                    withAnimation(PurahMotionPolicy.hover) {
                        confirmingDeleteThemeId = pack.id
                    }
                    themeDeleteArmTask?.cancel()
                    let targetPackId = pack.id
                    themeDeleteArmTask = Task { @MainActor in
                        try? await Task.sleep(for: .seconds(3.5))
                        guard !Task.isCancelled else { return }
                        if confirmingDeleteThemeId == targetPackId {
                            withAnimation(PurahMotionPolicy.hover) { confirmingDeleteThemeId = nil }
                        }
                    }
                }
            }
        )
    }

    private func deleteImportedTheme(_ pack: PurahThemePack) {
        do {
            try ThemeManager.shared.deleteImportedThemePack(id: pack.id)
            confirmingDeleteThemeId = nil
            feedbackBanner = String(format: "market.theme.deleted".localized, pack.name)
        } catch {
            sideloadError = "market.theme.deleteFailed".localized + "\n\(error.localizedDescription)"
            showSideloadAlert = true
        }
    }

    private func remoteThemeCard(_ entry: PurahThemeCatalogEntry) -> some View {
        let isInstalled = BuiltInThemePacks.builtIn(id: entry.id) != nil
            || ThemeManager.shared.importedThemePacks.contains { $0.id == entry.id }
        return RemoteThemeMarketCard(
            entry: entry,
            isInstalled: isInstalled,
            onOpenGeneralThemes: onOpenGeneralThemes
        ) {
            remoteThemeInstallTask?.cancel()
            remoteThemeInstallTask = Task {
                await installRemoteTheme(entry)
            }
        }
    }

    @MainActor
    private func importThemeFile() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [
            UTType(filenameExtension: "purahtheme") ?? .json,
            .json,
            .folder,
        ]

        guard panel.runModal() == .OK, let url = panel.url else { return }

        var isDir: ObjCBool = false
        let exists = FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir)
        guard exists else { return }

        if isDir.boolValue {
            let packageSwift = url.appendingPathComponent("Package.swift")
            if FileManager.default.fileExists(atPath: packageSwift.path) {
                // Static pre-consent gate BEFORE any `swift build` or `dlopen`.
                let review = ThemeManager.inspectStaticReviewRequest(forThemePackageAt: url)
                activeModal = .preExecutionReview(review)
                return
            }

            if ThemeManager.isTrack2ThemeBundle(at: url) {
                // Track 2 theme bundle contains native `renderer.dylib`: inspect
                // static metadata and obtain explicit consent BEFORE loading.
                let review = ThemeManager.inspectStaticReviewRequest(forThemeBundleAt: url)
                activeModal = .preExecutionReview(review)
                return
            }

            do {
                let pack = try ThemeManager.shared.importThemeBundle(from: url)
                feedbackBanner = String(format: "market.theme.imported".localized, pack.name)
            } catch {
                sideloadError = "market.theme.importFailed".localized + "\n\(error.localizedDescription)"
                showSideloadAlert = true
            }
            return
        }

        do {
            let maxBytes = ThemePackStore.maxThemePackBytes
            if let fileSize = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize,
               fileSize > maxBytes {
                throw URLError(.dataLengthExceedsMaximum)
            }
            let data = try Data(contentsOf: url)
            guard data.count <= maxBytes else {
                throw URLError(.dataLengthExceedsMaximum)
            }
            let pack = try ThemeManager.shared.importThemePack(from: data)
            feedbackBanner = String(format: "market.theme.imported".localized, pack.name)
        } catch {
            sideloadError = "market.theme.importFailed".localized + "\n\(error.localizedDescription)"
            showSideloadAlert = true
        }
    }

    @MainActor
    private func importPastedThemeJSON(_ json: String) {
        do {
            let pack = try ThemeManager.shared.importThemePack(from: Data(json.utf8))
            feedbackBanner = String(format: "market.theme.imported".localized, pack.name)
        } catch {
            sideloadError = "market.theme.importFailed".localized + "\n\(error.localizedDescription)"
            showSideloadAlert = true
        }
    }

    @MainActor
    private func exportThemePack(_ pack: PurahThemePack) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "\(pack.id).purahtheme"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try ThemeManager.shared.exportThemePack(id: pack.id).write(to: url, options: .atomic)
            feedbackBanner = "market.theme.exported".localized
        } catch {
            sideloadError = "market.theme.exportFailed".localized + "\n\(error.localizedDescription)"
            showSideloadAlert = true
        }
    }

    private func installRemoteTheme(_ entry: PurahThemeCatalogEntry) async {
        guard let urlString = entry.downloadUrl,
              let url = URL(string: urlString),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else {
            sideloadError = "market.theme.invalidURL".localized
            showSideloadAlert = true
            return
        }
        let maxBytes = ThemePackStore.maxThemePackBytes
        let candidates = ReleaseMirror.candidates(for: url)
        var downloadedData: Data?
        var lastError: Error = URLError(.badServerResponse)

        do {
            for (index, candidate) in candidates.enumerated() {
                var request = URLRequest(url: candidate)
                request.timeoutInterval = index == 0 ? 10.0 : 20.0
                do {
                    let (bytes, response) = try await URLSession.shared.bytes(for: request)
                    guard let httpResponse = response as? HTTPURLResponse,
                          (200...299).contains(httpResponse.statusCode) else {
                        lastError = URLError(.badServerResponse)
                        continue
                    }
                    let expectedBytes = httpResponse.expectedContentLength
                    if expectedBytes > Int64(maxBytes) {
                        throw URLError(.dataLengthExceedsMaximum)
                    }
                    var data = Data()
                    if expectedBytes > 0 {
                        data.reserveCapacity(Int(expectedBytes))
                    }
                    for try await byte in bytes {
                        try Task.checkCancellation()
                        data.append(byte)
                        if data.count > maxBytes {
                            throw URLError(.dataLengthExceedsMaximum)
                        }
                    }
                    downloadedData = data
                    break
                } catch is CancellationError {
                    throw CancellationError()
                } catch let error as URLError where error.code == .cancelled || error.code == .dataLengthExceedsMaximum {
                    throw error
                } catch {
                    lastError = error
                }
            }

            try Task.checkCancellation()
            guard let data = downloadedData else {
                throw lastError
            }
            if let expectedDigest = entry.sha256?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
               !expectedDigest.isEmpty {
                let actualDigest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
                guard actualDigest == expectedDigest else {
                    throw NSError(
                        domain: "PurahThemeMarket",
                        code: 1001,
                        userInfo: [NSLocalizedDescriptionKey: "Downloaded theme SHA-256 digest mismatch."]
                    )
                }
            }
            let pack = try ThemeManager.shared.importThemePack(from: data)
            feedbackBanner = String(format: "market.theme.imported".localized, pack.name)
        } catch is CancellationError {
            return
        } catch let error as URLError where error.code == .cancelled {
            return
        } catch {
            sideloadError = "market.theme.importFailed".localized + "\n\(error.localizedDescription)"
            showSideloadAlert = true
        }
    }

    // MARK: - Plugin Card
    @ViewBuilder
    private func pluginCard(for manifest: PurahPluginManifest) -> some View {
        let isInstalled = marketManager.isInstalled(id: manifest.id)
        let podColor = palette.podColor(for: manifest.id, store: store)

        VStack(alignment: .leading, spacing: 10) {
            // Row 1: Icon, Title, Category Badge, Community Badge
            HStack(alignment: .top, spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(podColor.opacity(0.18))
                        .frame(width: 36, height: 36)
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .stroke(podColor.opacity(0.6), lineWidth: 1)
                        )
                    Image(systemName: manifest.systemIcon)
                        .font(.system(size: 16))
                        .foregroundColor(podColor)
                }

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 5) {
                        Text(manifest.displayName)
                            .font(.system(size: 13, weight: .bold, design: .rounded))
                            .foregroundColor(tokens.hudPrimaryInk)
                            .lineLimit(1)

                        Text("v\(manifest.version)")
                            .font(.system(size: 8.5, design: .monospaced))
                            .foregroundColor(tokens.hudSecondaryInk)
                            .padding(.horizontal, 4)
                            .padding(.vertical, 1)
                            .background(tokens.hudPrimaryInk.opacity(0.06))
                            .cornerRadius(3)
                    }

                    HStack(spacing: 4) {
                        Text(manifest.author)
                            .font(.caption2)
                            .foregroundColor(tokens.hudSecondaryInk)
                            .lineLimit(1)

                        if manifest.isCommunity {
                            Text("Community")
                                .font(.system(size: 8, weight: .bold))
                                .padding(.horizontal, 4)
                                .padding(.vertical, 1)
                                .background(palette.secondaryAccent.opacity(0.15))
                                .foregroundColor(palette.secondaryAccent)
                                .cornerRadius(3)
                        }
                    }
                }

                Spacer()

                // Category Badge
                HStack(spacing: 3) {
                    Image(systemName: manifest.category.icon)
                        .font(.system(size: 8))
                    Text(manifest.category.rawValue)
                        .font(.system(size: 8.5, weight: .semibold))
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .background(Color(hex: manifest.category.defaultColorHex).opacity(0.15))
                .foregroundColor(Color(hex: manifest.category.defaultColorHex))
                .cornerRadius(4)
            }

            // Row 2: Description
            Text(manifest.description)
                .font(.system(size: 11))
                .foregroundColor(tokens.hudSecondaryInk)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)

            // Row 3: Permission Badges
            if !manifest.permissions.isEmpty {
                HStack(spacing: 4) {
                    ForEach(manifest.permissions, id: \.rawValue) { perm in
                        HStack(spacing: 3) {
                            Image(systemName: perm.icon)
                                .font(.system(size: 8))
                            Text(perm.rawValue)
                                .font(.system(size: 8.5))
                        }
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(tokens.hudPrimaryInk.opacity(0.05))
                        .foregroundColor(tokens.hudSecondaryInk)
                        .cornerRadius(3)
                    }
                    Spacer()
                }
            } else {
                HStack(spacing: 4) {
                    Image(systemName: "checkmark.shield")
                        .font(.system(size: 8))
                    Text("marketplace.sandboxedUI".localized)
                        .font(.system(size: 8.5))
                    Spacer()
                }
                .foregroundColor(tokens.hudSecondaryInk.opacity(0.8))
            }

            Divider()
                .background(palette.borderColor.opacity(0.3))

            // Row 4: Clean Store Actions (Install / Uninstall only)
            HStack {
                if isInstalled {
                    HStack(spacing: 4) {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 11))
                            .foregroundColor(tokens.successAccent)
                        Text("marketplace.tab.installed".localized)
                            .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                            .foregroundColor(tokens.hudSecondaryInk)
                    }

                    Spacer()

                    if JSPluginLoader.shared.isJSPlugin(id: manifest.id) {
                        Button {
                            reloadJSPlugin(id: manifest.id, displayName: manifest.displayName)
                        } label: {
                            HStack(spacing: 3) {
                                Image(systemName: "arrow.triangle.2.circlepath")
                                Text(SettingsUXCopy.text("marketplace.card.reload", "Reload"))
                            }
                            .font(.system(size: 10, weight: .medium))
                            .foregroundColor(tokens.primaryAccent.adaptiveInk(for: colorScheme))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4.5)
                            .background(tokens.primaryAccent.opacity(0.12))
                            .cornerRadius(6)
                        }
                        .buttonStyle(.tactile)
                        .disabled(isCompiling)
                        .help(SettingsUXCopy.text(
                            "marketplace.card.reloadHelp",
                            "Hot-reload this JavaScript plugin without restarting Purah"
                        ))
                    } else if let pkgPath = PluginDynamicLoader.shared.installedPackagePath(for: manifest.id),
                       FileManager.default.fileExists(atPath: pkgPath) {
                        Button {
                            rebuildAndReloadPlugin(packagePath: pkgPath, displayName: manifest.displayName)
                        } label: {
                            HStack(spacing: 3) {
                                Image(systemName: "arrow.triangle.2.circlepath")
                                Text(SettingsUXCopy.text("marketplace.card.rebuild", "Rebuild / Update"))
                            }
                            .font(.system(size: 10, weight: .medium))
                            .foregroundColor(tokens.primaryAccent.adaptiveInk(for: colorScheme))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4.5)
                            .background(tokens.primaryAccent.opacity(0.12))
                            .cornerRadius(6)
                        }
                        .buttonStyle(.tactile)
                        .disabled(isCompiling)
                        .help(SettingsUXCopy.text(
                            "marketplace.card.rebuildHelp",
                            "Rebuild or update this plugin from its source package"
                        ))
                    }

                    // Uninstall button with 2-step spring confirmation
                    if confirmingUninstallId == manifest.id {
                        Button {
                            uninstallArmTask?.cancel()
                            uninstallArmTask = nil
                            withAnimation(PurahMotionPolicy.hover) {
                                marketManager.uninstall(id: manifest.id)
                                confirmingUninstallId = nil
                                if manifest.category == .heavyGPU {
                                    feedbackBanner = "\(manifest.displayName) uninstalled — Child processes and GPU memory completely released."
                                } else {
                                    feedbackBanner = "\(manifest.displayName) uninstalled — resources and background tasks released."
                                }
                            }
                        } label: {
                            HStack(spacing: 3) {
                                Image(systemName: "trash.fill")
                                Text("marketplace.confirm".localized)
                            }
                            .font(.system(size: 10, weight: .bold))
                            .foregroundColor(tokens.dangerAccent.highContrastInk)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4.5)
                            .background(tokens.dangerAccent)
                            .cornerRadius(6)
                        }
                        .buttonStyle(.tactile)
                        .help("destructive.confirmDeleteHelp".localized)
                        .accessibilityLabel("destructive.confirmDeleteHelp".localized)
                    } else {
                        Button {
                            withAnimation(PurahMotionPolicy.hover) {
                                confirmingUninstallId = manifest.id
                            }
                            uninstallArmTask?.cancel()
                            let targetId = manifest.id
                            uninstallArmTask = Task { @MainActor in
                                try? await Task.sleep(for: .seconds(3.5))
                                guard !Task.isCancelled else { return }
                                if confirmingUninstallId == targetId {
                                    withAnimation(PurahMotionPolicy.hover) { confirmingUninstallId = nil }
                                }
                            }
                        } label: {
                            HStack(spacing: 3) {
                                Image(systemName: "trash")
                                Text("marketplace.uninstall".localized)
                            }
                            .font(.system(size: 10, weight: .medium))
                            .foregroundColor(tokens.dangerAccent.opacity(0.85))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4.5)
                            .background(tokens.dangerAccent.opacity(0.08))
                            .cornerRadius(6)
                        }
                        .buttonStyle(.tactile)
                        .help("destructive.twoTapHelp".localized)
                        .accessibilityLabel("destructive.twoTapHelp".localized)
                    }
                } else {
                    if manifest.isCommunity {
                        HStack(spacing: 4) {
                            Image(systemName: "shield.ruler")
                                .font(.system(size: 9))
                            Text(SettingsUXCopy.text("marketplace.badge.thirdParty", "Third-Party"))
                                .font(.system(size: 9.5))
                        }
                        .foregroundColor(tokens.hudSecondaryInk)
                    } else {
                        Text(SettingsUXCopy.text("marketplace.badge.builtInCore", "Built-in Core"))
                            .font(.system(size: 9.5))
                            .foregroundColor(tokens.hudSecondaryInk)
                    }

                    Spacer()

                    let isInstallingThisPlugin = installingRemotePluginId == manifest.id
                    Button {
                        if marketManager.hasImplementation(for: manifest.id) {
                            if manifest.isCommunity {
                                activeModal = .securityReview(manifest)
                            } else {
                                installRegisteredPlugin(manifest)
                            }
                        } else {
                            remotePluginInstallTask?.cancel()
                            remotePluginInstallTask = Task {
                                await beginRemotePluginInstall(manifest)
                            }
                        }
                    } label: {
                        HStack(spacing: 4) {
                            if isInstallingThisPlugin {
                                ProgressView()
                                    .controlSize(.mini)
                            } else {
                                Image(systemName: "arrow.down.circle.fill")
                            }
                            Text("marketplace.install".localized)
                        }
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundColor(palette.primaryAccent.contrastingSolidInk)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(palette.primaryAccent)
                        .cornerRadius(6)
                    }
                    .buttonStyle(.tactile)
                    .disabled(installingRemotePluginId != nil || isCompiling)
                }
            }
        }
        .padding(12)
        .background(palette.surfaceBackground)
        .cornerRadius(10)
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(palette.borderColor.opacity(0.4), lineWidth: 1)
        )
    }

    // MARK: - Remote Catalog Plugin Installation

    @MainActor
    private func showFeedback(_ message: String, isError: Bool) {
        withAnimation(PurahMotionPolicy.hoverSoft) {
            feedbackIsError = isError
            feedbackBanner = message
        }
        if isError {
            store.onCapacityWarningToast?(message)
        }
    }

    @MainActor
    private func installRegisteredPlugin(_ manifest: PurahPluginManifest) {
        if marketManager.install(id: manifest.id) {
            showFeedback(
                String(format: "marketplace.remote.installed".localized, manifest.displayName),
                isError: false
            )
            store.triggerControlHaptic(.alignment)
        } else {
            showFeedback(
                String(format: "marketplace.remote.noImplementation".localized, manifest.displayName),
                isError: true
            )
        }
    }

    @MainActor
    private func beginRemotePluginInstall(_ manifest: PurahPluginManifest) async {
        installingRemotePluginId = manifest.id
        showFeedback(
            String(format: "marketplace.remote.downloading".localized, manifest.displayName),
            isError: false
        )
        defer {
            if installingRemotePluginId == manifest.id {
                installingRemotePluginId = nil
            }
        }

        do {
            let staged = try await remotePluginInstaller.downloadAndStage(manifest: manifest)
            try Task.checkCancellation()
            feedbackBanner = nil
            feedbackIsError = false
            activeModal = .remoteSecurityReview(staged)
        } catch is CancellationError {
            feedbackBanner = nil
            feedbackIsError = false
        } catch let error as URLError where error.code == .cancelled {
            feedbackBanner = nil
            feedbackIsError = false
        } catch {
            showFeedback(
                String(format: "marketplace.remote.installFailed".localized, manifest.displayName, error.localizedDescription),
                isError: true
            )
        }
    }

    @MainActor
    private func completeRemotePluginInstall(_ staged: StagedRemotePluginDownload) async {
        let displayName = staged.reviewManifest.displayName
        installingRemotePluginId = staged.reviewManifest.id
        if case .swiftPackage = staged.kind {
            isCompiling = true
            showFeedback(
                String(format: "marketplace.remote.compiling".localized, displayName),
                isError: false
            )
        }
        defer {
            if installingRemotePluginId == staged.reviewManifest.id {
                installingRemotePluginId = nil
            }
            if case .swiftPackage = staged.kind {
                isCompiling = false
            }
        }

        do {
            let installed = try await remotePluginInstaller.commitAndActivate(
                staged,
                store: store,
                marketManager: marketManager
            )
            if case .swiftPackage = installed.kind {
                activeDevPackageURL = installed.artifactURL
            }
            showFeedback(
                String(format: "marketplace.remote.installed".localized, displayName),
                isError: false
            )
            store.triggerControlHaptic(.alignment)
        } catch is CancellationError {
            remotePluginInstaller.discardStagedDownload(staged)
            feedbackBanner = nil
            feedbackIsError = false
        } catch let err as PluginDynamicLoadError {
            if case .restartRequired(let restartPath) = err {
                let packagePath: String?
                if case .swiftPackage = staged.kind {
                    packagePath = remotePluginInstaller.packageInstaller.installedPluginsDirectory
                        .appendingPathComponent(staged.reviewManifest.id, isDirectory: true).path
                } else {
                    packagePath = nil
                }
                pendingRestartLoad = PendingExternalPluginLoad(
                    dylibPath: restartPath,
                    packagePath: packagePath
                )
                sideloadError = err.localizedDescription
                showSideloadAlert = true
            }
            showFeedback(
                String(format: "marketplace.remote.installFailed".localized, displayName, err.localizedDescription),
                isError: true
            )
        } catch {
            showFeedback(
                String(format: "marketplace.remote.installFailed".localized, displayName, error.localizedDescription),
                isError: true
            )
        }
    }

    // MARK: - Local Plugin Development & Side-Loading
    @MainActor
    private func loadLocalPlugin() {
        let panel = NSOpenPanel()
        panel.title = "Select Local Plugin (.purahplugin, JS folder, Swift Package, or built .dylib)"
        panel.prompt = "Load Plugin"
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false

        if panel.runModal() == .OK, let selectedURL = panel.url {
            handleSelectedPluginURL(selectedURL)
        }
    }

    @MainActor
    private func handleSelectedPluginURL(_ selectedURL: URL) {
        let packageSwift = selectedURL.appendingPathComponent("Package.swift")
        let themeJSON = selectedURL.appendingPathComponent("theme.json")
        let isPackage = FileManager.default.fileExists(atPath: packageSwift.path)
        let isDylib = selectedURL.pathExtension == "dylib"
        let isJSFolder = JSPluginLoader.isJSPluginDirectory(selectedURL)
        let isPurahPluginArchive = JSPluginLoader.isPurahPluginArchive(selectedURL)
        let hasThemeJSON = FileManager.default.fileExists(atPath: themeJSON.path)

        if hasThemeJSON && !isPackage && !isJSFolder {
            do {
                let data = try Data(contentsOf: themeJSON)
                let pack = try ThemeManager.shared.importThemePack(from: data)
                feedbackBanner = String(format: "market.theme.imported".localized, pack.name)
                feedbackIsError = false
            } catch {
                sideloadError = "market.theme.importFailed".localized + "\n\(error.localizedDescription)"
                showSideloadAlert = true
            }
            return
        }

        if isPackage && hasThemeJSON {
            let review = ExternalExecutionPreConsentInspector.inspectTrack2ThemePackage(at: selectedURL)
            activeModal = .preExecutionReview(review)
            return
        }

        guard isPackage || isDylib || isJSFolder || isPurahPluginArchive else {
            // A bare manifest has no code behind it, so accepting one used to
            // mount a pod that could only render its own description.
            sideloadError = """
            '\(selectedURL.lastPathComponent)' contains no plugin code.

            Select a .purahplugin archive, a JavaScript plugin folder (manifest.json + main.js), \
            a Swift Package folder with Package.swift, or a built .dylib.
            """
            showSideloadAlert = true
            return
        }

        if isPurahPluginArchive {
            let packageInstaller = remotePluginInstaller.packageInstaller
            Task { @MainActor in
                do {
                    let staged = try await packageInstaller.stageLocalArchive(at: selectedURL)
                    let pluginId = staged.reviewManifest.id
                    if JSPluginLoader.shared.isJSPlugin(id: pluginId) {
                        do {
                            let installed = try packageInstaller.commitStagedInstall(staged)
                            JSPluginLoader.shared.rememberInstalled(
                                folderPath: installed.artifactURL.path,
                                for: pluginId
                            )
                            let reloaded = try JSPluginLoader.shared.reloadPlugin(id: pluginId, store: store)
                            pendingRestartLoad = nil
                            feedbackIsError = false
                            feedbackBanner = "Hot-reloaded \(reloaded.manifest.displayName) (no restart required)."
                            store.triggerControlHaptic(.alignment)
                            store.onToast?("Hot-reloaded \(reloaded.manifest.displayName)", "sparkles")
                            DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) {
                                feedbackBanner = nil
                            }
                        } catch {
                            packageInstaller.discardStagedDownload(staged)
                            throw error
                        }
                    } else {
                        do {
                            let plugin = try JSPluginLoader.shared.loadPlugin(
                                from: staged.artifactURL,
                                allowReplaceExisting: false,
                                registry: PluginRegistry.shared
                            )
                            pendingRestartLoad = nil
                            feedbackBanner = nil
                            activeModal = .stagedReview(
                                StagedPluginReview(
                                    plugin: plugin,
                                    dylibURL: nil,
                                    packageDir: nil,
                                    isJavaScriptPlugin: true,
                                    stagedArchiveInstall: staged
                                )
                            )
                        } catch {
                            packageInstaller.discardStagedDownload(staged)
                            throw error
                        }
                    }
                } catch {
                    pendingRestartLoad = nil
                    sideloadError = "Failed to load .purahplugin archive:\n\(error.localizedDescription)"
                    showSideloadAlert = true
                }
            }
            return
        }

        if isJSFolder {
            do {
                let pkg = try JSPluginLoader.validatePackage(at: selectedURL)
                if JSPluginLoader.shared.isJSPlugin(id: pkg.manifest.id),
                   marketManager.isInstalled(id: pkg.manifest.id) {
                    JSPluginLoader.shared.rememberInstalled(folderPath: pkg.directoryURL.path, for: pkg.manifest.id)
                    let reloaded = try JSPluginLoader.shared.reloadPlugin(id: pkg.manifest.id, store: store)
                    activeDevPackageURL = pkg.directoryURL
                    pendingRestartLoad = nil
                    feedbackBanner = "Hot-reloaded \(reloaded.manifest.displayName) (no restart required)."
                    store.triggerControlHaptic(.alignment)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) {
                        feedbackBanner = nil
                    }
                } else {
                    let plugin = try JSPluginLoader.shared.loadPlugin(
                        from: selectedURL,
                        allowReplaceExisting: false,
                        registry: PluginRegistry.shared
                    )
                    pendingRestartLoad = nil
                    feedbackBanner = nil
                    activeModal = .stagedReview(
                        StagedPluginReview(
                            plugin: plugin,
                            dylibURL: nil,
                            packageDir: pkg.directoryURL,
                            isJavaScriptPlugin: true
                        )
                    )
                }
            } catch {
                pendingRestartLoad = nil
                sideloadError = "Failed to load JavaScript plugin:\n\(error.localizedDescription)"
                showSideloadAlert = true
            }
            return
        }

        // Static pre-consent gate: NEVER run `swift build` or `dlopen` before
        // inspecting static metadata and obtaining explicit user confirmation.
        pendingRestartLoad = nil
        feedbackBanner = nil
        if isPackage {
            let review = PluginJITCompiler.inspectStaticReviewRequest(forPackageAt: selectedURL)
            activeModal = .preExecutionReview(review)
        } else {
            let review = PluginDynamicLoader.inspectStaticReviewRequest(forDylibAt: selectedURL)
            activeModal = .preExecutionReview(review)
        }
    }

    @MainActor
    private func executeConsentedExternalArtifact(_ review: ExternalExecutionReviewRequest) {
        switch review.kind {
        case .swiftPluginPackage(let packageURL):
            isCompiling = true
            feedbackBanner = "Compiling local Swift package..."
            Task { @MainActor in
                defer { isCompiling = false }
                do {
                    let plugin = try await PluginJITCompiler.shared.buildAndLoad(
                        packageDir: packageURL,
                        store: store,
                        requestConsent: { _ in true }
                    )
                    activeDevPackageURL = packageURL
                    pendingRestartLoad = nil
                    withAnimation(PurahMotionPolicy.hoverSoft) {
                        feedbackBanner = "\(plugin.manifest.displayName) installed and added to rail."
                    }
                    store.triggerControlHaptic(.alignment)
                } catch let err as PluginDynamicLoadError {
                    feedbackBanner = nil
                    if case .restartRequired(let restartPath) = err {
                        pendingRestartLoad = PendingExternalPluginLoad(
                            dylibPath: restartPath,
                            packagePath: packageURL.path
                        )
                        sideloadError = err.localizedDescription
                    } else {
                        pendingRestartLoad = nil
                        sideloadError = err.localizedDescription
                    }
                    showSideloadAlert = true
                } catch {
                    feedbackBanner = nil
                    pendingRestartLoad = nil
                    sideloadError = "Failed to compile package at \(packageURL.path):\n\(error.localizedDescription)"
                    showSideloadAlert = true
                }
            }

        case .pluginDylib(let dylibURL):
            isCompiling = true
            feedbackBanner = "Loading dynamic library..."
            Task { @MainActor in
                defer { isCompiling = false }
                do {
                    let plugin = try await PluginDynamicLoader.shared.loadPluginWithConsent(
                        from: dylibURL,
                        requestConsent: { _ in true }
                    )
                    PluginJITCompiler.shared.activateReviewedPlugin(
                        plugin,
                        dylibURL: dylibURL,
                        packageDir: nil,
                        store: store
                    )
                    pendingRestartLoad = nil
                    withAnimation(PurahMotionPolicy.hoverSoft) {
                        feedbackBanner = "\(plugin.manifest.displayName) installed and added to rail."
                    }
                    store.triggerControlHaptic(.alignment)
                } catch let err as PluginDynamicLoadError {
                    feedbackBanner = nil
                    if case .restartRequired(let restartPath) = err {
                        pendingRestartLoad = PendingExternalPluginLoad(
                            dylibPath: restartPath,
                            packagePath: nil
                        )
                        sideloadError = err.localizedDescription
                    } else {
                        pendingRestartLoad = nil
                        sideloadError = "Failed to load dynamic library:\n\(err.localizedDescription)"
                    }
                    showSideloadAlert = true
                } catch {
                    feedbackBanner = nil
                    pendingRestartLoad = nil
                    sideloadError = "Failed to load dynamic library:\n\(error.localizedDescription)"
                    showSideloadAlert = true
                }
            }

        case .swiftPluginRebuild(let packageURL, let displayName):
            isCompiling = true
            feedbackBanner = "Updating \(displayName ?? packageURL.lastPathComponent)..."
            Task { @MainActor in
                defer { isCompiling = false }
                do {
                    let plugin = try await ExternalPluginWorkflowCoordinator.shared.rebuildFromSource(
                        packagePath: packageURL.path,
                        pullUpdates: true,
                        store: store,
                        requestConsent: { _ in true }
                    )
                    pendingRestartLoad = nil
                    feedbackBanner = "Updated & reloaded \(plugin.manifest.displayName)"
                    store.triggerControlHaptic(.alignment)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) {
                        feedbackBanner = nil
                    }
                } catch let err as PluginDynamicLoadError {
                    feedbackBanner = nil
                    if case .restartRequired(let restartPath) = err {
                        pendingRestartLoad = PendingExternalPluginLoad(
                            dylibPath: restartPath,
                            packagePath: packageURL.path
                        )
                        sideloadError = err.localizedDescription
                    } else {
                        pendingRestartLoad = nil
                        sideloadError = "Failed to rebuild plugin:\n\(err.localizedDescription)"
                    }
                    showSideloadAlert = true
                } catch {
                    feedbackBanner = nil
                    pendingRestartLoad = nil
                    sideloadError = "Failed to rebuild plugin:\n\(error.localizedDescription)"
                    showSideloadAlert = true
                }
            }

        case .track2ThemePackage(let packageURL):
            isCompiling = true
            feedbackBanner = "market.theme.compilingPackage".localized
            Task { @MainActor in
                defer { isCompiling = false }
                do {
                    let pack = try await ThemeManager.shared.importThemePackage(
                        from: packageURL,
                        requestConsent: { _ in true }
                    )
                    feedbackBanner = String(format: "market.theme.imported".localized, pack.name)
                } catch {
                    feedbackBanner = nil
                    sideloadError = "market.theme.importFailed".localized + "\n\(error.localizedDescription)"
                    showSideloadAlert = true
                }
            }

        case .track2ThemeBundle(let bundleURL):
            do {
                let pack = try ThemeManager.shared.importThemeBundle(
                    from: bundleURL,
                    userConsentedToNativeCode: true
                )
                feedbackBanner = String(format: "market.theme.imported".localized, pack.name)
            } catch {
                sideloadError = "market.theme.importFailed".localized + "\n\(error.localizedDescription)"
                showSideloadAlert = true
            }
        }
    }

    @MainActor
    private func reloadJSPlugin(id: String, displayName: String) {
        do {
            let reloaded = try JSPluginLoader.shared.reloadPlugin(id: id, store: store)
            pendingRestartLoad = nil
            feedbackBanner = "Hot-reloaded \(reloaded.manifest.displayName) (no restart required)."
            store.triggerControlHaptic(.alignment)
            DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) {
                feedbackBanner = nil
            }
        } catch {
            pendingRestartLoad = nil
            sideloadError = "Failed to reload \(displayName):\n\(error.localizedDescription)"
            showSideloadAlert = true
        }
    }

    @MainActor
    private func rebuildAndReloadPlugin(packagePath: String, displayName: String) {
        let review = PluginJITCompiler.inspectStaticReviewRequest(
            forPackageAt: URL(fileURLWithPath: packagePath),
            isRebuild: true,
            displayNameOverride: displayName
        )
        activeModal = .preExecutionReview(review)
    }
}

// MARK: - Marketplace Catalog Filtering & Counts

enum MarketplacePodFilter: String, CaseIterable, Identifiable, Sendable {
    case all
    case installed
    case available
    case community

    var id: String { rawValue }

    @MainActor
    var localizedTitle: String {
        switch self {
        case .all:
            return SettingsUXCopy.text("marketplace.filter.all", "All")
        case .installed:
            return "marketplace.tab.installed".localized
        case .available:
            return SettingsUXCopy.text("marketplace.filter.available", "Available")
        case .community:
            return SettingsUXCopy.text("marketplace.filter.community", "Community")
        }
    }
}

struct MarketplaceCatalogQueryResult: Equatable, Sendable {
    let filtered: [PurahPluginManifest]
    let totalCount: Int
    let installedCount: Int
    let availableCount: Int
    let communityCount: Int
    let hasActiveFilter: Bool

    func count(for filter: MarketplacePodFilter) -> Int {
        switch filter {
        case .all: return totalCount
        case .installed: return installedCount
        case .available: return availableCount
        case .community: return communityCount
        }
    }
}

enum MarketplaceCatalogFilter {
    static func visiblePodFilters(communityCount: Int) -> [MarketplacePodFilter] {
        communityCount > 0
            ? [.all, .installed, .available, .community]
            : [.all, .installed, .available]
    }

    static func filterPods(
        _ manifests: [PurahPluginManifest],
        query: String,
        filter: MarketplacePodFilter,
        isInstalled: (String) -> Bool
    ) -> MarketplaceCatalogQueryResult {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        var installedCount = 0
        var availableCount = 0
        var communityCount = 0

        for manifest in manifests {
            if isInstalled(manifest.id) {
                installedCount += 1
            } else {
                availableCount += 1
            }
            if manifest.isCommunity {
                communityCount += 1
            }
        }

        let matched = manifests.filter { manifest in
            let matchesBucket: Bool
            switch filter {
            case .all:
                matchesBucket = true
            case .installed:
                matchesBucket = isInstalled(manifest.id)
            case .available:
                matchesBucket = !isInstalled(manifest.id)
            case .community:
                matchesBucket = manifest.isCommunity
            }
            guard matchesBucket else { return false }
            guard !trimmed.isEmpty else { return true }
            return manifest.displayName.localizedCaseInsensitiveContains(trimmed)
                || manifest.description.localizedCaseInsensitiveContains(trimmed)
                || manifest.author.localizedCaseInsensitiveContains(trimmed)
                || manifest.id.localizedCaseInsensitiveContains(trimmed)
                || manifest.tags.contains { $0.localizedCaseInsensitiveContains(trimmed) }
        }

        return MarketplaceCatalogQueryResult(
            filtered: matched,
            totalCount: manifests.count,
            installedCount: installedCount,
            availableCount: availableCount,
            communityCount: communityCount,
            hasActiveFilter: filter != .all || !trimmed.isEmpty
        )
    }

    static func countThemes(
        builtIn: Int,
        imported: Int,
        remote: Int,
        totalBuiltIn: Int,
        totalImported: Int,
        totalRemote: Int
    ) -> (matched: Int, total: Int) {
        (matched: builtIn + imported + remote, total: totalBuiltIn + totalImported + totalRemote)
    }
}
