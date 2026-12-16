import Foundation

public final class AISessionTranscriptStore: Sendable {
    public let directoryURL: URL

    public init(directoryURL: URL) {
        let resolved = Self.isolatedDirectoryIfNeeded(directoryURL)
        self.directoryURL = resolved
        try? FileManager.default.createDirectory(at: resolved, withIntermediateDirectories: true)
    }

    public convenience init(fileStorage: PurahPluginFileStorage) {
        self.init(directoryURL: fileStorage.dataDirectory.appendingPathComponent("transcripts", isDirectory: true))
    }

    public convenience init() {
        if Self.isRunningInTests {
            let isolated = FileManager.default.temporaryDirectory
                .appendingPathComponent("purah-tests", isDirectory: true)
                .appendingPathComponent("SessionTranscripts", isDirectory: true)
                .appendingPathComponent(UUID().uuidString, isDirectory: true)
            self.init(directoryURL: isolated)
        } else {
            self.init(fileStorage: PurahPluginFileStorage(pluginId: "ai"))
        }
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
                .appendingPathComponent("SessionTranscripts", isDirectory: true)
                .appendingPathComponent(UUID().uuidString, isDirectory: true)
        }
        return url
    }

    public static func safeFileComponent(for sessionId: String) -> String {
        let allowed = CharacterSet(
            charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789._-"
        )
        let sanitized = String(sessionId.unicodeScalars.map { allowed.contains($0) ? Character($0) : "_" })
        let trimmed = sanitized.trimmingCharacters(in: CharacterSet(charactersIn: "."))
        return trimmed.isEmpty ? "session" : String(trimmed.prefix(120))
    }

    public func transcriptURL(for sessionId: String) -> URL {
        let filename = "\(Self.safeFileComponent(for: sessionId)).json"
        return directoryURL.appendingPathComponent(filename, isDirectory: false)
    }

    public func hasTranscript(sessionId: String) -> Bool {
        FileManager.default.fileExists(atPath: transcriptURL(for: sessionId).path)
    }

    public func saveMessages(_ messages: [AIChatMessage], sessionId: String) {
        let url = transcriptURL(for: sessionId)
        if messages.isEmpty {
            if FileManager.default.fileExists(atPath: url.path) {
                try? FileManager.default.removeItem(at: url)
            }
            return
        }
        try? FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
        guard let data = try? JSONEncoder().encode(messages) else { return }
        do {
            try data.write(to: url, options: .atomic)
        } catch {
            DiagnosticLogger.shared.warn("Storage", "Could not persist session transcript \(url.lastPathComponent): \(error.localizedDescription)")
        }
    }

    public func loadMessages(sessionId: String) -> [AIChatMessage]? {
        let url = transcriptURL(for: sessionId)
        guard FileManager.default.fileExists(atPath: url.path),
              let data = try? Data(contentsOf: url) else {
            return nil
        }
        return try? JSONDecoder().decode([AIChatMessage].self, from: data)
    }

    public func deleteTranscript(sessionId: String) {
        let url = transcriptURL(for: sessionId)
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        try? FileManager.default.removeItem(at: url)
    }

    public func clearAll(keepingSessionIds: Set<String> = []) {
        let keptFilenames = Set(keepingSessionIds.map { "\(Self.safeFileComponent(for: $0)).json" })
        let urls = (try? FileManager.default.contentsOfDirectory(
            at: directoryURL,
            includingPropertiesForKeys: nil
        )) ?? []
        for url in urls where url.pathExtension == "json" && !keptFilenames.contains(url.lastPathComponent) {
            try? FileManager.default.removeItem(at: url)
        }
    }

    public func transcriptContains(sessionId: String, query: String) -> Bool {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let messages = loadMessages(sessionId: sessionId) else {
            return false
        }
        return messages.contains { $0.content.localizedCaseInsensitiveContains(trimmed) }
    }
}
