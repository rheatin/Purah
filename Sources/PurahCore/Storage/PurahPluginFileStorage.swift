// Sources/PurahCore/Storage/PurahPluginFileStorage.swift
import Foundation
import AppKit
import os

/// Standardized isolated disk storage sandbox for Purah plugins.
/// Allocates a dedicated directory in Application Support with separate data and cache subdirectories,
/// disk usage telemetry, and Finder reveal capabilities.
public struct PurahPluginFileStorage: Sendable {
    public let pluginId: String
    public let rootDirectory: URL
    public let dataDirectory: URL
    public let cacheDirectory: URL
    private let _assetsDirectory: URL

    public var baseDirectory: URL { rootDirectory }

    public var assetsDirectory: URL {
        Self.ensureDirectory(_assetsDirectory)
        return _assetsDirectory
    }

    public static let baseApplicationSupportDirectory: URL = {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return appSupport.appendingPathComponent("Purah/Plugins", isDirectory: true)
    }()

    /// Where a test build writes instead of the user's real sandbox.
    ///
    /// Tests construct plugin state with the default argument all over the
    /// suite (`ScopedPluginStorage`, `NotesPluginState()`, …), and each one
    /// creates a directory. Pointing the default at a throwaway tree keeps a
    /// test run from littering `~/Library/Application Support/Purah/Plugins`
    /// with hundreds of `*_test_<uuid>` folders — which it demonstrably did.
    ///
    /// A test may still pass an explicit `customBaseDirectory` to get its own
    /// isolated location; only the default is redirected.
    public static let testBaseDirectory: URL = {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("purah-tests", isDirectory: true)
            .appendingPathComponent("Plugins", isDirectory: true)
    }()

    /// Whether the current process is a test run. Evaluated once per process
    /// so hot paths never bridge `ProcessInfo.processInfo.environment` repeatedly.
    public static let isRunningTests: Bool = {
        NSClassFromString("XCTest") != nil ||
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil ||
        ProcessInfo.processInfo.arguments.contains(where: {
            $0.contains("swiftpm-testing-helper") || $0.contains("xctest")
        })
    }()

    public static func isValidPluginId(_ id: String) -> Bool {
        guard !id.isEmpty,
              id.count <= 64,
              !id.hasPrefix("."),
              !id.contains(".."),
              !id.contains("/") else { return false }
        let allowed = CharacterSet(
            charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789._-"
        )
        return id.unicodeScalars.allSatisfy { allowed.contains($0) }
    }

    /// Ids owned by the built-in pods.
    ///
    /// `isValidPluginId` stays purely lexical because built-in pods pass their
    /// own ids through it. The reserved check belongs at the external entry
    /// points (`PluginDynamicLoader`, `JSPluginLoader`) so an installed dylib
    /// or script package cannot shadow a built-in, inherit its storage
    /// partition, or impersonate it through the host action bridge.
    public static let reservedBuiltInIds: Set<String> = [
        "vitals", "scripts", "terminal", "notes", "shelf",
        "music", "calendar", "todo", "clipboard", "ai"
    ]

    public static func isReservedBuiltInId(_ id: String) -> Bool {
        reservedBuiltInIds.contains(id.lowercased())
    }

    private static let cachedDefaultStorages = OSAllocatedUnfairLock<[String: PurahPluginFileStorage]>(initialState: [:])

    /// Shared default file-storage instance per plugin id so hot render paths
    /// (`PurahPluginContext`, Markdown image resolution) do zero URL, lock, or
    /// directory work after the first lookup.
    public static func cached(pluginId: String) -> PurahPluginFileStorage {
        if let existing = cachedDefaultStorages.withLock({ $0[pluginId] }) {
            return existing
        }
        let created = PurahPluginFileStorage(pluginId: pluginId)
        return cachedDefaultStorages.withLock { cache in
            if let existing = cache[pluginId] {
                return existing
            }
            cache[pluginId] = created
            return created
        }
    }

