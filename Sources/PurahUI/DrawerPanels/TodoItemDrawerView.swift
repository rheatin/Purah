// Sources/PurahUI/DrawerPanels/TodoItemDrawerView.swift
import SwiftUI
import AppKit
import PurahCore

public struct TodoItemDrawerView: View {
    public let todo: TodoItem
    public let edge: MountEdge
    public let state: ItemDrawerState
    public let isPinned: Bool
    public let height: CGFloat
    public let store: PurahWorkspaceStore
    public let onTogglePin: () -> Void
    @State private var draftTitle: String
    @FocusState private var isTitleFocused: Bool
    @Environment(\.colorScheme) private var colorScheme

    private var palette: ThemePalette {
        ThemeManager.shared.palette
    }

    private var tokens: PurahSurfaceTokens {
        PurahSurfaceTokens(colorScheme: colorScheme)
    }

    private var podColor: Color {
        palette.podInkColor(for: "todo", store: store, colorScheme: colorScheme)
    }

    public init(
        todo: TodoItem,
        edge: MountEdge,
        state: ItemDrawerState,
        isPinned: Bool,
        height: CGFloat,
        store: PurahWorkspaceStore,
        onTogglePin: @escaping () -> Void
    ) {
        self.todo = todo
        self.edge = edge
        self.state = state
        self.isPinned = isPinned
        self.height = height
        self.store = store
        self.onTogglePin = onTogglePin
        self._draftTitle = State(initialValue: todo.title)
    }

    public var body: some View {
        let isDone = todo.isCompleted
        let isExpanded = (state == .expandedDrawer)
        let cardH = isExpanded ? max(height, 48.0) : max(height, 6.0)
        let urgency = TodoPlugin.urgencyPresentation(for: todo)
        // Same factor the host row uses, so a tall task chip's type grows with
        // the pod instead of leaving a small row floating in a big card.
        let scale = PurahSteppedCardMetrics.rowScale(cardHeight: cardH)
        let listColor: Color = {
            if let hex = urgency.tintColorHex {
                return Color(hex: hex)
            }
            return podColor
        }()

        ZStack(alignment: edge == .right ? .trailing : .leading) {
            Color.clear
                .frame(width: CGFloat(store.railBarWidth), height: cardH)

            if isExpanded {
                expandedCard(isDone: isDone, cardH: cardH, listColor: listColor, scale: scale)
                    .transition(.move(edge: edge == .right ? .trailing : .leading))
            }
        }
        .frame(height: cardH)
        .animation(isExpanded ? PurahMotionPolicy.drawerEntrance : PurahMotionPolicy.drawerExit, value: isExpanded)
    }

    @ViewBuilder
    private func expandedCard(isDone: Bool, cardH: CGFloat, listColor: Color, scale: CGFloat) -> some View {
        HStack(spacing: 8) {
            Button {
                Task {
                    if let plugin = PluginRegistry.shared.plugin(for: "todo") as? TodoPlugin {
                        await plugin.state.toggleCompletion(id: todo.id, store: store)
                    } else {
                        await SystemRemindersSyncService.shared.toggleCompletion(id: todo.id, into: store)
                    }
                }
            } label: {
                ZStack {
                    Circle()
                        .fill(podColor.opacity(isDone ? 0.12 : 0.16))
                    Circle()
                        .strokeBorder(podColor.opacity(isDone ? 0.26 : 0.55), lineWidth: 1)
                    Image(systemName: "checkmark")
                        .font(.system(size: 8 * scale, weight: .black))
                        .foregroundColor(podColor)
                        .opacity(isDone ? 1 : 0)
                }
                .frame(width: 18 * scale, height: 18 * scale)
            }
            .buttonStyle(.plain)
            .help("todo.toggleDone".localized)
            .accessibilityLabel("todo.toggleDone".localized)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    TextField("", text: $draftTitle)
                        .textFieldStyle(.plain)
                        .focused($isTitleFocused)
                        .strikethrough(isDone)
                        .foregroundColor(tokens.hudPrimaryInk.opacity(isDone ? 0.45 : 1.0))
                        .font(tokens.bodyFont(size: 11 * scale, weight: .semibold))
                        .opticalTracking(size: 11 * scale)
                        .lineLimit(cardH >= 96 ? 2 : 1)
                        .onSubmit {
                            commitSteppedTitleEdit()
                        }
                        .onExitCommand {
                            draftTitle = todo.title
                            isTitleFocused = false
                        }
                        .onChange(of: isTitleFocused) { _, focused in
                            if !focused {
                                commitSteppedTitleEdit()
                            }
                        }
                        .onChange(of: todo.title) { _, newTitle in
                            if !isTitleFocused {
                                draftTitle = newTitle
                            }
                        }

                    if !isDone, let status = statusPresentation() {
                        Text(status.text)
                            .font(tokens.bodyFont(size: 7.5 * scale, weight: .heavy))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1.5)
                            .background(Capsule(style: .continuous).fill(status.color))
                            .foregroundColor(status.color.highContrastInk)
                            .fixedSize()
                            .layoutPriority(2)
                    }
                }

