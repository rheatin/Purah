import Foundation

public enum MemoryExtractionBackend: Equatable, Sendable {
    case snapshot(AISettingsSnapshot)
    case deterministicOnly
}

public final class MemoryConsolidator: Sendable {
    public typealias LLMExtractor = @Sendable (_ prompt: String, _ systemPrompt: String) async throws -> String
    public typealias CLIBatchRunner = @Sendable (_ prompt: String, _ systemPrompt: String, _ cliSnapshot: AISettingsSnapshot) async throws -> String

    public let store: PersonalMemoryStore
    public let llmExtractor: LLMExtractor?
    public let cliBatchRunner: CLIBatchRunner?

    public init(
        store: PersonalMemoryStore,
        llmExtractor: LLMExtractor? = nil,
        cliBatchRunner: CLIBatchRunner? = nil
    ) {
        self.store = store
        self.llmExtractor = llmExtractor
        self.cliBatchRunner = cliBatchRunner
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
            case .httpOpenAI:
                let key = settings.apiKey?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                if hasInjectedExtractor || !key.isEmpty || AIProviderCapabilities.isLoopbackURL(settings.endpoint) {
                    return .snapshot(settings)
                }
                return .deterministicOnly

            case .httpAnthropic:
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
    public func consolidateDeterministicTurn(
        userMessage: String,
        role: AIRolePreset? = nil,
        action: AIQuickActionType? = nil,
        isLongTermMemoryEnabled: Bool = true,
        namespaceOverride: String? = nil,
        hasUntrustedSelectionPassage: Bool = false,
        sourceSessionId: String? = nil,
        activeAppBundleId: String? = nil,
        now: Date = Date()
    ) -> MemoryTurnReceipt? {
        guard isLongTermMemoryEnabled else { return nil }
        let policy = AIRoleCapabilityPolicy.resolve(for: role, action: action)
        guard policy.participatesInScopedMemoryWrite else { return nil }

        let trimmedUser = userMessage.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedUser.isEmpty else { return nil }

        let resolvedRoleId = role?.id ?? action?.id
        let writePolicy = policy.memoryWritePolicy

        switch writePolicy {
        case .none:
            return nil

        case .transformExplicitProceduralOnly, .interpreterRoleScoped:
            if hasUntrustedSelectionPassage {
                return nil
            }
            let targetNS = namespaceOverride.map(PersonalMemoryNamespace.normalize)
                ?? policy.targetWriteNamespace(roleId: resolvedRoleId, activeAppBundleId: activeAppBundleId)
            let scopedExisting = store.activeItems(allowedNamespaces: [targetNS])
            guard let explicitActions = Self.detectExplicitIntentActions(
                in: trimmedUser,
                existingItems: scopedExisting
            ) else {
                return nil
            }
            let filtered = Self.filterActionsForWritePolicy(
                explicitActions,
                writePolicy: writePolicy,
                scopedExisting: scopedExisting
            )
            guard !filtered.isEmpty else { return nil }
            return store.applyActions(
                filtered,
                namespace: targetNS,
                memoryTypeOverride: .procedural,
                sourceSessionId: sourceSessionId,
                relatedAppBundleId: activeAppBundleId,
                now: now
            )

        case .assistantFull:
            let existingItems = store.activeItems()
            let resolvedDefaultNS = namespaceOverride.map(PersonalMemoryNamespace.normalize)
                ?? policy.targetWriteNamespace(
                    roleId: resolvedRoleId,
                    activeAppBundleId: activeAppBundleId,
                    isAppSpecific: Self.looksAppSpecificDirective(trimmedUser, activeAppBundleId: activeAppBundleId)
                )
            guard let explicitActions = Self.detectExplicitIntentActions(
                in: trimmedUser,
                existingItems: existingItems
            ), !explicitActions.isEmpty else {
                return nil
            }
            return store.applyActions(
                explicitActions,
                namespace: resolvedDefaultNS,
                sourceSessionId: sourceSessionId,
                relatedAppBundleId: activeAppBundleId,
                now: now
            )
        }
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
        namespaceOverride: String? = nil,
        hasUntrustedSelectionPassage: Bool = false,
        sourceSessionId: String? = nil,
        activeAppBundleId: String? = nil,
        aiService: AIAssistantService? = nil,
        now: Date = Date()
    ) async -> MemoryTurnReceipt? {
        guard isLongTermMemoryEnabled else { return nil }
        let policy = AIRoleCapabilityPolicy.resolve(for: role, action: action)
        guard policy.participatesInScopedMemoryWrite else { return nil }

        let trimmedUser = userMessage.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedUser.isEmpty else { return nil }

        let resolvedRoleId = role?.id ?? action?.id
        let writePolicy = policy.memoryWritePolicy

        switch writePolicy {
        case .none:
            return nil

        case .transformExplicitProceduralOnly:
            if hasUntrustedSelectionPassage {
                return nil
            }
            let targetNS = namespaceOverride.map(PersonalMemoryNamespace.normalize)
                ?? policy.targetWriteNamespace(roleId: resolvedRoleId, activeAppBundleId: activeAppBundleId)
            let scopedExisting = store.activeItems(allowedNamespaces: [targetNS])
            guard let explicitActions = Self.detectExplicitIntentActions(
                in: trimmedUser,
                existingItems: scopedExisting
            ) else {
                return nil
            }
            let filtered = Self.filterActionsForWritePolicy(
                explicitActions,
                writePolicy: .transformExplicitProceduralOnly,
                scopedExisting: scopedExisting
            )
            guard !filtered.isEmpty else { return nil }
            return store.applyActions(
                filtered,
                namespace: targetNS,
                memoryTypeOverride: .procedural,
                sourceSessionId: sourceSessionId,
                relatedAppBundleId: activeAppBundleId,
                now: now
            )

        case .interpreterRoleScoped:
            if hasUntrustedSelectionPassage {
                return nil
            }
            let targetNS = namespaceOverride.map(PersonalMemoryNamespace.normalize)
                ?? policy.targetWriteNamespace(roleId: resolvedRoleId, activeAppBundleId: activeAppBundleId)
            let scopedExisting = store.activeItems(allowedNamespaces: [targetNS])

            if let explicitActions = Self.detectExplicitIntentActions(
                in: trimmedUser,
                existingItems: scopedExisting
            ) {
                let filtered = Self.filterActionsForWritePolicy(
                    explicitActions,
                    writePolicy: .interpreterRoleScoped,
                    scopedExisting: scopedExisting
                )
                guard !filtered.isEmpty else { return nil }
                return store.applyActions(
                    filtered,
                    namespace: targetNS,
                    memoryTypeOverride: .procedural,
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
                from: scopedExisting,
                limit: 10
            )
            let extractionPrompt = Self.buildConsolidationUserPrompt(
                userMessage: trimmedUser,
                assistantMessage: assistantMessage,
                candidateMemories: candidates
            )

            do {
                let rawJSON: String
                if let llmExtractor {
                    rawJSON = try await llmExtractor(extractionPrompt, Self.interpreterConsolidationSystemPrompt)
                } else if !PurahPluginFileStorage.isRunningTests {
                    rawJSON = try await Self.executeQuietHTTPExtraction(
                        prompt: extractionPrompt,
                        systemPrompt: Self.interpreterConsolidationSystemPrompt,
                        snapshot: routedSnapshot
                    )
                } else {
                    return nil
                }

                let parsed = Self.parseConsolidationActions(from: rawJSON)
                let filtered = Self.filterActionsForWritePolicy(
                    parsed,
                    writePolicy: .interpreterRoleScoped,
                    scopedExisting: scopedExisting
                )
                guard !filtered.isEmpty else { return nil }

                return store.applyActions(
                    filtered,
                    namespace: targetNS,
                    memoryTypeOverride: .procedural,
                    sourceSessionId: sourceSessionId,
                    relatedAppBundleId: activeAppBundleId,
                    now: now
                )
            } catch {
                DiagnosticLogger.shared.warn("Memory", "Interpreter role memory consolidation skipped: \(error.localizedDescription)")
                return nil
            }

        case .assistantFull:
            let existingItems = store.activeItems()
            let resolvedDefaultNS = namespaceOverride.map(PersonalMemoryNamespace.normalize)
                ?? policy.targetWriteNamespace(
                    roleId: resolvedRoleId,
                    activeAppBundleId: activeAppBundleId,
                    isAppSpecific: Self.looksAppSpecificDirective(trimmedUser, activeAppBundleId: activeAppBundleId)
                )

            if let explicitActions = Self.detectExplicitIntentActions(
                in: trimmedUser,
                existingItems: existingItems
            ), !explicitActions.isEmpty {
                return store.applyActions(
                    explicitActions,
                    namespace: resolvedDefaultNS,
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
                    namespace: resolvedDefaultNS,
                    sourceSessionId: sourceSessionId,
                    relatedAppBundleId: activeAppBundleId,
                    now: now
                )
            } catch {
                DiagnosticLogger.shared.warn("Memory", "Background memory consolidation skipped: \(error.localizedDescription)")
                return nil
            }
        }
    }

    @discardableResult
    public func consolidateBatch(
        turns: [(user: String, assistant: String)],
        cliSnapshot: AISettingsSnapshot,
        isLongTermMemoryEnabled: Bool = true,
        namespace: String = PersonalMemoryNamespace.global,
        sourceSessionId: String? = nil,
        activeAppBundleId: String? = nil,
        allowSubprocessInTests: Bool = false,
        now: Date = Date()
    ) async -> MemoryTurnReceipt? {
        guard isLongTermMemoryEnabled,
              cliSnapshot.provider == .localCLI,
              !Task.isCancelled else {
            return nil
        }

        let substantiveTurns = turns.compactMap { pair -> (user: String, assistant: String)? in
            let u = pair.user.trimmingCharacters(in: .whitespacesAndNewlines)
            let a = pair.assistant.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !u.isEmpty else { return nil }
            return (u, a)
        }
        guard !substantiveTurns.isEmpty else { return nil }

        let existingItems = store.activeItems()
        let combinedQuery = substantiveTurns
            .suffix(4)
            .map { "\($0.user) \($0.assistant)" }
            .joined(separator: " ")
        let candidates = Self.selectCandidateMemories(
            query: combinedQuery,
            from: existingItems,
            limit: 12
        )
        let batchPrompt = Self.buildBatchConsolidationUserPrompt(
            turns: substantiveTurns,
            candidateMemories: candidates
        )

        do {
            try Task.checkCancellation()
            let rawJSON: String
            if let cliBatchRunner {
                rawJSON = try await cliBatchRunner(batchPrompt, Self.consolidationSystemPrompt, cliSnapshot)
            } else if let llmExtractor {
                rawJSON = try await llmExtractor(batchPrompt, Self.consolidationSystemPrompt)
            } else if !PurahPluginFileStorage.isRunningTests || allowSubprocessInTests {
                rawJSON = try await Self.executeQuietCLIBatchExtraction(
                    prompt: batchPrompt,
                    systemPrompt: Self.consolidationSystemPrompt,
                    snapshot: cliSnapshot
                )
            } else {
                return nil
            }

            try Task.checkCancellation()
            let actions = Self.parseConsolidationActions(from: rawJSON)
            let actionable = actions.filter { $0 != .noop }
            guard !actionable.isEmpty, !Task.isCancelled else { return nil }

            return store.applyActions(
                actionable,
                namespace: PersonalMemoryNamespace.normalize(namespace),
                sourceSessionId: sourceSessionId,
                relatedAppBundleId: activeAppBundleId,
                now: now
            )
        } catch is CancellationError {
            return nil
        } catch {
            if !Task.isCancelled {
                DiagnosticLogger.shared.warn("Memory", "CLI batch memory consolidation skipped: \(error.localizedDescription)")
            }
            return nil
        }
    }

    public static let episodicDigestSystemPrompt = """
    You distill a completed conversation chapter into a compact episodic digest.
    Output ONLY valid raw JSON with no prose or markdown fences:
    {"title": "short 3-6 word topic title", "summary": "1-2 concise sentences capturing the user's goal, decision or outcome, and any follow-ups.", "keywords": ["k1", "k2", "k3"]}
    """

    public static func distillEpisodicDigest(
        session: AIChatSession,
        messages: [AIChatMessage],
        digestId: String? = nil,
        settings: AISettingsSnapshot,
        assistant: AIAssistantService
    ) async -> AISessionEpisodicDigest? {
        guard settings.provider != .localCLI else { return nil }
        let substantive = messages.filter {
            !$0.isError
                && !$0.isChapterBoundary
                && $0.role != .system
                && !$0.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        guard substantive.count >= 2 else { return nil }

        let turnsBlock = substantive.suffix(12).map { msg -> String in
            let speaker = msg.role == .user ? "User" : "Assistant"
            let body = msg.content
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .prefix(500)
            return "\(speaker): \(body)"
        }.joined(separator: "\n")

        let titleHint = session.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let userPrompt = """
        Session Title: \(titleHint.isEmpty ? "(untitled)" : titleHint)
        Messages:
        \(turnsBlock)
        """

        let request = AIExecutionRequest(
            messages: [AIChatMessage(role: .user, content: userPrompt)],
            settings: settings,
            systemPromptOverride: episodicDigestSystemPrompt
        )

        do {
            let rawOutput = try await assistant.streamChat(request)
            let strippedThink = AIThinkAndChoicesParser.parse(raw: rawOutput).cleanText
            return parseEpisodicDigest(
                from: strippedThink,
                session: session,
                substantive: substantive,
                digestId: digestId
            )
        } catch {
            DiagnosticLogger.shared.warn("Memory", "Episodic digest distillation skipped: \(error.localizedDescription)")
            return nil
        }
    }

    public static func parseEpisodicDigest(
        from rawOutput: String,
        session: AIChatSession,
        substantive: [AIChatMessage],
        digestId: String? = nil,
        updatedAt: Date? = nil
    ) -> AISessionEpisodicDigest? {
        let cleaned = extractJSONObjectString(from: rawOutput)
        guard let data = cleaned.data(using: .utf8) else { return nil }

        struct DigestPayload: Decodable {
            let title: String?
            let summary: String?
            let keywords: [String]?
        }

        guard let payload = try? JSONDecoder().decode(DigestPayload.self, from: data) else {
            return nil
        }
        let summary = (payload.summary ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !summary.isEmpty else { return nil }

        let rawTitle = (payload.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let fallbackTitle = PersonalMemoryStore.makeEpisodicDigest(
            from: session,
            messages: substantive,
            digestId: digestId
        )?.title ?? session.title
        let resolvedTitle = rawTitle.isEmpty ? fallbackTitle : String(rawTitle.prefix(80))

        let cleanedKeywords = (payload.keywords ?? [])
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let keywords = cleanedKeywords.isEmpty
            ? PersonalMemoryStore.extractKeywords(from: "\(resolvedTitle) \(summary)")
            : Array(cleanedKeywords.prefix(12))

        return AISessionEpisodicDigest(
            id: digestId ?? session.id,
            title: resolvedTitle,
            summary: String(summary.prefix(700)),
            keywords: keywords,
            relatedAppBundleId: nil,
            turnCount: substantive.count,
            createdAt: substantive.first?.timestamp ?? session.createdAt,
            updatedAt: updatedAt ?? substantive.last?.timestamp ?? session.updatedAt
        )
    }

    private static func filterActionsForWritePolicy(
        _ actions: [MemoryConsolidationAction],
        writePolicy: AIMemoryWritePolicy,
        scopedExisting: [PersonalMemoryItem]
    ) -> [MemoryConsolidationAction] {
        let scopedIds = Set(scopedExisting.map(\.id))
        var result: [MemoryConsolidationAction] = []

        for action in actions {
            switch writePolicy {
            case .assistantFull:
                if action != .noop {
                    result.append(action)
                }

            case .interpreterRoleScoped, .transformExplicitProceduralOnly:
                switch action {
                case .noop:
                    continue
                case .add(let category, let content, let keywords, let isCore, let durability, let expiresInDays):
                    guard PersonalMemoryType.defaultType(for: category) == .procedural else {
                        continue
                    }
                    result.append(.add(
                        category: category,
                        content: content,
                        keywords: keywords,
                        isCore: isCore,
                        durability: durability,
                        expiresInDays: expiresInDays
                    ))
                case .supersede(let oldId, let category, let newContent, let keywords, let durability, let expiresInDays):
                    guard scopedIds.contains(oldId),
                          PersonalMemoryType.defaultType(for: category) == .procedural else {
                        continue
                    }
                    result.append(.supersede(
                        oldId: oldId,
                        category: category,
                        newContent: newContent,
                        keywords: keywords,
                        durability: durability,
                        expiresInDays: expiresInDays
                    ))
                case .update(let targetId, let content, let keywords, let durability, let expiresInDays):
                    guard scopedIds.contains(targetId) else { continue }
                    result.append(.update(
                        targetId: targetId,
                        content: content,
                        keywords: keywords,
                        durability: durability,
                        expiresInDays: expiresInDays
                    ))
                case .delete(let targetId):
                    guard scopedIds.contains(targetId) else { continue }
                    result.append(.delete(targetId: targetId))
                }

            case .none:
                continue
            }
        }
        return result
    }

    private static func looksAppSpecificDirective(_ text: String, activeAppBundleId: String?) -> Bool {
        guard let bundle = activeAppBundleId?.trimmingCharacters(in: .whitespacesAndNewlines),
              !bundle.isEmpty else {
            return false
        }
        let lower = text.lowercased()
        let appMarkers = [
            "in this app", "for this app", "when in ", "inside this app",
            "在此应用中", "在这个应用中", "在此軟體中", "在当前应用中"
        ]
        if appMarkers.contains(where: { lower.contains($0) }) {
            return true
        }
        if let appShort = bundle.split(separator: ".").last?.lowercased(),
           appShort.count >= 3,
           lower.contains("in \(appShort)") || lower.contains("在 \(appShort)") || lower.contains("在\(appShort)") {
            return true
        }
        return false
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
            "glossary", "terminology", "untranslated", "do not translate", "don't translate",
            "translate as", "always keep", "format as", "explain with",
            "喜欢", "偏好", "默认", "預設", "习惯", "習慣", "风格", "風格", "语气", "語氣", "中文", "英文",
            "术语", "術語", "译为", "譯為", "不翻译", "不翻譯", "保留原文", "直译", "意译", "润色", "潤飾", "优先", "優先"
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
    - {"type": "add", "category": "preference|profile|project|workflow|relationship|decision", "content": "concise durable fact", "keywords": ["k1", "k2"], "isCore": true|false, "durability": "permanent|temporary", "expiresInDays": 14}
    - {"type": "update", "targetId": "<existing_id>", "content": "refined fact", "keywords": ["k1", "k2"], "durability": "permanent|temporary", "expiresInDays": 14}
    - {"type": "supersede", "oldId": "<existing_id>", "category": "preference|profile|project|workflow|relationship|decision", "newContent": "new fact replacing outdated fact", "keywords": ["k1", "k2"], "durability": "permanent|temporary", "expiresInDays": 14}
    - {"type": "delete", "targetId": "<existing_id>"}
    - {"type": "noop"}

    Strict rules:
    1. Quality over quantity (default to NOOP): Return {"actions": [{"type": "noop"}]} for transient questions, one-off debugging, transient task mechanics (e.g. "User asked to fix a button"), translations, code explanations, or greetings.
    2. Only store genuinely valuable user preferences, personal profile facts, recurring workflows, relationships, key project architecture decisions, ongoing short-term initiatives, or explicit remember/forget requests.
    3. Durability classification: Use "durability": "permanent" (default) for stable identity, preferences, relationships, recurring workflows, and lasting architecture decisions. Use "durability": "temporary" (and optional positive integer "expiresInDays") for ongoing short-term projects, deadlines, travel, or transient life situations. Omit "expiresInDays" when permanent.
    4. Strict language lock: Write every memory's content in the EXACT language the user writes in (Chinese conversations -> Chinese memories, never English translations). Preserve code symbols, file paths, and product names verbatim.
    5. Never store passwords, API keys, tokens, or secrets.
    6. If a new fact contradicts an existing memory, emit "supersede" with oldId instead of duplicating.
    7. Output raw JSON only, with no prose.
    """

    public static let interpreterConsolidationSystemPrompt = """
    You are Purah's role-scoped procedural memory consolidator for code explanation and summarization roles.
    Given existing role-scoped procedural rules and the latest User/Assistant exchange, output ONLY valid JSON matching:
    {"actions": [ ... ]}

    Allowed action objects:
    - {"type": "add", "category": "preference|workflow", "content": "concise durable user stack/style rule", "keywords": ["k1", "k2"], "isCore": false, "durability": "permanent|temporary"}
    - {"type": "update", "targetId": "<existing_id>", "content": "refined rule", "keywords": ["k1", "k2"], "durability": "permanent|temporary"}
    - {"type": "supersede", "oldId": "<existing_id>", "category": "preference|workflow", "newContent": "new rule", "keywords": ["k1", "k2"], "durability": "permanent|temporary"}
    - {"type": "delete", "targetId": "<existing_id>"}
    - {"type": "noop"}

    Strict rules:
    1. NEVER summarize third-party input documents, pasted articles, or foreign codebases as user biography.
    2. Quality over quantity (default to NOOP): ONLY extract durable user preferences about explanation style, summary format, or the user's own stated coding stack/workflow conventions. Ignore transient task mechanics ("User asked to fix a button").
    3. Strict language lock: Write every memory's content in the EXACT language the user writes in (Chinese conversations -> Chinese memories, never English translations). Preserve code symbols, file paths, and product names verbatim.
    4. Return {"actions": [{"type": "noop"}]} when no durable user rule or preference is expressed.
    5. Never store passwords, API keys, tokens, or secrets.
    6. Output raw JSON only, with no prose.
    """

    public static func buildBatchConsolidationUserPrompt(
        turns: [(user: String, assistant: String)],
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

        let turnsBlock = turns.suffix(8).enumerated().map { idx, pair in
            let u = String(pair.user.prefix(900))
            let a = String(pair.assistant.prefix(600))
            return "Turn \(idx + 1) User: \(u)\nTurn \(idx + 1) Assistant: \(a)"
        }.joined(separator: "\n\n")

        return """
        Existing active memories:
        \(existingBlock)

        Conversation chapter turns:
        \(turnsBlock)
        """
    }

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

    private static func executeQuietCLIBatchExtraction(
        prompt: String,
        systemPrompt: String,
        snapshot: AISettingsSnapshot
    ) async throws -> String {
        guard let cliPath = AIAssistantService.resolveCLIPathStatic(
            for: snapshot.cli,
            customPath: snapshot.customCLIPath
        ) else {
            return #"{"actions":[{"type":"noop"}]}"#
        }

        let fullPrompt = "\(systemPrompt)\n\n\(prompt)"
        let args = AIAssistantService.resolveCLIArguments(
            executable: snapshot.cli,
            cliPath: cliPath,
            customCLIArguments: snapshot.customCLIArguments,
            customCLIArgumentsAreInferred: snapshot.customCLIArgumentsAreInferred,
            discoveredContract: snapshot.discoveredCLIContract,
            promptText: fullPrompt,
            model: snapshot.model,
            resumeSessionId: nil
        )

        let processBox = CancellableCLIProcessBox()

        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            let rawStdout = try await processBox.run(executablePath: cliPath, arguments: args)
            try Task.checkCancellation()
            return unwrapCLIOutputToPlainText(rawStdout)
        } onCancel: {
            processBox.terminateIfRunning()
        }
    }

    private static func unwrapCLIOutputToPlainText(_ raw: String) -> String {
        var collected: [String] = []
        for line in raw.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            if let event = AICLIStreamDecoder.decode(line: trimmed) {
                if case .text(let chunk) = event, !chunk.hasPrefix("<think>") {
                    collected.append(chunk)
                }
                continue
            }
            if trimmed.hasPrefix("{"),
               let data = trimmed.data(using: .utf8),
               let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let type = obj["type"] as? String {
                if type == "text",
                   let part = obj["part"] as? [String: Any],
                   let text = part["text"] as? String {
                    collected.append(text)
                }
                continue
            }
        }
        if !collected.isEmpty {
            return collected.joined()
        }
        return raw
    }
}

private final class CancellableCLIProcessBox: @unchecked Sendable {
    private let lock = NSLock()
    private var process: Process?
    private var cancelled = false

    func terminateIfRunning() {
        lock.lock()
        cancelled = true
        let proc = process
        lock.unlock()
        if let proc, proc.isRunning {
            proc.terminate()
        }
    }

    private func installProcessIfNotCancelled(_ proc: Process) throws {
        try lock.withLock {
            if cancelled {
                throw CancellationError()
            }
            self.process = proc
        }
    }

    private var isCancelledFlag: Bool {
        lock.withLock { cancelled }
    }

    func run(executablePath: String, arguments: [String]) async throws -> String {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: executablePath)
        proc.arguments = arguments
        proc.qualityOfService = .utility
        proc.standardInput = FileHandle.nullDevice

        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = errPipe

        try installProcessIfNotCancelled(proc)

        return try await withCheckedThrowingContinuation { continuation in
            let resumed = LockedResumeOnce()
            proc.terminationHandler = { finished in
                let data = outPipe.fileHandleForReading.readDataToEndOfFile()
                _ = errPipe.fileHandleForReading.readDataToEndOfFile()
                let text = String(data: data, encoding: .utf8) ?? ""
                if finished.terminationReason == .uncaughtSignal {
                    resumed.resumeOnce { continuation.resume(throwing: CancellationError()) }
                } else {
                    resumed.resumeOnce { continuation.resume(returning: text) }
                }
            }
            do {
                try proc.run()
                if self.isCancelledFlag && proc.isRunning {
                    proc.terminate()
                }
            } catch {
                resumed.resumeOnce { continuation.resume(throwing: error) }
            }
        }
    }
}

private final class LockedResumeOnce: @unchecked Sendable {
    private let lock = NSLock()
    private var didResume = false

    func resumeOnce(_ block: () -> Void) {
        lock.lock()
        guard !didResume else {
            lock.unlock()
            return
        }
        didResume = true
        lock.unlock()
        block()
    }
}
