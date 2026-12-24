// Sources/PurahUI/DrawerPanels/AIActionDraftCard.swift
import SwiftUI
import PurahCore

/// Bounded in-memory cache for `.noteUpdate` word diffs so repeated SwiftUI layout passes
/// never re-run $O(N \times M)$ LCS on identical `(original, modified)` pairs.
@MainActor
private enum AINoteUpdateDiffCache {
    private final class Entry {
        let original: String
        let modified: String
        let tokens: [AITextDiffEngine.DiffToken]

        init(original: String, modified: String, tokens: [AITextDiffEngine.DiffToken]) {
            self.original = original
            self.modified = modified
            self.tokens = tokens
        }
    }

    private static let cache: NSCache<NSString, Entry> = {
        let c = NSCache<NSString, Entry>()
        c.countLimit = 64
        return c
    }()

    static func diffWords(original: String, modified: String) -> [AITextDiffEngine.DiffToken] {
        var hasherA = Hasher()
        hasherA.combine(original)
        var hasherB = Hasher()
        hasherB.combine(modified)
        let key = "\(original.utf8.count):\(modified.utf8.count):\(hasherA.finalize()):\(hasherB.finalize())" as NSString
        if let cached = cache.object(forKey: key),
           cached.original == original,
           cached.modified == modified {
            return cached.tokens
        }
        let tokens = AITextDiffEngine.diffWords(original: original, modified: modified)
        cache.setObject(Entry(original: original, modified: modified, tokens: tokens), forKey: key)
        return tokens
    }
}

/// The one row that turns an answer into an entry.
///
/// It sits under the answer it belongs to and shows exactly what Save will
/// write — including *which* calendar, chosen from the writable ones with the
/// system default first. The first version left the destination implicit and a
/// saved event surfaced in a calendar the person never mentioned; the model had
/// correctly sent no calendar name, and nobody had been told what "no name"
/// meant. Wrong fields are fixed by asking again in the chat — the card is a
/// confirmation, not an editor, and the draft is re-parsed from the message
/// text on every render so it survives reopening the drawer without being
/// stored twice.
struct AIActionDraftCard: View {
    let stableId: String
    let draft: AIActionDraft
    let accentColor: Color
    let isSaved: Bool
    var isRunning: Bool = false
    var originalNoteContent: String? = nil
    /// `nil` means the write succeeded; otherwise the message to show.
    let onSave: (AIActionDraft, String?) -> String?

    /// Writable destinations, default first. Read once when the card appears:
    /// EventKit is not meant to be asked on every body evaluation.
    @Environment(\.colorScheme) private var colorScheme
    @State private var containers: [String] = []
    @State private var chosen: String?
    @State private var errorText: String?
    @State private var isEditingInline: Bool = false
    @State private var editedTitle: String = ""
    @State private var editedCommand: String = ""
    @State private var isDiffExpanded: Bool = true

    private var isDark: Bool { colorScheme == .dark }
    private var ink: Color { tokens.hudPrimaryInk }
    private var target: String? {
        chosen ?? draft.container ?? containers.first
    }
    private var tokens: PurahSurfaceTokens {
        PurahSurfaceTokens(colorScheme: colorScheme)
    }

