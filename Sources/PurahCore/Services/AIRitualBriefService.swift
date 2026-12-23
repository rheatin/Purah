import Foundation

public enum AIRitualKind: String, Codable, Sendable, CaseIterable {
    case morningPulse
    case preMeetingBrief
    case eveningWrapUp

    public var systemIcon: String {
        switch self {
        case .morningPulse: return "sunrise.fill"
        case .preMeetingBrief: return "calendar.badge.clock"
        case .eveningWrapUp: return "moon.stars.fill"
        }
    }
}

public struct AIRitualBrief: Identifiable, Equatable, Sendable {
    public let id: String
    public let kind: AIRitualKind
    public let title: String
    public let subtitle: String
    public let highlights: [String]
    public let synthesisPrompt: String
    public let markdownNoteBody: String
    public let createdAt: Date

    public init(
        id: String,
        kind: AIRitualKind,
        title: String,
        subtitle: String,
        highlights: [String],
        synthesisPrompt: String,
        markdownNoteBody: String,
        createdAt: Date
    ) {
        self.id = id
        self.kind = kind
        self.title = title
        self.subtitle = subtitle
        self.highlights = highlights
        self.synthesisPrompt = synthesisPrompt
        self.markdownNoteBody = markdownNoteBody
        self.createdAt = createdAt
    }
}

public enum AIRitualBriefService {
    @MainActor
    public static func evaluate(
        now: Date = Date(),
        calendar: Calendar = .current,
        events: [CalendarEventItem],
        todos: [TodoItem],
        memories: [PersonalMemoryItem],
        resonanceCandidates: [PersonalResonanceCandidate],
        todayTurnCount: Int,
        dismissedIds: Set<String>
    ) -> AIRitualBrief? {
        // 1. Pre-meeting context brief (2..15 min window: 0 < leadSeconds <= 900)
        if let meetingBrief = evaluatePreMeetingBrief(
            now: now,
            events: events,
            todos: todos,
            resonanceCandidates: resonanceCandidates,
            dismissedIds: dismissedIds
        ) {
            return meetingBrief
        }

        let hour = calendar.component(.hour, from: now)
        let dayKey = dayStamp(for: now, calendar: calendar)

        // 2. Morning pulse (06:00 ..< 12:00)
        if (6..<12).contains(hour) {
            let morningId = "morning-\(dayKey)"
            if !dismissedIds.contains(morningId),
               let morningBrief = evaluateMorningPulse(
                   id: morningId,
                   dayKey: dayKey,
                   now: now,
                   calendar: calendar,
                   events: events,
                   todos: todos,
                   memories: memories
               ) {
                return morningBrief
            }
        }

        // 3. Evening wrap-up (18:00 ..< 23:00)
        if (18..<23).contains(hour) {
            let eveningId = "evening-\(dayKey)"
            if !dismissedIds.contains(eveningId),
               let eveningBrief = evaluateEveningWrapUp(
                   id: eveningId,
                   dayKey: dayKey,
                   now: now,
                   todos: todos,
                   todayTurnCount: todayTurnCount
               ) {
                return eveningBrief
            }
        }

        return nil
    }

    // MARK: - Pre-Meeting Brief

