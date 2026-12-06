import Foundation

/// A read-only picture of the person's Purah workspace, assembled only from
/// sources they enabled. Nothing here writes, and nothing is collected unless
/// its switch is on.
public struct AIContextSnapshot: Sendable, Equatable {
    public enum Source: String, Codable, Sendable, CaseIterable, Identifiable {
        case calendar
        case reminders
        case clipboard
        case notes
        case vitals

        public var id: String { rawValue }

        @MainActor
        public var displayName: String {
            switch self {
            case .calendar: return "ai.context.source.calendar".localized
            case .reminders: return "ai.context.source.reminders".localized
            case .clipboard: return "ai.context.source.clipboard".localized
            case .notes: return "ai.context.source.notes".localized
            case .vitals: return "ai.context.source.vitals".localized
            }
        }

        public var systemIcon: String {
            switch self {
            case .calendar: return "calendar"
            case .reminders: return "checklist"
            case .clipboard: return "doc.on.clipboard"
            case .notes: return "note.text"
            case .vitals: return "gauge.with.dots.needle.67percent"
            }
        }
    }

    public struct Section: Sendable, Equatable {
        public let source: Source
        public let heading: String
        public let lines: [String]

        public init(source: Source, heading: String, lines: [String]) {
            self.source = source
            self.heading = heading
            self.lines = lines
        }
    }

    public let sections: [Section]
    public let generatedAt: Date

    public init(sections: [Section], generatedAt: Date = Date()) {
        self.sections = sections
        self.generatedAt = generatedAt
    }

    public var isEmpty: Bool {
        sections.allSatisfy { $0.lines.isEmpty }
    }

    /// The prompt block. Empty when nothing was enabled, so a request is
    /// byte-identical to one sent before this feature existed.
    public func promptBlock() -> String {
        let filled = sections.filter { !$0.lines.isEmpty }
        guard !filled.isEmpty else { return "" }
        var out = "[Workspace context, read-only, gathered just now]"
        for section in filled {
            out += "\n\n\(section.heading)"
            for line in section.lines {
                out += "\n- \(line)"
            }
        }
        out += "\n[End of workspace context]"
        return out
    }
}

/// Turns a pod's stored values into one prompt-safe line.
///
/// The first version sent only a type and a timestamp for clipboard items and
/// only a title for notes, which made the switch look on while the model saw
/// nothing it could answer with. Content is capped and whitespace-collapsed so
/// a pasted document cannot break the block or eat the whole budget.
public enum AIContextFormatter {
    private static func formatPromptTimestamp(_ date: Date) -> String {
        var rawTime = time_t(date.timeIntervalSince1970)
        var localTime = tm()
        localtime_r(&rawTime, &localTime)
        let year = Int(localTime.tm_year) + 1900
        let month = Int(localTime.tm_mon) + 1
        let day = Int(localTime.tm_mday)
        let hour = Int(localTime.tm_hour)
        let minute = Int(localTime.tm_min)
        return String(format: "%04d-%02d-%02d %02d:%02d", year, month, day, hour, minute)
    }

    public static func clipboardLine(_ item: ClipboardItem) -> String {
        let stamp = formatPromptTimestamp(item.timestamp)
        switch item.type {
        case .text(let text):
            let body = collapsed(text, limit: 100)
            return body.isEmpty ? "Empty text at \(stamp)" : "Text \"\(body)\" at \(stamp)"
        case .color(let hex, _, _, _, _):
            return "Color \(hex.uppercased()) at \(stamp)"
        case .image(_, _, let width, let height, let bytes):
            return "Image \(width)x\(height), \(max(bytes / 1024, 1)) KB at \(stamp)"
        }
    }

    public static func noteLine(_ note: NoteDocument) -> String {
        let tag = note.tag.isEmpty ? "" : " [\(note.tag)]"
        let body = collapsed(note.content, limit: 100)
        if body.isEmpty {
            return "\(note.title)\(tag)"
        }
        return "\(note.title)\(tag): \(body)"
    }

    static func collapsed(_ text: String, limit: Int) -> String {
        let maxSampleBytes = max(limit * 8, 1_024)
        let wasTruncated = text.utf8.count > maxSampleBytes
        let sample = wasTruncated ? String(text.purahSafeUTF8Prefix(maxBytes: maxSampleBytes)) : text
        let joined = sample
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        if joined.count > limit {
            return String(joined.prefix(limit)) + "…"
        }
        return wasTruncated ? (joined + "…") : joined
    }
}

