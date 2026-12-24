// Sources/PurahUI/DrawerPanels/AIMemoryBookOverlayView.swift
import SwiftUI
import AppKit
import PurahCore

public enum AIMemoryBookFilter: String, CaseIterable, Identifiable {
    case all
    case profileAndPrefs
    case projectsDecisions
    case chapters

    public var id: String { rawValue }

    @MainActor
    public var title: String {
        switch self {
        case .all: return "ai.memory.book.filter.all".localized
        case .profileAndPrefs: return "ai.memory.book.filter.profilePrefs".localized
        case .projectsDecisions: return "ai.memory.book.filter.projectsDecisions".localized
        case .chapters: return "ai.memory.book.filter.chapters".localized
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
    @State private var newMemoryContent: String = ""
    @State private var newMemoryPinned: Bool = false

    @State private var editingMemoryId: String? = nil
    @State private var editingContent: String = ""

    @FocusState private var isSearchFocused: Bool
    @FocusState private var isAddFieldFocused: Bool
    @FocusState private var isEditFieldFocused: Bool

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(state: AIAssistantPluginState, store: PurahWorkspaceStore) {
        self.state = state
        self.store = store
    }

    private var tokens: PurahSurfaceTokens {
        PurahSurfaceTokens(colorScheme: colorScheme)
    }

    private var palette: ThemePalette {
        ThemeManager.shared.palette
    }

    private var isDark: Bool { tokens.isDark }
    private var ink: Color { tokens.hudPrimaryInk }

    private var filteredMemories: [PersonalMemoryItem] {
        guard selectedFilter != .chapters else { return [] }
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
            case .chapters:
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

    public var body: some View {
        let shape = RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.cardRadius), style: .continuous)
        let controlRadius = CGFloat(tokens.geometry.controlRadius)

        VStack(alignment: .leading, spacing: 7) {
            topBar(controlRadius: controlRadius)

            if isAddingMemory {
                inlineAddMemoryDrawer(controlRadius: controlRadius)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }

            searchAndFilterStrip(controlRadius: controlRadius)

            if filteredMemories.isEmpty && filteredDigests.isEmpty {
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
            } else if isAddingMemory {
                withAnimation(PurahMotionPolicy.animation(PurahMotionPolicy.surfaceSoft, reduceMotion: reduceMotion)) {
                    isAddingMemory = false
                }
            } else {
                closeOverlay()
            }
        }
    }

    // MARK: - Top Bar
    private func topBar(controlRadius: CGFloat) -> some View {
        HStack(spacing: 5) {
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
                    .padding(.horizontal, 7)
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

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    ForEach(AIMemoryBookFilter.allCases) { filter in
                        let isSelected = selectedFilter == filter
                        Button {
                            withAnimation(PurahMotionPolicy.tabSwitch) {
                                selectedFilter = filter
                            }
                        } label: {
                            Text(filter.title)
                                .font(tokens.bodyFont(size: 9.5, weight: isSelected ? .semibold : .medium))
                                .foregroundColor(isSelected ? palette.primaryAccent : tokens.hudSecondaryInk)
                                .lineLimit(1)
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

                Text(relativeTimeString(from: item.updatedAt))
                    .font(tokens.monoFont(size: 8, weight: .medium))
                    .foregroundColor(tokens.hudSecondaryInk.opacity(0.85))
                    .lineLimit(1)
                    .fixedSize()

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
            isPinned: newMemoryPinned
        )
        SensoryFeedbackService.shared.performControlHapticIfEnabled(.levelChange)
        withAnimation(PurahMotionPolicy.animation(PurahMotionPolicy.surfaceSoft, reduceMotion: reduceMotion)) {
            newMemoryContent = ""
            newMemoryPinned = false
            isAddingMemory = false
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
