// Sources/PurahUI/Settings/PluginConsoleView.swift
import SwiftUI
import AppKit
import PurahCore

/// Per-plugin developer console and structured error inspector.
///
/// Surfaces ring-buffered ABI decode failures, host bridge rejections, and
/// isolated `PurahPluginHost` crash/timeout diagnostics filtered by plugin ID.
@MainActor
public struct PluginConsoleView: View {
    public let console: PluginDiagnosticConsole
    public let onClose: (() -> Void)?

    private enum LevelFilter: String, CaseIterable, Identifiable {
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

        var minimumLevel: PluginDiagnosticLevel? {
            switch self {
            case .all: return nil
            case .warnings: return .warning
            case .errors: return .error
            }
        }
    }

    @State private var selectedPluginId: String?
    @State private var levelFilter: LevelFilter = .all
    @State private var searchQuery: String = ""
    @State private var copiedFeedback: Bool = false
    @State private var searchFocusNonce: Int = 0
    @FocusState private var isSearchFocused: Bool

    @Environment(\.colorScheme) private var colorScheme

    private var tokens: PurahSurfaceTokens {
        _ = ThemeManager.shared.activeThemePackId
        return ThemeManager.shared.surfaceTokens(for: colorScheme)
    }

    private static let timeFormatter: DateFormatter = {
        let df = DateFormatter()
        df.dateFormat = "HH:mm:ss.SSS"
        return df
    }()

    public init(
        console: PluginDiagnosticConsole = .shared,
        initialPluginFilter: String? = nil,
        onClose: (() -> Void)? = nil
    ) {
        self.console = console
        self.onClose = onClose
        _selectedPluginId = State(initialValue: initialPluginFilter)
    }

    private var availablePluginIds: [String] {
        var ids = Set(console.trackedPluginIds())
        if let selectedPluginId, !selectedPluginId.isEmpty {
            ids.insert(selectedPluginId)
        }
        return ids.sorted()
    }

    private var filterSummary: PluginConsoleFilterSummary {
        let allScopeEvents = console.events(for: nil, minimumLevel: nil, searchQuery: nil)
        let matchingEvents = console.events(
            for: selectedPluginId,
            minimumLevel: levelFilter.minimumLevel,
            searchQuery: searchQuery
        )
        return PluginConsoleFilterSummary(
            allEvents: allScopeEvents,
            matchingEvents: matchingEvents,
            selectedPluginId: selectedPluginId,
            hasLevelFilter: levelFilter != .all,
            searchQuery: searchQuery
        )
    }

    public var body: some View {
        let _ = console.revision
        let currentTokens = tokens
        let cardRadius = CGFloat(currentTokens.geometry.cardRadius)
        let controlRadius = CGFloat(currentTokens.geometry.controlRadius)
        let summary = filterSummary

        VStack(alignment: .leading, spacing: 12) {
            headerRow(tokens: currentTokens, controlRadius: controlRadius, summary: summary)
            filterBar(tokens: currentTokens, controlRadius: controlRadius)

            Divider()
                .background(currentTokens.hairlineBorder)

            logBody(summary: summary, tokens: currentTokens, cardRadius: cardRadius)
        }
        .padding(18)
        .frame(minWidth: 600, minHeight: 420)
        .background(currentTokens.surface0)
    }

    private func headerRow(
        tokens: PurahSurfaceTokens,
        controlRadius: CGFloat,
        summary: PluginConsoleFilterSummary
    ) -> some View {
        let eventCount = summary.matchingCount
        return HStack(spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                    .fill(tokens.primaryAccent.opacity(0.16))
                    .overlay(
                        RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                            .stroke(tokens.primaryAccent.opacity(0.38), lineWidth: 1)
                    )
                Image(systemName: "terminal.fill")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(tokens.primaryAccent.adaptiveInk(for: colorScheme))
            }
            .frame(width: 34, height: 34)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text("pluginConsole.title".localized)
                        .font(tokens.displayFont(size: 14, weight: .bold))
                        .foregroundColor(tokens.hudPrimaryInk)

                    Text(summary.countBadgeText)
                        .font(tokens.monoFont(size: 10, weight: .semibold))
                        .foregroundColor(tokens.hudSecondaryInk)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(tokens.controlFill))

