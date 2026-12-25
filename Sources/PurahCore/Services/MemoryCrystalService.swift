// Sources/PurahCore/Services/MemoryCrystalService.swift
import Foundation
import SQLite3

private let crystalSQLiteTransient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

public enum CrystalOrigin: String, Codable, Sendable {
    case nucleus
    case seed
}

public enum CrystalStage: String, Codable, Sendable {
    case candidate
    case formal
}

public enum CrystalTermStatus: String, Codable, Sendable {
    case latent
    case contour
    case nucleus
}

public struct CrystalOccurrence: Codable, Equatable, Sendable {
    public var sessionId: String
    public var turnId: String
    public var day: String

    public init(sessionId: String, turnId: String, day: String) {
        self.sessionId = sessionId
        self.turnId = turnId
        self.day = day
    }

    public static func dayString(from date: Date) -> String {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: date)
    }
}

public struct MemoryCrystal: Identifiable, Codable, Equatable, Sendable {
    public var id: String
    public var origin: CrystalOrigin
    public var stage: CrystalStage
    public var name: String
    public var summary: String
    public var dormant: Bool
    public var slot: Int?
    public var mentionCount: Int
    public var turnIds: [String]
    public var sessionIds: [String]
    public var days: [String]
    public var promotedMemoryId: String?
    public var createdAt: Date
    public var updatedAt: Date
    public var formalAt: Date?

    public init(
        id: String = UUID().uuidString,
        origin: CrystalOrigin,
        stage: CrystalStage = .candidate,
        name: String,
        summary: String = "",
        dormant: Bool = false,
        slot: Int? = nil,
        mentionCount: Int = 0,
        turnIds: [String] = [],
        sessionIds: [String] = [],
        days: [String] = [],
        promotedMemoryId: String? = nil,
        createdAt: Date = Date(),
        updatedAt: Date = Date(),
        formalAt: Date? = nil
    ) {
        self.id = id
        self.origin = origin
        self.stage = stage
        self.name = name
        self.summary = summary
        self.dormant = dormant
        self.slot = slot
        self.mentionCount = max(0, mentionCount)
        self.turnIds = turnIds
        self.sessionIds = sessionIds
        self.days = days
        self.promotedMemoryId = promotedMemoryId
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.formalAt = formalAt
    }
}

public struct CrystalRelation: Identifiable, Equatable, Sendable {
    public var id: String
    public var name: String
    public var stage: CrystalStage
    public var sharedTurns: Int

    public init(id: String, name: String, stage: CrystalStage, sharedTurns: Int) {
        self.id = id
        self.name = name
        self.stage = stage
        self.sharedTurns = sharedTurns
    }
}

public struct CrystalThresholds: Sendable, Equatable {
    public var contourCount: Int
    public var contourTurns: Int
    public var contourSpread: Int
    public var nucleusCount: Int
    public var nucleusTurns: Int
    public var nucleusSpread: Int
    public var dormantAfterDays: Int
    public var maxSeedSlots: Int

    public init(
        contourCount: Int = 4,
        contourTurns: Int = 3,
        contourSpread: Int = 2,
        nucleusCount: Int = 8,
        nucleusTurns: Int = 5,
        nucleusSpread: Int = 2,
        dormantAfterDays: Int = 14,
        maxSeedSlots: Int = 3
    ) {
        self.contourCount = max(1, contourCount)
        self.contourTurns = max(1, contourTurns)
        self.contourSpread = max(1, contourSpread)
        self.nucleusCount = max(self.contourCount, nucleusCount)
        self.nucleusTurns = max(self.contourTurns, nucleusTurns)
        self.nucleusSpread = max(self.contourSpread, nucleusSpread)
        self.dormantAfterDays = max(1, dormantAfterDays)
        self.maxSeedSlots = max(1, maxSeedSlots)
    }
}

public struct CrystalTurnResult: Equatable, Sendable {
    public var recordedTerms: [String]
    public var newlyContouredTerms: [String]
    public var newlyNucleated: [MemoryCrystal]
    public var wokenCrystals: [MemoryCrystal]
    public var touchedCrystalIds: [String]

    public init(
        recordedTerms: [String] = [],
        newlyContouredTerms: [String] = [],
        newlyNucleated: [MemoryCrystal] = [],
        wokenCrystals: [MemoryCrystal] = [],
        touchedCrystalIds: [String] = []
    ) {
        self.recordedTerms = recordedTerms
        self.newlyContouredTerms = newlyContouredTerms
        self.newlyNucleated = newlyNucleated
        self.wokenCrystals = wokenCrystals
        self.touchedCrystalIds = touchedCrystalIds
    }
}

public enum MemoryCrystalError: LocalizedError, Equatable, Sendable {
    case invalidTerm
    case slotsFull
    case invalidSlot(Int)
    case crystalNotFound(String)
    case memoryPromotionFailed

    public var errorDescription: String? {
        switch self {
        case .invalidTerm:
            return "The provided crystal name is empty, too short/long, numeric, or too generic."
        case .slotsFull:
            return "All Focus Seed slots are currently occupied. Move a seed to the backpack before planting a new one."
        case .invalidSlot(let slot):
            return "Focus Seed slot \(slot) is out of bounds."
        case .crystalNotFound(let id):
            return "Crystal '\(id)' was not found."
        case .memoryPromotionFailed:
            return "Failed to write promoted crystal into personal memory store."
        }
    }
}

public final class MemoryCrystalService: @unchecked Sendable {
    public let directoryURL: URL
    public let databaseURL: URL
    public let thresholds: CrystalThresholds

    private let lock = NSLock()
    private var db: OpaquePointer?
    private var schemaInitialized: Bool = false

    public init(
        directoryURL: URL,
        thresholds: CrystalThresholds = CrystalThresholds()
    ) {
        let resolvedDir = Self.isolatedDirectoryIfNeeded(directoryURL)
        self.directoryURL = resolvedDir
        self.databaseURL = resolvedDir.appendingPathComponent("memory_crystals.sqlite3")
        self.thresholds = thresholds
        if FileManager.default.fileExists(atPath: databaseURL.path) {
            lock.lock()
            _ = ensureDatabaseOpenLocked()
            lock.unlock()
        }
    }

    public convenience init(
        fileStorage: PurahPluginFileStorage,
        thresholds: CrystalThresholds = CrystalThresholds()
    ) {
        let candidate = fileStorage.dataDirectory.appendingPathComponent("memory", isDirectory: true)
        self.init(directoryURL: candidate, thresholds: thresholds)
    }

    public convenience init(
        memoryStore: PersonalMemoryStore,
        thresholds: CrystalThresholds = CrystalThresholds()
    ) {
        self.init(directoryURL: memoryStore.directoryURL, thresholds: thresholds)
    }

    public convenience init(thresholds: CrystalThresholds = CrystalThresholds()) {
        if Self.isRunningInTests {
            let isolated = FileManager.default.temporaryDirectory
                .appendingPathComponent("purah-tests", isDirectory: true)
                .appendingPathComponent("MemoryCrystals", isDirectory: true)
                .appendingPathComponent(UUID().uuidString, isDirectory: true)
            self.init(directoryURL: isolated, thresholds: thresholds)
        } else {
            self.init(fileStorage: PurahPluginFileStorage(pluginId: "ai"), thresholds: thresholds)
        }
    }

