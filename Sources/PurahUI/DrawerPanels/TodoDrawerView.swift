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
    @State private var isHovered = false
    @State private var isEditingTitle = false
    @State private var isPickingCustomDueDate = false
    @State private var customDueDate: Date = TodoPluginState.dueTodayAt18()
    @FocusState private var isTitleFocused: Bool
    @Environment(\.colorScheme) private var colorScheme

    private var palette: ThemePalette { ThemeManager.shared.palette }
    private var tokens: PurahSurfaceTokens {
        PurahSurfaceTokens(colorScheme: colorScheme)
    }
    private var podColor: Color { palette.podInkColor(for: "todo", colorScheme: colorScheme) }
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

                VStack(alignment: .leading, spacing: 2) {
                    if isEditingTitle {
                        TextField("", text: Binding(
                            get: { todo.title },
                            set: { newTitle in
                                state.updateTitle(id: todo.id, title: newTitle)
                                if let idx = store._todos.firstIndex(where: { $0.id == todo.id }) {
                                    store._todos[idx].title = newTitle
                                }
                            }
                        ))
                        .textFieldStyle(.plain)
                        .focused($isTitleFocused)
                        .strikethrough(isDone)
                        .foregroundColor(tokens.hudPrimaryInk.opacity(isDone ? 0.45 : 1.0))
                        .font(tokens.bodyFont(size: 11, weight: .medium))
                        .onSubmit {
                            isEditingTitle = false
                        }
                        .onChange(of: isTitleFocused) { _, focused in
                            if !focused {
                                isEditingTitle = false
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
                                isEditingTitle = true
                                isTitleFocused = true
                            }
                    }

                    if let due = todo.dueDate {
                        HStack(spacing: 4) {
                            if let badge = urgency.badge {
                                Text(badge)
                                    .font(.system(size: 7, weight: .bold, design: .monospaced))
                                    .padding(.horizontal, 3.5)
                                    .padding(.vertical, 0.5)
                                    .background(effectiveColor.opacity(0.18))
                                    .foregroundColor(effectiveColor)
                                    .cornerRadius(3)
                            }
                            Text(due.formatted(date: .abbreviated, time: .shortened))
                                .font(.system(size: 9))
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                                .foregroundColor(isDone ? effectiveColor.opacity(0.35) : (urgency.badge != nil ? effectiveColor : tokens.hudSecondaryInk))
                        }
                    }
                }

                Spacer(minLength: 4)

                PurahDropdown(
                    entries: dueDateEntries(for: todo.id),
                    presentation: .inline(expandsUpward: false, alignTrailing: true),
                    panelWidth: 176,
                    panelMaxHeight: 240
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
                    .transition(.opacity)
                }
            }

            if isPickingCustomDueDate {
                HStack(spacing: 6) {
                    DatePicker(
                        "",
                        selection: $customDueDate,
                        displayedComponents: [.date, .hourAndMinute]
                    )
                    .labelsHidden()
                    .datePickerStyle(.stepperField)
                    .controlSize(.small)
                    .accessibilityLabel("todo.due.custom".localized)

                    Spacer(minLength: 4)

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
                            .frame(width: 20, height: 20)
                            .background(effectiveColor)
                            .clipShape(RoundedRectangle(cornerRadius: controlRadius, style: .continuous))
                    }
                    .buttonStyle(.plain)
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
                            .frame(width: 20, height: 20)
                            .background(tokens.controlFill)
                            .clipShape(RoundedRectangle(cornerRadius: controlRadius, style: .continuous))
                    }
                    .buttonStyle(.plain)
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
        let badgeLabel = Text(todo.listTitle)
            .font(.system(size: 8))
            .lineLimit(1)
            .padding(.horizontal, 4)
            .padding(.vertical, 1)
            .background(effectiveColor.opacity(isDone ? 0.10 : 0.18))
            .foregroundColor(effectiveColor.opacity(isDone ? 0.45 : 1.0))
            .cornerRadius(3)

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
                presentation: .inline(expandsUpward: false, alignTrailing: true),
                panelWidth: 164,
                panelMaxHeight: 200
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

    private var todoRowContextEntries: [PurahDropdownEntry] {
        var entries: [PurahDropdownEntry] = []
        if let sendTo = PurahHandoffRouter.sendToSubmenuEntry(
            for: .text(todo.title, sourcePluginId: "todo"),
            store: store
        ) {
            entries.append(sendTo)
            entries.append(.separator("todo-delete-group"))
        }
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
    @Environment(\.colorScheme) private var colorScheme

    private var palette: ThemePalette {
        ThemeManager.shared.palette
    }

    private var tokens: PurahSurfaceTokens {
        PurahSurfaceTokens(colorScheme: colorScheme)
    }

    private var podColor: Color {
        palette.podInkColor(for: "todo", colorScheme: colorScheme) // Amber gold for reminders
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
            } else if state.todos.isEmpty && !remindersConnected {
                permissionEmptyState
            } else {
                VStack(alignment: .leading, spacing: 5) {
                    if excludeIDs.isEmpty {
                        quickAddBar
                            .padding(.horizontal, 7)
                            .padding(.top, 5)
                    }

                    if !state.todos.isEmpty {
                        searchBar
                            .padding(.horizontal, 7)
                    }

                    let visibleTodos = state.filteredTodos(excluding: excludeIDs)
                    PurahScrollableBody {
                        if visibleTodos.isEmpty {
                            let isSearching = !state.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            Text(
                                isSearching
                                    ? "todo.search.noMatches".localized
                                    : (state.showsCompleted ? "todo.empty.completed".localized : "todo.empty.title".localized)
                            )
                            .font(tokens.bodyFont(size: 9.5))
                            .foregroundColor(tokens.hudSecondaryInk.opacity(0.75))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                        }
                        VStack(spacing: 5) {
                            ForEach(visibleTodos) { todo in
                                todoCard(todo: todo)
                                    .transition(.asymmetric(
                                        insertion: .scale(scale: 0.96).combined(with: .opacity),
                                        removal: .scale(scale: 0.95).combined(with: .opacity)
                                    ))
                            }
                        }
                        .padding(.horizontal, 7)
                        .padding(.vertical, 5)
                    }
                }
            }
        }
        .task {
            await state.syncReminders(into: store)
        }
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

        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 5) {
                TextField("todo.add.placeholder".localized, text: $draftTitle)
                    .textFieldStyle(.plain)
                    .font(tokens.bodyFont(size: 10.5, weight: .medium))
                    .foregroundColor(tokens.hudPrimaryInk)
                    .onSubmit {
                        submitDraftTodo()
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
                        panelMaxHeight: 200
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
                        .padding(.vertical, 2.5)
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
                    panelMaxHeight: 220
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
                            draftTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                ? tokens.hudSecondaryInk.opacity(0.5)
                                : podColor.contrastingSolidInk
                        )
                        .frame(width: 20, height: 20)
                        .background(
                            draftTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                ? tokens.controlFill
                                : podColor
                        )
                        .clipShape(RoundedRectangle(cornerRadius: controlRadius, style: .continuous))
                }
                .buttonStyle(.plain)
                .disabled(draftTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .help("todo.add.action".localized)
                .accessibilityLabel("todo.add.action".localized)
            }
            .padding(.horizontal, 7)
            .padding(.vertical, 4.5)
            .background(tokens.controlFill)
            .clipShape(RoundedRectangle(cornerRadius: controlRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                    .stroke(tokens.cardBorder, lineWidth: 0.75)
            )

            if isPickingDraftCustomDate {
                HStack(spacing: 6) {
                    DatePicker(
                        "",
                        selection: $draftCustomDate,
                        displayedComponents: [.date, .hourAndMinute]
                    )
                    .labelsHidden()
                    .datePickerStyle(.stepperField)
                    .controlSize(.small)
                    .accessibilityLabel("todo.due.custom".localized)

                    Spacer(minLength: 4)

                    Button {
                        draftDueDate = draftCustomDate
                        withAnimation(PurahMotionPolicy.microLight) {
                            isPickingDraftCustomDate = false
                        }
                    } label: {
                        Image(systemName: "checkmark")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundColor(podColor.contrastingSolidInk)
                            .frame(width: 20, height: 20)
                            .background(podColor)
                            .clipShape(RoundedRectangle(cornerRadius: controlRadius, style: .continuous))
                    }
                    .buttonStyle(.plain)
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
                            .frame(width: 20, height: 20)
                            .background(tokens.controlFill)
                            .clipShape(RoundedRectangle(cornerRadius: controlRadius, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .help("todo.due.cancel".localized)
                    .accessibilityLabel("todo.due.cancel".localized)
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 4)
                .background(tokens.recessedWellFill.opacity(0.6))
                .clipShape(RoundedRectangle(cornerRadius: controlRadius, style: .continuous))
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
        SensoryFeedbackService.shared.performControlHapticIfEnabled(.alignment)
    }

    // MARK: - In-Drawer Search Bar

    private var searchBar: some View {
        let controlRadius = CGFloat(tokens.geometry.controlRadius)
        return HStack(spacing: 5) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 9.5, weight: .medium))
                .foregroundColor(tokens.hudSecondaryInk.opacity(0.75))

            TextField("todo.search.placeholder".localized, text: $state.searchQuery)
                .textFieldStyle(.plain)
                .font(tokens.bodyFont(size: 10, weight: .regular))
                .foregroundColor(tokens.hudPrimaryInk)

            if !state.searchQuery.isEmpty {
                Button {
                    state.searchQuery = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 10))
                        .foregroundColor(tokens.hudSecondaryInk.opacity(0.7))
                }
                .buttonStyle(.plain)
                .help("todo.search.clear".localized)
                .accessibilityLabel("todo.search.clear".localized)
            }
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 4)
        .background(tokens.recessedWellFill.opacity(0.65))
        .clipShape(RoundedRectangle(cornerRadius: controlRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                .stroke(tokens.cardBorder.opacity(0.7), lineWidth: 0.6)
        )
    }

    private var permissionEmptyState: some View {
        VStack(spacing: 8) {
            Spacer()
            Image(systemName: "bell.slash")
                .font(.system(size: 26))
                .foregroundColor(tokens.hudSecondaryInk.opacity(0.55))

            Text("todo.permission.title".localized)
                .font(tokens.bodyFont(size: 12, weight: .medium))
                .foregroundColor(tokens.hudPrimaryInk)

            Text("todo.permission.subtitle".localized)
                .font(.system(size: 10))
                .foregroundColor(tokens.hudSecondaryInk)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 12)

            Button {
                Task {
                    if await PermissionManager.shared.requestRemindersAccess() {
                        await SystemRemindersSyncService.shared.syncReminders(into: store)
                    }
                }
            } label: {
                HStack(spacing: 3.5) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 8, weight: .semibold))
                    Text("todo.permission.connect".localized)
                        .font(tokens.bodyFont(size: 9, weight: .bold))
                }
                .foregroundColor(tokens.warningAccent)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(Capsule().fill(tokens.warningAccent.opacity(0.14)))
                .overlay(
                    Capsule()
                        .stroke(tokens.warningAccent.opacity(0.35), lineWidth: 0.8)
                )
            }
            .buttonStyle(.tactile)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder
    private func todoCard(todo: TodoItem) -> some View {
        TodoOverviewRow(todo: todo, state: state, store: store)
    }
}