                    if summary.errorCount > 0 {
                        Text(SettingsUXCopy.format("pluginConsole.errorsBadge", "%@ err", String(summary.errorCount)))
                            .font(tokens.monoFont(size: 9.5, weight: .semibold))
                            .foregroundColor(tokens.dangerAccent.adaptiveInk(for: colorScheme))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1.5)
                            .background(Capsule().fill(tokens.dangerAccent.opacity(0.14)))
                    }

                    if summary.warningCount > 0 {
                        Text(SettingsUXCopy.format("pluginConsole.warningsBadge", "%@ warn", String(summary.warningCount)))
                            .font(tokens.monoFont(size: 9.5, weight: .semibold))
                            .foregroundColor(tokens.warningAccent.adaptiveInk(for: colorScheme))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1.5)
                            .background(Capsule().fill(tokens.warningAccent.opacity(0.14)))
                    }
                }

                Text("pluginConsole.subtitle".localized)
                    .font(tokens.bodyFont(size: 11, weight: .regular))
                    .foregroundColor(tokens.hudSecondaryInk)
                    .lineLimit(1)
            }

            Spacer(minLength: 8)

            Button {
                copyLogs()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: copiedFeedback ? "checkmark" : "doc.on.doc")
                        .font(.system(size: 10, weight: .semibold))
                    Text(copiedFeedback ? "pluginConsole.copied".localized : "pluginConsole.copy".localized)
                        .font(tokens.bodyFont(size: 11, weight: .medium))
                }
                .foregroundColor(tokens.hudPrimaryInk)
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .background(tokens.controlFill)
                .clipShape(RoundedRectangle(cornerRadius: controlRadius, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                        .stroke(tokens.cardBorder, lineWidth: 1)
                )
            }
            .buttonStyle(.tactile)
            .disabled(eventCount == 0)
            .opacity(eventCount == 0 ? 0.45 : 1)
            .help("pluginConsole.copy".localized)
            .accessibilityLabel("pluginConsole.copy".localized)

            Button {
                clearCurrentFilter()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "trash")
                        .font(.system(size: 10, weight: .semibold))
                    Text("pluginConsole.clear".localized)
                        .font(tokens.bodyFont(size: 11, weight: .medium))
                }
                .foregroundColor(tokens.dangerAccent.adaptiveInk(for: colorScheme))
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .background(tokens.dangerAccent.opacity(0.12))
                .clipShape(RoundedRectangle(cornerRadius: controlRadius, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                        .stroke(tokens.dangerAccent.opacity(0.32), lineWidth: 1)
                )
            }
            .buttonStyle(.tactile)
            .disabled(console.eventCount(for: selectedPluginId) == 0)
            .opacity(console.eventCount(for: selectedPluginId) == 0 ? 0.45 : 1)
            .help("pluginConsole.clearHelp".localized)
            .accessibilityLabel("pluginConsole.clearHelp".localized)

            if let onClose {
                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(tokens.hudSecondaryInk)
                        .frame(width: 24, height: 24)
                        .background(tokens.controlFill)
                        .clipShape(Circle())
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.cancelAction)
                .help("help.dismiss".localized)
                .accessibilityLabel("help.dismiss".localized)
            }
        }
    }

    private func filterBar(tokens: PurahSurfaceTokens, controlRadius: CGFloat) -> some View {
        HStack(spacing: 8) {
            PurahDropdown(
                entries: pluginPickerEntries(),
                presentation: .popover(),
                panelWidth: 230,
                panelMaxHeight: 260
            ) {
                HStack(spacing: 5) {
                    Image(systemName: "puzzlepiece.extension")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundColor(tokens.primaryAccent.adaptiveInk(for: colorScheme))
                    Text(selectedPluginId ?? "pluginConsole.allPlugins".localized)
                        .font(tokens.monoFont(size: 10.5, weight: .medium))
                        .foregroundColor(tokens.hudPrimaryInk)
                        .lineLimit(1)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 8, weight: .bold))
                        .foregroundColor(tokens.hudSecondaryInk)
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .background(tokens.controlFill)
                .clipShape(RoundedRectangle(cornerRadius: controlRadius, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                        .stroke(tokens.cardBorder, lineWidth: 1)
                )
            }
            .help("pluginConsole.filterPluginHelp".localized)
            .accessibilityLabel("pluginConsole.filterPluginHelp".localized)

            PurahThemedSegmentedPicker(
                options: LevelFilter.allCases,
                selection: $levelFilter,
                titleForOption: { $0.localizedTitle }
            )
            .fixedSize(horizontal: true, vertical: false)

            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.caption)
                    .foregroundColor(tokens.hudSecondaryInk)
                TextField("pluginConsole.searchPlaceholder".localized, text: $searchQuery)
                    .textFieldStyle(.plain)
                    .font(tokens.bodyFont(size: 11, weight: .regular))
                    .foregroundColor(tokens.hudPrimaryInk)
                    .focused($isSearchFocused)
                if !searchQuery.isEmpty {
                    Button {
                        searchQuery = ""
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
            .purahRecessedWell(cornerRadius: controlRadius, isFocused: isSearchFocused)
            .purahAutoFocusTextField(trigger: searchFocusNonce)
            .frame(maxWidth: .infinity)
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
        }
    }

    private func logBody(
        summary: PluginConsoleFilterSummary,
        tokens: PurahSurfaceTokens,
        cardRadius: CGFloat
    ) -> some View {
        let events = summary.matchingEvents
        let controlRadius = CGFloat(tokens.geometry.controlRadius)
        return Group {
            if events.isEmpty {
                VStack(spacing: 8) {
                    Spacer()
                    Image(systemName: summary.isFilteredEmpty ? "line.3.horizontal.decrease.circle" : "checkmark.seal")
                        .font(.system(size: 26))
                        .foregroundColor(tokens.hudSecondaryInk.opacity(0.65))
                    if summary.isFilteredEmpty {
                        Text(
                            SettingsUXCopy.format(
                                "pluginConsole.filteredEmpty",
                                "No events match the active filters (%@ hidden).",
                                String(summary.hiddenCount)
                            )
                        )
                        .font(tokens.bodyFont(size: 11.5, weight: .medium))
                        .foregroundColor(tokens.hudSecondaryInk)

                        Button {
                            withAnimation(PurahMotionPolicy.hoverSoft) {
                                selectedPluginId = nil
                                levelFilter = .all
                                searchQuery = ""
                            }
                        } label: {
                            Text(SettingsUXCopy.text("pluginConsole.resetFilters", "Reset Filters"))
                                .font(tokens.bodyFont(size: 11, weight: .semibold))
                                .foregroundColor(tokens.primaryAccent.adaptiveInk(for: colorScheme))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 4.5)
                                .background(tokens.primaryAccent.opacity(0.14))
                                .clipShape(RoundedRectangle(cornerRadius: controlRadius, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                                        .stroke(tokens.primaryAccent.opacity(0.4), lineWidth: 1)
                                )
                        }
                        .buttonStyle(.tactile)
                    } else {
                        Text("pluginConsole.empty".localized)
                            .font(tokens.bodyFont(size: 11.5, weight: .medium))
                            .foregroundColor(tokens.hudSecondaryInk)
                    }
                    Spacer()
                }
                .frame(maxWidth: .infinity, minHeight: 260)
            } else {
                ScrollView(.vertical, showsIndicators: true) {
                    LazyVStack(alignment: .leading, spacing: 4) {
                        ForEach(events) { event in
                            eventRow(event, tokens: tokens)
                        }
                    }
                    .padding(10)
                }
                .frame(maxWidth: .infinity, minHeight: 260, maxHeight: 380)
            }
        }
        .background(tokens.cardFill)
        .clipShape(RoundedRectangle(cornerRadius: cardRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: cardRadius, style: .continuous)
                .stroke(tokens.cardBorder, lineWidth: 1)
        )
    }

    private func eventRow(
        _ event: PluginDiagnosticEvent,
        tokens: PurahSurfaceTokens
    ) -> some View {
        let tint = levelTint(for: event.level, tokens: tokens)
        return HStack(alignment: .top, spacing: 6) {
            Text(Self.timeFormatter.string(from: event.timestamp))
                .font(tokens.monoFont(size: 9, weight: .medium))
                .foregroundColor(tokens.hudSecondaryInk)

            Text(event.level.rawValue)
                .font(tokens.monoFont(size: 8.5, weight: .bold))
                .foregroundColor(tint.adaptiveInk(for: colorScheme))
                .padding(.horizontal, 5)
                .padding(.vertical, 1.5)
                .background(Capsule().fill(tint.opacity(0.16)))

            Button {
                withAnimation(PurahMotionPolicy.hoverSoft) {
                    selectedPluginId = selectedPluginId == event.pluginId ? nil : event.pluginId
                }
            } label: {
                Text("[\(event.pluginId)]")
                    .font(tokens.monoFont(size: 9.5, weight: .semibold))
                    .foregroundColor(tokens.primaryAccent.adaptiveInk(for: colorScheme))
            }
            .buttonStyle(.plain)
            .help(SettingsUXCopy.format("pluginConsole.filterByPluginHelp", "Filter console to %@", event.pluginId))

            Text("(\(event.source))")
                .font(tokens.monoFont(size: 9.5, weight: .regular))
                .foregroundColor(tokens.hudSecondaryInk)

            Text(event.message)
                .font(tokens.monoFont(size: 10, weight: .regular))
                .foregroundColor(tokens.hudPrimaryInk)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)

            Spacer(minLength: 0)
        }
        .padding(.vertical, 3)
    }

    private func levelTint(
        for level: PluginDiagnosticLevel,
        tokens: PurahSurfaceTokens
    ) -> Color {
        switch level {
        case .debug: return tokens.hudSecondaryInk
        case .info: return tokens.primaryAccent
        case .warning: return tokens.warningAccent
        case .error: return tokens.dangerAccent
        }
    }

    private func pluginPickerEntries() -> [PurahDropdownEntry] {
        var entries: [PurahDropdownEntry] = [
            .item(PurahDropdownItem(
                id: "__all__",
                title: "pluginConsole.allPlugins".localized,
                systemImage: "square.grid.2x2",
                showsCheckmark: selectedPluginId == nil,
                action: { selectedPluginId = nil }
            ))
        ]
        if !availablePluginIds.isEmpty {
            entries.append(.separator("plugins-sep"))
            for id in availablePluginIds {
                let count = console.eventCount(for: id)
                entries.append(.item(PurahDropdownItem(
                    id: id,
                    title: "\(id) (\(count))",
                    systemImage: "puzzlepiece.extension",
                    showsCheckmark: selectedPluginId == id,
                    action: { selectedPluginId = id }
                )))
            }
        }
        return entries
    }

    private func copyLogs() {
        let text = console.formattedLogText(
            for: selectedPluginId,
            minimumLevel: levelFilter.minimumLevel,
            searchQuery: searchQuery
        )
        guard !text.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        copiedFeedback = true
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_400_000_000)
            copiedFeedback = false
        }
    }

    private func clearCurrentFilter() {
        if let selectedPluginId {
            console.clear(pluginId: selectedPluginId)
        } else {
            console.clearAll()
        }
    }
}

