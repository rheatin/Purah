import SwiftUI
import AppKit
import PurahCore
import UniformTypeIdentifiers

public struct QuickNotesPlugin: PurahPodPlugin {
    public nonisolated let manifest = PurahPluginManifest(
        id: "notes",
        displayName: "Notes",
        systemIcon: "note.text",
        author: "Project Purah",
        version: "0.1.0",
        description: "Instant scratchpad for fleeting thoughts and code snippets",
        defaultEdge: .left,
        preferredZone: .quickFlick,
        ergonomicWeight: 30.0,
        minLengthRatio: 0.16,
        defaultColorHex: "#FFD60A"
    )

    public let state: NotesPluginState

    public init(state: NotesPluginState = NotesPluginState()) {
        self.state = state
    }

    public func railBarDescriptor(context: PurahPluginContext) -> PurahRailBarDescriptor {
        let activeText = state.currentDocument?.content ?? state.noteContent.text
        return .solid(color: context.accentColor, hasContent: !activeText.isEmpty)
    }

    public func makeDrawerView(context: PurahPluginContext) -> AnyView {
        AnyView(QuickNoteDrawerView(state: state, store: context.store))
    }

    public func makeHeaderAccessoryView(context: PurahPluginContext) -> AnyView? {
        AnyView(
            HStack(spacing: 6) {
                NotesHeaderNoteMenu(state: state, accent: context.accentColor)
                NoteTagDotButton(state: state, accent: context.accentColor)
            }
        )
    }

    public func makeHeaderTrailingView(context: PurahPluginContext) -> AnyView? {
        AnyView(NotesHeaderTools(state: state, store: context.store, accent: context.accentColor))
    }

    public func makeSettingsView(store: PurahWorkspaceStore) -> AnyView? {
        AnyView(NotesPluginSettingsView(state: state, store: store))
    }

    public func onMount(store: PurahWorkspaceStore) {
        state.mount(store: store)
    }

    public func onUnmount(store: PurahWorkspaceStore) {
        state.unmount(store: store)
    }

    public func minimumDrawerHeight(store: PurahWorkspaceStore) -> CGFloat { 130.0 }
    public func adaptiveDrawerWidth(store: PurahWorkspaceStore) -> CGFloat? { 400.0 }
    public func drawerWidthBounds(store: PurahWorkspaceStore) -> PurahDrawerWidthBounds? {
        PurahDrawerWidthBounds(minimum: 300.0, maximum: 560.0)
    }
    public func preferredDrawerHeight(store: PurahWorkspaceStore) -> CGFloat { 280.0 }

    public var handoffTargets: [PurahHandoffTarget] {
        [
            PurahHandoffTarget(
                id: "new_note",
                title: "handoff.target.new_note".localized,
                systemImage: "note.text",
                acceptedKinds: [.text, .url, .color],
                autoExpandDrawer: true
            ),
            PurahHandoffTarget(
                id: "append_note",
                title: DailyPodsUXCopy.text("handoff.target.append_note", fallback: "Append to Current Note"),
                systemImage: "text.append",
                acceptedKinds: [.text, .url, .color],
                autoExpandDrawer: true
            )
        ]
    }

    public func receiveHandoff(
        _ payload: PurahHandoffPayload,
        targetId: String,
        context: PurahPluginContext
    ) -> Bool {
        guard let content = payload.displayText, !content.isEmpty else { return false }
        switch targetId {
        case "new_note":
            let created = state.createNote(title: payload.title, content: content)
            context.showToast(
                DailyPodsUXCopy.format("notes.handoff.createdToast", fallback: "Saved to \"%@\"", created.title),
                "note.text"
            )
            return true
        case "append_note":
            if let doc = state.currentDocument {
                let updated = doc.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    ? content
                    : doc.content + "\n\n" + content
                state.updateNoteContent(id: doc.id, content: updated)
                state.saveIfDirty()
                context.showToast(
                    DailyPodsUXCopy.format("notes.handoff.appendedToast", fallback: "Appended to \"%@\"", doc.title),
                    "text.append"
                )
            } else {
                let created = state.createNote(title: payload.title, content: content)
                context.showToast(
                    DailyPodsUXCopy.format("notes.handoff.createdToast", fallback: "Saved to \"%@\"", created.title),
                    "note.text"
                )
            }
            return true
        default:
            return false
        }
    }

    // MARK: - Open Plugin <-> AI Capability Bridge