                if cardH >= 68 {
                    HStack(spacing: 5) {
                        HStack(spacing: 3) {
                            Circle()
                                .fill(listColor.opacity(isDone ? 0.35 : 1.0))
                                .frame(width: 4, height: 4)
                            Text(todo.listTitle)
                                .font(tokens.bodyFont(size: 8.5, weight: .semibold))
                                .lineLimit(1)
                        }
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1.5)
                        .background(listColor.opacity(isDone ? 0.08 : 0.14))
                        .foregroundColor(listColor.opacity(isDone ? 0.45 : 1.0))
                        .clipShape(RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.controlRadius), style: .continuous))

                        if let recurrence = todo.recurrence {
                            HStack(spacing: 2.5) {
                                Image(systemName: "arrow.trianglehead.2.clockwise.rotate.90")
                                    .font(.system(size: 7.5, weight: .bold))
                                Text(recurrence.badgeText)
                                    .font(tokens.monoFont(size: 8, weight: .semibold))
                            }
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1.5)
                            .background(tokens.controlFill)
                            .foregroundColor(tokens.hudSecondaryInk)
                            .clipShape(RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.controlRadius), style: .continuous))
                        }

                        HStack(spacing: 3) {
                            Image(systemName: todo.dueDate == nil ? "calendar" : "clock")
                                .font(.system(size: 7.5, weight: .semibold))
                            if let due = todo.dueDate {
                                Text(dueLabel(for: due))
                                    .lineLimit(1)
                            } else {
                                Text("todo.noDueDate".localized)
                                    .lineLimit(1)
                            }
                        }
                        .font(tokens.monoFont(size: 8, weight: .regular))
                        .foregroundColor(tokens.hudSecondaryInk.opacity(isDone ? 0.45 : 0.85))
                    }
                } else {
                    HStack(spacing: 4) {
                        Image(systemName: todo.dueDate == nil ? "calendar" : "clock")
                            .font(.system(size: 7.5 * scale, weight: .semibold))

                        if let due = todo.dueDate {
                            Text(dueLabel(for: due))
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                                .layoutPriority(1)
                        } else {
                            Text("todo.noDueDate".localized)
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                        }

                        Text("·")
                            .opacity(0.55)

                        Circle()
                            .fill(listColor.opacity(isDone ? 0.35 : 0.9))
                            .frame(width: 4 * scale, height: 4 * scale)

                        Text(todo.listTitle)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                    .font(tokens.monoFont(size: 9 * scale, weight: .regular))
                    .foregroundColor(tokens.hudSecondaryInk.opacity(isDone ? 0.45 : 0.82))
                }
            }
            // The text column claims its width before the spacer and the tools
            // plate do; without it the list name truncated at "Remi…" with
            // empty card space beside it.
            .layoutPriority(1)

            Spacer(minLength: 4)

            pinButton
        }
        .padding(.leading, edge == .left ? 12 : 22)
        .padding(.trailing, edge == .left ? 22 : 12)
        .padding(.vertical, 6)
        // The pod id is passed so the plugin's declared adaptive width (340pt)
        // applies; resolving from the title alone fell back to ~280pt and cut
        // the list name off.
        .frame(width: store.effectiveDrawerWidth(for: todo.title, baseWidth: 280.0, podId: "todo"), height: cardH)
        .liquidDrawerBackground(shape: drawerShape, accentColor: listColor.opacity(isDone ? 0.35 : 1.0))
        .purahContextMenu(contextMenuEntries, store: store)
    }

    private var contextMenuEntries: [PurahDropdownEntry] {
        var entries: [PurahDropdownEntry] = [
            .item(PurahDropdownItem(
                id: "todo-due-today",
                title: "todo.due.today18".localized,
                showsCheckmark: false,
                action: {
                    let target = TodoPluginState.dueTodayAt18()
                    (PluginRegistry.shared.plugin(for: "todo") as? TodoPlugin)?.state.setDueDate(id: todo.id, date: target)
                    if let idx = store._todos.firstIndex(where: { $0.id == todo.id }) {
                        store._todos[idx].dueDate = target
                    }
                    SensoryFeedbackService.shared.performControlHapticIfEnabled(.alignment)
                }
            )),
            .item(PurahDropdownItem(
                id: "todo-due-tomorrow",
                title: "todo.due.tomorrow09".localized,
                showsCheckmark: false,
                action: {
                    let target = TodoPluginState.dueTomorrowAt09()
                    (PluginRegistry.shared.plugin(for: "todo") as? TodoPlugin)?.state.setDueDate(id: todo.id, date: target)
                    if let idx = store._todos.firstIndex(where: { $0.id == todo.id }) {
                        store._todos[idx].dueDate = target
                    }
                    SensoryFeedbackService.shared.performControlHapticIfEnabled(.alignment)
                }
            )),
            .item(PurahDropdownItem(
                id: "todo-due-clear",
                title: "todo.due.clear".localized,
                showsCheckmark: false,
                action: {
                    (PluginRegistry.shared.plugin(for: "todo") as? TodoPlugin)?.state.setDueDate(id: todo.id, date: nil)
                    if let idx = store._todos.firstIndex(where: { $0.id == todo.id }) {
                        store._todos[idx].dueDate = nil
                    }
                    SensoryFeedbackService.shared.performControlHapticIfEnabled(.levelChange)
                }
            )),
            .separator("todo-repeat-group")
        ]

        var recurrenceEntries: [PurahDropdownEntry] = [
            .item(PurahDropdownItem(
                id: "todo-repeat-none",
                title: "todo.repeat.none".localized,
                isSelected: todo.recurrence == nil,
                showsCheckmark: true,
                action: { applyRecurrence(nil) }
            )),
            .separator("todo-repeat-frequencies")
        ]
        recurrenceEntries.append(contentsOf: RecurrenceFrequency.allCases.map { frequency in
            .item(PurahDropdownItem(
                id: "todo-repeat-\(frequency.rawValue)",
                title: frequency.displayName,
                isSelected: todo.recurrence?.frequency == frequency,
                showsCheckmark: true,
                action: { applyRecurrence(TodoRecurrence(frequency: frequency)) }
            ))
        })
        entries.append(.item(PurahDropdownItem(
            id: "todo-repeat",
            title: todo.recurrence?.badgeText ?? "todo.repeat.title".localized,
            systemImage: "arrow.trianglehead.2.clockwise.rotate.90",
            children: recurrenceEntries
        )))

        if let sendTo = PurahHandoffRouter.sendToSubmenuEntry(
            for: .text(todo.title, sourcePluginId: "todo"),
            store: store
        ) {
            entries.append(.separator("todo-handoff-group"))
            entries.append(sendTo)
        }

        entries.append(.separator("todo-utility-group"))
        entries.append(.item(PurahDropdownItem(
            id: "todo-stepped-copy",
            title: "ai.action.copy".localized,
            systemImage: "doc.on.doc",
            showsCheckmark: false,
            action: {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(todo.title, forType: .string)
                store.onToast?("handoff.copiedToClipboard".localized, "doc.on.doc")
            }
        )))
        entries.append(.item(PurahDropdownItem(
            id: "todo-stepped-delete",
            title: "todo.delete".localized,
            systemImage: "trash",
            isDestructive: true,
            showsCheckmark: false,
            action: {
                if let plugin = PluginRegistry.shared.plugin(for: "todo") as? TodoPlugin {
                    plugin.state.removeTodo(id: todo.id, store: store)
                } else {
                    store._todos.removeAll { $0.id == todo.id }
                }
            }
        )))

        entries.append(.separator("todo-configure-group"))
        entries.append(.item(PurahDropdownItem(
            id: "todo-configure",
            title: String(format: "contextMenu.configure".localized, "pod.todo".localized),
            systemImage: "gearshape",
            showsCheckmark: false,
            action: { store.openPluginSettings(id: "todo") }
        )))
        return entries
    }

    private func statusPresentation() -> (text: String, color: Color)? {
        switch TodoPlugin.urgencyPresentation(for: todo).badge {
        case "OVERDUE":
            return ("todo.status.overdue".localized, tokens.dangerAccent)
        case "TODAY":
            return ("todo.status.today".localized, tokens.warningAccent)
        default:
            return nil
        }
    }

    private func dueLabel(for due: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(due) {
            return due.formatted(date: .omitted, time: .shortened)
        }
        if calendar.component(.year, from: due) == calendar.component(.year, from: Date()) {
            return due.formatted(
                .dateTime
                    .month(.twoDigits)
                    .day(.twoDigits)
                    .hour()
                    .minute(.twoDigits)
            )
        }
        return due.formatted(
            .dateTime
                .year(.twoDigits)
                .month(.twoDigits)
                .day(.twoDigits)
                .hour()
                .minute(.twoDigits)
        )
    }

    /// Applies a repeating schedule to this item, in both the plugin state and
    /// the store's mirror. Both are written because the drawer renders from the
    /// store while completion flows through the plugin state, and a rule
    /// visible in only one of them would silently do nothing.
    private func commitSteppedTitleEdit() {
        let trimmed = draftTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            draftTitle = todo.title
            return
        }
        guard trimmed != todo.title else { return }
        if let plugin = PluginRegistry.shared.plugin(for: "todo") as? TodoPlugin {
            plugin.state.updateTitle(id: todo.id, title: trimmed)
        }
        if let idx = store._todos.firstIndex(where: { $0.id == todo.id }) {
            store._todos[idx].title = trimmed
        }
    }

    private func applyRecurrence(_ recurrence: TodoRecurrence?) {
        (PluginRegistry.shared.plugin(for: "todo") as? TodoPlugin)?
            .state.setRecurrence(id: todo.id, recurrence: recurrence, store: store)
        SensoryFeedbackService.shared.performControlHapticIfEnabled(.alignment)
    }

    private var drawerShape: UnevenRoundedRectangle {
        PurahDrawerShape.stepped(edge: edge, radius: CGFloat(tokens.geometry.steppedOuterRadius))
    }

    private var pinButton: some View {
        PurahDrawerHeaderTools(
            onSettings: { store.openPluginSettings(id: "todo") },
            settingsHelp: "todo.openSettings".localized,
            isPinned: isPinned,
            tintColor: podColor,
            onTogglePin: onTogglePin
        )
        .fixedSize(horizontal: true, vertical: false)
        .layoutPriority(2)
    }
}
