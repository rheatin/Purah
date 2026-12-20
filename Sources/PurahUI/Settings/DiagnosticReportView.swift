// Sources/PurahUI/Settings/DiagnosticReportView.swift
import SwiftUI
import AppKit
import PurahCore

public struct DiagnosticReportView: View {
    public let store: PurahWorkspaceStore
    public var focusedPodId: String? = nil
    public var focusNonce: Int = 0

    @State private var logEntries: [DiagnosticLogEntry] = []
    @State private var crashLogText: String? = nil
    @State private var copyFeedback: Bool = false
    @State private var exportFeedback: DiagnosticExportFeedback? = nil
    @State private var traceLevelFilter: DiagnosticTraceLevelFilter = .all
    @State private var traceSearchQuery: String = ""
    @FocusState private var isTraceSearchFocused: Bool
    @State private var focusTask: Task<Void, Never>?
    @State private var storageSnapshot: SystemStorageSnapshot?

    private var logger: DiagnosticLogger { DiagnosticLogger.shared }
    private var palette: ThemePalette { ThemeManager.shared.palette }
    @Environment(\.colorScheme) private var colorScheme
    private var tokens: PurahSurfaceTokens { PurahSurfaceTokens(colorScheme: colorScheme) }
    private let storageRoots: PluginStorageRoots

    public init(
        store: PurahWorkspaceStore,
        focusedPodId: String? = nil,
        focusNonce: Int = 0
    ) {
        self.init(
            store: store,
            focusedPodId: focusedPodId,
            focusNonce: focusNonce,
            storageRoots: .live
        )
    }

    init(
        store: PurahWorkspaceStore,
        focusedPodId: String? = nil,
        focusNonce: Int = 0,
        storageRoots: PluginStorageRoots
    ) {
        self.store = store
        self.focusedPodId = focusedPodId
        self.focusNonce = focusNonce
        self.storageRoots = storageRoots
    }