// MARK: - Plugin Console Filter Summary

struct PluginConsoleFilterSummary: Equatable, Sendable {
    let totalCount: Int
    let matchingCount: Int
    let errorCount: Int
    let warningCount: Int
    let hasActiveFilter: Bool
    let matchingEvents: [PluginDiagnosticEvent]

    var hiddenCount: Int {
        max(0, totalCount - matchingCount)
    }

    var isFilteredEmpty: Bool {
        matchingCount == 0 && totalCount > 0 && hasActiveFilter
    }

    var countBadgeText: String {
        hasActiveFilter ? "\(matchingCount) / \(totalCount)" : "\(totalCount)"
    }

    init(
        allEvents: [PluginDiagnosticEvent],
        matchingEvents: [PluginDiagnosticEvent],
        selectedPluginId: String?,
        hasLevelFilter: Bool,
        searchQuery: String
    ) {
        self.totalCount = allEvents.count
        self.matchingCount = matchingEvents.count
        self.matchingEvents = matchingEvents
        self.errorCount = allEvents.filter { $0.level == .error }.count
        self.warningCount = allEvents.filter { $0.level == .warning }.count
        let trimmedPlugin = selectedPluginId?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let trimmedQuery = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        self.hasActiveFilter = !trimmedPlugin.isEmpty || hasLevelFilter || !trimmedQuery.isEmpty
    }
}
