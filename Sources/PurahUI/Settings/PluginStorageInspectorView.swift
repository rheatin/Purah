// Sources/PurahUI/Settings/PluginStorageInspectorView.swift
import SwiftUI
import AppKit
import PurahCore

enum PluginStorageFocus {
    static func rowID(forPluginId pluginId: String) -> String {
        "storage-pod:\(pluginId)"
    }

    static func rowID(for kind: PluginStorageRowKind) -> String {
        switch kind {
        case .plugin(let id):
            return rowID(forPluginId: id)
        case .clipboard, .vitals, .leftovers:
            return "storage-row:\(kind.id)"
        }
    }

    static func isFlashing(focusedPluginId: String?, kind: PluginStorageRowKind) -> Bool {
        guard let focusedPluginId,
              let pluginId = kind.pluginId else { return false }
        return focusedPluginId == pluginId
    }
}

/// The storage page joins plugin-owned sandboxes with the two app-level stores
/// that were previously missing from the totals.
public struct PluginStorageInspectorView: View {
    @State private var rows: [PluginStorageRow] = []
    @State private var pendingDeletion: PendingStorageDeletion?
    @State private var pendingRebuildReview: ExternalExecutionReviewRequest?
    @State private var consoleTargetPlugin: ConsoleSheetTarget?
    @State private var reloadTask: Task<Void, Never>?
    @State private var flashingPluginId: String?
    @State private var focusTask: Task<Void, Never>?
    @State private var sortOrder: PluginStorageSortOrder = .sizeDescending
    @State private var hideEmptyRows: Bool = false
    @State private var cacheFeedbackMessage: String? = nil

    private let roots: PluginStorageRoots
    private let injectedPlugins: [PluginStoragePluginSpec]?
    private let focusedPluginId: String?
    private let focusNonce: Int
    private let store: PurahWorkspaceStore?
    private let onMeasurements: (([PluginStorageMeasurement]) -> Void)?

    @Environment(\.colorScheme) private var colorScheme

    private var palette: ThemePalette { ThemeManager.shared.palette }
    private var tokens: PurahSurfaceTokens { PurahSurfaceTokens(colorScheme: colorScheme) }

    public init(
        store: PurahWorkspaceStore? = nil,
        focusedPluginId: String? = nil,
        focusNonce: Int = 0
    ) {
        self.init(
            roots: .live,
            plugins: nil,
            store: store,
            focusedPluginId: focusedPluginId,
            focusNonce: focusNonce,
            onMeasurements: nil
        )
    }

    public init(
        roots: PluginStorageRoots,
        store: PurahWorkspaceStore? = nil,
        focusedPluginId: String? = nil,
        focusNonce: Int = 0
    ) {
        self.init(
            roots: roots,
            plugins: nil,
            store: store,
            focusedPluginId: focusedPluginId,
            focusNonce: focusNonce,
            onMeasurements: nil
        )
    }

    init(
        roots: PluginStorageRoots,
        plugins: [PluginStoragePluginSpec]?,
        store: PurahWorkspaceStore? = nil,
        focusedPluginId: String? = nil,
        focusNonce: Int = 0,
        onMeasurements: (([PluginStorageMeasurement]) -> Void)? = nil
    ) {
        self.roots = roots
        self.injectedPlugins = plugins
        self.store = store
        self.focusedPluginId = focusedPluginId
        self.focusNonce = focusNonce
        self.onMeasurements = onMeasurements
    }

    private var totalAssets: Int64? { total(\.assetsBytes) }
    private var totalData: Int64? { total(\.dataBytes) }
    private var totalCache: Int64? { total(\.cacheBytes) }

    private var displaySummary: PluginStorageDisplayResult {
        let descriptors = rows.map {
            PluginStorageRowDescriptor(
                id: $0.id,
                name: $0.name,
                assetsBytes: $0.assetsBytes,
                dataBytes: $0.dataBytes,
                cacheBytes: $0.cacheBytes,
                isLeftovers: $0.kind == .leftovers
            )
        }
        return PluginStorageDisplayModel.organize(
            descriptors,
            sortOrder: sortOrder,
            nonEmptyOnly: hideEmptyRows
        )
    }

    private var displayedRows: [PluginStorageRow] {
        let byID = Dictionary(uniqueKeysWithValues: rows.map { ($0.id, $0) })
        return displaySummary.orderedIDs.compactMap { byID[$0] }
    }