    public var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical, showsIndicators: true) {
                VStack(alignment: .leading, spacing: 16) {
                    headerCard
                    if let feedback = exportFeedback {
                        exportFeedbackBanner(feedback)
                    }
                    crashCard
                    runtimeCard
                    diskCard

                    PluginStorageInspectorView(
                        roots: storageRoots,
                        plugins: nil,
                        focusedPluginId: focusedPodId,
                        focusNonce: focusNonce,
                        onMeasurements: {
                            storageSnapshot = SystemStorageSnapshot(measurements: $0)
                        }
                    )

                    logCard
                }
                .padding(24)
                .frame(maxWidth: 900, alignment: .topLeading)
                .frame(maxWidth: .infinity, alignment: .topLeading)
            }
            .frame(minHeight: 560)
            .onAppear {
                DiagnosticLogger.shared.startWatchdog()
                refreshLogs()
                focusStoragePod(using: proxy)
            }
            .onChange(of: focusNonce) { _, _ in
                focusStoragePod(using: proxy)
            }
            .onDisappear {
                focusTask?.cancel()
                focusTask = nil
                // The stall meter wakes the main actor once a second; it exists
                // only while this page is on screen.
                DiagnosticLogger.shared.stopWatchdog()
            }
            .task {
                while !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: 1_500_000_000)
                    refreshLogs()
                }
            }
        }
    }

    private func focusStoragePod(using proxy: ScrollViewProxy) {
        guard let focusedPodId else { return }
        focusTask?.cancel()
        focusTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 80_000_000)
            guard !Task.isCancelled else { return }
            withAnimation(PurahMotionPolicy.surface) {
                proxy.scrollTo(
                    PluginStorageFocus.rowID(forPluginId: focusedPodId),
                    anchor: .center
                )
            }
        }
    }

    private static let timeFormatter: DateFormatter = {
        let df = DateFormatter()
        df.dateFormat = "HH:mm:ss"
        return df
    }()

    private func refreshLogs() {
        logEntries = logger.recentEntries(limit: 150)
        crashLogText = CrashReporter.readLog()
    }

    private func badgeColor(for level: DiagnosticLogLevel) -> Color {
        switch level {
        case .debug: return tokens.hudSecondaryInk
        case .info: return tokens.primaryAccent
        case .warning: return tokens.warningAccent
        case .error: return tokens.dangerAccent
        }
    }

    private func toneColor(for tone: SystemReadoutTone) -> Color {
        switch tone {
        case .ok: return tokens.successAccent
        case .warning: return tokens.warningAccent
        case .neutral: return tokens.hudSecondaryInk
        }
    }

    @ViewBuilder
    private func exportFeedbackBanner(_ feedback: DiagnosticExportFeedback) -> some View {
        let accent = feedback.isError ? tokens.dangerAccent : tokens.successAccent
        HStack(spacing: 8) {
            Image(systemName: feedback.isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .foregroundColor(accent)
            Text(feedback.message)
                .font(.caption.weight(.medium))
                .foregroundColor(tokens.hudPrimaryInk)
                .lineLimit(2)
            Spacer()
            if let fileURL = feedback.fileURL {
                Button("diagnostics.cache.reveal".localized) {
                    NSWorkspace.shared.activateFileViewerSelecting([fileURL])
                }
                .buttonStyle(.tactile)
                .font(.caption.weight(.medium))
            }
            Button {
                withAnimation(PurahMotionPolicy.hoverSoft) {
                    exportFeedback = nil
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
        .padding(.vertical, 8)
        .background(accent.opacity(0.10))
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(accent.opacity(0.32), lineWidth: 1)
        )
    }

    @ViewBuilder
    private var headerCard: some View {
        let controlRadius = CGFloat(tokens.geometry.controlRadius)
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(palette.primaryAccent.opacity(0.14))
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(palette.primaryAccent.opacity(0.5), lineWidth: 1)
                Image(systemName: "gauge.with.dots.needle.67percent")
                    .font(.system(size: 15))
                    .foregroundColor(palette.primaryAccent)
            }
            .frame(width: 34, height: 34)

            VStack(alignment: .leading, spacing: 2) {
                Text("tab.system".localized)
                    .font(.headline.weight(.semibold))
                    .foregroundColor(tokens.hudPrimaryInk)
                Text("system.subtitle".localized)
                    .font(.caption)
                    .foregroundColor(tokens.hudSecondaryInk)
            }

            Spacer(minLength: 12)

            Button {
                exportDiagnosticReport()
            } label: {
                Label(
                    SettingsUXCopy.text("diagnostics.exportReport", "Export Report (.log)"),
                    systemImage: "square.and.arrow.up"
                )
                .font(.caption.weight(.semibold))
                .foregroundColor(palette.primaryAccent.contrastingSolidInk)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(palette.primaryAccent)
                .clipShape(RoundedRectangle(cornerRadius: controlRadius, style: .continuous))
            }
            .buttonStyle(.tactile)

            Button {
                copyReportToClipboard()
            } label: {
                Label(
                    copyFeedback
                        ? SettingsUXCopy.text("diagnostics.copied", "Copied")
                        : SettingsUXCopy.text("diagnostics.copyReport", "Copy Report"),
                    systemImage: copyFeedback ? "checkmark" : "doc.on.doc"
                )
                .font(.caption.weight(.medium))
            }
            .buttonStyle(.tactile)
        }
        .cardSurface(palette: palette)
    }

    @ViewBuilder
    private var crashCard: some View {
        let hasCrashes = crashLogText != nil
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Label("diagnostics.crash.title".localized, systemImage: hasCrashes ? "exclamationmark.triangle.fill" : "checkmark.shield.fill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundColor(hasCrashes ? tokens.dangerAccent : tokens.hudPrimaryInk)

                Spacer(minLength: 8)

                Button {
                    revealIPSReports()
                } label: {
                    Label("diagnostics.crash.revealIPS".localized, systemImage: "folder")
                        .font(.caption.weight(.medium))
                }
                .buttonStyle(.tactile)
                .help("diagnostics.crash.revealIPSHelp".localized)

                Button {
                    reportIssueOnGitHub()
                } label: {
                    Label("diagnostics.crash.reportGitHub".localized, systemImage: "ladybug")
                        .font(.caption.weight(.medium))
                }
                .buttonStyle(.tactile)
                .help("diagnostics.crash.reportGitHubHelp".localized)

                Button {
                    clearCrashLog()
                } label: {
                    Label("diagnostics.crash.clear".localized, systemImage: "trash")
                        .font(.caption.weight(.medium))
                        .foregroundColor(hasCrashes ? tokens.dangerAccent : tokens.hudSecondaryInk.opacity(0.65))
                }
                .buttonStyle(.tactile)
                .disabled(!hasCrashes)
                .help("diagnostics.crash.clearHelp".localized)
            }

            if let crashLogText {
                ScrollView(.vertical, showsIndicators: true) {
                    Text(crashLogText)
                        .font(.system(size: 9.5, design: .monospaced))
                        .foregroundColor(tokens.hudPrimaryInk)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(8)
                }
                .frame(minHeight: 96, maxHeight: 180)
                .background(tokens.dangerAccent.opacity(0.05))
                .cornerRadius(8)
                .overlay(
                    RoundedRectangle(cornerRadius: 8)
                        .stroke(tokens.dangerAccent.opacity(0.25), lineWidth: 1)
                )
            } else {
                Text("diagnostics.crash.empty".localized)
                    .font(.caption)
                    .foregroundColor(tokens.hudSecondaryInk)
            }
        }
        .cardSurface(palette: palette)
    }

    private func clearCrashLog() {
        CrashReporter.clearLog()
        crashLogText = nil
    }

    private func revealIPSReports() {
        let dir = CrashReporter.diagnosticReportsDirectory
        if let latest = CrashReporter.latestIPSReportURL(in: dir) {
            NSWorkspace.shared.activateFileViewerSelecting([latest])
            return
        }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        NSWorkspace.shared.open(dir)
    }

    private func reportIssueOnGitHub() {
        copyReportToClipboard()
        let url = CrashReporter.gitHubIssueURL(hasCrashLog: crashLogText != nil)
        NSWorkspace.shared.open(url)
    }

    private var runtimeCard: some View {
        let left = SystemRailCapacityReadout(ratio: store.capacityRatio(for: .left))
        let right = SystemRailCapacityReadout(ratio: store.capacityRatio(for: .right))
        let breathing = store.isDynamicBreathingEnabled
        let leftTail = SystemRailCapacityTail.resolve(
            ratio: left.ratio,
            breathingEnabled: breathing,
            freePoints: freeRailPoints(for: .left)
        )
        let rightTail = SystemRailCapacityTail.resolve(
            ratio: right.ratio,
            breathingEnabled: breathing,
            freePoints: freeRailPoints(for: .right)
        )
        let stalls = logger.mainThreadStallsCount

        return sectionCard(title: "system.runtime".localized) {
            VStack(spacing: 0) {
                readoutRow(
                    key: SettingsUXCopy.text("diagnostics.runtime.mainThread", "Main thread"),
                    value: SettingsUXCopy.format("diagnostics.runtime.stallsCount", "%@ stalls", String(stalls)),
                    tail: "",
                    tone: SystemRuntimeSummary.stallTone(stalls)
                )
                readoutRow(
                    key: SettingsUXCopy.text("diagnostics.runtime.telemetry", "Telemetry"),
                    value: "1.0 s",
                    tail: SettingsUXCopy.text("diagnostics.runtime.native", "native"),
                    tone: .neutral
                )
                readoutRow(
                    key: SettingsUXCopy.text("diagnostics.runtime.leftRail", "Left rail"),
                    value: left.text,
                    tail: leftTail.text,
                    tone: left.tone
                )
                readoutRow(
                    key: SettingsUXCopy.text("diagnostics.runtime.rightRail", "Right rail"),
                    value: right.text,
                    tail: rightTail.text,
                    tone: right.tone
                )
            }
        }
    }

    private func freeRailPoints(for edge: MountEdge) -> Int {
        let free = store.availableScreenHeight(for: edge) - store.totalRequiredHeight(for: edge)
        return Int(max(free, 0).rounded())
    }

    private var diskCard: some View {
        let snapshot = storageSnapshot

        return sectionCard(title: "system.disk".localized) {
            VStack(spacing: 0) {
                readoutRow(
                    key: SettingsUXCopy.text("diagnostics.disk.total", "Total"),
                    value: snapshot.map { PurahPluginFileStorage.format($0.totalBytes) } ?? "…",
                    tail: snapshot.map { SystemStoreCount.text($0.storeCount) } ?? "…",
                    tone: .neutral
                )
                readoutRow(
                    key: "diagnostics.cache.clipboardHistory".localized,
                    value: snapshot.map { PurahPluginFileStorage.format($0.clipboardBytes) } ?? "…",
                    tail: "system.oneStore".localized,
                    tone: .neutral
                )
                readoutRow(
                    key: "diagnostics.cache.vitals".localized,
                    value: snapshot.map { PurahPluginFileStorage.format($0.vitalsBytes) } ?? "…",
                    tail: "system.oneStore".localized,
                    tone: .neutral
                )
                readoutRow(
                    key: "diagnostics.cache.column.assets".localized,
                    value: snapshot.map { PurahPluginFileStorage.format($0.assetsBytes) } ?? "…",
                    tail: "system.assetsNote".localized,
                    tone: .neutral
                )
            }
        }
    }

    @ViewBuilder
    private var logCard: some View {
        let traceResult = DiagnosticTraceFilter.filter(
            logEntries,
            levelFilter: traceLevelFilter,
            searchQuery: traceSearchQuery
        )
        let controlRadius = CGFloat(tokens.geometry.controlRadius)

        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Label(
                    SettingsUXCopy.text("diagnostics.trace.title", "Diagnostic Trace Log"),
                    systemImage: "terminal.fill"
                )
                .font(.subheadline.weight(.semibold))
                .foregroundColor(tokens.hudPrimaryInk)

                Text(traceResult.countBadgeText)
                    .font(tokens.monoFont(size: 9.5, weight: .semibold))
                    .foregroundColor(tokens.hudSecondaryInk)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(tokens.controlFill))

                if traceResult.errorCount > 0 {
                    Text(SettingsUXCopy.format("pluginConsole.errorsBadge", "%@ err", String(traceResult.errorCount)))
                        .font(tokens.monoFont(size: 9, weight: .semibold))
                        .foregroundColor(tokens.dangerAccent.adaptiveInk(for: colorScheme))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1.5)
                        .background(Capsule().fill(tokens.dangerAccent.opacity(0.14)))
                }

                Spacer()

                Button("vitals.refresh".localized) {
                    refreshLogs()
                }
                .buttonStyle(.tactile)
                .font(.caption)

                Button("pluginConsole.clear".localized) {
                    logger.clear()
                    refreshLogs()
                }
                .buttonStyle(.plain)
                .font(.caption)
                .foregroundColor(tokens.hudSecondaryInk)
                .disabled(logEntries.isEmpty)
                .opacity(logEntries.isEmpty ? 0.45 : 1)
            }

            HStack(spacing: 8) {
                PurahThemedSegmentedPicker(
                    options: DiagnosticTraceLevelFilter.allCases,
                    selection: $traceLevelFilter,
                    titleForOption: { $0.localizedTitle }
                )
                .fixedSize(horizontal: true, vertical: false)

                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .font(.caption)
                        .foregroundColor(tokens.hudSecondaryInk)
                    TextField(
                        SettingsUXCopy.text("diagnostics.trace.searchPlaceholder", "Filter category or message…"),
                        text: $traceSearchQuery
                    )
                    .textFieldStyle(.plain)
                    .font(tokens.bodyFont(size: 10.5, weight: .regular))
                    .foregroundColor(tokens.hudPrimaryInk)
                    .focused($isTraceSearchFocused)

                    if !traceSearchQuery.isEmpty {
                        Button {
                            traceSearchQuery = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.caption)
                                .foregroundColor(tokens.hudSecondaryInk)
                        }
                        .buttonStyle(.plain)
                        .help("help.clearSearch".localized)
                        .accessibilityLabel("help.clearSearch".localized)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .purahRecessedWell(cornerRadius: controlRadius, isFocused: isTraceSearchFocused)
                .frame(maxWidth: .infinity)
            }

            ScrollView(.vertical, showsIndicators: true) {
                LazyVStack(alignment: .leading, spacing: 3) {
                    if traceResult.entries.isEmpty {
                        if traceResult.isFilteredEmpty {
                            VStack(spacing: 8) {
                                Text(
                                    SettingsUXCopy.format(
                                        "diagnostics.trace.filteredEmpty",
                                        "No trace entries match the current filter (%@ hidden).",
                                        String(traceResult.hiddenCount)
                                    )
                                )
                                .font(.caption)
                                .foregroundColor(tokens.hudSecondaryInk)

                                Button(SettingsUXCopy.text("pluginConsole.resetFilters", "Reset Filters")) {
                                    withAnimation(PurahMotionPolicy.hoverSoft) {
                                        traceLevelFilter = .all
                                        traceSearchQuery = ""
                                    }
                                }
                                .buttonStyle(.tactile)
                                .font(.caption.weight(.semibold))
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 32)
                        } else {
                            Text("diagnostics.empty".localized)
                                .font(.caption.monospaced())
                                .foregroundColor(tokens.hudSecondaryInk)
                                .padding(8)
                        }
                    } else {
                        ForEach(traceResult.entries) { entry in
                            HStack(alignment: .top, spacing: 6) {
                                Text(Self.timeFormatter.string(from: entry.timestamp))
                                    .font(.system(size: 8.5, weight: .medium, design: .monospaced))
                                    .foregroundColor(tokens.hudSecondaryInk)

                                Text(entry.level.rawValue)
                                    .font(.system(size: 8, weight: .bold, design: .monospaced))
                                    .padding(.horizontal, 4)
                                    .padding(.vertical, 1)
                                    .background(badgeColor(for: entry.level).opacity(0.18))
                                    .foregroundColor(badgeColor(for: entry.level).adaptiveInk(for: colorScheme))
                                    .cornerRadius(3)

                                Text("[\(entry.category)]")
                                    .font(.system(size: 9, weight: .medium, design: .monospaced))
                                    .foregroundColor(tokens.hudSecondaryInk)

                                Text(entry.message)
                                    .font(.system(size: 9, design: .monospaced))
                                    .foregroundColor(tokens.hudPrimaryInk)
                                    .textSelection(.enabled)

                                Spacer()
                            }
                            .padding(.vertical, 2)
                        }
                    }
                }
                .padding(8)
            }
            .frame(height: 220)
            .background(tokens.hudPrimaryInk.opacity(0.03))
            .cornerRadius(8)
        }
        .cardSurface(palette: palette)
    }

    private func sectionCard<Content: View>(
        title: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                .foregroundColor(tokens.hudPrimaryInk)
            content()
        }
        .cardSurface(palette: palette)
    }

    private func readoutRow(
        key: String,
        value: String,
        tail: String,
        tone: SystemReadoutTone
    ) -> some View {
        HStack(spacing: 8) {
            Text(key)
                .font(.system(size: 11, design: .rounded))
                .foregroundColor(tokens.hudSecondaryInk)
                .lineLimit(1)

            Spacer(minLength: 12)

            Text(value)
                .font(.system(size: 11.5, design: .monospaced))
                .monospacedDigit()
                .foregroundColor(tone == .warning ? toneColor(for: tone) : tokens.hudPrimaryInk)

            HStack(spacing: 5) {
                if tail.isEmpty, tone != .neutral {
                    Circle()
                        .fill(toneColor(for: tone))
                        .frame(width: 5, height: 5)
                } else if !tail.isEmpty {
                    Text(tail)
                        .font(.system(size: 9.5, design: .rounded))
                        .foregroundColor(tone == .neutral ? tokens.hudSecondaryInk : toneColor(for: tone))
                }
            }
            .frame(width: 110, alignment: .trailing)
        }
        .padding(.vertical, 10)
    }

    private func copyReportToClipboard() {
        let report = logger.generateReport(store: store)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(report, forType: .string)
        withAnimation(PurahMotionPolicy.hoverSoft) {
            copyFeedback = true
        }
        Task {
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            await MainActor.run {
                withAnimation(PurahMotionPolicy.hoverSoft) {
                    copyFeedback = false
                }
            }
        }
    }

    private func exportDiagnosticReport() {
        let report = logger.generateReport(store: store)
        let savePanel = NSSavePanel()
        savePanel.title = SettingsUXCopy.text("diagnostics.exportReport", "Export Report (.log)")
        let fileName = "Purah-Diagnostic-Report-\(Date().ISO8601Format()).log"
        PurahExportPathManager.configureSavePanel(savePanel, suggestedFileName: fileName)
        savePanel.allowedContentTypes = [.plainText]

        savePanel.begin { result in
            guard result == .OK, let url = savePanel.url else { return }
            PurahExportPathManager.updateLastDirectory(from: url)
            do {
                try report.write(to: url, atomically: true, encoding: .utf8)
                withAnimation(PurahMotionPolicy.hoverSoft) {
                    exportFeedback = DiagnosticExportFeedback(
                        message: SettingsUXCopy.format(
                            "diagnostics.exportSaved",
                            "Report exported to %@",
                            url.lastPathComponent
                        ),
                        isError: false,
                        fileURL: url
                    )
                }
            } catch {
                withAnimation(PurahMotionPolicy.hoverSoft) {
                    exportFeedback = DiagnosticExportFeedback(
                        message: SettingsUXCopy.format(
                            "diagnostics.exportFailed",
                            "Failed to export report: %@",
                            error.localizedDescription
                        ),
                        isError: true,
                        fileURL: nil
                    )
                }
            }
        }
    }
}