    private var effectiveDraft: AIActionDraft {
        var copy = draft
        let trimmedTitle = editedTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedTitle.isEmpty {
            copy.title = trimmedTitle
        }
        let trimmedCmd = editedCommand.trimmingCharacters(in: .whitespacesAndNewlines)
        if draft.kind == .shell && !trimmedCmd.isEmpty {
            copy.command = trimmedCmd
        }
        return copy
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 4) {
                Image(systemName: iconName)
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundColor(accentColor.adaptiveInk(for: colorScheme))
                if isEditingInline && !isSaved {
                    TextField(draft.title, text: $editedTitle)
                        .textFieldStyle(.plain)
                        .font(tokens.displayFont(size: 10, weight: .bold))
                        .foregroundColor(ink)
                        .padding(.horizontal, 4)
                        .padding(.vertical, 1)
                        .background(tokens.controlFill)
                        .cornerRadius(3)
                } else {
                    Text(effectiveDraft.title)
                        .font(tokens.displayFont(size: 10, weight: .bold))
                        .tracking(tokens.titleTracking)
                        .foregroundColor(ink.opacity(0.92))
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                Spacer(minLength: 4)
                if !isSaved {
                    Button {
                        withAnimation(PurahMotionPolicy.microLight) {
                            if !isEditingInline {
                                editedTitle = effectiveDraft.title
                                editedCommand = effectiveDraft.command ?? effectiveDraft.notes ?? ""
                            }
                            isEditingInline.toggle()
                        }
                    }                     label: {
                        Image(systemName: isEditingInline ? "checkmark" : "pencil")
                            .font(.system(size: 8, weight: .semibold))
                            .foregroundColor(ink.opacity(0.75))
                            .frame(width: 16, height: 16)
                    }
                    .buttonStyle(.plain)
                    .help("ai.draft.edit".localized)
                    .accessibilityLabel("ai.draft.edit".localized)
                }
                trailingControl
            }

            if isEditingInline && !isSaved && draft.kind == .shell {
                TextField(draft.command ?? draft.notes ?? "", text: $editedCommand)
                    .textFieldStyle(.plain)
                    .font(.system(size: 8.5, design: .monospaced))
                    .foregroundColor(ink)
                    .padding(.horizontal, 4)
                    .padding(.vertical, 2)
                    .background(tokens.controlFill)
                    .cornerRadius(3)
            } else {
                HStack(spacing: 4) {
                    Text(timeText)
                        .font(.system(size: 8.5, design: .monospaced))
                        .foregroundColor(ink.opacity(0.60))
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .layoutPriority(-1)
                    if !isSaved {
                        destinationControl
                    } else if let target {
                        Text(target)
                            .font(.system(size: 8.5, design: .monospaced))
                            .foregroundColor(ink.opacity(0.45))
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .frame(maxWidth: 120, alignment: .leading)
                    }
                }
            }

            if let errorText {
                Text(errorText)
                    .font(.system(size: 8))
                    .foregroundColor(tokens.dangerAccent)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if draft.kind == .noteUpdate,
               !isEditingInline,
               let original = originalNoteContent {
                noteUpdateDiffSection(original: original, modified: draft.notes ?? "")
            }
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 5)
        .background {
            ZStack {
                RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.controlRadius), style: .continuous)
                    .fill(accentColor.opacity(0.10))
                RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.controlRadius), style: .continuous)
                    .stroke(accentColor.opacity(isSaved ? 0.20 : 0.38), lineWidth: 1)
            }
        }
        .task(id: "\(stableId)-\(draft.kind.rawValue)") {
            editedTitle = draft.title
            editedCommand = draft.command ?? draft.notes ?? ""
            switch draft.kind {
            case .event:
                containers = SystemCalendarSyncService.shared.writableContainerTitles()
            case .task:
                containers = SystemRemindersSyncService.shared.writableContainerTitles()
            case .note, .noteUpdate, .pluginAction, .clipboard, .shell:
                containers = []
            }
        }
    }

    private var iconName: String {
        switch draft.kind {
        case .event: return "calendar"
        case .task: return "checklist"
        case .note: return "note.text"
        case .noteUpdate: return "square.and.pencil"
        case .clipboard: return "doc.on.clipboard"
        case .shell: return "terminal"
        case .pluginAction:
            if let podId = draft.podId,
               let icon = PluginRegistry.shared.manifest(for: podId)?.systemIcon,
               !icon.isEmpty {
                return icon
            }
            return "puzzlepiece.extension"
        }
    }

    @ViewBuilder
    private var trailingControl: some View {
        Group {
            if isSaved {
                HStack(spacing: 3) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 9))
                    Text(savedLabelKey.localized)
                        .font(tokens.displayFont(size: 9, weight: .semibold))
                        .tracking(tokens.titleTracking)
                }
                .foregroundColor(tokens.successAccent)
            } else {
                Button {
                    isEditingInline = false
                    errorText = onSave(effectiveDraft, target)
                } label: {
                    Text(actionLabelKey.localized)
                        .font(tokens.bodyFont(size: 9, weight: .bold))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2.5)
                        .background(
                            Capsule().fill(accentColor.opacity(0.22))
                        )
                        .foregroundColor(accentColor.adaptiveInk(for: colorScheme))
                }
                .buttonStyle(.plain)
                .disabled(isRunning)
                .opacity(isRunning ? 0.5 : 1.0)
            }
        }
        .lineLimit(1)
        .fixedSize(horizontal: true, vertical: false)
    }

    private var actionLabelKey: String {
        switch draft.kind {
        case .pluginAction, .shell: return "ai.draft.run"
        case .clipboard: return "ai.action.copy"
        case .noteUpdate: return "ai.draft.applyUpdate"
        case .event, .task, .note: return "ai.draft.save"
        }
    }

    private var savedLabelKey: String {
        switch draft.kind {
        case .pluginAction, .shell: return "ai.draft.done"
        case .clipboard: return "ai.toast.copied"
        case .noteUpdate: return "ai.draft.updated"
        case .event, .task, .note: return "ai.draft.saved"
        }
    }

    /// The destination is a control, not a label: it is the one field that can
    /// land the entry somewhere the person never named.
    @ViewBuilder
    private var destinationControl: some View {
        if containers.count > 1 {
            InDrawerDropdown(
                expandsUpward: true,
                triggerHeight: 11,
                panelWidth: 180,
                options: containers.map { name in
                    InDrawerDropdownOption(
                        id: name,
                        title: name,
                        systemIcon: nil,
                        isSelected: name == target
                    ) {
                        chosen = name
                    }
                }
            ) {
                HStack(spacing: 2) {
                    Text(target ?? "")
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .frame(maxWidth: 120, alignment: .leading)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 6, weight: .bold))
                }
                .font(.system(size: 8.5, design: .monospaced))
                .foregroundColor(accentColor.adaptiveInk(for: colorScheme).opacity(0.9))
            }
        } else if let target {
            Text(target)
                .font(.system(size: 8.5, design: .monospaced))
                .foregroundColor(ink.opacity(0.60))
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: 120, alignment: .leading)
        }
    }

    private var timeText: String {
        switch draft.kind {
        case .event:
            let start = draft.start?.formatted(date: .abbreviated, time: allDayOrShortened) ?? ""
            guard !draft.allDay else { return start + " · " + "ai.draft.allDay".localized }
            let end = draft.resolvedEnd?.formatted(date: .omitted, time: .shortened) ?? ""
            return "\(start) – \(end)"
        case .task:
            return draft.start?.formatted(date: .abbreviated, time: .shortened) ?? "ai.draft.noDate".localized
        case .note:
            let body = draft.notes?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return body.isEmpty ? "ai.draft.emptyNote".localized : String(body.prefix(60))
        case .noteUpdate:
            if let original = originalNoteContent {
                let diffTokens = AINoteUpdateDiffCache.diffWords(original: original, modified: draft.notes ?? "")
                let addedCount = diffTokens.filter { $0.kind == .added && !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }.count
                let removedCount = diffTokens.filter { $0.kind == .removed && !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }.count
                return "\("ai.livingNote.badge".localized) · +\(addedCount) -\(removedCount)"
            }
            let body = draft.notes?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return body.isEmpty ? "ai.draft.emptyNote".localized : String(body.prefix(60))
        case .clipboard:
            let body = (effectiveDraft.notes ?? effectiveDraft.title).trimmingCharacters(in: .whitespacesAndNewlines)
            return body.isEmpty ? "ai.draft.emptyNote".localized : String(body.prefix(60))
        case .shell:
            let cmd = (effectiveDraft.command ?? effectiveDraft.notes ?? effectiveDraft.title).trimmingCharacters(in: .whitespacesAndNewlines)
            return cmd.isEmpty ? "ai.draft.emptyNote".localized : String(cmd.prefix(64))
        case .pluginAction:
            let podId = draft.podId ?? ""
            let podName = PluginRegistry.shared.manifest(for: podId)?.displayName ?? podId
            let actionId = draft.actionId ?? ""
            let paramSummary = draft.parameters
                .sorted { $0.key < $1.key }
                .prefix(2)
                .map { "\($0.key)=\(String($0.value.prefix(24)))" }
                .joined(separator: ", ")
            if paramSummary.isEmpty {
                return "\(podName) · \(actionId)"
            }
            return "\(podName) · \(paramSummary)"
        }
    }

    private var allDayOrShortened: Date.FormatStyle.TimeStyle {
        draft.allDay ? .omitted : .shortened
    }

    @ViewBuilder
    private func noteUpdateDiffSection(original: String, modified: String) -> some View {
        let diffTokens = AINoteUpdateDiffCache.diffWords(original: original, modified: modified)
        let controlRadius = CGFloat(tokens.geometry.controlRadius)
        VStack(alignment: .leading, spacing: 3) {
            Button {
                withAnimation(PurahMotionPolicy.microLight) {
                    isDiffExpanded.toggle()
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: isDiffExpanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 7, weight: .bold))
                    Text("ai.draft.diffPreview".localized)
                        .font(tokens.displayFont(size: 8.5, weight: .semibold))
                        .tracking(tokens.titleTracking)
                    Spacer(minLength: 0)
                }
                .foregroundColor(tokens.hudSecondaryInk)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("ai.draft.diffPreviewHelp".localized)
            .accessibilityLabel("ai.draft.diffPreviewHelp".localized)

            if isDiffExpanded {
                PurahScrollableBody(indicators: .automatic) {
                    Text(buildDiffAttributedString(tokens: diffTokens))
                        .font(tokens.bodyFont(size: 9.5, weight: .regular))
                        .lineSpacing(2)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(6)
                }
                .frame(maxHeight: 110)
                .background(
                    RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                        .fill(tokens.recessedWellFill)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                        .stroke(tokens.cardBorder, lineWidth: tokens.geometry.borderWidth)
                )
            }
        }
        .padding(.top, 2)
    }

    private func buildDiffAttributedString(tokens diffTokens: [AITextDiffEngine.DiffToken]) -> AttributedString {
        var result = AttributedString()
        let addedInk = tokens.successAccent.adaptiveInk(for: colorScheme)
        let removedInk = (isDark ? Color(hex: "#FF8A80") : tokens.dangerAccent).adaptiveInk(for: colorScheme)
        for (idx, token) in diffTokens.enumerated() {
            if idx > 0 {
                let prev = diffTokens[idx - 1]
                let prevEndsWS = prev.text.last?.isWhitespace ?? true
                let currStartsWS = token.text.first?.isWhitespace ?? true
                if !prevEndsWS && !currStartsWS && prev.kind == .removed && token.kind == .added {
                    result.append(AttributedString(" "))
                }
            }
            var part = AttributedString(token.text)
            switch token.kind {
            case .equal:
                part.foregroundColor = NSColor(tokens.hudPrimaryInk.opacity(0.78))
            case .added:
                part.foregroundColor = NSColor(addedInk)
                part.backgroundColor = NSColor(tokens.successAccent.opacity(0.16))
                part.inlinePresentationIntent = .stronglyEmphasized
            case .removed:
                part.foregroundColor = NSColor(removedInk)
                part.backgroundColor = NSColor(tokens.dangerAccent.opacity(0.10))
                part.strikethroughStyle = .single
                part.strikethroughColor = NSColor(removedInk)
            }
            result.append(part)
        }
        return result
    }
}

