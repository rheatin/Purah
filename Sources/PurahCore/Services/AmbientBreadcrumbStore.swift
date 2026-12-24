// Sources/PurahCore/Services/AmbientBreadcrumbStore.swift
import Foundation
import Observation

/// Strictly in-memory rolling 30-minute activity breadcrumb trail for the AI Personal Assistant.
///
/// Privacy invariants:
/// - Zero disk writes (`UserDefaults`, files, or SQLite are never touched).
/// - Password managers, authentication vaults, and private/incognito window titles are skipped.
/// - Query parameters and secret-bearing tokens (`token=`, `key=`, `secret=`, `password=`,
///   `code=`, `session=`) are scrubbed before storage.
@Observable
@MainActor
public final class AmbientBreadcrumbStore {
    public static let shared = AmbientBreadcrumbStore()

    public enum Kind: String, Sendable, Codable, Equatable {
        case appSwitch
        case shelfDrop
        case noteTouch
    }

    public struct Entry: Identifiable, Sendable, Equatable {
        public let id: UUID
        public let kind: Kind
        public var timestamp: Date
        public let appName: String
        public let bundleIdentifier: String?
        public let windowTitle: String?
        public let urlString: String?
        public var dwellSeconds: TimeInterval

        public init(
            id: UUID = UUID(),
            kind: Kind,
            timestamp: Date = Date(),
            appName: String,
            bundleIdentifier: String? = nil,
            windowTitle: String? = nil,
            urlString: String? = nil,
            dwellSeconds: TimeInterval = 0
        ) {
            self.id = id
            self.kind = kind
            self.timestamp = timestamp
            self.appName = appName
            self.bundleIdentifier = bundleIdentifier
            self.windowTitle = windowTitle
            self.urlString = urlString
            self.dwellSeconds = max(0, dwellSeconds)
        }
    }

    public let retentionSeconds: TimeInterval
    public let maxEntries: Int

    public private(set) var entries: [Entry] = []

    private static let sensitiveAppMarkers: [String] = [
        "1password",
        "bitwarden",
        "keychain",
        "passwords",
        "keepass",
        "lastpass",
        "dashlane",
        "enpass",
        "protonpass",
        "authy"
    ]

    private static let privateWindowMarkers: [String] = [
        "private browsing",
        "incognito",
        "inprivate",
        "无痕",
        "隐私浏览",
        "私密浏览",
        "無痕",
        "隱私瀏覽",
        "私密瀏覽"
    ]

    private static let secretParamMarkers: [String] = [
        "token=",
        "key=",
        "secret=",
        "password=",
        "code=",
        "session="
    ]

    public init(
        retentionSeconds: TimeInterval = 1_800,
        maxEntries: Int = 60
    ) {
        self.retentionSeconds = max(1, retentionSeconds)
        self.maxEntries = max(1, maxEntries)
    }