private struct DiagnosticExportFeedback: Equatable {
    let message: String
    let isError: Bool
    let fileURL: URL?
}

enum DiagnosticTraceLevelFilter: String, CaseIterable, Identifiable, Sendable {
    case all
    case warnings
    case errors

    var id: String { rawValue }

    @MainActor
    var localizedTitle: String {
        switch self {
        case .all: return "pluginConsole.level.all".localized
        case .warnings: return "pluginConsole.level.warnings".localized
        case .errors: return "pluginConsole.level.errors".localized
        }
    }

    func matches(_ level: DiagnosticLogLevel) -> Bool {
        switch self {
        case .all: return true
        case .warnings: return level == .warning || level == .error
        case .errors: return level == .error
        }
    }
}

struct DiagnosticTraceFilterResult: Sendable {
    let entries: [DiagnosticLogEntry]
    let totalCount: Int
    let errorCount: Int
    let warningCount: Int
    let hasActiveFilter: Bool

    var hiddenCount: Int {
        max(0, totalCount - entries.count)
    }

    var isFilteredEmpty: Bool {
        entries.isEmpty && totalCount > 0 && hasActiveFilter
    }

    var countBadgeText: String {
        hasActiveFilter ? "\(entries.count) / \(totalCount)" : "\(totalCount)"
    }
}

