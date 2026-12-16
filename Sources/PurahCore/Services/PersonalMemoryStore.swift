import Foundation
import SQLite3

private let purahSQLiteTransient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

public enum PersonalMemoryCategory: String, Codable, CaseIterable, Sendable, Identifiable {
    case preference
    case profile
    case project
    case workflow
    case relationship
    case decision

    public var id: String { rawValue }

    public var systemIcon: String {
        switch self {
        case .preference: return "slider.horizontal.3"
        case .profile: return "person.crop.circle"
        case .project: return "folder.badge.gearshape"
        case .workflow: return "arrow.triangle.branch"
        case .relationship: return "person.2"
        case .decision: return "checkmark.seal"
        }
    }

    public var localizationKey: String {
        switch self {
        case .preference: return "ai.memory.category.preference"
        case .profile: return "ai.memory.category.profile"
        case .project: return "ai.memory.category.project"
        case .workflow: return "ai.memory.category.workflow"
        case .relationship: return "ai.memory.category.relationship"
        case .decision: return "ai.memory.category.decision"
        }
    }

    @MainActor
    public var displayName: String {
        localizationKey.localized
    }
}

public enum PersonalMemoryStatus: String, Codable, Equatable, Sendable {
    case active
    case superseded
}

public struct PersonalMemoryItem: Identifiable, Codable, Equatable, Sendable {
    public var id: String
    public var category: PersonalMemoryCategory
    public var content: String
    public var keywords: [String]
    public var relatedAppBundleId: String?
    public var sourceSessionId: String?
    public var isPinned: Bool
    public var salience: Int
    public var status: PersonalMemoryStatus
    public var supersededById: String?
    public var previousContentSnapshot: String?
    public var createdAt: Date
    public var updatedAt: Date
    public var lastRecalledAt: Date?

    public init(
        id: String = UUID().uuidString,
        category: PersonalMemoryCategory,
        content: String,
        keywords: [String] = [],
        relatedAppBundleId: String? = nil,
        sourceSessionId: String? = nil,
        isPinned: Bool = false,
        salience: Int = 2,
        status: PersonalMemoryStatus = .active,
        supersededById: String? = nil,
        previousContentSnapshot: String? = nil,
        createdAt: Date = Date(),
        updatedAt: Date = Date(),
        lastRecalledAt: Date? = nil
    ) {
        self.id = id
        self.category = category
        self.content = content
        self.keywords = keywords
        self.relatedAppBundleId = relatedAppBundleId
        self.sourceSessionId = sourceSessionId
        self.isPinned = isPinned
        self.salience = max(1, salience)
        self.status = status
        self.supersededById = supersededById
        self.previousContentSnapshot = previousContentSnapshot
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.lastRecalledAt = lastRecalledAt
    }

    public var isCoreMemory: Bool {
        isPinned || category == .profile || category == .preference
    }
}

public struct AISessionEpisodicDigest: Identifiable, Codable, Equatable, Sendable {
    public var id: String
    public var title: String
    public var summary: String
    public var keywords: [String]
    public var relatedAppBundleId: String?
    public var turnCount: Int
    public var createdAt: Date
    public var updatedAt: Date

    public init(
        id: String,
        title: String,
        summary: String,
        keywords: [String] = [],
        relatedAppBundleId: String? = nil,
        turnCount: Int,
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.title = title
        self.summary = summary
        self.keywords = keywords
        self.relatedAppBundleId = relatedAppBundleId
        self.turnCount = turnCount
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}

public enum MemoryConsolidationAction: Codable, Equatable, Sendable {
    case add(category: PersonalMemoryCategory, content: String, keywords: [String], isCore: Bool)
    case update(targetId: String, content: String, keywords: [String])
    case supersede(oldId: String, category: PersonalMemoryCategory, newContent: String, keywords: [String])
    case delete(targetId: String)
    case noop

    private enum CodingKeys: String, CodingKey {
        case type
        case category
        case content
        case newContent
        case keywords
        case isCore
        case targetId
        case oldId
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let rawType = (try container.decodeIfPresent(String.self, forKey: .type) ?? "noop")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()