    @MainActor
    private static func evaluatePreMeetingBrief(
        now: Date,
        events: [CalendarEventItem],
        todos: [TodoItem],
        resonanceCandidates: [PersonalResonanceCandidate],
        dismissedIds: Set<String>
    ) -> AIRitualBrief? {
        let upcomingCandidates = events
            .filter { event in
                guard !event.isAllDay else { return false }
                let lead = event.startTime.timeIntervalSince(now)
                guard lead > 0 && lead <= 900 else { return false }
                let briefId = "meeting-\(event.id)-\(Int(event.startTime.timeIntervalSince1970))"
                return !dismissedIds.contains(briefId)
            }
            .sorted { lhs, rhs in
                if lhs.startTime != rhs.startTime {
                    return lhs.startTime < rhs.startTime
                }
                return lhs.id < rhs.id
            }

        guard let event = upcomingCandidates.first else { return nil }
        let briefId = "meeting-\(event.id)-\(Int(event.startTime.timeIntervalSince1970))"
        let leadSeconds = event.startTime.timeIntervalSince(now)
        let minutes = max(1, Int((leadSeconds / 60.0).rounded()))

        let query = [event.title, event.notes ?? "", event.location]
            .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .joined(separator: " ")
        let matches = PersonalResonanceEngine.findMatches(
            query: query,
            candidates: resonanceCandidates,
            limit: 2,
            minimumScore: 0.25,
            now: now
        )

        var highlights: [String] = []

        var locationHint = ""
        let trimmedLocation = event.location.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedLocation.isEmpty && trimmedLocation != "Apple Calendar" {
            locationHint = "@ \(trimmedLocation)"
        } else if let host = event.url?.host, !host.isEmpty {
            locationHint = host
        }
        let timingLine = locationHint.isEmpty
            ? "\(event.timeRangeLabel) · \(event.calendarTitle)"
            : "\(event.timeRangeLabel) · \(locationHint)"
        highlights.append(timingLine)

        for match in matches.prefix(2) {
            let sourceName = match.candidate.source.localizationKey.localized
            let detail = singleLine("\(match.candidate.title) — \(match.candidate.snippet)", maxChars: 64)
            highlights.append(String(format: "ai.ritual.highlight.resonantNote".localized, sourceName, detail))
        }

        if matches.isEmpty,
           let rawNotes = event.notes?.trimmingCharacters(in: .whitespacesAndNewlines),
           !rawNotes.isEmpty {
            highlights.append(String(format: "ai.ritual.highlight.agenda".localized, singleLine(rawNotes, maxChars: 68)))
        }

        let openTodos = todos.filter { !$0.isCompleted }
        if let matchedTodo = openTodos.first(where: { sharesKeywords(lhs: query, rhs: $0.title) }) {
            highlights.append(String(format: "ai.ritual.highlight.matchedTodo".localized, singleLine(matchedTodo.title, maxChars: 60)))
        }

        if highlights.count < 2 {
            highlights.append("ai.ritual.highlight.readyForNotes".localized)
        }

        let title = singleLine(event.title, maxChars: 40)
        let leadLabel = String(format: "ai.ritual.meeting.startsInMinutes".localized, minutes)
        let subtitle = leadLabel

        let bulletLines = highlights.map { "- \($0)" }.joined(separator: "\n")
        var noteBody = "# \(event.title)\n\n"
        noteBody += "- **Time**: \(event.timeRangeLabel)\n"
        if !locationHint.isEmpty {
            noteBody += "- **Location**: \(locationHint)\n"
        }
        if let url = event.url?.absoluteString, !url.isEmpty {
            noteBody += "- **Link**: \(url)\n"
        }
        noteBody += "\n## Context & Prep\n\(bulletLines)\n"
        if !matches.isEmpty {
            noteBody += "\n## Linked Context\n"
            for match in matches {
                noteBody += "- [\(match.candidate.source.rawValue)] **\(match.candidate.title)**: \(singleLine(match.candidate.snippet, maxChars: 160))\n"
            }
        }
        noteBody += "\n## Meeting Notes\n- \n"

        var prompt = "Prepare a concise pre-meeting context brief for my upcoming meeting \"\(event.title)\" (\(leadLabel), \(event.timeRangeLabel))."
        if !locationHint.isEmpty {
            prompt += "\nLocation / Join: \(locationHint)"
        }
        if let notes = event.notes?.trimmingCharacters(in: .whitespacesAndNewlines), !notes.isEmpty {
            prompt += "\nCalendar notes: \(notes)"
        }
        if !matches.isEmpty {
            prompt += "\n\n" + PersonalResonanceEngine.promptBlock(for: matches)
        }
        prompt += "\n\nPlease synthesize the key context, open questions, and 2–3 crisp talking points."

        return AIRitualBrief(
            id: briefId,
            kind: .preMeetingBrief,
            title: title,
            subtitle: subtitle,
            highlights: Array(highlights.prefix(4)),
            synthesisPrompt: prompt,
            markdownNoteBody: noteBody,
            createdAt: now
        )
    }

    // MARK: - Morning Pulse