    public init(pluginId: String, customBaseDirectory: URL? = nil) {
        self.pluginId = pluginId
        let base = customBaseDirectory
            ?? (Self.isRunningTests ? Self.testBaseDirectory : Self.baseApplicationSupportDirectory)
        let root = base.appendingPathComponent(pluginId, isDirectory: true)
        self.rootDirectory = root
        self.dataDirectory = root.appendingPathComponent("data", isDirectory: true)
        self.cacheDirectory = root.appendingPathComponent("cache", isDirectory: true)
        self._assetsDirectory = root.appendingPathComponent("assets", isDirectory: true)

        Self.ensureDirectory(dataDirectory)
        Self.ensureDirectory(cacheDirectory)
    }

    /// Directories already created by this process.
    ///
    /// Every `PurahPluginContext` builds one of these, and a rail render builds
    /// several contexts per pod — so the two `mkdir` calls in `init` ran on
    /// every frame for directories that were made at launch. A profile caught
    /// them as the only syscalls the render loop contributed.
    private static let createdDirectories = OSAllocatedUnfairLock<Set<URL>>(initialState: [])

    private static func ensureDirectory(_ url: URL) {
        guard !createdDirectories.withLock({ $0.contains(url) }) else { return }
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        createdDirectories.withLock { _ = $0.insert(url) }
    }

    /// Recursively computes total disk size of the plugin sandbox directory in bytes.
    public func computeDiskUsageBytes() -> Int64 {
        size(of: rootDirectory)
    }

    /// Bytes held by one directory, recursively. The diagnostics page asks for
    /// `assets/`, `data/` and `cache/` separately, because "this can be cleared
    /// freely" and "this is the person's only copy" must never be shown as one
    /// number.
    public func size(of directory: URL) -> Int64 {
        Self.allocatedSize(of: directory)
    }

    /// Recursively measures what the files actually occupy.
    ///
    /// Logical size is not storage: sparse files and clones can claim gigabytes
    /// while occupying almost nothing. Prefer the allocator's number and only
    /// fall back to the logical size when a file system does not expose it.
    public static func allocatedSize(of directory: URL) -> Int64 {
        let keys: Set<URLResourceKey> = [
            .totalFileAllocatedSizeKey,
            .fileAllocatedSizeKey,
            .fileSizeKey,
            .isDirectoryKey,
        ]
        if let values = try? directory.resourceValues(forKeys: keys),
           values.isDirectory != true,
           let size = values.totalFileAllocatedSize ?? values.fileAllocatedSize ?? values.fileSize {
            return Int64(size)
        }
        guard let enumerator = FileManager.default.enumerator(
            at: directory,
            includingPropertiesForKeys: Array(keys)
        ) else {
            return 0
        }
        var total: Int64 = 0
        // The enumerator already prefetched these values; asking the file system
        // again for each one doubled the syscalls on this path.
        for case let fileURL as URL in enumerator {
            if Task.isCancelled { break }
            guard let values = try? fileURL.resourceValues(forKeys: keys) else { continue }
            if let size = values.totalFileAllocatedSize ?? values.fileAllocatedSize ?? values.fileSize {
                total += Int64(size)
            }
        }
        return total
    }

    public var assetsUsageBytes: Int64 { size(of: assetsDirectory) }
    public var dataUsageBytes: Int64 { size(of: dataDirectory) }
    public var cacheUsageBytes: Int64 { size(of: cacheDirectory) }

    /// Empties `cache/` only. Nothing here is the person's content: it is
    /// regenerable, which is exactly what makes it safe to offer as one click.
    public func clearCache() {
        let fm = FileManager.default
        let contents = (try? fm.contentsOfDirectory(at: cacheDirectory, includingPropertiesForKeys: nil)) ?? []
        for url in contents {
            try? fm.removeItem(at: url)
        }
    }

    /// Empties `data/`. This is the notes, the clipboard history, the stash —
    /// destructive, and never reachable without a confirmation.
    public func clearData() {
        let fm = FileManager.default
        let contents = (try? fm.contentsOfDirectory(at: dataDirectory, includingPropertiesForKeys: nil)) ?? []
        for url in contents {
            try? fm.removeItem(at: url)
        }
    }

