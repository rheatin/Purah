// Sources/PurahUI/DrawerPanels/TodoDrawerView.swift
import SwiftUI
import AppKit
import PurahCore

fileprivate func todoSwatchTint(_ hex: String?, fallback: Color, colorScheme: ColorScheme) -> Color {
    if let hex {
        return Color(hex: hex).adaptiveInk(for: colorScheme)
    }
    return fallback
}

/// One reminders row, shared by the composite drawer and the "+N" overview.
struct TodoOverviewRow: View {
    let todo: TodoItem
    let state: TodoPluginState
    let store: PurahWorkspaceStore
    var expandsUpward: Bool = false
    var onDropdownExpandedChange: ((Bool) -> Void)? = nil
    @State private var isHovered = false
    @State private var isEditingTitle = false
    @State private var editingDraftTitle = ""
    @State private var isPickingCustomDueDate = false
    @State private var customDueDate: Date = TodoPluginState.dueTodayAt18()
    @State private var isDueDropdownOpen = false
    @State private var isListDropdownOpen = false
    @FocusState private var isTitleFocused: Bool
    @Environment(\.colorScheme) private var colorScheme

    private var palette: ThemePalette { ThemeManager.shared.palette }
    private var tokens: PurahSurfaceTokens {
        PurahSurfaceTokens(colorScheme: colorScheme)
    }
    private var podColor: Color { palette.podInkColor(for: "todo", store: store, colorScheme: colorScheme) }
    private var isDone: Bool { todo.isCompleted }
    private var urgency: (tintColorHex: String?, badge: String?) {
        TodoPlugin.urgencyPresentation(for: todo)
    }
    private var effectiveColor: Color {
        todoSwatchTint(urgency.tintColorHex, fallback: podColor, colorScheme: colorScheme)
    }

    var body: some View {
        let controlRadius = CGFloat(tokens.geometry.controlRadius)
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Button {
                    Task {
                        await state.toggleCompletion(id: todo.id, store: store)
                    }
                } label: {
                    Image(systemName: isDone ? "checkmark.circle.fill" : "circle")
                        // Completed state maintains low-contrast harmonic hue
                        .foregroundColor(isDone ? effectiveColor.opacity(0.4) : effectiveColor)
                        .font(.system(size: 14))
                }
                .buttonStyle(.tactile)
                .help("todo.toggleDone".localized)
                .accessibilityLabel("todo.toggleDone".localized)

                VStack(alignment: .leading, spacing: 2) {
                    if isEditingTitle {
                        TextField("", text: $editingDraftTitle)
                            .textFieldStyle(.plain)
                            .focused($isTitleFocused)
                            .strikethrough(isDone)
                            .foregroundColor(tokens.hudPrimaryInk.opacity(isDone ? 0.45 : 1.0))
                            .font(tokens.bodyFont(size: 11, weight: .medium))
                            .onSubmit {
                                commitTitleEdit()
                            }
                            .onExitCommand {
                                editingDraftTitle = todo.title
                                isEditingTitle = false
                                isTitleFocused = false
                            }
                            .onChange(of: isTitleFocused) { _, focused in
                                if !focused && isEditingTitle {
                                    commitTitleEdit()
                                }
                            }
                    } else {
                        Text(todo.title)
                            .strikethrough(isDone)
                            .foregroundColor(tokens.hudPrimaryInk.opacity(isDone ? 0.45 : 1.0))
                            .font(tokens.bodyFont(size: 11, weight: .medium))
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                            .onTapGesture {
                                editingDraftTitle = todo.title
                                isEditingTitle = true
                                isTitleFocused = true
                            }
                    }

                    if todo.dueDate != nil || todo.recurrence != nil {
                        HStack(spacing: 4) {
                            if let badgeText = localizedUrgencyBadge {
                                Text(badgeText)
                                    .font(tokens.monoFont(size: 7.5, weight: .bold))
                                    .padding(.horizontal, 4)
                                    .padding(.vertical, 0.5)
                                    .background(effectiveColor.opacity(0.18))
                                    .foregroundColor(effectiveColor)
                                    .clipShape(RoundedRectangle(cornerRadius: min(controlRadius, 4), style: .continuous))
                            }
                            if let due = todo.dueDate {
                                Text(due.formatted(date: .abbreviated, time: .shortened))
                                    .font(tokens.monoFont(size: 9, weight: .medium))
                                    .monospacedDigit()
                                    .lineLimit(1)
                                    .fixedSize(horizontal: true, vertical: false)
                                    .foregroundColor(isDone ? effectiveColor.opacity(0.35) : (urgency.badge != nil ? effectiveColor : tokens.hudSecondaryInk))
                            }
                            if let recurrence = todo.recurrence {
                                HStack(spacing: 2) {
                                    Image(systemName: "arrow.trianglehead.2.clockwise.rotate.90")
                                        .font(.system(size: 7, weight: .bold))
                                    Text(recurrence.badgeText)
                                        .font(tokens.monoFont(size: 7.5, weight: .semibold))
                                }
                                .padding(.horizontal, 4)
                                .padding(.vertical, 0.5)
                                .background(tokens.controlFill)
                                .foregroundColor(tokens.hudSecondaryInk)
                                .clipShape(RoundedRectangle(cornerRadius: min(controlRadius, 4), style: .continuous))
                                .fixedSize()
                            }
                        }
                    }
                }

                Spacer(minLength: 4)

                PurahDropdown(
                    entries: dueDateEntries(for: todo.id),
                    presentation: .inline(expandsUpward: expandsUpward, alignTrailing: true),
                    panelWidth: 176,
                    panelMaxHeight: 240,
                    triggerHeight: 18,
                    onExpandedChange: { expanded in
                        isDueDropdownOpen = expanded
                        onDropdownExpandedChange?(isDueDropdownOpen || isListDropdownOpen)
                    }
                ) {
                    Image(systemName: todo.dueDate != nil ? "calendar.badge.clock" : "calendar")
                        .font(.system(size: 9.5))
                        .foregroundColor(todo.dueDate != nil ? effectiveColor : tokens.hudSecondaryInk.opacity(0.65))
                }
                .fixedSize()
                .help("help.setQuickDue".localized)
                .accessibilityLabel("help.setQuickDue".localized)

                listBadgeControl

                // Delete is the one irreversible verb on the row and it sat in the
                // reading path of every task. It is a conditional sibling, not a
                // transparent one: a reserved empty slot is a hole in the row for
                // every task you are not deleting.
                if isHovered {
                    Button {
                        withAnimation(PurahMotionPolicy.microLight) {
                            state.remove(id: todo.id)
                            store._todos.removeAll { $0.id == todo.id }
                        }
                    } label: {
                        Image(systemName: "trash")
                            .font(.system(size: 10))
                            .foregroundColor(tokens.hudSecondaryInk.opacity(0.6))
                    }
                    .buttonStyle(.tactile)
                    .help("todo.delete".localized)
                    .accessibilityLabel("todo.delete".localized)
                    .transition(.opacity)
                }
            }

