import Foundation

public enum AIDropContentCategory: String, Sendable, Equatable {
    case scheduleOrInvite
    case errorOrDiagnostics
    case codeOrConfig
    case documentOrArticle
    case tableOrReceipt
    case generalCapture
}

public enum AIDropTriageActionEffect: Sendable, Equatable {
    case sendPrompt(String)
    case stashToShelf
}

public struct AIDropTriageSuggestion: Identifiable, Sendable, Equatable {
    public let id: String
    public let icon: String
    public let label: String
    public let effect: AIDropTriageActionEffect

    public init(
        id: String,
        icon: String,
        label: String,
        effect: AIDropTriageActionEffect
    ) {
        self.id = id
        self.icon = icon
        self.label = label
        self.effect = effect
    }
}

public enum AIDropTriageClassifier {
    @MainActor
    public static func classify(
        attachments: [AIAttachmentItem],
        ocrSnippets: [UUID: String],
        now: Date = Date()
    ) -> (category: AIDropContentCategory, suggestions: [AIDropTriageSuggestion]) {
        guard !attachments.isEmpty else {
            return (.generalCapture, [])
        }

        let category = detectCategory(attachments: attachments, ocrSnippets: ocrSnippets)
        let suggestions = buildSuggestions(for: category, attachments: attachments, ocrSnippets: ocrSnippets, now: now)
        return (category, suggestions)
    }