/// Decides which turns may carry workspace context.
///
/// Transform roles (translate, polish, grammar) must return only the text they
/// were handed. A calendar line in that request either leaks into the answer
/// or is discarded by the prompt's own output rules, so the switch stays off
/// for those turns regardless of what the person enabled.
public enum AIContextInjection {
    public static func shouldAttach(
        role: AIRolePreset?,
        action: AIQuickActionType?
    ) -> Bool {
        !(role?.isTransform ?? action?.isTransform ?? false)
    }
}

/// Which sources the person allowed, and how much of each to send.
public struct AIContextPreferences: Codable, Sendable, Equatable {
    public var enabledSources: Set<AIContextSnapshot.Source>
    /// Total characters the workspace block may occupy in a prompt.
    public var characterBudget: Int

    public init(
        enabledSources: Set<AIContextSnapshot.Source> = [],
        characterBudget: Int = 6_000
    ) {
        self.enabledSources = enabledSources
        self.characterBudget = max(500, characterBudget)
    }

    public func isEnabled(_ source: AIContextSnapshot.Source) -> Bool {
        enabledSources.contains(source)
    }

    public mutating func setEnabled(_ enabled: Bool, for source: AIContextSnapshot.Source) {
        if enabled {
            enabledSources.insert(source)
        } else {
            enabledSources.remove(source)
        }
    }

    private enum CodingKeys: String, CodingKey {
        case enabledSources, characterBudget
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let raw = try container.decodeIfPresent([String].self, forKey: .enabledSources) ?? []
        self.enabledSources = Set(raw.compactMap(AIContextSnapshot.Source.init(rawValue:)))
        let budget = try container.decodeIfPresent(Int.self, forKey: .characterBudget) ?? 6_000
        self.characterBudget = max(500, budget)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(enabledSources.map(\.rawValue).sorted(), forKey: .enabledSources)
        try container.encode(characterBudget, forKey: .characterBudget)
    }
}

/// Builds a snapshot from already-read values.
///
/// The collectors live in the UI layer because that is where the pod states
/// are. This type owns the shaping, the truncation and the ordering so every
/// collector produces the same prompt format and the same budget behaviour.
public enum AIContextBuilder {
    public static let maxLinesPerSection = 12
    public static let maxLineLength = 220

    public static func build(
        preferences: AIContextPreferences,
        calendar: [String]? = nil,
        reminders: [String]? = nil,
        clipboard: [String]? = nil,
        notes: [String]? = nil,
        vitals: [String]? = nil,
        now: Date = Date()
    ) -> AIContextSnapshot {
        var sections: [AIContextSnapshot.Section] = []

        func add(_ source: AIContextSnapshot.Source, heading: String, lines: [String]?) {
            guard preferences.isEnabled(source), let lines, !lines.isEmpty else { return }
            let cleaned = lines
                .map { sanitizeLine($0) }
                .filter { !$0.isEmpty }
                .prefix(maxLinesPerSection)
            sections.append(
                AIContextSnapshot.Section(source: source, heading: heading, lines: Array(cleaned))
            )
        }

        add(.calendar, heading: "Calendar, next events", lines: calendar)
        add(.reminders, heading: "Reminders, still open", lines: reminders)
        add(.clipboard, heading: "Recent clipboard items", lines: clipboard)
        add(.notes, heading: "Recent notes", lines: notes)
        add(.vitals, heading: "System vitals", lines: vitals)

        let trimmed = trim(sections: sections, to: preferences.characterBudget)
        return AIContextSnapshot(sections: trimmed, generatedAt: now)
    }

    static func sanitizeLine(_ line: String) -> String {
        let maxSampleBytes = max(maxLineLength * 8, 1_024)
        let wasTruncated = line.utf8.count > maxSampleBytes
        let sample = wasTruncated ? String(line.purahSafeUTF8Prefix(maxBytes: maxSampleBytes)) : line
        let collapsed = sample
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        if collapsed.count > maxLineLength {
            return String(collapsed.prefix(maxLineLength)) + "…"
        }
        return wasTruncated ? (collapsed + "…") : collapsed
    }

    /// Drops lines from the end of each section until the whole block fits.
    /// Later sections give way first, so the calendar the person opened the
    /// drawer for is the last thing to disappear.
    static func trim(
        sections: [AIContextSnapshot.Section],
        to budget: Int
    ) -> [AIContextSnapshot.Section] {
        var working = sections
        while promptLength(working) > budget {
            guard let lastIndex = working.lastIndex(where: { !$0.lines.isEmpty }) else {
                break
            }
            var section = working[lastIndex]
            var lines = section.lines
            lines.removeLast()
            section = AIContextSnapshot.Section(
                source: section.source,
                heading: section.heading,
                lines: lines
            )
            working[lastIndex] = section
        }
        return working
    }

    static func promptLength(_ sections: [AIContextSnapshot.Section]) -> Int {
        AIContextSnapshot(sections: sections).promptBlock().count
    }
}
