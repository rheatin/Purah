// Sources/PurahUI/DrawerPanels/AIMemoryBookOverlayView.swift
import SwiftUI
import AppKit
import PurahCore

public enum AIMemoryBookFilter: String, CaseIterable, Identifiable {
    case all
    case profileAndPrefs
    case projectsDecisions
    case crystals
    case chapters
    case archive

    public var id: String { rawValue }

    @MainActor
    public var title: String {
        switch self {
        case .all: return "ai.memory.book.filter.all".localized
        case .profileAndPrefs: return "ai.memory.book.filter.profilePrefs".localized
        case .projectsDecisions: return "ai.memory.book.filter.projectsDecisions".localized
        case .crystals: return "ai.memory.book.filter.crystals".localized
        case .chapters: return "ai.memory.book.filter.chapters".localized
        case .archive: return "ai.memory.book.filter.archive".localized
        }
    }
}

public struct AIMemoryBookOverlayView: View {
    @Bindable public var state: AIAssistantPluginState
    public let store: PurahWorkspaceStore

    @State private var searchQuery: String = ""
    @State private var selectedFilter: AIMemoryBookFilter = .all
    @State private var isAddingMemory: Bool = false
    @State private var newMemoryCategory: PersonalMemoryCategory = .preference
    @State private var newMemoryDurability: PersonalMemoryDurability = .permanent
    @State private var newMemoryContent: String = ""
    @State private var newMemoryPinned: Bool = false

    @State private var newSeedName: String = ""
    @State private var isBackpackExpanded: Bool = false

    @State private var editingMemoryId: String? = nil
    @State private var editingContent: String = ""
    @State private var isConfirmingEmptyArchive: Bool = false

    @State private var filterStripContentMinX: CGFloat = 0
    @State private var filterStripContentMaxX: CGFloat = 0
    @State private var filterStripViewportWidth: CGFloat = 0

    @FocusState private var isSearchFocused: Bool
    @FocusState private var isAddFieldFocused: Bool
    @FocusState private var isEditFieldFocused: Bool
    @FocusState private var isSeedFieldFocused: Bool

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(
        state: AIAssistantPluginState,
        store: PurahWorkspaceStore,
        initialFilter: AIMemoryBookFilter = .all
    ) {
        self.state = state
        self.store = store
        self._selectedFilter = State(initialValue: initialFilter)
    }

    private var tokens: PurahSurfaceTokens {
        PurahSurfaceTokens(colorScheme: colorScheme)
    }

    private var palette: ThemePalette {
        ThemeManager.shared.palette
    }

    private var isDark: Bool { tokens.isDark }
    private var ink: Color { tokens.hudPrimaryInk }

    /// High-contrast label ink for solid primary-accent CTA pills.
    /// Saturated accents (e.g. `#007AFF` / `#0A84FF` blue or `#FF5FA2` pink) read crispest with
    /// pure white labels, while bright neon/silver fills (`#00F5D4`, `#D6D8DB`) fall back to
    /// `contrastingSolidInk` (`#0D1117`) to preserve legibility across all theme packs.
    private var solidAccentCTAInk: Color {
        let appearance = NSAppearance(named: isDark ? .darkAqua : .aqua)
        var resolvedSRGB: NSColor?
        if let appearance {
            appearance.performAsCurrentDrawingAppearance {
                resolvedSRGB = NSColor(palette.primaryAccent).usingColorSpace(.sRGB)
            }
        } else {
            resolvedSRGB = NSColor(palette.primaryAccent).usingColorSpace(.sRGB)
        }
        guard let srgb = resolvedSRGB else {
            return .white
        }
        let components = HexColor.Components(
            red: Double(srgb.redComponent),
            green: Double(srgb.greenComponent),
            blue: Double(srgb.blueComponent),
            alpha: Double(srgb.alphaComponent)
        )
        let luminance = TagTintContrast.relativeLuminance(components)
        return luminance < 0.45 ? .white : palette.primaryAccent.contrastingSolidInk
    }

    private var filteredMemories: [PersonalMemoryItem] {
        guard selectedFilter != .chapters,
              selectedFilter != .crystals,
              selectedFilter != .archive else { return [] }
        let trimmedQuery = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        return state.personalMemories.filter { item in
            switch selectedFilter {
            case .all:
                break
            case .profileAndPrefs:
                guard item.category == .profile || item.category == .preference else { return false }
            case .projectsDecisions:
                guard item.category == .project
                    || item.category == .decision
                    || item.category == .workflow
                    || item.category == .relationship else { return false }
            case .crystals, .chapters, .archive:
                return false
            }

            guard !trimmedQuery.isEmpty else { return true }
            let hay = "\(item.content) \(item.category.rawValue) \(item.namespace) \(item.keywords.joined(separator: " "))".lowercased()
            return hay.contains(trimmedQuery)
        }
    }

    private var filteredDigests: [AISessionEpisodicDigest] {
        guard selectedFilter == .all || selectedFilter == .chapters else { return [] }
        let trimmedQuery = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return state.episodicDigests.filter { digest in
            guard !trimmedQuery.isEmpty else { return true }
            let hay = "\(digest.title) \(digest.summary) \(digest.keywords.joined(separator: " "))".lowercased()
            return hay.contains(trimmedQuery)
        }
    }

    private var emergingCandidateNuclei: [MemoryCrystal] {
        state.memoryCrystals.filter { $0.origin == .nucleus && $0.stage == .candidate && !$0.dormant }
    }

    private var filteredActiveSeeds: [MemoryCrystal] {
        let trimmedQuery = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let sorted = state.activeFocusSeeds.sorted { ($0.slot ?? 99) < ($1.slot ?? 99) }
        guard !trimmedQuery.isEmpty else { return sorted }
        return sorted.filter {
            "\($0.name) \($0.summary)".lowercased().contains(trimmedQuery)
        }
    }

    private var filteredCandidateNuclei: [MemoryCrystal] {
        let trimmedQuery = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let list = emergingCandidateNuclei
        guard !trimmedQuery.isEmpty else { return list }
        return list.filter {
            "\($0.name) \($0.summary)".lowercased().contains(trimmedQuery)
        }
    }

    private var filteredDormantBackpack: [MemoryCrystal] {
        let trimmedQuery = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let list = state.memoryCrystals.filter { $0.stage == .candidate && $0.dormant }
        guard !trimmedQuery.isEmpty else { return list }
        return list.filter {
            "\($0.name) \($0.summary)".lowercased().contains(trimmedQuery)
        }
    }

    private var filteredArchivedMemories: [ArchivedPersonalMemoryItem] {
        let trimmedQuery = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !trimmedQuery.isEmpty else { return state.archivedPersonalMemories }
        return state.archivedPersonalMemories.filter { item in
            let hay = "\(item.content) \(item.category.rawValue) \(item.archivedReason) \(item.keywords.joined(separator: " "))".lowercased()
            return hay.contains(trimmedQuery)
        }
    }