            if isPickingCustomDueDate {
                HStack(spacing: 5) {
                    PurahThemedDateTimePicker(
                        date: $customDueDate,
                        includesTime: true,
                        accentColor: effectiveColor,
                        compact: true,
                        accessibilityLabel: "todo.due.custom".localized
                    )

                    Button {
                        state.setDueDate(id: todo.id, date: customDueDate)
                        if let idx = store._todos.firstIndex(where: { $0.id == todo.id }) {
                            store._todos[idx].dueDate = customDueDate
                        }
                        SensoryFeedbackService.shared.performControlHapticIfEnabled(.alignment)
                        withAnimation(PurahMotionPolicy.microLight) {
                            isPickingCustomDueDate = false
                        }
                    } label: {
                        Image(systemName: "checkmark")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundColor(effectiveColor.contrastingSolidInk)
                            .frame(width: 22, height: 22)
                            .background(effectiveColor)
                            .clipShape(RoundedRectangle(cornerRadius: controlRadius, style: .continuous))
                    }
                    .buttonStyle(.tactile)
                    .help("todo.due.apply".localized)
                    .accessibilityLabel("todo.due.apply".localized)

                    Button {
                        withAnimation(PurahMotionPolicy.microLight) {
                            isPickingCustomDueDate = false
                        }
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 8.5, weight: .bold))
                            .foregroundColor(tokens.hudSecondaryInk)
                            .frame(width: 22, height: 22)
                            .background(tokens.controlFill)
                            .clipShape(RoundedRectangle(cornerRadius: controlRadius, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                                    .strokeBorder(tokens.cardBorder, lineWidth: 0.65)
                            )
                    }
                    .buttonStyle(.tactile)
                    .help("todo.due.cancel".localized)
                    .accessibilityLabel("todo.due.cancel".localized)
                }
                .padding(.top, 2)
                .padding(.leading, 22)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 7)
        .liquidCardBackground(strokeColor: effectiveColor.opacity(isDone ? 0.35 : 0.9))
        .onHover { hovering in
            withAnimation(PurahMotionPolicy.hover) { isHovered = hovering }
        }
        // The row's controls appear on hover, which leaves keyboard and
        // VoiceOver users with no way to delete. A context menu adds that path
        // without adding a pixel to the resting row.
        .purahContextMenu(
            todoRowContextEntries,
            store: store
        )
    }

    @ViewBuilder
    private var listBadgeControl: some View {
        let lists = state.selectableLists
        let badgeRadius = min(CGFloat(tokens.geometry.controlRadius), 4)
        let badgeLabel = Text(todo.listTitle)
            .font(tokens.bodyFont(size: 8, weight: .semibold))
            .lineLimit(1)
            .padding(.horizontal, 4.5)
            .padding(.vertical, 1.5)
            .background(effectiveColor.opacity(isDone ? 0.10 : 0.18))
            .foregroundColor(effectiveColor.opacity(isDone ? 0.45 : 1.0))
            .clipShape(RoundedRectangle(cornerRadius: badgeRadius, style: .continuous))

        if lists.count > 1 {
            PurahDropdown(
                entries: lists.map { list in
                    .item(PurahDropdownItem(
                        id: "todo-list-\(todo.id)-\(list.id)",
                        title: list.title,
                        swatchColor: todoSwatchTint(list.colorHex, fallback: podColor, colorScheme: colorScheme),
                        isSelected: todo.listTitle.compare(list.title, options: .caseInsensitive) == .orderedSame,
                        action: {
                            state.setList(id: todo.id, listTitle: list.title, store: store)
                            SensoryFeedbackService.shared.performControlHapticIfEnabled(.alignment)
                        }
                    ))
                },
                presentation: .inline(expandsUpward: expandsUpward, alignTrailing: true),
                panelWidth: 164,
                panelMaxHeight: 200,
                triggerHeight: 18,
                onExpandedChange: { expanded in
                    isListDropdownOpen = expanded
                    onDropdownExpandedChange?(isDueDropdownOpen || isListDropdownOpen)
                }
            ) {
                badgeLabel
            }
            .fixedSize()
            .help("todo.list.pickerHelp".localized)
            .accessibilityLabel("todo.list.pickerHelp".localized)
        } else {
            badgeLabel
        }
    }

    private var localizedUrgencyBadge: String? {
        switch urgency.badge {
        case "OVERDUE": return "todo.status.overdue".localized
        case "TODAY": return "todo.status.today".localized
        default: return urgency.badge
        }
    }

    private func commitTitleEdit() {
        let trimmed = editingDraftTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        isEditingTitle = false
        guard !trimmed.isEmpty, trimmed != todo.title else { return }
        state.updateTitle(id: todo.id, title: trimmed)
        if let idx = store._todos.firstIndex(where: { $0.id == todo.id }) {
            store._todos[idx].title = trimmed
        }
    }

    private var todoRowContextEntries: [PurahDropdownEntry] {
        var entries: [PurahDropdownEntry] = [
            .item(PurahDropdownItem(
                id: "todo-toggle-\(todo.id)",
                title: "todo.toggleDone".localized,
                systemImage: isDone ? "circle" : "checkmark.circle",
                showsCheckmark: false,
                action: {
                    Task {
                        await state.toggleCompletion(id: todo.id, store: store)
                    }
                }
            )),
            .item(PurahDropdownItem(
                id: "todo-edit-\(todo.id)",
                title: UtilityPodCopy.text("todo.action.editTitle", "Edit Title"),
                systemImage: "pencil",
                showsCheckmark: false,
                action: {
                    editingDraftTitle = todo.title
                    isEditingTitle = true
                    isTitleFocused = true
                }
            )),
            .item(PurahDropdownItem(
                id: "todo-copy-\(todo.id)",
                title: "ai.action.copy".localized,
                systemImage: "doc.on.doc",
                showsCheckmark: false,
                action: {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(todo.title, forType: .string)
                    store.onToast?("handoff.copiedToClipboard".localized, "doc.on.doc")
                }
            )),
            .separator("todo-repeat-sep-\(todo.id)")
        ]

        var recurrenceEntries: [PurahDropdownEntry] = [
            .item(PurahDropdownItem(
                id: "todo-row-repeat-none-\(todo.id)",
                title: "todo.repeat.none".localized,
                isSelected: todo.recurrence == nil,
                showsCheckmark: true,
                action: {
                    state.setRecurrence(id: todo.id, recurrence: nil, store: store)
                    SensoryFeedbackService.shared.performControlHapticIfEnabled(.alignment)
                }
            )),
            .separator("todo-row-repeat-freqs-\(todo.id)")
        ]
        recurrenceEntries.append(contentsOf: RecurrenceFrequency.allCases.map { frequency in
            .item(PurahDropdownItem(
                id: "todo-row-repeat-\(todo.id)-\(frequency.rawValue)",
                title: frequency.displayName,
                isSelected: todo.recurrence?.frequency == frequency,
                showsCheckmark: true,
                action: {
                    state.setRecurrence(id: todo.id, recurrence: TodoRecurrence(frequency: frequency), store: store)
                    SensoryFeedbackService.shared.performControlHapticIfEnabled(.alignment)
                }
            ))
        })
        entries.append(.item(PurahDropdownItem(
            id: "todo-row-repeat-\(todo.id)",
            title: todo.recurrence?.badgeText ?? "todo.repeat.title".localized,
            systemImage: "arrow.trianglehead.2.clockwise.rotate.90",
            children: recurrenceEntries
        )))

        if let sendTo = PurahHandoffRouter.sendToSubmenuEntry(
            for: .text(todo.title, sourcePluginId: "todo"),
            store: store
        ) {
            entries.append(.separator("todo-handoff-group-\(todo.id)"))
            entries.append(sendTo)
        }
        entries.append(.separator("todo-delete-group-\(todo.id)"))
        entries.append(.item(PurahDropdownItem(
            id: "todo-delete",
            title: "todo.delete".localized,
            systemImage: "trash",
            isDestructive: true,
            showsCheckmark: false,
            action: {
                withAnimation(PurahMotionPolicy.microLight) {
                    state.remove(id: todo.id)
                    store._todos.removeAll { $0.id == todo.id }
                }
            }
        )))
        return entries
    }

    private func dueDateEntries(for todoId: String) -> [PurahDropdownEntry] {
        let entries: [PurahDropdownEntry] = [
            .item(PurahDropdownItem(
                id: "due-1h",
                title: UtilityPodCopy.text("todo.due.inOneHour", "In 1 Hour"),
                action: {
                    let target = TodoPluginState.dueInOneHour()
                    state.setDueDate(id: todoId, date: target)
                    if let idx = store._todos.firstIndex(where: { $0.id == todoId }) {
                        store._todos[idx].dueDate = target
                    }
                    isPickingCustomDueDate = false
                    SensoryFeedbackService.shared.performControlHapticIfEnabled(.alignment)
                }
            )),
            .item(PurahDropdownItem(
                id: "due-today",
                title: "todo.due.today18".localized,
                action: {
                    let target = TodoPluginState.dueTodayAt18()
                    state.setDueDate(id: todoId, date: target)
                    if let idx = store._todos.firstIndex(where: { $0.id == todoId }) {
                        store._todos[idx].dueDate = target
                    }
                    isPickingCustomDueDate = false
                    SensoryFeedbackService.shared.performControlHapticIfEnabled(.alignment)
                }
            )),
            .item(PurahDropdownItem(
                id: "due-tomorrow",
                title: "todo.due.tomorrow09".localized,
                action: {
                    let target = TodoPluginState.dueTomorrowAt09()
                    state.setDueDate(id: todoId, date: target)
                    if let idx = store._todos.firstIndex(where: { $0.id == todoId }) {
                        store._todos[idx].dueDate = target
                    }
                    isPickingCustomDueDate = false
                    SensoryFeedbackService.shared.performControlHapticIfEnabled(.alignment)
                }
            )),
            .item(PurahDropdownItem(
                id: "due-nextweek",
                title: UtilityPodCopy.text("todo.due.nextWeek09", "Next Week (09:00)"),
                action: {
                    let target = TodoPluginState.dueNextWeekAt09()
                    state.setDueDate(id: todoId, date: target)
                    if let idx = store._todos.firstIndex(where: { $0.id == todoId }) {
                        store._todos[idx].dueDate = target
                    }
                    isPickingCustomDueDate = false
                    SensoryFeedbackService.shared.performControlHapticIfEnabled(.alignment)
                }
            )),
            .item(PurahDropdownItem(
                id: "due-custom",
                title: "todo.due.custom".localized,
                systemImage: "calendar.badge.plus",
                showsCheckmark: false,
                action: {
                    customDueDate = todo.dueDate ?? TodoPluginState.dueTodayAt18()
                    withAnimation(PurahMotionPolicy.microLight) {
                        isPickingCustomDueDate = true
                    }
                }
            )),
            .separator("due-clear"),
            .item(PurahDropdownItem(
                id: "due-clear-date",
                title: "todo.due.clear".localized,
                action: {
                    state.setDueDate(id: todoId, date: nil)
                    if let idx = store._todos.firstIndex(where: { $0.id == todoId }) {
                        store._todos[idx].dueDate = nil
                    }
                    isPickingCustomDueDate = false
                }
            ))
        ]
        return entries
    }
}

