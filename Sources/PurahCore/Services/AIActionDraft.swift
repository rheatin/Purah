// Sources/PurahCore/Services/AIActionDraft.swift
import Foundation

/// What the assistant proposes to write or execute, in the shape the host can
/// actually approve and perform. Nothing here mutates state; a draft is a value
/// until the person presses Save / Run.
public struct AIActionDraft: Codable, Equatable, Sendable, Identifiable {
    public enum Kind: String, Codable, Sendable {
        case event
        case task
        case note
        case noteUpdate = "note_update"
        case pluginAction = "plugin_action"
        /// Put text on the clipboard (or hand it to the Clipboard pod).
        case clipboard
        /// Run a shell command, once the person confirms it.
        case shell
    }

    public let id: UUID
    public var kind: Kind
    public var title: String
    /// Events: the start. Tasks: the due date. `nil` for a task with no date.
    /// Notes and plugin actions ignore it.
    public var start: Date?
    /// Events only. `nil` means "one hour after start".
    public var end: Date?
    public var allDay: Bool
    public var notes: String?
    /// Event calendar title, or reminders list title.
    public var container: String?
    /// Target pod identifier for `.pluginAction` drafts.
    public var podId: String?
    /// Target action identifier declared by `podId` for `.pluginAction` drafts.
    public var actionId: String?
    /// Key-value parameters forwarded to `PurahPluginAIBridge.executeAction(...)`.
    public var parameters: [String: String]
    /// The command a `.shell` draft proposes to run. Optional and decoded
    /// tolerantly so drafts written before shell support still load.
    public var command: String? = nil
    /// Optional target document identifier for `.noteUpdate` drafts.
    public var targetId: String? = nil

    public init(
        id: UUID = UUID(),
        kind: Kind,
        title: String,
        start: Date? = nil,
        end: Date? = nil,
        allDay: Bool = false,
        notes: String? = nil,
        container: String? = nil,
        podId: String? = nil,
        actionId: String? = nil,
        parameters: [String: String] = [:],
        command: String? = nil,
        targetId: String? = nil
    ) {
        self.id = id
        self.kind = kind
        self.title = title
        self.start = start
        self.end = end
        self.allDay = allDay
        self.notes = notes
        self.container = container
        self.podId = podId
        self.actionId = actionId
        self.parameters = parameters
        self.command = command
        self.targetId = targetId
    }

    private enum CodingKeys: String, CodingKey {
        case id, kind, title, start, end, allDay, notes, container, podId, actionId, parameters, command, targetId
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        self.kind = try container.decode(Kind.self, forKey: .kind)
        self.title = try container.decode(String.self, forKey: .title)
        self.start = try container.decodeIfPresent(Date.self, forKey: .start)
        self.end = try container.decodeIfPresent(Date.self, forKey: .end)
        self.allDay = try container.decodeIfPresent(Bool.self, forKey: .allDay) ?? false
        self.notes = try container.decodeIfPresent(String.self, forKey: .notes)
        self.container = try container.decodeIfPresent(String.self, forKey: .container)
        self.podId = try container.decodeIfPresent(String.self, forKey: .podId)
        self.actionId = try container.decodeIfPresent(String.self, forKey: .actionId)
        self.parameters = try container.decodeIfPresent([String: String].self, forKey: .parameters) ?? [:]
        self.command = try container.decodeIfPresent(String.self, forKey: .command)
        self.targetId = try container.decodeIfPresent(String.self, forKey: .targetId)
    }

    /// What Save actually writes, so an event with no end still has one.
    public var resolvedEnd: Date? {
        guard kind == .event, let start else { return nil }
        return end ?? start.addingTimeInterval(allDay ? 86_400 : 3600)
    }
}

/// Why a draft could not be written to the person's Calendar or Reminders.
public enum AIActionWriteError: LocalizedError, Equatable {
    case accessDenied
    case noWritableContainer(String?)
    case saveFailed(String)
    /// EventKit accepted the write but the read-back could not confirm it.
    /// "Could not save" would be a stronger claim than the evidence supports.
    case unconfirmed(String)