    public var body: some View {
        let summary = displaySummary
        let visibleRows = displayedRows
        let controlRadius = CGFloat(tokens.geometry.controlRadius)
        let accentInk = tokens.primaryAccent.adaptiveInk(for: colorScheme)

        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text(summaryText)
                    .font(.system(size: 9, weight: .medium, design: .monospaced))
                    .foregroundColor(tokens.hudSecondaryInk)

                Spacer()

                Button {
                    withAnimation(PurahMotionPolicy.hoverSoft) {
                        sortOrder = sortOrder == .sizeDescending ? .nameAscending : .sizeDescending
                    }
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: sortOrder == .sizeDescending ? "arrow.down.wide.short" : "textformat.abc")
                            .font(.system(size: 9, weight: .semibold))
                        Text(sortOrder.localizedTitle)
                            .font(.system(size: 9.5, weight: .medium))
                    }
                    .foregroundColor(tokens.hudSecondaryInk)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(tokens.controlFill)
                    .clipShape(RoundedRectangle(cornerRadius: controlRadius, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                            .stroke(tokens.cardBorder, lineWidth: 1)
                    )
                }
                .buttonStyle(.plain)

                Button {
                    withAnimation(PurahMotionPolicy.hoverSoft) {
                        hideEmptyRows.toggle()
                    }
                } label: {
                    Text(SettingsUXCopy.text("diagnostics.cache.nonEmptyOnly", "Non-empty"))
                        .font(.system(size: 9.5, weight: hideEmptyRows ? .semibold : .medium))
                        .foregroundColor(hideEmptyRows ? accentInk : tokens.hudSecondaryInk)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                        .background(
                            hideEmptyRows
                                ? tokens.primaryAccent.opacity(colorScheme == .dark ? 0.20 : 0.14)
                                : tokens.controlFill
                        )
                        .clipShape(RoundedRectangle(cornerRadius: controlRadius, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                                .stroke(hideEmptyRows ? tokens.primaryAccent.opacity(0.45) : tokens.cardBorder, lineWidth: 1)
                        )
                }
                .buttonStyle(.plain)

                Button {
                    consoleTargetPlugin = ConsoleSheetTarget(pluginId: nil)
                } label: {
                    Image(systemName: "terminal")
                        .font(.system(size: 10))
                }
                .buttonStyle(.plain)
                .foregroundColor(tokens.hudSecondaryInk)
                .help("pluginConsole.openHelp".localized)
                .accessibilityLabel("pluginConsole.openHelp".localized)

                Button {
                    reload()
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 10))
                }
                .buttonStyle(.plain)
                .foregroundColor(tokens.hudSecondaryInk)
                .help("help.refresh".localized)
                .accessibilityLabel("help.refresh".localized)

                Button {
                    clearAllCaches()
                } label: {
                    Text("diagnostics.cache.clearAll".localized)
                        .font(.system(size: 9.5, weight: .semibold))
                }
                .buttonStyle(.tactile)
                .disabled((totalCache ?? 0) == 0)
                .opacity((totalCache ?? 0) == 0 ? 0.4 : 1)
                .help(SettingsUXCopy.text(
                    "diagnostics.cache.clearAllHelp",
                    "Clear disposable caches across all stores; assets and user data stay intact."
                ))
            }

            if let message = cacheFeedbackMessage {
                HStack(spacing: 6) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 10))
                        .foregroundColor(tokens.successAccent)
                    Text(message)
                        .font(.system(size: 10, weight: .medium))
                        .foregroundColor(tokens.hudPrimaryInk)
                        .lineLimit(2)
                    Spacer()
                    Button {
                        withAnimation(PurahMotionPolicy.hoverSoft) {
                            cacheFeedbackMessage = nil
                        }
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 8.5, weight: .bold))
                            .foregroundColor(tokens.hudSecondaryInk)
                    }
                    .buttonStyle(.plain)
                    .help("help.dismiss".localized)
                    .accessibilityLabel("help.dismiss".localized)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(tokens.successAccent.opacity(0.10))
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .stroke(tokens.successAccent.opacity(0.32), lineWidth: 1)
                )
            }

            columnHeader

            if visibleRows.isEmpty && hideEmptyRows && !rows.isEmpty {
                HStack(spacing: 8) {
                    Text(SettingsUXCopy.text("diagnostics.cache.emptyFiltered", "All stores are currently empty (0 B)."))
                        .font(.system(size: 10.5))
                        .foregroundColor(tokens.hudSecondaryInk)
                    Spacer()
                    Button(SettingsUXCopy.text("diagnostics.cache.showAllStores", "Show All Stores")) {
                        withAnimation(PurahMotionPolicy.hoverSoft) {
                            hideEmptyRows = false
                        }
                    }
                    .buttonStyle(.tactile)
                    .font(.system(size: 10, weight: .semibold))
                }
                .padding(.horizontal, StorageInspectorLayout.horizontalPadding)
                .padding(.vertical, 10)
            } else {
                VStack(spacing: 4) {
                    ForEach(visibleRows) { row in
                        rowView(row, share: summary.shareByID[row.id] ?? 0)
                    }
                }
            }

            Text("diagnostics.cache.assetsCaption".localized)
                .font(.system(size: 9))
                .foregroundColor(tokens.hudSecondaryInk)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 2)
        }
        .padding(12)
        .background(palette.surfaceBackground)
        .cornerRadius(10)
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(palette.borderColor.opacity(0.4), lineWidth: 1)
        )
        .onAppear {
            reload()
            focusPluginIfNeeded()
        }
        .onChange(of: focusNonce) { _, _ in
            focusPluginIfNeeded()
        }
        .onDisappear {
            reloadTask?.cancel()
            reloadTask = nil
            focusTask?.cancel()
            focusTask = nil
        }
        .confirmationDialog(
            pendingDeletion?.title ?? "",
            isPresented: Binding(
                get: { pendingDeletion != nil },
                set: { if !$0 { pendingDeletion = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button(deleteButtonTitle(for: pendingDeletion), role: .destructive) {
                if let deletion = pendingDeletion {
                    perform(deletion.action)
                    reload()
                }
                pendingDeletion = nil
            }
            Button("common.cancel".localized, role: .cancel) { pendingDeletion = nil }
        }
        .sheet(item: $consoleTargetPlugin) { target in
            PluginConsoleView(
                initialPluginFilter: target.pluginId,
                onClose: { consoleTargetPlugin = nil }
            )
        }
        .sheet(item: $pendingRebuildReview) { review in
            SecurityConfirmationSheet(
                manifest: review.manifest,
                palette: palette,
                nativeCodeWarning: review.nativeCodeWarning,
                confirmButtonTitle: "marketplace.review.trustAndBuild".localized
            ) {
                let packagePath = review.kind.sourceURL.path
                pendingRebuildReview = nil
                Task { @MainActor in
                    _ = try? await ExternalPluginWorkflowCoordinator.shared.rebuildFromSource(
                        packagePath: packagePath,
                        pullUpdates: true,
                        store: store,
                        requestConsent: { _ in true }
                    )
                    reload()
                }
            } onCancel: {
                pendingRebuildReview = nil
            }
        }
    }

    private var columnHeader: some View {
        HStack(spacing: StorageInspectorLayout.spacing) {
            Color.clear.frame(width: StorageInspectorLayout.iconWidth, height: 1)
            Color.clear.frame(width: 1, height: 1)

            Spacer(minLength: 6)

            Text("diagnostics.cache.column.assets".localized)
                .font(.system(size: 9, weight: .medium, design: .monospaced))
                .foregroundColor(tokens.hudSecondaryInk)
                .frame(width: StorageInspectorLayout.valueWidth, alignment: .trailing)
            Text("· \("diagnostics.cache.column.data".localized)")
                .font(.system(size: 9, weight: .medium, design: .monospaced))
                .foregroundColor(tokens.hudSecondaryInk)
                .frame(width: StorageInspectorLayout.valueWidth, alignment: .trailing)
            Text("· \("diagnostics.cache.column.cache".localized)")
                .font(.system(size: 9, weight: .medium, design: .monospaced))
                .foregroundColor(tokens.hudSecondaryInk)
                .frame(width: StorageInspectorLayout.valueWidth, alignment: .trailing)

            Color.clear.frame(
                width: StorageInspectorLayout.trailingControlWidth,
                height: 1
            )
            Color.clear.frame(
                width: StorageInspectorLayout.trailingControlWidth,
                height: 1
            )
        }
        .padding(.horizontal, StorageInspectorLayout.horizontalPadding)
    }

    private func rowView(_ row: PluginStorageRow, share: Double) -> some View {
        let isFlashing = PluginStorageFocus.isFlashing(
            focusedPluginId: flashingPluginId,
            kind: row.kind
        )

        return VStack(spacing: 3) {
            HStack(spacing: StorageInspectorLayout.spacing) {
                Image(systemName: row.icon)
                    .font(.system(size: 11))
                    .foregroundColor(row.color)
                    .frame(width: StorageInspectorLayout.iconWidth)

                Text(row.name)
                    .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                    .foregroundColor(tokens.hudPrimaryInk)
                    .lineLimit(1)

                Spacer(minLength: 6)

                storageValue(row.assetsBytes)
                storageValue(row.dataBytes)
                storageValue(row.cacheBytes)

                Button {
                    NSWorkspace.shared.selectFile(row.revealURL.path, inFileViewerRootedAtPath: "")
                } label: {
                    Image(systemName: "folder")
                        .font(.system(size: 10))
                        .frame(
                            width: StorageInspectorLayout.trailingControlWidth,
                            height: StorageInspectorLayout.trailingControlWidth
                        )
                }
                .buttonStyle(.plain)
                .foregroundColor(tokens.hudSecondaryInk)
                .help("diagnostics.cache.reveal".localized)
                .accessibilityLabel("diagnostics.cache.reveal".localized)

                PurahDropdown(
                    entries: rowMenuEntries(row),
                    presentation: .popover(),
                    panelWidth: 190,
                    panelMaxHeight: 240
                ) {
                    Image(systemName: "ellipsis.circle")
                        .font(.system(size: 11))
                        .frame(
                            width: StorageInspectorLayout.trailingControlWidth,
                            height: StorageInspectorLayout.trailingControlWidth
                        )
                }
                .fixedSize()
                .frame(
                    width: StorageInspectorLayout.trailingControlWidth,
                    height: StorageInspectorLayout.trailingControlWidth
                )
                .foregroundColor(tokens.hudSecondaryInk)
                .help("diagnostics.cache.actions".localized)
                .accessibilityLabel("diagnostics.cache.actions".localized)
                .opacity(rowHasMenuActions(row) ? 1 : 0)
                .allowsHitTesting(rowHasMenuActions(row))
            }

            if share > 0.01 {
                GeometryReader { geo in
                    Capsule()
                        .fill(row.color.opacity(0.45))
                        .frame(width: max(4, geo.size.width * share), height: 2)
                }
                .frame(height: 2)
                .background(Capsule().fill(tokens.hudPrimaryInk.opacity(0.05)))
            }
        }
        .padding(.horizontal, StorageInspectorLayout.horizontalPadding)
        .padding(.vertical, 5)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(
                    isFlashing
                        ? palette.primaryAccent.opacity(0.14)
                        : tokens.hudPrimaryInk.opacity(0.025)
                )
        )
        .overlay(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .stroke(
                    isFlashing
                        ? palette.primaryAccent.opacity(0.55)
                        : Color.clear,
                    lineWidth: 1
                )
        )
        .id(PluginStorageFocus.rowID(for: row.kind))
    }

    private func storageValue(_ bytes: Int64?) -> some View {
        Text(bytes.map(PurahPluginFileStorage.format) ?? "…")
            .font(.system(size: 9, weight: .medium, design: .monospaced))
            .foregroundColor(tokens.hudSecondaryInk)
            .frame(width: StorageInspectorLayout.valueWidth, alignment: .trailing)
    }

    private func rowMenuEntries(_ row: PluginStorageRow) -> [PurahDropdownEntry] {
        var entries: [PurahDropdownEntry] = []
        if let pluginId = row.kind.pluginId {
            entries.append(.item(PurahDropdownItem(
                id: "inspect-console",
                title: "pluginConsole.inspectPlugin".localized,
                systemImage: "terminal",
                showsCheckmark: false,
                action: { consoleTargetPlugin = ConsoleSheetTarget(pluginId: pluginId) }
            )))
        }
        if let pluginId = row.kind.pluginId,
           let pkgPath = PluginDynamicLoader.shared.installedPackagePath(for: pluginId),
           FileManager.default.fileExists(atPath: pkgPath) {
            entries.append(.item(PurahDropdownItem(
                id: "rebuild",
                title: SettingsUXCopy.text("marketplace.card.rebuild", "Rebuild / Update"),
                systemImage: "arrow.triangle.2.circlepath",
                showsCheckmark: false,
                action: { rebuildPackage(at: pkgPath, pluginId: pluginId) }
            )))
        }

        if (row.cacheBytes ?? 0) > 0 {
            entries.append(.item(PurahDropdownItem(
                id: "clear-cache",
                title: "diagnostics.cache.clearCache".localized,
                systemImage: "trash",
                showsCheckmark: false,
                action: {
                    PluginStorageScanner.clearContents(of: row.cacheLocations)
                    reload()
                }
            )))
        }

        if (row.dataBytes ?? 0) > 0 {
            entries.append(.item(PurahDropdownItem(
                id: "delete-data",
                title: "diagnostics.cache.deleteData".localized,
                systemImage: "trash.slash",
                isDestructive: true,
                showsCheckmark: false,
                action: {
                    pendingDeletion = PendingStorageDeletion(
                        title: PluginStorageConfirmationCopy.title(for: row.kind, name: row.name),
                        action: .data(
                            containers: row.dataContainerLocations,
                            entries: row.dataEntryLocations
                        )
                    )
                }
            )))
        }

        if row.kind == .leftovers, !row.leftoverDirectories.isEmpty {
            entries.append(.item(PurahDropdownItem(
                id: "delete-leftovers",
                title: "diagnostics.cache.deleteLeftovers".localized,
                systemImage: "trash.slash",
                isDestructive: true,
                showsCheckmark: false,
                action: {
                    pendingDeletion = PendingStorageDeletion(
                        title: String(
                            format: "diagnostics.cache.confirmLeftovers".localized,
                            Int64(row.leftoverDirectories.count)
                        ),
                        action: .removeDirectories(row.leftoverDirectories)
                    )
                }
            )))
        }
        return entries
    }

    private func rowHasMenuActions(_ row: PluginStorageRow) -> Bool {
        row.kind.pluginId != nil ||
        (row.cacheBytes ?? 0) > 0 ||
        (row.dataBytes ?? 0) > 0 ||
        (row.kind == .leftovers && !row.leftoverDirectories.isEmpty) ||
        (row.kind.pluginId.flatMap { PluginDynamicLoader.shared.installedPackagePath(for: $0) } != nil)
    }

    private func rebuildPackage(at pkgPath: String, pluginId: String) {
        let displayName = PluginRegistry.shared.manifest(for: pluginId)?.displayName
        pendingRebuildReview = PluginJITCompiler.inspectStaticReviewRequest(
            forPackageAt: URL(fileURLWithPath: pkgPath),
            isRebuild: true,
            displayNameOverride: displayName
        )
    }

    private var summaryText: String {
        String(
            format: "diagnostics.cache.summary".localized,
            formattedTotal(totalAssets),
            formattedTotal(totalData),
            formattedTotal(totalCache)
        )
    }

    private func formattedTotal(_ value: Int64?) -> String {
        value.map(PurahPluginFileStorage.format) ?? "…"
    }

    private func total(_ keyPath: KeyPath<PluginStorageRow, Int64?>) -> Int64? {
        guard !rows.isEmpty else { return nil }
        var total: Int64 = 0
        for row in rows {
            guard let value = row[keyPath: keyPath] else { return nil }
            total += value
        }
        return total
    }

    private func deleteButtonTitle(for deletion: PendingStorageDeletion?) -> String {
        guard let deletion else { return "diagnostics.cache.deleteData".localized }
        switch deletion.action {
        case .removeDirectories:
            return "diagnostics.cache.deleteLeftovers".localized
        case .data:
            return "diagnostics.cache.deleteData".localized
        }
    }

    private func perform(_ action: StorageDeletionAction) {
        switch action {
        case .data(let containers, let entries):
            PluginStorageScanner.deleteData(containers: containers, entries: entries)
        case .removeDirectories(let urls):
            let fileManager = FileManager.default
            for url in urls {
                // Recycle, never unlink: an uninstalled plugin's folder can still
                // hold a shelf item ingested in Move mode — the only copy there is.
                // A failure leaves the folder in place, so nothing is lost silently.
                var resultingURL: NSURL?
                try? fileManager.trashItem(at: url, resultingItemURL: &resultingURL)
            }
        }
    }

    private func clearAllCaches() {
        let freedBytes = totalCache ?? 0
        PluginStorageScanner.clearContents(of: rows.flatMap(\.cacheLocations))
        if freedBytes > 0 {
            withAnimation(PurahMotionPolicy.hoverSoft) {
                cacheFeedbackMessage = SettingsUXCopy.format(
                    "diagnostics.cache.clearedBanner",
                    "Cleared %@ of cache — assets and user data untouched.",
                    PurahPluginFileStorage.format(freedBytes)
                )
            }
        }
        reload()
    }

    private func focusPluginIfNeeded() {
        guard let focusedPluginId,
              rows.contains(where: { $0.kind.pluginId == focusedPluginId }) else {
            return
        }

        focusTask?.cancel()
        withAnimation(PurahMotionPolicy.surface) {
            flashingPluginId = focusedPluginId
        }

        focusTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            guard !Task.isCancelled else { return }
            withAnimation(PurahMotionPolicy.surface) {
                if flashingPluginId == focusedPluginId {
                    flashingPluginId = nil
                }
            }
        }
    }

    private func reload() {
        guard reloadTask == nil else { return }

        let plugins = injectedPlugins ?? PluginRegistry.shared.allPlugins.map {
            PluginStoragePluginSpec(
                id: $0.manifest.id,
                name: $0.manifest.displayName,
                icon: $0.manifest.systemIcon,
                colorHex: $0.manifest.defaultColorHex
            )
        }
        .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }

        let targets = PluginStorageScanner.targets(plugins: plugins, roots: roots)
        rows = targets.map { makeRow(for: $0, plugins: plugins, measurement: nil) }

        let roots = roots
        reloadTask = Task { @MainActor in
            let worker = Task.detached(priority: .utility) {
                PluginStorageScanner.scan(plugins: plugins, roots: roots)
            }
            let measurements = await withTaskCancellationHandler {
                await worker.value
            } onCancel: {
                worker.cancel()
            }
            guard !Task.isCancelled else { return }

            let byID = Dictionary(uniqueKeysWithValues: measurements.map { ($0.target.id, $0) })
            rows = targets.compactMap { target in
                guard let measurement = byID[target.id] else { return nil }
                return makeRow(for: target, plugins: plugins, measurement: measurement)
            }

            if let leftovers = measurements.first(where: { $0.target.kind == .leftovers }),
               !leftovers.leftoverDirectories.isEmpty {
                rows.append(
                    makeRow(for: leftovers.target, plugins: plugins, measurement: leftovers)
                )
            }
            onMeasurements?(measurements)
            reloadTask = nil
        }
    }

    private func makeRow(
        for target: PluginStorageTarget,
        plugins: [PluginStoragePluginSpec],
        measurement: PluginStorageMeasurement?
    ) -> PluginStorageRow {
        let presentation: (name: String, icon: String, colorHex: String, revealURL: URL)
        switch target.kind {
        case .plugin(let id):
            let plugin = plugins.first(where: { $0.id == id })
            presentation = (
                plugin?.name ?? id,
                plugin?.icon ?? "puzzlepiece.extension",
                plugin?.colorHex ?? "#8E8E93",
                target.rootURL
            )
        case .clipboard:
            presentation = (
                "diagnostics.cache.clipboardHistory".localized,
                "doc.on.clipboard.fill",
                "#64D2FF",
                roots.clipboard
            )
        case .vitals:
            presentation = (
                "diagnostics.cache.vitals".localized,
                "waveform.path.ecg",
                "#FF375F",
                roots.vitals
            )
        case .leftovers:
            presentation = (
                "diagnostics.cache.leftovers".localized,
                "shippingbox.fill",
                "#8E8E93",
                roots.pluginsBase
            )
        }

        return PluginStorageRow(
            id: target.id,
            kind: target.kind,
            name: presentation.name,
            icon: presentation.icon,
            color: Color(hex: presentation.colorHex),
            revealURL: presentation.revealURL,
            assetsBytes: measurement?.assetsBytes,
            dataBytes: measurement?.dataBytes,
            cacheBytes: measurement?.cacheBytes,
            dataLocations: measurement?.dataLocations ?? [],
            dataContainerLocations: measurement?.dataContainerLocations ?? [],
            dataEntryLocations: measurement?.dataEntryLocations ?? [],
            cacheLocations: measurement?.cacheLocations ?? [],
            leftoverDirectories: measurement?.leftoverDirectories ?? []
        )
    }
}

