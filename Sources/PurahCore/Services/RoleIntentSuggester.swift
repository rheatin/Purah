import Foundation

/// Pure deterministic scorer that surfaces up to `limit` contextual role shortcuts
/// above the composer once input text is present.
public enum RoleIntentSuggester {

    private static let codeSignals: [String] = [
        "func ",
        "let ",
        "var ",
        "struct ",
        "class ",
        "import ",
        "def ",
        "return ",
        "Error:",
        "Exception",
        "0x",
        "{",
        "};",
        "=>",
        "```"
    ]

    public static func suggestedRoles(
        for inputText: String,
        enabledRoles: [AIRolePreset],
        limit: Int = 3
    ) -> [AIRolePreset] {
        guard limit > 0 else { return [] }
        let trimmed = inputText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 4, !trimmed.hasPrefix("/") else {
            return []
        }

        let candidates = enabledRoles.enumerated().filter { _, role in
            role.isEnabled && role.id != AIQuickActionType.ask.id
        }
        guard !candidates.isEmpty else { return [] }

        let isCodeLike = codeSignals.contains { trimmed.contains($0) }
        let lineCount = trimmed.components(separatedBy: .newlines).count
        let isLongText = !isCodeLike && (trimmed.count >= 160 || lineCount >= 3)
        let lowerInput = trimmed.lowercased()

        let scored: [(offset: Int, role: AIRolePreset, score: Int)] = candidates.compactMap { offset, role in
            let score = score(
                role: role,
                lowerInput: lowerInput,
                isCodeLike: isCodeLike,
                isLongText: isLongText
            )
            guard score > 0 else { return nil }
            return (offset: offset, role: role, score: score)
        }

        return scored
            .sorted { lhs, rhs in
                if lhs.score != rhs.score {
                    return lhs.score > rhs.score
                }
                return lhs.offset < rhs.offset
            }
            .prefix(limit)
            .map(\.role)
    }

    private static func score(
        role: AIRolePreset,
        lowerInput: String,
        isCodeLike: Bool,
        isLongText: Bool
    ) -> Int {
        if !role.isBuiltIn {
            let titleKeywords = role.title
                .lowercased()
                .split { !$0.isLetter && !$0.isNumber }
                .filter { $0.count >= 3 }
            if titleKeywords.contains(where: { lowerInput.contains($0) }) {
                return 45
            }
            return 15
        }

        if isCodeLike {
            switch role.id {
            case AIQuickActionType.explainCode.id:
                return 50
            case AIQuickActionType.summarize.id:
                return 20
            case AIQuickActionType.translate.id:
                return 10
            case AIQuickActionType.polish.id:
                return 8
            case AIQuickActionType.fixGrammar.id:
                return 5
            default:
                return 5
            }
        }

        if isLongText {
            switch role.id {
            case AIQuickActionType.summarize.id:
                return 40
            case AIQuickActionType.translate.id:
                return 30
            case AIQuickActionType.polish.id:
                return 25
            case AIQuickActionType.fixGrammar.id:
                return 12
            case AIQuickActionType.explainCode.id:
                return 8
            default:
                return 5
            }
        }

        switch role.id {
        case AIQuickActionType.translate.id:
            return 40
        case AIQuickActionType.polish.id:
            return 35
        case AIQuickActionType.fixGrammar.id:
            return 30
        case AIQuickActionType.summarize.id:
            return 10
        case AIQuickActionType.explainCode.id:
            return 8
        default:
            return 5
        }
    }
}