    public var errorDescription: String? {
        switch self {
        case .accessDenied:
            return "Purah has no permission to write to Calendar or Reminders."
        case .noWritableContainer(let name):
            return name.map { "No writable calendar or list named “\($0)”." }
                ?? "There is no writable calendar or list to save into."
        case .saveFailed(let reason):
            return "Could not save: \(reason)"
        case .unconfirmed(let message):
            return message
        }
    }
}

/// Turns assistant action proposals into structured drafts under a strict contract.
///
/// Supports both single actions and multi-action responses (multiple `purah-action`
/// fenced blocks or a JSON array inside one `purah-action` block), including
/// open `plugin_action` drafts routed through `PurahPluginAIBridge`.
public enum AIActionDraftParser {

    /// The fence info string the model is told to use, and the only label that
    /// makes a block a draft.
    public static let actionFenceTag = "purah-action"

    public enum Failure: LocalizedError, Equatable {
        case notJSON
        case missingTitle
        case eventWithoutStart
        case badDate(String)
        case missingPluginActionTarget
        case unknownKind(String)
        case missingContent(String)

        public var errorDescription: String? {
            switch self {
            case .notJSON:
                return "The assistant did not answer with a draft."
            case .missingTitle:
                return "The draft has no title."
            case .eventWithoutStart:
                return "The draft has no start time."
            case .badDate(let raw):
                return "The draft's date could not be read: \(raw)"
            case .missingPluginActionTarget:
                return "The plugin action draft is missing podId or actionId."
            case .unknownKind(let raw):
                return raw.isEmpty
                    ? "The draft does not say what kind of action it is."
                    : "The draft's action kind is not supported: \(raw)"
            case .missingContent(let field):
                return "The draft is missing its \(field)."
            }
        }
    }

    /// What the assistant is told, appended to the ordinary Ask prompt.
    ///
    /// The answer stays prose and proposed actions ride along in one or more
    /// `purah-action` fenced blocks. When installed plugins declare AI actions
    /// via `PurahPluginAIBridge`, those capabilities are appended dynamically so
    /// the assistant can act on built-in, C-ABI, and JS plugins alike.
    public static func instructions(
        now: Date = Date(),
        timeZone: TimeZone = .current,
        pluginActions: [PurahAIActionDescriptor] = []
    ) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyy-MM-dd HH:mm (EEEE)"
        let stamp = formatter.string(from: now)
        let zone = timeZone.identifier

        var text = """
        Personal assistant actions
        The current date and time is \(stamp), time zone \(zone).

        When — and only when — the person is asking you to create an entry or run an action in one of their pods, add one or more fenced blocks after your answer (or a JSON array inside a single block when proposing multiple actions):
        ```purah-action
        {"kind":"event","title":"…","start":"ISO-8601 with offset","end":"ISO-8601 with offset","allDay":false,"notes":"…","container":"calendar name or null"}
        ```
        or, for a reminder or to-do:
        ```purah-action
        {"kind":"task","title":"…","start":"ISO-8601 due date or null","notes":"…","container":"list name or null"}
        ```
        or, to save a note:
        ```purah-action
        {"kind":"note","title":"…","notes":"markdown body"}
        ```
        or, to update an existing or pinned Living Note in-place:
        ```purah-action
        {"kind":"note_update","targetId":"optional note id","title":"…","notes":"updated markdown body"}
        ```
        or, to put text on the clipboard:
        ```purah-action
        {"kind":"clipboard","title":"short label","text":"the text to copy"}
        ```
        or, to run a shell command:
        ```purah-action
        {"kind":"shell","title":"short confirmation title","command":"the command to run","notes":"why, or null"}
        ```
        or, to invoke any installed plugin action:
        ```purah-action
        {"kind":"plugin_action","podId":"…","actionId":"…","title":"short confirmation title","parameters":{"key":"value"}}
        ```

        Rules:
        1. Answer normally in prose first; each block is a proposal the person confirms, not the answer itself.
        2. Resolve relative dates ("明天", "周五下午三点", "next Tuesday") against the current date above.
        3. Use "task" for a reminder or a to-do, "event" for time blocked on a calendar, "note" when the person wants something written down, "note_update" to evolve an existing or pinned `<pinned_living_note>` in-place, "clipboard" when they want text copied to the clipboard, "shell" when they explicitly ask for a command to be run, and "plugin_action" for any installed plugin capability below.
        4. When the person asks for multiple things at once (e.g. an event, a reminder, and a plugin action), emit one action per item so each gets its own approval card.
        5. Never invent a calendar, list, podId, or actionId; use null when the person does not name a calendar or list.
        6. Omit the block entirely when the person is not asking for an action.
        """