        switch rawType {
        case "add":
            let rawCategory = (try? container.decodeIfPresent(String.self, forKey: .category))?.lowercased() ?? "project"
            let category = PersonalMemoryCategory(rawValue: rawCategory) ?? .project
            let content = (try container.decodeIfPresent(String.self, forKey: .content) ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !content.isEmpty else {
                self = .noop
                return
            }
            let keywords = try container.decodeIfPresent([String].self, forKey: .keywords) ?? []
            let isCore = try container.decodeIfPresent(Bool.self, forKey: .isCore)
                ?? (category == .profile || category == .preference)
            self = .add(category: category, content: content, keywords: keywords, isCore: isCore)

        case "update":
            let targetId = (try container.decodeIfPresent(String.self, forKey: .targetId) ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let content = (try container.decodeIfPresent(String.self, forKey: .content) ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !targetId.isEmpty, !content.isEmpty else {
                self = .noop
                return
            }
            let keywords = try container.decodeIfPresent([String].self, forKey: .keywords) ?? []
            self = .update(targetId: targetId, content: content, keywords: keywords)

        case "supersede":
            let oldId = (try container.decodeIfPresent(String.self, forKey: .oldId) ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let rawCategory = (try? container.decodeIfPresent(String.self, forKey: .category))?.lowercased() ?? "project"
            let category = PersonalMemoryCategory(rawValue: rawCategory) ?? .project
            let firstChoice = try container.decodeIfPresent(String.self, forKey: .newContent)
            let fallbackChoice = try container.decodeIfPresent(String.self, forKey: .content)
            let newContent = (firstChoice ?? fallbackChoice ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !oldId.isEmpty, !newContent.isEmpty else {
                self = .noop
                return
            }
            let keywords = try container.decodeIfPresent([String].self, forKey: .keywords) ?? []
            self = .supersede(oldId: oldId, category: category, newContent: newContent, keywords: keywords)

        case "delete":
            let targetId = (try container.decodeIfPresent(String.self, forKey: .targetId) ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !targetId.isEmpty else {
                self = .noop
                return
            }
            self = .delete(targetId: targetId)

        default:
            self = .noop
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .add(let category, let content, let keywords, let isCore):
            try container.encode("add", forKey: .type)
            try container.encode(category, forKey: .category)
            try container.encode(content, forKey: .content)
            try container.encode(keywords, forKey: .keywords)
            try container.encode(isCore, forKey: .isCore)
        case .update(let targetId, let content, let keywords):
            try container.encode("update", forKey: .type)
            try container.encode(targetId, forKey: .targetId)
            try container.encode(content, forKey: .content)
            try container.encode(keywords, forKey: .keywords)
        case .supersede(let oldId, let category, let newContent, let keywords):
            try container.encode("supersede", forKey: .type)
            try container.encode(oldId, forKey: .oldId)
            try container.encode(category, forKey: .category)
            try container.encode(newContent, forKey: .newContent)
            try container.encode(keywords, forKey: .keywords)
        case .delete(let targetId):
            try container.encode("delete", forKey: .type)
            try container.encode(targetId, forKey: .targetId)
        case .noop:
            try container.encode("noop", forKey: .type)
        }
    }
}

public struct MemoryTurnReceipt: Codable, Equatable, Sendable {
    public var id: String
    public var addedIds: [String]
    public var updatedSnapshots: [String: String]
    public var supersededOldIds: [String]
    public var deletedItems: [PersonalMemoryItem]
    public var summaryLabel: String
    public var isReverted: Bool

    public init(
        id: String = UUID().uuidString,
        addedIds: [String] = [],
        updatedSnapshots: [String: String] = [:],
        supersededOldIds: [String] = [],
        deletedItems: [PersonalMemoryItem] = [],
        summaryLabel: String,
        isReverted: Bool = false
    ) {
        self.id = id
        self.addedIds = addedIds
        self.updatedSnapshots = updatedSnapshots
        self.supersededOldIds = supersededOldIds
        self.deletedItems = deletedItems
        self.summaryLabel = summaryLabel
        self.isReverted = isReverted
    }

    private enum CodingKeys: String, CodingKey {
        case id, addedIds, updatedSnapshots, supersededOldIds, deletedItems, summaryLabel, isReverted
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decodeIfPresent(String.self, forKey: .id) ?? UUID().uuidString
        self.addedIds = try container.decodeIfPresent([String].self, forKey: .addedIds) ?? []
        self.updatedSnapshots = try container.decodeIfPresent([String: String].self, forKey: .updatedSnapshots) ?? [:]
        self.supersededOldIds = try container.decodeIfPresent([String].self, forKey: .supersededOldIds) ?? []
        self.deletedItems = try container.decodeIfPresent([PersonalMemoryItem].self, forKey: .deletedItems) ?? []
        self.summaryLabel = try container.decodeIfPresent(String.self, forKey: .summaryLabel) ?? ""
        self.isReverted = try container.decodeIfPresent(Bool.self, forKey: .isReverted) ?? false
    }
}

public final class PersonalMemoryStore: @unchecked Sendable {
    public let directoryURL: URL
    public let databaseURL: URL
    private let lock = NSLock()
    private var db: OpaquePointer?
    private var schemaInitialized: Bool = false

    public init(directoryURL: URL) {
        let resolvedDir = Self.isolatedDirectoryIfNeeded(directoryURL)
        self.directoryURL = resolvedDir
        self.databaseURL = resolvedDir.appendingPathComponent("personal_memory.sqlite3")
        if FileManager.default.fileExists(atPath: databaseURL.path) {
            lock.lock()
            _ = ensureDatabaseOpenLocked()
            lock.unlock()
        }
    }

    public convenience init(fileStorage: PurahPluginFileStorage) {
        let candidate = fileStorage.dataDirectory.appendingPathComponent("memory", isDirectory: true)
        self.init(directoryURL: candidate)
    }

    public convenience init() {
        if Self.isRunningInTests {
            let isolated = FileManager.default.temporaryDirectory
                .appendingPathComponent("purah-tests", isDirectory: true)
                .appendingPathComponent("PersonalMemory", isDirectory: true)
                .appendingPathComponent(UUID().uuidString, isDirectory: true)
            self.init(directoryURL: isolated)
        } else {
            self.init(fileStorage: PurahPluginFileStorage(pluginId: "ai"))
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
                .appendingPathComponent("PersonalMemory", isDirectory: true)
                .appendingPathComponent(UUID().uuidString, isDirectory: true)
        }
        return url
    }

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
            DiagnosticLogger.shared.error("Memory", "Failed to open SQLite personal memory database at \(databaseURL.path)")
            return nil
        }
        self.db = handle
        self.schemaInitialized = true

        executeRawLocked("PRAGMA journal_mode = WAL;")
        executeRawLocked("PRAGMA synchronous = NORMAL;")
        executeRawLocked("PRAGMA foreign_keys = ON;")

        executeRawLocked("""
        CREATE TABLE IF NOT EXISTS memories (
            id TEXT PRIMARY KEY,
            category TEXT NOT NULL,
            content TEXT NOT NULL,
            keywords_json TEXT NOT NULL,
            keywords_text TEXT NOT NULL,
            related_app_bundle_id TEXT,
            source_session_id TEXT,
            is_pinned INTEGER NOT NULL DEFAULT 0,
            salience INTEGER NOT NULL DEFAULT 2,
            status TEXT NOT NULL DEFAULT 'active',
            superseded_by_id TEXT,
            previous_content_snapshot TEXT,
            created_at REAL NOT NULL,
            updated_at REAL NOT NULL,
            last_recalled_at REAL
        );
        """)

        executeRawLocked("""
        CREATE INDEX IF NOT EXISTS idx_memories_status_updated
        ON memories(status, is_pinned DESC, salience DESC, updated_at DESC);
        """)

        executeRawLocked("""
        CREATE VIRTUAL TABLE IF NOT EXISTS memories_fts USING fts5(
            memory_id UNINDEXED,
            content,
            keywords_text,
            category UNINDEXED,
            tokenize = 'unicode61'
        );
        """)

        executeRawLocked("""
        CREATE TABLE IF NOT EXISTS episodic_digests (
            id TEXT PRIMARY KEY,
            title TEXT NOT NULL,
            summary TEXT NOT NULL,
            keywords_json TEXT NOT NULL,
            keywords_text TEXT NOT NULL,
            related_app_bundle_id TEXT,
            turn_count INTEGER NOT NULL DEFAULT 0,
            created_at REAL NOT NULL,
            updated_at REAL NOT NULL
        );
        """)

        executeRawLocked("""
        CREATE INDEX IF NOT EXISTS idx_episodic_updated
        ON episodic_digests(updated_at DESC);
        """)

        executeRawLocked("""
        CREATE VIRTUAL TABLE IF NOT EXISTS episodic_fts USING fts5(
            digest_id UNINDEXED,
            title,
            summary,
            keywords_text,
            tokenize = 'unicode61'
        );
        """)
        return handle
    }

    private func executeRawLocked(_ sql: String) {
        guard let db else { return }
        sqlite3_exec(db, sql, nil, nil, nil)
    }

    public func activeItems() -> [PersonalMemoryItem] {
        allItems(includeSuperseded: false)
    }

    public func allItems(includeSuperseded: Bool = false) -> [PersonalMemoryItem] {
        lock.lock()
        defer { lock.unlock() }
        guard db != nil || FileManager.default.fileExists(atPath: databaseURL.path),
              let db = ensureDatabaseOpenLocked() else {
            return []
        }

        let sql: String
        if includeSuperseded {
            sql = """
            SELECT id, category, content, keywords_json, related_app_bundle_id, source_session_id,
                   is_pinned, salience, status, superseded_by_id, previous_content_snapshot,
                   created_at, updated_at, last_recalled_at
            FROM memories
            ORDER BY is_pinned DESC, salience DESC, updated_at DESC;
            """
        } else {
            sql = """
            SELECT id, category, content, keywords_json, related_app_bundle_id, source_session_id,
                   is_pinned, salience, status, superseded_by_id, previous_content_snapshot,
                   created_at, updated_at, last_recalled_at
            FROM memories
            WHERE status = 'active'
            ORDER BY is_pinned DESC, salience DESC, updated_at DESC;
            """
        }

        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return [] }
        defer { sqlite3_finalize(stmt) }

        var results: [PersonalMemoryItem] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            if let item = Self.readMemoryRow(stmt) {
                results.append(item)
            }
        }
        return results
    }

    public func item(id: String) -> PersonalMemoryItem? {
        lock.lock()
        defer { lock.unlock() }
        return fetchItemLocked(id: id)
    }

    public func episodicDigests() -> [AISessionEpisodicDigest] {
        lock.lock()
        defer { lock.unlock() }
        guard db != nil || FileManager.default.fileExists(atPath: databaseURL.path),
              let db = ensureDatabaseOpenLocked() else {
            return []
        }

        let sql = """
        SELECT id, title, summary, keywords_json, related_app_bundle_id, turn_count, created_at, updated_at
        FROM episodic_digests
        ORDER BY updated_at DESC;
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return [] }
        defer { sqlite3_finalize(stmt) }

        var digests: [AISessionEpisodicDigest] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            if let digest = Self.readDigestRow(stmt) {
                digests.append(digest)
            }
        }
        return digests
    }

    @discardableResult
    public func addManual(
        category: PersonalMemoryCategory,
        content: String,
        keywords: [String] = [],
        relatedAppBundleId: String? = nil,
        isPinned: Bool = false,
        salience: Int = 3,
        now: Date = Date()
    ) -> PersonalMemoryItem? {
        let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let resolvedKeywords = keywords.isEmpty ? Self.extractKeywords(from: trimmed) : keywords
        let item = PersonalMemoryItem(
            id: UUID().uuidString,
            category: category,
            content: trimmed,
            keywords: resolvedKeywords,
            relatedAppBundleId: relatedAppBundleId,
            sourceSessionId: nil,
            isPinned: isPinned,
            salience: max(1, salience),
            status: .active,
            supersededById: nil,
            previousContentSnapshot: nil,
            createdAt: now,
            updatedAt: now,
            lastRecalledAt: nil
        )
        lock.lock()
        upsertMemoryLocked(item)
        lock.unlock()
        return item
    }

    @discardableResult
    public func updateContent(
        id: String,
        content: String,
        category: PersonalMemoryCategory? = nil,
        keywords: [String]? = nil,
        now: Date = Date()
    ) -> PersonalMemoryItem? {
        let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        lock.lock()
        defer { lock.unlock() }
        guard var existing = fetchItemLocked(id: id) else { return nil }
        existing.previousContentSnapshot = existing.content
        existing.content = trimmed
        if let category {
            existing.category = category
        }
        existing.keywords = keywords ?? Self.extractKeywords(from: trimmed)
        existing.updatedAt = now
        upsertMemoryLocked(existing)
        return existing
    }

    @discardableResult
    public func togglePin(id: String, now: Date = Date()) -> PersonalMemoryItem? {
        lock.lock()
        defer { lock.unlock() }
        guard var existing = fetchItemLocked(id: id) else { return nil }
        existing.isPinned.toggle()
        existing.updatedAt = now
        upsertMemoryLocked(existing)
        return existing
    }

    public func delete(id: String) {
        lock.lock()
        deleteMemoryLocked(id: id)
        lock.unlock()
    }

    public func deleteEpisodicDigest(id: String) {
        lock.lock()
        defer { lock.unlock() }
        guard let db else { return }

        let delMain = "DELETE FROM episodic_digests WHERE id = ?;"
        var stmt1: OpaquePointer?
        if sqlite3_prepare_v2(db, delMain, -1, &stmt1, nil) == SQLITE_OK, let stmt1 {
            Self.bindText(stmt1, index: 1, id)
            sqlite3_step(stmt1)
            sqlite3_finalize(stmt1)
        }

        let delFTS = "DELETE FROM episodic_fts WHERE digest_id = ?;"
        var stmt2: OpaquePointer?
        if sqlite3_prepare_v2(db, delFTS, -1, &stmt2, nil) == SQLITE_OK, let stmt2 {
            Self.bindText(stmt2, index: 1, id)
            sqlite3_step(stmt2)
            sqlite3_finalize(stmt2)
        }
    }

    public func clearAll() {
        lock.lock()
        executeRawLocked("DELETE FROM memories;")
        executeRawLocked("DELETE FROM memories_fts;")
        executeRawLocked("DELETE FROM episodic_digests;")
        executeRawLocked("DELETE FROM episodic_fts;")
        lock.unlock()
    }

    public func saveEpisodicDigest(_ digest: AISessionEpisodicDigest) {
        let trimmedSummary = digest.summary.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedSummary.isEmpty else { return }

        lock.lock()
        defer { lock.unlock() }
        guard let db = ensureDatabaseOpenLocked() else { return }

        let keywords = digest.keywords.isEmpty
            ? Self.extractKeywords(from: "\(digest.title) \(trimmedSummary)")
            : digest.keywords
        let keywordsJSON = Self.encodeStringArray(keywords)
        let searchableTokens = Self.indexableText(from: "\(digest.title) \(trimmedSummary) \(keywords.joined(separator: " "))")

        let upsertSQL = """
        INSERT OR REPLACE INTO episodic_digests (
            id, title, summary, keywords_json, keywords_text,
            related_app_bundle_id, turn_count, created_at, updated_at
        ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?);
        """
        var stmt: OpaquePointer?
        if sqlite3_prepare_v2(db, upsertSQL, -1, &stmt, nil) == SQLITE_OK, let stmt {
            Self.bindText(stmt, index: 1, digest.id)
            Self.bindText(stmt, index: 2, digest.title)
            Self.bindText(stmt, index: 3, trimmedSummary)
            Self.bindText(stmt, index: 4, keywordsJSON)
            Self.bindText(stmt, index: 5, searchableTokens)
            Self.bindOptionalText(stmt, index: 6, digest.relatedAppBundleId)
            sqlite3_bind_int(stmt, 7, Int32(digest.turnCount))
            sqlite3_bind_double(stmt, 8, digest.createdAt.timeIntervalSince1970)
            sqlite3_bind_double(stmt, 9, digest.updatedAt.timeIntervalSince1970)
            sqlite3_step(stmt)
            sqlite3_finalize(stmt)
        }

        let deleteFTS = "DELETE FROM episodic_fts WHERE digest_id = ?;"
        var delStmt: OpaquePointer?
        if sqlite3_prepare_v2(db, deleteFTS, -1, &delStmt, nil) == SQLITE_OK, let delStmt {
            Self.bindText(delStmt, index: 1, digest.id)
            sqlite3_step(delStmt)
            sqlite3_finalize(delStmt)
        }

        let insertFTS = "INSERT INTO episodic_fts (digest_id, title, summary, keywords_text) VALUES (?, ?, ?, ?);"
        var ftsStmt: OpaquePointer?
        if sqlite3_prepare_v2(db, insertFTS, -1, &ftsStmt, nil) == SQLITE_OK, let ftsStmt {
            Self.bindText(ftsStmt, index: 1, digest.id)
            Self.bindText(ftsStmt, index: 2, Self.indexableText(from: digest.title))
            Self.bindText(ftsStmt, index: 3, Self.indexableText(from: trimmedSummary))
            Self.bindText(ftsStmt, index: 4, searchableTokens)
            sqlite3_step(ftsStmt)
            sqlite3_finalize(ftsStmt)
        }
    }

    @discardableResult
    public func applyActions(
        _ actions: [MemoryConsolidationAction],
        sourceSessionId: String? = nil,
        relatedAppBundleId: String? = nil,
        now: Date = Date()
    ) -> MemoryTurnReceipt? {
        guard !actions.isEmpty else { return nil }

        lock.lock()
        defer { lock.unlock() }

        var addedIds: [String] = []
        var updatedSnapshots: [String: String] = [:]
        var supersededOldIds: [String] = []
        var deletedItems: [PersonalMemoryItem] = []
        var snippets: [String] = []

        for action in actions {
            switch action {
            case .noop:
                continue

            case .add(let category, let content, let keywords, let isCore):
                let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { continue }
                let normalizedNew = Self.normalizeForComparison(trimmed)
                let existingDup = fetchAllActiveLocked().first {
                    Self.normalizeForComparison($0.content) == normalizedNew
                }
                if existingDup != nil {
                    continue
                }
                let resolvedKeywords = keywords.isEmpty ? Self.extractKeywords(from: trimmed) : keywords
                let newItem = PersonalMemoryItem(
                    id: UUID().uuidString,
                    category: category,
                    content: trimmed,
                    keywords: resolvedKeywords,
                    relatedAppBundleId: relatedAppBundleId,
                    sourceSessionId: sourceSessionId,
                    isPinned: isCore,
                    salience: isCore ? 4 : 2,
                    status: .active,
                    supersededById: nil,
                    previousContentSnapshot: nil,
                    createdAt: now,
                    updatedAt: now,
                    lastRecalledAt: nil
                )
                upsertMemoryLocked(newItem)
                addedIds.append(newItem.id)
                snippets.append(Self.previewSnippet(trimmed))

            case .update(let targetId, let content, let keywords):
                let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty,
                      var existing = fetchItemLocked(id: targetId),
                      existing.status == .active else { continue }
                if Self.normalizeForComparison(existing.content) == Self.normalizeForComparison(trimmed) {
                    continue
                }
                if updatedSnapshots[targetId] == nil {
                    updatedSnapshots[targetId] = existing.content
                }
                existing.previousContentSnapshot = existing.content
                existing.content = trimmed
                existing.keywords = keywords.isEmpty ? Self.extractKeywords(from: trimmed) : keywords
                existing.salience = min(existing.salience + 1, 10)
                existing.updatedAt = now
                if existing.relatedAppBundleId == nil {
                    existing.relatedAppBundleId = relatedAppBundleId
                }
                upsertMemoryLocked(existing)
                snippets.append(Self.previewSnippet(trimmed))

            case .supersede(let oldId, let category, let newContent, let keywords):
                let trimmed = newContent.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { continue }
                let oldItem = fetchItemLocked(id: oldId)
                let resolvedKeywords = keywords.isEmpty ? Self.extractKeywords(from: trimmed) : keywords
                let inheritedPin = oldItem?.isPinned ?? (category == .profile || category == .preference)
                let replacement = PersonalMemoryItem(
                    id: UUID().uuidString,
                    category: category,
                    content: trimmed,
                    keywords: resolvedKeywords,
                    relatedAppBundleId: relatedAppBundleId ?? oldItem?.relatedAppBundleId,
                    sourceSessionId: sourceSessionId,
                    isPinned: inheritedPin,
                    salience: max((oldItem?.salience ?? 2) + 1, 3),
                    status: .active,
                    supersededById: nil,
                    previousContentSnapshot: oldItem?.content,
                    createdAt: now,
                    updatedAt: now,
                    lastRecalledAt: nil
                )
                upsertMemoryLocked(replacement)
                addedIds.append(replacement.id)
                if var oldItem, oldItem.status == .active {
                    oldItem.status = .superseded
                    oldItem.supersededById = replacement.id
                    oldItem.updatedAt = now
                    upsertMemoryLocked(oldItem)
                    if !supersededOldIds.contains(oldId) {
                        supersededOldIds.append(oldId)
                    }
                }
                snippets.append(Self.previewSnippet(trimmed))

            case .delete(let targetId):
                guard let existing = fetchItemLocked(id: targetId) else { continue }
                if !deletedItems.contains(where: { $0.id == existing.id }) {
                    deletedItems.append(existing)
                }
                deleteMemoryLocked(id: targetId)
                snippets.append(Self.previewSnippet(existing.content))
            }
        }

        let totalChanges = addedIds.count + updatedSnapshots.count + deletedItems.count
        guard totalChanges > 0 else { return nil }

        let label: String
        if let first = snippets.first, snippets.count == 1 {
            label = first
        } else if let first = snippets.first {
            label = "\(first) (+\(snippets.count - 1))"
        } else {
            label = "Memory updated"
        }

        return MemoryTurnReceipt(
            id: UUID().uuidString,
            addedIds: addedIds,
            updatedSnapshots: updatedSnapshots,
            supersededOldIds: supersededOldIds,
            deletedItems: deletedItems,
            summaryLabel: label,
            isReverted: false
        )
    }

    public func revert(_ receipt: MemoryTurnReceipt, now: Date = Date()) {
        lock.lock()
        defer { lock.unlock() }

        for addedId in receipt.addedIds {
            deleteMemoryLocked(id: addedId)
        }

        for oldId in receipt.supersededOldIds {
            if var oldItem = fetchItemLocked(id: oldId) {
                oldItem.status = .active
                oldItem.supersededById = nil
                oldItem.updatedAt = now
                upsertMemoryLocked(oldItem)
            }
        }

        for (targetId, previousContent) in receipt.updatedSnapshots {
            if var item = fetchItemLocked(id: targetId) {
                item.content = previousContent
                item.keywords = Self.extractKeywords(from: previousContent)
                item.previousContentSnapshot = nil
                item.updatedAt = now
                upsertMemoryLocked(item)
            }
        }

        for deleted in receipt.deletedItems {
            upsertMemoryLocked(deleted)
        }
    }

    public func recallPromptBlock(
        query: String,
        activeAppBundleId: String? = nil,
        maxChars: Int = 2_400,
        now: Date = Date()
    ) -> String {
        guard maxChars > 0 else { return "" }

        lock.lock()
        defer { lock.unlock() }
        guard db != nil || FileManager.default.fileExists(atPath: databaseURL.path),
              ensureDatabaseOpenLocked() != nil else {
            return ""
        }

        let allActive = fetchAllActiveLocked()
        let allDigests = fetchAllDigestsLocked()
        if allActive.isEmpty && allDigests.isEmpty {
            return ""
        }

        let normalizedApp = activeAppBundleId?.trimmingCharacters(in: .whitespacesAndNewlines)
        let ftsMemoryIds = ftsMatchedMemoryIdsLocked(query: query)
        let ftsDigestIds = ftsMatchedDigestIdsLocked(query: query)
        let queryTerms = Self.searchTerms(from: query)

        var coreCandidates: [(item: PersonalMemoryItem, score: Double)] = []
        var contextualCandidates: [(item: PersonalMemoryItem, score: Double)] = []

        for item in allActive {
            let isFTS = ftsMemoryIds.contains(item.id)
            let overlap = Self.termOverlapRatio(
                queryTerms: queryTerms,
                candidateText: "\(item.content) \(item.keywords.joined(separator: " "))"
            )
            let ftsScore = (isFTS ? 2.5 : 0.0) + (overlap * 2.0)
            let appBoost: Double = {
                guard let app = normalizedApp, !app.isEmpty,
                      let itemApp = item.relatedAppBundleId, !itemApp.isEmpty else { return 0.0 }
                return app == itemApp ? 1.8 : 0.0
            }()
            let daysOld = max(0.0, now.timeIntervalSince(item.updatedAt) / 86_400.0)
            let recencySalience = log(Double(max(1, item.salience)) + 1.0) * exp(-daysOld / 45.0)
            let totalScore = ftsScore + appBoost + recencySalience + (item.isPinned ? 1.0 : 0.0)

            if item.isCoreMemory {
                coreCandidates.append((item, totalScore))
            } else if ftsScore > 0.0 || appBoost > 0.0 {
                contextualCandidates.append((item, totalScore))
            }
        }

        coreCandidates.sort {
            if $0.item.isPinned != $1.item.isPinned { return $0.item.isPinned }
            if abs($0.score - $1.score) > 0.001 { return $0.score > $1.score }
            return $0.item.updatedAt > $1.item.updatedAt
        }
        contextualCandidates.sort {
            if abs($0.score - $1.score) > 0.001 { return $0.score > $1.score }
            return $0.item.updatedAt > $1.item.updatedAt
        }

        var digestCandidates: [(digest: AISessionEpisodicDigest, score: Double)] = []
        for digest in allDigests {
            let isFTS = ftsDigestIds.contains(digest.id)
            let overlap = Self.termOverlapRatio(
                queryTerms: queryTerms,
                candidateText: "\(digest.title) \(digest.summary) \(digest.keywords.joined(separator: " "))"
            )
            let ftsScore = (isFTS ? 2.2 : 0.0) + (overlap * 1.8)
            let appBoost: Double = {
                guard let app = normalizedApp, !app.isEmpty,
                      let itemApp = digest.relatedAppBundleId, !itemApp.isEmpty else { return 0.0 }
                return app == itemApp ? 1.5 : 0.0
            }()
            guard ftsScore > 0.0 || appBoost > 0.0 else { continue }
            let daysOld = max(0.0, now.timeIntervalSince(digest.updatedAt) / 86_400.0)
            let recency = log(Double(max(1, digest.turnCount)) + 1.0) * exp(-daysOld / 45.0)
            digestCandidates.append((digest, ftsScore + appBoost + recency))
        }
        digestCandidates.sort {
            if abs($0.score - $1.score) > 0.001 { return $0.score > $1.score }
            return $0.digest.updatedAt > $1.digest.updatedAt
        }

        if coreCandidates.isEmpty && contextualCandidates.isEmpty && digestCandidates.isEmpty {
            return ""
        }

        let header = "<personal_memory>\n"
        let footer = "\n</personal_memory>"
        let budget = max(120, maxChars - header.count - footer.count)
        var used = 0
        var sections: [String] = []
        var recalledIds: [String] = []

        func appendSection(heading: String, lines: [(text: String, memoryId: String?)]) {
            guard !lines.isEmpty else { return }
            var kept: [String] = []
            let sectionOverhead = heading.count + 2
            guard used + sectionOverhead < budget else { return }
            var localUsed = sectionOverhead
            for entry in lines {
                let cost = entry.text.count + 1
                if used + localUsed + cost > budget { break }
                kept.append(entry.text)
                localUsed += cost
                if let memoryId = entry.memoryId {
                    recalledIds.append(memoryId)
                }
            }
            if !kept.isEmpty {
                sections.append(([heading] + kept).joined(separator: "\n"))
                used += localUsed
            }
        }

        appendSection(
            heading: "Core profile & preferences:",
            lines: coreCandidates.prefix(12).map { ("- [\($0.item.category.rawValue)] \($0.item.content)", $0.item.id) }
        )
        appendSection(
            heading: "Relevant workspace memory:",
            lines: contextualCandidates.prefix(8).map { ("- [\($0.item.category.rawValue)] \($0.item.content)", $0.item.id) }
        )
        appendSection(
            heading: "Past session digests:",
            lines: digestCandidates.prefix(4).map { ("- [Episode: \($0.digest.title)] \($0.digest.summary)", nil) }
        )

        guard !sections.isEmpty else { return "" }

        if !recalledIds.isEmpty {
            markRecalledLocked(ids: recalledIds, at: now)
        }

        return header + sections.joined(separator: "\n") + footer
    }

    public func exportMarkdown(now: Date = Date()) -> String {
        let items = activeItems()
        let digests = episodicDigests()
        let formatter = ISO8601DateFormatter()

        var lines: [String] = [
            "# Purah Personal Memory",
            "",
            "- Exported: \(formatter.string(from: now))",
            "- Active Memories: \(items.count)",
            "- Session Digests: \(digests.count)",
            ""
        ]

        for category in PersonalMemoryCategory.allCases {
            let group = items.filter { $0.category == category }
            guard !group.isEmpty else { continue }
            lines.append("## \(category.rawValue.capitalized)")
            lines.append("")
            for item in group {
                let pinPrefix = item.isPinned ? "[Pinned] " : ""
                lines.append("- \(pinPrefix)\(item.content)")
            }
            lines.append("")
        }

        if !digests.isEmpty {
            lines.append("## Episodic Session Digests")
            lines.append("")
            for digest in digests {
                lines.append("- **\(digest.title)** (\(digest.turnCount) turns): \(digest.summary)")
            }
            lines.append("")
        }

        return lines.joined(separator: "\n")
    }

    public static func makeEpisodicDigest(
        from session: AIChatSession,
        messages overrideMessages: [AIChatMessage]? = nil
    ) -> AISessionEpisodicDigest? {
        let messages = overrideMessages ?? session.messages
        let substantive = messages.filter {
            !$0.isError && !$0.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        guard substantive.count >= 2 else { return nil }

        let firstUser = substantive.first(where: { $0.role == .user })?.content
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let lastAssistant = substantive.last(where: { $0.role == .assistant })?.content
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        var parts: [String] = []
        if let rolling = session.rollingSummary?.trimmingCharacters(in: .whitespacesAndNewlines), !rolling.isEmpty {
            parts.append(singleLineSnippet(rolling, maxChars: 240))
        }
        if !firstUser.isEmpty {
            parts.append("Goal: \(singleLineSnippet(firstUser, maxChars: 160))")
        }
        if !lastAssistant.isEmpty {
            parts.append("Outcome: \(singleLineSnippet(lastAssistant, maxChars: 220))")
        }
        let summary = String(parts.joined(separator: " | ").prefix(600))
        guard !summary.isEmpty else { return nil }

        let title = session.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? singleLineSnippet(firstUser, maxChars: 36)
            : session.title

        let keywords = extractKeywords(from: "\(title) \(summary)")
        return AISessionEpisodicDigest(
            id: session.id,
            title: title,
            summary: summary,
            keywords: keywords,
            relatedAppBundleId: nil,
            turnCount: substantive.count,
            createdAt: session.createdAt,
            updatedAt: session.updatedAt
        )
    }

    private func fetchItemLocked(id: String) -> PersonalMemoryItem? {
        guard db != nil || FileManager.default.fileExists(atPath: databaseURL.path),
              let db = ensureDatabaseOpenLocked() else {
            return nil
        }
        let sql = """
        SELECT id, category, content, keywords_json, related_app_bundle_id, source_session_id,
               is_pinned, salience, status, superseded_by_id, previous_content_snapshot,
               created_at, updated_at, last_recalled_at
        FROM memories
        WHERE id = ?
        LIMIT 1;
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return nil }
        defer { sqlite3_finalize(stmt) }
        Self.bindText(stmt, index: 1, id)
        guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
        return Self.readMemoryRow(stmt)
    }

