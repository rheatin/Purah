// Sources/PurahUI/DrawerPanels/AIActionDraftCard.swift
import SwiftUI
import PurahCore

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
    let draft: AIActionDraft
    let accentColor: Color
    let isSaved: Bool
    /// `nil` means the write succeeded; otherwise the message to show.
    let onSave: (String?) -> String?

    /// Writable destinations, default first. Read once when the card appears:
    /// EventKit is not meant to be asked on every body evaluation.
    @Environment(\.colorScheme) private var colorScheme
    @State private var containers: [String] = []
    @State private var chosen: String?
    @State private var errorText: String?

    private var isDark: Bool { colorScheme == .dark }
    private var ink: Color { tokens.hudPrimaryInk }
    private var target: String? {
        chosen ?? draft.container ?? containers.first
    }
    private var tokens: PurahSurfaceTokens {
        PurahSurfaceTokens(colorScheme: colorScheme)
    }


    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 4) {
                Image(systemName: iconName)
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundColor(accentColor)
                Text(draft.title)
                    .font(tokens.displayFont(size: 10, weight: .bold))
                    .tracking(tokens.titleTracking)
                    .foregroundColor(ink.opacity(0.92))
                    .lineLimit(1)
                Spacer(minLength: 4)
                trailingControl
            }

            HStack(spacing: 4) {
                Text(timeText)
                    .font(.system(size: 8.5, design: .monospaced))
                    .foregroundColor(ink.opacity(0.60))
                    .lineLimit(1)
                if !isSaved {
                    destinationControl
                } else if let target {
                    Text(target)
                        .font(.system(size: 8.5, design: .monospaced))
                        .foregroundColor(ink.opacity(0.45))
                        .lineLimit(1)
                }
            }

            if let errorText {
                Text(errorText)
                    .font(.system(size: 8))
                    .foregroundColor(tokens.dangerAccent)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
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
        .task(id: draft.id) {
            switch draft.kind {
            case .event:
                containers = SystemCalendarSyncService.shared.writableContainerTitles()
            case .task:
                containers = SystemRemindersSyncService.shared.writableContainerTitles()
            case .note, .pluginAction:
                containers = []
            }
        }
    }

    private var iconName: String {
        switch draft.kind {
        case .event: return "calendar"
        case .task: return "checklist"
        case .note: return "note.text"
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
        if isSaved {
            HStack(spacing: 3) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 9))
                Text((draft.kind == .pluginAction ? "ai.draft.done" : "ai.draft.saved").localized)
                    .font(tokens.displayFont(size: 9, weight: .semibold))
                    .tracking(tokens.titleTracking)
            }
            .foregroundColor(tokens.successAccent)
        } else {
            Button {
                errorText = onSave(target)
            } label: {
                Text((draft.kind == .pluginAction ? "ai.draft.run" : "ai.draft.save").localized)
                    .font(tokens.bodyFont(size: 9, weight: .bold))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2.5)
                    .background(
                        Capsule().fill(accentColor.opacity(0.22))
                    )
                    .foregroundColor(accentColor)
            }
            .buttonStyle(.plain)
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
                    Image(systemName: "chevron.down")
                        .font(.system(size: 6, weight: .bold))
                }
                .font(.system(size: 8.5, design: .monospaced))
                .foregroundColor(accentColor.opacity(0.85))
            }
        } else if let target {
            Text(target)
                .font(.system(size: 8.5, design: .monospaced))
                .foregroundColor(ink.opacity(0.60))
                .lineLimit(1)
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
}
