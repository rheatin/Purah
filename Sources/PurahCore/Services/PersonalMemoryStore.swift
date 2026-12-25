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

    public var defaultMemoryType: PersonalMemoryType {
        PersonalMemoryType.defaultType(for: self)
    }
}

public enum PersonalMemoryType: String, Codable, CaseIterable, Sendable, Identifiable {
    case semantic
    case episodic
    case procedural

    public var id: String { rawValue }

    public static func defaultType(for category: PersonalMemoryCategory) -> PersonalMemoryType {
        switch category {
        case .preference, .workflow:
            return .procedural
        case .profile, .project, .relationship, .decision:
            return .semantic
        }
    }

    public var systemIcon: String {
        switch self {
        case .procedural: return "slider.horizontal.3"
        case .semantic: return "person.text.rectangle"
        case .episodic: return "clock.arrow.circlepath"
        }
    }

    public var localizationKey: String {
        switch self {
        case .procedural: return "ai.memory.type.procedural"
        case .semantic: return "ai.memory.type.semantic"
        case .episodic: return "ai.memory.type.episodic"
        }
    }

    @MainActor
    public var displayName: String {
        localizationKey.localized
    }

    var deterministicSortRank: Int {
        switch self {
        case .procedural: return 0
        case .semantic: return 1
        case .episodic: return 2
        }
    }
}

public enum PersonalMemoryNamespace {
    public static let global = "global"

    public static func role(_ roleId: String) -> String {
        let sanitized = sanitizeIdentifier(roleId)
        return sanitized.isEmpty ? global : "role:\(sanitized)"
    }

    public static func app(_ bundleId: String) -> String {
        let sanitized = sanitizeIdentifier(bundleId)
        return sanitized.isEmpty ? global : "app:\(sanitized)"
    }

    public static func normalize(_ raw: String?) -> String {
        guard let raw else { return global }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed.lowercased() == global {
            return global
        }
        if trimmed.lowercased().hasPrefix("role:") {
            return role(String(trimmed.dropFirst(5)))
        }
        if trimmed.lowercased().hasPrefix("app:") {
            return app(String(trimmed.dropFirst(4)))
        }
        let clean = sanitizeIdentifier(trimmed)
        return clean.isEmpty ? global : clean
    }

    private static func sanitizeIdentifier(_ value: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "._-"))
        let scalars = value
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .unicodeScalars
            .filter { allowed.contains($0) }
        return String(String.UnicodeScalarView(scalars))
    }
}

public enum PersonalMemoryStatus: String, Codable, Equatable, Sendable {
    case active
    case superseded
}

public enum PersonalMemoryDurability: String, Codable, Sendable, CaseIterable {
    case permanent
    case temporary
}

public struct PersonalMemoryItem: Identifiable, Codable, Equatable, Sendable {
    public var id: String
    public var category: PersonalMemoryCategory
    public var content: String
    public var keywords: [String]
    public var namespace: String
    public var memoryType: PersonalMemoryType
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
    public var durability: PersonalMemoryDurability
    public var expiresAt: Date?
    public var recallCount: Int

    public init(
        id: String = UUID().uuidString,
        category: PersonalMemoryCategory,
        content: String,
        keywords: [String] = [],
        namespace: String = PersonalMemoryNamespace.global,
        memoryType: PersonalMemoryType? = nil,
        relatedAppBundleId: String? = nil,
        sourceSessionId: String? = nil,
        isPinned: Bool = false,
        salience: Int = 2,
        status: PersonalMemoryStatus = .active,
        supersededById: String? = nil,
        previousContentSnapshot: String? = nil,
        createdAt: Date = Date(),
        updatedAt: Date = Date(),
        lastRecalledAt: Date? = nil,
        durability: PersonalMemoryDurability = .permanent,
        expiresAt: Date? = nil,
        recallCount: Int = 0
    ) {
        self.id = id
        self.category = category
        self.content = content
        self.keywords = keywords
        self.namespace = PersonalMemoryNamespace.normalize(namespace)
        self.memoryType = memoryType ?? PersonalMemoryType.defaultType(for: category)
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
        self.durability = durability
        self.expiresAt = expiresAt
        self.recallCount = max(0, recallCount)
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case category
        case content
        case keywords
        case namespace
        case memoryType
        case relatedAppBundleId
        case sourceSessionId
        case isPinned
        case salience
        case status
        case supersededById
        case previousContentSnapshot
        case createdAt
        case updatedAt
        case lastRecalledAt
        case durability
        case expiresAt
        case recallCount
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let decodedCategory = try container.decodeIfPresent(PersonalMemoryCategory.self, forKey: .category) ?? .project
        self.id = try container.decodeIfPresent(String.self, forKey: .id) ?? UUID().uuidString
        self.category = decodedCategory
        self.content = try container.decodeIfPresent(String.self, forKey: .content) ?? ""
        self.keywords = try container.decodeIfPresent([String].self, forKey: .keywords) ?? []
        let rawNamespace = try container.decodeIfPresent(String.self, forKey: .namespace)
        self.namespace = PersonalMemoryNamespace.normalize(rawNamespace)
        self.memoryType = try container.decodeIfPresent(PersonalMemoryType.self, forKey: .memoryType)
            ?? PersonalMemoryType.defaultType(for: decodedCategory)
        self.relatedAppBundleId = try container.decodeIfPresent(String.self, forKey: .relatedAppBundleId)
        self.sourceSessionId = try container.decodeIfPresent(String.self, forKey: .sourceSessionId)
        self.isPinned = try container.decodeIfPresent(Bool.self, forKey: .isPinned) ?? false
        self.salience = max(1, try container.decodeIfPresent(Int.self, forKey: .salience) ?? 2)
        self.status = try container.decodeIfPresent(PersonalMemoryStatus.self, forKey: .status) ?? .active
        self.supersededById = try container.decodeIfPresent(String.self, forKey: .supersededById)
        self.previousContentSnapshot = try container.decodeIfPresent(String.self, forKey: .previousContentSnapshot)
        self.createdAt = try container.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
        self.updatedAt = try container.decodeIfPresent(Date.self, forKey: .updatedAt) ?? Date()
        self.lastRecalledAt = try container.decodeIfPresent(Date.self, forKey: .lastRecalledAt)
        self.durability = try container.decodeIfPresent(PersonalMemoryDurability.self, forKey: .durability) ?? .permanent
        self.expiresAt = try container.decodeIfPresent(Date.self, forKey: .expiresAt)
        self.recallCount = max(0, try container.decodeIfPresent(Int.self, forKey: .recallCount) ?? 0)
    }

    public var isCoreMemory: Bool {
        isPinned || category == .profile || category == .preference
    }
}

public struct ArchivedPersonalMemoryItem: Identifiable, Codable, Equatable, Sendable {
    public var id: String
    public var originalId: String
    public var category: PersonalMemoryCategory
    public var content: String
    public var keywords: [String]
    public var namespace: String
    public var memoryType: PersonalMemoryType
    public var durability: PersonalMemoryDurability
    public var salience: Int
    public var archivedAt: Date
    public var archivedReason: String
    public var mergedIntoId: String?
    public var originalCreatedAt: Date
    public var originalUpdatedAt: Date

