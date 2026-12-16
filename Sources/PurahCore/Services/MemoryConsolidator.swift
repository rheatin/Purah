import Foundation

public enum MemoryExtractionBackend: Equatable, Sendable {
    case snapshot(AISettingsSnapshot)
    case deterministicOnly
}

public final class MemoryConsolidator: Sendable {
    public typealias LLMExtractor = @Sendable (_ prompt: String, _ systemPrompt: String) async throws -> String

    public let store: PersonalMemoryStore
    public let llmExtractor: LLMExtractor?

    public init(
        store: PersonalMemoryStore,
        llmExtractor: LLMExtractor? = nil
    ) {
        self.store = store
        self.llmExtractor = llmExtractor
    }

    public static func resolveBackend(
        settings: AISettingsSnapshot,
        fallbackSettings: AISettingsSnapshot? = nil,
        hasInjectedExtractor: Bool = false
    ) -> MemoryExtractionBackend {
        let capabilities = AIProviderCapabilities.resolve(
            provider: settings.provider,
            cliExecutable: settings.cli,
            model: settings.model ?? "",
            baseURL: settings.endpoint
        )

        if capabilities.supportsBackgroundMemoryExtraction {
            switch settings.provider {
            case .httpOpenAI, .httpAnthropic:
                let key = settings.apiKey?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                if hasInjectedExtractor || !key.isEmpty {
                    return .snapshot(settings)
                }
                return .deterministicOnly

            case .httpOllama, .appleIntelligence:
                return .snapshot(settings)

            case .localCLI:
                break
            }
        }

        if let fallback = fallbackSettings, fallback.provider != .localCLI {
            return resolveBackend(
                settings: fallback,
                fallbackSettings: nil,
                hasInjectedExtractor: false
            )
        }

        return .deterministicOnly
    }

    @discardableResult
    public func consolidateTurn(
        userMessage: String,
        assistantMessage: String,
        role: AIRolePreset? = nil,
        action: AIQuickActionType? = nil,
        isLongTermMemoryEnabled: Bool = true,
        settings: AISettingsSnapshot = AISettingsSnapshot(provider: .httpOpenAI, cli: .claude),
        fallbackSettings: AISettingsSnapshot? = nil,
        sourceSessionId: String? = nil,
        activeAppBundleId: String? = nil,
        aiService: AIAssistantService? = nil,
        now: Date = Date()
    ) async -> MemoryTurnReceipt? {
        guard isLongTermMemoryEnabled else { return nil }
        let policy = AIRoleCapabilityPolicy.resolve(for: role, action: action)
        guard policy.writesLongTermMemory else { return nil }

        let trimmedUser = userMessage.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedUser.isEmpty else { return nil }

        let existingItems = store.activeItems()

        if let explicitActions = Self.detectExplicitIntentActions(
            in: trimmedUser,
            existingItems: existingItems
        ), !explicitActions.isEmpty {
            return store.applyActions(
                explicitActions,
                sourceSessionId: sourceSessionId,
                relatedAppBundleId: activeAppBundleId,
                now: now
            )
        }

        let backend = Self.resolveBackend(
            settings: settings,
            fallbackSettings: fallbackSettings,
            hasInjectedExtractor: llmExtractor != nil
        )
        guard case .snapshot(let routedSnapshot) = backend else {
            return nil
        }

        let candidates = Self.selectCandidateMemories(
            query: "\(trimmedUser) \(assistantMessage)",
            from: existingItems,
            limit: 12
        )
        let extractionPrompt = Self.buildConsolidationUserPrompt(
            userMessage: trimmedUser,
            assistantMessage: assistantMessage,
            candidateMemories: candidates
        )

        do {
            let rawJSON: String
            if let llmExtractor {
                rawJSON = try await llmExtractor(extractionPrompt, Self.consolidationSystemPrompt)
            } else if !PurahPluginFileStorage.isRunningTests {
                rawJSON = try await Self.executeQuietHTTPExtraction(
                    prompt: extractionPrompt,
                    systemPrompt: Self.consolidationSystemPrompt,
                    snapshot: routedSnapshot
                )
            } else {
                return nil
            }

            let actions = Self.parseConsolidationActions(from: rawJSON)
            let actionable = actions.filter { $0 != .noop }
            guard !actionable.isEmpty else { return nil }

            return store.applyActions(
                actionable,
                sourceSessionId: sourceSessionId,
                relatedAppBundleId: activeAppBundleId,
                now: now
            )
        } catch {
            DiagnosticLogger.shared.warn("Memory", "Background memory consolidation skipped: \(error.localizedDescription)")
            return nil
        }
    }