enum DiagnosticTraceFilter {
    static func filter(
        _ entries: [DiagnosticLogEntry],
        levelFilter: DiagnosticTraceLevelFilter,
        searchQuery: String
    ) -> DiagnosticTraceFilterResult {
        let trimmed = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let errorCount = entries.filter { $0.level == .error }.count
        let warningCount = entries.filter { $0.level == .warning }.count

        let matched = entries.filter { entry in
            guard levelFilter.matches(entry.level) else { return false }
            guard !trimmed.isEmpty else { return true }
            return entry.category.localizedCaseInsensitiveContains(trimmed)
                || entry.message.localizedCaseInsensitiveContains(trimmed)
                || entry.level.rawValue.localizedCaseInsensitiveContains(trimmed)
        }

        return DiagnosticTraceFilterResult(
            entries: matched,
            totalCount: entries.count,
            errorCount: errorCount,
            warningCount: warningCount,
            hasActiveFilter: levelFilter != .all || !trimmed.isEmpty
        )
    }
}

enum SystemReadoutTone: Equatable, Sendable {
    case ok
    case warning
    case neutral

    var color: Color {
        switch self {
        case .ok: return .green
        case .warning: return .orange
        case .neutral: return .secondary
        }
    }
}

struct SystemRailCapacityReadout: Equatable, Sendable {
    let ratio: Double

