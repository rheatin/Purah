// Sources/PurahCore/Plugins/PluginDiagnosticConsole.swift
import Foundation
import Observation

/// Severity level for per-plugin developer console events.
public enum PluginDiagnosticLevel: String, Codable, Sendable, CaseIterable, Equatable, Comparable {
    case debug = "DEBUG"
    case info = "INFO"
    case warning = "WARN"
    case error = "ERROR"

    private var rank: Int {
        switch self {
        case .debug: return 0
        case .info: return 1
        case .warning: return 2
        case .error: return 3
        }
    }

    public static func < (lhs: PluginDiagnosticLevel, rhs: PluginDiagnosticLevel) -> Bool {
        lhs.rank < rhs.rank
    }
}

/// Structured diagnostic event captured for a specific plugin ID.
public struct PluginDiagnosticEvent: Identifiable, Codable, Sendable, Equatable {
    public let id: UUID
    public let timestamp: Date
    public let pluginId: String
    public let level: PluginDiagnosticLevel
    public let source: String
    public let message: String

    public init(
        id: UUID = UUID(),
        timestamp: Date = Date(),
        pluginId: String,
        level: PluginDiagnosticLevel,
        source: String,
        message: String
    ) {
        self.id = id
        self.timestamp = timestamp
        self.pluginId = pluginId
        self.level = level
        self.source = source
        self.message = message
    }
}

/// Thread-safe, bounded per-plugin ring buffer for plugin runtime, ABI decode,
/// host-bridge, and isolated-host diagnostics.
///
/// Each `pluginId` owns an independent ring buffer capped at `maxEventsPerPlugin`
/// so a noisy plugin can never evict diagnostics belonging to other plugins or
/// grow memory unboundedly.
@Observable
public final class PluginDiagnosticConsole: @unchecked Sendable {
    public static let shared = PluginDiagnosticConsole()

    /// Default per-plugin ring buffer capacity.
    public static let defaultMaxEventsPerPlugin: Int = 200

    public let maxEventsPerPlugin: Int

    /// Monotonic revision bumped on the main actor whenever events are recorded
    /// or cleared so SwiftUI developer console views refresh reactively.
    @MainActor
    public private(set) var revision: UInt64 = 0

    @ObservationIgnored
    private let lock = NSLock()
    @ObservationIgnored
    private var buckets: [String: [StoredEvent]] = [:]
    @ObservationIgnored
    private var nextSequence: UInt64 = 0

    private struct StoredEvent {
        let sequence: UInt64
        let event: PluginDiagnosticEvent
    }

    public init(maxEventsPerPlugin: Int = PluginDiagnosticConsole.defaultMaxEventsPerPlugin) {
        self.maxEventsPerPlugin = max(1, maxEventsPerPlugin)
    }

    /// Records a structured event for `pluginId`, evicting the oldest event in
    /// that plugin's bucket once `maxEventsPerPlugin` is exceeded.
    public func record(
        pluginId: String,
        level: PluginDiagnosticLevel,
        source: String,
        message: String,
        timestamp: Date = Date()
    ) {
        let normalizedId = pluginId.trimmingCharacters(in: .whitespacesAndNewlines)
        let bucketKey = normalizedId.isEmpty ? "unknown" : normalizedId
        let normalizedSource = source.trimmingCharacters(in: .whitespacesAndNewlines)
        let event = PluginDiagnosticEvent(
            timestamp: timestamp,
            pluginId: bucketKey,
            level: level,
            source: normalizedSource.isEmpty ? "runtime" : normalizedSource,
            message: message
        )

        lock.lock()
        nextSequence &+= 1
        let seq = nextSequence
        var list = buckets[bucketKey] ?? []
        list.append(StoredEvent(sequence: seq, event: event))
        if list.count > maxEventsPerPlugin {
            list.removeFirst(list.count - maxEventsPerPlugin)
        }
        buckets[bucketKey] = list
        lock.unlock()

        notifyRevisionChanged()
    }

    /// Returns recorded events ordered newest-first, optionally filtered by
    /// `pluginId`, `minimumLevel`, `searchQuery`, and `limit`.
    public func events(
        for pluginId: String? = nil,
        minimumLevel: PluginDiagnosticLevel? = nil,
        searchQuery: String? = nil,
        limit: Int? = nil
    ) -> [PluginDiagnosticEvent] {
        let trimmedPluginId = pluginId?.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedQuery = searchQuery?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        lock.lock()
        var collected: [StoredEvent]
        if let key = trimmedPluginId, !key.isEmpty {
            collected = buckets[key] ?? []
        } else {
            collected = buckets.values.flatMap { $0 }
        }
        lock.unlock()

        collected.sort { lhs, rhs in
            if lhs.event.timestamp != rhs.event.timestamp {
                return lhs.event.timestamp > rhs.event.timestamp
            }
            return lhs.sequence > rhs.sequence
        }

        var filtered = collected.map(\.event)
        if let minimumLevel {
            filtered = filtered.filter { $0.level >= minimumLevel }
        }
        if !trimmedQuery.isEmpty {
            filtered = filtered.filter { event in
                event.pluginId.localizedCaseInsensitiveContains(trimmedQuery)
                    || event.source.localizedCaseInsensitiveContains(trimmedQuery)
                    || event.message.localizedCaseInsensitiveContains(trimmedQuery)
                    || event.level.rawValue.localizedCaseInsensitiveContains(trimmedQuery)
            }
        }
        if let limit, limit >= 0, filtered.count > limit {
            return Array(filtered.prefix(limit))
        }
        return filtered
    }

    /// Sorted list of plugin IDs that currently have at least one recorded event.
    public func trackedPluginIds() -> [String] {
        lock.lock()
        let ids = buckets.compactMap { key, value in
            value.isEmpty ? nil : key
        }.sorted()
        lock.unlock()
        return ids
    }

    /// Returns the total event count for a single plugin (or across all plugins when `nil`).
    public func eventCount(for pluginId: String? = nil) -> Int {
        let trimmed = pluginId?.trimmingCharacters(in: .whitespacesAndNewlines)
        lock.lock()
        defer { lock.unlock() }
        if let key = trimmed, !key.isEmpty {
            return buckets[key]?.count ?? 0
        }
        return buckets.values.reduce(0) { $0 + $1.count }
    }

    /// Clears all buffered events for a single `pluginId`.
    public func clear(pluginId: String) {
        let key = pluginId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return }
        lock.lock()
        let removed = buckets.removeValue(forKey: key) != nil
        lock.unlock()
        if removed {
            notifyRevisionChanged()
        }
    }

    /// Clears all buffered events across all plugins.
    public func clearAll() {
        lock.lock()
        let hadEntries = !buckets.isEmpty
        buckets.removeAll()
        lock.unlock()
        if hadEntries {
            notifyRevisionChanged()
        }
    }

    /// Formats filtered console events into plain-text lines suitable for copying.
    public func formattedLogText(
        for pluginId: String? = nil,
        minimumLevel: PluginDiagnosticLevel? = nil,
        searchQuery: String? = nil
    ) -> String {
        let list = events(
            for: pluginId,
            minimumLevel: minimumLevel,
            searchQuery: searchQuery
        )
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return list.map { event in
            "[\(formatter.string(from: event.timestamp))] [\(event.level.rawValue)] [\(event.pluginId)] (\(event.source)) \(event.message)"
        }.joined(separator: "\n")
    }

    private func notifyRevisionChanged() {
        if Thread.isMainThread {
            MainActor.assumeIsolated {
                self.revision &+= 1
            }
        } else {
            Task { @MainActor [weak self] in
                self?.revision &+= 1
            }
        }
    }
}
