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
        case shelf
        case scripts
        case terminal
        case music
        case vitals

        public var id: String { rawValue }

        @MainActor
        public var displayName: String {
            switch self {
            case .calendar: return "ai.context.source.calendar".localized
            case .reminders: return "ai.context.source.reminders".localized
            case .clipboard: return "ai.context.source.clipboard".localized
            case .notes: return "ai.context.source.notes".localized
            case .shelf: return "ai.context.source.shelf".localized
            case .scripts: return "ai.context.source.scripts".localized
            case .terminal: return "ai.context.source.terminal".localized
            case .music: return "ai.context.source.music".localized
            case .vitals: return "ai.context.source.vitals".localized
            }
        }

        public var systemIcon: String {
            switch self {
            case .calendar: return "calendar"
            case .reminders: return "checklist"
            case .clipboard: return "doc.on.clipboard"
            case .notes: return "note.text"
            case .shelf: return "tray.and.arrow.down.fill"
            case .scripts: return "terminal.fill"
            case .terminal: return "apple.terminal.fill"
            case .music: return "music.note"
            case .vitals: return "gauge.with.dots.needle.67percent"
            }
        }

        public var podId: String {
            switch self {
            case .calendar: return "calendar"
            case .reminders: return "todo"
            case .clipboard: return "clipboard"
            case .notes: return "notes"
            case .shelf: return "shelf"
            case .scripts: return "scripts"
            case .terminal: return "terminal"
            case .music: return "music"
            case .vitals: return "vitals"
            }
        }

        public static func from(podId: String) -> Source? {
            allCases.first(where: { $0.podId == podId })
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
    public let pluginContributions: [PurahAIContextContribution]
    public let generatedAt: Date

    public init(
        sections: [Section],
        pluginContributions: [PurahAIContextContribution] = [],
        generatedAt: Date = Date()
    ) {
        self.sections = sections
        self.pluginContributions = pluginContributions
        self.generatedAt = generatedAt
    }

    public var isEmpty: Bool {
        sections.allSatisfy { $0.lines.isEmpty }
            && pluginContributions.allSatisfy { $0.isEmpty }
    }

    /// The prompt block. Empty when nothing was enabled, so a request is
    /// byte-identical to one sent before this feature existed.
    public func promptBlock() -> String {
        let filled = sections.filter { !$0.lines.isEmpty }
        let filledPlugins = pluginContributions.filter { !$0.isEmpty }
        guard !filled.isEmpty || !filledPlugins.isEmpty else { return "" }
        var out = "[Workspace context, read-only, gathered just now]"
        for section in filled {
            out += "\n\n\(section.heading)"
            for line in section.lines {
                out += "\n- \(line)"
            }
        }
        for contribution in filledPlugins {
            let lines = AIContextFormatter.pluginContributionLines(contribution)
            guard !lines.isEmpty else { continue }
            let heading = contribution.displayTitle.isEmpty ? contribution.podId : contribution.displayTitle
            out += "\n\n\(heading) [\(contribution.podId)]"
            for line in lines {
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

    /// Converts a plugin's `PurahAIContextContribution` into sanitized, prompt-safe lines.
    public static func pluginContributionLines(_ contribution: PurahAIContextContribution) -> [String] {
        var lines: [String] = []
        let summary = collapsed(contribution.summary, limit: AIContextBuilder.maxLineLength)
        if !summary.isEmpty {
            lines.append("Summary: \(summary)")
        }
        for item in contribution.items.prefix(AIContextBuilder.maxLinesPerSection) {
            let cleaned = collapsed(item, limit: AIContextBuilder.maxLineLength)
            if !cleaned.isEmpty {
                lines.append(cleaned)
            }
        }
        return lines
    }

    /// Formats plugin context contributions directly into a prompt block respecting `characterBudget`.
    public static func pluginContextBlock(
        _ contributions: [PurahAIContextContribution],
        characterBudget: Int = 6_000
    ) -> String {
        let prefs = AIContextPreferences(
            enabledSources: [],
            enabledPluginIds: Set(contributions.map(\.podId)),
            characterBudget: characterBudget
        )
        return AIContextBuilder.build(
            preferences: prefs,
            pluginContributions: contributions
        ).promptBlock()
    }

    /// Formats all plugin-declared AI actions into concise, structured prompt documentation
    /// so the model can propose `plugin_action` drafts for any mounted built-in, C-ABI, or JS pod.
    public static func pluginActionsPromptBlock(_ actions: [PurahAIActionDescriptor]) -> String {
        guard !actions.isEmpty else { return "" }
        var lines: [String] = [
            "Installed plugin actions (propose via kind \"plugin_action\" when the user asks for them):"
        ]
        for action in actions {
            let pod = collapsed(action.podId, limit: 64)
            let act = collapsed(action.actionId, limit: 64)
            let title = collapsed(action.title, limit: 80)
            let desc = collapsed(action.description, limit: 160)
            let params = collapsed(action.resolvedParametersHint, limit: 180)
            let approvalTag = action.requiresApproval ? "requires user approval" : "auto-ready"
            var entry = "- podId=\"\(pod)\", actionId=\"\(act)\" (\(title)): \(desc)"
            if !params.isEmpty && params != "{}" {
                entry += " | parameters: \(params)"
            }
            entry += " [\(approvalTag)]"
            lines.append(entry)
        }
        return lines.joined(separator: "\n")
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
        AIRoleCapabilityPolicy.resolve(for: role, action: action).attachesWorkspaceContext
    }
}

/// Which sources the person allowed, and how much of each to send.
public struct AIContextPreferences: Codable, Sendable, Equatable {
    public var enabledSources: Set<AIContextSnapshot.Source>
    /// Additional pod IDs (external C-ABI / JS plugins or custom pods) opted into AI context.
    public var enabledPluginIds: Set<String>
    /// Total characters the workspace block may occupy in a prompt.
    public var characterBudget: Int

    public init(
        enabledSources: Set<AIContextSnapshot.Source> = [],
        enabledPluginIds: Set<String> = [],
        characterBudget: Int = 6_000
    ) {
        self.enabledSources = enabledSources
        self.enabledPluginIds = enabledPluginIds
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

    public func isPluginEnabled(_ podId: String) -> Bool {
        if let builtInSource = AIContextSnapshot.Source.from(podId: podId) {
            return enabledSources.contains(builtInSource) || enabledPluginIds.contains(podId)
        }
        return enabledPluginIds.contains(podId)
    }

    public mutating func setPluginEnabled(_ enabled: Bool, for podId: String) {
        if let builtInSource = AIContextSnapshot.Source.from(podId: podId) {
            setEnabled(enabled, for: builtInSource)
            if !enabled {
                enabledPluginIds.remove(podId)
            }
            return
        }
        if enabled {
            enabledPluginIds.insert(podId)
        } else {
            enabledPluginIds.remove(podId)
        }
    }

    public var allEnabledPodIds: Set<String> {
        var ids = enabledPluginIds
        for source in enabledSources {
            ids.insert(source.podId)
        }
        return ids
    }

    public var hasAnyEnabledSource: Bool {
        !enabledSources.isEmpty || !enabledPluginIds.isEmpty
    }

    private enum CodingKeys: String, CodingKey {
        case enabledSources, enabledPluginIds, characterBudget
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let raw = try container.decodeIfPresent([String].self, forKey: .enabledSources) ?? []
        self.enabledSources = Set(raw.compactMap(AIContextSnapshot.Source.init(rawValue:)))
        let rawPlugins = try container.decodeIfPresent([String].self, forKey: .enabledPluginIds) ?? []
        self.enabledPluginIds = Set(rawPlugins.filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty })
        let budget = try container.decodeIfPresent(Int.self, forKey: .characterBudget) ?? 6_000
        self.characterBudget = max(500, budget)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(enabledSources.map(\.rawValue).sorted(), forKey: .enabledSources)
        if !enabledPluginIds.isEmpty {
            try container.encode(enabledPluginIds.sorted(), forKey: .enabledPluginIds)
        }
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
        pluginContributions: [PurahAIContextContribution] = [],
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

        var sanitizedPlugins: [PurahAIContextContribution] = []
        for contribution in pluginContributions where preferences.isPluginEnabled(contribution.podId) {
            let cleanedSummary = sanitizeLine(contribution.summary)
            let cleanedItems = Array(
                contribution.items
                    .map { sanitizeLine($0) }
                    .filter { !$0.isEmpty }
                    .prefix(maxLinesPerSection)
            )
            let sanitized = PurahAIContextContribution(
                podId: contribution.podId,
                displayTitle: sanitizeLine(contribution.displayTitle.isEmpty ? contribution.podId : contribution.displayTitle),
                summary: cleanedSummary,
                items: cleanedItems,
                updatedAt: contribution.updatedAt
            )
            if !sanitized.isEmpty {
                sanitizedPlugins.append(sanitized)
            }
        }

        let (trimmedSections, trimmedPlugins) = trim(
            sections: sections,
            pluginContributions: sanitizedPlugins,
            to: preferences.characterBudget
        )
        return AIContextSnapshot(
            sections: trimmedSections,
            pluginContributions: trimmedPlugins,
            generatedAt: now
        )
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
    /// Plugin sections and later built-in sections give way first, so the
    /// primary schedule context is the last thing to disappear.
    static func trim(
        sections: [AIContextSnapshot.Section],
        pluginContributions: [PurahAIContextContribution] = [],
        to budget: Int
    ) -> ([AIContextSnapshot.Section], [PurahAIContextContribution]) {
        var workingSections = sections
        var workingPlugins = pluginContributions
        while promptLength(workingSections, pluginContributions: workingPlugins) > budget {
            if let lastPluginIndex = workingPlugins.lastIndex(where: { !$0.items.isEmpty || !$0.summary.isEmpty }) {
                var plugin = workingPlugins[lastPluginIndex]
                if !plugin.items.isEmpty {
                    plugin.items.removeLast()
                } else {
                    plugin.summary = ""
                }
                workingPlugins[lastPluginIndex] = plugin
                continue
            }
            guard let lastIndex = workingSections.lastIndex(where: { !$0.lines.isEmpty }) else {
                break
            }
            var section = workingSections[lastIndex]
            var lines = section.lines
            lines.removeLast()
            section = AIContextSnapshot.Section(
                source: section.source,
                heading: section.heading,
                lines: lines
            )
            workingSections[lastIndex] = section
        }
        return (workingSections, workingPlugins.filter { !$0.isEmpty })
    }

    static func promptLength(
        _ sections: [AIContextSnapshot.Section],
        pluginContributions: [PurahAIContextContribution] = []
    ) -> Int {
        AIContextSnapshot(
            sections: sections,
            pluginContributions: pluginContributions
        ).promptBlock().count
    }
}