    public func provideAIContext(store: PurahWorkspaceStore) -> PurahAIContextContribution? {
        let items = state.documents.prefix(5).map(AIContextFormatter.noteLine)
        guard !items.isEmpty else { return nil }
        return PurahAIContextContribution(
            podId: manifest.id,
            displayTitle: "Recent notes",
            summary: "\(state.documents.count) note(s)",
            items: Array(items)
        )
    }

    public func declaredAIActions() -> [PurahAIActionDescriptor] {
        [
            PurahAIActionDescriptor(
                actionId: "create_note",
                podId: manifest.id,
                title: "Create Note",
                description: "Create a new Markdown note in Quick Notes",
                parameters: [
                    PurahAIActionParameter(name: "title", type: "string", description: "Note title", required: true),
                    PurahAIActionParameter(name: "content", type: "string", description: "Markdown body", required: false),
                    PurahAIActionParameter(name: "tag", type: "string", description: "Optional tag name", required: false)
                ],
                parametersHint: "title (required), content (markdown), tag (optional)",
                requiresApproval: true
            ),
            PurahAIActionDescriptor(
                actionId: "append_to_note",
                podId: manifest.id,
                title: "Append to Note",
                description: "Append Markdown text to an existing note or the currently open note",
                parameters: [
                    PurahAIActionParameter(name: "content", type: "string", description: "Text to append", required: true),
                    PurahAIActionParameter(name: "title", type: "string", description: "Optional target note title", required: false)
                ],
                parametersHint: "content (required), title (optional note title)",
                requiresApproval: true
            ),
            PurahAIActionDescriptor(
                actionId: "update_note",
                podId: manifest.id,
                title: "Update Note",
                description: "Update the Markdown content of an existing note in-place",
                parameters: [
                    PurahAIActionParameter(name: "content", type: "string", description: "Updated Markdown body", required: true),
                    PurahAIActionParameter(name: "note_id", type: "string", description: "Optional target note ID", required: false),
                    PurahAIActionParameter(name: "title", type: "string", description: "Optional target note title", required: false)
                ],
                parametersHint: "content (required), note_id (optional), title (optional)",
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
        case "create_note":
            let title = parameters["title"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let content = parameters["content"] ?? parameters["notes"] ?? ""
            guard !title.isEmpty || !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                return .failure("Note requires a title or content.")
            }
            let tag = parameters["tag"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let created = state.createNote(title: title.isEmpty ? nil : title, tag: tag, content: content)
            return .success("Created note \"\(created.title)\".")

        case "append_to_note":
            let addition = (parameters["content"] ?? parameters["text"] ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !addition.isEmpty else {
                return .failure("Nothing to append to note.")
            }
            let requestedTitle = parameters["title"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let targetDoc: NoteDocument?
            if !requestedTitle.isEmpty {
                targetDoc = state.documents.first(where: {
                    $0.title.localizedCaseInsensitiveCompare(requestedTitle) == .orderedSame
                }) ?? state.documents.first(where: {
                    $0.title.localizedCaseInsensitiveContains(requestedTitle)
                })
            } else {
                targetDoc = state.currentDocument ?? state.documents.first
            }
            guard let doc = targetDoc else {
                let created = state.createNote(title: requestedTitle.isEmpty ? nil : requestedTitle, content: addition)
                return .success("Created note \"\(created.title)\".")
            }
            let updatedBody = doc.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? addition
                : doc.content + "\n\n" + addition
            state.updateNoteContent(id: doc.id, content: updatedBody)
            return .success("Appended to note \"\(doc.title)\".")

        case "update_note":
            let newContent = (parameters["content"] ?? parameters["notes"] ?? parameters["text"] ?? "")
            guard !newContent.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                return .failure("Note update requires content.")
            }
            let requestedId = (parameters["note_id"] ?? parameters["noteId"] ?? parameters["targetId"] ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let requestedTitle = (parameters["title"] ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let targetDoc: NoteDocument?
            if !requestedId.isEmpty,
               let byId = state.documents.first(where: { $0.id == requestedId }) {
                targetDoc = byId
            } else if !requestedTitle.isEmpty {
                targetDoc = state.documents.first(where: {
                    $0.title.localizedCaseInsensitiveCompare(requestedTitle) == .orderedSame
                }) ?? state.documents.first(where: {
                    $0.title.localizedCaseInsensitiveContains(requestedTitle)
                })
            } else if requestedId.isEmpty {
                targetDoc = state.currentDocument ?? state.documents.first
            } else {
                targetDoc = nil
            }
            guard let doc = targetDoc else {
                return .failure("No note found to update.")
            }
            state.updateNoteContent(id: doc.id, content: newContent)
            state.save()
            let updatedTitle = state.documents.first(where: { $0.id == doc.id })?.title ?? doc.title
            return .success("Updated note \"\(updatedTitle)\".")

        default:
            return .failure("Unknown Notes action '\(actionId)'.")
        }
    }
}

// MARK: - Header: which note is open

/// Which note is open, right after the plugin's name.
struct NotesHeaderNoteMenu: View {
    let state: NotesPluginState
    let accent: Color

    private var currentTag: NoteTag? {
        state.tag(named: state.currentDocument?.tag ?? "")
    }

    private var currentTagName: String {
        state.currentDocument?.tag ?? ""
    }

    var body: some View {
        PurahDropdown(
            entries: noteEntries,
            presentation: .inline(expandsUpward: false, alignTrailing: false),
            panelWidth: 230,
            panelMaxHeight: 360
        ) {
            PurahHeaderMenuLabel(
                text: state.currentDocument?.title ?? "Untitled",
                icon: "doc.text",
                tint: currentTag.map { Color.readableTagTint(hex: $0.colorHex) } ?? accent,
                maxTextWidth: 108,
                isEmphasized: true
            )
        }
        // No `fixedSize`: the note name is the one flexible element in the
        // header, so a long filename ellipsizes here instead of widening the
        // row until "Quick Notes" wraps onto a second line.
        .help("notes.switchNote".localized)
    }

    private var noteEntries: [PurahDropdownEntry] {
        var entries: [PurahDropdownEntry] = state.noteGroups(currentTag: currentTagName).map { group in
            var children: [PurahDropdownEntry] = group.documents.map { doc in
                .item(PurahDropdownItem(
                    id: doc.id,
                    title: doc.title,
                    systemImage: doc.isFavorite ? "star.fill" : nil,
                    action: {
                        state.selectedNoteId = doc.id
                        state.save()
                    }
                ))
            }
            if group.documents.isEmpty {
                children.append(.item(PurahDropdownItem(
                    id: "\(group.id)-empty",
                    title: "notes.noNotesInTag".localized,
                    isDisabled: true,
                    showsCheckmark: false
                )))
            }
            children.append(.separator("\(group.id)-new"))
            children.append(.item(PurahDropdownItem(
                id: "\(group.id)-new-note",
                title: String(
                    format: "notes.newNoteInTag".localized,
                    group.tag?.name ?? "notes.untaggedGroup".localized
                ),
                systemImage: "plus",
                showsCheckmark: false,
                action: { _ = state.createNote(tag: group.tag?.name ?? "") }
            )))

            let tint = group.tag.map { Color.readableTagTint(hex: $0.colorHex) }
            return .item(PurahDropdownItem(
                id: group.id,
                title: group.tag?.name ?? "notes.untaggedGroup".localized,
                swatchColor: tint,
                children: children
            ))
        }
        entries.append(.separator("notes-new"))
        entries.append(.item(PurahDropdownItem(
            id: "notes-new-note",
            title: "notes.newNote".localized,
            systemImage: "plus",
            showsCheckmark: false,
            action: { _ = state.createNote(tag: currentTagName) }
        )))
        return entries
    }
}

// MARK: - Header: the note's tag

/// One coloured dot, because a tag has only one job here: telling you what
/// kind of note this is at a glance. The list of tags lives in the popover.
struct NoteTagDotButton: View {
    let state: NotesPluginState
    let accent: Color

    @Environment(\.colorScheme) private var colorScheme

    private var tokens: PurahSurfaceTokens {
        PurahSurfaceTokens(colorScheme: colorScheme)
    }

    private var currentTag: NoteTag? {
        state.tag(named: state.currentDocument?.tag ?? "")
    }

    var body: some View {
        PurahDropdown(
            entries: tagEntries,
            presentation: .inline(expandsUpward: false, alignTrailing: true),
            panelWidth: 180,
            panelMaxHeight: 260
        ) {
            Circle()
                .fill(currentTag.map { Color(hex: $0.colorHex) } ?? Color.clear)
                .overlay(
                    Circle().strokeBorder(
                        currentTag == nil ? tokens.hudSecondaryInk.opacity(0.55) : Color.clear,
                        lineWidth: 1
                    )
                )
                .frame(width: 8, height: 8)
                .frame(width: 16, height: 16)
                .contentShape(Rectangle())
        }
        .help(currentTag?.name ?? "notes.tag.untagged".localized)
        .accessibilityLabel("notes.tag.title".localized)
        .accessibilityValue(currentTag?.name ?? "notes.tag.untagged".localized)
    }

    private var tagEntries: [PurahDropdownEntry] {
        let currentName = state.currentDocument?.tag ?? ""
        let untagged = PurahDropdownItem(
            id: "tag-untagged",
            title: "notes.tag.untagged".localized,
            isSelected: currentName.isEmpty,
            action: { applyTag(nil) }
        )
        let tagged = state.availableTags.map { tag in
            PurahDropdownItem(
                id: "tag-\(tag.name)",
                title: tag.name,
                swatchColor: Color.readableTagTint(hex: tag.colorHex),
                isSelected: currentName == tag.name,
                action: { applyTag(tag.name) }
            )
        }
        return [.item(untagged), .separator("tags")] + tagged.map(PurahDropdownEntry.item)
    }

    private func applyTag(_ name: String?) {
        if let doc = state.currentDocument {
            // One note, one tag — picking a tag replaces the old one.
            state.setTag(name, for: doc.id)
        }
    }
}

// MARK: - Header: find, assistant, star

struct NotesHeaderTools: View {
    let state: NotesPluginState
    let store: PurahWorkspaceStore
    let accent: Color

    var body: some View {
        PurahHeaderGroup {
            PurahHeaderButton(
                systemImage: "plus",
                help: DailyPodsUXCopy.text("notes.newNoteShortcut", fallback: "New Note  ⌘N"),
                tint: accent
            ) {
                _ = state.captureQuickNote()
                if let textView = state.activeTextView {
                    textView.window?.makeFirstResponder(textView)
                }
                store.triggerControlHaptic(.alignment)
            }

            // Where the note lives on disk is a header concern, same as find
            // and star — it was taking a slot in the footer next to Copy.
            PurahHeaderButton(
                systemImage: state.isUsingExternalFolder ? "folder.fill" : "folder",
                help: state.isUsingExternalFolder
                    ? "notes.openExternalFolder".localized
                    : "help.openNotesInFinder".localized,
                tint: accent
            ) {
                if let externalURL = state.externalFolderURL {
                    NSWorkspace.shared.open(externalURL)
                } else {
                    state.fileStorage.openInFinder()
                }
            }

            PurahHeaderButton(
                systemImage: "magnifyingglass",
                help: "notes.findReplace".localized,
                tint: accent,
                isActive: state.isFinding
            ) {
                toggleFind()
            }

            PurahHeaderDropdownButton(
                entries: NotesAIAction.actions.map { action in
                    .item(PurahDropdownItem(
                        id: action.rawValue,
                        title: NotesAIAction.verb(action),
                        systemImage: action.systemIcon,
                        action: { NotesAIAction.run(action, state: state, store: store) }
                    ))
                },
                help: "notes.ai.transform".localized,
                tint: accent,
                isEmphasized: true,
                panelWidth: 190,
                panelMaxHeight: 260
            ) {
                if state.isNoteAITransforming {
                    ProgressView()
                        .controlSize(.mini)
                        .scaleEffect(0.55)
                } else {
                    Image(systemName: "sparkles")
                        .font(.system(size: PurahHeaderMetrics.glyphSize, weight: .medium))
                }
            }
            .disabled(state.isNoteAITransforming)

            if let doc = state.currentDocument {
                PurahHeaderButton(
                    systemImage: doc.isFavorite ? "star.fill" : "star",
                    help: doc.isFavorite ? "notes.unstar".localized : "notes.star".localized,
                    tint: ThemeManager.shared.palette.warningAccent,
                    isActive: doc.isFavorite
                ) {
                    state.toggleFavorite(id: doc.id)
                    store.triggerControlHaptic(.alignment)
                }
            }
        }
    }

    private func toggleFind() {
        if state.isFinding {
            state.isFinding = false
            state.findIndex = 0
            state.findFocusNonce = 0
        } else {
            state.isFinding = true
            state.findIndex = 0
            state.findFocusNonce &+= 1
        }
        store.triggerControlHaptic(.alignment)
    }
}

// MARK: - Selection → Assistant

/// Runs one assistant verb over the editor's selection. It lives outside the
/// drawer because the button that starts it is in the header.
@MainActor
enum NotesAIAction {
    static let actions: [AIQuickActionType] = [.polish, .fixGrammar, .summarize, .translate]

    /// `ai.verb.*` is the vocabulary the AI drawer already speaks; only the
    /// case differs because a menu item starts a line. Lowercasing is a no-op
    /// in the CJK tables.
    static func verb(_ action: AIQuickActionType) -> String {
        ("ai.verb." + action.rawValue).localized.capitalized
    }

    static func run(_ action: AIQuickActionType, state: NotesPluginState, store: PurahWorkspaceStore) {
        guard let textView = state.activeTextView, !state.isNoteAITransforming else { return }
        let range = textView.selectedRange()
        let source = range.length > 0 ? (textView.string as NSString).substring(with: range) : ""
        guard !source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            hint("notes.ai.selectFirst".localized, state: state)
            return
        }

        state.isNoteAITransforming = true
        let system = action.buildSystemPrompt()
        Task { @MainActor in
            defer { state.isNoteAITransforming = false }
            do {
                let answer = try await PurahAIService.ask(source, system: system)
                apply(answer, transform: action.isTransform, replacing: range, source: source, in: textView, state: state, store: store)
            } catch {
                hint(error.localizedDescription, state: state)
            }
        }
    }

    private static func apply(
        _ answer: String,
        transform: Bool,
        replacing range: NSRange,
        source: String,
        in textView: PurahNotesNSTextView,
        state: NotesPluginState,
        store: PurahWorkspaceStore
    ) {
        // The note can be edited, or another note opened, while the request is
        // in flight. Writing to the old range then would overwrite whatever
        // text moved into it.
        let current = textView.string as NSString
        guard range.location + range.length <= current.length,
              current.substring(with: range) == source else {
            hint("notes.ai.noteChanged".localized, state: state)
            return
        }

        // A rewrite replaces the selection; a summary would have nothing to
        // say in its place, so it lands underneath and the selection stays.
        let edit = QuickNoteDrawerView.noteAIEdit(answer, transform: transform, source: source)
        guard textView.shouldChangeText(in: range, replacementString: edit.text) else { return }
        textView.textStorage?.replaceCharacters(in: range, with: edit.text)
        textView.didChangeText()

        textView.setSelectedRange(NSRange(location: range.location + edit.caret, length: (answer as NSString).length))
        textView.scrollRangeToVisible(textView.selectedRange())
        textView.window?.makeFirstResponder(textView)
        store.triggerControlHaptic(.alignment)
    }

    private static func hint(_ text: String, state: NotesPluginState) {
        state.noteAIHint = text
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) {
            if state.noteAIHint == text { state.noteAIHint = nil }
        }
    }
}

// MARK: - Settings

public struct NotesPluginSettingsView: View {
    public let state: NotesPluginState
    public let store: PurahWorkspaceStore
    @State private var newTagName: String = ""
    @State private var newTagColor: String = NotesPluginState.tagPalette[0]
    @Environment(\.colorScheme) private var colorScheme

    private var palette: ThemePalette {
        ThemeManager.shared.palette
    }

    private var tokens: PurahSurfaceTokens { PurahSurfaceTokens(colorScheme: colorScheme) }

    public init(state: NotesPluginState, store: PurahWorkspaceStore = PurahWorkspaceStore()) {
        self.state = state
        self.store = store
    }

    public init(store: PurahWorkspaceStore) {
        let pluginState = (PluginRegistry.shared.plugin(for: "notes") as? QuickNotesPlugin)?.state ?? NotesPluginState()
        self.init(state: pluginState, store: store)
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            // 0. Storage source: built-in managed notes vs external Markdown folder
            PurahPluginSettingsCard(
                title: "notes.settings.folder.title".localized,
                subtitle: "notes.settings.folder.subtitle".localized,
                icon: state.isUsingExternalFolder ? "folder.badge.gearshape" : "externaldrive.fill",
                iconColor: palette.primaryAccent
            ) {
                ExternalFolderSettingsSection(state: state, store: store)
            }

            // 1. Tags: the note's single label
            PurahPluginSettingsCard(
                title: "notes.settings.tags".localized,
                subtitle: "notes.settings.tagsSubtitle".localized,
                icon: "tag.fill",
                iconColor: palette.primaryAccent
            ) {
                VStack(alignment: .leading, spacing: 8) {
                    VStack(spacing: 6) {
                        ForEach(state.availableTags) { tag in
                            HStack(spacing: 8) {
                                Circle()
                                    .fill(Color(hex: tag.colorHex))
                                    .frame(width: 9, height: 9)

                                Text(tag.name)
                                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                                    .foregroundColor(tokens.hudPrimaryInk)

                                let count = state.tagCount(tag.name)
                                Text(String(format: "notes.noteCount".localized, count))
                                    .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                                    .foregroundColor(tokens.hudSecondaryInk)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(tokens.hudPrimaryInk.opacity(0.06))
                                    .cornerRadius(CGFloat(tokens.geometry.controlRadius))

                                Spacer()

                                Button(role: .destructive) {
                                    state.deleteTag(name: tag.name)
                                } label: {
                                    Image(systemName: "trash")
                                        .font(.system(size: 10))
                                        .foregroundColor(tokens.hudSecondaryInk)
                                        .frame(width: 20, height: 20)
                                }
                                .buttonStyle(.plain)
                                .help("notes.settings.deleteTagHelp".localized)
                                .accessibilityLabel("notes.settings.deleteTagHelp".localized)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 7)
                            .background(
                                RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.cardRadius), style: .continuous)
                                    .fill(tokens.hudPrimaryInk.opacity(0.025))
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.cardRadius), style: .continuous)
                                    .stroke(palette.borderColor.opacity(0.2), lineWidth: 0.8)
                            )
                        }
                    }

                    HStack(spacing: 8) {
                        HStack {
                            Image(systemName: "tag.badge.plus")
                                .font(.system(size: 11))
                                .foregroundColor(tokens.hudSecondaryInk)
                            TextField("notes.settings.newTagPlaceholder".localized, text: $newTagName)
                                .textFieldStyle(.plain)
                                .font(.system(size: 11))
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(tokens.hudPrimaryInk.opacity(0.05))
                        .cornerRadius(CGFloat(tokens.geometry.controlRadius))
                        .overlay(
                            RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.controlRadius))
                                .stroke(palette.borderColor.opacity(0.3), lineWidth: 0.8)
                        )

                        colorSwatches

                        Button {
                            state.addTag(name: newTagName, colorHex: newTagColor)
                            newTagName = ""
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "plus")
                                    .font(.system(size: 9, weight: .bold))
                                Text("notes.settings.addTag".localized)
                                    .font(.system(size: 10, weight: .bold, design: .rounded))
                            }
                            .foregroundColor(canAddTag ? palette.primaryAccent.contrastingSolidInk : .white)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(canAddTag ? palette.primaryAccent : tokens.hudSecondaryInk.opacity(0.4))
                            .cornerRadius(CGFloat(tokens.geometry.controlRadius))
                        }
                        .buttonStyle(.plain)
                        .disabled(!canAddTag)
                    }
                    .padding(.top, 4)
                }
            }

            // 2. Editor typography: a per-plugin override without turning the
            // note store's whole-document save path into a slider event sink.
            PurahPluginSettingsCard(
                title: "notes.settings.typography.title".localized,
                subtitle: "notes.settings.typography.subtitle".localized,
                icon: "textformat",
                iconColor: palette.primaryAccent
            ) {
                TypographySettings(state: state)
            }

            // The retention controls that shared this card never ran, but
            // clearing unstarred notes has no other entry point. Hidden when
            // mounted to an external vault so unmanaged files are never swept.
            if !state.isUsingExternalFolder {
                HStack {
                    Spacer()
                    PurahClearButton(
                        title: "notes.settings.clearUnstarred".localized,
                        icon: "trash.fill",
                        isCompact: false,
                        helpText: "notes.settings.clearUnstarredHelp".localized
                    ) {
                        state.clearNonFavoriteNotes()
                        store._quickNote = state.noteContent
                        store.savePersistentState()
                    }
                }
            }
        }
    }

    private var canAddTag: Bool {
        let trimmed = newTagName.trimmingCharacters(in: .whitespacesAndNewlines)
        return !trimmed.isEmpty && !state.availableTags.contains { $0.name == trimmed }
    }

    private var colorSwatches: some View {
        HStack(spacing: 3) {
            ForEach(NotesPluginState.tagPalette, id: \.self) { hex in
                Button {
                    newTagColor = hex
                } label: {
                    Circle()
                        .fill(Color(hex: hex))
                        .frame(width: 13, height: 13)
                        .overlay(
                            Circle().strokeBorder(
                                newTagColor == hex ? tokens.hudPrimaryInk.opacity(0.8) : Color.clear,
                                lineWidth: 1.5
                            )
                        )
                        .frame(width: 17, height: 17)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(hex)
            }
        }
    }
}

