import SwiftUI
import AppKit
import PurahCore
import UniformTypeIdentifiers

public struct TodoPlugin: PurahPodPlugin {
    public nonisolated let manifest = PurahPluginManifest(
        id: "todo",
        displayName: "Todos",
        systemIcon: "checklist",
        author: "Project Purah",
        version: "0.1.0",
        description: "System reminders synchronization and quick task tracking",
        defaultEdge: .right,
        preferredZone: .goldenAction,
        ergonomicWeight: 40.0,
        minLengthRatio: 0.15,
        defaultColorHex: "#30D158",
        permissions: [.reminders]
    )

    public let state: TodoPluginState

    public init(state: TodoPluginState = TodoPluginState()) {
        self.state = state
    }

    public func railBarDescriptor(context: PurahPluginContext) -> PurahRailBarDescriptor {
        .solid(color: context.accentColor, hasContent: true)
    }

    public func makeDrawerView(context: PurahPluginContext) -> AnyView {
        AnyView(TodoDrawerView(state: state, store: context.store))
    }

    public func makeSettingsView(store: PurahWorkspaceStore) -> AnyView? {
        AnyView(TodoPluginSettingsView(state: state, store: store))
    }

    public func headerTrailingItems(context: PurahPluginContext) -> [PurahHeaderTrailingItem] {
        let hasActiveFilter = !state.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return [
            PurahHeaderTrailingItem.button(
                id: "toggleAdd",
                systemIcon: "plus",
                help: "todo.add.placeholder".localized,
                isActive: state.isQuickAddExpanded
            ),
            PurahHeaderTrailingItem.button(
                id: "toggleFilter",
                systemIcon: "magnifyingglass",
                help: "todo.search.placeholder".localized,
                isActive: state.isFilterExpanded || hasActiveFilter
            ),
            PurahHeaderTrailingItem.button(
                id: "open",
                systemIcon: "circle",
                help: "todo.tab.open".localized,
                isActive: !state.showsCompleted
            ),
            PurahHeaderTrailingItem.button(
                id: "completed",
                systemIcon: state.showsCompleted ? "checkmark.circle.fill" : "checkmark.circle",
                help: "todo.tab.done".localized,
                isActive: state.showsCompleted
            )
        ]
    }

    public func onHeaderAction(actionId: String, context: PurahPluginContext) {
        switch actionId {
        case "toggleAdd":
            withAnimation(PurahMotionPolicy.surface) {
                state.isQuickAddExpanded.toggle()
                if state.isQuickAddExpanded {
                    state.showsCompleted = false
                    state.quickAddFocusTrigger &+= 1
                }
            }
            context.performHaptic(.alignment)
        case "toggleFilter":
            withAnimation(PurahMotionPolicy.surface) {
                state.isFilterExpanded.toggle()
                if state.isFilterExpanded {
                    state.filterFocusTrigger &+= 1
                }
            }
            context.performHaptic(.alignment)
        case "open":
            withAnimation(PurahMotionPolicy.tabSwitch) {
                state.showsCompleted = false
            }
        case "completed":
            withAnimation(PurahMotionPolicy.tabSwitch) {
                state.showsCompleted = true
            }
        default:
            break
        }
    }

    public func onMount(store: PurahWorkspaceStore) {
        state.mount(store: store)
        store.todoMaxRailTasks = state.maxRailTodos
    }

    public func onUnmount(store: PurahWorkspaceStore) {
        state.unmount(store: store)
    }

    public func adaptiveDrawerWidth(store: PurahWorkspaceStore) -> CGFloat? {
        340.0
    }

    public func drawerWidthBounds(store: PurahWorkspaceStore) -> PurahDrawerWidthBounds? {
        PurahDrawerWidthBounds(minimum: 280.0, maximum: 460.0)
    }

    public var supportedDrawerModes: Set<PurahDrawerMode> { [.composite, .stepped] }

    public var decomposedPolicy: PurahDecomposedPolicy {
        PurahDecomposedPolicy(
            maxRailItems: state.maxRailTodos,
            // Must carry the expanded TodoItemDrawerView's minimum readable
            // height: the drawer is exactly chip-height (co-planar rule).
            minChipHeight: 48.0,
            maxChipHeight: 185.0,
            spacing: 2.5,
            overflowStrategy: .smartFold
        )
    }