private enum StorageInspectorLayout {
    static let spacing: CGFloat = 7
    static let iconWidth: CGFloat = 14
    static let valueWidth: CGFloat = 62
    static let trailingControlWidth: CGFloat = 18
    static let horizontalPadding: CGFloat = 8
}

enum PluginStorageConfirmationCopy {
    @MainActor
    static func title(for kind: PluginStorageRowKind, name: String) -> String {
        switch kind {
        case .clipboard:
            return "diagnostics.cache.confirmClipboard".localized
        case .vitals:
            return "diagnostics.cache.confirmVitals".localized
        case .plugin, .leftovers:
            return String(
                format: "diagnostics.cache.confirmData".localized,
                name
            )
        }
    }
}

private struct PluginStorageRow: Identifiable {
    let id: String
    let kind: PluginStorageRowKind
    let name: String
    let icon: String
    let color: Color
    let revealURL: URL
    let assetsBytes: Int64?
    let dataBytes: Int64?
    let cacheBytes: Int64?
    let dataLocations: [URL]
    let dataContainerLocations: [URL]
    let dataEntryLocations: [URL]
    let cacheLocations: [URL]
    let leftoverDirectories: [URL]
}

private struct PendingStorageDeletion {
    let title: String
    let action: StorageDeletionAction
}