    @MainActor
    private static func evaluateMorningPulse(
        id: String,
        dayKey: String,
        now: Date,
        calendar: Calendar,
        events: [CalendarEventItem],
        todos: [TodoItem],
        memories: [PersonalMemoryItem]
    ) -> AIRitualBrief? {
        let todayEvents = events
            .filter { calendar.isDate($0.startTime, inSameDayAs: now) }
            .sorted { $0.startTime < $1.startTime }

        let openTodos = todos
            .filter { !$0.isCompleted }
            .sorted { lhs, rhs in
                switch (lhs.dueDate, rhs.dueDate) {
                case (let l?, let r?):
                    return l < r
                case (_?, nil):
                    return true
                case (nil, _?):
                    return false
                case (nil, nil):
                    return lhs.title < rhs.title
                }
            }

        guard !todayEvents.isEmpty || !openTodos.isEmpty else {
            return nil
        }

        var highlights: [String] = []

        // Detect overlapping or back-to-back events (gap <= 5 min)
        let timedEvents = todayEvents.filter { !$0.isAllDay }
        if timedEvents.count >= 2 {
            for idx in 0..<(timedEvents.count - 1) {
                let current = timedEvents[idx]
                let next = timedEvents[idx + 1]
                let gap = next.startTime.timeIntervalSince(current.endTime)
                if gap <= 300 {
                    highlights.append(String(
                        format: "ai.ritual.highlight.conflict".localized,
                        singleLine(current.title, maxChars: 20),
                        singleLine(next.title, maxChars: 20)
                    ))
                    break
                }
            }
        }

        if let firstEvent = todayEvents.first {
            highlights.append(String(
                format: "ai.ritual.highlight.nextEvent".localized,
                singleLine(firstEvent.title, maxChars: 34),
                firstEvent.timeRangeLabel
            ))
        }

        for todo in openTodos.prefix(2) {
            if highlights.count >= 3 { break }
            highlights.append(String(
                format: "ai.ritual.highlight.dueTodo".localized,
                singleLine(todo.title, maxChars: 48)
            ))
        }

        let activeMemories = memories.filter { $0.status == .active }
        let focusMemory = activeMemories.first(where: { $0.isPinned && $0.category == .project })
            ?? activeMemories.first(where: { $0.isPinned })
            ?? activeMemories.first(where: { $0.category == .project })
        if let focusMemory, highlights.count < 4 {
            highlights.append(String(
                format: "ai.ritual.highlight.pinnedMemory".localized,
                singleLine(focusMemory.content, maxChars: 52)
            ))
        }

        let title = "ai.ritual.morning.title".localized
        let subtitle = String(format: "ai.ritual.morning.subtitle".localized, todayEvents.count, openTodos.count)

        var noteBody = "# Morning Pulse — \(dayKey)\n\n"
        if !todayEvents.isEmpty {
            noteBody += "## Today's Schedule (\(todayEvents.count))\n"
            for event in todayEvents {
                noteBody += "- **\(event.timeRangeLabel)** · \(event.title)\n"
            }
            noteBody += "\n"
        }
        if !openTodos.isEmpty {
            noteBody += "## Priority Tasks (\(openTodos.count))\n"
            for todo in openTodos.prefix(8) {
                noteBody += "- [ ] \(todo.title)\n"
            }
            noteBody += "\n"
        }
        if let focusMemory {
            noteBody += "## Focus Context\n- \(focusMemory.content)\n"
        }

        var prompt = "Give me a crisp Morning Pulse game plan for today (\(dayKey)).\n"
        prompt += "Today's meetings (\(todayEvents.count)):\n"
        if todayEvents.isEmpty {
            prompt += "- None\n"
        } else {
            for event in todayEvents {
                prompt += "- \(event.timeRangeLabel): \(event.title)\n"
            }
        }
        prompt += "\nOpen tasks (\(openTodos.count)):\n"
        for todo in openTodos.prefix(8) {
            let dueStr = todo.dueDate.map { " (due \($0.formatted(date: .abbreviated, time: .shortened)))" } ?? ""
            prompt += "- \(todo.title)\(dueStr)\n"
        }
        if let focusMemory {
            prompt += "\nPinned focus memory: \(focusMemory.content)\n"
        }
        prompt += "\nHighlight focus blocks, schedule risks, and my top 3 priorities for the morning."

        return AIRitualBrief(
            id: id,
            kind: .morningPulse,
            title: title,
            subtitle: subtitle,
            highlights: Array(highlights.prefix(4)),
            synthesisPrompt: prompt,
            markdownNoteBody: noteBody,
            createdAt: now
        )
    }

    // MARK: - Evening Wrap-Up