    public func decomposedPolicy(store: PurahWorkspaceStore) -> PurahDecomposedPolicy {
        decomposedPolicy
    }

    public func minimumDrawerHeight(store: PurahWorkspaceStore) -> CGFloat {
        // The floor is the TALLER of the two modes: the composite drawer's
        // minimum, or the decomposed rail (chip min-height × on-rail count +
        // spacing). The on-rail count is the incomplete todos actually shown,
        // clamped to the rail capacity — completed ones occupy no slot.
        let compositeMinimum: CGFloat = 130.0
        guard isDecomposed(store: store), !state.incompleteTodos.isEmpty else {
            return compositeMinimum
        }
        let decomposedMinimum = decomposedPolicy.calculateMinimumHeight(
            activeCount: state.incompleteTodos.count
        )
        return max(compositeMinimum, decomposedMinimum)
    }

    public func preferredDrawerHeight(store: PurahWorkspaceStore) -> CGFloat {
        max(minimumDrawerHeight(store: store), 250.0)
    }

    public var handoffTargets: [PurahHandoffTarget] {
        [
            PurahHandoffTarget(
                id: "new_todo",
                title: "handoff.target.new_todo".localized,
                systemImage: "checklist",
                acceptedKinds: [.text, .url],
                autoExpandDrawer: true
            )
        ]
    }

    public func receiveHandoff(
        _ payload: PurahHandoffPayload,
        targetId: String,
        context: PurahPluginContext
    ) -> Bool {
        guard targetId == "new_todo", let raw = payload.displayText else { return false }
        let firstLine = raw
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first(where: { !$0.isEmpty }) ?? raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !firstLine.isEmpty else { return false }
        let clipped = String(firstLine.prefix(240))
        state.addTodo(title: clipped, persistToReminders: true, store: context.store)
        let summary = clipped.count > 44 ? "\(clipped.prefix(44))…" : clipped
        context.showToast("\("handoff.target.new_todo".localized): \(summary)", "checklist")
        return true
    }

    // MARK: - Open Plugin <-> AI Capability Bridge

    public func provideAIContext(store: PurahWorkspaceStore) -> PurahAIContextContribution? {
        let openTodos = state.incompleteTodos
        let lines = openTodos.prefix(10).map { todo in
            if let due = todo.dueDate {
                return "\(todo.title) due \(due.formatted(date: .abbreviated, time: .shortened)) [\(todo.listTitle)]"
            }
            return "\(todo.title) [\(todo.listTitle)]"
        }
        guard !lines.isEmpty else { return nil }
        return PurahAIContextContribution(
            podId: manifest.id,
            displayTitle: "Reminders, still open",
            summary: "\(openTodos.count) open reminder(s)",
            items: Array(lines)
        )
    }

    public func declaredAIActions() -> [PurahAIActionDescriptor] {
        [
            PurahAIActionDescriptor(
                actionId: "create_task",
                podId: manifest.id,
                title: "Create Reminder",
                description: "Add a new task or reminder to Todos",
                parameters: [
                    PurahAIActionParameter(name: "title", type: "string", description: "Task title", required: true),
                    PurahAIActionParameter(name: "due", type: "string", description: "Optional ISO-8601 due date", required: false),
                    PurahAIActionParameter(name: "notes", type: "string", description: "Optional task notes", required: false),
                    PurahAIActionParameter(name: "list", type: "string", description: "Optional reminder list name", required: false)
                ],
                parametersHint: "title (required), due (ISO-8601 optional), notes (optional), list (optional)",
                requiresApproval: true
            ),
            PurahAIActionDescriptor(
                actionId: "complete_task",
                podId: manifest.id,
                title: "Complete Reminder",
                description: "Mark an open task or reminder as completed",
                parameters: [
                    PurahAIActionParameter(name: "title", type: "string", description: "Title of the open task", required: true)
                ],
                parametersHint: "title (required)",
                requiresApproval: true
            ),
            PurahAIActionDescriptor(
                actionId: "reschedule_task",
                podId: manifest.id,
                title: "Reschedule Reminder",
                description: "Update the due date of an open task or reminder",
                parameters: [
                    PurahAIActionParameter(name: "task_id", type: "string", description: "Optional task identifier", required: false),
                    PurahAIActionParameter(name: "title", type: "string", description: "Title of the task", required: false),
                    PurahAIActionParameter(name: "due_date", type: "string", description: "New ISO-8601 due date", required: true)
                ],
                parametersHint: "task_id or title, due_date (ISO-8601 required)",
                requiresApproval: true
            )
        ]
    }