    private func fetchAllActiveLocked() -> [PersonalMemoryItem] {
        guard db != nil || FileManager.default.fileExists(atPath: databaseURL.path),
              let db = ensureDatabaseOpenLocked() else {
            return []
        }
        let sql = """
        SELECT id, category, content, keywords_json, related_app_bundle_id, source_session_id,
               is_pinned, salience, status, superseded_by_id, previous_content_snapshot,
               created_at, updated_at, last_recalled_at
        FROM memories
        WHERE status = 'active'
        ORDER BY is_pinned DESC, salience DESC, updated_at DESC;
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return [] }
        defer { sqlite3_finalize(stmt) }
        var rows: [PersonalMemoryItem] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            if let row = Self.readMemoryRow(stmt) {
                rows.append(row)
            }
        }
        return rows
    }

    private func fetchAllDigestsLocked() -> [AISessionEpisodicDigest] {
        guard db != nil || FileManager.default.fileExists(atPath: databaseURL.path),
              let db = ensureDatabaseOpenLocked() else {
            return []
        }
        let sql = """
        SELECT id, title, summary, keywords_json, related_app_bundle_id, turn_count, created_at, updated_at
        FROM episodic_digests
        ORDER BY updated_at DESC;
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return [] }
        defer { sqlite3_finalize(stmt) }
        var rows: [AISessionEpisodicDigest] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            if let row = Self.readDigestRow(stmt) {
                rows.append(row)
            }
        }
        return rows
    }