    public init(
        id: String = UUID().uuidString,
        originalId: String,
        category: PersonalMemoryCategory,
        content: String,
        keywords: [String] = [],
        namespace: String = PersonalMemoryNamespace.global,
        memoryType: PersonalMemoryType? = nil,
        durability: PersonalMemoryDurability = .permanent,
        salience: Int = 2,
        archivedAt: Date = Date(),
        archivedReason: String,
        mergedIntoId: String? = nil,
        originalCreatedAt: Date = Date(),
        originalUpdatedAt: Date = Date()
    ) {
        self.id = id
        self.originalId = originalId
        self.category = category
        self.content = content
        self.keywords = keywords
        self.namespace = PersonalMemoryNamespace.normalize(namespace)
        self.memoryType = memoryType ?? PersonalMemoryType.defaultType(for: category)
        self.durability = durability
        self.salience = max(1, salience)
        self.archivedAt = archivedAt
        self.archivedReason = archivedReason
        self.mergedIntoId = mergedIntoId
        self.originalCreatedAt = originalCreatedAt
        self.originalUpdatedAt = originalUpdatedAt
    }
}

public struct PersonalMemoryRecallResult: Equatable, Sendable {
    public var proceduralRules: [PersonalMemoryItem]
    public var semanticFacts: [PersonalMemoryItem]
    public var episodicItems: [PersonalMemoryItem]
    public var episodicDigests: [AISessionEpisodicDigest]

    public init(
        proceduralRules: [PersonalMemoryItem] = [],
        semanticFacts: [PersonalMemoryItem] = [],
        episodicItems: [PersonalMemoryItem] = [],
        episodicDigests: [AISessionEpisodicDigest] = []
    ) {
        self.proceduralRules = proceduralRules
        self.semanticFacts = semanticFacts
        self.episodicItems = episodicItems
        self.episodicDigests = episodicDigests
    }

    public var isEmpty: Bool {
        proceduralRules.isEmpty && semanticFacts.isEmpty && episodicItems.isEmpty && episodicDigests.isEmpty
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
    case add(
        category: PersonalMemoryCategory,
        content: String,
        keywords: [String],
        isCore: Bool,
        durability: PersonalMemoryDurability? = nil,
        expiresInDays: Int? = nil
    )
    case update(
        targetId: String,
        content: String,
        keywords: [String],
        durability: PersonalMemoryDurability? = nil,
        expiresInDays: Int? = nil
    )
    case supersede(
        oldId: String,
        category: PersonalMemoryCategory,
        newContent: String,
        keywords: [String],
        durability: PersonalMemoryDurability? = nil,
        expiresInDays: Int? = nil
    )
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
        case durability
        case expiresInDays
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let rawType = (try container.decodeIfPresent(String.self, forKey: .type) ?? "noop")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        let rawDurability = (try? container.decodeIfPresent(String.self, forKey: .durability))?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        let durability = rawDurability.flatMap(PersonalMemoryDurability.init(rawValue:))
        let rawExpiresInDays = try? container.decodeIfPresent(Int.self, forKey: .expiresInDays)
        let expiresInDays = rawExpiresInDays.flatMap { $0 > 0 ? $0 : nil }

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
            self = .add(
                category: category,
                content: content,
                keywords: keywords,
                isCore: isCore,
                durability: durability,
                expiresInDays: expiresInDays
            )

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
            self = .update(
                targetId: targetId,
                content: content,
                keywords: keywords,
                durability: durability,
                expiresInDays: expiresInDays
            )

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
            self = .supersede(
                oldId: oldId,
                category: category,
                newContent: newContent,
                keywords: keywords,
                durability: durability,
                expiresInDays: expiresInDays
            )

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
        case .add(let category, let content, let keywords, let isCore, let durability, let expiresInDays):
            try container.encode("add", forKey: .type)
            try container.encode(category, forKey: .category)
            try container.encode(content, forKey: .content)
            try container.encode(keywords, forKey: .keywords)
            try container.encode(isCore, forKey: .isCore)
            try container.encodeIfPresent(durability, forKey: .durability)
            try container.encodeIfPresent(expiresInDays, forKey: .expiresInDays)
        case .update(let targetId, let content, let keywords, let durability, let expiresInDays):
            try container.encode("update", forKey: .type)
            try container.encode(targetId, forKey: .targetId)
            try container.encode(content, forKey: .content)
            try container.encode(keywords, forKey: .keywords)
            try container.encodeIfPresent(durability, forKey: .durability)
            try container.encodeIfPresent(expiresInDays, forKey: .expiresInDays)
        case .supersede(let oldId, let category, let newContent, let keywords, let durability, let expiresInDays):
            try container.encode("supersede", forKey: .type)
            try container.encode(oldId, forKey: .oldId)
            try container.encode(category, forKey: .category)
            try container.encode(newContent, forKey: .newContent)
            try container.encode(keywords, forKey: .keywords)
            try container.encodeIfPresent(durability, forKey: .durability)
            try container.encodeIfPresent(expiresInDays, forKey: .expiresInDays)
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
            namespace TEXT NOT NULL DEFAULT 'global',
            memory_type TEXT NOT NULL DEFAULT 'semantic',
            related_app_bundle_id TEXT,
            source_session_id TEXT,
            is_pinned INTEGER NOT NULL DEFAULT 0,
            salience INTEGER NOT NULL DEFAULT 2,
            status TEXT NOT NULL DEFAULT 'active',
            superseded_by_id TEXT,
            previous_content_snapshot TEXT,
            created_at REAL NOT NULL,
            updated_at REAL NOT NULL,
            last_recalled_at REAL,
            durability TEXT NOT NULL DEFAULT 'permanent',
            expires_at REAL,
            recall_count INTEGER NOT NULL DEFAULT 0
        );
        """)

        migrateMemoriesSchemaIfNeededLocked(handle)

        executeRawLocked("""
        CREATE INDEX IF NOT EXISTS idx_memories_status_updated
        ON memories(status, is_pinned DESC, salience DESC, updated_at DESC);
        """)

        executeRawLocked("""
        CREATE INDEX IF NOT EXISTS idx_memories_ns_type_status
        ON memories(namespace, memory_type, status, is_pinned DESC, salience DESC, updated_at DESC);
        """)

        ensureMemoriesFTSSchemaLocked(handle)

        executeRawLocked("""
        CREATE TABLE IF NOT EXISTS memory_archive (
            id TEXT PRIMARY KEY,
            original_id TEXT NOT NULL,
            category TEXT NOT NULL,
            content TEXT NOT NULL,
            keywords_json TEXT NOT NULL,
            namespace TEXT NOT NULL DEFAULT 'global',
            memory_type TEXT NOT NULL DEFAULT 'semantic',
            durability TEXT NOT NULL DEFAULT 'permanent',
            salience INTEGER NOT NULL DEFAULT 2,
            archived_at REAL NOT NULL,
            archived_reason TEXT NOT NULL,
            merged_into_id TEXT,
            original_created_at REAL NOT NULL,
            original_updated_at REAL NOT NULL
        );
        """)

        executeRawLocked("""
        CREATE INDEX IF NOT EXISTS idx_memory_archive_archived_at
        ON memory_archive(archived_at DESC);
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