private struct TypographySettings: View {
    @Bindable var state: NotesPluginState
    @Environment(\.colorScheme) private var colorScheme

    private static let curatedFontFamilies = [
        "New York",
        "Songti SC",
        "PingFang SC",
        "Helvetica Neue",
        "Avenir Next",
        "Georgia",
        "SF Mono",
        "Menlo",
        "LXGW WenKai",
        "JetBrains Mono",
        "Fira Code",
        "IBM Plex Mono",
        "Iosevka"
    ]

    private static let allSystemFontFamilies: [String] = {
        NSFontManager.shared.availableFontFamilies
            .filter { !$0.hasPrefix(".") }
            .sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }()

    private var tokens: PurahSurfaceTokens {
        PurahSurfaceTokens(colorScheme: colorScheme)
    }

    private var typography: NotesEditorTypography {
        NotesEditorTypography.resolve(
            tokens: tokens,
            overrideFontFamily: state.editorFontFamily,
            bodySize: state.editorFontSize
        )
    }

    private var installedFontFamilies: [String] {
        Self.curatedFontFamilies.filter { PurahFontResolver.isFontInstalled($0) }
    }

    private var selectedFontTitle: String {
        state.editorFontFamily.isEmpty
            ? "notes.settings.typography.followTheme".localized
            : state.editorFontFamily
    }