    private func upsertMemoryLocked(_ item: PersonalMemoryItem) {
        guard let db = ensureDatabaseOpenLocked() else { return }
        let keywordsJSON = Self.encodeStringArray(item.keywords)
        let searchableTokens = Self.indexableText(from: "\(item.content) \(item.keywords.joined(separator: " "))")

        let sql = """
        INSERT OR REPLACE INTO memories (
            id, category, content, keywords_json, keywords_text,
            related_app_bundle_id, source_session_id, is_pinned, salience,
            status, superseded_by_id, previous_content_snapshot,
            created_at, updated_at, last_recalled_at
        ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
        """
        var stmt: OpaquePointer?
        if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt {
            Self.bindText(stmt, index: 1, item.id)
            Self.bindText(stmt, index: 2, item.category.rawValue)
            Self.bindText(stmt, index: 3, item.content)
            Self.bindText(stmt, index: 4, keywordsJSON)
            Self.bindText(stmt, index: 5, searchableTokens)
            Self.bindOptionalText(stmt, index: 6, item.relatedAppBundleId)
            Self.bindOptionalText(stmt, index: 7, item.sourceSessionId)
            sqlite3_bind_int(stmt, 8, item.isPinned ? 1 : 0)
            sqlite3_bind_int(stmt, 9, Int32(max(1, item.salience)))
            Self.bindText(stmt, index: 10, item.status.rawValue)
            Self.bindOptionalText(stmt, index: 11, item.supersededById)
            Self.bindOptionalText(stmt, index: 12, item.previousContentSnapshot)
            sqlite3_bind_double(stmt, 13, item.createdAt.timeIntervalSince1970)
            sqlite3_bind_double(stmt, 14, item.updatedAt.timeIntervalSince1970)
            if let recalled = item.lastRecalledAt {
                sqlite3_bind_double(stmt, 15, recalled.timeIntervalSince1970)
            } else {
                sqlite3_bind_null(stmt, 15)
            }
            sqlite3_step(stmt)
            sqlite3_finalize(stmt)
        }

        let deleteFTS = "DELETE FROM memories_fts WHERE memory_id = ?;"
        var delStmt: OpaquePointer?
        if sqlite3_prepare_v2(db, deleteFTS, -1, &delStmt, nil) == SQLITE_OK, let delStmt {
            Self.bindText(delStmt, index: 1, item.id)
            sqlite3_step(delStmt)
            sqlite3_finalize(delStmt)
        }

        if item.status == .active {
            let insertFTS = "INSERT INTO memories_fts (memory_id, content, keywords_text, category) VALUES (?, ?, ?, ?);"
            var ftsStmt: OpaquePointer?
            if sqlite3_prepare_v2(db, insertFTS, -1, &ftsStmt, nil) == SQLITE_OK, let ftsStmt {
                Self.bindText(ftsStmt, index: 1, item.id)
                Self.bindText(ftsStmt, index: 2, Self.indexableText(from: item.content))
                Self.bindText(ftsStmt, index: 3, searchableTokens)
                Self.bindText(ftsStmt, index: 4, item.category.rawValue)
                sqlite3_step(ftsStmt)
                sqlite3_finalize(ftsStmt)
            }
        }
    }