    deinit {
        lock.lock()
        if let db {
            sqlite3_close_v2(db)
            self.db = nil
        }
        lock.unlock()
    }

    private static var isRunningInTests: Bool {
        PurahPluginFileStorage.isRunningTests ||
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
    }

    private static func isolatedDirectoryIfNeeded(_ url: URL) -> URL {
        guard isRunningInTests else { return url }
        let liveBase = PurahPluginFileStorage.baseApplicationSupportDirectory
            .deletingLastPathComponent()
            .standardizedFileURL
            .path
        let candidatePath = url.standardizedFileURL.path
        if candidatePath == liveBase || candidatePath.hasPrefix(liveBase + "/") {
            return FileManager.default.temporaryDirectory
                .appendingPathComponent("purah-tests", isDirectory: true)
                .appendingPathComponent("MemoryCrystals", isDirectory: true)
                .appendingPathComponent(UUID().uuidString, isDirectory: true)
        }
        return url
    }

    // MARK: - SQLite Schema

    @discardableResult
    private func ensureDatabaseOpenLocked() -> OpaquePointer? {
        if let db, schemaInitialized {
            return db
        }

        try? FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)

        var handle: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        let openResult = sqlite3_open_v2(databaseURL.path, &handle, flags, nil)
        guard openResult == SQLITE_OK, let handle else {
            if let handle {
                sqlite3_close_v2(handle)
            }
            DiagnosticLogger.shared.error("Memory", "Failed to open SQLite crystal database at \(databaseURL.path)")
            return nil
        }
        self.db = handle
        self.schemaInitialized = true

        executeRawLocked("PRAGMA journal_mode = WAL;")
        executeRawLocked("PRAGMA synchronous = NORMAL;")
        executeRawLocked("PRAGMA foreign_keys = ON;")

        executeRawLocked("""
        CREATE TABLE IF NOT EXISTS crystal_terms (
            term TEXT PRIMARY KEY,
            display_name TEXT NOT NULL,
            status TEXT NOT NULL DEFAULT 'latent',
            mention_count INTEGER NOT NULL DEFAULT 0,
            turn_ids_json TEXT NOT NULL DEFAULT '[]',
            session_ids_json TEXT NOT NULL DEFAULT '[]',
            days_json TEXT NOT NULL DEFAULT '[]',
            occurrences_json TEXT NOT NULL DEFAULT '[]',
            crystal_id TEXT,
            created_at REAL NOT NULL,
            updated_at REAL NOT NULL
        );
        """)

        executeRawLocked("""
        CREATE INDEX IF NOT EXISTS idx_crystal_terms_status
        ON crystal_terms(status, updated_at DESC);
        """)

        executeRawLocked("""
        CREATE TABLE IF NOT EXISTS crystals (
            id TEXT PRIMARY KEY,
            origin TEXT NOT NULL,
            stage TEXT NOT NULL DEFAULT 'candidate',
            name TEXT NOT NULL,
            normalized_name TEXT NOT NULL,
            summary TEXT NOT NULL DEFAULT '',
            dormant INTEGER NOT NULL DEFAULT 0,
            slot INTEGER,
            mention_count INTEGER NOT NULL DEFAULT 0,
            turn_ids_json TEXT NOT NULL DEFAULT '[]',
            session_ids_json TEXT NOT NULL DEFAULT '[]',
            days_json TEXT NOT NULL DEFAULT '[]',
            promoted_memory_id TEXT,
            created_at REAL NOT NULL,
            updated_at REAL NOT NULL,
            formal_at REAL
        );
        """)

        executeRawLocked("""
        CREATE INDEX IF NOT EXISTS idx_crystals_stage_dormant
        ON crystals(stage, dormant, updated_at DESC);
        """)

        executeRawLocked("""
        CREATE INDEX IF NOT EXISTS idx_crystals_slot
        ON crystals(slot);
        """)

        executeRawLocked("""
        CREATE INDEX IF NOT EXISTS idx_crystals_normalized_name
        ON crystals(normalized_name);
        """)

        executeRawLocked("""
        CREATE TABLE IF NOT EXISTS crystal_materials (
            id TEXT PRIMARY KEY,
            crystal_id TEXT NOT NULL,
            session_id TEXT NOT NULL,
            turn_id TEXT NOT NULL,
            day TEXT NOT NULL,
            excerpt TEXT NOT NULL DEFAULT '',
            created_at REAL NOT NULL,
            FOREIGN KEY (crystal_id) REFERENCES crystals(id) ON DELETE CASCADE
        );
        """)

        executeRawLocked("""
        CREATE UNIQUE INDEX IF NOT EXISTS idx_crystal_materials_unique_turn
        ON crystal_materials(crystal_id, turn_id);
        """)

        executeRawLocked("""
        CREATE INDEX IF NOT EXISTS idx_crystal_materials_turn
        ON crystal_materials(turn_id, crystal_id);
        """)