        let sortedActions = pluginActions.sorted { lhs, rhs in
            if lhs.id != rhs.id { return lhs.id < rhs.id }
            return lhs.title < rhs.title
        }
        let pluginBlock = AIContextFormatter.pluginActionsPromptBlock(sortedActions)
        if !pluginBlock.isEmpty {
            text += "\n\n" + pluginBlock
        }
        return text
    }

    /// Turn-invariant action draft contract with zero clock or date interpolation,
    /// sorting `pluginActions` deterministically by `id` so the system prompt prefix
    /// stays byte-identical across turns.
    public static func staticInstructions(
        pluginActions: [PurahAIActionDescriptor] = []
    ) -> String {
        var text = """
        Personal assistant actions

        When — and only when — the person is asking you to create an entry or run an action in one of their pods, add one or more fenced blocks after your answer (or a JSON array inside a single block when proposing multiple actions):
        ```purah-action
        {"kind":"event","title":"…","start":"ISO-8601 with offset","end":"ISO-8601 with offset","allDay":false,"notes":"…","container":"calendar name or null"}
        ```
        or, for a reminder or to-do:
        ```purah-action
        {"kind":"task","title":"…","start":"ISO-8601 due date or null","notes":"…","container":"list name or null"}
        ```
        or, to save a note:
        ```purah-action
        {"kind":"note","title":"…","notes":"markdown body"}
        ```
        or, to update an existing or pinned Living Note in-place:
        ```purah-action
        {"kind":"note_update","targetId":"optional note id","title":"…","notes":"updated markdown body"}
        ```
        or, to put text on the clipboard:
        ```purah-action
        {"kind":"clipboard","title":"short label","text":"the text to copy"}
        ```
        or, to run a shell command:
        ```purah-action
        {"kind":"shell","title":"short confirmation title","command":"the command to run","notes":"why, or null"}
        ```
        or, to invoke any installed plugin action:
        ```purah-action
        {"kind":"plugin_action","podId":"…","actionId":"…","title":"short confirmation title","parameters":{"key":"value"}}
        ```

        Rules:
        1. Answer normally in prose first; each block is a proposal the person confirms, not the answer itself.
        2. Resolve relative dates ("明天", "周五下午三点", "next Tuesday") against the current date and time provided in the latest turn context.
        3. Use "task" for a reminder or a to-do, "event" for time blocked on a calendar, "note" when the person wants something written down, "note_update" to evolve an existing or pinned `<pinned_living_note>` in-place, "clipboard" when they want text copied to the clipboard, "shell" when they explicitly ask for a command to be run, and "plugin_action" for any installed plugin capability below.
        4. When the person asks for multiple things at once (e.g. an event, a reminder, and a plugin action), emit one action per item so each gets its own approval card.
        5. Never invent a calendar, list, podId, or actionId; use null when the person does not name a calendar or list.
        6. Omit the block entirely when the person is not asking for an action.
        """

        let sortedActions = pluginActions.sorted { lhs, rhs in
            if lhs.id != rhs.id { return lhs.id < rhs.id }
            return lhs.title < rhs.title
        }
        let pluginBlock = AIContextFormatter.pluginActionsPromptBlock(sortedActions)
        if !pluginBlock.isEmpty {
            text += "\n\n" + pluginBlock
        }
        return text
    }

    /// Dynamic per-turn clock anchor placed in the outgoing user message envelope
    /// so relative dates resolve accurately without invalidating the static system prefix.
    public static func clockContextLine(
        now: Date = Date(),
        timeZone: TimeZone = .current
    ) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyy-MM-dd HH:mm (EEEE)"
        let stamp = formatter.string(from: now)
        let zone = timeZone.identifier
        return "[Current date and time: \(stamp), time zone \(zone)]"
    }

    /// The first draft inside an ordinary answer, if it carries one.
    public static func extract(from answer: String, timeZone: TimeZone = .current) -> AIActionDraft? {
        extractAll(from: answer, timeZone: timeZone).first
    }

    /// Every valid draft carried inside `purah-action` fenced blocks in `answer`.
    ///
    /// Supports both multiple separate `purah-action` blocks and a JSON array
    /// of action objects inside a single `purah-action` block.
    /// Only a `purah-action` fence counts: an answer that merely contains JSON,
    /// a table or an ICS sample is never treated as a proposal.
    public static func extractAll(from answer: String, timeZone: TimeZone = .current) -> [AIActionDraft] {
        let blocks = allActionBlockLines(answer)
        guard !blocks.isEmpty else { return [] }
        var drafts: [AIActionDraft] = []
        for block in blocks {
            let body = block.body.joined(separator: "\n")
            if let parsed = try? parseAll(body, timeZone: timeZone) {
                drafts.append(contentsOf: parsed)
            }
        }
        return drafts
    }

    /// The answer without any `purah-action` fenced blocks, for display and copy.
    public static func strippingActionBlock(from answer: String) -> String {
        let blocks = allActionBlockLines(answer)
        guard !blocks.isEmpty else { return answer }
        var lines = answer.components(separatedBy: .newlines)
        // Remove in reverse order so earlier indices stay valid.
        for block in blocks.reversed() {
            let upper = block.close < lines.count ? block.close + 1 : lines.count
            guard block.open < upper, upper <= lines.count else { continue }
            lines.removeSubrange(block.open..<upper)
        }
        return lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func allActionBlockLines(
        _ answer: String
    ) -> [(body: [String], open: Int, close: Int)] {
        let lines = answer.components(separatedBy: .newlines)
        let isFence: (String) -> Bool = {
            $0.trimmingCharacters(in: .whitespaces).hasPrefix("```")
        }
        let isActionOpen: (String) -> Bool = {
            $0.trimmingCharacters(in: .whitespaces).lowercased()
                .hasPrefix("```" + actionFenceTag)
        }

        var blocks: [(body: [String], open: Int, close: Int)] = []
        var cursor = 0
        while cursor < lines.count {
            if isActionOpen(lines[cursor]) {
                let open = cursor
                let searchStart = open + 1
                let close: Int
                if searchStart < lines.count,
                   let foundClose = lines[searchStart...].firstIndex(where: isFence) {
                    close = foundClose
                } else {
                    close = lines.count
                }
                let body = searchStart <= close ? Array(lines[searchStart..<close]) : []
                blocks.append((body: body, open: open, close: close))
                cursor = close < lines.count ? close + 1 : lines.count
            } else {
                cursor += 1
            }
        }
        return blocks
    }

    /// Parses either a single JSON action object or a JSON array of action objects
    /// (bare or wrapped in a ```json / ```purah-action fence).
    public static func parseAll(_ raw: String, timeZone: TimeZone = .current) throws -> [AIActionDraft] {
        let text = stripFences(raw).trimmingCharacters(in: .whitespacesAndNewlines)
        guard let data = text.data(using: .utf8),
              let jsonObject = try? JSONSerialization.jsonObject(with: data) else {
            throw Failure.notJSON
        }

        if let envelope = jsonObject as? [String: Any] {
            return [try parseEnvelope(envelope, timeZone: timeZone)]
        }

        if let array = jsonObject as? [[String: Any]] {
            var drafts: [AIActionDraft] = []
            for item in array {
                if let draft = try? parseEnvelope(item, timeZone: timeZone) {
                    drafts.append(draft)
                }
            }
            guard !drafts.isEmpty else { throw Failure.notJSON }
            return drafts
        }

        throw Failure.notJSON
    }

    /// Accepts a bare object, or one wrapped in a ```json / ```purah-action
    /// fence — models add fences on their own often enough that refusing them
    /// would fail the first attempt every time.
    public static func parse(_ raw: String, timeZone: TimeZone = .current) throws -> AIActionDraft {
        let text = stripFences(raw).trimmingCharacters(in: .whitespacesAndNewlines)
        guard let data = text.data(using: .utf8),
              let envelope = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { throw Failure.notJSON }

        return try parseEnvelope(envelope, timeZone: timeZone)
    }

    private static func parseEnvelope(
        _ envelope: [String: Any],
        timeZone: TimeZone
    ) throws -> AIActionDraft {
        let rawKind = (envelope["kind"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let kind: AIActionDraft.Kind
        switch rawKind {
        case "event": kind = .event
        case "task": kind = .task
        case "note": kind = .note
        case "note_update", "noteupdate": kind = .noteUpdate
        case "plugin_action", "pluginaction", "plugin": kind = .pluginAction
        case "clipboard": kind = .clipboard
        case "shell": kind = .shell
        default:
            // An unknown kind used to be graded as an event, which turned a
            // typo (or a kind this build does not know yet) into a calendar
            // entry nobody asked for. Refuse it instead.
            throw Failure.unknownKind(rawKind ?? "")
        }

        if kind == .pluginAction {
            let podId = (envelope["podId"] as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let actionId = (envelope["actionId"] as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !podId.isEmpty, !actionId.isEmpty else {
                throw Failure.missingPluginActionTarget
            }
            let explicitTitle = (envelope["title"] as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if envelope["title"] != nil && explicitTitle.isEmpty {
                throw Failure.missingTitle
            }
            let resolvedTitle = explicitTitle.isEmpty ? "\(podId): \(actionId)" : explicitTitle
            let parameters = stringifyParameters(envelope["parameters"])
            return AIActionDraft(
                kind: .pluginAction,
                title: resolvedTitle,
                notes: (envelope["notes"] as? String).flatMap { $0.isEmpty ? nil : $0 },
                podId: podId,
                actionId: actionId,
                parameters: parameters
            )
        }

        let explicitTitle = (envelope["title"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        if kind == .noteUpdate {
            let rawTargetId = (envelope["targetId"] as? String)
                ?? (envelope["noteId"] as? String)
                ?? (envelope["note_id"] as? String)
            let trimmedTargetId = rawTargetId?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let resolvedTargetId: String? = trimmedTargetId.isEmpty ? nil : trimmedTargetId
            let rawBody = (envelope["notes"] as? String) ?? (envelope["content"] as? String) ?? ""
            guard !rawBody.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw Failure.missingContent("notes")
            }
            if explicitTitle.isEmpty && resolvedTargetId == nil {
                throw Failure.missingTitle
            }
            let resolvedTitle = explicitTitle.isEmpty
                ? Self.derivedTitle(from: rawBody, fallback: "Update Note")
                : explicitTitle
            return AIActionDraft(
                kind: .noteUpdate,
                title: resolvedTitle,
                notes: rawBody,
                targetId: resolvedTargetId
            )
        }

        // Clipboard drafts carry their payload in `text` (or `notes`); the
        // title is optional and derived from the payload when absent.
        if kind == .clipboard {
            let rawText = (envelope["text"] as? String) ?? (envelope["notes"] as? String) ?? ""
            let content = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !content.isEmpty else { throw Failure.missingContent("text") }
            let resolvedTitle = explicitTitle.isEmpty
                ? Self.derivedTitle(from: content, fallback: "Clipboard")
                : explicitTitle
            return AIActionDraft(
                kind: .clipboard,
                title: resolvedTitle,
                notes: rawText
            )
        }

        // Shell drafts read `command`; the title is optional and derived from
        // the first line of the command when absent.
        if kind == .shell {
            let rawCommand = (envelope["command"] as? String) ?? ""
            let command = rawCommand.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !command.isEmpty else { throw Failure.missingContent("command") }
            let resolvedTitle = explicitTitle.isEmpty
                ? Self.derivedTitle(from: command, fallback: "Run command")
                : explicitTitle
            return AIActionDraft(
                kind: .shell,
                title: resolvedTitle,
                notes: (envelope["notes"] as? String).flatMap { $0.isEmpty ? nil : $0 },
                command: command
            )
        }

        let title = explicitTitle
        guard !title.isEmpty else { throw Failure.missingTitle }

        // Tasks read the date from `start` too, so one field name covers both.
        let startRaw = (envelope["start"] as? String) ?? (envelope["due"] as? String)
        let start = try startRaw.map { try parseDate($0, timeZone: timeZone) }
        let endRaw = envelope["end"] as? String
        let end = try endRaw.map { try parseDate($0, timeZone: timeZone) }

        if kind == .event, start == nil { throw Failure.eventWithoutStart }

        return AIActionDraft(
            kind: kind,
            title: title,
            start: start,
            end: end,
            allDay: (envelope["allDay"] as? Bool) ?? false,
            notes: (envelope["notes"] as? String).flatMap { $0.isEmpty ? nil : $0 },
            container: (envelope["container"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        )
    }

    /// A short one-line label taken from the draft's own content, used when the
    /// model omitted `title`.
    private static func derivedTitle(from text: String, fallback: String) -> String {
        let firstLine = text
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first(where: { !$0.isEmpty }) ?? ""
        guard !firstLine.isEmpty else { return fallback }
        return firstLine.count > 40 ? String(firstLine.prefix(39)) + "…" : firstLine
    }

    private static func stringifyParameters(_ raw: Any?) -> [String: String] {
        guard let dict = raw as? [String: Any] else { return [:] }
        var out: [String: String] = [:]
        for (key, value) in dict {
            if let str = value as? String {
                out[key] = str
            } else if let num = value as? NSNumber {
                // Distinguish JSON booleans from numbers (`CFBooleanGetTypeID`).
                if CFGetTypeID(num) == CFBooleanGetTypeID() {
                    out[key] = num.boolValue ? "true" : "false"
                } else {
                    out[key] = num.stringValue
                }
            } else if value is NSNull {
                continue
            } else if JSONSerialization.isValidJSONObject(value),
                      let data = try? JSONSerialization.data(withJSONObject: value),
                      let json = String(data: data, encoding: .utf8) {
                out[key] = json
            }
        }
        return out
    }

    private static func stripFences(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("```") else { return trimmed }
        var lines = trimmed.components(separatedBy: .newlines)
        lines.removeFirst()
        if lines.last?.trimmingCharacters(in: .whitespaces).hasPrefix("```") == true {
            lines.removeLast()
        }
        return lines.joined(separator: "\n")
    }

    public static func parseDate(_ raw: String, timeZone: TimeZone = .current) throws -> Date {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let iso = ISO8601DateFormatter()
        iso.timeZone = timeZone
        if let value = iso.date(from: trimmed) { return value }

        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let value = iso.date(from: trimmed) { return value }

        // Models drop the offset often enough ("2026-10-31T15:00:00",
        // "2026-10-31 15:00"). Both mean wall-clock time in the person's zone,
        // which is what they asked for when they said "tomorrow at 3".
        let localFormats = [
            "yyyy-MM-dd'T'HH:mm:ss",
            "yyyy-MM-dd'T'HH:mm",
            "yyyy-MM-dd HH:mm:ss",
            "yyyy-MM-dd HH:mm"
        ]
        let local = DateFormatter()
        local.locale = Locale(identifier: "en_US_POSIX")
        local.timeZone = timeZone
        for format in localFormats {
            local.dateFormat = format
            if let value = local.date(from: trimmed) { return value }
        }

        // Date-only ("2026-10-31") means midnight in the person's zone.
        let dayOnly = DateFormatter()
        dayOnly.locale = Locale(identifier: "en_US_POSIX")
        dayOnly.timeZone = timeZone
        dayOnly.dateFormat = "yyyy-MM-dd"
        if let value = dayOnly.date(from: trimmed) { return value }

        throw Failure.badDate(raw)
    }
}