private struct ConsoleSheetTarget: Identifiable {
    let id = UUID()
    let pluginId: String?
}

private enum StorageDeletionAction {
    case data(containers: [URL], entries: [URL])
    case removeDirectories([URL])
}

// MARK: - Storage Display & Sorting Model

enum PluginStorageSortOrder: String, CaseIterable, Sendable {
    case sizeDescending
    case nameAscending

    @MainActor
    var localizedTitle: String {
        switch self {
        case .sizeDescending:
            return SettingsUXCopy.text("diagnostics.cache.sort.size", "Largest")
        case .nameAscending:
            return SettingsUXCopy.text("diagnostics.cache.sort.name", "Name")
        }
    }
}

struct PluginStorageRowDescriptor: Equatable, Sendable {
    let id: String
    let name: String
    let assetsBytes: Int64?
    let dataBytes: Int64?
    let cacheBytes: Int64?
    let isLeftovers: Bool

    var totalBytes: Int64 {
        (assetsBytes ?? 0) + (dataBytes ?? 0) + (cacheBytes ?? 0)
    }

    var isMeasured: Bool {
        assetsBytes != nil && dataBytes != nil && cacheBytes != nil
    }
}

struct PluginStorageDisplayResult: Equatable, Sendable {
    let orderedIDs: [String]
    let shareByID: [String: Double]
    let reclaimableCacheBytes: Int64
}