    /// Contents of `data/index.json`, or nil when it is missing or unusable.
    ///
    /// The notes and shelf collections both keep their list there; one reader
    /// and one writer mean a change to the file name or encoding cannot land in
    /// only half the app.
    ///
    /// An index that cannot be decoded is renamed out of the way first. Callers
    /// treat `nil` as "nothing saved yet" and write their seed collection on
    /// the next save, so leaving the file in place let one added field — or one
    /// launch of an older build — replace the whole collection with a single
    /// starter document. `PurahDiskRepository` already keeps its index this way.
    public func loadIndex<T: Decodable>(_ type: [T].Type = [T].self) -> [T]? {
        let url = dataDirectory.appendingPathComponent("index.json")
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        guard let data = try? Data(contentsOf: url) else {
            quarantineIndex(url, reason: "could not be read")
            return nil
        }
        do {
            return try JSONDecoder().decode([T].self, from: data)
        } catch {
            quarantineIndex(url, reason: "could not be decoded")
            return nil
        }
    }

    private func quarantineIndex(_ url: URL, reason: String) {
        let stamp = Int(Date().timeIntervalSince1970)
        let backup = url.deletingLastPathComponent().appendingPathComponent("index.corrupt-\(stamp).json")
        guard (try? FileManager.default.moveItem(at: url, to: backup)) != nil else { return }
        DiagnosticLogger.shared.warn(
            "Storage",
            "\(url.lastPathComponent) \(reason); kept as \(backup.lastPathComponent)"
        )
    }

    public func saveIndex<T: Encodable>(_ items: [T]) {
        let url = dataDirectory.appendingPathComponent("index.json")
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted]
        let data: Data
        do {
            data = try encoder.encode(items)
        } catch {
            DiagnosticLogger.shared.warn(
                "Storage",
                "Could not encode \(url.lastPathComponent): \(error.localizedDescription)"
            )
            return
        }
        do {
            try FileManager.default.createDirectory(at: dataDirectory, withIntermediateDirectories: true)
        } catch {
            DiagnosticLogger.shared.warn(
                "Storage",
                "Could not create \(dataDirectory.lastPathComponent): \(error.localizedDescription)"
            )
            return
        }
        do {
            try data.write(to: url, options: .atomic)
        } catch {
            DiagnosticLogger.shared.warn(
                "Storage",
                "Could not write \(url.lastPathComponent): \(error.localizedDescription)"
            )
        }
    }

    /// Human-readable formatted string of the current disk usage.
    public var diskUsageFormatted: String {
        Self.format(computeDiskUsageBytes())
    }

    /// One spelling of a byte count for the whole app: KB below a megabyte,
    /// and never "0 KB" for an empty directory.
    public static func format(_ size: Int64) -> String {
        guard size > 0 else { return "0 KB" }
        let mb = Double(size) / (1024.0 * 1024.0)
        if mb >= 1.0 {
            return String(format: "%.1f MB", mb)
        }
        return "\(max(size / 1024, 1)) KB"
    }

    /// Reveals the plugin sandbox directory in macOS Finder.
    @MainActor
    public func openInFinder() {
        NSWorkspace.shared.selectFile(rootDirectory.path, inFileViewerRootedAtPath: "")
    }

    /// Clears data and cache directories while preserving any specified essential files.
    public func clearAll(excluding: Set<URL> = []) {
        let fm = FileManager.default
        let standardExcluding = Set(excluding.map(\.standardizedFileURL.path))
        let contents = (try? fm.contentsOfDirectory(at: dataDirectory, includingPropertiesForKeys: nil)) ?? []
        for url in contents where !standardExcluding.contains(url.standardizedFileURL.path) {
            try? fm.removeItem(at: url)
        }
        let cacheContents = (try? fm.contentsOfDirectory(at: cacheDirectory, includingPropertiesForKeys: nil)) ?? []
        for url in cacheContents where !standardExcluding.contains(url.standardizedFileURL.path) {
            try? fm.removeItem(at: url)
        }
    }
}