    var text: String {
        "\(Int((ratio * 100).rounded())) %"
    }

    var isOverCapacity: Bool {
        ratio >= 1.0
    }

    var tone: SystemReadoutTone {
        isOverCapacity ? .warning : .ok
    }
}

enum SystemRailCapacityTail: Equatable, Sendable {
    case free(Int)
    case compressing
    case pageTwo

    static func resolve(
        ratio: Double,
        breathingEnabled: Bool,
        freePoints: Int
    ) -> SystemRailCapacityTail {
        guard ratio < 1.0 else {
            return breathingEnabled ? .compressing : .pageTwo
        }
        return .free(max(freePoints, 0))
    }

    @MainActor
    var text: String {
        switch self {
        case .free(let points):
            return String(format: "system.rail.free".localized, String(points))
        case .compressing:
            return "system.rail.compressing".localized
        case .pageTwo:
            return "system.rail.pageTwo".localized
        }
    }
}

@MainActor
enum SystemStoreCount {
    static func text(_ count: Int) -> String {
        count == 1
            ? "system.oneStore".localized
            : String(format: "system.stores".localized, String(count))
    }
}

enum SystemRuntimeSummary {
    static func stallTone(_ count: Int) -> SystemReadoutTone {
        count == 0 ? .ok : .warning
    }
}

struct SystemStorageSnapshot: Equatable, Sendable {
    let totalBytes: Int64
    let storeCount: Int
    let clipboardBytes: Int64
    let vitalsBytes: Int64
    let assetsBytes: Int64

    init(measurements: [PluginStorageMeasurement]) {
        // Leftovers are the same uninstalled-plugin bytes already counted under
        // each store's own row, so including them here would double the total.
        let stores = measurements.filter { $0.target.kind != .leftovers }
        totalBytes = stores.reduce(0) {
            $0 + $1.assetsBytes + $1.dataBytes + $1.cacheBytes
        }
        storeCount = stores.count
        clipboardBytes = stores
            .first { $0.target.kind == .clipboard }?
            .dataBytes ?? 0
        vitalsBytes = stores
            .first { $0.target.kind == .vitals }?
            .dataBytes ?? 0
        assetsBytes = stores.reduce(0) { $0 + $1.assetsBytes }
    }
}

private extension View {
    func cardSurface(palette: ThemePalette) -> some View {
        padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(palette.surfaceBackground)
            .cornerRadius(10)
            .overlay(
                RoundedRectangle(cornerRadius: 10)
                    .stroke(palette.borderColor.opacity(0.4), lineWidth: 1)
            )
    }
}