    private var fontEntries: [PurahDropdownEntry] {
        var entries: [PurahDropdownEntry] = [
            .item(PurahDropdownItem(
                id: "font-follow-theme",
                title: "notes.settings.typography.followTheme".localized,
                isSelected: state.editorFontFamily.isEmpty,
                action: { state.setEditorFontFamily(NotesPluginState.followThemeFontSentinel) }
            )),
            .separator("font-curated")
        ]

        entries += installedFontFamilies.map { family in
            .item(PurahDropdownItem(
                id: "font-\(family)",
                title: family,
                isSelected: state.editorFontFamily == family,
                action: { state.setEditorFontFamily(family) }
            ))
        }

        entries.append(.separator("font-all"))
        entries.append(.item(PurahDropdownItem(
            id: "font-all-families",
            title: "notes.settings.typography.allFonts".localized,
            children: Self.allSystemFontFamilies.map { family in
                .item(PurahDropdownItem(
                    id: "font-all-\(family)",
                    title: family,
                    isSelected: state.editorFontFamily == family,
                    action: { state.setEditorFontFamily(family) }
                ))
            }
        )))
        return entries
    }

    var body: some View {
        let controlRadius = CGFloat(tokens.geometry.controlRadius)
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("notes.settings.typography.family".localized)
                    .font(tokens.bodyFont(size: 11.5, weight: .medium))
                    .foregroundColor(tokens.hudPrimaryInk)

                Spacer()

                PurahDropdown(
                    entries: fontEntries,
                    presentation: .popover(),
                    panelWidth: 230,
                    panelMaxHeight: 320
                ) {
                    HStack(spacing: 6) {
                        Text(selectedFontTitle)
                            .font(tokens.bodyFont(size: 11, weight: .medium))
                            .foregroundColor(tokens.hudPrimaryInk)
                            .lineLimit(1)
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.system(size: 8.5, weight: .semibold))
                            .foregroundColor(tokens.hudSecondaryInk)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(tokens.controlFill)
                    .clipShape(RoundedRectangle(cornerRadius: controlRadius, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                            .stroke(tokens.cardBorder, lineWidth: 1)
                    )
                }
                .fixedSize()
                .accessibilityLabel("notes.settings.typography.family".localized)
            }

            PurahThemedSliderRow(
                title: "notes.settings.typography.size".localized,
                value: Binding(
                    get: { state.editorFontSize },
                    set: { state.setEditorFontSize($0) }
                ),
                range: NotesPluginState.minEditorFontSize...NotesPluginState.maxEditorFontSize,
                step: 0.5,
                valueBadgeText: String(format: "%.1f pt", state.editorFontSize)
            )

            if state.editorFontFamily != NotesPluginState.followThemeFontSentinel
                || state.editorFontSize != NotesPluginState.defaultEditorFontSize {
                HStack {
                    Spacer()
                    Button("notes.settings.typography.reset".localized) {
                        state.setEditorFontFamily(NotesPluginState.followThemeFontSentinel)
                        state.setEditorFontSize(NotesPluginState.defaultEditorFontSize)
                    }
                    .buttonStyle(.plain)
                    .font(tokens.bodyFont(size: 10.5, weight: .semibold))
                    .foregroundColor(tokens.primaryAccent)
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                Text("notes.settings.typography.previewHeading".localized)
                    .font(Font(typography.headingFont(level: 1)))
                    .foregroundColor(tokens.hudPrimaryInk)

                Text("notes.settings.typography.previewBody".localized)
                    .font(Font(typography.bodyFont()))
                    .foregroundColor(tokens.hudSecondaryInk)
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(tokens.controlFill)
            .cornerRadius(CGFloat(tokens.geometry.controlRadius))
        }
    }
}

private struct ExternalFolderSettingsSection: View {
    let state: NotesPluginState
    let store: PurahWorkspaceStore
    @Environment(\.colorScheme) private var colorScheme