    private func deleteMemoryLocked(id: String) {
        guard let db else { return }
        let delMain = "DELETE FROM memories WHERE id = ?;"
        var stmt1: OpaquePointer?
        if sqlite3_prepare_v2(db, delMain, -1, &stmt1, nil) == SQLITE_OK, let stmt1 {
            Self.bindText(stmt1, index: 1, id)
            sqlite3_step(stmt1)
            sqlite3_finalize(stmt1)
        }

        let delFTS = "DELETE FROM memories_fts WHERE memory_id = ?;"
        var stmt2: OpaquePointer?
        if sqlite3_prepare_v2(db, delFTS, -1, &stmt2, nil) == SQLITE_OK, let stmt2 {
            Self.bindText(stmt2, index: 1, id)
            sqlite3_step(stmt2)
            sqlite3_finalize(stmt2)
        }
    }

    private func markRecalledLocked(ids: [String], at date: Date) {
        guard let db, !ids.isEmpty else { return }
        let sql = "UPDATE memories SET last_recalled_at = ? WHERE id = ?;"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return }
        defer { sqlite3_finalize(stmt) }
        let stamp = date.timeIntervalSince1970
        for id in Set(ids) {
            sqlite3_reset(stmt)
            sqlite3_clear_bindings(stmt)
            sqlite3_bind_double(stmt, 1, stamp)
            Self.bindText(stmt, index: 2, id)
            sqlite3_step(stmt)
        }
    }

    private func ftsMatchedMemoryIdsLocked(query: String) -> Set<String> {
        guard let db, let ftsQuery = Self.buildFTSMatchExpression(from: query) else { return [] }
        let sql = """
        SELECT memory_id
        FROM memories_fts
        WHERE memories_fts MATCH ?
        ORDER BY bm25(memories_fts)
        LIMIT 24;
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return [] }
        defer { sqlite3_finalize(stmt) }
        Self.bindText(stmt, index: 1, ftsQuery)
        var ids: Set<String> = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            if let id = Self.columnString(stmt, index: 0) {
                ids.insert(id)
            }
        }
        return ids
    }

    private func ftsMatchedDigestIdsLocked(query: String) -> Set<String> {
        guard let db, let ftsQuery = Self.buildFTSMatchExpression(from: query) else { return [] }
        let sql = """
        SELECT digest_id
        FROM episodic_fts
        WHERE episodic_fts MATCH ?
        ORDER BY bm25(episodic_fts)
        LIMIT 12;
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return [] }
        defer { sqlite3_finalize(stmt) }
        Self.bindText(stmt, index: 1, ftsQuery)
        var ids: Set<String> = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            if let id = Self.columnString(stmt, index: 0) {
                ids.insert(id)
            }
        }
        return ids
    }

    private static func bindText(_ stmt: OpaquePointer, index: Int32, _ text: String) {
        text.withCString { cStr in
            _ = sqlite3_bind_text(stmt, index, cStr, -1, purahSQLiteTransient)
        }
    }

    private static func bindOptionalText(_ stmt: OpaquePointer, index: Int32, _ text: String?) {
        if let text, !text.isEmpty {
            bindText(stmt, index: index, text)
        } else {
            sqlite3_bind_null(stmt, index)
        }
    }

    private static func columnString(_ stmt: OpaquePointer, index: Int32) -> String? {
        guard sqlite3_column_type(stmt, index) != SQLITE_NULL,
              let raw = sqlite3_column_text(stmt, index) else {
            return nil
        }
        return String(cString: raw)
    }

    private static func readMemoryRow(_ stmt: OpaquePointer) -> PersonalMemoryItem? {
        guard let id = columnString(stmt, index: 0),
              let rawCategory = columnString(stmt, index: 1),
              let content = columnString(stmt, index: 2) else {
            return nil
        }
        let category = PersonalMemoryCategory(rawValue: rawCategory) ?? .project
        let keywordsJSON = columnString(stmt, index: 3) ?? "[]"
        let keywords = decodeStringArray(keywordsJSON)
        let appId = columnString(stmt, index: 4)
        let sessionId = columnString(stmt, index: 5)
        let isPinned = sqlite3_column_int(stmt, 6) != 0
        let salience = Int(sqlite3_column_int(stmt, 7))
        let rawStatus = columnString(stmt, index: 8) ?? "active"
        let status = PersonalMemoryStatus(rawValue: rawStatus) ?? .active
        let supersededById = columnString(stmt, index: 9)
        let previousSnapshot = columnString(stmt, index: 10)
        let createdAt = Date(timeIntervalSince1970: sqlite3_column_double(stmt, 11))
        let updatedAt = Date(timeIntervalSince1970: sqlite3_column_double(stmt, 12))
        let lastRecalledAt: Date?
        if sqlite3_column_type(stmt, 13) != SQLITE_NULL {
            lastRecalledAt = Date(timeIntervalSince1970: sqlite3_column_double(stmt, 13))
        } else {
            lastRecalledAt = nil
        }

        return PersonalMemoryItem(
            id: id,
            category: category,
            content: content,
            keywords: keywords,
            relatedAppBundleId: appId,
            sourceSessionId: sessionId,
            isPinned: isPinned,
            salience: salience,
            status: status,
            supersededById: supersededById,
            previousContentSnapshot: previousSnapshot,
            createdAt: createdAt,
            updatedAt: updatedAt,
            lastRecalledAt: lastRecalledAt
        )
    }

    private static func readDigestRow(_ stmt: OpaquePointer) -> AISessionEpisodicDigest? {
        guard let id = columnString(stmt, index: 0),
              let title = columnString(stmt, index: 1),
              let summary = columnString(stmt, index: 2) else {
            return nil
        }
        let keywordsJSON = columnString(stmt, index: 3) ?? "[]"
        let keywords = decodeStringArray(keywordsJSON)
        let appId = columnString(stmt, index: 4)
        let turnCount = Int(sqlite3_column_int(stmt, 5))
        let createdAt = Date(timeIntervalSince1970: sqlite3_column_double(stmt, 6))
        let updatedAt = Date(timeIntervalSince1970: sqlite3_column_double(stmt, 7))

        return AISessionEpisodicDigest(
            id: id,
            title: title,
            summary: summary,
            keywords: keywords,
            relatedAppBundleId: appId,
            turnCount: turnCount,
            createdAt: createdAt,
            updatedAt: updatedAt
        )
    }

    private static func encodeStringArray(_ values: [String]) -> String {
        guard let data = try? JSONEncoder().encode(values),
              let str = String(data: data, encoding: .utf8) else {
            return "[]"
        }
        return str
    }

    private static func decodeStringArray(_ raw: String) -> [String] {
        guard let data = raw.data(using: .utf8),
              let decoded = try? JSONDecoder().decode([String].self, from: data) else {
            return []
        }
        return decoded
    }

    static func extractKeywords(from text: String, maxCount: Int = 10) -> [String] {
        let terms = searchTerms(from: text)
        var seen = Set<String>()
        var result: [String] = []
        for term in terms where term.count >= 2 {
            if seen.insert(term).inserted {
                result.append(term)
                if result.count >= maxCount { break }
            }
        }
        return result
    }

    static func indexableText(from text: String) -> String {
        let terms = searchTerms(from: text)
        if terms.isEmpty { return text }
        return "\(text) \(terms.joined(separator: " "))"
    }

    static func buildFTSMatchExpression(from rawQuery: String) -> String? {
        let terms = searchTerms(from: rawQuery)
            .filter { $0.count >= 2 }
            .prefix(12)
        guard !terms.isEmpty else { return nil }
        let safeClauses = terms.compactMap { term -> String? in
            let cleaned = term.filter { scalar in
                scalar.isLetter || scalar.isNumber
            }
            guard !cleaned.isEmpty else { return nil }
            return "\"\(cleaned)\"*"
        }
        guard !safeClauses.isEmpty else { return nil }
        return safeClauses.joined(separator: " OR ")
    }

    static func searchTerms(from text: String) -> [String] {
        let stopWords: Set<String> = [
            "the", "and", "for", "with", "that", "this", "from", "have", "what",
            "when", "where", "which", "your", "into", "about", "please", "remember",
            "forget", "would", "could", "should", "there", "their", "they", "them",
            "的是", "一个", "我们", "什么", "这个", "那个", "可以", "记住", "请记住", "忘掉"
        ]
        var tokens: [String] = []
        var latinBuffer = ""
        var cjkRun: [Character] = []

        func flushLatin() {
            guard !latinBuffer.isEmpty else { return }
            let lower = latinBuffer.lowercased()
            latinBuffer = ""
            if lower.count >= 2, !stopWords.contains(lower) {
                tokens.append(lower)
            }
        }

        func flushCJK() {
            guard !cjkRun.isEmpty else { return }
            let run = cjkRun
            cjkRun.removeAll(keepingCapacity: true)
            if run.count == 1 {
                tokens.append(String(run))
                return
            }
            let full = String(run)
            if run.count <= 4, !stopWords.contains(full) {
                tokens.append(full)
            }
            for i in 0..<(run.count - 1) {
                let bigram = String([run[i], run[i + 1]])
                if !stopWords.contains(bigram) {
                    tokens.append(bigram)
                }
            }
        }

        for ch in text {
            let isCJK = ch.unicodeScalars.contains { scalar in
                (0x4E00...0x9FFF).contains(scalar.value) ||
                (0x3400...0x4DBF).contains(scalar.value) ||
                (0x3040...0x30FF).contains(scalar.value) ||
                (0xAC00...0xD7AF).contains(scalar.value)
            }
            if isCJK {
                flushLatin()
                cjkRun.append(ch)
            } else if ch.isLetter || ch.isNumber || ch == "_" || ch == "-" {
                flushCJK()
                latinBuffer.append(ch)
            } else {
                flushLatin()
                flushCJK()
            }
        }
        flushLatin()
        flushCJK()
        return tokens
    }

    private static func termOverlapRatio(queryTerms: [String], candidateText: String) -> Double {
        guard !queryTerms.isEmpty else { return 0.0 }
        let lowerCandidate = candidateText.lowercased()
        var hits = 0
        for term in queryTerms where lowerCandidate.contains(term) {
            hits += 1
        }
        return Double(hits) / Double(queryTerms.count)
    }

    private static func normalizeForComparison(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    private static func previewSnippet(_ text: String, maxChars: Int = 44) -> String {
        singleLineSnippet(text, maxChars: maxChars)
    }

    private static func singleLineSnippet(_ text: String, maxChars: Int) -> String {
        let single = text
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        guard single.count > maxChars else { return single }
        return String(single.prefix(max(1, maxChars - 1))) + "…"
    }
}