    private static func detectCategory(
        attachments: [AIAttachmentItem],
        ocrSnippets: [UUID: String]
    ) -> AIDropContentCategory {
        let extensions = Set(attachments.map { fileExtension(for: $0) }.filter { !$0.isEmpty })

        // 1. High-confidence file extensions
        if extensions.contains("ics") {
            return .scheduleOrInvite
        }
        if !extensions.isDisjoint(with: ["log", "crash", "ips"]) {
            return .errorOrDiagnostics
        }
        if !extensions.isDisjoint(with: ["csv", "tsv"]) {
            return .tableOrReceipt
        }

        // Gather combined searchable text from filenames, textPreviews, and Vision OCR snippets
        var corpusParts: [String] = []
        for att in attachments {
            corpusParts.append((att.name as NSString).lastPathComponent)
            if let preview = att.textPreview, !preview.isEmpty {
                corpusParts.append(preview)
            }
            if let ocr = ocrSnippets[att.id], !ocr.isEmpty {
                corpusParts.append(ocr)
            }
        }
        let corpus = corpusParts.joined(separator: "\n")
        let lower = corpus.lowercased()

        // 2. Strong schedule / invite cues
        let strongScheduleKeywords = [
            "会议", "日程", "邀请", "航班", "机票", "高铁",
            "zoom", "teams", "google meet", "webex", "meeting", "schedule", "calendar", "invite", "flight", "ticket"
        ]
        let hasStrongScheduleKeyword = strongScheduleKeywords.contains { lower.contains($0) }
            || (lower.contains("时间") && lower.contains("地点"))
            || matchesRegex(corpus, pattern: #"(?:周|星期)[一二三四五六日天]"#)
            || matchesRegex(lower, pattern: #"\b\d{1,2}(?::\d{2})?\s?(?:am|pm)\b"#)

        if hasStrongScheduleKeyword {
            return .scheduleOrInvite
        }

        // 3. Error / diagnostics cues (evaluated before bare date patterns so log timestamps don't misclassify)
        let errorKeywords = [
            "traceback", "exception", "fatal", "panic", "segfault", "exc_bad_access",
            "stack trace", "exit code", "报错", "异常", "失败", "error", "failed"
        ]
        if errorKeywords.contains(where: { lower.contains($0) }) {
            return .errorOrDiagnostics
        }

        // 4. Table / receipt / invoice cues
        let receiptKeywords = [
            "¥", "$", "€", "£", "发票", "账单", "金额", "合计", "小计", "收据",
            "invoice", "receipt", "subtotal", "total"
        ]
        if receiptKeywords.contains(where: { lower.contains($0) }) {
            return .tableOrReceipt
        }

        // 5. Fallback schedule date cues (e.g. "2026-12-23" or "时间"/"地点")
        if matchesRegex(corpus, pattern: #"\b202\d-\d{1,2}-\d{1,2}\b"#)
            || lower.contains("时间")
            || lower.contains("地点") {
            return .scheduleOrInvite
        }

        // 6. Code / configuration files
        let codeExtensions: Set<String> = [
            "swift", "py", "ts", "tsx", "js", "jsx", "rs", "go", "json",
            "yaml", "yml", "sh", "bash", "zsh", "toml", "sql", "c", "cpp",
            "h", "hpp", "java", "kt", "rb", "xml", "html", "css"
        ]
        if !extensions.isDisjoint(with: codeExtensions) || attachments.contains(where: { $0.kind == .code }) {
            return .codeOrConfig
        }

        // 7. Documents & articles
        let documentExtensions: Set<String> = ["pdf", "md", "markdown", "txt", "rtf", "doc", "docx"]
        if !extensions.isDisjoint(with: documentExtensions) {
            return .documentOrArticle
        }

        return .generalCapture
    }

    @MainActor
    private static func buildSuggestions(
        for category: AIDropContentCategory,
        attachments: [AIAttachmentItem],
        ocrSnippets: [UUID: String],
        now: Date
    ) -> [AIDropTriageSuggestion] {
        let contextHint = ocrExcerptBlock(attachments: attachments, ocrSnippets: ocrSnippets)
        let dateStamp = now.formatted(date: .abbreviated, time: .shortened)

        switch category {
        case .scheduleOrInvite:
            return [
                AIDropTriageSuggestion(
                    id: "triage.extract_calendar",
                    icon: "calendar.badge.plus",
                    label: "ai.triage.extractCalendar".localized,
                    effect: .sendPrompt(
                        """
                        Extract the calendar event details (title, start/end ISO-8601 time anchored around \(dateStamp), location/link, and notes) from the attached item(s), and emit a `purah-action` event draft block so I can add it to Calendar with one click.\(contextHint)
                        """
                    )
                ),
                AIDropTriageSuggestion(
                    id: "triage.extract_tasks",
                    icon: "checklist",
                    label: "ai.triage.extractTasks".localized,
                    effect: .sendPrompt(
                        """
                        Extract concrete action items and deadlines from the attached item(s), and emit `purah-action` task draft blocks for each item.\(contextHint)
                        """
                    )
                ),
                AIDropTriageSuggestion(
                    id: "triage.summarize_notes",
                    icon: "note.text.badge.plus",
                    label: "ai.triage.summarizeToNotes".localized,
                    effect: .sendPrompt(
                        """
                        Summarize the schedule, key logistics, and takeaways from the attached item(s), and emit a `purah-action` note draft block to save into Quick Notes.\(contextHint)
                        """
                    )
                )
            ]

        case .errorOrDiagnostics:
            return [
                AIDropTriageSuggestion(
                    id: "triage.diagnose_error",
                    icon: "stethoscope",
                    label: "ai.triage.diagnoseError".localized,
                    effect: .sendPrompt(
                        """
                        Diagnose the root cause of the error/crash shown in the attached item(s), explain what failed concisely, and outline the clearest fix.\(contextHint)
                        """
                    )
                ),
                AIDropTriageSuggestion(
                    id: "triage.propose_fix",
                    icon: "terminal",
                    label: "ai.triage.proposeFixCommands".localized,
                    effect: .sendPrompt(
                        """
                        Inspect the attached error/log and propose safe diagnostic or fix shell commands using `purah-action` shell draft cards where appropriate.\(contextHint)
                        """
                    )
                ),
                AIDropTriageSuggestion(
                    id: "triage.stash_shelf",
                    icon: "tray.and.arrow.down",
                    label: "ai.triage.stashToShelf".localized,
                    effect: .stashToShelf
                )
            ]

        case .tableOrReceipt:
            return [
                AIDropTriageSuggestion(
                    id: "triage.extract_table",
                    icon: "tablecells",
                    label: "ai.triage.extractMarkdownTable".localized,
                    effect: .sendPrompt(
                        """
                        Extract all line items, columns, and totals from the attached item(s) into a clean Markdown table.\(contextHint)
                        """
                    )
                ),
                AIDropTriageSuggestion(
                    id: "triage.summarize_figures",
                    icon: "note.text",
                    label: "ai.triage.summarizeFigures".localized,
                    effect: .sendPrompt(
                        """
                        Summarize the key amounts, dates, vendor/category, and totals from the attached item(s), and emit a `purah-action` note draft block to save into Quick Notes.\(contextHint)
                        """
                    )
                ),
                AIDropTriageSuggestion(
                    id: "triage.stash_shelf",
                    icon: "tray.and.arrow.down",
                    label: "ai.triage.stashToShelf".localized,
                    effect: .stashToShelf
                )
            ]

        case .codeOrConfig:
            return [
                AIDropTriageSuggestion(
                    id: "triage.explain_architecture",
                    icon: "magnifyingglass.circle",
                    label: "ai.triage.explainArchitecture".localized,
                    effect: .sendPrompt(
                        """
                        Explain the architecture, key responsibilities, and control flow of the attached code/config concisely.\(contextHint)
                        """
                    )
                ),
                AIDropTriageSuggestion(
                    id: "triage.review_bugs",
                    icon: "ladybug",
                    label: "ai.triage.reviewBugs".localized,
                    effect: .sendPrompt(
                        """
                        Review the attached code/config for bugs, edge cases, concurrency hazards, or misconfigurations, and suggest targeted fixes.\(contextHint)
                        """
                    )
                ),
                AIDropTriageSuggestion(
                    id: "triage.stash_shelf",
                    icon: "tray.and.arrow.down",
                    label: "ai.triage.stashToShelf".localized,
                    effect: .stashToShelf
                )
            ]

        case .documentOrArticle, .generalCapture:
            return [
                AIDropTriageSuggestion(
                    id: "triage.summarize_takeaways",
                    icon: "sparkles",
                    label: "ai.triage.summarizeTakeaways".localized,
                    effect: .sendPrompt(
                        """
                        Summarize the key takeaways and any actionable details from the attached item(s) in crisp bullet points.\(contextHint)
                        """
                    )
                ),
                AIDropTriageSuggestion(
                    id: "triage.connect_memory",
                    icon: "link",
                    label: "ai.triage.connectWithMemory".localized,
                    effect: .sendPrompt(
                        """
                        Analyze the attached item(s) and connect them with my relevant Quick Notes, Calendar/Todos, and Personal Memory context.\(contextHint)
                        """
                    )
                ),
                AIDropTriageSuggestion(
                    id: "triage.stash_shelf",
                    icon: "tray.and.arrow.down",
                    label: "ai.triage.stashToShelf".localized,
                    effect: .stashToShelf
                )
            ]
        }
    }

    private static func fileExtension(for attachment: AIAttachmentItem) -> String {
        let candidate = attachment.filePath ?? attachment.name
        return URL(fileURLWithPath: candidate).pathExtension.lowercased()
    }

    private static func ocrExcerptBlock(
        attachments: [AIAttachmentItem],
        ocrSnippets: [UUID: String]
    ) -> String {
        let snippets = attachments.compactMap { att -> String? in
            guard let text = ocrSnippets[att.id]?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !text.isEmpty else {
                return nil
            }
            let fileName = (att.name as NSString).lastPathComponent
            return "[\(fileName) OCR]\n\(String(text.prefix(1_200)))"
        }
        guard !snippets.isEmpty else { return "" }
        return "\n\nLocal OCR excerpt:\n" + snippets.joined(separator: "\n\n")
    }

    private static func matchesRegex(_ text: String, pattern: String) -> Bool {
        text.range(of: pattern, options: .regularExpression) != nil
    }
}