    private var tokens: PurahSurfaceTokens {
        PurahSurfaceTokens(colorScheme: colorScheme)
    }

    var body: some View {
        let controlRadius = CGFloat(tokens.geometry.controlRadius)
        let cardRadius = CGFloat(tokens.geometry.cardRadius)

        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: state.isUsingExternalFolder ? "folder.fill" : "internaldrive")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(state.isUsingExternalFolder ? tokens.primaryAccent : tokens.hudSecondaryInk)

                VStack(alignment: .leading, spacing: 2) {
                    Text(
                        state.isUsingExternalFolder
                            ? (state.externalFolderURL?.lastPathComponent ?? "notes.settings.folder.external".localized)
                            : "notes.settings.folder.builtIn".localized
                    )
                    .font(tokens.bodyFont(size: 11, weight: .semibold))
                    .foregroundColor(tokens.hudPrimaryInk)

                    Text(
                        state.isUsingExternalFolder
                            ? (state.externalFolderURL?.path ?? "")
                            : "notes.settings.folder.builtInDesc".localized
                    )
                    .font(tokens.monoFont(size: 9.5, weight: .regular))
                    .foregroundColor(tokens.hudSecondaryInk)
                    .lineLimit(1)
                    .truncationMode(.middle)
                }

                Spacer(minLength: 6)