public struct TodoDrawerView: View {
    @Bindable public var state: TodoPluginState
    public let store: PurahWorkspaceStore
    @State private var draftTitle: String = ""
    @State private var draftDueDate: Date? = nil
    @State private var isPickingDraftCustomDate: Bool = false
    @State private var draftCustomDate: Date = TodoPluginState.dueTodayAt18()
    @State private var activeRowDropdownTodoId: String? = nil
    @FocusState private var isQuickAddFocused: Bool
    @FocusState private var isFilterFocused: Bool
    @Environment(\.colorScheme) private var colorScheme

    private var palette: ThemePalette {
        ThemeManager.shared.palette
    }

    private var tokens: PurahSurfaceTokens {
        PurahSurfaceTokens(colorScheme: colorScheme)
    }

    private var podAccent: Color {
        palette.podColor(for: "todo", store: store)
    }

    private var podColor: Color {
        palette.podInkColor(for: "todo", store: store, colorScheme: colorScheme) // Amber gold for reminders
    }

    /// Reminders access is a system permission, not a setting. Without it the
    /// drawer has nothing to show, which is not the same thing as having
    /// nothing to do.
    private var remindersConnected: Bool {
        PermissionManager.shared.remindersStatus == .authorized
    }

    /// Todo ids already rendered as rail chips — the "+N" drawer excludes them
    /// so it continues the rail's list instead of repeating it.
    private let excludeIDs: Set<String>

