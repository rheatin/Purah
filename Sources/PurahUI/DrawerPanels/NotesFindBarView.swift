// Sources/PurahUI/DrawerPanels/NotesFindBarView.swift
import SwiftUI
import AppKit

/// What a search looks at. One bar, two scopes: "find my text" is one idea,
/// and where to look is a parameter of it. Two separate buttons — a magnifier
/// for every note and another for this one — read as two different features
/// when they are the same question asked of different places.
public enum NoteFindScope: String, CaseIterable {
    case current
    case all

    @MainActor
    var label: String {
        switch self {
        case .current: return "notes.find.scope.current".localized
        case .all: return "notes.find.scope.all".localized
        }
    }

    @MainActor
    var placeholder: String {
        switch self {
        case .current: return "notes.find.placeholder".localized
        case .all: return "notes.find.allPlaceholder".localized
        }
    }
}

/// Find/replace inside the open note.
///
/// AppKit's `usesFindBar` was tried first and dropped: it draws its own bar
/// straight over the text with no background of its own (the note showed
/// through between "Find" and "Done"), and it is English-only regardless of the
/// app's language. This is the same feature in the drawer's own styling.
enum NoteSearch {
    /// Non-overlapping, case-insensitive substring matches.
    /// shortcut: no regex or whole-word matching — a note is a scratchpad.
    static func ranges(of query: String, in text: String) -> [NSRange] {
        guard !query.isEmpty, !text.isEmpty else { return [] }
        let haystack = text as NSString
        var ranges: [NSRange] = []
        var cursor = 0
        while cursor < haystack.length {
            let found = haystack.range(
                of: query,
                options: [.caseInsensitive],
                range: NSRange(location: cursor, length: haystack.length - cursor)
            )
            guard found.location != NSNotFound else { break }
            ranges.append(found)
            cursor = found.location + max(found.length, 1)
        }
        return ranges
    }

    /// Replace every match in one pass, from the back so earlier ranges stay valid.
    static func replacingAll(in text: String, ranges: [NSRange], with replacement: String) -> String {
        let result = NSMutableString(string: text)
        for range in ranges.reversed() {
            result.replaceCharacters(in: range, with: replacement)
        }
        return result as String
    }

    /// Extracts a compact single-line excerpt around the first match in `content`
    /// for cross-note search results, stripping leading Markdown block markers.
    static func contextSnippet(for query: String, in content: String, maxLength: Int = 60) -> String? {
        let trimmedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedQuery.isEmpty, !content.isEmpty, maxLength > 8 else { return nil }
        let primaryNeedle: String = {
            if content.localizedCaseInsensitiveContains(trimmedQuery) {
                return trimmedQuery
            }
            return trimmedQuery
                .split(whereSeparator: { $0.isWhitespace })
                .map(String.init)
                .first(where: { content.localizedCaseInsensitiveContains($0) }) ?? ""
        }()
        guard !primaryNeedle.isEmpty else { return nil }

        for rawLine in content.components(separatedBy: .newlines) {
            guard rawLine.localizedCaseInsensitiveContains(primaryNeedle) else { continue }
            var cleaned = rawLine.trimmingCharacters(in: .whitespaces)
            for prefix in ["- [ ] ", "- [x] ", "- [X] ", "* [ ] ", "* [x] ", "- ", "* ", "+ ", "> "] {
                if cleaned.hasPrefix(prefix) {
                    cleaned.removeFirst(prefix.count)
                    break
                }
            }
            if cleaned.hasPrefix("#") {
                cleaned = String(cleaned.drop(while: { $0 == "#" || $0 == " " || $0 == "\t" }))
            }
            cleaned = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleaned.isEmpty else { continue }
            if cleaned.count <= maxLength {
                return cleaned
            }
            guard let matchRange = cleaned.range(of: primaryNeedle, options: .caseInsensitive) else {
                return String(cleaned.prefix(maxLength - 1)) + "…"
            }
            let matchStartOffset = cleaned.distance(from: cleaned.startIndex, to: matchRange.lowerBound)
            let halfWindow = max(4, (maxLength - primaryNeedle.count) / 2)
            let startOffset = max(0, min(matchStartOffset - halfWindow, max(0, cleaned.count - maxLength)))
            let sliceStart = cleaned.index(cleaned.startIndex, offsetBy: startOffset)
            let sliceEnd = cleaned.index(sliceStart, offsetBy: min(maxLength, cleaned.distance(from: sliceStart, to: cleaned.endIndex)))
            var excerpt = String(cleaned[sliceStart..<sliceEnd])
            if sliceStart > cleaned.startIndex {
                excerpt = "…" + excerpt
            }
            if sliceEnd < cleaned.endIndex {
                excerpt = excerpt + "…"
            }
            return excerpt
        }
        return nil
    }
}

struct NotesFindBarView: View {
    @Binding var query: String
    @Binding var replacement: String
    @Binding var showsReplace: Bool
    let scope: NoteFindScope
    let onScopeChange: (NoteFindScope) -> Void
    let matchCount: Int
    /// 1-based position of the selected match, or 0 when there is none.
    let currentMatch: Int
    var focusTrigger: Int = 0
    let accentColor: Color
    let onPrevious: () -> Void
    let onNext: () -> Void
    let onReplace: () -> Void
    let onReplaceAll: () -> Void
    let onClose: () -> Void
    var onSubmitQuery: (() -> Void)? = nil
    var onMoveResultSelection: ((Int) -> Void)? = nil

    @FocusState private var isQueryFocused: Bool
    @State private var wellTapNonce: Int = 0

    private var effectiveFocusTrigger: Int {
        focusTrigger &+ wellTapNonce
    }