enum PluginStorageDisplayModel {
    static func organize(
        _ rows: [PluginStorageRowDescriptor],
        sortOrder: PluginStorageSortOrder,
        nonEmptyOnly: Bool
    ) -> PluginStorageDisplayResult {
        let filtered: [PluginStorageRowDescriptor]
        if nonEmptyOnly {
            filtered = rows.filter { !$0.isMeasured || $0.totalBytes > 0 }
        } else {
            filtered = rows
        }

        let sorted = filtered.sorted { lhs, rhs in
            if lhs.isLeftovers != rhs.isLeftovers {
                return !lhs.isLeftovers
            }
            switch sortOrder {
            case .sizeDescending:
                if lhs.totalBytes != rhs.totalBytes {
                    return lhs.totalBytes > rhs.totalBytes
                }
                return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
            case .nameAscending:
                return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
            }
        }

        let nonLeftoverTotals = rows
            .filter { !$0.isLeftovers }
            .map(\.totalBytes)
        let maxBytes = max(nonLeftoverTotals.max() ?? 0, rows.map(\.totalBytes).max() ?? 0)

        var shares: [String: Double] = [:]
        for row in sorted {
            if maxBytes > 0 && row.totalBytes > 0 {
                shares[row.id] = min(1.0, Double(row.totalBytes) / Double(maxBytes))
            } else {
                shares[row.id] = 0
            }
        }

        let reclaimable = rows.reduce(Int64(0)) { $0 + ($1.cacheBytes ?? 0) }
        return PluginStorageDisplayResult(
            orderedIDs: sorted.map(\.id),
            shareByID: shares,
            reclaimableCacheBytes: reclaimable
        )
    }
}