    public init(state: TodoPluginState, store: PurahWorkspaceStore = PurahWorkspaceStore(), excludeIDs: Set<String> = []) {
        self.state = state
        self.store = store
        self.excludeIDs = excludeIDs
    }

    public init(store: PurahWorkspaceStore) {
        let pluginState = (PluginRegistry.shared.plugin(for: "todo") as? TodoPlugin)?.state ?? TodoPluginState()
        self.init(state: pluginState, store: store)
    }

    public var body: some View {
        Group {
            if let activeItem = state.todos.first(where: { $0.id == store.activeDrawerItemId }) {
                // Single item stepped drawer mode
                todoCard(todo: activeItem)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 6)
            } else if state.todos.isEmpty && !remindersConnected && !state.isQuickAddExpanded {
                permissionEmptyState
            } else {
                VStack(alignment: .leading, spacing: 5) {
                    if excludeIDs.isEmpty && state.isQuickAddExpanded {
                        quickAddBar
                            .padding(.horizontal, 7)
                            .padding(.top, 5)
                            .zIndex(30)
                            .transition(.move(edge: .top).combined(with: .opacity))
                    }

                    if state.isFilterExpanded {
                        searchBar
                            .padding(.horizontal, 7)
                            .padding(.top, (excludeIDs.isEmpty && state.isQuickAddExpanded) ? 0 : 5)
                            .transition(.move(edge: .top).combined(with: .opacity))
                    }

                    let visibleTodos = state.filteredTodos(excluding: excludeIDs)
                    PurahScrollableBody {
                        if visibleTodos.isEmpty {
                            let isSearching = !state.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            emptyListView(isSearching: isSearching)
                        }
                        VStack(spacing: 5) {
                            ForEach(Array(visibleTodos.enumerated()), id: \.element.id) { index, todo in
                                todoCard(
                                    todo: todo,
                                    expandsUpward: index == visibleTodos.count - 1 && visibleTodos.count >= 3
                                )
                                .zIndex(activeRowDropdownTodoId == todo.id ? 20 : 0)
                                .transition(.asymmetric(
                                    insertion: .scale(scale: 0.96).combined(with: .opacity),
                                    removal: .scale(scale: 0.95).combined(with: .opacity)
                                ))
                            }
                        }
                        .padding(.horizontal, 7)
                        .padding(.vertical, 5)
                    }

                    if let deleted = state.lastDeletedTodo {
                        undoDeleteBanner(deleted: deleted)
                            .padding(.horizontal, 7)
                            .padding(.bottom, 5)
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                }
            }
        }
        .task(id: state.lastDeletedTodo?.id) {
            guard state.lastDeletedTodo != nil else { return }
            try? await Task.sleep(for: .seconds(5))
            guard !Task.isCancelled else { return }
            withAnimation(PurahMotionPolicy.microLight) {
                state.dismissUndoDelete()
            }
        }
        .task {
            if !state.todos.isEmpty {
                try? await Task.sleep(for: .milliseconds(180))
                guard !Task.isCancelled else { return }
            }
            await state.syncReminders(into: store)
        }
    }