                if state.isUsingExternalFolder {
                    Button {
                        state.reloadExternalFolder()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundColor(tokens.hudPrimaryInk)
                            .frame(width: 24, height: 24)
                            .background(tokens.controlFill)
                            .clipShape(RoundedRectangle(cornerRadius: controlRadius, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                                    .stroke(tokens.cardBorder, lineWidth: 0.8)
                            )
                    }
                    .buttonStyle(.plain)
                    .help("notes.settings.folder.reload".localized)
                    .accessibilityLabel("notes.settings.folder.reload".localized)
                }
            }
            .padding(9)
            .background(
                RoundedRectangle(cornerRadius: cardRadius, style: .continuous)
                    .fill(tokens.recessedWellFill.opacity(0.6))
            )
            .overlay(
                RoundedRectangle(cornerRadius: cardRadius, style: .continuous)
                    .stroke(tokens.cardBorder, lineWidth: 0.8)
            )

            HStack(spacing: 8) {
                Button {
                    chooseExternalFolder()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "folder.badge.plus")
                            .font(.system(size: 10, weight: .semibold))
                        Text("notes.settings.folder.choose".localized)
                            .font(tokens.bodyFont(size: 10.5, weight: .semibold))
                    }
                    .foregroundColor(tokens.primaryAccent.contrastingSolidInk)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(tokens.primaryAccent)
                    .clipShape(RoundedRectangle(cornerRadius: controlRadius, style: .continuous))
                }
                .buttonStyle(.plain)