    public static func shouldIgnore(
        bundleIdentifier: String?,
        appName: String?,
        windowTitle: String?
    ) -> Bool {
        let bundleLower = (bundleIdentifier ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let appLower = (appName ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if bundleLower.isEmpty && appLower.isEmpty {
            return true
        }

        for marker in sensitiveAppMarkers {
            if bundleLower.contains(marker) || appLower.contains(marker) {
                return true
            }
        }

        if let title = windowTitle?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
           !title.isEmpty {
            for marker in privateWindowMarkers {
                if title.contains(marker) {
                    return true
                }
            }
        }

        return false
    }

    /// Scrubs secret-bearing query strings and tokens from a URL before storing it in memory.
    public static func sanitizeURLString(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let collapsed = collapseSingleLine(raw)
        guard !collapsed.isEmpty else { return nil }

        let lower = collapsed.lowercased()
        let containsSecretMarker = secretParamMarkers.contains { lower.contains($0) }

        if var components = URLComponents(string: collapsed) {
            let queryLower = (components.percentEncodedQuery ?? "").lowercased()
            let fragmentLower = (components.percentEncodedFragment ?? "").lowercased()
            let queryHasSecret = secretParamMarkers.contains { queryLower.contains($0) }
            let fragmentHasSecret = secretParamMarkers.contains { fragmentLower.contains($0) }

            if queryHasSecret || fragmentHasSecret || containsSecretMarker {
                components.query = nil
                components.fragment = nil
                if let stripped = components.string, !stripped.isEmpty {
                    return redactInlineSecrets(in: stripped)
                }
            }
        }

        return redactInlineSecrets(in: collapsed)
    }

    /// Scrubs any inline `token=`, `key=`, `secret=`, `password=`, `code=`, `session=` values from free text.
    public static func sanitizeText(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let collapsed = collapseSingleLine(raw)
        guard !collapsed.isEmpty else { return nil }
        return redactInlineSecrets(in: collapsed)
    }

    public func recordAppSwitch(
        appName: String,
        bundleIdentifier: String?,
        windowTitle: String?,
        urlString: String?,
        now: Date = Date()
    ) {
        guard !Self.shouldIgnore(
            bundleIdentifier: bundleIdentifier,
            appName: appName,
            windowTitle: windowTitle
        ) else {
            return
        }

        let cleanApp = Self.collapseSingleLine(appName)
        guard !cleanApp.isEmpty else { return }
        let cleanBundle = bundleIdentifier.map(Self.collapseSingleLine).flatMap { $0.isEmpty ? nil : $0 }
        let cleanTitle = Self.sanitizeText(windowTitle)
        let cleanURL = Self.sanitizeURLString(urlString)

        pruneExpiredLocked(now: now)

        if let lastIndex = entries.indices.last {
            let delta = max(0, now.timeIntervalSince(entries[lastIndex].timestamp))
            entries[lastIndex].dwellSeconds += delta

            let latest = entries[lastIndex]
            if latest.kind == .appSwitch,
               latest.bundleIdentifier == cleanBundle,
               latest.windowTitle == cleanTitle,
               latest.urlString == cleanURL {
                entries[lastIndex].timestamp = now
                return
            }
        }

        let entry = Entry(
            kind: .appSwitch,
            timestamp: now,
            appName: cleanApp,
            bundleIdentifier: cleanBundle,
            windowTitle: cleanTitle,
            urlString: cleanURL,
            dwellSeconds: 0
        )
        appendCapped(entry)
    }

    public func recordWorkspaceTouch(
        kind: Kind,
        title: String,
        detail: String? = nil,
        now: Date = Date()
    ) {
        let cleanTitle = Self.sanitizeText(title) ?? ""
        guard !cleanTitle.isEmpty else { return }
        let cleanDetail = Self.sanitizeText(detail)

        guard !Self.shouldIgnore(bundleIdentifier: nil, appName: cleanTitle, windowTitle: cleanDetail) else {
            return
        }

        pruneExpiredLocked(now: now)

        if let lastIndex = entries.indices.last {
            let delta = max(0, now.timeIntervalSince(entries[lastIndex].timestamp))
            entries[lastIndex].dwellSeconds += delta

            let latest = entries[lastIndex]
            if latest.kind == kind,
               latest.appName == cleanTitle,
               latest.windowTitle == cleanDetail {
                entries[lastIndex].timestamp = now
                return
            }
        }

        let entry = Entry(
            kind: kind,
            timestamp: now,
            appName: cleanTitle,
            bundleIdentifier: nil,
            windowTitle: cleanDetail,
            urlString: nil,
            dwellSeconds: 0
        )
        appendCapped(entry)
    }

    public func recentEntries(now: Date = Date(), limit: Int = 20) -> [Entry] {
        guard limit > 0 else { return [] }
        let cutoff = now.addingTimeInterval(-retentionSeconds)
        let active = entries.filter { $0.timestamp >= cutoff }
        if active.count <= limit {
            return active
        }
        return Array(active.suffix(limit))
    }

    public func clear() {
        entries.removeAll()
    }

    /// Formats a chronological `<recent_activity_trail>` block for prompt injection.
    /// Returns `""` when there are no active entries within the 30-minute window.
    public func promptBlock(
        now: Date = Date(),
        maxEntries: Int = 15,
        maxChars: Int = 1_600
    ) -> String {
        let active = recentEntries(now: now, limit: maxEntries)
        guard !active.isEmpty else { return "" }

        let header = "<recent_activity_trail>"
        let footer = "</recent_activity_trail>"
        let formattedLines = active.map { Self.formatLine(for: $0) }

        // Keep newest lines first when enforcing maxChars so the most recent activity survives.
        let overhead = header.count + footer.count + 2
        let budget = max(maxChars, overhead + 20)
        var selectedReversed: [String] = []
        var usedChars = overhead

        for line in formattedLines.reversed() {
            let lineCost = line.count + 1
            if usedChars + lineCost <= budget {
                selectedReversed.append(line)
                usedChars += lineCost
            } else if selectedReversed.isEmpty {
                let remaining = max(16, budget - overhead - 2)
                selectedReversed.append(String(line.prefix(remaining)) + "…")
                break
            } else {
                break
            }
        }

        let body = selectedReversed.reversed().joined(separator: "\n")
        return "\(header)\n\(body)\n\(footer)"
    }

    // MARK: - Helpers

    private func pruneExpiredLocked(now: Date) {
        let cutoff = now.addingTimeInterval(-retentionSeconds)
        entries.removeAll { $0.timestamp < cutoff }
    }

    private func appendCapped(_ entry: Entry) {
        entries.append(entry)
        if entries.count > maxEntries {
            entries.removeFirst(entries.count - maxEntries)
        }
    }

    private static func formatLine(for entry: Entry) -> String {
        let timeStr = formatClockTime(entry.timestamp)
        var parts: [String] = []

        switch entry.kind {
        case .appSwitch:
            if let title = entry.windowTitle, !title.isEmpty, title.caseInsensitiveCompare(entry.appName) != .orderedSame {
                parts.append("\(entry.appName) · \(clipped(title, limit: 80))")
            } else {
                parts.append(entry.appName)
            }
        case .shelfDrop:
            if let detail = entry.windowTitle, !detail.isEmpty {
                parts.append("Shelf drop: \(entry.appName) (\(clipped(detail, limit: 60)))")
            } else {
                parts.append("Shelf drop: \(entry.appName)")
            }
        case .noteTouch:
            if let detail = entry.windowTitle, !detail.isEmpty {
                parts.append("Note touch: \(entry.appName) — \(clipped(detail, limit: 60))")
            } else {
                parts.append("Note touch: \(entry.appName)")
            }
        }

        if let url = entry.urlString, !url.isEmpty {
            parts.append("[\(clipped(url, limit: 90))]")
        }

        let dwell = Int(entry.dwellSeconds.rounded())
        if dwell > 0 {
            parts.append("(\(formatDuration(dwell)))")
        }

        return "- [\(timeStr)] \(parts.joined(separator: " "))"
    }

    private static func formatClockTime(_ date: Date) -> String {
        var rawTime = time_t(date.timeIntervalSince1970)
        var localTime = tm()
        localtime_r(&rawTime, &localTime)
        return String(format: "%02d:%02d", Int(localTime.tm_hour), Int(localTime.tm_min))
    }

    private static func formatDuration(_ seconds: Int) -> String {
        if seconds >= 60 {
            let mins = seconds / 60
            let rem = seconds % 60
            return rem > 0 ? "\(mins)m\(rem)s" : "\(mins)m"
        }
        return "\(seconds)s"
    }

    private static func clipped(_ text: String, limit: Int) -> String {
        if text.count <= limit { return text }
        return String(text.prefix(max(1, limit - 1))) + "…"
    }

    private static func collapseSingleLine(_ raw: String) -> String {
        raw.components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    private static func redactInlineSecrets(in text: String) -> String {
        guard let regex = try? NSRegularExpression(
            pattern: #"(?i)\b(token|key|secret|password|code|session)=([^\s&;#]+)"#,
            options: []
        ) else {
            return text
        }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return regex.stringByReplacingMatches(
            in: text,
            options: [],
            range: range,
            withTemplate: "$1=[REDACTED]"
        )
    }
}