    public var body: some View {
        let shape = RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.cardRadius), style: .continuous)
        let controlRadius = CGFloat(tokens.geometry.controlRadius)

        VStack(alignment: .leading, spacing: 7) {
            topBar(controlRadius: controlRadius)

            if (state.isSleepPreviewRunning || state.pendingSleepPreviewReport != nil)
                && selectedFilter != .crystals
                && selectedFilter != .archive {
                sleepPreviewBanner(controlRadius: controlRadius)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }

            if isAddingMemory {
                inlineAddMemoryDrawer(controlRadius: controlRadius)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }

            searchAndFilterStrip(controlRadius: controlRadius)

            if selectedFilter == .crystals {
                crystalsTabContent(controlRadius: controlRadius)
            } else if selectedFilter == .archive {
                archiveTabContent(controlRadius: controlRadius)
            } else if filteredMemories.isEmpty && filteredDigests.isEmpty {
                emptyStateView
            } else {
                PurahScrollableBody(indicators: .automatic) {
                    LazyVStack(alignment: .leading, spacing: 6) {
                        if !filteredMemories.isEmpty {
                            if selectedFilter == .all && !filteredDigests.isEmpty {
                                sectionHeader("ai.memory.book.memoriesSection".localized, count: filteredMemories.count)
                            }
                            ForEach(filteredMemories) { item in
                                memoryCard(item, radius: controlRadius)
                            }
                        }

                        if !filteredDigests.isEmpty {
                            if selectedFilter == .all && !filteredMemories.isEmpty {
                                sectionHeader("ai.memory.book.chaptersSection".localized, count: filteredDigests.count)
                                    .padding(.top, 2)
                            }
                            ForEach(filteredDigests) { digest in
                                digestCard(digest, radius: controlRadius)
                            }
                        }
                    }
                    .padding(.horizontal, 2)
                    .padding(.bottom, 2)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .padding(8)
        .clipShape(shape)
        .background {
            PurahMenuSurfaceBackground(
                shape: shape,
                tokens: tokens,
                placement: .withinWindow
            )
            .shadow(color: tokens.ambientShadow, radius: 10, x: 0, y: 4)
        }
        .onExitCommand {
            if editingMemoryId != nil {
                editingMemoryId = nil
                editingContent = ""
            } else if isConfirmingEmptyArchive {
                withAnimation(PurahMotionPolicy.microLight) {
                    isConfirmingEmptyArchive = false
                }
            } else if isAddingMemory {
                withAnimation(PurahMotionPolicy.animation(PurahMotionPolicy.surfaceSoft, reduceMotion: reduceMotion)) {
                    isAddingMemory = false
                }
            } else if state.pendingSleepPreviewReport != nil
                && selectedFilter != .crystals
                && selectedFilter != .archive {
                withAnimation(PurahMotionPolicy.animation(PurahMotionPolicy.surfaceSoft, reduceMotion: reduceMotion)) {
                    state.dismissSleepPreview()
                }
            } else {
                closeOverlay()
            }
        }
        .onChange(of: state.archivedPersonalMemories.isEmpty) { _, isEmpty in
            if isEmpty {
                isConfirmingEmptyArchive = false
            }
        }
    }

    // MARK: - Top Bar
    private func topBar(controlRadius: CGFloat) -> some View {
        let isSleepActive = state.isSleepPreviewRunning || state.pendingSleepPreviewReport != nil
        return HStack(spacing: 4) {
            Image(systemName: "brain.head.profile")
                .font(.system(size: 11, weight: .semibold))
                .foregroundColor(palette.primaryAccent)
                .fixedSize()

            Text("ai.memory.book.title".localized)
                .font(tokens.displayFont(size: 11.5, weight: .bold))
                .tracking(tokens.titleTracking)
                .foregroundColor(ink)
                .lineLimit(1)
                .truncationMode(.tail)

            Text("\(state.personalMemories.count)")
                .font(tokens.monoFont(size: 9, weight: .semibold))
                .foregroundColor(palette.primaryAccent)
                .padding(.horizontal, 5)
                .padding(.vertical, 1.5)
                .background(
                    Capsule()
                        .fill(palette.primaryAccent.opacity(isDark ? 0.18 : 0.12))
                )
                .fixedSize()

            Spacer(minLength: 4)

            Button {
                if selectedFilter == .crystals || selectedFilter == .archive {
                    withAnimation(PurahMotionPolicy.tabSwitch) {
                        selectedFilter = .all
                    }
                }
                Task {
                    await state.previewMemorySleep()
                }
            } label: {
                Group {
                    if state.isSleepPreviewRunning {
                        ProgressView()
                            .controlSize(.mini)
                            .scaleEffect(0.62)
                    } else {
                        Image(systemName: "moon.stars")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundColor(isSleepActive ? palette.primaryAccent : tokens.hudSecondaryInk)
                    }
                }
                .frame(width: 24, height: 24)
                .background(
                    RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                        .fill(isSleepActive ? palette.primaryAccent.opacity(0.14) : tokens.controlFill)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                        .stroke(isSleepActive ? palette.primaryAccent.opacity(0.32) : tokens.cardBorder, lineWidth: tokens.geometry.borderWidth)
                )
            }
            .buttonStyle(.plain)
            .disabled(state.isSleepPreviewRunning)
            .fixedSize()
            .help("ai.memory.sleep.previewHelp".localized)
            .accessibilityLabel("ai.memory.sleep.previewHelp".localized)

            Button {
                withAnimation(PurahMotionPolicy.animation(PurahMotionPolicy.surfaceSoft, reduceMotion: reduceMotion)) {
                    isAddingMemory.toggle()
                    if isAddingMemory {
                        isAddFieldFocused = true
                    }
                }
            } label: {
                Image(systemName: isAddingMemory ? "xmark" : "plus")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundColor(isAddingMemory ? palette.primaryAccent : tokens.hudSecondaryInk)
                    .frame(width: 24, height: 24)
                    .background(
                        RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                            .fill(isAddingMemory ? palette.primaryAccent.opacity(0.14) : tokens.controlFill)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                            .stroke(isAddingMemory ? palette.primaryAccent.opacity(0.32) : tokens.cardBorder, lineWidth: tokens.geometry.borderWidth)
                    )
            }
            .buttonStyle(.plain)
            .fixedSize()
            .help("ai.memory.book.addHelp".localized)
            .accessibilityLabel("ai.memory.book.addHelp".localized)

            Button {
                exportMarkdownToPasteboard()
            } label: {
                Image(systemName: "square.and.arrow.up")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundColor(tokens.hudSecondaryInk)
                    .frame(width: 24, height: 24)
                    .background(
                        RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                            .fill(tokens.controlFill)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                            .stroke(tokens.cardBorder, lineWidth: tokens.geometry.borderWidth)
                    )
            }
            .buttonStyle(.plain)
            .fixedSize()
            .help("ai.memory.book.exportHelp".localized)
            .accessibilityLabel("ai.memory.book.exportHelp".localized)

            Button {
                closeOverlay()
            } label: {
                Text("ai.history.done".localized)
                    .font(tokens.bodyFont(size: 10, weight: .semibold))
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .foregroundColor(palette.primaryAccent)
                    .padding(.horizontal, 6.5)
                    .frame(height: 24)
                    .background(
                        RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                            .fill(palette.primaryAccent.opacity(0.14))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                            .stroke(palette.primaryAccent.opacity(0.32), lineWidth: tokens.geometry.borderWidth)
                    )
            }
            .buttonStyle(.plain)
            .fixedSize(horizontal: true, vertical: false)
            .help("ai.history.done".localized)
            .accessibilityLabel("ai.history.done".localized)
        }
    }

    // MARK: - Inline Sleep Preview Banner
    @ViewBuilder
    private func sleepPreviewBanner(controlRadius: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            if state.isSleepPreviewRunning && state.pendingSleepPreviewReport == nil {
                HStack(spacing: 6) {
                    ProgressView()
                        .controlSize(.mini)
                        .scaleEffect(0.68)
                    Text("ai.memory.sleep.running".localized)
                        .font(tokens.bodyFont(size: 9.5, weight: .medium))
                        .foregroundColor(tokens.hudSecondaryInk)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Spacer(minLength: 0)
                }
            } else if let report = state.pendingSleepPreviewReport {
                HStack(spacing: 5) {
                    Image(systemName: "moon.stars.fill")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundColor(palette.primaryAccent)
                        .fixedSize()

                    Text("ai.memory.sleep.bannerTitle".localized)
                        .font(tokens.displayFont(size: 10, weight: .bold))
                        .tracking(tokens.titleTracking)
                        .foregroundColor(ink)
                        .lineLimit(1)
                        .truncationMode(.tail)

                    Spacer(minLength: 4)

                    Button {
                        withAnimation(PurahMotionPolicy.animation(PurahMotionPolicy.surfaceSoft, reduceMotion: reduceMotion)) {
                            state.dismissSleepPreview()
                        }
                    } label: {
                        Text("ai.memory.book.cancel".localized)
                            .font(tokens.bodyFont(size: 9, weight: .medium))
                            .foregroundColor(tokens.hudSecondaryInk)
                            .padding(.horizontal, 6.5)
                            .padding(.vertical, 3)
                            .background(
                                RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                                    .fill(tokens.controlFill)
                            )
                    }
                    .buttonStyle(.plain)
                    .fixedSize(horizontal: true, vertical: false)

                    if report.totalActionsProposed > 0 {
                        Button {
                            Task {
                                _ = await state.applyMemorySleep()
                            }
                            SensoryFeedbackService.shared.performControlHapticIfEnabled(.levelChange)
                        } label: {
                            Text("ai.memory.sleep.apply".localized)
                                .font(tokens.bodyFont(size: 9, weight: .semibold))
                                .foregroundColor(solidAccentCTAInk)
                                .padding(.horizontal, 7.5)
                                .padding(.vertical, 3)
                                .background(
                                    RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                                        .fill(palette.primaryAccent)
                                )
                        }
                        .buttonStyle(.plain)
                        .disabled(state.isSleepPreviewRunning)
                        .fixedSize(horizontal: true, vertical: false)
                    }
                }

                Text(sleepSummaryLine(for: report))
                    .font(tokens.bodyFont(size: 9.5, weight: .medium))
                    .foregroundColor(report.totalActionsProposed == 0 ? tokens.successAccent : ink.opacity(0.86))
                    .fixedSize(horizontal: false, vertical: true)

                let bullets = sleepPreviewBullets(for: report)
                if !bullets.isEmpty {
                    VStack(alignment: .leading, spacing: 3) {
                        ForEach(Array(bullets.prefix(3).enumerated()), id: \.offset) { _, bullet in
                            HStack(spacing: 4) {
                                Text(bullet.reasonLabel)
                                    .font(tokens.monoFont(size: 7.5, weight: .semibold))
                                    .foregroundColor(bullet.tint)
                                    .padding(.horizontal, 4.5)
                                    .padding(.vertical, 1)
                                    .background(
                                        Capsule()
                                            .fill(bullet.tint.opacity(isDark ? 0.18 : 0.12))
                                    )
                                    .fixedSize()

                                Text(bullet.content)
                                    .font(tokens.bodyFont(size: 9, weight: .regular))
                                    .foregroundColor(tokens.hudSecondaryInk)
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(.trailing, 4)
                            }
                        }
                    }
                }
            }
        }
        .padding(7)
        .background(
            RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                .fill(palette.primaryAccent.opacity(isDark ? 0.10 : 0.07))
        )
        .overlay(
            RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                .stroke(palette.primaryAccent.opacity(0.30), lineWidth: tokens.geometry.borderWidth)
        )
    }

    private func sleepSummaryLine(for report: MemorySleepReport) -> String {
        guard report.totalActionsProposed > 0 else {
            return "ai.memory.sleep.noActions".localized
        }
        var parts: [String] = []
        if report.exactDuplicatesArchived > 0 {
            parts.append(String(format: "ai.memory.sleep.stat.exactDup".localized, report.exactDuplicatesArchived))
        }
        if report.expiredTemporaryArchived > 0 {
            parts.append(String(format: "ai.memory.sleep.stat.expired".localized, report.expiredTemporaryArchived))
        }
        if report.similarityMerged > 0 {
            parts.append(String(format: "ai.memory.sleep.stat.similarity".localized, report.similarityMerged))
        }
        if report.llmSynthesizedCount > 0 {
            parts.append(String(format: "ai.memory.sleep.stat.synthesis".localized, report.llmSynthesizedCount))
        }
        if parts.isEmpty {
            parts.append(String(format: "ai.memory.sleep.stat.exactDup".localized, report.archiveProposals.count))
        }
        return parts.joined(separator: " · ")
    }

    private func sleepPreviewBullets(for report: MemorySleepReport) -> [(reasonLabel: String, content: String, tint: Color)] {
        var bullets: [(reasonLabel: String, content: String, tint: Color)] = []
        for synth in report.synthesisProposals {
            bullets.append((
                reasonLabel: "ai.memory.archive.reason.llmMerge".localized,
                content: synth.content,
                tint: palette.primaryAccent
            ))
        }
        for arch in report.archiveProposals {
            bullets.append((
                reasonLabel: archiveReasonLabel(arch.reason),
                content: arch.content,
                tint: archiveReasonTint(arch.reason)
            ))
        }
        return Array(bullets.prefix(3))
    }

    // MARK: - Inline Add Memory Drawer
    private func inlineAddMemoryDrawer(controlRadius: CGFloat) -> some View {
        let canSave = !newMemoryContent.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return VStack(alignment: .leading, spacing: 6) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    ForEach(PersonalMemoryCategory.allCases) { category in
                        let isSelected = newMemoryCategory == category
                        let tint = categoryColor(category)
                        Button {
                            withAnimation(PurahMotionPolicy.microLight) {
                                newMemoryCategory = category
                            }
                        } label: {
                            HStack(spacing: 3) {
                                Image(systemName: category.systemIcon)
                                    .font(.system(size: 8.5, weight: .semibold))
                                Text(category.displayName)
                                    .font(tokens.bodyFont(size: 9.5, weight: isSelected ? .bold : .medium))
                                    .lineLimit(1)
                            }
                            .foregroundColor(isSelected ? tint : tokens.hudSecondaryInk)
                            .padding(.horizontal, 6.5)
                            .padding(.vertical, 3.5)
                            .background(
                                RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                                    .fill(isSelected ? tint.opacity(isDark ? 0.20 : 0.14) : tokens.controlFill)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                                    .stroke(isSelected ? tint.opacity(0.42) : tokens.cardBorder, lineWidth: tokens.geometry.borderWidth)
                            )
                        }
                        .buttonStyle(.plain)
                        .fixedSize(horizontal: true, vertical: false)
                    }
                }
            }

            HStack(spacing: 4) {
                ForEach(PersonalMemoryDurability.allCases, id: \.rawValue) { durability in
                    let isSelected = newMemoryDurability == durability
                    let tint = durability == .temporary ? tokens.warningAccent : palette.primaryAccent
                    let icon = durability == .temporary ? "hourglass" : "infinity"
                    let title = durability == .temporary
                        ? "ai.memory.durability.temporary30d".localized
                        : "ai.memory.durability.permanent".localized
                    Button {
                        withAnimation(PurahMotionPolicy.microLight) {
                            newMemoryDurability = durability
                        }
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: icon)
                                .font(.system(size: 8, weight: .semibold))
                            Text(title)
                                .font(tokens.bodyFont(size: 9, weight: isSelected ? .bold : .medium))
                                .lineLimit(1)
                        }
                        .foregroundColor(isSelected ? tint : tokens.hudSecondaryInk)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(
                            RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                                .fill(isSelected ? tint.opacity(isDark ? 0.18 : 0.13) : tokens.controlFill)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                                .stroke(isSelected ? tint.opacity(0.40) : tokens.cardBorder, lineWidth: tokens.geometry.borderWidth)
                        )
                    }
                    .buttonStyle(.plain)
                    .fixedSize(horizontal: true, vertical: false)
                }
                Spacer(minLength: 0)
            }

            TextField("ai.memory.book.addPlaceholder".localized, text: $newMemoryContent, axis: .vertical)
                .textFieldStyle(.plain)
                .font(tokens.bodyFont(size: 10.5, weight: .regular))
                .foregroundColor(ink)
                .lineLimit(1...4)
                .focused($isAddFieldFocused)
                .padding(.horizontal, 7)
                .padding(.vertical, 5)
                .purahRecessedWell(cornerRadius: controlRadius, isFocused: isAddFieldFocused)

            HStack(spacing: 6) {
                PurahThemedToggle(
                    isOn: $newMemoryPinned,
                    accentColor: palette.primaryAccent,
                    accessibilityLabel: "ai.memory.book.pinLabel".localized,
                    helpText: "ai.memory.book.pinLabel".localized
                )

                Text("ai.memory.book.pinLabel".localized)
                    .font(tokens.bodyFont(size: 9.5, weight: .medium))
                    .foregroundColor(tokens.hudSecondaryInk)
                    .lineLimit(1)
                    .truncationMode(.tail)

                Spacer(minLength: 4)

                Button {
                    withAnimation(PurahMotionPolicy.animation(PurahMotionPolicy.surfaceSoft, reduceMotion: reduceMotion)) {
                        newMemoryContent = ""
                        newMemoryPinned = false
                        newMemoryDurability = .permanent
                        isAddingMemory = false
                    }
                } label: {
                    Text("ai.memory.book.cancel".localized)
                        .font(tokens.bodyFont(size: 9.5, weight: .medium))
                        .foregroundColor(tokens.hudSecondaryInk)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 4)
                        .background(
                            RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                                .fill(tokens.controlFill)
                        )
                }
                .buttonStyle(.plain)
                .fixedSize()

                Button {
                    saveNewMemory()
                } label: {
                    Text("ai.memory.book.save".localized)
                        .font(tokens.bodyFont(size: 9.5, weight: .semibold))
                        .foregroundColor(canSave ? palette.primaryAccent : tokens.hudSecondaryInk.opacity(0.5))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(
                            RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                                .fill(canSave ? palette.primaryAccent.opacity(isDark ? 0.20 : 0.14) : tokens.controlFill)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                                .stroke(canSave ? palette.primaryAccent.opacity(0.35) : tokens.cardBorder, lineWidth: tokens.geometry.borderWidth)
                        )
                }
                .buttonStyle(.plain)
                .disabled(!canSave)
                .fixedSize()
            }
        }
        .padding(7)
        .background(
            RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                .fill(tokens.controlElevatedFill)
        )
        .overlay(
            RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                .stroke(tokens.cardBorder, lineWidth: tokens.geometry.borderWidth)
        )
    }

    // MARK: - Search & Filter Strip
    private func searchAndFilterStrip(controlRadius: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 4) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundColor(tokens.hudSecondaryInk)

                TextField("ai.memory.book.searchPlaceholder".localized, text: $searchQuery)
                    .textFieldStyle(.plain)
                    .font(tokens.bodyFont(size: 10.5, weight: .regular))
                    .foregroundColor(ink)
                    .focused($isSearchFocused)

                if !searchQuery.isEmpty {
                    Button {
                        searchQuery = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 9))
                            .foregroundColor(tokens.hudSecondaryInk)
                    }
                    .buttonStyle(.plain)
                    .help("help.clearSearch".localized)
                    .accessibilityLabel("help.clearSearch".localized)
                }
            }
            .padding(.horizontal, 7)
            .padding(.vertical, 4.5)
            .background(
                RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                    .fill(tokens.controlElevatedFill)
            )
            .overlay(
                RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                    .stroke(
                        isSearchFocused
                            ? palette.primaryAccent.opacity(isDark ? 0.55 : 0.45)
                            : palette.borderColor.opacity(0.22),
                        lineWidth: tokens.geometry.borderWidth
                    )
            )

            let hasMeasuredStrip = filterStripViewportWidth > 0
            let showLeadingFade = hasMeasuredStrip
                ? (filterStripContentMinX < -1.5)
                : (selectedFilter != .all)
            let showTrailingFade = hasMeasuredStrip
                ? (filterStripContentMaxX > filterStripViewportWidth + 1.5)
                : (selectedFilter != .archive)

            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 4) {
                        ForEach(AIMemoryBookFilter.allCases) { filter in
                            let isSelected = selectedFilter == filter
                            let badgeCount: Int = {
                                switch filter {
                                case .crystals: return emergingCandidateNuclei.count
                                case .archive: return state.archivedPersonalMemories.count
                                default: return 0
                                }
                            }()
                            Button {
                                withAnimation(PurahMotionPolicy.tabSwitch) {
                                    selectedFilter = filter
                                }
                            } label: {
                                HStack(spacing: 3) {
                                    Text(filter.title)
                                        .font(tokens.bodyFont(size: 9.5, weight: isSelected ? .semibold : .medium))
                                        .lineLimit(1)

                                    if badgeCount > 0 {
                                        Text("\(badgeCount)")
                                            .font(tokens.monoFont(size: 8, weight: .bold))
                                            .foregroundColor(isSelected ? palette.primaryAccent : tokens.hudSecondaryInk)
                                            .padding(.horizontal, 4)
                                            .padding(.vertical, 0.5)
                                            .background(
                                                Capsule()
                                                    .fill(isSelected ? palette.primaryAccent.opacity(isDark ? 0.24 : 0.16) : tokens.controlElevatedFill)
                                            )
                                    }
                                }
                                .foregroundColor(isSelected ? palette.primaryAccent : tokens.hudSecondaryInk)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 3.5)
                                .background(
                                    RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                                        .fill(isSelected ? palette.primaryAccent.opacity(isDark ? 0.18 : 0.12) : tokens.controlFill)
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                                        .stroke(isSelected ? palette.primaryAccent.opacity(0.35) : tokens.cardBorder, lineWidth: tokens.geometry.borderWidth)
                                )
                            }
                            .buttonStyle(.plain)
                            .fixedSize(horizontal: true, vertical: false)
                            .id(filter)
                        }
                    }
                    .background(
                        GeometryReader { contentGeo in
                            let frame = contentGeo.frame(in: .named("memoryBookFilterStrip"))
                            Color.clear.preference(
                                key: FilterStripContentBoundsKey.self,
                                value: FilterStripContentBounds(minX: frame.minX, maxX: frame.maxX)
                            )
                        }
                    )
                }
                .coordinateSpace(name: "memoryBookFilterStrip")
                .background(
                    GeometryReader { viewportGeo in
                        Color.clear.preference(
                            key: FilterStripViewportWidthKey.self,
                            value: viewportGeo.size.width
                        )
                    }
                )
                .onPreferenceChange(FilterStripContentBoundsKey.self) { bounds in
                    if abs(filterStripContentMinX - bounds.minX) > 0.5 {
                        filterStripContentMinX = bounds.minX
                    }
                    if abs(filterStripContentMaxX - bounds.maxX) > 0.5 {
                        filterStripContentMaxX = bounds.maxX
                    }
                }
                .onPreferenceChange(FilterStripViewportWidthKey.self) { width in
                    if abs(filterStripViewportWidth - width) > 0.5 {
                        filterStripViewportWidth = width
                    }
                }
                .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
                .focusable(false)
                .mask(
                    HStack(spacing: 0) {
                        if showLeadingFade {
                            LinearGradient(
                                colors: [.clear, .black],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                            .frame(width: 14)
                        }
                        Color.black
                        if showTrailingFade {
                            LinearGradient(
                                colors: [.black, .clear],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                            .frame(width: 14)
                        }
                    }
                )
                .onAppear {
                    if selectedFilter != .all {
                        proxy.scrollTo(selectedFilter, anchor: .trailing)
                    }
                }
                .onChange(of: selectedFilter) { _, next in
                    isConfirmingEmptyArchive = false
                    withAnimation(PurahMotionPolicy.tabSwitch) {
                        proxy.scrollTo(next, anchor: .center)
                    }
                }
            }
        }
    }

    // MARK: - Section Header
    private func sectionHeader(_ title: String, count: Int) -> some View {
        HStack(spacing: 4) {
            Text(title)
                .font(tokens.displayFont(size: 9.5, weight: .bold))
                .tracking(tokens.titleTracking)
                .foregroundColor(tokens.hudSecondaryInk)
            Text("(\(count))")
                .font(tokens.monoFont(size: 8.5, weight: .medium))
                .foregroundColor(tokens.hudSecondaryInk.opacity(0.75))
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 2)
    }

    // MARK: - Memory Card
    private func memoryCard(_ item: PersonalMemoryItem, radius: CGFloat) -> some View {
        let tint = categoryColor(item.category)
        let isEditing = editingMemoryId == item.id

        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {
                HStack(spacing: 3) {
                    Image(systemName: item.category.systemIcon)
                        .font(.system(size: 8, weight: .semibold))
                    Text(item.category.displayName)
                        .font(tokens.displayFont(size: 8.5, weight: .bold))
                        .tracking(tokens.titleTracking)
                        .lineLimit(1)
                }
                .foregroundColor(tint)
                .padding(.horizontal, 5.5)
                .padding(.vertical, 2)
                .background(
                    Capsule()
                        .fill(tint.opacity(isDark ? 0.18 : 0.12))
                )
                .fixedSize()

                if item.durability == .temporary {
                    HStack(spacing: 2.5) {
                        Image(systemName: "hourglass")
                            .font(.system(size: 7.5, weight: .semibold))
                        Text(temporaryDurabilityLabel(for: item))
                            .font(tokens.monoFont(size: 7.5, weight: .semibold))
                            .lineLimit(1)
                    }
                    .foregroundColor(tokens.warningAccent)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(
                        Capsule()
                            .fill(tokens.warningAccent.opacity(isDark ? 0.18 : 0.13))
                    )
                    .fixedSize()
                }

                if item.namespace != PersonalMemoryNamespace.global {
                    Text(item.namespace)
                        .font(tokens.monoFont(size: 8, weight: .medium))
                        .foregroundColor(tokens.hudSecondaryInk)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1.5)
                        .background(
                            RoundedRectangle(cornerRadius: radius, style: .continuous)
                                .fill(tokens.controlElevatedFill)
                        )
                }

                Spacer(minLength: 4)

                if !isEditing {
                    HStack(spacing: 3) {
                        Button {
                            state.togglePinPersonalMemory(id: item.id)
                            SensoryFeedbackService.shared.performControlHapticIfEnabled(.alignment)
                        } label: {
                            Image(systemName: item.isPinned ? "pin.fill" : "pin")
                                .font(.system(size: 8, weight: .semibold))
                                .foregroundColor(item.isPinned ? palette.primaryAccent.adaptiveInk(for: colorScheme) : tokens.hudSecondaryInk)
                                .frame(width: 20, height: 20)
                                .background(
                                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                                        .fill(item.isPinned ? palette.primaryAccent.opacity(isDark ? 0.18 : 0.13) : tokens.controlElevatedFill)
                                )
                        }
                        .buttonStyle(.plain)
                        .fixedSize()
                        .help("ai.memory.book.pinHelp".localized)
                        .accessibilityLabel("ai.memory.book.pinHelp".localized)

                        Button {
                            editingMemoryId = item.id
                            editingContent = item.content
                            isEditFieldFocused = true
                        } label: {
                            Image(systemName: "pencil")
                                .font(.system(size: 8, weight: .semibold))
                                .foregroundColor(tokens.hudSecondaryInk)
                                .frame(width: 20, height: 20)
                                .background(
                                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                                        .fill(tokens.controlElevatedFill)
                                )
                        }
                        .buttonStyle(.plain)
                        .fixedSize()
                        .help("ai.memory.book.editHelp".localized)
                        .accessibilityLabel("ai.memory.book.editHelp".localized)

                        Button {
                            withAnimation(PurahMotionPolicy.microLight) {
                                state.deletePersonalMemory(id: item.id)
                            }
                            SensoryFeedbackService.shared.performControlHapticIfEnabled(.alignment)
                        } label: {
                            Image(systemName: "trash")
                                .font(.system(size: 8, weight: .semibold))
                                .foregroundColor(tokens.hudSecondaryInk)
                                .frame(width: 20, height: 20)
                                .background(
                                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                                        .fill(tokens.controlElevatedFill)
                                )
                        }
                        .buttonStyle(.plain)
                        .fixedSize()
                        .help("ai.memory.book.deleteHelp".localized)
                        .accessibilityLabel("ai.memory.book.deleteHelp".localized)
                    }
                }
            }

            if isEditing {
                VStack(alignment: .leading, spacing: 5) {
                    TextField("", text: $editingContent, axis: .vertical)
                        .textFieldStyle(.plain)
                        .font(tokens.bodyFont(size: 10.5, weight: .regular))
                        .foregroundColor(ink)
                        .lineLimit(1...6)
                        .focused($isEditFieldFocused)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 5)
                        .purahRecessedWell(cornerRadius: radius, isFocused: isEditFieldFocused)

                    HStack(spacing: 5) {
                        Spacer(minLength: 0)

                        Button {
                            editingMemoryId = nil
                            editingContent = ""
                        } label: {
                            Text("ai.memory.book.cancel".localized)
                                .font(tokens.bodyFont(size: 9.5, weight: .medium))
                                .foregroundColor(tokens.hudSecondaryInk)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 3.5)
                                .background(
                                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                                        .fill(tokens.controlElevatedFill)
                                )
                        }
                        .buttonStyle(.plain)
                        .fixedSize()

                        let canCommit = !editingContent.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        Button {
                            let trimmed = editingContent.trimmingCharacters(in: .whitespacesAndNewlines)
                            if !trimmed.isEmpty {
                                state.updatePersonalMemory(id: item.id, content: trimmed)
                            }
                            editingMemoryId = nil
                            editingContent = ""
                        } label: {
                            Text("ai.memory.book.save".localized)
                                .font(tokens.bodyFont(size: 9.5, weight: .semibold))
                                .foregroundColor(canCommit ? palette.primaryAccent : tokens.hudSecondaryInk.opacity(0.5))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3.5)
                                .background(
                                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                                        .fill(canCommit ? palette.primaryAccent.opacity(isDark ? 0.20 : 0.14) : tokens.controlElevatedFill)
                                )
                        }
                        .buttonStyle(.plain)
                        .disabled(!canCommit)
                        .fixedSize()
                    }
                }
            } else {
                Text(item.content)
                    .font(tokens.bodyFont(size: 10.5, weight: .regular))
                    .foregroundColor(ink.opacity(0.92))
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)

                HStack(spacing: 6) {
                    Text(relativeTimeString(from: item.updatedAt))
                        .font(tokens.monoFont(size: 8, weight: .medium))
                        .foregroundColor(tokens.hudSecondaryInk.opacity(0.85))
                        .lineLimit(1)
                        .fixedSize()

                    if item.recallCount > 0 {
                        Text("·")
                            .font(tokens.monoFont(size: 8, weight: .medium))
                            .foregroundColor(tokens.hudSecondaryInk.opacity(0.5))

                        HStack(spacing: 2) {
                            Image(systemName: "arrow.uturn.right")
                                .font(.system(size: 7, weight: .semibold))
                            Text(String(format: "ai.memory.recallCount".localized, item.recallCount))
                                .font(tokens.monoFont(size: 8, weight: .medium))
                                .lineLimit(1)
                        }
                        .foregroundColor(tokens.hudSecondaryInk.opacity(0.85))
                        .fixedSize()
                    }

                    Spacer(minLength: 0)
                }
            }
        }
        .padding(7)
        .background(
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .fill(tokens.controlFill)
        )
        .overlay(
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .stroke(item.isPinned ? palette.primaryAccent.opacity(0.32) : tokens.cardBorder, lineWidth: tokens.geometry.borderWidth)
        )
    }

    // MARK: - Episodic Digest Card
    private func digestCard(_ digest: AISessionEpisodicDigest, radius: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .top, spacing: 5) {
                Image(systemName: "clock.arrow.circlepath")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundColor(palette.secondaryAccent)
                    .padding(.top, 1.5)
                    .fixedSize()

                Text(digest.title)
                    .font(tokens.displayFont(size: 10.5, weight: .bold))
                    .tracking(tokens.titleTracking)
                    .foregroundColor(ink.opacity(0.94))
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)

                Button {
                    withAnimation(PurahMotionPolicy.microLight) {
                        state.deleteEpisodicDigest(id: digest.id)
                    }
                    SensoryFeedbackService.shared.performControlHapticIfEnabled(.alignment)
                } label: {
                    Image(systemName: "trash")
                        .font(.system(size: 8.5, weight: .semibold))
                        .foregroundColor(tokens.hudSecondaryInk)
                        .frame(width: 22, height: 22)
                        .background(
                            RoundedRectangle(cornerRadius: radius, style: .continuous)
                                .fill(tokens.controlElevatedFill)
                        )
                }
                .buttonStyle(.plain)
                .fixedSize()
                .help("ai.memory.book.deleteChapterHelp".localized)
                .accessibilityLabel("ai.memory.book.deleteChapterHelp".localized)
            }

            Text(digest.summary)
                .font(tokens.bodyFont(size: 10, weight: .regular))
                .foregroundColor(ink.opacity(0.82))
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)

            Text(String(format: "ai.memory.book.chapterMeta".localized, digest.turnCount, relativeTimeString(from: digest.updatedAt)))
                .font(tokens.monoFont(size: 8, weight: .medium))
                .foregroundColor(tokens.hudSecondaryInk)
                .lineLimit(1)
        }
        .padding(7)
        .background(
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .fill(tokens.controlFill)
        )
        .overlay(
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .stroke(tokens.cardBorder, lineWidth: tokens.geometry.borderWidth)
        )
    }

    // MARK: - Crystals Tab (Focus Seeds · Candidate Nuclei · Dormant Backpack)
    private func crystalsTabContent(controlRadius: CGFloat) -> some View {
        let maxSlots = state.crystalService.thresholds.maxSeedSlots
        let activeCount = state.activeFocusSeeds.count
        let slotsFull = activeCount >= maxSlots
        let activeSeeds = filteredActiveSeeds
        let candidates = filteredCandidateNuclei
        let dormant = filteredDormantBackpack

        return PurahScrollableBody(indicators: .automatic) {
            LazyVStack(alignment: .leading, spacing: 8) {
                // Section 1: Active Focus Seeds (3-Slot Cap)
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 4) {
                        Image(systemName: "scope")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundColor(palette.primaryAccent)
                        Text(String(format: "ai.memory.crystals.activeSeedsHeader".localized, activeCount, maxSlots))
                            .font(tokens.displayFont(size: 9.5, weight: .bold))
                            .tracking(tokens.titleTracking)
                            .foregroundColor(tokens.hudSecondaryInk)
                            .lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 2)

                    if slotsFull {
                        HStack(spacing: 5) {
                            Image(systemName: "tray.full")
                                .font(.system(size: 9, weight: .semibold))
                                .foregroundColor(tokens.warningAccent)
                                .fixedSize()
                            Text("ai.memory.crystals.slotsFullHint".localized)
                                .font(tokens.bodyFont(size: 9, weight: .medium))
                                .foregroundColor(tokens.hudSecondaryInk)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(.horizontal, 7)
                        .padding(.vertical, 5)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(
                            RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                                .fill(tokens.warningAccent.opacity(isDark ? 0.12 : 0.08))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                                .stroke(tokens.warningAccent.opacity(0.28), lineWidth: tokens.geometry.borderWidth)
                        )
                    } else {
                        let canPlant = !newSeedName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        HStack(spacing: 4) {
                            TextField("ai.memory.crystals.seedPlaceholder".localized, text: $newSeedName)
                                .textFieldStyle(.plain)
                                .font(tokens.bodyFont(size: 10, weight: .regular))
                                .foregroundColor(ink)
                                .focused($isSeedFieldFocused)
                                .onSubmit {
                                    plantNewFocusSeed()
                                }
                                .padding(.horizontal, 7)
                                .padding(.vertical, 4.5)
                                .purahRecessedWell(cornerRadius: controlRadius, isFocused: isSeedFieldFocused)

                            Button {
                                plantNewFocusSeed()
                            } label: {
                                HStack(spacing: 3) {
                                    Image(systemName: "plus")
                                        .font(.system(size: 8.5, weight: .bold))
                                    Text("ai.memory.crystals.plantAction".localized)
                                        .font(tokens.bodyFont(size: 9.5, weight: .semibold))
                                        .lineLimit(1)
                                }
                                .foregroundColor(canPlant ? solidAccentCTAInk : tokens.hudSecondaryInk.opacity(0.5))
                                .padding(.horizontal, 8)
                                .frame(height: 24)
                                .background(
                                    RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                                        .fill(canPlant ? palette.primaryAccent : tokens.controlFill)
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                                        .stroke(canPlant ? palette.primaryAccent.opacity(0.4) : tokens.cardBorder, lineWidth: tokens.geometry.borderWidth)
                                )
                            }
                            .buttonStyle(.plain)
                            .disabled(!canPlant)
                            .fixedSize(horizontal: true, vertical: false)
                            .help("ai.memory.crystals.plantHelp".localized)
                            .accessibilityLabel("ai.memory.crystals.plantHelp".localized)
                        }
                    }

                    ForEach(activeSeeds) { seed in
                        focusSeedCard(seed, radius: controlRadius)
                    }
                }

                // Section 2: Emerging Candidate Nuclei
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 4) {
                        Image(systemName: "sparkles")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundColor(palette.secondaryAccent)
                        Text("ai.memory.crystals.candidatesHeader".localized)
                            .font(tokens.displayFont(size: 9.5, weight: .bold))
                            .tracking(tokens.titleTracking)
                            .foregroundColor(tokens.hudSecondaryInk)
                            .lineLimit(1)
                        if !candidates.isEmpty {
                            Text("(\(candidates.count))")
                                .font(tokens.monoFont(size: 8.5, weight: .medium))
                                .foregroundColor(tokens.hudSecondaryInk.opacity(0.75))
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 2)

                    if candidates.isEmpty {
                        if state.crystalContourCount == 0 {
                            Text("ai.memory.crystals.candidatesEmptyHint".localized)
                                .font(tokens.bodyFont(size: 9, weight: .regular))
                                .foregroundColor(tokens.hudSecondaryInk.opacity(0.85))
                                .fixedSize(horizontal: false, vertical: true)
                                .padding(.horizontal, 4)
                                .padding(.vertical, 2)
                        }
                    } else {
                        ForEach(candidates) { crystal in
                            candidateNucleusCard(crystal, radius: controlRadius)
                        }
                    }

                    if state.crystalContourCount > 0 {
                        HStack(spacing: 5) {
                            Image(systemName: "waveform.path.ecg")
                                .font(.system(size: 8.5, weight: .semibold))
                                .foregroundColor(palette.secondaryAccent)
                                .fixedSize()
                            Text(String(format: "ai.memory.crystals.contourFooter".localized, state.crystalContourCount))
                                .font(tokens.bodyFont(size: 9, weight: .medium))
                                .foregroundColor(tokens.hudSecondaryInk)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 7)
                        .padding(.vertical, 4.5)
                        .background(
                            RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                                .fill(tokens.controlElevatedFill)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                                .stroke(tokens.cardBorder, lineWidth: tokens.geometry.borderWidth)
                        )
                    }
                }

                // Section 3: Dormant Backpack (Collapsible)
                if !dormant.isEmpty {
                    VStack(alignment: .leading, spacing: 5) {
                        Button {
                            withAnimation(PurahMotionPolicy.animation(PurahMotionPolicy.microLight, reduceMotion: reduceMotion)) {
                                isBackpackExpanded.toggle()
                            }
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "archivebox")
                                    .font(.system(size: 9, weight: .semibold))
                                    .foregroundColor(tokens.hudSecondaryInk)
                                Text("ai.memory.crystals.backpackHeader".localized)
                                    .font(tokens.displayFont(size: 9.5, weight: .bold))
                                    .tracking(tokens.titleTracking)
                                    .foregroundColor(tokens.hudSecondaryInk)
                                Text("(\(dormant.count))")
                                    .font(tokens.monoFont(size: 8.5, weight: .medium))
                                    .foregroundColor(tokens.hudSecondaryInk.opacity(0.75))
                                Spacer(minLength: 0)
                                Image(systemName: isBackpackExpanded ? "chevron.up" : "chevron.down")
                                    .font(.system(size: 8, weight: .bold))
                                    .foregroundColor(tokens.hudSecondaryInk)
                            }
                            .padding(.horizontal, 4)
                            .padding(.vertical, 3)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)

                        if isBackpackExpanded {
                            ForEach(dormant) { item in
                                dormantBackpackRow(item, radius: controlRadius)
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, 2)
            .padding(.bottom, 2)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func focusSeedCard(_ seed: MemoryCrystal, radius: CGFloat) -> some View {
        let relations = state.relatedCrystals(for: seed.id)
        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 5) {
                if let slot = seed.slot {
                    Text("#\(slot)")
                        .font(tokens.monoFont(size: 8.5, weight: .bold))
                        .foregroundColor(palette.primaryAccent)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1.5)
                        .background(
                            Capsule()
                                .fill(palette.primaryAccent.opacity(isDark ? 0.20 : 0.14))
                        )
                        .fixedSize()
                }

                Text(seed.name)
                    .font(tokens.displayFont(size: 10.5, weight: .bold))
                    .foregroundColor(ink)
                    .lineLimit(1)
                    .truncationMode(.tail)

                Spacer(minLength: 4)

                Text(String(format: "ai.memory.crystals.mentionCount".localized, seed.mentionCount))
                    .font(tokens.monoFont(size: 8, weight: .medium))
                    .foregroundColor(tokens.hudSecondaryInk)
                    .lineLimit(1)
                    .fixedSize()
            }

            if !seed.summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Text(seed.summary)
                    .font(tokens.bodyFont(size: 9.5, weight: .regular))
                    .foregroundColor(ink.opacity(0.84))
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if !relations.isEmpty {
                relatedCrystalsStrip(relations, radius: radius)
            }

            HStack(spacing: 4) {
                Button {
                    withAnimation(PurahMotionPolicy.microLight) {
                        _ = state.promoteCrystalToFormal(id: seed.id)
                    }
                    SensoryFeedbackService.shared.performControlHapticIfEnabled(.levelChange)
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "checkmark.seal.fill")
                            .font(.system(size: 8, weight: .semibold))
                        Text("ai.memory.crystals.promote".localized)
                            .font(tokens.bodyFont(size: 9, weight: .semibold))
                            .lineLimit(1)
                    }
                    .foregroundColor(palette.primaryAccent)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(
                        RoundedRectangle(cornerRadius: radius, style: .continuous)
                            .fill(palette.primaryAccent.opacity(isDark ? 0.18 : 0.12))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: radius, style: .continuous)
                            .stroke(palette.primaryAccent.opacity(0.32), lineWidth: tokens.geometry.borderWidth)
                    )
                }
                .buttonStyle(.plain)
                .fixedSize(horizontal: true, vertical: false)
                .help("ai.memory.crystals.promoteHelp".localized)
                .accessibilityLabel("ai.memory.crystals.promoteHelp".localized)

                Button {
                    withAnimation(PurahMotionPolicy.microLight) {
                        state.toggleFocusSeedSlot(id: seed.id)
                    }
                    SensoryFeedbackService.shared.performControlHapticIfEnabled(.alignment)
                } label: {
                    Text("ai.memory.crystals.toBackpack".localized)
                        .font(tokens.bodyFont(size: 9, weight: .medium))
                        .foregroundColor(tokens.hudSecondaryInk)
                        .lineLimit(1)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(
                            RoundedRectangle(cornerRadius: radius, style: .continuous)
                                .fill(tokens.controlElevatedFill)
                        )
                }
                .buttonStyle(.plain)
                .fixedSize(horizontal: true, vertical: false)
                .help("ai.memory.crystals.toBackpackHelp".localized)
                .accessibilityLabel("ai.memory.crystals.toBackpackHelp".localized)

                Spacer(minLength: 4)

                Button {
                    withAnimation(PurahMotionPolicy.microLight) {
                        state.deleteCrystal(id: seed.id)
                    }
                } label: {
                    Image(systemName: "trash")
                        .font(.system(size: 8, weight: .semibold))
                        .foregroundColor(tokens.hudSecondaryInk)
                        .frame(width: 20, height: 20)
                        .background(
                            RoundedRectangle(cornerRadius: radius, style: .continuous)
                                .fill(tokens.controlElevatedFill)
                        )
                }
                .buttonStyle(.plain)
                .fixedSize()
                .help("ai.memory.crystals.deleteHelp".localized)
                .accessibilityLabel("ai.memory.crystals.deleteHelp".localized)
            }
        }
        .padding(7)
        .background(
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .fill(tokens.controlFill)
        )
        .overlay(
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .stroke(palette.primaryAccent.opacity(0.28), lineWidth: tokens.geometry.borderWidth)
        )
    }

    private func candidateNucleusCard(_ crystal: MemoryCrystal, radius: CGFloat) -> some View {
        let relations = state.relatedCrystals(for: crystal.id)
        let spreadDays = max(1, crystal.days.count)
        let dispersion = String(
            format: "ai.memory.crystals.dispersionMeta".localized,
            crystal.mentionCount,
            crystal.turnIds.count,
            spreadDays
        )
        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 5) {
                Image(systemName: "sparkle")
                    .font(.system(size: 8.5, weight: .bold))
                    .foregroundColor(palette.secondaryAccent)
                    .fixedSize()

                Text(crystal.name)
                    .font(tokens.displayFont(size: 10.5, weight: .bold))
                    .foregroundColor(ink)
                    .lineLimit(1)
                    .truncationMode(.tail)

                Spacer(minLength: 4)

                Text(dispersion)
                    .font(tokens.monoFont(size: 8, weight: .semibold))
                    .foregroundColor(palette.secondaryAccent)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1.5)
                    .background(
                        Capsule()
                            .fill(palette.secondaryAccent.opacity(isDark ? 0.18 : 0.12))
                    )
                    .lineLimit(1)
                    .fixedSize()
            }

            if !crystal.summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Text(crystal.summary)
                    .font(tokens.bodyFont(size: 9.5, weight: .regular))
                    .foregroundColor(ink.opacity(0.84))
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if !relations.isEmpty {
                relatedCrystalsStrip(relations, radius: radius)
            }

            HStack(spacing: 5) {
                Button {
                    withAnimation(PurahMotionPolicy.microLight) {
                        _ = state.promoteCrystalToFormal(id: crystal.id)
                    }
                    SensoryFeedbackService.shared.performControlHapticIfEnabled(.levelChange)
                } label: {
                    Text("ai.memory.crystals.promoteConfirm".localized)
                        .font(tokens.bodyFont(size: 9, weight: .semibold))
                        .foregroundColor(solidAccentCTAInk)
                        .lineLimit(1)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3.5)
                        .background(
                            RoundedRectangle(cornerRadius: radius, style: .continuous)
                                .fill(palette.primaryAccent)
                        )
                }
                .buttonStyle(.plain)
                .fixedSize(horizontal: true, vertical: false)
                .help("ai.memory.crystals.promoteHelp".localized)
                .accessibilityLabel("ai.memory.crystals.promoteHelp".localized)

                Button {
                    withAnimation(PurahMotionPolicy.microLight) {
                        state.dismissCrystalCandidate(id: crystal.id)
                    }
                    SensoryFeedbackService.shared.performControlHapticIfEnabled(.alignment)
                } label: {
                    Text("ai.memory.crystals.dismiss".localized)
                        .font(tokens.bodyFont(size: 9, weight: .medium))
                        .foregroundColor(tokens.hudSecondaryInk)
                        .lineLimit(1)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3.5)
                        .background(
                            RoundedRectangle(cornerRadius: radius, style: .continuous)
                                .fill(tokens.controlElevatedFill)
                        )
                }
                .buttonStyle(.plain)
                .fixedSize(horizontal: true, vertical: false)
                .help("ai.memory.crystals.dismissHelp".localized)
                .accessibilityLabel("ai.memory.crystals.dismissHelp".localized)

                Spacer(minLength: 0)
            }
        }
        .padding(7)
        .background(
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .fill(tokens.controlFill)
        )
        .overlay(
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .stroke(palette.secondaryAccent.opacity(0.32), lineWidth: tokens.geometry.borderWidth)
        )
    }

    private func relatedCrystalsStrip(_ relations: [CrystalRelation], radius: CGFloat) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 4) {
                ForEach(relations) { rel in
                    HStack(spacing: 2.5) {
                        Image(systemName: "link")
                            .font(.system(size: 7, weight: .semibold))
                            .foregroundColor(palette.secondaryAccent)
                        Text(rel.name)
                            .font(tokens.bodyFont(size: 8.5, weight: .medium))
                            .foregroundColor(ink.opacity(0.84))
                            .lineLimit(1)
                        Text("×\(rel.sharedTurns)")
                            .font(tokens.monoFont(size: 7.5, weight: .semibold))
                            .foregroundColor(tokens.hudSecondaryInk)
                    }
                    .padding(.horizontal, 5.5)
                    .padding(.vertical, 2)
                    .background(
                        RoundedRectangle(cornerRadius: radius, style: .continuous)
                            .fill(tokens.controlElevatedFill)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: radius, style: .continuous)
                            .stroke(tokens.cardBorder, lineWidth: tokens.geometry.borderWidth)
                    )
                }
            }
        }
        .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
        .focusable(false)
    }

    private func dormantBackpackRow(_ item: MemoryCrystal, radius: CGFloat) -> some View {
        HStack(spacing: 5) {
            Text(item.name)
                .font(tokens.bodyFont(size: 9.5, weight: .medium))
                .foregroundColor(ink.opacity(0.86))
                .lineLimit(1)
                .truncationMode(.tail)

            Text(String(format: "ai.memory.crystals.mentionCount".localized, item.mentionCount))
                .font(tokens.monoFont(size: 8, weight: .medium))
                .foregroundColor(tokens.hudSecondaryInk)
                .lineLimit(1)
                .fixedSize()

            Spacer(minLength: 4)

            Button {
                withAnimation(PurahMotionPolicy.microLight) {
                    state.toggleFocusSeedSlot(id: item.id)
                }
                SensoryFeedbackService.shared.performControlHapticIfEnabled(.alignment)
            } label: {
                Text("ai.memory.crystals.reactivate".localized)
                    .font(tokens.bodyFont(size: 8.5, weight: .semibold))
                    .foregroundColor(palette.primaryAccent)
                    .lineLimit(1)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2.5)
                    .background(
                        RoundedRectangle(cornerRadius: radius, style: .continuous)
                            .fill(palette.primaryAccent.opacity(isDark ? 0.16 : 0.11))
                    )
            }
            .buttonStyle(.plain)
            .fixedSize(horizontal: true, vertical: false)
            .help("ai.memory.crystals.reactivateHelp".localized)
            .accessibilityLabel("ai.memory.crystals.reactivateHelp".localized)

            Button {
                withAnimation(PurahMotionPolicy.microLight) {
                    state.deleteCrystal(id: item.id)
                }
            } label: {
                Text("ai.memory.crystals.delete".localized)
                    .font(tokens.bodyFont(size: 8.5, weight: .medium))
                    .foregroundColor(tokens.dangerAccent)
                    .lineLimit(1)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2.5)
                    .background(
                        RoundedRectangle(cornerRadius: radius, style: .continuous)
                            .fill(tokens.dangerAccent.opacity(isDark ? 0.14 : 0.10))
                    )
            }
            .buttonStyle(.plain)
            .fixedSize(horizontal: true, vertical: false)
            .help("ai.memory.crystals.deleteHelp".localized)
            .accessibilityLabel("ai.memory.crystals.deleteHelp".localized)
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 5)
        .background(
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .fill(tokens.controlFill)
        )
        .overlay(
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .stroke(tokens.cardBorder, lineWidth: tokens.geometry.borderWidth)
        )
    }

    // MARK: - Archive Tab (30-Day Soft Recycle Bin)
    private func archiveTabContent(controlRadius: CGFloat) -> some View {
        let items = filteredArchivedMemories
        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 4) {
                Image(systemName: "clock.arrow.circlepath")
                    .font(.system(size: 8.5, weight: .semibold))
                    .foregroundColor(tokens.hudSecondaryInk)
                    .fixedSize()
                Text("ai.memory.archive.retentionCaption".localized)
                    .font(tokens.bodyFont(size: 9, weight: .medium))
                    .foregroundColor(tokens.hudSecondaryInk)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 4)

                if !state.archivedPersonalMemories.isEmpty {
                    if isConfirmingEmptyArchive {
                        Button {
                            withAnimation(PurahMotionPolicy.microLight) {
                                _ = state.purgeAllArchivedMemories()
                                isConfirmingEmptyArchive = false
                            }
                            SensoryFeedbackService.shared.performControlHapticIfEnabled(.levelChange)
                        } label: {
                            Text("ai.memory.archive.confirmEmpty".localized)
                                .font(tokens.bodyFont(size: 9, weight: .semibold))
                                .foregroundColor(.white)
                                .lineLimit(1)
                                .padding(.horizontal, 6.5)
                                .padding(.vertical, 2.5)
                                .background(
                                    RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                                        .fill(tokens.dangerAccent)
                                )
                        }
                        .buttonStyle(.plain)
                        .fixedSize(horizontal: true, vertical: false)
                        .help("ai.memory.archive.confirmEmpty".localized)
                        .accessibilityLabel("ai.memory.archive.confirmEmpty".localized)

                        Button {
                            withAnimation(PurahMotionPolicy.microLight) {
                                isConfirmingEmptyArchive = false
                            }
                        } label: {
                            Text("common.cancel".localized)
                                .font(tokens.bodyFont(size: 9, weight: .medium))
                                .foregroundColor(tokens.hudSecondaryInk)
                                .lineLimit(1)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2.5)
                                .background(
                                    RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                                        .fill(tokens.controlFill)
                                )
                        }
                        .buttonStyle(.plain)
                        .fixedSize(horizontal: true, vertical: false)
                        .help("common.cancel".localized)
                        .accessibilityLabel("common.cancel".localized)
                    } else {
                        Button {
                            withAnimation(PurahMotionPolicy.microLight) {
                                isConfirmingEmptyArchive = true
                            }
                        } label: {
                            Text("ai.memory.archive.emptyAll".localized)
                                .font(tokens.bodyFont(size: 9.5, weight: .medium))
                                .foregroundColor(tokens.dangerAccent)
                                .lineLimit(1)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(
                                    RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                                        .fill(tokens.dangerAccent.opacity(isDark ? 0.14 : 0.10))
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                                        .stroke(tokens.dangerAccent.opacity(0.28), lineWidth: tokens.geometry.borderWidth)
                                )
                        }
                        .buttonStyle(.plain)
                        .fixedSize(horizontal: true, vertical: false)
                        .help("ai.memory.archive.emptyAll".localized)
                        .accessibilityLabel("ai.memory.archive.emptyAll".localized)
                    }
                }
            }
            .padding(.horizontal, 4)

            if items.isEmpty {
                VStack(spacing: 6) {
                    Spacer(minLength: 0)
                    Image(systemName: "trash")
                        .font(.system(size: 18, weight: .medium))
                        .foregroundColor(tokens.hudSecondaryInk.opacity(0.55))
                    Text("ai.memory.archive.emptyTitle".localized)
                        .font(tokens.displayFont(size: 11, weight: .bold))
                        .foregroundColor(ink.opacity(0.88))
                    Text("ai.memory.archive.emptySubtitle".localized)
                        .font(tokens.bodyFont(size: 9.5, weight: .regular))
                        .foregroundColor(tokens.hudSecondaryInk)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 14)
                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                PurahScrollableBody(indicators: .automatic) {
                    LazyVStack(alignment: .leading, spacing: 6) {
                        ForEach(items) { archived in
                            archivedMemoryCard(archived, radius: controlRadius)
                        }
                    }
                    .padding(.horizontal, 2)
                    .padding(.bottom, 2)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func archivedMemoryCard(_ item: ArchivedPersonalMemoryItem, radius: CGFloat) -> some View {
        let reasonTint = archiveReasonTint(item.archivedReason)
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {
                Text(archiveReasonLabel(item.archivedReason))
                    .font(tokens.displayFont(size: 8.5, weight: .bold))
                    .tracking(tokens.titleTracking)
                    .foregroundColor(reasonTint)
                    .padding(.horizontal, 5.5)
                    .padding(.vertical, 2)
                    .background(
                        Capsule()
                            .fill(reasonTint.opacity(isDark ? 0.18 : 0.12))
                    )
                    .fixedSize()

                Text(item.category.displayName)
                    .font(tokens.monoFont(size: 8, weight: .medium))
                    .foregroundColor(tokens.hudSecondaryInk)
                    .lineLimit(1)
                    .truncationMode(.tail)

                Spacer(minLength: 4)

                Text(relativeTimeString(from: item.archivedAt))
                    .font(tokens.monoFont(size: 8, weight: .medium))
                    .foregroundColor(tokens.hudSecondaryInk.opacity(0.85))
                    .lineLimit(1)
                    .fixedSize()

                Button {
                    withAnimation(PurahMotionPolicy.microLight) {
                        state.restoreArchivedMemory(archiveId: item.id)
                    }
                    SensoryFeedbackService.shared.performControlHapticIfEnabled(.levelChange)
                } label: {
                    HStack(spacing: 2.5) {
                        Image(systemName: "arrow.uturn.backward")
                            .font(.system(size: 7.5, weight: .bold))
                        Text("ai.memory.archive.restore".localized)
                            .font(tokens.bodyFont(size: 8.5, weight: .semibold))
                            .lineLimit(1)
                    }
                    .foregroundColor(palette.primaryAccent)
                    .padding(.horizontal, 6.5)
                    .padding(.vertical, 2.5)
                    .frame(minHeight: 20)
                    .background(
                        RoundedRectangle(cornerRadius: radius, style: .continuous)
                            .fill(palette.primaryAccent.opacity(isDark ? 0.18 : 0.12))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: radius, style: .continuous)
                            .stroke(palette.primaryAccent.opacity(0.32), lineWidth: tokens.geometry.borderWidth)
                    )
                }
                .buttonStyle(.plain)
                .fixedSize(horizontal: true, vertical: false)
                .help("ai.memory.archive.restoreHelp".localized)
                .accessibilityLabel("ai.memory.archive.restoreHelp".localized)

                Button {
                    withAnimation(PurahMotionPolicy.microLight) {
                        _ = state.purgeArchivedMemory(archiveId: item.id)
                    }
                    SensoryFeedbackService.shared.performControlHapticIfEnabled(.alignment)
                } label: {
                    Image(systemName: "trash")
                        .font(.system(size: 8, weight: .semibold))
                        .foregroundColor(tokens.hudSecondaryInk)
                        .frame(width: 20, height: 20)
                        .background(
                            RoundedRectangle(cornerRadius: radius, style: .continuous)
                                .fill(tokens.controlElevatedFill)
                        )
                }
                .buttonStyle(.plain)
                .fixedSize()
                .help("ai.memory.archive.purge".localized)
                .accessibilityLabel("ai.memory.archive.purge".localized)
            }

            Text(item.content)
                .font(tokens.bodyFont(size: 10, weight: .regular))
                .foregroundColor(ink.opacity(0.84))
                .lineLimit(3)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(7)
        .background(
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .fill(tokens.controlFill)
        )
        .overlay(
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .stroke(tokens.cardBorder, lineWidth: tokens.geometry.borderWidth)
        )
    }

    // MARK: - Empty State
    private var emptyStateView: some View {
        VStack(spacing: 6) {
            Spacer(minLength: 0)
            Image(systemName: searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "brain.head.profile" : "text.magnifyingglass")
                .font(.system(size: 18, weight: .medium))
                .foregroundColor(tokens.hudSecondaryInk.opacity(0.55))

            Text("ai.memory.book.emptyTitle".localized)
                .font(tokens.displayFont(size: 11, weight: .bold))
                .foregroundColor(ink.opacity(0.88))

            Text("ai.memory.book.emptySubtitle".localized)
                .font(tokens.bodyFont(size: 9.5, weight: .regular))
                .foregroundColor(tokens.hudSecondaryInk)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 14)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Actions & Helpers
    private func saveNewMemory() {
        let trimmed = newMemoryContent.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        _ = state.addManualMemory(
            category: newMemoryCategory,
            content: trimmed,
            isPinned: newMemoryPinned,
            durability: newMemoryDurability,
            expiresInDays: newMemoryDurability == .temporary ? 30 : nil
        )
        SensoryFeedbackService.shared.performControlHapticIfEnabled(.levelChange)
        withAnimation(PurahMotionPolicy.animation(PurahMotionPolicy.surfaceSoft, reduceMotion: reduceMotion)) {
            newMemoryContent = ""
            newMemoryPinned = false
            newMemoryDurability = .permanent
            isAddingMemory = false
        }
    }

    private func plantNewFocusSeed() {
        let trimmed = newSeedName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if state.plantFocusSeed(name: trimmed) {
            newSeedName = ""
            SensoryFeedbackService.shared.performControlHapticIfEnabled(.levelChange)
        }
    }

    private func temporaryDurabilityLabel(for item: PersonalMemoryItem) -> String {
        guard let expiresAt = item.expiresAt else {
            return "ai.memory.durability.temporaryBadge".localized
        }
        let remainingDays = Int(ceil(expiresAt.timeIntervalSinceNow / 86_400.0))
        if remainingDays > 0 {
            return String(format: "ai.memory.durability.tempDays".localized, remainingDays)
        }
        return "ai.memory.durability.tempExpiring".localized
    }

    private func archiveReasonLabel(_ reason: String) -> String {
        switch reason {
        case "exact_dup": return "ai.memory.archive.reason.exactDup".localized
        case "expired": return "ai.memory.archive.reason.expired".localized
        case "similarity_merge": return "ai.memory.archive.reason.similarity".localized
        case "llm_merge": return "ai.memory.archive.reason.llmMerge".localized
        default: return "ai.memory.archive.reason.deleted".localized
        }
    }

    private func archiveReasonTint(_ reason: String) -> Color {
        switch reason {
        case "exact_dup": return palette.secondaryAccent
        case "expired": return tokens.warningAccent
        case "similarity_merge": return palette.primaryAccent
        case "llm_merge": return tokens.successAccent
        default: return tokens.hudSecondaryInk
        }
    }

    private func exportMarkdownToPasteboard() {
        let markdown = state.exportMemoriesMarkdown()
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(markdown, forType: .string)
        store.onCapacityWarningToast?("ai.memory.book.exportedToast".localized)
        SensoryFeedbackService.shared.performControlHapticIfEnabled(.levelChange)
    }

    private func closeOverlay() {
        withAnimation(PurahMotionPolicy.animation(PurahMotionPolicy.surfaceSoft, reduceMotion: reduceMotion)) {
            state.isShowingMemoryBook = false
        }
    }

    private func categoryColor(_ category: PersonalMemoryCategory) -> Color {
        switch category {
        case .preference: return palette.primaryAccent
        case .profile: return palette.secondaryAccent
        case .project: return tokens.successAccent
        case .workflow: return tokens.warningAccent
        case .relationship: return palette.secondaryAccent
        case .decision: return palette.primaryAccent
        }
    }

    private func relativeTimeString(from date: Date) -> String {
        let seconds = max(0, Int(Date().timeIntervalSince(date)))
        if seconds < 60 {
            return "ai.time.justNow".localized
        } else if seconds < 3600 {
            return String(format: "ai.time.minutesAgo".localized, seconds / 60)
        } else if seconds < 86400 {
            return String(format: "ai.time.hoursAgo".localized, seconds / 3600)
        } else {
            return String(format: "ai.time.daysAgo".localized, seconds / 86400)
        }
    }
}

private struct FilterStripContentBounds: Equatable, Sendable {
    let minX: CGFloat
    let maxX: CGFloat
}

private struct FilterStripContentBoundsKey: PreferenceKey {
    static let defaultValue = FilterStripContentBounds(minX: 0, maxX: 0)

    static func reduce(value: inout FilterStripContentBounds, nextValue: () -> FilterStripContentBounds) {
        value = nextValue()
    }
}

private struct FilterStripViewportWidthKey: PreferenceKey {
    static let defaultValue: CGFloat = 0

    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = nextValue()
    }
}