    @ViewBuilder
    private func emptyListView(isSearching: Bool) -> some View {
        VStack(spacing: 8) {
            if !isSearching && !state.showsCompleted && excludeIDs.isEmpty && !state.isQuickAddExpanded {
                Image(systemName: "checklist")
                    .font(.system(size: 20, weight: .medium))
                    .foregroundColor(tokens.hudSecondaryInk.opacity(0.55))

                Text("todo.empty.title".localized)
                    .font(tokens.bodyFont(size: 10.5, weight: .medium))
                    .foregroundColor(tokens.hudSecondaryInk.opacity(0.85))

                Button {
                    withAnimation(PurahMotionPolicy.surface) {
                        state.isQuickAddExpanded = true
                        state.quickAddFocusTrigger &+= 1
                    }
                    SensoryFeedbackService.shared.performControlHapticIfEnabled(.alignment)
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "plus")
                            .font(.system(size: 9, weight: .bold))
                        Text("todo.add.action".localized)
                            .font(tokens.bodyFont(size: 9.5, weight: .semibold))
                    }
                    .foregroundColor(podAccent.contrastingSolidInk)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4.5)
                    .background(Capsule(style: .continuous).fill(podAccent))
                    .overlay(
                        Capsule(style: .continuous)
                            .strokeBorder(
                                LinearGradient(
                                    colors: [tokens.innerSpecularBorder, Color.clear],
                                    startPoint: .top,
                                    endPoint: .bottom
                                ),
                                lineWidth: 0.75
                            )
                    )
                }
                .buttonStyle(.tactile)
                .help("todo.add.action".localized)
            } else {
                Text(
                    isSearching
                        ? "todo.search.noMatches".localized
                        : (state.showsCompleted ? "todo.empty.completed".localized : "todo.empty.title".localized)
                )
                .font(tokens.bodyFont(size: 9.5))
                .foregroundColor(tokens.hudSecondaryInk.opacity(0.75))

                if isSearching {
                    Button {
                        state.searchQuery = ""
                        SensoryFeedbackService.shared.performControlHapticIfEnabled(.alignment)
                    } label: {
                        Text("todo.search.clear".localized)
                            .font(tokens.bodyFont(size: 9, weight: .semibold))
                            .foregroundColor(podColor)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3.5)
                            .background(Capsule(style: .continuous).fill(podColor.opacity(0.14)))
                    }
                    .buttonStyle(.tactile)
                }
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 16)
    }

    // MARK: - Quick Add Bar (Title + Reminders List Picker + Due Date)

    private var selectedDraftListTitle: String {
        if let selected = state.selectedNewTodoListTitle, !selected.isEmpty {
            return selected
        }
        return state.selectableLists.first(where: \.isDefault)?.title
            ?? state.selectableLists.first?.title
            ?? "todo.reminders".localized
    }

    private var quickAddBar: some View {
        let controlRadius = CGFloat(tokens.geometry.controlRadius)
        let lists = state.selectableLists
        let canSubmit = !draftTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 5) {
                TextField("todo.add.placeholder".localized, text: $draftTitle)
                    .textFieldStyle(.plain)
                    .focused($isQuickAddFocused)
                    .font(tokens.bodyFont(size: 10.5, weight: .medium))
                    .foregroundColor(tokens.hudPrimaryInk)
                    .onSubmit {
                        submitDraftTodo()
                    }
                    .onExitCommand {
                        withAnimation(PurahMotionPolicy.surface) {
                            state.isQuickAddExpanded = false
                            isPickingDraftCustomDate = false
                        }
                    }

                if !lists.isEmpty {
                    PurahDropdown(
                        entries: lists.map { list in
                            .item(PurahDropdownItem(
                                id: "new-todo-list-\(list.id)",
                                title: list.title,
                                swatchColor: todoSwatchTint(list.colorHex, fallback: podColor, colorScheme: colorScheme),
                                isSelected: selectedDraftListTitle.compare(list.title, options: .caseInsensitive) == .orderedSame,
                                action: {
                                    state.selectedNewTodoListTitle = list.title
                                    state.save()
                                }
                            ))
                        },
                        presentation: .inline(expandsUpward: false, alignTrailing: true),
                        panelWidth: 164,
                        panelMaxHeight: 200,
                        triggerHeight: 20
                    ) {
                        HStack(spacing: 3) {
                            Text(selectedDraftListTitle)
                                .font(tokens.bodyFont(size: 8.5, weight: .semibold))
                                .foregroundColor(podColor)
                                .lineLimit(1)
                            Image(systemName: "chevron.down")
                                .font(.system(size: 6.5, weight: .bold))
                                .foregroundColor(podColor.opacity(0.8))
                        }
                        .padding(.horizontal, 5.5)
                        .frame(height: 20)
                        .background(podColor.opacity(0.14))
                        .clipShape(RoundedRectangle(cornerRadius: controlRadius, style: .continuous))
                    }
                    .fixedSize()
                    .help("todo.list.pickerHelp".localized)
                    .accessibilityLabel("todo.list.pickerHelp".localized)
                }

                PurahDropdown(
                    entries: draftDueDateEntries,
                    presentation: .inline(expandsUpward: false, alignTrailing: true),
                    panelWidth: 176,
                    panelMaxHeight: 220,
                    triggerHeight: 20
                ) {
                    Image(systemName: draftDueDate != nil ? "calendar.badge.clock" : "calendar")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundColor(draftDueDate != nil ? podColor : tokens.hudSecondaryInk)
                        .frame(width: 20, height: 20)
                }
                .fixedSize()
                .help("help.setQuickDue".localized)
                .accessibilityLabel("help.setQuickDue".localized)

                Button {
                    submitDraftTodo()
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 9.5, weight: .bold))
                        .foregroundColor(
                            canSubmit
                                ? podAccent.contrastingSolidInk
                                : tokens.hudSecondaryInk.opacity(0.5)
                        )
                        .frame(width: 20, height: 20)
                        .background(
                            canSubmit
                                ? podAccent
                                : tokens.controlFill
                        )
                        .clipShape(RoundedRectangle(cornerRadius: controlRadius, style: .continuous))
                }
                .buttonStyle(.tactile)
                .disabled(!canSubmit)
                .help("todo.add.action".localized)
                .accessibilityLabel("todo.add.action".localized)

                Button {
                    withAnimation(PurahMotionPolicy.surface) {
                        state.isQuickAddExpanded = false
                        isPickingDraftCustomDate = false
                    }
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 8.5, weight: .bold))
                        .foregroundColor(tokens.hudSecondaryInk.opacity(0.75))
                        .frame(width: 18, height: 18)
                }
                .buttonStyle(.tactile)
                .help("help.dismiss".localized)
                .accessibilityLabel("help.dismiss".localized)
            }
            .padding(.horizontal, 7)
            .padding(.vertical, 5)
            .purahRecessedWell(
                cornerRadius: controlRadius,
                isFocused: isQuickAddFocused,
                accentColor: podAccent
            )
            .purahAutoFocusTextField(trigger: state.quickAddFocusTrigger)

            if isPickingDraftCustomDate {
                HStack(spacing: 5) {
                    PurahThemedDateTimePicker(
                        date: $draftCustomDate,
                        includesTime: true,
                        accentColor: podAccent,
                        compact: true,
                        accessibilityLabel: "todo.due.custom".localized
                    )

                    Button {
                        draftDueDate = draftCustomDate
                        withAnimation(PurahMotionPolicy.microLight) {
                            isPickingDraftCustomDate = false
                        }
                    } label: {
                        Image(systemName: "checkmark")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundColor(podAccent.contrastingSolidInk)
                            .frame(width: 22, height: 22)
                            .background(podAccent)
                            .clipShape(RoundedRectangle(cornerRadius: controlRadius, style: .continuous))
                    }
                    .buttonStyle(.tactile)
                    .help("todo.due.apply".localized)
                    .accessibilityLabel("todo.due.apply".localized)

                    Button {
                        withAnimation(PurahMotionPolicy.microLight) {
                            isPickingDraftCustomDate = false
                        }
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 8.5, weight: .bold))
                            .foregroundColor(tokens.hudSecondaryInk)
                            .frame(width: 22, height: 22)
                            .background(tokens.controlFill)
                            .clipShape(RoundedRectangle(cornerRadius: controlRadius, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                                    .strokeBorder(tokens.cardBorder, lineWidth: 0.65)
                            )
                    }
                    .buttonStyle(.tactile)
                    .help("todo.due.cancel".localized)
                    .accessibilityLabel("todo.due.cancel".localized)
                }
            } else if let due = draftDueDate {
                HStack(spacing: 4) {
                    Image(systemName: "clock")
                        .font(.system(size: 8))
                    Text(due.formatted(date: .abbreviated, time: .shortened))
                        .font(tokens.monoFont(size: 8.5, weight: .medium))
                    Button {
                        draftDueDate = nil
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 8.5))
                    }
                    .buttonStyle(.plain)
                    .help("todo.due.clear".localized)
                    .accessibilityLabel("todo.due.clear".localized)
                }
                .foregroundColor(podColor)
                .padding(.horizontal, 6)
            }
        }
    }

    private var draftDueDateEntries: [PurahDropdownEntry] {
        [
            .item(PurahDropdownItem(
                id: "draft-due-1h",
                title: UtilityPodCopy.text("todo.due.inOneHour", "In 1 Hour"),
                action: {
                    draftDueDate = TodoPluginState.dueInOneHour()
                    isPickingDraftCustomDate = false
                }
            )),
            .item(PurahDropdownItem(
                id: "draft-due-today",
                title: "todo.due.today18".localized,
                action: {
                    draftDueDate = TodoPluginState.dueTodayAt18()
                    isPickingDraftCustomDate = false
                }
            )),
            .item(PurahDropdownItem(
                id: "draft-due-tomorrow",
                title: "todo.due.tomorrow09".localized,
                action: {
                    draftDueDate = TodoPluginState.dueTomorrowAt09()
                    isPickingDraftCustomDate = false
                }
            )),
            .item(PurahDropdownItem(
                id: "draft-due-nextweek",
                title: UtilityPodCopy.text("todo.due.nextWeek09", "Next Week (09:00)"),
                action: {
                    draftDueDate = TodoPluginState.dueNextWeekAt09()
                    isPickingDraftCustomDate = false
                }
            )),
            .item(PurahDropdownItem(
                id: "draft-due-custom",
                title: "todo.due.custom".localized,
                systemImage: "calendar.badge.plus",
                showsCheckmark: false,
                action: {
                    draftCustomDate = draftDueDate ?? TodoPluginState.dueTodayAt18()
                    withAnimation(PurahMotionPolicy.microLight) {
                        isPickingDraftCustomDate = true
                    }
                }
            )),
            .separator("draft-due-clear"),
            .item(PurahDropdownItem(
                id: "draft-due-clear-item",
                title: "todo.due.clear".localized,
                action: {
                    draftDueDate = nil
                    isPickingDraftCustomDate = false
                }
            ))
        ]
    }

    private func submitDraftTodo() {
        let trimmed = draftTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        state.showsCompleted = false
        state.addTodo(
            title: trimmed,
            dueDate: draftDueDate,
            listTitle: state.selectedNewTodoListTitle,
            persistToReminders: remindersConnected,
            store: store
        )
        draftTitle = ""
        draftDueDate = nil
        isPickingDraftCustomDate = false
        // Keep quick-add expanded & focused so multiple tasks can be entered rapidly.
        state.isQuickAddExpanded = true
        isQuickAddFocused = true
        state.quickAddFocusTrigger &+= 1
        SensoryFeedbackService.shared.performControlHapticIfEnabled(.alignment)
    }

    // MARK: - In-Drawer Search Bar

    private var searchBar: some View {
        let controlRadius = CGFloat(tokens.geometry.controlRadius)
        return HStack(spacing: 5) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 9.5, weight: .medium))
                .foregroundColor(
                    state.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        ? tokens.hudSecondaryInk.opacity(0.75)
                        : podColor
                )

            TextField("todo.search.placeholder".localized, text: $state.searchQuery)
                .textFieldStyle(.plain)
                .focused($isFilterFocused)
                .font(tokens.bodyFont(size: 10.5, weight: .regular))
                .foregroundColor(tokens.hudPrimaryInk)
                .onExitCommand {
                    withAnimation(PurahMotionPolicy.surface) {
                        state.isFilterExpanded = false
                    }
                }

            if !state.searchQuery.isEmpty {
                Button {
                    state.searchQuery = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 10))
                        .foregroundColor(tokens.hudSecondaryInk.opacity(0.75))
                }
                .buttonStyle(.plain)
                .help("todo.search.clear".localized)
                .accessibilityLabel("todo.search.clear".localized)
            }

            Button {
                withAnimation(PurahMotionPolicy.surface) {
                    state.isFilterExpanded = false
                }
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 8.5, weight: .bold))
                    .foregroundColor(tokens.hudSecondaryInk.opacity(0.75))
                    .frame(width: 18, height: 18)
            }
            .buttonStyle(.tactile)
            .help("help.dismiss".localized)
            .accessibilityLabel("help.dismiss".localized)
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 4.5)
        .purahRecessedWell(
            cornerRadius: controlRadius,
            isFocused: isFilterFocused,
            accentColor: podAccent
        )
        .purahAutoFocusTextField(trigger: state.filterFocusTrigger, selectAll: true)
    }

    private var permissionEmptyState: some View {
        let status = PermissionManager.shared.remindersStatus
        let isDenied = status == .denied || status == .restricted
        let warningInk = tokens.warningAccent.adaptiveInk(for: colorScheme)

        return VStack(spacing: 8) {
            Spacer()
            Image(systemName: isDenied ? "lock.shield" : "bell.slash")
                .font(.system(size: 26))
                .foregroundColor(isDenied ? warningInk.opacity(0.85) : tokens.hudSecondaryInk.opacity(0.55))

            Text("todo.permission.title".localized)
                .font(tokens.bodyFont(size: 12, weight: .medium))
                .foregroundColor(tokens.hudPrimaryInk)

            Text("todo.permission.subtitle".localized)
                .font(tokens.bodyFont(size: 10))
                .foregroundColor(tokens.hudSecondaryInk)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 12)

            HStack(spacing: 8) {
                Button {
                    if isDenied {
                        PermissionManager.shared.openSystemSettings(for: "Privacy_Reminders")
                    } else {
                        Task {
                            if await PermissionManager.shared.requestRemindersAccess() {
                                await state.syncReminders(into: store)
                            } else if PermissionManager.shared.remindersStatus == .denied {
                                PermissionManager.shared.openSystemSettings(for: "Privacy_Reminders")
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 3.5) {
                        Image(systemName: isDenied ? "gearshape" : "exclamationmark.triangle.fill")
                            .font(.system(size: 8, weight: .semibold))
                        Text(isDenied ? "permissions.row.openSettings".localized : "todo.permission.connect".localized)
                            .font(tokens.bodyFont(size: 9, weight: .bold))
                    }
                    .foregroundColor(warningInk)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Capsule().fill(tokens.warningAccent.opacity(0.14)))
                    .overlay(
                        Capsule()
                            .stroke(tokens.warningAccent.opacity(0.35), lineWidth: 0.8)
                    )
                }
                .buttonStyle(.tactile)

                Button {
                    withAnimation(PurahMotionPolicy.surface) {
                        state.isQuickAddExpanded = true
                        state.quickAddFocusTrigger &+= 1
                    }
                    SensoryFeedbackService.shared.performControlHapticIfEnabled(.alignment)
                } label: {
                    HStack(spacing: 3.5) {
                        Image(systemName: "plus")
                            .font(.system(size: 8.5, weight: .bold))
                        Text("todo.add.action".localized)
                            .font(tokens.bodyFont(size: 9, weight: .semibold))
                    }
                    .foregroundColor(tokens.hudPrimaryInk)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Capsule().fill(tokens.controlFill))
                    .overlay(
                        Capsule()
                            .stroke(tokens.cardBorder, lineWidth: 0.75)
                    )
                }
                .buttonStyle(.tactile)
            }
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder
    private func undoDeleteBanner(deleted: TodoItem) -> some View {
        let controlRadius = CGFloat(tokens.geometry.controlRadius)
        HStack(spacing: 6) {
            Image(systemName: "trash")
                .font(.system(size: 8.5, weight: .semibold))
                .foregroundColor(tokens.hudSecondaryInk)
            Text(UtilityPodCopy.format("todo.deletedBanner", "Deleted \"%@\"", deleted.title))
                .font(tokens.bodyFont(size: 9, weight: .medium))
                .foregroundColor(tokens.hudPrimaryInk)
                .lineLimit(1)
                .truncationMode(.tail)

            Spacer(minLength: 4)

            Button {
                withAnimation(PurahMotionPolicy.microLight) {
                    _ = state.undoLastDelete(store: store)
                }
                SensoryFeedbackService.shared.performControlHapticIfEnabled(.alignment)
            } label: {
                Text(UtilityPodCopy.text("todo.undo", "Undo"))
                    .font(tokens.bodyFont(size: 8.5, weight: .bold))
                    .foregroundColor(podColor)
                    .padding(.horizontal, 6.5)
                    .padding(.vertical, 2)
                    .background(podColor.opacity(0.16))
                    .clipShape(RoundedRectangle(cornerRadius: controlRadius, style: .continuous))
            }
            .buttonStyle(.tactile)
            .fixedSize()

            Button {
                withAnimation(PurahMotionPolicy.microLight) {
                    state.dismissUndoDelete()
                }
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 7.5, weight: .bold))
                    .foregroundColor(tokens.hudSecondaryInk)
                    .frame(width: 14, height: 14)
            }
            .buttonStyle(.plain)
            .help("help.dismiss".localized)
            .accessibilityLabel("help.dismiss".localized)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .purahRecessedWell(cornerRadius: controlRadius)
    }

    @ViewBuilder
    private func todoCard(todo: TodoItem, expandsUpward: Bool = false) -> some View {
        TodoOverviewRow(
            todo: todo,
            state: state,
            store: store,
            expandsUpward: expandsUpward,
            onDropdownExpandedChange: { expanded in
                if expanded {
                    activeRowDropdownTodoId = todo.id
                } else if activeRowDropdownTodoId == todo.id {
                    activeRowDropdownTodoId = nil
                }
            }
        )
    }
}