        return handle
    }

    private func executeRawLocked(_ sql: String) {
        guard let db else { return }
        sqlite3_exec(db, sql, nil, nil, nil)
    }

    // MARK: - Deterministic Prose Stripping & Term Normalization

    private static let fencedCodeRegex = try! NSRegularExpression(
        pattern: #"```[\s\S]*?(?:```|$)"#,
        options: []
    )

    private static let systemBlockRegex = try! NSRegularExpression(
        pattern: #"<(personal_memory|personal_core_profile|resonant_personal_context|system-reminder|think)\b[^>]*>[\s\S]*?</\1>"#,
        options: [.caseInsensitive]
    )

    private static let xmlTagRegex = try! NSRegularExpression(
        pattern: #"</?[A-Za-z_][A-Za-z0-9_:.-]*(?:\s+[^<>]*)?/?>"#,
        options: []
    )

    public static func stripToUserProse(_ text: String) -> String {
        guard !text.isEmpty else { return "" }
        var cleaned = text

        cleaned = fencedCodeRegex.stringByReplacingMatches(
            in: cleaned,
            options: [],
            range: NSRange(location: 0, length: (cleaned as NSString).length),
            withTemplate: "\n"
        )
        cleaned = systemBlockRegex.stringByReplacingMatches(
            in: cleaned,
            options: [],
            range: NSRange(location: 0, length: (cleaned as NSString).length),
            withTemplate: "\n"
        )
        cleaned = xmlTagRegex.stringByReplacingMatches(
            in: cleaned,
            options: [],
            range: NSRange(location: 0, length: (cleaned as NSString).length),
            withTemplate: " "
        )

        let keptLines = cleaned
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && $0.count <= 240 }

        let joined = keptLines.joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if joined.count <= 1_500 {
            return joined
        }
        return String(joined.prefix(1_500))
    }

    private static let outerWrapperCharacters = CharacterSet(
        charactersIn: "《》【】「」『』\"'`''“”‘’<>()[]{}.,;:!?。，；：！？、· "
    ).union(.whitespacesAndNewlines)

    private static let genericStopTerms: Set<String> = [
        // Chinese (Simplified & Traditional)
        "这个", "那个", "这些", "那些", "什么", "怎么", "为什么", "问题", "功能", "方案",
        "项目", "代码", "文件", "内容", "信息", "数据", "系统", "地方", "时候", "事情",
        "东西", "部分", "方式", "方法", "结果", "情况", "需要", "可以", "已经", "应该",
        "现在", "今天", "明天", "昨天", "最近", "一下", "一些", "一个", "我们", "你们",
        "他们", "自己", "大家", "需求", "任务", "工作", "版本", "测试", "配置", "环境",
        "接口", "模块", "页面", "组件", "工具", "服务", "流程", "逻辑", "报错", "错误",
        "日志", "文档", "记录", "备注", "总结", "计划", "目标", "建议", "想法", "思路",
        "细节", "這個", "那個", "問題", "專案", "代碼", "檔案", "系統", "測試", "錯誤",
        "日誌", "文檔", "細節", "計劃", "建議", "邏輯", "模塊", "組件", "配置",
        // English
        "this", "that", "these", "those", "here", "there", "thing", "things", "stuff",
        "issue", "issues", "problem", "problems", "project", "projects", "code", "codebase",
        "file", "files", "feature", "features", "function", "functions", "method", "methods",
        "class", "module", "component", "service", "system", "data", "info", "information",
        "content", "text", "note", "notes", "task", "tasks", "work", "plan", "goal", "idea",
        "error", "errors", "bug", "bugs", "log", "logs", "test", "tests", "config", "setup",
        "build", "version", "update", "change", "changes", "fix", "help", "question", "answer",
        "example", "sample", "default", "value", "result", "output", "input", "user", "users",
        "client", "server", "app", "application", "tool", "tools", "doc", "docs", "document",
        "page", "view", "screen", "button", "list", "item", "items", "today", "tomorrow",
        "yesterday", "now", "later", "soon", "solution", "design", "detail", "details"
    ]

    private static func cleanDisplayTerm(_ raw: String) -> String {
        var current = raw.trimmingCharacters(in: outerWrapperCharacters)
        while !current.isEmpty {
            let next = current.trimmingCharacters(in: outerWrapperCharacters)
            if next == current { break }
            current = next
        }
        return current
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    public static func normalizeTerm(_ raw: String) -> String? {
        let cleaned = cleanDisplayTerm(raw)
        guard cleaned.count >= 2, cleaned.count <= 24 else { return nil }

        let isPureASCII = cleaned.unicodeScalars.allSatisfy { $0.isASCII }
        let normalized = isPureASCII ? cleaned.lowercased() : cleaned

        // Reject pure numbers / numeric dates / percentages.
        let numericAllowed = CharacterSet.decimalDigits.union(CharacterSet(charactersIn: ".,-/:%+ "))
        let hasDigit = normalized.unicodeScalars.contains { CharacterSet.decimalDigits.contains($0) }
        if hasDigit && normalized.unicodeScalars.allSatisfy({ numericAllowed.contains($0) }) {
            return nil
        }

        // Reject generic Chinese / English stop-terms.
        if genericStopTerms.contains(normalized) || genericStopTerms.contains(normalized.lowercased()) {
            return nil
        }

        return normalized
    }

    // MARK: - Deterministic & LLM Appellation Extraction

    private static let bracketedExtractors: [NSRegularExpression] = {
        let patterns = [
            #"《([^《》\n]{2,24})》"#,
            #"「([^「」\n]{2,24})」"#,
            #"『([^『』\n]{2,24})』"#,
            #"【([^【】\n]{2,24})】"#,
            #"`([A-Za-z][A-Za-z0-9._/-]{1,23})`"#
        ]
        return patterns.compactMap { try? NSRegularExpression(pattern: $0, options: []) }
    }()

    private static let camelCaseRegex = try! NSRegularExpression(
        pattern: #"\b([A-Z][a-z0-9]+[A-Z][A-Za-z0-9]*|[a-z]+[A-Z][A-Za-z0-9]*)\b"#,
        options: []
    )

    private static let hyphenatedSlugRegex = try! NSRegularExpression(
        pattern: #"\b([A-Za-z][A-Za-z0-9]*(?:-[A-Za-z0-9]+)+)\b"#,
        options: []
    )

    public static func extractDeterministicAppellations(from prose: String) -> [String] {
        guard !prose.isEmpty else { return [] }
        let cleaned = stripToUserProse(prose)
        guard !cleaned.isEmpty else { return [] }

        let nsText = cleaned as NSString
        let fullRange = NSRange(location: 0, length: nsText.length)

        var results: [String] = []
        var seen = Set<String>()

        func consider(_ raw: String) {
            guard results.count < 16 else { return }
            guard let normalized = normalizeTerm(raw) else { return }
            if seen.insert(normalized).inserted {
                let display = cleanDisplayTerm(raw)
                results.append(display.isEmpty ? normalized : display)
            }
        }

        for regex in bracketedExtractors {
            for match in regex.matches(in: cleaned, options: [], range: fullRange) where match.numberOfRanges >= 2 {
                consider(nsText.substring(with: match.range(at: 1)))
            }
        }

        for match in camelCaseRegex.matches(in: cleaned, options: [], range: fullRange) where match.numberOfRanges >= 2 {
            consider(nsText.substring(with: match.range(at: 1)))
        }

        for match in hyphenatedSlugRegex.matches(in: cleaned, options: [], range: fullRange) where match.numberOfRanges >= 2 {
            consider(nsText.substring(with: match.range(at: 1)))
        }

        return results
    }

    public static let llmAppellationSystemPrompt = """
    You are Purah's passive concept-appellation clerk.
    Extract up to 8 concrete named entities, project names, products, recurring systems, or distinctive concepts mentioned by the user.
    Output ONLY valid raw JSON with no prose or markdown fences:
    {"terms": ["PurahCore", "深海引擎"]}

    Rules:
    1. Strictly preserve the user's original language and exact naming.
    2. Ignore generic words ("project", "code", "issue", "问题", "功能", "方案", "文件"), dates, and pure numbers.
    3. Return {"terms": []} if no specific named appellation is present.
    """

    public static func extractAppellationsWithLLM(
        userText: String,
        settings: AISettingsSnapshot,
        assistant: AIAssistantService
    ) async -> [String] {
        let prose = stripToUserProse(userText)
        let deterministic = extractDeterministicAppellations(from: prose)
        guard !prose.isEmpty, settings.provider != .localCLI else {
            return deterministic
        }

        let request = AIExecutionRequest(
            messages: [AIChatMessage(role: .user, content: prose)],
            settings: settings,
            systemPromptOverride: llmAppellationSystemPrompt
        )

        do {
            let rawOutput = try await assistant.streamChat(request)
            let stripped = AIThinkAndChoicesParser.parse(raw: rawOutput).cleanText
            let llmTerms = parseAppellationTerms(from: stripped)
            var merged: [String] = []
            var seen = Set<String>()
            for raw in deterministic + llmTerms {
                guard let normalized = normalizeTerm(raw) else { continue }
                if seen.insert(normalized).inserted {
                    let display = cleanDisplayTerm(raw)
                    merged.append(display.isEmpty ? normalized : display)
                }
            }
            return Array(merged.prefix(16))
        } catch {
            DiagnosticLogger.shared.warn("Memory", "LLM appellation extraction fallback to deterministic: \(error.localizedDescription)")
            return deterministic
        }
    }

    private static func parseAppellationTerms(from raw: String) -> [String] {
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
           openBrace <= closeBrace,
           let data = String(trimmed[openBrace...closeBrace]).data(using: .utf8) {
            struct Payload: Decodable { let terms: [String]? }
            if let payload = try? JSONDecoder().decode(Payload.self, from: data) {
                return payload.terms ?? []
            }
        }

        if let openBracket = trimmed.firstIndex(of: "["),
           let closeBracket = trimmed.lastIndex(of: "]"),
           openBracket <= closeBracket,
           let data = String(trimmed[openBracket...closeBracket]).data(using: .utf8),
           let list = try? JSONDecoder().decode([String].self, from: data) {
            return list
        }

        return []
    }

    // MARK: - Passive Path (Dispersion-First Nucleation)

    @discardableResult
    public func recordTurnTerms(
        _ terms: [String],
        occurrence: CrystalOccurrence,
        now: Date = Date()
    ) -> CrystalTurnResult {
        guard !terms.isEmpty else { return CrystalTurnResult() }

        // Deduplicate normalized terms within this call so same-turn repeats count ONCE.
        var uniquePairs: [(normalized: String, display: String)] = []
        var seenInCall = Set<String>()
        for raw in terms {
            guard let normalized = Self.normalizeTerm(raw) else { continue }
            if seenInCall.insert(normalized).inserted {
                let display = Self.cleanDisplayTerm(raw)
                uniquePairs.append((normalized, display.isEmpty ? normalized : display))
            }
        }
        guard !uniquePairs.isEmpty else { return CrystalTurnResult() }

        lock.lock()
        defer { lock.unlock() }
        guard ensureDatabaseOpenLocked() != nil else { return CrystalTurnResult() }

        var recordedTerms: [String] = []
        var newlyContouredTerms: [String] = []
        var newlyNucleated: [MemoryCrystal] = []
        var wokenCrystals: [MemoryCrystal] = []
        var touchedCrystalIds: [String] = []

        for pair in uniquePairs {
            var record = fetchTermLocked(normalized: pair.normalized) ?? TermRow(
                term: pair.normalized,
                displayName: pair.display,
                status: .latent,
                mentionCount: 0,
                turnIds: [],
                sessionIds: [],
                days: [],
                occurrences: [],
                crystalId: nil,
                createdAt: now,
                updatedAt: now
            )

            // Same-turn repeat counts ONCE across calls too!
            if record.turnIds.contains(occurrence.turnId) {
                continue
            }

            recordedTerms.append(pair.normalized)
            record.mentionCount += 1
            record.turnIds.append(occurrence.turnId)
            if !record.sessionIds.contains(occurrence.sessionId) {
                record.sessionIds.append(occurrence.sessionId)
            }
            if !record.days.contains(occurrence.day) {
                record.days.append(occurrence.day)
            }
            record.occurrences.append(occurrence)
            record.updatedAt = now

            let spread = max(record.sessionIds.count, record.days.count)
            let meetsNucleus = record.mentionCount >= thresholds.nucleusCount
                && record.turnIds.count >= thresholds.nucleusTurns
                && spread >= thresholds.nucleusSpread
            let meetsContour = record.mentionCount >= thresholds.contourCount
                && record.turnIds.count >= thresholds.contourTurns
                && spread >= thresholds.contourSpread

            if record.status == .latent {
                if meetsNucleus {
                    record.status = .nucleus
                } else if meetsContour {
                    record.status = .contour
                    newlyContouredTerms.append(pair.normalized)
                }
            } else if record.status == .contour {
                if meetsNucleus {
                    record.status = .nucleus
                }
            }

            if record.status == .nucleus {
                if let existingId = record.crystalId, var crystal = fetchCrystalLocked(id: existingId) {
                    let wasDormant = crystal.dormant
                    crystal.mentionCount += 1
                    if !crystal.turnIds.contains(occurrence.turnId) {
                        crystal.turnIds.append(occurrence.turnId)
                    }
                    if !crystal.sessionIds.contains(occurrence.sessionId) {
                        crystal.sessionIds.append(occurrence.sessionId)
                    }
                    if !crystal.days.contains(occurrence.day) {
                        crystal.days.append(occurrence.day)
                    }
                    crystal.updatedAt = now
                    if wasDormant && crystal.stage == .candidate && crystal.origin == .nucleus {
                        crystal.dormant = false
                        wokenCrystals.append(crystal)
                    }
                    upsertCrystalLocked(crystal, normalizedName: pair.normalized)
                    insertMaterialLocked(crystalId: crystal.id, occurrence: occurrence, excerpt: "", createdAt: now)
                    touchedCrystalIds.append(crystal.id)
                } else if var matchedCrystal = fetchCrystalByNormalizedNameLocked(pair.normalized) {
                    let wasDormant = matchedCrystal.dormant
                    record.crystalId = matchedCrystal.id
                    for occ in record.occurrences {
                        if !matchedCrystal.turnIds.contains(occ.turnId) {
                            matchedCrystal.turnIds.append(occ.turnId)
                        }
                        if !matchedCrystal.sessionIds.contains(occ.sessionId) {
                            matchedCrystal.sessionIds.append(occ.sessionId)
                        }
                        if !matchedCrystal.days.contains(occ.day) {
                            matchedCrystal.days.append(occ.day)
                        }
                        insertMaterialLocked(crystalId: matchedCrystal.id, occurrence: occ, excerpt: "", createdAt: now)
                    }
                    matchedCrystal.mentionCount = max(matchedCrystal.mentionCount + 1, record.mentionCount)
                    matchedCrystal.updatedAt = now
                    if wasDormant && matchedCrystal.stage == .candidate && matchedCrystal.origin == .nucleus {
                        matchedCrystal.dormant = false
                        wokenCrystals.append(matchedCrystal)
                    }
                    upsertCrystalLocked(matchedCrystal, normalizedName: pair.normalized)
                    touchedCrystalIds.append(matchedCrystal.id)
                } else {
                    // Nucleate candidate with FULL retroactive occurrence backfill!
                    let newCrystal = MemoryCrystal(
                        id: UUID().uuidString,
                        origin: .nucleus,
                        stage: .candidate,
                        name: record.displayName,
                        summary: "",
                        dormant: false,
                        slot: nil,
                        mentionCount: record.mentionCount,
                        turnIds: record.turnIds,
                        sessionIds: record.sessionIds,
                        days: record.days,
                        promotedMemoryId: nil,
                        createdAt: record.createdAt,
                        updatedAt: now,
                        formalAt: nil
                    )
                    record.crystalId = newCrystal.id
                    upsertCrystalLocked(newCrystal, normalizedName: pair.normalized)
                    for occ in record.occurrences {
                        insertMaterialLocked(crystalId: newCrystal.id, occurrence: occ, excerpt: "", createdAt: now)
                    }
                    newlyNucleated.append(newCrystal)
                    touchedCrystalIds.append(newCrystal.id)
                }
            }

            upsertTermLocked(record)
        }

        return CrystalTurnResult(
            recordedTerms: recordedTerms,
            newlyContouredTerms: newlyContouredTerms,
            newlyNucleated: newlyNucleated,
            wokenCrystals: wokenCrystals,
            touchedCrystalIds: touchedCrystalIds
        )
    }

    public func contourCount() -> Int {
        lock.lock()
        defer { lock.unlock() }
        guard db != nil || FileManager.default.fileExists(atPath: databaseURL.path),
              let db = ensureDatabaseOpenLocked() else {
            return 0
        }
        let sql = "SELECT COUNT(*) FROM crystal_terms WHERE status = 'contour';"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return 0 }
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_step(stmt) == SQLITE_ROW else { return 0 }
        return Int(sqlite3_column_int(stmt, 0))
    }

    public func termStatus(for rawTerm: String) -> CrystalTermStatus? {
        guard let normalized = Self.normalizeTerm(rawTerm) else { return nil }
        lock.lock()
        defer { lock.unlock() }
        guard db != nil || FileManager.default.fileExists(atPath: databaseURL.path),
              ensureDatabaseOpenLocked() != nil else {
            return nil
        }
        return fetchTermLocked(normalized: normalized)?.status
    }

    // MARK: - Active 3-Slot Focus Seeds

    @discardableResult
    public func plantSeed(
        name: String,
        summary: String = "",
        now: Date = Date()
    ) throws -> MemoryCrystal {
        guard let normalized = Self.normalizeTerm(name) else {
            throw MemoryCrystalError.invalidTerm
        }
        let display = Self.cleanDisplayTerm(name)
        let trimmedSummary = summary.trimmingCharacters(in: .whitespacesAndNewlines)

        lock.lock()
        defer { lock.unlock() }
        guard ensureDatabaseOpenLocked() != nil else {
            throw MemoryCrystalError.slotsFull
        }

        let occupied = Set(fetchActiveSeedsLocked().compactMap(\.slot))
        guard let freeSlot = (1...thresholds.maxSeedSlots).first(where: { !occupied.contains($0) }) else {
            throw MemoryCrystalError.slotsFull
        }

        let seed = MemoryCrystal(
            id: UUID().uuidString,
            origin: .seed,
            stage: .candidate,
            name: display.isEmpty ? normalized : display,
            summary: trimmedSummary,
            dormant: false,
            slot: freeSlot,
            mentionCount: 0,
            turnIds: [],
            sessionIds: [],
            days: [],
            promotedMemoryId: nil,
            createdAt: now,
            updatedAt: now,
            formalAt: nil
        )
        upsertCrystalLocked(seed, normalizedName: normalized)
        return seed
    }

    public func activeSeeds() -> [MemoryCrystal] {
        lock.lock()
        defer { lock.unlock() }
        guard db != nil || FileManager.default.fileExists(atPath: databaseURL.path),
              ensureDatabaseOpenLocked() != nil else {
            return []
        }
        return fetchActiveSeedsLocked()
    }

    @discardableResult
    public func setSeedSlot(
        id: String,
        slot: Int?,
        now: Date = Date()
    ) throws -> MemoryCrystal {
        if let slot, !(1...thresholds.maxSeedSlots).contains(slot) {
            throw MemoryCrystalError.invalidSlot(slot)
        }

        lock.lock()
        defer { lock.unlock() }
        guard ensureDatabaseOpenLocked() != nil,
              var crystal = fetchCrystalLocked(id: id) else {
            throw MemoryCrystalError.crystalNotFound(id)
        }

        let normalized = Self.normalizeTerm(crystal.name) ?? crystal.name.lowercased()

        if let targetSlot = slot {
            let active = fetchActiveSeedsLocked()
            if active.contains(where: { $0.slot == targetSlot && $0.id != id }) {
                throw MemoryCrystalError.slotsFull
            }
            crystal.slot = targetSlot
            crystal.dormant = false
            crystal.updatedAt = now
        } else {
            // Move seed to sleep in dormant backpack; frees its slot!
            crystal.slot = nil
            crystal.dormant = true
            crystal.updatedAt = now
        }

        upsertCrystalLocked(crystal, normalizedName: normalized)
        return crystal
    }

    @discardableResult
    public func scanActiveSeeds(
        userText: String,
        occurrence: CrystalOccurrence,
        now: Date = Date()
    ) -> [MemoryCrystal] {
        let prose = Self.stripToUserProse(userText)
        guard !prose.isEmpty else { return [] }

        // Only fetch the <= 3 active slotted seeds; dormant backpack seeds cost zero CPU.
        let seeds: [MemoryCrystal] = {
            lock.lock()
            defer { lock.unlock() }
            guard db != nil || FileManager.default.fileExists(atPath: databaseURL.path),
                  ensureDatabaseOpenLocked() != nil else {
                return []
            }
            return fetchActiveSeedsLocked()
        }()
        guard !seeds.isEmpty else { return [] }

        let lowerProse = prose.lowercased()
        let excerpt = String(prose.prefix(200))
        var matchedIds: [String] = []

        for seed in seeds {
            if seed.turnIds.contains(occurrence.turnId) {
                continue
            }
            let normalizedSeedName = Self.normalizeTerm(seed.name) ?? seed.name.lowercased()
            let lexicalHit = Self.matchesSeedLexically(normalizedSeedName: normalizedSeedName, lowerProse: lowerProse)
            let semanticHit: Bool
            if lexicalHit {
                semanticHit = false
            } else if prose.count >= 12 {
                let descriptor = seed.summary.isEmpty ? seed.name : "\(seed.name) \(seed.summary)"
                if let sim = PersonalResonanceEngine.cachedSentenceCosineSimilarity(prose, descriptor),
                   sim >= 0.82 {
                    semanticHit = true
                } else {
                    semanticHit = false
                }
            } else {
                semanticHit = false
            }

            if lexicalHit || semanticHit {
                matchedIds.append(seed.id)
            }
        }

        guard !matchedIds.isEmpty else { return [] }

        lock.lock()
        defer { lock.unlock() }
        guard ensureDatabaseOpenLocked() != nil else { return [] }

        var updated: [MemoryCrystal] = []
        for seedId in matchedIds {
            guard var crystal = fetchCrystalLocked(id: seedId) else { continue }
            guard !crystal.turnIds.contains(occurrence.turnId) else { continue }
            crystal.mentionCount += 1
            crystal.turnIds.append(occurrence.turnId)
            if !crystal.sessionIds.contains(occurrence.sessionId) {
                crystal.sessionIds.append(occurrence.sessionId)
            }
            if !crystal.days.contains(occurrence.day) {
                crystal.days.append(occurrence.day)
            }
            crystal.updatedAt = now
            let normalized = Self.normalizeTerm(crystal.name) ?? crystal.name.lowercased()
            upsertCrystalLocked(crystal, normalizedName: normalized)
            insertMaterialLocked(crystalId: crystal.id, occurrence: occurrence, excerpt: excerpt, createdAt: now)
            updated.append(crystal)
        }
        return updated
    }

    private static func matchesSeedLexically(normalizedSeedName: String, lowerProse: String) -> Bool {
        guard !normalizedSeedName.isEmpty else { return false }
        if lowerProse.contains(normalizedSeedName) {
            return true
        }
        let words = normalizedSeedName
            .components(separatedBy: .whitespaces)
            .filter { $0.count >= 2 }
        if words.count >= 2 && words.allSatisfy({ lowerProse.contains($0) }) {
            return true
        }
        return false
    }

    // MARK: - Idle Sweep

    @discardableResult
    public func sweepIdleNuclei(now: Date = Date()) -> Int {
        lock.lock()
        defer { lock.unlock() }
        guard db != nil || FileManager.default.fileExists(atPath: databaseURL.path),
              let db = ensureDatabaseOpenLocked() else {
            return 0
        }

        let cutoff = now.addingTimeInterval(-Double(thresholds.dormantAfterDays) * 86_400.0).timeIntervalSince1970
        let sql = """
        UPDATE crystals
        SET dormant = 1
        WHERE origin = 'nucleus'
          AND stage = 'candidate'
          AND dormant = 0
          AND updated_at < ?;
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return 0 }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_double(stmt, 1, cutoff)
        guard sqlite3_step(stmt) == SQLITE_DONE else { return 0 }
        return Int(sqlite3_changes(db))
    }

    // MARK: - User-Only Promotion Gate, Dismiss & Delete

    @discardableResult
    public func promoteToFormal(
        id: String,
        editedSummary: String?,
        into memoryStore: PersonalMemoryStore,
        now: Date = Date()
    ) throws -> (crystal: MemoryCrystal, memory: PersonalMemoryItem) {
        lock.lock()
        guard ensureDatabaseOpenLocked() != nil,
              var crystal = fetchCrystalLocked(id: id) else {
            lock.unlock()
            throw MemoryCrystalError.crystalNotFound(id)
        }
        lock.unlock()

        let trimmedEdited = editedSummary?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let existingSummary = crystal.summary.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalSummary = !trimmedEdited.isEmpty
            ? trimmedEdited
            : (!existingSummary.isEmpty ? existingSummary : crystal.name)

        let memoryContent: String
        if finalSummary.lowercased().contains(crystal.name.lowercased()) {
            memoryContent = finalSummary
        } else {
            memoryContent = "\(crystal.name): \(finalSummary)"
        }

        var keywords = PersonalMemoryStore.extractKeywords(from: memoryContent)
        if !keywords.contains(where: { $0.caseInsensitiveCompare(crystal.name) == .orderedSame }) {
            keywords.insert(crystal.name, at: 0)
        }

        guard let promotedMemory = memoryStore.addManual(
            category: .project,
            content: memoryContent,
            keywords: keywords,
            namespace: PersonalMemoryNamespace.global,
            memoryType: .semantic,
            isPinned: true,
            salience: 4,
            durability: .permanent,
            expiresAt: nil,
            now: now
        ) else {
            throw MemoryCrystalError.memoryPromotionFailed
        }

        crystal.stage = .formal
        crystal.summary = finalSummary
        crystal.dormant = false
        crystal.slot = nil
        crystal.promotedMemoryId = promotedMemory.id
        crystal.formalAt = now
        crystal.updatedAt = now

        let normalized = Self.normalizeTerm(crystal.name) ?? crystal.name.lowercased()
        lock.lock()
        upsertCrystalLocked(crystal, normalizedName: normalized)
        lock.unlock()

        return (crystal, promotedMemory)
    }

    public func dismissCandidate(id: String, now: Date = Date()) {
        lock.lock()
        defer { lock.unlock() }
        guard ensureDatabaseOpenLocked() != nil,
              var crystal = fetchCrystalLocked(id: id) else { return }
        crystal.dormant = true
        crystal.slot = nil
        crystal.updatedAt = now
        let normalized = Self.normalizeTerm(crystal.name) ?? crystal.name.lowercased()
        upsertCrystalLocked(crystal, normalizedName: normalized)
    }

    public func deleteCrystal(id: String) {
        lock.lock()
        defer { lock.unlock() }
        guard let db = ensureDatabaseOpenLocked() else { return }

        let delTerms = "DELETE FROM crystal_terms WHERE crystal_id = ?;"
        var stmt1: OpaquePointer?
        if sqlite3_prepare_v2(db, delTerms, -1, &stmt1, nil) == SQLITE_OK, let stmt1 {
            Self.bindText(stmt1, index: 1, id)
            sqlite3_step(stmt1)
            sqlite3_finalize(stmt1)
        }

        let delMaterials = "DELETE FROM crystal_materials WHERE crystal_id = ?;"
        var stmt2: OpaquePointer?
        if sqlite3_prepare_v2(db, delMaterials, -1, &stmt2, nil) == SQLITE_OK, let stmt2 {
            Self.bindText(stmt2, index: 1, id)
            sqlite3_step(stmt2)
            sqlite3_finalize(stmt2)
        }

        let delCrystal = "DELETE FROM crystals WHERE id = ?;"
        var stmt3: OpaquePointer?
        if sqlite3_prepare_v2(db, delCrystal, -1, &stmt3, nil) == SQLITE_OK, let stmt3 {
            Self.bindText(stmt3, index: 1, id)
            sqlite3_step(stmt3)
            sqlite3_finalize(stmt3)
        }
    }

    // MARK: - Mechanically Derived Relations

    public func relatedCrystals(for id: String, limit: Int = 6) -> [CrystalRelation] {
        guard limit > 0 else { return [] }
        lock.lock()
        defer { lock.unlock() }
        guard db != nil || FileManager.default.fileExists(atPath: databaseURL.path),
              let db = ensureDatabaseOpenLocked() else {
            return []
        }

        let sql = """
        SELECT c.id, c.name, c.stage, COUNT(DISTINCT b.turn_id) AS shared_turns
        FROM crystal_materials a
        JOIN crystal_materials b
          ON a.turn_id = b.turn_id
         AND b.crystal_id != a.crystal_id
        JOIN crystals c
          ON c.id = b.crystal_id
        WHERE a.crystal_id = ?
        GROUP BY c.id, c.name, c.stage
        ORDER BY shared_turns DESC, c.updated_at DESC
        LIMIT ?;
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return [] }
        defer { sqlite3_finalize(stmt) }
        Self.bindText(stmt, index: 1, id)
        sqlite3_bind_int(stmt, 2, Int32(limit))

        var results: [CrystalRelation] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            guard let relId = Self.columnString(stmt, index: 0),
                  let name = Self.columnString(stmt, index: 1),
                  let stageRaw = Self.columnString(stmt, index: 2),
                  let stage = CrystalStage(rawValue: stageRaw) else {
                continue
            }
            let sharedTurns = Int(sqlite3_column_int(stmt, 3))
            results.append(CrystalRelation(id: relId, name: name, stage: stage, sharedTurns: sharedTurns))
        }
        return results
    }

    // MARK: - Read Queries & Maintenance

    public func crystal(id: String) -> MemoryCrystal? {
        lock.lock()
        defer { lock.unlock() }
        guard db != nil || FileManager.default.fileExists(atPath: databaseURL.path),
              ensureDatabaseOpenLocked() != nil else {
            return nil
        }
        return fetchCrystalLocked(id: id)
    }

    public func allCrystals(includeDormant: Bool = true) -> [MemoryCrystal] {
        lock.lock()
        defer { lock.unlock() }
        guard db != nil || FileManager.default.fileExists(atPath: databaseURL.path),
              let db = ensureDatabaseOpenLocked() else {
            return []
        }

        let sql: String
        if includeDormant {
            sql = """
            SELECT id, origin, stage, name, summary, dormant, slot, mention_count,
                   turn_ids_json, session_ids_json, days_json, promoted_memory_id,
                   created_at, updated_at, formal_at
            FROM crystals
            ORDER BY CASE stage WHEN 'formal' THEN 0 ELSE 1 END, dormant ASC, updated_at DESC;
            """
        } else {
            sql = """
            SELECT id, origin, stage, name, summary, dormant, slot, mention_count,
                   turn_ids_json, session_ids_json, days_json, promoted_memory_id,
                   created_at, updated_at, formal_at
            FROM crystals
            WHERE dormant = 0
            ORDER BY CASE stage WHEN 'formal' THEN 0 ELSE 1 END, updated_at DESC;
            """
        }

        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return [] }
        defer { sqlite3_finalize(stmt) }

        var list: [MemoryCrystal] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            if let item = Self.readCrystalRow(stmt) {
                list.append(item)
            }
        }
        return list
    }

    public func candidateCrystals(includeDormant: Bool = false) -> [MemoryCrystal] {
        allCrystals(includeDormant: includeDormant).filter { $0.stage == .candidate }
    }

    public func formalCrystals() -> [MemoryCrystal] {
        allCrystals(includeDormant: true).filter { $0.stage == .formal }
    }

    public func dormantBackpack() -> [MemoryCrystal] {
        allCrystals(includeDormant: true).filter { $0.stage == .candidate && $0.dormant }
    }

    public func clearAll() {
        lock.lock()
        executeRawLocked("DELETE FROM crystal_materials;")
        executeRawLocked("DELETE FROM crystals;")
        executeRawLocked("DELETE FROM crystal_terms;")
        lock.unlock()
    }

    // MARK: - Private SQLite Row Helpers

    private struct TermRow {
        var term: String
        var displayName: String
        var status: CrystalTermStatus
        var mentionCount: Int
        var turnIds: [String]
        var sessionIds: [String]
        var days: [String]
        var occurrences: [CrystalOccurrence]
        var crystalId: String?
        var createdAt: Date
        var updatedAt: Date
    }

    private func fetchTermLocked(normalized: String) -> TermRow? {
        guard let db else { return nil }
        let sql = """
        SELECT term, display_name, status, mention_count,
               turn_ids_json, session_ids_json, days_json, occurrences_json,
               crystal_id, created_at, updated_at
        FROM crystal_terms
        WHERE term = ?
        LIMIT 1;
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return nil }
        defer { sqlite3_finalize(stmt) }
        Self.bindText(stmt, index: 1, normalized)
        guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }

        guard let term = Self.columnString(stmt, index: 0),
              let displayName = Self.columnString(stmt, index: 1),
              let statusRaw = Self.columnString(stmt, index: 2),
              let status = CrystalTermStatus(rawValue: statusRaw) else {
            return nil
        }

        let mentionCount = Int(sqlite3_column_int(stmt, 3))
        let turnIds = Self.decodeStringArray(Self.columnString(stmt, index: 4))
        let sessionIds = Self.decodeStringArray(Self.columnString(stmt, index: 5))
        let days = Self.decodeStringArray(Self.columnString(stmt, index: 6))
        let occurrences = Self.decodeOccurrences(Self.columnString(stmt, index: 7))
        let crystalId = Self.columnString(stmt, index: 8)
        let createdAt = Date(timeIntervalSince1970: sqlite3_column_double(stmt, 9))
        let updatedAt = Date(timeIntervalSince1970: sqlite3_column_double(stmt, 10))

        return TermRow(
            term: term,
            displayName: displayName,
            status: status,
            mentionCount: mentionCount,
            turnIds: turnIds,
            sessionIds: sessionIds,
            days: days,
            occurrences: occurrences,
            crystalId: crystalId,
            createdAt: createdAt,
            updatedAt: updatedAt
        )
    }

    private func upsertTermLocked(_ row: TermRow) {
        guard let db = ensureDatabaseOpenLocked() else { return }
        let sql = """
        INSERT INTO crystal_terms (
            term, display_name, status, mention_count,
            turn_ids_json, session_ids_json, days_json, occurrences_json,
            crystal_id, created_at, updated_at
        ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
        ON CONFLICT(term) DO UPDATE SET
            display_name = excluded.display_name,
            status = excluded.status,
            mention_count = excluded.mention_count,
            turn_ids_json = excluded.turn_ids_json,
            session_ids_json = excluded.session_ids_json,
            days_json = excluded.days_json,
            occurrences_json = excluded.occurrences_json,
            crystal_id = excluded.crystal_id,
            created_at = excluded.created_at,
            updated_at = excluded.updated_at;
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return }
        defer { sqlite3_finalize(stmt) }
        Self.bindText(stmt, index: 1, row.term)
        Self.bindText(stmt, index: 2, row.displayName)
        Self.bindText(stmt, index: 3, row.status.rawValue)
        sqlite3_bind_int(stmt, 4, Int32(max(0, row.mentionCount)))
        Self.bindText(stmt, index: 5, Self.encodeStringArray(row.turnIds))
        Self.bindText(stmt, index: 6, Self.encodeStringArray(row.sessionIds))
        Self.bindText(stmt, index: 7, Self.encodeStringArray(row.days))
        Self.bindText(stmt, index: 8, Self.encodeOccurrences(row.occurrences))
        Self.bindOptionalText(stmt, index: 9, row.crystalId)
        sqlite3_bind_double(stmt, 10, row.createdAt.timeIntervalSince1970)
        sqlite3_bind_double(stmt, 11, row.updatedAt.timeIntervalSince1970)
        sqlite3_step(stmt)
    }

    private func fetchCrystalLocked(id: String) -> MemoryCrystal? {
        guard let db else { return nil }
        let sql = """
        SELECT id, origin, stage, name, summary, dormant, slot, mention_count,
               turn_ids_json, session_ids_json, days_json, promoted_memory_id,
               created_at, updated_at, formal_at
        FROM crystals
        WHERE id = ?
        LIMIT 1;
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return nil }
        defer { sqlite3_finalize(stmt) }
        Self.bindText(stmt, index: 1, id)
        guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
        return Self.readCrystalRow(stmt)
    }

    private func fetchCrystalByNormalizedNameLocked(_ normalizedName: String) -> MemoryCrystal? {
        guard let db else { return nil }
        let sql = """
        SELECT id, origin, stage, name, summary, dormant, slot, mention_count,
               turn_ids_json, session_ids_json, days_json, promoted_memory_id,
               created_at, updated_at, formal_at
        FROM crystals
        WHERE normalized_name = ?
        ORDER BY updated_at DESC
        LIMIT 1;
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return nil }
        defer { sqlite3_finalize(stmt) }
        Self.bindText(stmt, index: 1, normalizedName)
        guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
        return Self.readCrystalRow(stmt)
    }

    private func fetchActiveSeedsLocked() -> [MemoryCrystal] {
        guard let db else { return [] }
        let sql = """
        SELECT id, origin, stage, name, summary, dormant, slot, mention_count,
               turn_ids_json, session_ids_json, days_json, promoted_memory_id,
               created_at, updated_at, formal_at
        FROM crystals
        WHERE origin = 'seed'
          AND stage = 'candidate'
          AND dormant = 0
          AND slot IS NOT NULL
        ORDER BY slot ASC;
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return [] }
        defer { sqlite3_finalize(stmt) }
        var list: [MemoryCrystal] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            if let crystal = Self.readCrystalRow(stmt) {
                list.append(crystal)
            }
        }
        return list
    }

    private func upsertCrystalLocked(_ crystal: MemoryCrystal, normalizedName: String) {
        guard let db = ensureDatabaseOpenLocked() else { return }
        let sql = """
        INSERT INTO crystals (
            id, origin, stage, name, normalized_name, summary, dormant, slot,
            mention_count, turn_ids_json, session_ids_json, days_json,
            promoted_memory_id, created_at, updated_at, formal_at
        ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
        ON CONFLICT(id) DO UPDATE SET
            origin = excluded.origin,
            stage = excluded.stage,
            name = excluded.name,
            normalized_name = excluded.normalized_name,
            summary = excluded.summary,
            dormant = excluded.dormant,
            slot = excluded.slot,
            mention_count = excluded.mention_count,
            turn_ids_json = excluded.turn_ids_json,
            session_ids_json = excluded.session_ids_json,
            days_json = excluded.days_json,
            promoted_memory_id = excluded.promoted_memory_id,
            created_at = excluded.created_at,
            updated_at = excluded.updated_at,
            formal_at = excluded.formal_at;
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return }
        defer { sqlite3_finalize(stmt) }
        Self.bindText(stmt, index: 1, crystal.id)
        Self.bindText(stmt, index: 2, crystal.origin.rawValue)
        Self.bindText(stmt, index: 3, crystal.stage.rawValue)
        Self.bindText(stmt, index: 4, crystal.name)
        Self.bindText(stmt, index: 5, normalizedName)
        Self.bindText(stmt, index: 6, crystal.summary)
        sqlite3_bind_int(stmt, 7, crystal.dormant ? 1 : 0)
        if let slot = crystal.slot {
            sqlite3_bind_int(stmt, 8, Int32(slot))
        } else {
            sqlite3_bind_null(stmt, 8)
        }
        sqlite3_bind_int(stmt, 9, Int32(max(0, crystal.mentionCount)))
        Self.bindText(stmt, index: 10, Self.encodeStringArray(crystal.turnIds))
        Self.bindText(stmt, index: 11, Self.encodeStringArray(crystal.sessionIds))
        Self.bindText(stmt, index: 12, Self.encodeStringArray(crystal.days))
        Self.bindOptionalText(stmt, index: 13, crystal.promotedMemoryId)
        sqlite3_bind_double(stmt, 14, crystal.createdAt.timeIntervalSince1970)
        sqlite3_bind_double(stmt, 15, crystal.updatedAt.timeIntervalSince1970)
        if let formalAt = crystal.formalAt {
            sqlite3_bind_double(stmt, 16, formalAt.timeIntervalSince1970)
        } else {
            sqlite3_bind_null(stmt, 16)
        }
        sqlite3_step(stmt)
    }

    private func insertMaterialLocked(
        crystalId: String,
        occurrence: CrystalOccurrence,
        excerpt: String,
        createdAt: Date
    ) {
        guard let db = ensureDatabaseOpenLocked() else { return }
        let sql = """
        INSERT OR IGNORE INTO crystal_materials (
            id, crystal_id, session_id, turn_id, day, excerpt, created_at
        ) VALUES (?, ?, ?, ?, ?, ?, ?);
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return }
        defer { sqlite3_finalize(stmt) }
        Self.bindText(stmt, index: 1, UUID().uuidString)
        Self.bindText(stmt, index: 2, crystalId)
        Self.bindText(stmt, index: 3, occurrence.sessionId)
        Self.bindText(stmt, index: 4, occurrence.turnId)
        Self.bindText(stmt, index: 5, occurrence.day)
        Self.bindText(stmt, index: 6, excerpt)
        sqlite3_bind_double(stmt, 7, createdAt.timeIntervalSince1970)
        sqlite3_step(stmt)
    }

    private static func readCrystalRow(_ stmt: OpaquePointer) -> MemoryCrystal? {
        guard let id = columnString(stmt, index: 0),
              let originRaw = columnString(stmt, index: 1),
              let origin = CrystalOrigin(rawValue: originRaw),
              let stageRaw = columnString(stmt, index: 2),
              let stage = CrystalStage(rawValue: stageRaw),
              let name = columnString(stmt, index: 3) else {
            return nil
        }

        let summary = columnString(stmt, index: 4) ?? ""
        let dormant = sqlite3_column_int(stmt, 5) != 0
        let slot: Int? = sqlite3_column_type(stmt, 6) == SQLITE_NULL ? nil : Int(sqlite3_column_int(stmt, 6))
        let mentionCount = Int(sqlite3_column_int(stmt, 7))
        let turnIds = decodeStringArray(columnString(stmt, index: 8))
        let sessionIds = decodeStringArray(columnString(stmt, index: 9))
        let days = decodeStringArray(columnString(stmt, index: 10))
        let promotedMemoryId = columnString(stmt, index: 11)
        let createdAt = Date(timeIntervalSince1970: sqlite3_column_double(stmt, 12))
        let updatedAt = Date(timeIntervalSince1970: sqlite3_column_double(stmt, 13))
        let formalAt: Date? = sqlite3_column_type(stmt, 14) == SQLITE_NULL
            ? nil
            : Date(timeIntervalSince1970: sqlite3_column_double(stmt, 14))

        return MemoryCrystal(
            id: id,
            origin: origin,
            stage: stage,
            name: name,
            summary: summary,
            dormant: dormant,
            slot: slot,
            mentionCount: mentionCount,
            turnIds: turnIds,
            sessionIds: sessionIds,
            days: days,
            promotedMemoryId: promotedMemoryId,
            createdAt: createdAt,
            updatedAt: updatedAt,
            formalAt: formalAt
        )
    }

    private static func bindText(_ stmt: OpaquePointer, index: Int32, _ value: String) {
        sqlite3_bind_text(stmt, index, value, -1, crystalSQLiteTransient)
    }

    private static func bindOptionalText(_ stmt: OpaquePointer, index: Int32, _ value: String?) {
        if let value {
            sqlite3_bind_text(stmt, index, value, -1, crystalSQLiteTransient)
        } else {
            sqlite3_bind_null(stmt, index)
        }
    }

    private static func columnString(_ stmt: OpaquePointer, index: Int32) -> String? {
        guard sqlite3_column_type(stmt, index) != SQLITE_NULL,
              let ptr = sqlite3_column_text(stmt, index) else {
            return nil
        }
        return String(cString: ptr)
    }

    private static func encodeStringArray(_ items: [String]) -> String {
        guard let data = try? JSONEncoder().encode(items),
              let str = String(data: data, encoding: .utf8) else {
            return "[]"
        }
        return str
    }

    private static func decodeStringArray(_ raw: String?) -> [String] {
        guard let raw, let data = raw.data(using: .utf8),
              let decoded = try? JSONDecoder().decode([String].self, from: data) else {
            return []
        }
        return decoded
    }

    private static func encodeOccurrences(_ items: [CrystalOccurrence]) -> String {
        guard let data = try? JSONEncoder().encode(items),
              let str = String(data: data, encoding: .utf8) else {
            return "[]"
        }
        return str
    }

    private static func decodeOccurrences(_ raw: String?) -> [CrystalOccurrence] {
        guard let raw, let data = raw.data(using: .utf8),
              let decoded = try? JSONDecoder().decode([CrystalOccurrence].self, from: data) else {
            return []
        }
        return decoded
    }
}