                if state.isUsingExternalFolder {
                    Button {
                        state.useBuiltInStorage()
                        store._quickNote = state.noteContent
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "arrow.uturn.backward")
                                .font(.system(size: 9.5, weight: .semibold))
                            Text("notes.settings.folder.useBuiltIn".localized)
                                .font(tokens.bodyFont(size: 10.5, weight: .medium))
                        }
                        .foregroundColor(tokens.hudPrimaryInk)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(tokens.controlFill)
                        .clipShape(RoundedRectangle(cornerRadius: controlRadius, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                                .stroke(tokens.cardBorder, lineWidth: 0.8)
                        )
                    }
                    .buttonStyle(.plain)
                }

                Spacer()
            }

            Text("notes.settings.folder.safetyNote".localized)
                .font(tokens.bodyFont(size: 9.5, weight: .regular))
                .foregroundColor(tokens.hudSecondaryInk)
        }
    }

    private func chooseExternalFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        panel.prompt = "notes.settings.folder.choosePrompt".localized
        if let current = state.externalFolderURL {
            panel.directoryURL = current
        }
        if panel.runModal() == .OK, let url = panel.url {
            if state.mountExternalFolder(url) {
                store._quickNote = state.noteContent
            }
        }
    }
}

// MARK: - Persistent Terminal Plugin