    private var countLabel: String {
        guard !query.isEmpty else { return "" }
        switch scope {
        case .current: return "\(currentMatch)/\(matchCount)"
        // Across notes there is no "current" match to step to: the count is
        // how many notes matched.
        case .all: return "\(matchCount)"
        }
    }
    @Environment(\.colorScheme) private var colorScheme
    private var tokens: PurahSurfaceTokens {
        PurahSurfaceTokens(colorScheme: colorScheme)
    }


    var body: some View {
        VStack(spacing: PurahItemRhythm.rowGap) {
            HStack(spacing: 5) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundColor(accentColor)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        wellTapNonce &+= 1
                        isQueryFocused = true
                    }

                TextField(scope.placeholder, text: $query)
                    .textFieldStyle(.plain)
                    .font(tokens.monoFont(size: 10, weight: .regular))
                    .focused($isQueryFocused)
                    .onSubmit {
                        if let onSubmitQuery {
                            onSubmitQuery()
                        } else if scope == .current {
                            onNext()
                        }
                    }

                if !countLabel.isEmpty {
                    Text(countLabel)
                        .font(.system(size: 8, weight: .semibold, design: .monospaced))
                        .foregroundColor(matchCount == 0 ? tokens.dangerAccent : .secondary)
                        .layoutPriority(1)
                }

                if scope == .current {
                    iconButton("chevron.up", help: "notes.find.previous", action: onPrevious)
                    iconButton("chevron.down", help: "notes.find.next", action: onNext)
                    iconButton(
                        "arrow.left.arrow.right",
                        help: "notes.find.replace",
                        isActive: showsReplace
                    ) {
                        withAnimation(PurahMotionPolicy.microLight) { showsReplace.toggle() }
                    }
                }
                iconButton("xmark", help: "notes.find.close", action: onClose)
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 4)
            .background {
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture {
                        wellTapNonce &+= 1
                        isQueryFocused = true
                    }
            }
            .purahRecessedWell(
                cornerRadius: CGFloat(tokens.geometry.controlRadius),
                isFocused: isQueryFocused,
                accentColor: accentColor
            )
            .purahAutoFocusTextField(trigger: effectiveFocusTrigger, selectAll: true)

            HStack(spacing: 6) {
                scopePicker

                // Replacing across notes would write to every file the query
                // hits. "All notes" is a navigator, not an editor.
                if scope == .current && showsReplace {
                    Image(systemName: "arrow.turn.down.right")
                        .font(.system(size: 8))
                        .foregroundColor(tokens.hudSecondaryInk)

                    TextField("notes.replace.placeholder".localized, text: $replacement)
                        .textFieldStyle(.plain)
                        .font(tokens.bodyFont(size: 10, weight: .regular))
                        .onSubmit {
                            if matchCount > 0 {
                                onReplace()
                            }
                        }

                    Button("notes.find.replace".localized) { onReplace() }
                        .buttonStyle(.plain)
                        .font(tokens.monoFont(size: 9, weight: .semibold))
                        .foregroundColor(accentColor)
                        .disabled(matchCount == 0)

                    Button("notes.find.replaceAll".localized) { onReplaceAll() }
                        .buttonStyle(.plain)
                        .font(tokens.monoFont(size: 9, weight: .semibold))
                        .foregroundColor(accentColor)
                        .disabled(matchCount == 0)
                }

                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, 5)
        .padding(.vertical, 5)
        // An inline tool strip, not a second floating card. The accent wash
        // defines the controls while the drawer material remains the only
        // translucent surface in this part of the panel.
        .background(
            LinearGradient(
                colors: [accentColor.opacity(0.065), tokens.hudPrimaryInk.opacity(0.025)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            ),
            in: RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.controlRadius), style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.controlRadius), style: .continuous)
                .stroke(accentColor.opacity(0.14), lineWidth: 0.6)
        )
        .onAppear {
            if focusTrigger != 0 {
                isQueryFocused = true
            }
        }
        .onChange(of: focusTrigger) { _, newValue in
            if newValue != 0 {
                isQueryFocused = true
            }
        }
        .purahSearchFieldNavigation(
            isEnabled: scope == .all && onMoveResultSelection != nil,
            onMoveUp: { onMoveResultSelection?(-1) },
            onMoveDown: { onMoveResultSelection?(1) }
        )
        .onExitCommand { onClose() }
    }

    private var scopePicker: some View {
        HStack(spacing: 1) {
            ForEach(NoteFindScope.allCases, id: \.self) { candidate in
                Button {
                    onScopeChange(candidate)
                } label: {
                    Text(candidate.label)
                        .font(tokens.bodyFont(size: 8, weight: .semibold))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1.5)
                        .background(
                            RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.controlRadius), style: .continuous)
                                .fill(scope == candidate ? accentColor.opacity(0.18) : Color.clear)
                        )
                        .foregroundColor(scope == candidate ? accentColor : .secondary)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(scope == candidate ? [.isSelected] : [])
            }
        }
        .padding(1)
        .background(
            RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.controlRadius), style: .continuous)
                .fill(tokens.hudPrimaryInk.opacity(0.06))
        )
    }

    private func iconButton(
        _ symbol: String,
        help: String,
        isActive: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 8.5, weight: .bold))
                .foregroundColor(isActive ? accentColor : .secondary)
                .frame(width: 16, height: 14)
                .background(isActive ? accentColor.opacity(0.16) : Color.clear)
                .cornerRadius(CGFloat(tokens.geometry.controlRadius))
        }
        .buttonStyle(.plain)
        .help(help.localized)
        .accessibilityLabel(help.localized)
    }
}