    public func executeAIAction(
        actionId: String,
        parameters: [String: String],
        store: PurahWorkspaceStore
    ) -> PurahAIActionExecutionResult {
        switch actionId {
        case "create_task":
            let title = parameters["title"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !title.isEmpty else {
                return .failure("Task requires a title.")
            }
            let dueRaw = parameters["due"] ?? parameters["start"]
            let dueDate = dueRaw.flatMap { try? AIActionDraftParser.parseDate($0) }
            let notes = parameters["notes"]
            let list = parameters["list"] ?? parameters["container"]

            if PurahWorkspaceStore.isTestingEnvironment {
                let item = TodoItem(
                    id: TodoItem.localIdPrefix + UUID().uuidString,
                    title: title,
                    listTitle: list ?? "Reminders",
                    dueDate: dueDate,
                    isCompleted: false
                )
                state.add(todo: item, store: store)
                return .success("Added task \"\(title)\".")
            }

            do {
                try SystemRemindersSyncService.shared.createReminder(
                    title: title,
                    dueDate: dueDate,
                    notes: notes,
                    listTitle: list
                )
                return .success("Added task \"\(title)\".")
            } catch {
                return .failure(error.localizedDescription)
            }

        case "complete_task":
            let title = parameters["title"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !title.isEmpty else {
                return .failure("Specify which task to complete.")
            }
            guard let target = state.incompleteTodos.first(where: {
                $0.title.localizedCaseInsensitiveCompare(title) == .orderedSame
            }) ?? state.incompleteTodos.first(where: {
                $0.title.localizedCaseInsensitiveContains(title)
            }) else {
                return .failure("No open task matching \"\(title)\".")
            }
            if let idx = state.todos.firstIndex(where: { $0.id == target.id }) {
                state.todos[idx].isCompleted = true
                state.save()
            }
            if !PurahWorkspaceStore.isTestingEnvironment {
                Task { @MainActor in
                    await state.toggleCompletion(id: target.id, store: store)
                }
            }
            return .success("Completed task \"\(target.title)\".")

        case "reschedule_task":
            let dueRaw = parameters["due_date"] ?? parameters["due"] ?? parameters["start"] ?? ""
            guard !dueRaw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  let newDueDate = try? AIActionDraftParser.parseDate(dueRaw) else {
                return .failure("Task reschedule requires a valid ISO-8601 due_date.")
            }
            let requestedId = (parameters["task_id"] ?? parameters["taskId"] ?? parameters["id"] ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let requestedTitle = (parameters["title"] ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !requestedId.isEmpty || !requestedTitle.isEmpty else {
                return .failure("Specify a task_id or title to reschedule.")
            }

            let allCandidates = effectiveTodos(store: store)
            let openCandidates = allCandidates.filter { !$0.isCompleted }
            let searchPool = openCandidates.isEmpty ? allCandidates : openCandidates
            let matched: TodoItem? = {
                if !requestedId.isEmpty {
                    let base = SystemRemindersSyncService.baseIdentifier(from: requestedId)
                    if let byId = allCandidates.first(where: {
                        $0.id == requestedId || SystemRemindersSyncService.baseIdentifier(from: $0.id) == base
                    }) {
                        return byId
                    }
                }
                if !requestedTitle.isEmpty {
                    return searchPool.first(where: {
                        $0.title.localizedCaseInsensitiveCompare(requestedTitle) == .orderedSame
                    }) ?? searchPool.first(where: {
                        $0.title.localizedCaseInsensitiveContains(requestedTitle)
                    }) ?? allCandidates.first(where: {
                        $0.title.localizedCaseInsensitiveCompare(requestedTitle) == .orderedSame
                    })
                }
                return nil
            }()

            guard let target = matched else {
                let label = requestedTitle.isEmpty ? requestedId : requestedTitle
                return .failure("No task matching \"\(label)\".")
            }

            if state.remindersService.isAuthorized && !target.id.hasPrefix(TodoItem.localIdPrefix) {
                let updated = state.remindersService.updateReminderDueDate(id: target.id, dueDate: newDueDate)
                guard updated else {
                    return .failure("Could not update due date for \"\(target.title)\".")
                }
            } else if !state.remindersService.isAuthorized && !PurahWorkspaceStore.isTestingEnvironment && !target.id.hasPrefix(TodoItem.localIdPrefix) {
                return .failure(AIActionWriteError.accessDenied.localizedDescription)
            }

            if let idx = state.todos.firstIndex(where: { $0.id == target.id }) {
                state.todos[idx].dueDate = newDueDate
                state.save()
            }
            if let sIdx = store._todos.firstIndex(where: { $0.id == target.id }) {
                store._todos[sIdx].dueDate = newDueDate
            }
            return .success("Rescheduled task \"\(target.title)\".")

        default:
            return .failure("Unknown Todos action '\(actionId)'.")
        }
    }

    private func effectiveTodos(store: PurahWorkspaceStore) -> [TodoItem] {
        var combined = state.todos
        for t in store._todos {
            if !combined.contains(where: { $0.id == t.id }) {
                combined.append(t)
            }
        }
        return combined
    }

    public func hasPinnedChild(store: PurahWorkspaceStore) -> Bool {
        if store.isItemPinned(id: "todo_more_items") { return true }
        return effectiveTodos(store: store).contains { store.isItemPinned(id: $0.id) }
    }

    public func ownsSubItemId(_ itemId: String, store: PurahWorkspaceStore) -> Bool {
        if itemId == "todo_more_items" { return true }
        return effectiveTodos(store: store).contains { $0.id == itemId }
    }

    public var isDecomposed: Bool {
        state.storage.string(forKey: "isDecomposed") != nil
            ? state.storage.bool(forKey: "isDecomposed")
            : false
    }

    public func isDecomposed(store: PurahWorkspaceStore) -> Bool {
        if store.isInSharedMajorPod(podId: manifest.id) { return false }
        return isDecomposed
    }

    public func setDecomposed(_ decomposed: Bool, store: PurahWorkspaceStore) {
        state.storage.set(decomposed, forKey: "isDecomposed")
    }

    public var subItemCount: Int {
        let todos = !state.todos.isEmpty ? state.todos : []
        return min(todos.count, state.maxRailTodos)
    }

    public var subItemTitles: [String] {
        let todos = !state.todos.isEmpty ? state.todos : []
        return Array(todos.prefix(state.maxRailTodos)).map(\.title)
    }

    public func subItemCount(store: PurahWorkspaceStore) -> Int {
        // FULL count — the container/monitor need the true overflow signal
        // (count > capacity) to place the "+N" chip. Never pre-truncate here.
        guard isDecomposed(store: store) else { return 0 }
        return effectiveTodos(store: store).count
    }

    public func subItemId(at index: Int, store: PurahWorkspaceStore) -> String? {
        // Plain mapping: the monitor injects the "+N" chip id itself when the
        // hovered slot is the smart-fold slot (see EdgeMouseMonitor).
        let todos = effectiveTodos(store: store)
        guard todos.indices.contains(index) else { return nil }
        return todos[index].id
    }

    public func subItemTitle(at index: Int, store: PurahWorkspaceStore) -> String? {
        let todos = effectiveTodos(store: store)
        guard todos.indices.contains(index) else { return nil }
        return todos[index].title
    }

    public static func urgencyPresentation(for todo: TodoItem, now: Date = Date()) -> (tintColorHex: String?, badge: String?) {
        var resolvedHex = todo.listColorHex
        var resolvedBadge: String? = nil
        if !todo.isCompleted, let due = todo.dueDate {
            if due < now {
                resolvedHex = "#FF453A"
                resolvedBadge = "OVERDUE"
            } else if Calendar.current.isDateInToday(due) {
                resolvedHex = "#FF9F0A"
                resolvedBadge = "TODAY"
            }
        }
        return (resolvedHex, resolvedBadge)
    }

    public func steppedItems(context: PurahPluginContext) -> [PurahPluginSubItem] {
        // Full list — the stepped container folds to the rail capacity and
        // appends the "+N" chip. Truncating here would swallow the overflow
        // and the "+N" chip would never appear.
        let items = effectiveTodos(store: context.store)
        let now = Date()
        return items.map { todo in
            let urgency = Self.urgencyPresentation(for: todo, now: now)
            return PurahPluginSubItem(
                id: todo.id,
                title: todo.title,
                subtitle: todo.listTitle,
                systemIcon: "checklist",
                badge: urgency.badge,
                state: todo.isCompleted ? .inactive : .normal,
                gaugeRatio: nil,
                gaugeStyle: .none,
                tintColorHex: urgency.tintColorHex,
                isPinned: context.isItemPinned(todo.id)
            )
        }
    }

    /// "+N" overview content: everything not already rendered as a rail chip,
    /// split at the completed boundary. The host supplies the shared shell.
    public func makeOverviewDrawerContent(context: PurahPluginContext) -> AnyView? {
        let railIDs = context.visibleSubItemIds
        let overflow = effectiveTodos(store: context.store)
            .filter { !railIDs.contains($0.id) }
        let incomplete = overflow.filter { !$0.isCompleted }
        let completed = overflow.filter { $0.isCompleted }
        return AnyView(
            PurahOverviewList(
                showsHeader: false,
                icon: "checklist",
                title: "todo.overview.title".localized,
                count: overflow.count,
                accent: context.accentColor,
                showsBoundary: !completed.isEmpty && !incomplete.isEmpty,
                boundaryTitle: "todo.overview.completed".localized,
                boundaryColor: context.accentColor,
                primary: {
                    ForEach(incomplete) { todo in
                        TodoOverviewRow(todo: todo, state: state, store: context.store)
                    }
                },
                secondary: {
                    ForEach(completed) { todo in
                        TodoOverviewRow(todo: todo, state: state, store: context.store)
                            .transition(.opacity)
                    }
                },
                footerCaption: "todo.reminders".localized,
                actionIcon: "arrow.up.forward.app",
                actionTitle: "todo.overview.openApp".localized,
                onAction: {
                    if let url = URL(string: "x-apple-reminderkit://") {
                        NSWorkspace.shared.open(url)
                    }
                }
            )
        )
    }

    public func onRailBarTap(subItemId: String?, context: PurahPluginContext) {
        if let id = subItemId {
            context.performHaptic(.levelChange)
            Task {
                await state.toggleCompletion(id: id, store: context.store)
            }
        } else {
            context.requestExpand()
        }
    }

    public func makeSteppedDrawerView(subItemId: String, context: PurahPluginContext) -> AnyView? {
        let todos = effectiveTodos(store: context.store)
        guard let todo = todos.first(where: { $0.id == subItemId }) else { return nil }
        let isPinned = context.isItemPinned(subItemId)
        let state: ItemDrawerState = (context.isExpanded || isPinned) ? .expandedDrawer : .dockedFlush
        return AnyView(
            TodoItemDrawerView(
                todo: todo,
                edge: context.edge,
                state: state,
                isPinned: isPinned,
                height: context.slotHeight,
                store: context.store,
                onTogglePin: {
                    withAnimation(PurahMotionPolicy.pin) {
                        context.togglePin(subItemId)
                    }
                }
            )
        )
    }
}

// MARK: - Plugin Settings Views


public struct TodoPluginSettingsView: View {
    public let state: TodoPluginState
    public let store: PurahWorkspaceStore
    @Environment(\.colorScheme) private var colorScheme

    private var palette: ThemePalette {
        ThemeManager.shared.palette
    }

    private var tokens: PurahSurfaceTokens { PurahSurfaceTokens(colorScheme: colorScheme) }

    public init(state: TodoPluginState, store: PurahWorkspaceStore = PurahWorkspaceStore()) {
        self.state = state
        self.store = store
    }

    public init(store: PurahWorkspaceStore) {
        let pluginState = (PluginRegistry.shared.plugin(for: "todo") as? TodoPlugin)?.state ?? TodoPluginState()
        self.init(state: pluginState, store: store)
    }

    public var body: some View {
        let cardRadius = CGFloat(tokens.geometry.cardRadius)
        let controlRadius = CGFloat(tokens.geometry.controlRadius)

        VStack(alignment: .leading, spacing: 14) {
            // Card 1: Reminders Scope & Rail Capacity
            PurahPluginSettingsCard(
                title: "Reminders Scope & Rail Capacity",
                subtitle: "Manage reminder filters, rail density, and background sync",
                icon: "checklist",
                iconColor: tokens.primaryAccent
            ) {
                VStack(alignment: .leading, spacing: 12) {
                    // Reminders Scope Selector
                    PurahSettingPillPickerRow(
                        title: "todo.scope".localized,
                        badgeText: state.scope.title,
                        options: Array(RemindersScope.allCases),
                        selection: Binding(
                            get: { state.scope },
                            set: { scope in
                                state.scope = scope
                                state.save()
                                store.remindersScope = scope
                                Task {
                                    await state.syncReminders(into: store)
                                }
                            }
                        ),
                        titleForOption: \.title
                    )

                    let isStacked = store.isInSharedMajorPod(podId: "todo")

                    // Max Visible Tasks Slider
                    PurahThemedSliderRow(
                        title: "todo.maxVisibleTasks".localized,
                        subtitle: "todo.maxVisibleTasks.desc".localized,
                        value: Binding(
                            get: { Double(state.maxRailTodos) },
                            set: {
                                state.maxRailTodos = Int($0)
                                state.save()
                                store.todoMaxRailTasks = Int($0)
                                store.savePersistentState()
                                store.invalidateLayoutCache()
                                store.onWindowsRebuildNeeded?()
                            }
                        ),
                        range: 2.0...10.0,
                        step: 1.0,
                        valueBadgeText: String(format: "todo.taskCount".localized, state.maxRailTodos)
                    )
                    .padding(10)
                    .purahRecessedWell(cornerRadius: cardRadius)
                    .disabled(isStacked)
                    .opacity(isStacked ? 0.55 : 1.0)

                    // Footer bar
                    HStack(spacing: 8) {
                        let pendingCount = state.todos.filter { !$0.isCompleted }.count
                        HStack(spacing: 5) {
                            Image(systemName: "clock.badge.checkmark")
                                .font(.system(size: 10))
                                .foregroundColor(tokens.hudSecondaryInk)
                            Text(String(format: "todo.pendingTasks".localized, pendingCount))
                                .font(tokens.monoFont(size: 10, weight: .semibold))
                                .foregroundColor(tokens.hudPrimaryInk)
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(
                            RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                                .fill(tokens.controlFill)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                                .strokeBorder(tokens.cardBorder, lineWidth: tokens.geometry.borderWidth)
                        )

                        Spacer()

                        Button {
                            Task {
                                await state.syncReminders(into: store)
                            }
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "arrow.triangle.2.circlepath")
                                    .font(.system(size: 10, weight: .semibold))
                                Text("todo.syncReminders".localized)
                                    .font(tokens.bodyFont(size: 10, weight: .semibold))
                            }
                            .foregroundColor(tokens.primaryAccent.adaptiveInk(for: colorScheme))
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4.5)
                        }
                        .buttonStyle(TactileKeycapButtonStyle(
                            cornerRadius: controlRadius,
                            fillColor: tokens.primaryAccent.opacity(0.12),
                            borderColor: tokens.primaryAccent.opacity(0.35)
                        ))
                        .help("todo.syncRemindersHelp".localized)
                        .accessibilityLabel("todo.syncReminders".localized)
                    }
                }
            }
        }
    }
}