    private func tableColumnNamesLocked(_ db: OpaquePointer, table: String) -> Set<String> {
        var columns = Set<String>()
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "PRAGMA table_info(\(table));", -1, &stmt, nil) == SQLITE_OK, let stmt else {
            return columns
        }
        defer { sqlite3_finalize(stmt) }
        while sqlite3_step(stmt) == SQLITE_ROW {
            if let colName = Self.columnString(stmt, index: 1) {
                columns.insert(colName.lowercased())
            }
        }
        return columns
    }

    private func migrateMemoriesSchemaIfNeededLocked(_ db: OpaquePointer) {
        let existingColumns = tableColumnNamesLocked(db, table: "memories")
        let addedNamespace = !existingColumns.contains("namespace")
        let addedMemoryType = !existingColumns.contains("memory_type")

        if addedNamespace {
            executeRawLocked("ALTER TABLE memories ADD COLUMN namespace TEXT NOT NULL DEFAULT 'global';")
        }
        if addedMemoryType {
            executeRawLocked("ALTER TABLE memories ADD COLUMN memory_type TEXT NOT NULL DEFAULT 'semantic';")
            executeRawLocked("""
            UPDATE memories
            SET memory_type = 'procedural'
            WHERE category IN ('preference', 'workflow');
            """)
        }
        if !existingColumns.contains("durability") {
            executeRawLocked("ALTER TABLE memories ADD COLUMN durability TEXT NOT NULL DEFAULT 'permanent';")
        }
        if !existingColumns.contains("expires_at") {
            executeRawLocked("ALTER TABLE memories ADD COLUMN expires_at REAL;")
        }
        if !existingColumns.contains("recall_count") {
            executeRawLocked("ALTER TABLE memories ADD COLUMN recall_count INTEGER NOT NULL DEFAULT 0;")
        }

        executeRawLocked("""
        UPDATE memories
        SET namespace = 'global'
        WHERE namespace IS NULL OR TRIM(namespace) = '';
        """)

        executeRawLocked("""
        UPDATE memories
        SET memory_type = CASE
            WHEN category IN ('preference', 'workflow') THEN 'procedural'
            ELSE 'semantic'
        END
        WHERE memory_type NOT IN ('semantic', 'episodic', 'procedural');
        """)

        executeRawLocked("""
        UPDATE memories
        SET durability = 'permanent'
        WHERE durability IS NULL OR durability NOT IN ('permanent', 'temporary');
        """)

        executeRawLocked("""
        UPDATE memories
        SET recall_count = 0
        WHERE recall_count IS NULL OR recall_count < 0;
        """)
    }

    private func ensureMemoriesFTSSchemaLocked(_ db: OpaquePointer) {
        let ftsColumns = tableColumnNamesLocked(db, table: "memories_fts")
        let needsRebuild = !ftsColumns.isEmpty
            && (!ftsColumns.contains("namespace") || !ftsColumns.contains("memory_type"))

        if needsRebuild {
            executeRawLocked("DROP TABLE IF EXISTS memories_fts;")
        }

        executeRawLocked("""
        CREATE VIRTUAL TABLE IF NOT EXISTS memories_fts USING fts5(
            memory_id UNINDEXED,
            content,
            keywords_text,
            category UNINDEXED,
            namespace UNINDEXED,
            memory_type UNINDEXED,
            tokenize = 'unicode61'
        );
        """)

        if needsRebuild {
            rebuildMemoriesFTSLocked(db)
        }
    }

    private func rebuildMemoriesFTSLocked(_ db: OpaquePointer) {
        executeRawLocked("DELETE FROM memories_fts;")
        let selectSQL = """
        SELECT id, content, keywords_text, category, namespace, memory_type
        FROM memories
        WHERE status = 'active';
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, selectSQL, -1, &stmt, nil) == SQLITE_OK, let stmt else { return }
        defer { sqlite3_finalize(stmt) }

        let insertSQL = """
        INSERT INTO memories_fts (memory_id, content, keywords_text, category, namespace, memory_type)
        VALUES (?, ?, ?, ?, ?, ?);
        """
        var ftsStmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, insertSQL, -1, &ftsStmt, nil) == SQLITE_OK, let ftsStmt else { return }
        defer { sqlite3_finalize(ftsStmt) }

        while sqlite3_step(stmt) == SQLITE_ROW {
            guard let id = Self.columnString(stmt, index: 0),
                  let content = Self.columnString(stmt, index: 1),
                  let keywordsText = Self.columnString(stmt, index: 2),
                  let category = Self.columnString(stmt, index: 3) else {
                continue
            }
            let namespace = PersonalMemoryNamespace.normalize(Self.columnString(stmt, index: 4))
            let memoryType = Self.columnString(stmt, index: 5) ?? "semantic"
            sqlite3_reset(ftsStmt)
            sqlite3_clear_bindings(ftsStmt)
            Self.bindText(ftsStmt, index: 1, id)
            Self.bindText(ftsStmt, index: 2, Self.indexableText(from: content))
            Self.bindText(ftsStmt, index: 3, keywordsText)
            Self.bindText(ftsStmt, index: 4, category)
            Self.bindText(ftsStmt, index: 5, namespace)
            Self.bindText(ftsStmt, index: 6, memoryType)
            sqlite3_step(ftsStmt)
        }
    }

    private func executeRawLocked(_ sql: String) {
        guard let db else { return }
        sqlite3_exec(db, sql, nil, nil, nil)
    }

    public func activeItems(
        allowedNamespaces: Set<String>? = nil,
        allowedTypes: Set<PersonalMemoryType>? = nil
    ) -> [PersonalMemoryItem] {
        let base = allItems(includeSuperseded: false)
        guard allowedNamespaces != nil || allowedTypes != nil else { return base }
        let normalizedNS = allowedNamespaces.map { Set($0.map(PersonalMemoryNamespace.normalize)) }
        return base.filter { item in
            if let normalizedNS, !normalizedNS.contains(item.namespace) {
                return false
            }
            if let allowedTypes, !allowedTypes.contains(item.memoryType) {
                return false
            }
            return true
        }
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
                   created_at, updated_at, last_recalled_at, namespace, memory_type,
                   durability, expires_at, recall_count
            FROM memories
            ORDER BY is_pinned DESC, salience DESC, updated_at DESC;
            """
        } else {
            sql = """
            SELECT id, category, content, keywords_json, related_app_bundle_id, source_session_id,
                   is_pinned, salience, status, superseded_by_id, previous_content_snapshot,
                   created_at, updated_at, last_recalled_at, namespace, memory_type,
                   durability, expires_at, recall_count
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
        namespace: String = PersonalMemoryNamespace.global,
        memoryType: PersonalMemoryType? = nil,
        relatedAppBundleId: String? = nil,
        isPinned: Bool = false,
        salience: Int = 3,
        durability: PersonalMemoryDurability = .permanent,
        expiresAt: Date? = nil,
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
            namespace: namespace,
            memoryType: memoryType,
            relatedAppBundleId: relatedAppBundleId,
            sourceSessionId: nil,
            isPinned: isPinned,
            salience: max(1, salience),
            status: .active,
            supersededById: nil,
            previousContentSnapshot: nil,
            createdAt: now,
            updatedAt: now,
            lastRecalledAt: nil,
            durability: durability,
            expiresAt: expiresAt,
            recallCount: 0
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
        memoryType: PersonalMemoryType? = nil,
        namespace: String? = nil,
        keywords: [String]? = nil,
        durability: PersonalMemoryDurability? = nil,
        expiresAt: Date? = nil,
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
            if memoryType == nil {
                existing.memoryType = PersonalMemoryType.defaultType(for: category)
            }
        }
        if let memoryType {
            existing.memoryType = memoryType
        }
        if let namespace {
            existing.namespace = PersonalMemoryNamespace.normalize(namespace)
        }
        if let durability {
            existing.durability = durability
            if durability == .permanent && expiresAt == nil {
                existing.expiresAt = nil
            }
        }
        if let expiresAt {
            existing.expiresAt = expiresAt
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

    @discardableResult
    public func archiveMemory(
        id: String,
        reason: String,
        mergedIntoId: String? = nil,
        now: Date = Date()
    ) -> ArchivedPersonalMemoryItem? {
        lock.lock()
        defer { lock.unlock() }
        guard let db = ensureDatabaseOpenLocked(),
              let existing = fetchItemLocked(id: id) else {
            return nil
        }

        let archived = ArchivedPersonalMemoryItem(
            id: UUID().uuidString,
            originalId: existing.id,
            category: existing.category,
            content: existing.content,
            keywords: existing.keywords,
            namespace: existing.namespace,
            memoryType: existing.memoryType,
            durability: existing.durability,
            salience: existing.salience,
            archivedAt: now,
            archivedReason: reason,
            mergedIntoId: mergedIntoId,
            originalCreatedAt: existing.createdAt,
            originalUpdatedAt: existing.updatedAt
        )

        executeRawLocked("BEGIN IMMEDIATE TRANSACTION;")
        let insertSQL = """
        INSERT INTO memory_archive (
            id, original_id, category, content, keywords_json,
            namespace, memory_type, durability, salience,
            archived_at, archived_reason, merged_into_id,
            original_created_at, original_updated_at
        ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
        """
        var stmt: OpaquePointer?
        var inserted = false
        if sqlite3_prepare_v2(db, insertSQL, -1, &stmt, nil) == SQLITE_OK, let stmt {
            Self.bindText(stmt, index: 1, archived.id)
            Self.bindText(stmt, index: 2, archived.originalId)
            Self.bindText(stmt, index: 3, archived.category.rawValue)
            Self.bindText(stmt, index: 4, archived.content)
            Self.bindText(stmt, index: 5, Self.encodeStringArray(archived.keywords))
            Self.bindText(stmt, index: 6, PersonalMemoryNamespace.normalize(archived.namespace))
            Self.bindText(stmt, index: 7, archived.memoryType.rawValue)
            Self.bindText(stmt, index: 8, archived.durability.rawValue)
            sqlite3_bind_int(stmt, 9, Int32(max(1, archived.salience)))
            sqlite3_bind_double(stmt, 10, archived.archivedAt.timeIntervalSince1970)
            Self.bindText(stmt, index: 11, archived.archivedReason)
            Self.bindOptionalText(stmt, index: 12, archived.mergedIntoId)
            sqlite3_bind_double(stmt, 13, archived.originalCreatedAt.timeIntervalSince1970)
            sqlite3_bind_double(stmt, 14, archived.originalUpdatedAt.timeIntervalSince1970)
            inserted = (sqlite3_step(stmt) == SQLITE_DONE)
            sqlite3_finalize(stmt)
        }

        guard inserted else {
            executeRawLocked("ROLLBACK;")
            return nil
        }

        deleteMemoryLocked(id: id)
        executeRawLocked("COMMIT;")
        return archived
    }

    public func archivedItems(limit: Int = 100) -> [ArchivedPersonalMemoryItem] {
        guard limit > 0 else { return [] }
        lock.lock()
        defer { lock.unlock() }
        guard db != nil || FileManager.default.fileExists(atPath: databaseURL.path),
              let db = ensureDatabaseOpenLocked() else {
            return []
        }

        let sql = """
        SELECT id, original_id, category, content, keywords_json,
               namespace, memory_type, durability, salience,
               archived_at, archived_reason, merged_into_id,
               original_created_at, original_updated_at
        FROM memory_archive
        ORDER BY archived_at DESC
        LIMIT ?;
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return [] }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_int(stmt, 1, Int32(max(1, limit)))

        var items: [ArchivedPersonalMemoryItem] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            if let row = Self.readArchivedRow(stmt) {
                items.append(row)
            }
        }
        return items
    }

    @discardableResult
    public func restoreArchivedMemory(archiveId: String, now: Date = Date()) -> PersonalMemoryItem? {
        lock.lock()
        defer { lock.unlock() }
        guard db != nil || FileManager.default.fileExists(atPath: databaseURL.path),
              let db = ensureDatabaseOpenLocked() else {
            return nil
        }

        let selectSQL = """
        SELECT id, original_id, category, content, keywords_json,
               namespace, memory_type, durability, salience,
               archived_at, archived_reason, merged_into_id,
               original_created_at, original_updated_at
        FROM memory_archive
        WHERE id = ?
        LIMIT 1;
        """
        var selectStmt: OpaquePointer?
        var archived: ArchivedPersonalMemoryItem?
        if sqlite3_prepare_v2(db, selectSQL, -1, &selectStmt, nil) == SQLITE_OK, let selectStmt {
            Self.bindText(selectStmt, index: 1, archiveId)
            if sqlite3_step(selectStmt) == SQLITE_ROW {
                archived = Self.readArchivedRow(selectStmt)
            }
            sqlite3_finalize(selectStmt)
        }

        guard let archived else { return nil }

        let restored = PersonalMemoryItem(
            id: archived.originalId,
            category: archived.category,
            content: archived.content,
            keywords: archived.keywords,
            namespace: archived.namespace,
            memoryType: archived.memoryType,
            relatedAppBundleId: nil,
            sourceSessionId: nil,
            isPinned: false,
            salience: archived.salience,
            status: .active,
            supersededById: nil,
            previousContentSnapshot: nil,
            createdAt: archived.originalCreatedAt,
            updatedAt: now,
            lastRecalledAt: nil,
            durability: archived.durability,
            expiresAt: nil,
            recallCount: 0
        )

        executeRawLocked("BEGIN IMMEDIATE TRANSACTION;")
        upsertMemoryLocked(restored)

        let deleteSQL = "DELETE FROM memory_archive WHERE id = ?;"
        var delStmt: OpaquePointer?
        if sqlite3_prepare_v2(db, deleteSQL, -1, &delStmt, nil) == SQLITE_OK, let delStmt {
            Self.bindText(delStmt, index: 1, archiveId)
            sqlite3_step(delStmt)
            sqlite3_finalize(delStmt)
        }
        executeRawLocked("COMMIT;")
        return restored
    }

    @discardableResult
    public func purgeExpiredArchives(retentionDays: Int = 30, now: Date = Date()) -> Int {
        lock.lock()
        defer { lock.unlock() }
        guard db != nil || FileManager.default.fileExists(atPath: databaseURL.path),
              let db = ensureDatabaseOpenLocked() else {
            return 0
        }

        let cutoff = now.addingTimeInterval(-Double(max(0, retentionDays)) * 86_400.0).timeIntervalSince1970
        let sql = "DELETE FROM memory_archive WHERE archived_at < ?;"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return 0 }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_double(stmt, 1, cutoff)
        guard sqlite3_step(stmt) == SQLITE_DONE else { return 0 }
        return Int(sqlite3_changes(db))
    }

    @discardableResult
    public func purgeArchivedMemory(archiveId: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard db != nil || FileManager.default.fileExists(atPath: databaseURL.path),
              let db = ensureDatabaseOpenLocked() else {
            return false
        }

        let sql = "DELETE FROM memory_archive WHERE id = ?;"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return false }
        defer { sqlite3_finalize(stmt) }
        Self.bindText(stmt, index: 1, archiveId)
        guard sqlite3_step(stmt) == SQLITE_DONE else { return false }
        return sqlite3_changes(db) > 0
    }

    @discardableResult
    public func purgeAllArchivedMemories() -> Int {
        lock.lock()
        defer { lock.unlock() }
        guard db != nil || FileManager.default.fileExists(atPath: databaseURL.path),
              let db = ensureDatabaseOpenLocked() else {
            return 0
        }

        let sql = "DELETE FROM memory_archive;"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return 0 }
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_step(stmt) == SQLITE_DONE else { return 0 }
        return Int(sqlite3_changes(db))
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
        executeRawLocked("DELETE FROM memory_archive;")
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
        namespace: String = PersonalMemoryNamespace.global,
        memoryTypeOverride: PersonalMemoryType? = nil,
        sourceSessionId: String? = nil,
        relatedAppBundleId: String? = nil,
        now: Date = Date()
    ) -> MemoryTurnReceipt? {
        guard !actions.isEmpty else { return nil }
        let resolvedNamespace = PersonalMemoryNamespace.normalize(namespace)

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

            case .add(let category, let content, let keywords, let isCore, let durability, let expiresInDays):
                let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { continue }
                let normalizedNew = Self.normalizeForComparison(trimmed)
                let existingDup = fetchAllActiveLocked().first {
                    $0.namespace == resolvedNamespace && Self.normalizeForComparison($0.content) == normalizedNew
                }
                if existingDup != nil {
                    continue
                }
                let resolvedKeywords = keywords.isEmpty ? Self.extractKeywords(from: trimmed) : keywords
                let resolvedType = memoryTypeOverride ?? PersonalMemoryType.defaultType(for: category)
                let resolvedDurability = durability ?? .permanent
                let resolvedExpiresAt = expiresInDays.map { now.addingTimeInterval(Double($0) * 86_400) }
                let newItem = PersonalMemoryItem(
                    id: UUID().uuidString,
                    category: category,
                    content: trimmed,
                    keywords: resolvedKeywords,
                    namespace: resolvedNamespace,
                    memoryType: resolvedType,
                    relatedAppBundleId: relatedAppBundleId,
                    sourceSessionId: sourceSessionId,
                    isPinned: isCore,
                    salience: isCore ? 4 : 2,
                    status: .active,
                    supersededById: nil,
                    previousContentSnapshot: nil,
                    createdAt: now,
                    updatedAt: now,
                    lastRecalledAt: nil,
                    durability: resolvedDurability,
                    expiresAt: resolvedExpiresAt,
                    recallCount: 0
                )
                upsertMemoryLocked(newItem)
                addedIds.append(newItem.id)
                snippets.append(Self.previewSnippet(trimmed))

            case .update(let targetId, let content, let keywords, let durability, let expiresInDays):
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
                if let durability {
                    existing.durability = durability
                    if durability == .permanent && expiresInDays == nil {
                        existing.expiresAt = nil
                    }
                }
                if let expiresInDays {
                    existing.expiresAt = now.addingTimeInterval(Double(expiresInDays) * 86_400)
                }
                if existing.relatedAppBundleId == nil {
                    existing.relatedAppBundleId = relatedAppBundleId
                }
                upsertMemoryLocked(existing)
                snippets.append(Self.previewSnippet(trimmed))

            case .supersede(let oldId, let category, let newContent, let keywords, let durability, let expiresInDays):
                let trimmed = newContent.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { continue }
                let oldItem = fetchItemLocked(id: oldId)
                let resolvedKeywords = keywords.isEmpty ? Self.extractKeywords(from: trimmed) : keywords
                let inheritedPin = oldItem?.isPinned ?? (category == .profile || category == .preference)
                let inheritedNamespace = oldItem?.namespace ?? resolvedNamespace
                let resolvedType = memoryTypeOverride ?? PersonalMemoryType.defaultType(for: category)
                let resolvedDurability = durability ?? oldItem?.durability ?? .permanent
                let resolvedExpiresAt = expiresInDays.map { now.addingTimeInterval(Double($0) * 86_400) }
                let replacement = PersonalMemoryItem(
                    id: UUID().uuidString,
                    category: category,
                    content: trimmed,
                    keywords: resolvedKeywords,
                    namespace: inheritedNamespace,
                    memoryType: resolvedType,
                    relatedAppBundleId: relatedAppBundleId ?? oldItem?.relatedAppBundleId,
                    sourceSessionId: sourceSessionId,
                    isPinned: inheritedPin,
                    salience: max((oldItem?.salience ?? 2) + 1, 3),
                    status: .active,
                    supersededById: nil,
                    previousContentSnapshot: oldItem?.content,
                    createdAt: now,
                    updatedAt: now,
                    lastRecalledAt: nil,
                    durability: resolvedDurability,
                    expiresAt: resolvedExpiresAt,
                    recallCount: 0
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

    public func recallStructured(
        query: String,
        activeAppBundleId: String? = nil,
        roleId: String? = nil,
        allowedNamespaces: Set<String>? = nil,
        allowedTypes: Set<PersonalMemoryType>? = nil,
        markRecalled: Bool = false,
        now: Date = Date()
    ) -> PersonalMemoryRecallResult {
        lock.lock()
        defer { lock.unlock() }
        return recallStructuredLocked(
            query: query,
            activeAppBundleId: activeAppBundleId,
            roleId: roleId,
            allowedNamespaces: allowedNamespaces,
            allowedTypes: allowedTypes,
            markRecalled: markRecalled,
            now: now
        )
    }

    private func recallStructuredLocked(
        query: String,
        activeAppBundleId: String?,
        roleId: String?,
        allowedNamespaces: Set<String>?,
        allowedTypes: Set<PersonalMemoryType>?,
        markRecalled: Bool,
        now: Date
    ) -> PersonalMemoryRecallResult {
        guard db != nil || FileManager.default.fileExists(atPath: databaseURL.path),
              ensureDatabaseOpenLocked() != nil else {
            return PersonalMemoryRecallResult()
        }

        if let allowedTypes, allowedTypes.isEmpty {
            return PersonalMemoryRecallResult()
        }
        if let allowedNamespaces, allowedNamespaces.isEmpty {
            return PersonalMemoryRecallResult()
        }

        let normalizedAllowedNS = allowedNamespaces.map { Set($0.map(PersonalMemoryNamespace.normalize)) }
        let normalizedApp = activeAppBundleId?.trimmingCharacters(in: .whitespacesAndNewlines)
        let targetAppNS = (normalizedApp?.isEmpty == false) ? PersonalMemoryNamespace.app(normalizedApp!) : nil
        let targetRoleNS = (roleId?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
            ? PersonalMemoryNamespace.role(roleId!)
            : nil

        let onlyProceduralFastPath = (allowedTypes == [.procedural])
        let activeCandidates = onlyProceduralFastPath
            ? fetchActiveProceduralLocked()
            : fetchAllActiveLocked()

        let wantsEpisodic = allowedTypes == nil || allowedTypes?.contains(.episodic) == true
        let allDigests = wantsEpisodic ? fetchAllDigestsLocked() : []

        if activeCandidates.isEmpty && allDigests.isEmpty {
            return PersonalMemoryRecallResult()
        }

        let ftsMemoryIds = onlyProceduralFastPath ? Set<String>() : ftsMatchedMemoryIdsLocked(query: query)
        let ftsDigestIds = wantsEpisodic ? ftsMatchedDigestIdsLocked(query: query) : Set<String>()
        let queryTerms = Self.searchTerms(from: query)

        var proceduralScored: [(item: PersonalMemoryItem, score: Double)] = []
        var semanticScored: [(item: PersonalMemoryItem, score: Double)] = []
        var episodicItemScored: [(item: PersonalMemoryItem, score: Double)] = []

        for item in activeCandidates {
            if let normalizedAllowedNS, !normalizedAllowedNS.contains(item.namespace) {
                continue
            }
            if let allowedTypes, !allowedTypes.contains(item.memoryType) {
                continue
            }

            let isFTS = ftsMemoryIds.contains(item.id)
            let overlap = Self.termOverlapRatio(
                queryTerms: queryTerms,
                candidateText: "\(item.content) \(item.keywords.joined(separator: " "))"
            )
            let ftsScore = (isFTS ? 2.5 : 0.0) + (overlap * 2.0)

            let relatedAppMatch: Bool = {
                guard let app = normalizedApp, !app.isEmpty,
                      let itemApp = item.relatedAppBundleId, !itemApp.isEmpty else { return false }
                return app == itemApp
            }()
            let namespaceAppMatch = (targetAppNS != nil && item.namespace == targetAppNS)
            let namespaceRoleMatch = (targetRoleNS != nil && item.namespace == targetRoleNS)

            let appBoost = (relatedAppMatch || namespaceAppMatch) ? 1.8 : 0.0
            let namespaceBoost: Double = {
                if namespaceRoleMatch { return 1.6 }
                if namespaceAppMatch { return 1.4 }
                if item.namespace == PersonalMemoryNamespace.global { return 0.6 }
                if normalizedAllowedNS == nil && item.namespace.hasPrefix("role:") { return 0.5 }
                return 0.0
            }()

            let daysOld = max(0.0, now.timeIntervalSince(item.updatedAt) / 86_400.0)
            let recencySalience = log(Double(max(1, item.salience)) + 1.0) * exp(-daysOld / 45.0)
            let totalScore = ftsScore + appBoost + namespaceBoost + recencySalience + (item.isPinned ? 1.0 : 0.0)

            switch item.memoryType {
            case .procedural:
                let shouldInclude = item.isCoreMemory
                    || item.namespace.hasPrefix("role:")
                    || onlyProceduralFastPath
                    || ftsScore > 0.0
                    || appBoost > 0.0
                if shouldInclude {
                    proceduralScored.append((item, totalScore))
                }

            case .semantic:
                if item.isCoreMemory || ftsScore > 0.0 || appBoost > 0.0 {
                    semanticScored.append((item, totalScore))
                }

            case .episodic:
                if item.isPinned || ftsScore > 0.0 || appBoost > 0.0 {
                    episodicItemScored.append((item, totalScore))
                }
            }
        }

        let sortScored: ((item: PersonalMemoryItem, score: Double), (item: PersonalMemoryItem, score: Double)) -> Bool = { lhs, rhs in
            if lhs.item.isPinned != rhs.item.isPinned { return lhs.item.isPinned }
            if abs(lhs.score - rhs.score) > 0.001 { return lhs.score > rhs.score }
            return lhs.item.updatedAt > rhs.item.updatedAt
        }

        proceduralScored.sort(by: sortScored)
        semanticScored.sort(by: sortScored)
        episodicItemScored.sort(by: sortScored)

        var digestScored: [(digest: AISessionEpisodicDigest, score: Double)] = []
        if wantsEpisodic {
            for digest in allDigests {
                if let normalizedAllowedNS {
                    let digestAppNS = digest.relatedAppBundleId.map(PersonalMemoryNamespace.app)
                    let matchesGlobal = normalizedAllowedNS.contains(PersonalMemoryNamespace.global)
                    let matchesApp = digestAppNS != nil && normalizedAllowedNS.contains(digestAppNS!)
                    guard matchesGlobal || matchesApp else { continue }
                }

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
                digestScored.append((digest, ftsScore + appBoost + recency))
            }
            digestScored.sort {
                if abs($0.score - $1.score) > 0.001 { return $0.score > $1.score }
                return $0.digest.updatedAt > $1.digest.updatedAt
            }
        }

        var procedural = Array(proceduralScored.prefix(12).map(\.item))
        var semantic = Array(semanticScored.prefix(10).map(\.item))
        var episodicItems = Array(episodicItemScored.prefix(4).map(\.item))
        let digests = Array(digestScored.prefix(4).map(\.digest))

        if markRecalled {
            let ids = (procedural + semantic + episodicItems).map(\.id)
            if !ids.isEmpty {
                markRecalledLocked(ids: ids, at: now)
                let recalledSet = Set(ids)
                for idx in procedural.indices where recalledSet.contains(procedural[idx].id) {
                    procedural[idx].lastRecalledAt = now
                    procedural[idx].recallCount += 1
                }
                for idx in semantic.indices where recalledSet.contains(semantic[idx].id) {
                    semantic[idx].lastRecalledAt = now
                    semantic[idx].recallCount += 1
                }
                for idx in episodicItems.indices where recalledSet.contains(episodicItems[idx].id) {
                    episodicItems[idx].lastRecalledAt = now
                    episodicItems[idx].recallCount += 1
                }
            }
        }

        return PersonalMemoryRecallResult(
            proceduralRules: procedural,
            semanticFacts: semantic,
            episodicItems: episodicItems,
            episodicDigests: digests
        )
    }

    public func recallPromptBlock(
        query: String,
        activeAppBundleId: String? = nil,
        roleId: String? = nil,
        allowedNamespaces: Set<String>? = nil,
        allowedTypes: Set<PersonalMemoryType>? = nil,
        maxChars: Int = 2_400,
        now: Date = Date()
    ) -> String {
        guard maxChars > 0 else { return "" }

        lock.lock()
        defer { lock.unlock() }

        let recalled = recallStructuredLocked(
            query: query,
            activeAppBundleId: activeAppBundleId,
            roleId: roleId,
            allowedNamespaces: allowedNamespaces,
            allowedTypes: allowedTypes,
            markRecalled: false,
            now: now
        )
        if recalled.isEmpty {
            return ""
        }

        var recalledIds: [String] = []
        let formatted = Self.formatTriPartiteMemoryBlock(
            recalled,
            maxChars: maxChars,
            includeTemporalMetadata: true,
            includeAntiHallucinationFooter: true,
            recalledIdsOut: &recalledIds
        )
        if !formatted.isEmpty && !recalledIds.isEmpty {
            markRecalledLocked(ids: recalledIds, at: now)
        }
        return formatted
    }

    /// Deterministic, timestamp-free block of pinned/core `procedural` and `profile` memories
    /// suitable for placement in a KV-cache-stable system prompt prefix.
    public func staticCoreProfileBlock(
        allowedNamespaces: Set<String>? = [PersonalMemoryNamespace.global],
        maxChars: Int = 900
    ) -> String {
        guard maxChars > 0 else { return "" }

        lock.lock()
        defer { lock.unlock() }
        guard db != nil || FileManager.default.fileExists(atPath: databaseURL.path),
              ensureDatabaseOpenLocked() != nil else {
            return ""
        }

        let normalizedAllowedNS = allowedNamespaces.map { Set($0.map(PersonalMemoryNamespace.normalize)) }
        let staticItems = fetchAllActiveLocked()
            .filter { item in
                if let normalizedAllowedNS, !normalizedAllowedNS.contains(item.namespace) {
                    return false
                }
                return Self.isStaticCoreItem(item)
            }
            .sorted { lhs, rhs in
                if lhs.memoryType.deterministicSortRank != rhs.memoryType.deterministicSortRank {
                    return lhs.memoryType.deterministicSortRank < rhs.memoryType.deterministicSortRank
                }
                if lhs.isPinned != rhs.isPinned {
                    return lhs.isPinned && !rhs.isPinned
                }
                if lhs.salience != rhs.salience {
                    return lhs.salience > rhs.salience
                }
                if lhs.namespace != rhs.namespace {
                    return lhs.namespace < rhs.namespace
                }
                if lhs.category.rawValue != rhs.category.rawValue {
                    return lhs.category.rawValue < rhs.category.rawValue
                }
                return lhs.id < rhs.id
            }

        guard !staticItems.isEmpty else { return "" }

        let procedural = staticItems.filter { $0.memoryType == .procedural }
        let semanticProfile = staticItems.filter { $0.memoryType == .semantic }
        let result = PersonalMemoryRecallResult(
            proceduralRules: procedural,
            semanticFacts: semanticProfile,
            episodicItems: [],
            episodicDigests: []
        )
        var unusedIds: [String] = []
        return Self.formatTriPartiteMemoryBlock(
            result,
            envelopeTag: "personal_core_profile",
            maxChars: maxChars,
            includeTemporalMetadata: false,
            includeAntiHallucinationFooter: false,
            recalledIdsOut: &unusedIds
        )
    }

    /// Query-contextual dynamic recall block excluding items already covered by `staticCoreProfileBlock()`,
    /// suitable for injection near the latest turn without invalidating the static system prefix cache.
    public func dynamicRecallBlock(
        query: String,
        activeAppBundleId: String? = nil,
        roleId: String? = nil,
        allowedNamespaces: Set<String>? = nil,
        maxChars: Int = 1_600,
        now: Date = Date()
    ) -> String {
        guard maxChars > 0 else { return "" }

        lock.lock()
        defer { lock.unlock() }

        var recalled = recallStructuredLocked(
            query: query,
            activeAppBundleId: activeAppBundleId,
            roleId: roleId,
            allowedNamespaces: allowedNamespaces,
            allowedTypes: nil,
            markRecalled: false,
            now: now
        )
        recalled.proceduralRules.removeAll {
            $0.namespace == PersonalMemoryNamespace.global && Self.isStaticCoreItem($0)
        }
        recalled.semanticFacts.removeAll {
            $0.namespace == PersonalMemoryNamespace.global && Self.isStaticCoreItem($0)
        }

        if recalled.isEmpty {
            return ""
        }

        var recalledIds: [String] = []
        let formatted = Self.formatTriPartiteMemoryBlock(
            recalled,
            maxChars: maxChars,
            includeTemporalMetadata: true,
            includeAntiHallucinationFooter: true,
            recalledIdsOut: &recalledIds
        )
        if !formatted.isEmpty && !recalledIds.isEmpty {
            markRecalledLocked(ids: recalledIds, at: now)
        }
        return formatted
    }

    public static let antiHallucinationRecallFooter =
        #"NOTE: This is only the auto-recalled subset of memories — NOT your complete memory. If the user asks about something not covered above, do not assume it does not exist; call purah_search_workspace(source: "memory", query: ...) to search deeper."#

    private static func isStaticCoreItem(_ item: PersonalMemoryItem) -> Bool {
        if item.memoryType == .procedural {
            return item.isPinned || item.category == .preference
        }
        if item.memoryType == .semantic {
            return item.category == .profile
        }
        return false
    }

    private static func isoDateStamp(for date: Date) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .current
        let comps = calendar.dateComponents([.year, .month, .day], from: date)
        let y = comps.year ?? 1970
        let m = comps.month ?? 1
        let d = comps.day ?? 1
        return String(format: "%04d-%02d-%02d", y, m, d)
    }

    private static func formatMemoryLine(
        _ item: PersonalMemoryItem,
        includeTemporalMetadata: Bool = false
    ) -> String {
        let prefix = item.namespace == PersonalMemoryNamespace.global
            ? "[\(item.category.rawValue)]"
            : "[\(item.category.rawValue) · \(item.namespace)]"
        guard includeTemporalMetadata else {
            return "- \(prefix) \(item.content)"
        }
        let dateStamp = isoDateStamp(for: item.createdAt)
        if item.durability == .temporary {
            return "- \(prefix) (temporary) (\(dateStamp)) \(item.content)"
        }
        return "- \(prefix) (\(dateStamp)) \(item.content)"
    }

    private static func formatTriPartiteMemoryBlock(
        _ recalled: PersonalMemoryRecallResult,
        envelopeTag: String = "personal_memory",
        maxChars: Int,
        includeTemporalMetadata: Bool = false,
        includeAntiHallucinationFooter: Bool = false,
        recalledIdsOut: inout [String]
    ) -> String {
        let header = "<\(envelopeTag)>\n"
        let noteBlock = includeAntiHallucinationFooter ? "\n\n\(antiHallucinationRecallFooter)" : ""
        let footer = "\(noteBlock)\n</\(envelopeTag)>"
        let budget = max(96, maxChars - header.count - footer.count)
        var used = 0
        var sections: [String] = []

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
                    recalledIdsOut.append(memoryId)
                }
            }
            if !kept.isEmpty {
                sections.append(([heading] + kept).joined(separator: "\n"))
                used += localUsed
            }
        }

        appendSection(
            heading: "Procedural Rules:",
            lines: recalled.proceduralRules.map {
                (formatMemoryLine($0, includeTemporalMetadata: includeTemporalMetadata), $0.id)
            }
        )
        appendSection(
            heading: "Semantic Facts:",
            lines: recalled.semanticFacts.map {
                (formatMemoryLine($0, includeTemporalMetadata: includeTemporalMetadata), $0.id)
            }
        )

        var episodicLines: [(text: String, memoryId: String?)] = recalled.episodicItems.map {
            (formatMemoryLine($0, includeTemporalMetadata: includeTemporalMetadata), $0.id)
        }
        episodicLines.append(contentsOf: recalled.episodicDigests.map {
            ("- [Episode: \($0.title)] \($0.summary)", nil)
        })
        appendSection(
            heading: "Episodic History:",
            lines: episodicLines
        )

        guard !sections.isEmpty else { return "" }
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
                let nsPrefix = item.namespace == PersonalMemoryNamespace.global ? "" : "[\(item.namespace)] "
                lines.append("- \(pinPrefix)\(nsPrefix)\(item.content)")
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
        messages overrideMessages: [AIChatMessage]? = nil,
        digestId: String? = nil,
        updatedAt: Date? = nil
    ) -> AISessionEpisodicDigest? {
        let messages = overrideMessages ?? session.messages
        let substantive = messages.filter {
            !$0.isError && !$0.isChapterBoundary && $0.role != .system && !$0.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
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

        let resolvedTitle: String
        let trimmedSessionTitle = session.title.trimmingCharacters(in: .whitespacesAndNewlines)
        if digestId != nil, !firstUser.isEmpty {
            resolvedTitle = singleLineSnippet(firstUser, maxChars: 36)
        } else if trimmedSessionTitle.isEmpty || trimmedSessionTitle == "New Chat" {
            resolvedTitle = singleLineSnippet(firstUser, maxChars: 36)
        } else {
            resolvedTitle = trimmedSessionTitle
        }

        let keywords = extractKeywords(from: "\(resolvedTitle) \(summary)")
        return AISessionEpisodicDigest(
            id: digestId ?? session.id,
            title: resolvedTitle,
            summary: summary,
            keywords: keywords,
            relatedAppBundleId: nil,
            turnCount: substantive.count,
            createdAt: substantive.first?.timestamp ?? session.createdAt,
            updatedAt: updatedAt ?? substantive.last?.timestamp ?? session.updatedAt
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
               created_at, updated_at, last_recalled_at, namespace, memory_type,
               durability, expires_at, recall_count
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
               created_at, updated_at, last_recalled_at, namespace, memory_type,
               durability, expires_at, recall_count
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

    private func fetchActiveProceduralLocked() -> [PersonalMemoryItem] {
        guard db != nil || FileManager.default.fileExists(atPath: databaseURL.path),
              let db = ensureDatabaseOpenLocked() else {
            return []
        }
        let sql = """
        SELECT id, category, content, keywords_json, related_app_bundle_id, source_session_id,
               is_pinned, salience, status, superseded_by_id, previous_content_snapshot,
               created_at, updated_at, last_recalled_at, namespace, memory_type,
               durability, expires_at, recall_count
        FROM memories
        WHERE status = 'active' AND memory_type = 'procedural'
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
        let normalizedNS = PersonalMemoryNamespace.normalize(item.namespace)

        let sql = """
        INSERT OR REPLACE INTO memories (
            id, category, content, keywords_json, keywords_text,
            namespace, memory_type,
            related_app_bundle_id, source_session_id, is_pinned, salience,
            status, superseded_by_id, previous_content_snapshot,
            created_at, updated_at, last_recalled_at,
            durability, expires_at, recall_count
        ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
        """
        var stmt: OpaquePointer?
        if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt {
            Self.bindText(stmt, index: 1, item.id)
            Self.bindText(stmt, index: 2, item.category.rawValue)
            Self.bindText(stmt, index: 3, item.content)
            Self.bindText(stmt, index: 4, keywordsJSON)
            Self.bindText(stmt, index: 5, searchableTokens)
            Self.bindText(stmt, index: 6, normalizedNS)
            Self.bindText(stmt, index: 7, item.memoryType.rawValue)
            Self.bindOptionalText(stmt, index: 8, item.relatedAppBundleId)
            Self.bindOptionalText(stmt, index: 9, item.sourceSessionId)
            sqlite3_bind_int(stmt, 10, item.isPinned ? 1 : 0)
            sqlite3_bind_int(stmt, 11, Int32(max(1, item.salience)))
            Self.bindText(stmt, index: 12, item.status.rawValue)
            Self.bindOptionalText(stmt, index: 13, item.supersededById)
            Self.bindOptionalText(stmt, index: 14, item.previousContentSnapshot)
            sqlite3_bind_double(stmt, 15, item.createdAt.timeIntervalSince1970)
            sqlite3_bind_double(stmt, 16, item.updatedAt.timeIntervalSince1970)
            if let recalled = item.lastRecalledAt {
                sqlite3_bind_double(stmt, 17, recalled.timeIntervalSince1970)
            } else {
                sqlite3_bind_null(stmt, 17)
            }
            Self.bindText(stmt, index: 18, item.durability.rawValue)
            if let expiresAt = item.expiresAt {
                sqlite3_bind_double(stmt, 19, expiresAt.timeIntervalSince1970)
            } else {
                sqlite3_bind_null(stmt, 19)
            }
            sqlite3_bind_int(stmt, 20, Int32(max(0, item.recallCount)))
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
            let insertFTS = """
            INSERT INTO memories_fts (memory_id, content, keywords_text, category, namespace, memory_type)
            VALUES (?, ?, ?, ?, ?, ?);
            """
            var ftsStmt: OpaquePointer?
            if sqlite3_prepare_v2(db, insertFTS, -1, &ftsStmt, nil) == SQLITE_OK, let ftsStmt {
                Self.bindText(ftsStmt, index: 1, item.id)
                Self.bindText(ftsStmt, index: 2, Self.indexableText(from: item.content))
                Self.bindText(ftsStmt, index: 3, searchableTokens)
                Self.bindText(ftsStmt, index: 4, item.category.rawValue)
                Self.bindText(ftsStmt, index: 5, normalizedNS)
                Self.bindText(ftsStmt, index: 6, item.memoryType.rawValue)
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
        let sql = """
        UPDATE memories
        SET last_recalled_at = ?, recall_count = COALESCE(recall_count, 0) + 1
        WHERE id = ?;
        """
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
        let colCount = sqlite3_column_count(stmt)
        let rawNamespace = colCount > 14 ? columnString(stmt, index: 14) : nil
        let namespace = PersonalMemoryNamespace.normalize(rawNamespace)
        let rawMemoryType = colCount > 15 ? columnString(stmt, index: 15) : nil
        let memoryType = rawMemoryType.flatMap(PersonalMemoryType.init(rawValue:))
            ?? PersonalMemoryType.defaultType(for: category)
        let rawDurability = colCount > 16 ? columnString(stmt, index: 16) : nil
        let durability = rawDurability.flatMap(PersonalMemoryDurability.init(rawValue:)) ?? .permanent
        let expiresAt: Date?
        if colCount > 17 && sqlite3_column_type(stmt, 17) != SQLITE_NULL {
            expiresAt = Date(timeIntervalSince1970: sqlite3_column_double(stmt, 17))
        } else {
            expiresAt = nil
        }
        let recallCount = colCount > 18 ? max(0, Int(sqlite3_column_int(stmt, 18))) : 0

        return PersonalMemoryItem(
            id: id,
            category: category,
            content: content,
            keywords: keywords,
            namespace: namespace,
            memoryType: memoryType,
            relatedAppBundleId: appId,
            sourceSessionId: sessionId,
            isPinned: isPinned,
            salience: salience,
            status: status,
            supersededById: supersededById,
            previousContentSnapshot: previousSnapshot,
            createdAt: createdAt,
            updatedAt: updatedAt,
            lastRecalledAt: lastRecalledAt,
            durability: durability,
            expiresAt: expiresAt,
            recallCount: recallCount
        )
    }

    private static func readArchivedRow(_ stmt: OpaquePointer) -> ArchivedPersonalMemoryItem? {
        guard let id = columnString(stmt, index: 0),
              let originalId = columnString(stmt, index: 1),
              let rawCategory = columnString(stmt, index: 2),
              let content = columnString(stmt, index: 3) else {
            return nil
        }
        let category = PersonalMemoryCategory(rawValue: rawCategory) ?? .project
        let keywordsJSON = columnString(stmt, index: 4) ?? "[]"
        let keywords = decodeStringArray(keywordsJSON)
        let namespace = PersonalMemoryNamespace.normalize(columnString(stmt, index: 5))
        let rawMemoryType = columnString(stmt, index: 6)
        let memoryType = rawMemoryType.flatMap(PersonalMemoryType.init(rawValue:))
            ?? PersonalMemoryType.defaultType(for: category)
        let rawDurability = columnString(stmt, index: 7)
        let durability = rawDurability.flatMap(PersonalMemoryDurability.init(rawValue:)) ?? .permanent
        let salience = max(1, Int(sqlite3_column_int(stmt, 8)))
        let archivedAt = Date(timeIntervalSince1970: sqlite3_column_double(stmt, 9))
        let archivedReason = columnString(stmt, index: 10) ?? ""
        let mergedIntoId = columnString(stmt, index: 11)
        let originalCreatedAt = Date(timeIntervalSince1970: sqlite3_column_double(stmt, 12))
        let originalUpdatedAt = Date(timeIntervalSince1970: sqlite3_column_double(stmt, 13))

        return ArchivedPersonalMemoryItem(
            id: id,
            originalId: originalId,
            category: category,
            content: content,
            keywords: keywords,
            namespace: namespace,
            memoryType: memoryType,
            durability: durability,
            salience: salience,
            archivedAt: archivedAt,
            archivedReason: archivedReason,
            mergedIntoId: mergedIntoId,
            originalCreatedAt: originalCreatedAt,
            originalUpdatedAt: originalUpdatedAt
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