    @MainActor
    private static func evaluateEveningWrapUp(
        id: String,
        dayKey: String,
        now: Date,
        todos: [TodoItem],
        todayTurnCount: Int
    ) -> AIRitualBrief? {
        let completedTodayTodos = todos.filter { $0.isCompleted }
        let openTodos = todos.filter { !$0.isCompleted }

        guard !completedTodayTodos.isEmpty || todayTurnCount >= 2 else {
            return nil
        }

        var highlights: [String] = [
            String(format: "ai.ritual.highlight.completedCount".localized, completedTodayTodos.count),
            String(format: "ai.ritual.highlight.remainingCount".localized, openTodos.count)
        ]
        if todayTurnCount > 0 {
            highlights.append(String(format: "ai.ritual.highlight.turnsToday".localized, todayTurnCount))
        }

        let title = "ai.ritual.evening.title".localized
        let subtitle = String(format: "ai.ritual.evening.subtitle".localized, completedTodayTodos.count, todayTurnCount)

        var noteBody = "# Daily Log — \(dayKey)\n\n"
        noteBody += "## Completed Today (\(completedTodayTodos.count))\n"
        if completedTodayTodos.isEmpty {
            noteBody += "- None recorded\n"
        } else {
            for todo in completedTodayTodos {
                noteBody += "- [x] \(todo.title)\n"
            }
        }
        noteBody += "\n## Carrying Forward (\(openTodos.count))\n"
        if openTodos.isEmpty {
            noteBody += "- All caught up\n"
        } else {
            for todo in openTodos.prefix(10) {
                noteBody += "- [ ] \(todo.title)\n"
            }
        }
        noteBody += "\n## AI Collaboration\n- \(todayTurnCount) turn(s) today\n"

        var prompt = "Help me synthesize an Evening Wrap-Up and tomorrow's starter plan for \(dayKey).\n"
        prompt += "Completed tasks (\(completedTodayTodos.count)):\n"
        for todo in completedTodayTodos.prefix(10) {
            prompt += "- [x] \(todo.title)\n"
        }
        prompt += "\nRemaining open tasks (\(openTodos.count)):\n"
        for todo in openTodos.prefix(10) {
            prompt += "- [ ] \(todo.title)\n"
        }
        prompt += "\nToday's AI conversation turns: \(todayTurnCount).\n"
        prompt += "Summarize today's momentum and suggest 2–3 concrete first steps for tomorrow morning."

        return AIRitualBrief(
            id: id,
            kind: .eveningWrapUp,
            title: title,
            subtitle: subtitle,
            highlights: Array(highlights.prefix(4)),
            synthesisPrompt: prompt,
            markdownNoteBody: noteBody,
            createdAt: now
        )
    }

    // MARK: - Helpers

    private static func dayStamp(for date: Date, calendar: Calendar) -> String {
        let comps = calendar.dateComponents([.year, .month, .day], from: date)
        let y = comps.year ?? 1970
        let m = comps.month ?? 1
        let d = comps.day ?? 1
        return String(format: "%04d-%02d-%02d", y, m, d)
    }

    private static func singleLine(_ raw: String, maxChars: Int) -> String {
        let collapsed = raw
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        if collapsed.count <= maxChars {
            return collapsed
        }
        return String(collapsed.prefix(max(0, maxChars - 1))) + "…"
    }

    private static func sharesKeywords(lhs: String, rhs: String) -> Bool {
        let leftTokens = extractKeywords(lhs)
        let rightTokens = extractKeywords(rhs)
        guard !leftTokens.isEmpty && !rightTokens.isEmpty else { return false }
        return !leftTokens.isDisjoint(with: rightTokens)
    }

    private static func extractKeywords(_ raw: String) -> Set<String> {
        let stopwords: Set<String> = [
            "the", "and", "for", "with", "this", "that", "from", "into", "sync", "meeting", "review"
        ]
        var result = Set<String>()
        var latinWord = ""
        var cjkRun: [Unicode.Scalar] = []

        func flushLatin() {
            if latinWord.count >= 3 && !stopwords.contains(latinWord) {
                result.insert(latinWord)
            }
            latinWord.removeAll(keepingCapacity: true)
        }

        func flushCJK() {
            guard !cjkRun.isEmpty else { return }
            if cjkRun.count >= 2 {
                for i in 0..<(cjkRun.count - 1) {
                    result.insert(String(cjkRun[i]) + String(cjkRun[i + 1]))
                }
            } else {
                result.insert(String(cjkRun[0]))
            }
            cjkRun.removeAll(keepingCapacity: true)
        }

        for scalar in raw.lowercased().unicodeScalars {
            if (0x4E00...0x9FFF).contains(scalar.value) {
                flushLatin()
                cjkRun.append(scalar)
            } else if CharacterSet.alphanumerics.contains(scalar) {
                flushCJK()
                latinWord.unicodeScalars.append(scalar)
            } else {
                flushLatin()
                flushCJK()
            }
        }
        flushLatin()
        flushCJK()
        return result
    }
}