/// Groups 2+ action drafts proposed in a single assistant turn into a collapsible
/// composite Action Plan card with a safety-gated `"Run All"` batch execution control.
struct AIActionPlanGroupView: View {
    let messageId: UUID
    let drafts: [AIActionDraft]
    let accentColor: Color
    let state: AIAssistantPluginState
    let onSaveSingle: (Int, AIActionDraft, String?) -> String?
    let onRunAll: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var isExpanded: Bool = true

    private var tokens: PurahSurfaceTokens {
        PurahSurfaceTokens(colorScheme: colorScheme)
    }

    private var completedCount: Int {
        drafts.indices.filter { index in
            state.isActionDraftSaved(messageId: messageId, index: index, totalCount: drafts.count)
        }.count
    }

    private var runnableRemainingCount: Int {
        drafts.enumerated().filter { index, draft in
            !state.isActionDraftSaved(messageId: messageId, index: index, totalCount: drafts.count)
                && state.isSafeForBatchExecution(draft)
        }.count
    }

    private var hasPendingShellStep: Bool {
        drafts.enumerated().contains { index, draft in
            !state.isActionDraftSaved(messageId: messageId, index: index, totalCount: drafts.count)
                && !state.isSafeForBatchExecution(draft)
        }
    }

    var body: some View {
        let cardRadius = CGFloat(tokens.geometry.cardRadius)
        let controlRadius = CGFloat(tokens.geometry.controlRadius)

        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 5) {
                Image(systemName: "checklist")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundColor(accentColor)

                Text(String(format: "ai.plan.header".localized, completedCount, drafts.count))
                    .font(tokens.displayFont(size: 9.5, weight: .bold))
                    .tracking(tokens.titleTracking)
                    .foregroundColor(tokens.hudPrimaryInk.opacity(0.92))
                    .lineLimit(1)
                    .truncationMode(.tail)

                Spacer(minLength: 4)

                if runnableRemainingCount > 0 {
                    Button {
                        onRunAll()
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: "play.fill")
                                .font(.system(size: 7, weight: .bold))
                            Text("ai.plan.runAll".localized)
                                .font(tokens.bodyFont(size: 8.5, weight: .bold))
                        }
                        .foregroundColor(accentColor.contrastingSolidInk)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2.5)
                        .background(Capsule().fill(accentColor))
                    }
                    .buttonStyle(.plain)
                    .fixedSize(horizontal: true, vertical: false)
                    .help("ai.plan.runAllHelp".localized)
                    .accessibilityLabel("ai.plan.runAllHelp".localized)
                }

                Button {
                    withAnimation(PurahMotionPolicy.microLight) {
                        isExpanded.toggle()
                    }
                } label: {
                    Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                        .font(.system(size: 8, weight: .bold))
                        .foregroundColor(tokens.hudSecondaryInk)
                        .frame(width: 18, height: 18)
                        .background(
                            RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                                .fill(tokens.controlFill)
                        )
                }
                .buttonStyle(.plain)
                .fixedSize()
                .help("ai.plan.toggleHelp".localized)
                .accessibilityLabel("ai.plan.toggleHelp".localized)
            }

            if isExpanded {
                VStack(spacing: 4) {
                    ForEach(Array(drafts.enumerated()), id: \.offset) { index, draft in
                        let draftKey = AIAssistantPluginState.actionDraftKey(messageId: messageId, index: index)
                        AIActionDraftCard(
                            stableId: draftKey,
                            draft: draft,
                            accentColor: accentColor,
                            isSaved: state.isActionDraftSaved(
                                messageId: messageId,
                                index: index,
                                totalCount: drafts.count
                            ),
                            isRunning: state.runningActionDraftKeys.contains(draftKey),
                            originalNoteContent: state.originalNoteContent(for: draft)
                        ) { editedDraft, container in
                            onSaveSingle(index, editedDraft, container)
                        }
                    }
                }

                if hasPendingShellStep {
                    HStack(spacing: 4) {
                        Image(systemName: "shield.lefthalf.filled")
                            .font(.system(size: 8, weight: .semibold))
                            .foregroundColor(tokens.warningAccent)
                        Text("ai.plan.shellSkippedHint".localized)
                            .font(tokens.bodyFont(size: 8, weight: .medium))
                            .foregroundColor(tokens.hudSecondaryInk)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                    .padding(.horizontal, 2)
                }
            }
        }
        .padding(7)
        .background(
            RoundedRectangle(cornerRadius: cardRadius, style: .continuous)
                .fill(tokens.controlFill.opacity(0.65))
        )
        .overlay(
            RoundedRectangle(cornerRadius: cardRadius, style: .continuous)
                .stroke(accentColor.opacity(0.26), lineWidth: tokens.geometry.borderWidth)
        )
    }
}
