// Sources/PurahUI/DrawerPanels/TodoDrawerView.swift
import SwiftUI
import AppKit
import PurahCore

/// One reminders row, shared by the composite drawer and the "+N" overview.
struct TodoOverviewRow: View {
    let todo: TodoItem
    let state: TodoPluginState
    let store: PurahWorkspaceStore
    @State private var isHovered = false
    @State private var isEditingTitle = false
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
        if let hex = urgency.tintColorHex {
            return Color(hex: hex).adaptiveInk(for: colorScheme)
        }
        return podColor
    }

    var body: some View {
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
                            .foregroundColor(isDone ? effectiveColor.opacity(0.35) : (urgency.badge != nil ? effectiveColor : .gray))
                    }
                }
            }

            Spacer(minLength: 4)

            PurahDropdown(
                entries: dueDateEntries(for: todo.id),
                presentation: .inline(),
                panelWidth: 170,
                panelMaxHeight: 220
            ) {
                Image(systemName: todo.dueDate != nil ? "calendar.badge.clock" : "calendar")
                    .font(.system(size: 9.5))
                    .foregroundColor(todo.dueDate != nil ? effectiveColor : .secondary.opacity(0.65))
            }
            .fixedSize()
            .help("help.setQuickDue".localized)
            .accessibilityLabel("help.setQuickDue".localized)

            Text(todo.listTitle)
                .font(.system(size: 8))
                .lineLimit(1)
                .padding(.horizontal, 4)
                .padding(.vertical, 1)
                .background(effectiveColor.opacity(isDone ? 0.10 : 0.18))
                .foregroundColor(effectiveColor.opacity(isDone ? 0.45 : 1.0))
                .cornerRadius(3)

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
                    SensoryFeedbackService.shared.performControlHapticIfEnabled(.alignment)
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
                }
            ))
        ]
        return entries
    }
}

public struct TodoDrawerView: View {
    public let state: TodoPluginState
    public let store: PurahWorkspaceStore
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
            if state.todos.isEmpty {
                VStack(spacing: 8) {
                    Spacer()
                    Image(systemName: remindersConnected ? "checkmark.circle.badge.questionmark" : "bell.slash")
                        .font(.system(size: 26))
                        .foregroundColor(tokens.hudSecondaryInk.opacity(0.55))

                    if remindersConnected {
                        Text("todo.empty.title".localized)
                            .font(tokens.bodyFont(size: 12, weight: .medium))
                            .foregroundColor(tokens.hudPrimaryInk)

                        Text("todo.empty.subtitle".localized)
                            .font(.system(size: 10))
                            .foregroundColor(tokens.hudSecondaryInk)
                    } else {
                        // "Nothing to do" and "Purah cannot see your reminders"
                        // looked identical here. The second is something the
                        // person can fix in one click, so it gets its own face.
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
                    }
                    Spacer()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let activeItem = state.todos.first(where: { $0.id == store.activeDrawerItemId }) {
                // Single item stepped drawer mode
                todoCard(todo: activeItem)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 6)
            } else {
                let visibleTodos = state.todos.filter {
                    $0.isCompleted == state.showsCompleted && !excludeIDs.contains($0.id)
                }
                PurahScrollableBody {
                    if visibleTodos.isEmpty {
                        Text(state.showsCompleted ? "todo.empty.completed".localized : "todo.empty.title".localized)
                            .font(tokens.bodyFont(size: 9.5))
                            .foregroundColor(tokens.hudSecondaryInk.opacity(0.7))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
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
                    .padding(.vertical, 6)
                }
            }
        }
        .task {
            await state.syncReminders(into: store)
        }
    }

    @ViewBuilder
    private func todoCard(todo: TodoItem) -> some View {
        TodoOverviewRow(todo: todo, state: state, store: store)
    }

    @ViewBuilder
    private func dueDateMenuItems(for todoId: String) -> some View {
        Button("todo.due.today18".localized) {
            let target = TodoPluginState.dueTodayAt18()
            state.setDueDate(id: todoId, date: target)
            if let idx = store._todos.firstIndex(where: { $0.id == todoId }) {
                store._todos[idx].dueDate = target
            }
            SensoryFeedbackService.shared.performControlHapticIfEnabled(.alignment)
        }
        Button("todo.due.tomorrow09".localized) {
            let target = TodoPluginState.dueTomorrowAt09()
            state.setDueDate(id: todoId, date: target)
            if let idx = store._todos.firstIndex(where: { $0.id == todoId }) {
                store._todos[idx].dueDate = target
            }
            SensoryFeedbackService.shared.performControlHapticIfEnabled(.alignment)
        }
        Divider()
        Button("todo.due.clear".localized) {
            state.setDueDate(id: todoId, date: nil)
            if let idx = store._todos.firstIndex(where: { $0.id == todoId }) {
                store._todos[idx].dueDate = nil
            }
            SensoryFeedbackService.shared.performControlHapticIfEnabled(.levelChange)
        }
    }
}