    public static func detectExplicitIntentActions(
        in userText: String,
        existingItems: [PersonalMemoryItem]
    ) -> [MemoryConsolidationAction]? {
        let singleLine = userText
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        guard !singleLine.isEmpty else { return nil }

        if let targetPhrase = extractForgetDirectiveTarget(from: singleLine) {
            let matches = matchExistingMemoriesForDeletion(phrase: targetPhrase, in: existingItems)
            if matches.isEmpty {
                return [.noop]
            }
            return matches.map { .delete(targetId: $0.id) }
        }

        if looksLikeRecallQuestion(singleLine) {
            return nil
        }

        guard let rememberedFact = extractRememberDirectiveFact(from: singleLine) else {
            return nil
        }

        let category = classifyCategory(for: rememberedFact)
        let keywords = PersonalMemoryStore.extractKeywords(from: rememberedFact)
        let isCore = (category == .preference || category == .profile)

        return [.add(category: category, content: rememberedFact, keywords: keywords, isCore: isCore)]
    }

    private static func extractForgetDirectiveTarget(from text: String) -> String? {
        let lower = text.lowercased()
        let englishPrefixes = [
            "please forget that ",
            "please forget about ",
            "please forget ",
            "forget that ",
            "forget about ",
            "don't remember that ",
            "don't remember ",
            "do not remember that ",
            "do not remember ",
            "stop remembering that ",
            "stop remembering ",
            "remove from memory: ",
            "remove from memory ",
            "delete from memory: ",
            "delete from memory "
        ]
        for prefix in englishPrefixes where lower.hasPrefix(prefix) {
            let remainder = String(text.dropFirst(prefix.count))
                .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ".,!?;:。！？；：")))
            if !remainder.isEmpty {
                return remainder
            }
        }

        let chinesePrefixes = [
            "请别记住", "请不要记住", "别记住", "不要记住", "不用记住",
            "请忘掉", "请忘记", "忘掉", "忘记", "从记忆中删除", "从记忆里删除", "删除记忆",
            "請別記住", "請不要記住", "別記住", "不要記住", "請忘掉", "請忘記", "忘掉", "忘記", "刪除記憶"
        ]
        for prefix in chinesePrefixes where text.hasPrefix(prefix) {
            let remainder = String(text.dropFirst(prefix.count))
                .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ".,!?;:。！？；：、")))
            if !remainder.isEmpty {
                return remainder
            }
        }

        return nil
    }

    private static func looksLikeRecallQuestion(_ text: String) -> Bool {
        let lower = text.lowercased()
        let questionStarts = [
            "do you remember", "can you remember", "did you remember", "what do you remember",
            "你还记得", "你记得", "记得我", "還記得", "你記得"
        ]
        if questionStarts.contains(where: { lower.hasPrefix($0) }) {
            return true
        }
        return (text.hasSuffix("?") || text.hasSuffix("？")) && (lower.contains("remember") || text.contains("记得") || text.contains("記得"))
    }

    private static func extractRememberDirectiveFact(from text: String) -> String? {
        let lower = text.lowercased()
        let englishPrefixes: [(prefix: String, keepPrefixText: String?)] = [
            ("please remember that ", nil),
            ("please remember: ", nil),
            ("please remember ", nil),
            ("remember that ", nil),
            ("remember: ", nil),
            ("remember my ", "My "),
            ("keep in mind that ", nil),
            ("note that i prefer ", "Prefers "),
            ("from now on, default to ", "Default to "),
            ("from now on default to ", "Default to "),
            ("always default to ", "Default to ")
        ]
        for entry in englishPrefixes where lower.hasPrefix(entry.prefix) {
            let body = String(text.dropFirst(entry.prefix.count))
                .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "。！!")))
            guard body.count >= 2 else { return nil }
            if let lead = entry.keepPrefixText {
                return lead + body
            }
            return body
        }

        let chinesePrefixes: [(prefix: String, keepPrefixText: String?)] = [
            ("请记住：", nil),
            ("请记住:", nil),
            ("请记住", nil),
            ("记住：", nil),
            ("记住:", nil),
            ("记住", nil),
            ("记一下：", nil),
            ("记一下:", nil),
            ("记一下", nil),
            ("以后默认", "默认"),
            ("今后默认", "默认"),
            ("請記住：", nil),
            ("請記住:", nil),
            ("請記住", nil),
            ("記住：", nil),
            ("記住:", nil),
            ("記住", nil),
            ("以後預設", "預設")
        ]
        for entry in chinesePrefixes where text.hasPrefix(entry.prefix) {
            let body = String(text.dropFirst(entry.prefix.count))
                .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "，,。！!；;：:")))
            guard body.count >= 2 else { return nil }
            if let lead = entry.keepPrefixText {
                return lead + body
            }
            return body
        }

        return nil
    }

    private static func matchExistingMemoriesForDeletion(
        phrase: String,
        in items: [PersonalMemoryItem]
    ) -> [PersonalMemoryItem] {
        guard !items.isEmpty else { return [] }
        let lowerPhrase = phrase.lowercased()
        let queryTerms = PersonalMemoryStore.searchTerms(from: phrase)

        var scored: [(item: PersonalMemoryItem, score: Double)] = []
        for item in items {
            let lowerContent = item.content.lowercased()
            if lowerContent.contains(lowerPhrase) || lowerPhrase.contains(lowerContent) {
                scored.append((item, 10.0))
                continue
            }
            guard !queryTerms.isEmpty else { continue }
            let hay = "\(lowerContent) \(item.keywords.joined(separator: " ").lowercased())"
            let hits = queryTerms.filter { hay.contains($0) }.count
            let ratio = Double(hits) / Double(queryTerms.count)
            if ratio >= 0.45 || hits >= 2 {
                scored.append((item, ratio))
            }
        }
        scored.sort { $0.score > $1.score }
        guard let best = scored.first else { return [] }
        if best.score >= 10.0 {
            return scored.filter { $0.score >= 10.0 }.map(\.item)
        }
        return [best.item]
    }

    private static func classifyCategory(for text: String) -> PersonalMemoryCategory {
        let lower = text.lowercased()
        let preferenceMarkers = [
            "prefer", "default", "always use", "never use", "concise", "tone", "dark mode",
            "light mode", "language", "style", "indent", "tab", "spaces",
            "喜欢", "偏好", "默认", "預設", "习惯", "習慣", "风格", "風格", "语气", "語氣", "中文", "英文"
        ]
        if preferenceMarkers.contains(where: { lower.contains($0) }) {
            return .preference
        }

        let profileMarkers = [
            "my name is", "i am a ", "i work at", "i live in", "timezone", "role is",
            "我叫", "我是", "我在", "时区", "時區", "职位", "職位"
        ]
        if profileMarkers.contains(where: { lower.contains($0) }) {
            return .profile
        }

        let decisionMarkers = [
            "decided to", "we chose", "architecture decision", "standardized on",
            "决定", "決定", "选定", "選定", "采用", "採用"
        ]
        if decisionMarkers.contains(where: { lower.contains($0) }) {
            return .decision
        }

        let workflowMarkers = [
            "workflow", "run ", "command", "shortcut", "commit", "deploy", "test with",
            "流程", "命令", "快捷键", "快捷鍵", "测试", "測試", "提交"
        ]
        if workflowMarkers.contains(where: { lower.contains($0) }) {
            return .workflow
        }

        let relationshipMarkers = [
            "teammate", "manager", "colleague", "reports to", "owner is",
            "同事", "负责人", "負責人", "团队", "團隊"
        ]
        if relationshipMarkers.contains(where: { lower.contains($0) }) {
            return .relationship
        }

        return .project
    }

    public static let consolidationSystemPrompt = """
    You are Purah's quiet long-term memory consolidator.
    Given existing personal memories and the latest User/Assistant exchange, output ONLY valid JSON matching:
    {"actions": [ ... ]}

    Allowed action objects:
    - {"type": "add", "category": "preference|profile|project|workflow|relationship|decision", "content": "concise durable fact", "keywords": ["k1", "k2"], "isCore": true|false}
    - {"type": "update", "targetId": "<existing_id>", "content": "refined fact", "keywords": ["k1", "k2"]}
    - {"type": "supersede", "oldId": "<existing_id>", "category": "preference|profile|project|workflow|relationship|decision", "newContent": "new fact replacing outdated fact", "keywords": ["k1", "k2"]}
    - {"type": "delete", "targetId": "<existing_id>"}
    - {"type": "noop"}

    Strict rules:
    1. Return {"actions": [{"type": "noop"}]} for transient questions, one-off debugging, translations, code explanations, or greetings.
    2. Only store durable user preferences, personal profile facts, recurring workflows, key project architecture decisions, or explicit remember/forget requests.
    3. Never store passwords, API keys, tokens, or secrets.
    4. If a new fact contradicts an existing memory, emit "supersede" with oldId instead of duplicating.
    5. Output raw JSON only, with no prose.
    """

    public static func buildConsolidationUserPrompt(
        userMessage: String,
        assistantMessage: String,
        candidateMemories: [PersonalMemoryItem]
    ) -> String {
        let existingBlock: String
        if candidateMemories.isEmpty {
            existingBlock = "(none)"
        } else {
            existingBlock = candidateMemories.map { item in
                "[\(item.id)] (\(item.category.rawValue)) \(item.content)"
            }.joined(separator: "\n")
        }

        let cappedUser = String(userMessage.prefix(1_600))
        let cappedAssistant = String(assistantMessage.prefix(1_200))

        return """
        Existing active memories:
        \(existingBlock)

        Latest user message:
        \(cappedUser)

        Latest assistant reply:
        \(cappedAssistant)
        """
    }

    public static func parseConsolidationActions(from rawOutput: String) -> [MemoryConsolidationAction] {
        let cleaned = extractJSONObjectString(from: rawOutput)
        guard let data = cleaned.data(using: .utf8) else { return [] }

        struct Envelope: Decodable {
            let actions: [MemoryConsolidationAction]
        }

        if let envelope = try? JSONDecoder().decode(Envelope.self, from: data) {
            return envelope.actions
        }
        if let single = try? JSONDecoder().decode(MemoryConsolidationAction.self, from: data) {
            return [single]
        }
        if let array = try? JSONDecoder().decode([MemoryConsolidationAction].self, from: data) {
            return array
        }
        return []
    }

    private static func extractJSONObjectString(from raw: String) -> String {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("```") {
            if let firstNewline = trimmed.firstIndex(of: "\n") {
                trimmed = String(trimmed[trimmed.index(after: firstNewline)...])
            }
            if let closingFence = trimmed.range(of: "```", options: .backwards) {
                trimmed = String(trimmed[..<closingFence.lowerBound])
            }
            trimmed = trimmed.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let openBrace = trimmed.firstIndex(of: "{"),
           let closeBrace = trimmed.lastIndex(of: "}"),
           openBrace <= closeBrace {
            return String(trimmed[openBrace...closeBrace])
        }
        return trimmed
    }

    private static func selectCandidateMemories(
        query: String,
        from items: [PersonalMemoryItem],
        limit: Int
    ) -> [PersonalMemoryItem] {
        guard items.count > limit else { return items }
        let terms = PersonalMemoryStore.searchTerms(from: query)
        let scored = items.map { item -> (PersonalMemoryItem, Int) in
            let hay = "\(item.content) \(item.keywords.joined(separator: " "))".lowercased()
            let hits = terms.filter { hay.contains($0) }.count
            let boost = item.isCoreMemory ? 2 : 0
            return (item, hits * 3 + boost + item.salience)
        }
        return scored
            .sorted { $0.1 > $1.1 }
            .prefix(limit)
            .map(\.0)
    }

    private static func executeQuietHTTPExtraction(
        prompt: String,
        systemPrompt: String,
        snapshot: AISettingsSnapshot
    ) async throws -> String {
        switch snapshot.provider {
        case .httpOpenAI, .httpOllama:
            let defaultBase = snapshot.provider == .httpOllama
                ? "http://127.0.0.1:11434/v1"
                : "https://api.openai.com/v1"
            let rawBase = (snapshot.endpoint?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 } ?? defaultBase
            let normalizedBase = rawBase.hasSuffix("/") ? String(rawBase.dropLast()) : rawBase
            let urlString: String
            if normalizedBase.hasSuffix("/chat/completions") {
                urlString = normalizedBase
            } else if snapshot.provider == .httpOllama && !normalizedBase.hasSuffix("/v1") {
                urlString = normalizedBase + "/v1/chat/completions"
            } else {
                urlString = normalizedBase + "/chat/completions"
            }
            guard let url = URL(string: urlString) else {
                return #"{"actions":[{"type":"noop"}]}"#
            }
            let modelName = (snapshot.model?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 }
                ?? (snapshot.provider == .httpOllama ? "llama3.2" : "gpt-4o-mini")
            let body: [String: Any] = [
                "model": modelName,
                "max_tokens": 512,
                "temperature": 0.0,
                "messages": [
                    ["role": "system", "content": systemPrompt],
                    ["role": "user", "content": prompt]
                ]
            ]
            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            req.timeoutInterval = 15
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            if let key = snapshot.apiKey?.trimmingCharacters(in: .whitespacesAndNewlines), !key.isEmpty {
                req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
            }
            req.httpBody = try JSONSerialization.data(withJSONObject: body)
            let (data, response) = try await URLSession.shared.data(for: req)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
                  let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let choices = json["choices"] as? [[String: Any]],
                  let message = choices.first?["message"] as? [String: Any],
                  let content = message["content"] as? String else {
                return #"{"actions":[{"type":"noop"}]}"#
            }
            return content

        case .httpAnthropic:
            let rawBase = (snapshot.endpoint?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 }
                ?? "https://api.anthropic.com/v1"
            let normalizedBase = rawBase.hasSuffix("/") ? String(rawBase.dropLast()) : rawBase
            let urlString = normalizedBase.hasSuffix("/messages") ? normalizedBase : normalizedBase + "/messages"
            guard let url = URL(string: urlString),
                  let key = snapshot.apiKey?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !key.isEmpty else {
                return #"{"actions":[{"type":"noop"}]}"#
            }
            let modelName = (snapshot.model?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 }
                ?? "claude-3-7-sonnet-latest"
            let body: [String: Any] = [
                "model": modelName,
                "max_tokens": 512,
                "system": systemPrompt,
                "messages": [
                    ["role": "user", "content": prompt]
                ]
            ]
            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            req.timeoutInterval = 15
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.setValue(key, forHTTPHeaderField: "x-api-key")
            req.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
            req.httpBody = try JSONSerialization.data(withJSONObject: body)
            let (data, response) = try await URLSession.shared.data(for: req)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
                  let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let contentBlocks = json["content"] as? [[String: Any]] else {
                return #"{"actions":[{"type":"noop"}]}"#
            }
            let text = contentBlocks.compactMap { $0["text"] as? String }.joined()
            return text.isEmpty ? #"{"actions":[{"type":"noop"}]}"# : text

        case .appleIntelligence, .localCLI:
            return #"{"actions":[{"type":"noop"}]}"#
        }
    }
}
