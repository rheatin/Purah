// Sources/PurahCore/Services/SystemClipboardSyncService.swift
import AppKit
import Foundation
import Observation
import ImageIO
import CryptoKit

private final class ClipboardPersistenceState: @unchecked Sendable {
    private let lock = NSLock()
    private var latestGeneration: UInt64 = 0
    private var assetWriteGeneration: UInt64 = 0
    private var latestAssetWriteGeneration: [String: UInt64] = [:]
    private var retiredTextAssets: Set<String> = []
    private var unflushedAssetBytes: [String: Int] = [:]

    func nextGeneration() -> UInt64 {
        lock.lock()
        defer { lock.unlock() }
        latestGeneration &+= 1
        return latestGeneration
    }

    func isCurrentGeneration(_ generation: UInt64) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return latestGeneration == generation
    }

    /// Un-retires `assetName`, assigns a monotonic generation tag, and atomically records
    /// its unflushed byte count before queuing the background write.
    func beginAssetWrite(assetName: String, byteCount: Int) -> UInt64 {
        lock.lock()
        defer { lock.unlock() }
        retiredTextAssets.remove(assetName)
        assetWriteGeneration &+= 1
        latestAssetWriteGeneration[assetName] = assetWriteGeneration
        unflushedAssetBytes[assetName] = byteCount
        return assetWriteGeneration
    }

    func markRetired(_ assetName: String) {
        lock.lock()
        defer { lock.unlock() }
        retiredTextAssets.insert(assetName)
        unflushedAssetBytes.removeValue(forKey: assetName)
    }

    func isAssetWriteActive(assetName: String, generation: UInt64) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return !retiredTextAssets.contains(assetName) && latestAssetWriteGeneration[assetName] == generation
    }

    func clearUnflushedAssetBytesIfGeneration(assetName: String, generation: UInt64) {
        lock.lock()
        defer { lock.unlock() }
        if latestAssetWriteGeneration[assetName] == generation {
            unflushedAssetBytes.removeValue(forKey: assetName)
        }
    }

    /// Atomically commits a staged asset move into `assets/` and removes `unflushedAssetBytes[assetName]`
    /// under the same lock used by `measureStorageBytes`, preventing any 0x or 2x TOCTOU window.
    func commitStagedAssetIfActive(
        assetName: String,
        generation: UInt64,
        commit: () throws -> Void
    ) throws -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !retiredTextAssets.contains(assetName),
              latestAssetWriteGeneration[assetName] == generation else {
            return false
        }
        try commit()
        unflushedAssetBytes.removeValue(forKey: assetName)
        return true
    }

    func measureStorageBytes(directoryMeasure: () -> Int64) -> Int64 {
        lock.lock()
        defer { lock.unlock() }
        let onDisk = directoryMeasure()
        let unflushed = unflushedAssetBytes.values.reduce(Int64(0)) { $0 + Int64($1) }
        return onDisk + unflushed
    }

    func totalUnflushedAssetBytes() -> Int64 {
        lock.lock()
        defer { lock.unlock() }
        return unflushedAssetBytes.values.reduce(Int64(0)) { $0 + Int64($1) }
    }
}

@Observable
@MainActor
public final class SystemClipboardSyncService {
    /// Text clips larger than 32 KB UTF-8 are spilled out of `metadata/index.json`
    /// into `Clipboard/assets/text_<id>.txt` while keeping an 8 KB inline preview.
    public nonisolated static let largeTextInlineByteLimit = 32_768
    public nonisolated static let inlinePreviewByteLimit = 8_192

    public static let shared: SystemClipboardSyncService = {
        // This singleton owns the person's real index. A test that mounts the
        // clipboard plugin (or calls `clearAll`) would otherwise delete their
        // history — images included — and the watcher's first tick would save
        // whatever happened to be on their pasteboard. Tests get a throwaway
        // directory; `createIsolatedTestService()` is still the way to get one
        // that a test can name itself.
        if NSClassFromString("XCTestCase") != nil {
            return SystemClipboardSyncService(
                storageDirectory: FileManager.default.temporaryDirectory
                    .appendingPathComponent("purah_clipboard_testdomain_\(UUID().uuidString)", isDirectory: true)
            )
        }
        return SystemClipboardSyncService()
    }()

    @ObservationIgnored private var _historyLoaded: Bool = false
    @ObservationIgnored private var _loadStarted: Bool = false
    private var _history: [ClipboardItem] = []

    public var history: [ClipboardItem] {
        get {
            loadFromDiskIfNeeded()
            return _history
        }
        set {
            _historyLoaded = true
            _history = newValue
        }
    }

    public private(set) var isListening: Bool = false
    public var onItemAdded: ((ClipboardItem) -> Void)?
    public var onQuotaWarning: ((String) -> Void)?

    /// Fired once the on-disk history has actually landed in `_history`.
    ///
    /// The load is asynchronous, so the first read returns an empty list and
    /// the real one arrives a moment later. Anything that snapshotted that
    /// first read — the drawer's `items`, for instance — never learned about
    /// the second one, which is why a fresh launch showed an empty Clipboard
    /// until the next copy fired `onItemAdded`.
    public var onHistoryLoaded: (() -> Void)?

    public var retentionPeriod: ClipboardRetentionPeriod = .sevenDays
    public var diskQuota: ClipboardDiskQuota = .mb500
    public var autoPruneOnQuota: Bool = true
    /// Opt-in privacy filter (default OFF so normal password copies stay in history
    /// unless the user explicitly enables exclusion).
    public var excludePasswordManagers: Bool = false
    /// Temporarily pauses recording new pasteboard changes without clearing history.
    public var isPaused: Bool = false

    /// Common password-manager bundle identifiers skipped when `excludePasswordManagers` is enabled.
    public nonisolated static let passwordManagerBundleIdentifiers: Set<String> = [
        "com.apple.Passwords",
        "com.1password.1password",
        "com.agilebits.onepassword7",
        "com.bitwarden.desktop",
        "org.keepassxc.keepassxc",
        "com.apple.keychainaccess"
    ]

    /// Pasteboard type identifiers skipped when `excludePasswordManagers` is enabled.
    public nonisolated static let passwordManagerPasteboardTypeIdentifiers: Set<String> = [
        "org.nspasteboard.TransientType",
        "org.nspasteboard.ConcealedType",
        "org.nspasteboard.AutoGeneratedType",
        "com.agilebits.onepassword",
        "de.plessmann.macpass",
        "com.lastpass.LastPass"
    ]

    /// Injectable frontmost-application probe so unit tests can simulate copies from
    /// password managers without launching external apps.
    @ObservationIgnored public var frontmostBundleIdentifierProvider: @MainActor () -> String? = {
        NSWorkspace.shared.frontmostApplication?.bundleIdentifier
    }

    @ObservationIgnored private var pollTask: Task<Void, Never>?
    @ObservationIgnored private var lastChangeCount: Int = -1
    @ObservationIgnored private let saveQueue = DispatchQueue(label: "com.purah.clipboard.persistence", qos: .utility)
    @ObservationIgnored private let persistenceState = ClipboardPersistenceState()
    /// Holds full text for large items whose `assets/text_<id>.txt` spill write is still in flight
    /// on `saveQueue` (or failed to persist), tagged with its write generation so stale completions
    /// never evict a newer write and `fullText(for:)` returns 100% of the payload with zero data loss.
    @ObservationIgnored private var pendingTextAssets: [String: (generation: UInt64, text: String)] = [:]

    // Dedicated Permanent Storage: ~/Library/Application Support/Purah/Clipboard/
    @ObservationIgnored public static let defaultStorageDirectory: URL = {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return appSupport.appendingPathComponent("Purah/Clipboard", isDirectory: true)
    }()

    @ObservationIgnored public let storageDirectory: URL

    public static var storageDirectory: URL {
        shared.storageDirectory
    }

    @ObservationIgnored private var imagesDirectory: URL {
        storageDirectory.appendingPathComponent("images", isDirectory: true)
    }

    @ObservationIgnored private var thumbnailsDirectory: URL {
        storageDirectory.appendingPathComponent("thumbnails", isDirectory: true)
    }

    @ObservationIgnored private var assetsDirectory: URL {
        storageDirectory.appendingPathComponent("assets", isDirectory: true)
    }

    @ObservationIgnored private var metadataURL: URL {
        storageDirectory.appendingPathComponent("metadata/index.json")
    }

    public init(storageDirectory: URL? = nil) {
        let baseDir = storageDirectory ?? Self.defaultStorageDirectory
        self.storageDirectory = baseDir
        Self.ensureDirectories(at: baseDir)

        self.lastChangeCount = NSPasteboard.general.changeCount
        // Lazy loading: disk history is loaded on-demand when history is accessed
    }

    /// Factory method for isolated unit testing without touching user's real clipboard storage
    public static func createIsolatedTestService() -> (service: SystemClipboardSyncService, cleanup: () -> Void) {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("purah_clipboard_test_\(UUID().uuidString)", isDirectory: true)
        let service = SystemClipboardSyncService(storageDirectory: tempDir)
        let cleanup: () -> Void = {
            _ = try? FileManager.default.removeItem(at: tempDir)
        }
        return (service: service, cleanup: cleanup)
    }

    // MARK: - Disk Persistence & Memory Paging
    public func loadFromDiskIfNeeded() {
        // `_historyLoaded` is set by `apply`, not here: marking the load done
        // before the decode lands left `history` empty for a moment, and a copy
        // arriving in that window saved a one-item index over the real one.
        guard !_historyLoaded, !_loadStarted else { return }
        _loadStarted = true
        // First access happens while the drawer is drawing its first frame;
        // decoding the whole history there was a visible hitch. Read and decode
        // strictly read-only off-main, then publish and migrate on @MainActor.
        let url = metadataURL
        Task.detached(priority: .userInitiated) { [weak self] in
            let outcome = Self.readHistory(at: url)
            await self?.applyLoadedHistory(outcome)
        }
    }

    public func loadFromDisk() {
        applyLoadedHistory(Self.readHistory(at: metadataURL))
    }

    /// Mutators run on a list that may still be on its way in from disk. Acting
    /// on the empty placeholder either does nothing (`deleteItem`) or writes
    /// `[]` over the real history (`clearAll` sets `history`, which marks the
    /// load done and lets the next save persist an empty index).
    private func ensureLoaded() {
        if !_historyLoaded { loadFromDisk() }
    }

    nonisolated private static func sanitizedTextAssetFileName(for itemId: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
        let cleaned = String(itemId.unicodeScalars.filter { allowed.contains($0) })
        let base = cleaned.isEmpty ? UUID().uuidString : String(cleaned.prefix(64))
        return "text_\(base).txt"
    }

    nonisolated private static func ensureDirectories(at baseDir: URL) {
        let dirs = [
            baseDir.appendingPathComponent("images", isDirectory: true),
            baseDir.appendingPathComponent("thumbnails", isDirectory: true),
            baseDir.appendingPathComponent("assets", isDirectory: true),
            baseDir.appendingPathComponent("metadata", isDirectory: true)
        ]
        for directory in dirs {
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }
    }

    nonisolated private static func readHistory(
        at url: URL
    ) -> (items: [ClipboardItem]?, isUnreadable: Bool) {
        guard FileManager.default.fileExists(atPath: url.path) else { return (nil, false) }
        guard let data = try? Data(contentsOf: url) else {
            // Present but unreadable is not "empty": treating it as empty let
            // the next save replace a good history with one new clip.
            return (nil, true)
        }
        guard let items = try? JSONDecoder().decode([ClipboardItem].self, from: data) else {
            return (nil, true)
        }
        return (items, false)
    }

    private func applyLoadedHistory(_ outcome: (items: [ClipboardItem]?, isUnreadable: Bool)) {
        // The launch read runs off-main, and a synchronous read (a copy arriving
        // before it lands) or a mutation can finish first. The first answer
        // wins: a later snapshot is at best the same file, and at worst an
        // older one that drops the item copied in between.
        guard !_historyLoaded else { return }
        _historyLoaded = true
        guard !outcome.isUnreadable else {
            // Keep the unreadable file instead of letting the next save write
            // an empty history over it: one added field, or one launch of an
            // older build, must not cost the user their whole clipboard.
            let backup = metadataURL
                .deletingLastPathComponent()
                .appendingPathComponent("metadata.corrupt-\(Int(Date().timeIntervalSince1970)).json")
            try? FileManager.default.moveItem(at: metadataURL, to: backup)
            DiagnosticLogger.shared.warn(
                "Clipboard",
                "Clipboard history could not be decoded; kept as \(backup.lastPathComponent)"
            )
            return
        }
        guard let rawItems = outcome.items else { return }

        // Self-healing startup migration on @MainActor (guarded by `_historyLoaded`):
        // spill any legacy inline mega-text items (> 32 KB) out of metadata/index.json
        // into assets/text_<id>.txt with an 8 KB inline preview and full-content SHA-256.
        var didMigrate = false
        var migratedItems = rawItems
        for idx in migratedItems.indices {
            let item = migratedItems[idx]
            if item.textAssetFileName == nil,
               case .text(let fullText) = item.type,
               fullText.utf8.count > Self.largeTextInlineByteLimit {
                migratedItems[idx] = spillLargeTextIfNeeded(item)
                didMigrate = true
            }
        }

        self._history = migratedItems.filter(\.isFavorite) + migratedItems.filter { !$0.isFavorite }
        if didMigrate {
            saveToDisk()
        }
        onHistoryLoaded?()
    }

    /// The Storage Inspector can empty `images/`, `thumbnails/`, `assets/` and
    /// `metadata/` while the app is running. Creating them only in `init` left
    /// every later write failing silently: the clip looked saved in memory and
    /// was gone at quit. Called at each write; `createDirectory` is idempotent.
    private func ensureStorageDirectories() {
        Self.ensureDirectories(at: storageDirectory)
    }

    private func saveToDisk() {
        // Writing before the base is loaded would persist a partial list.
        guard _historyLoaded else { return }
        let snapshot = _history
        let baseDir = storageDirectory
        let metaURL = metadataURL
        let state = persistenceState
        let generation = state.nextGeneration()
        saveQueue.async {
            guard state.isCurrentGeneration(generation) else { return }
            Self.ensureDirectories(at: baseDir)
            // No `.prettyPrinted`: this is machine state, and indentation roughly
            // doubles every write and every later parse.
            if let data = try? JSONEncoder().encode(snapshot) {
                guard state.isCurrentGeneration(generation) else { return }
                try? data.write(to: metaURL, options: .atomic)
            }
        }
    }

    /// Synchronously drains all queued background text-asset writes and `metadata/index.json` saves.
    /// Used by tests and app termination for deterministic persistence.
    public func flushPendingSave() {
        saveQueue.sync {}
    }

    /// Resolves the full text of a clipboard item, transparently loading spilled payloads
    /// from `Clipboard/assets/<textAssetFileName>` (or an in-flight spill buffer) with zero data loss.
    public func fullText(for item: ClipboardItem) -> String? {
        if let assetName = item.textAssetFileName,
           !assetName.isEmpty,
           !assetName.contains("/"),
           !assetName.contains("..") {
            if let pending = pendingTextAssets[assetName] {
                return pending.text
            }
            let url = assetsDirectory.appendingPathComponent(assetName)
            if let full = try? String(contentsOf: url, encoding: .utf8) {
                return full
            }
        }
        if case .text(let inlineText) = item.type {
            return inlineText
        }
        return nil
    }

    public var diskUsageFormatted: String {
        let size = persistenceState.measureStorageBytes {
            computeDirectorySize(url: storageDirectory, excludingPrefix: ".staging_")
        }
        let mb = Double(size) / (1024.0 * 1024.0)
        if mb >= 1.0 {
            return String(format: "%.1f MB (%d items)", mb, history.count)
        } else {
            let kb = max(size / 1024, 1)
            return "\(kb) KB (\(history.count) items)"
        }
    }

    private func computeDirectorySize(url: URL, excludingPrefix: String? = nil) -> Int64 {
        guard let enumerator = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.fileSizeKey]) else { return 0 }
        var total: Int64 = 0
        for case let fileURL as URL in enumerator {
            if let excludingPrefix, fileURL.lastPathComponent.hasPrefix(excludingPrefix) {
                continue
            }
            if let attrs = try? FileManager.default.attributesOfItem(atPath: fileURL.path),
               let size = attrs[.size] as? Int64 {
                total += size
            }
        }
        return total
    }

    // MARK: - Monitoring Lifecycle
    public func startListening() {
        guard !isListening else { return }
        isListening = true
        lastChangeCount = NSPasteboard.general.changeCount

        pollTask?.cancel()
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 500_000_000)
                guard let self = self, self.isListening else { break }
                self.checkPasteboard()
            }
        }
    }

    public func stopListening() {
        isListening = false
        pollTask?.cancel()
        pollTask = nil
    }

    public func setPaused(_ paused: Bool, pasteboard: NSPasteboard = .general) {
        isPaused = paused
        lastChangeCount = pasteboard.changeCount
    }

    public func syncChangeCount(with pasteboard: NSPasteboard = .general) {
        lastChangeCount = pasteboard.changeCount
    }

    public func shouldIgnorePasteboard(
        types: [NSPasteboard.PasteboardType],
        frontmostBundleIdentifier: String?
    ) -> Bool {
        guard excludePasswordManagers else { return false }
        if types.contains(where: { Self.passwordManagerPasteboardTypeIdentifiers.contains($0.rawValue) }) {
            return true
        }
        if let bundleId = frontmostBundleIdentifier,
           Self.passwordManagerBundleIdentifiers.contains(bundleId) {
            return true
        }
        return false
    }

    public func checkPasteboard(_ pb: NSPasteboard = .general) {
        let currentCount = pb.changeCount
        guard currentCount != lastChangeCount else { return }
        lastChangeCount = currentCount

        // 0. Pause gate: advancing `lastChangeCount` above ensures resuming will not
        // retroactively capture items copied while recording was paused.
        if isPaused {
            return
        }

        // 1. Opt-in privacy filter: ignore transient pasteboard items & password managers
        if shouldIgnorePasteboard(
            types: pb.types ?? [],
            frontmostBundleIdentifier: frontmostBundleIdentifierProvider()
        ) {
            return
        }

        // 2. Try Image detection with 100px tiny downsampled thumbnail & compressed disk storage
        if let item = processImage(pasteboard: pb) {
            addItem(item)
            return
        }

        // 3. Try Text & Color detection
        if let rawString = pb.string(forType: .string), !rawString.isEmpty {
            if rawString.utf8.count <= Self.largeTextInlineByteLimit {
                let string = rawString.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !string.isEmpty else { return }
                if let colorItem = processColor(string: string) {
                    addItem(colorItem)
                } else {
                    addItem(ClipboardItem(type: .text(string)))
                }
            } else {
                // Oversized text payload: skip full-string trimming copy and color regex
                addItem(ClipboardItem(type: .text(rawString)))
            }
        }
    }

    public func copyToPasteboard(_ item: ClipboardItem) {
        let pb = NSPasteboard.general

        switch item.type {
        case .text:
            guard let text = fullText(for: item) else { return }
            pb.clearContents()
            pb.setString(text, forType: .string)
        case .color(let hex, _, _, _, _):
            pb.clearContents()
            pb.setString(hex.uppercased(), forType: .string)
        case .image(let path, _, _, _, _):
            guard let imgData = try? Data(contentsOf: URL(fileURLWithPath: path)) else { return }
            pb.clearContents()
            pb.setData(imgData, forType: .png)
        }
        lastChangeCount = pb.changeCount
    }

    public func deleteItem(id: String) {
        ensureLoaded()
        if let idx = history.firstIndex(where: { $0.id == id }) {
            let removed = history.remove(at: idx)
            _ = removeAssets(of: removed)
            saveToDisk()
        }
    }

    public func clearAll(keepFavorites: Bool = true) {
        ensureLoaded()
        let itemsToDelete = keepFavorites ? history.filter { !$0.isFavorite } : history
        for item in itemsToDelete {
            _ = removeAssets(of: item)
        }
        history = keepFavorites ? history.filter(\.isFavorite) : []
        saveToDisk()
    }

    public func clearAll(keepPinned: Bool) {
        clearAll(keepFavorites: keepPinned)
    }

    public func toggleFavorite(id: String) {
        ensureLoaded()
        if let idx = history.firstIndex(where: { $0.id == id }) {
            var item = history.remove(at: idx)
            item.isFavorite.toggle()
            let starred = history.filter(\.isFavorite)
            let unstarred = history.filter { !$0.isFavorite }
            if item.isFavorite {
                history = [item] + starred + unstarred
            } else {
                let insertIdx = unstarred.firstIndex(where: { $0.timestamp <= item.timestamp }) ?? unstarred.endIndex
                var updatedUnstarred = unstarred
                updatedUnstarred.insert(item, at: insertIdx)
                history = starred + updatedUnstarred
            }
            saveToDisk()
        }
    }

    public func togglePin(id: String) {
        toggleFavorite(id: id)
    }

    public func moveItem(from sourceIndex: Int, to destinationIndex: Int) {
        ensureLoaded()
        guard history.indices.contains(sourceIndex),
              history.indices.contains(destinationIndex),
              sourceIndex != destinationIndex else { return }
        let item = history.remove(at: sourceIndex)
        history.insert(item, at: destinationIndex)
        saveToDisk()
    }

    @discardableResult
    public func cleanExpiredItems(retention: ClipboardRetentionPeriod? = nil, now: Date = Date()) -> Int {
        let period = retention ?? self.retentionPeriod
        guard period != .never else { return 0 }

        var removedCount = 0
        var kept: [ClipboardItem] = []

        for item in history {
            // Starred / Favorite items are STRICTLY immune to expiration
            if item.isFavorite {
                kept.append(item)
            } else if period.isExpired(timestamp: item.timestamp, now: now) {
                removedCount += 1
                _ = removeAssets(of: item)
            } else {
                kept.append(item)
            }
        }

        if removedCount > 0 {
            history = kept
            saveToDisk()
        }
        return removedCount
    }

    @discardableResult
    public func enforceDiskQuota(
        quota: ClipboardDiskQuota? = nil,
        autoPrune: Bool? = nil,
        onWarning: ((Int64, Int64) -> Void)? = nil
    ) -> Int {
        let activeQuota = quota ?? self.diskQuota
        let shouldPrune = autoPrune ?? self.autoPruneOnQuota
        guard let maxBytes = activeQuota.maxBytes else { return 0 }

        var currentSize = persistenceState.measureStorageBytes {
            computeDirectorySize(url: storageDirectory, excludingPrefix: ".staging_")
        }
        guard currentSize > maxBytes else { return 0 }

        let warn: (Int64, Int64) -> Void = onWarning ?? { [weak self] current, max in
            let curMB = Double(current) / (1024.0 * 1024.0)
            let maxMB = Double(max) / (1024.0 * 1024.0)
            self?.onQuotaWarning?("Clipboard storage exceeds \(Int(maxMB))MB (\(String(format: "%.1f", curMB))MB used)")
        }

        var prunedCount = 0

        if shouldPrune {
            // Pruning can only reclaim what the clips own. The index file,
            // quarantined copies and interrupted conversions stay, so when
            // *those* are over quota every deletion is wasted — and an earlier
            // version deleted the whole unstarred history trying.
            //
            // Starred clips are immunity, not reclaimable bytes: counting their
            // assets here told the loop it could get under quota, so it deleted
            // every unstarred item — files and all — and stayed over anyway.
            let clipBytes = history
                .filter { !$0.isFavorite }
                .reduce(Int64(0)) { $0 + assetBytes(of: $1) }
            if currentSize - clipBytes >= maxBytes {
                warn(currentSize, maxBytes)
                return 0
            }

            // Find unstarred items ordered by oldest timestamp first
            while currentSize > maxBytes {
                guard let oldestUnstarredIdx = history.indices
                    .filter({ !history[$0].isFavorite })
                    .min(by: { history[$0].timestamp < history[$1].timestamp }) else {
                    break // All remaining items are starred; cannot prune further
                }

                let removed = history.remove(at: oldestUnstarredIdx)
                prunedCount += 1
                // A text clip frees no image bytes, but it does shrink the
                // index — without counting that too, the loop never saw the
                // size drop and kept deleting.
                let freedIndex = Int64((try? JSONEncoder().encode([removed]))?.count ?? 0)
                currentSize = max(0, currentSize - removeAssets(of: removed) - freedIndex)
            }

            if prunedCount > 0 {
                saveToDisk()
            }
        }

        if currentSize > maxBytes {
            warn(currentSize, maxBytes)
        }

        return prunedCount
    }

    /// Bytes the clip's own files occupy (an image and its thumbnail, or a spilled
    /// large-text asset); zero for inline text and colours, which live only in the index.
    private func assetBytes(of item: ClipboardItem) -> Int64 {
        if case .image(let path, let thumbPath, _, _, let byteSize) = item.type {
            var total: Int64 = 0
            for filePath in [path, thumbPath] {
                if let attrs = try? FileManager.default.attributesOfItem(atPath: filePath),
                   let size = attrs[.size] as? Int64 {
                    total += size
                }
            }
            return total > 0 ? total : Int64(byteSize)
        }
        if let assetName = item.textAssetFileName,
           !assetName.isEmpty,
           !assetName.contains("/"),
           !assetName.contains("..") {
            let assetPath = assetsDirectory.appendingPathComponent(assetName).path
            if let attrs = try? FileManager.default.attributesOfItem(atPath: assetPath),
               let size = attrs[.size] as? Int64,
               size > 0 {
                return size
            }
            if let pending = pendingTextAssets[assetName] {
                return Int64(pending.text.utf8.count)
            }
            return Int64(item.fullTextByteCount ?? 0)
        }
        return 0
    }

    private func retireAndRemoveTextAsset(_ assetName: String) {
        guard !assetName.isEmpty,
              !assetName.contains("/"),
              !assetName.contains("..") else { return }
        persistenceState.markRetired(assetName)
        pendingTextAssets.removeValue(forKey: assetName)
        removeManagedAssetIfSafe(assetsDirectory.appendingPathComponent(assetName).path)
    }

    private func removeAssets(of item: ClipboardItem) -> Int64 {
        let freed = assetBytes(of: item)
        if case .image(let path, let thumbPath, _, _, _) = item.type {
            removeManagedAssetIfSafe(path)
            removeManagedAssetIfSafe(thumbPath)
            return freed
        }
        if let assetName = item.textAssetFileName,
           !assetName.isEmpty,
           !assetName.contains("/"),
           !assetName.contains("..") {
            retireAndRemoveTextAsset(assetName)
            return freed
        }
        return 0
    }

    /// Removes unreferenced files inside `images/`, `thumbnails/`, and `assets/` that are no longer
    /// referenced by any item in history (preserving all starred and live items).
    @discardableResult
    public func cleanOrphanAssets() -> Int {
        ensureLoaded()
        var retainedPaths: Set<String> = []
        for item in _history {
            if case .image(let path, let thumbPath, _, _, _) = item.type {
                retainedPaths.insert(URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path)
                retainedPaths.insert(URL(fileURLWithPath: thumbPath).resolvingSymlinksInPath().standardizedFileURL.path)
            }
            if let assetName = item.textAssetFileName,
               !assetName.isEmpty,
               !assetName.contains("/"),
               !assetName.contains("..") {
                let url = assetsDirectory.appendingPathComponent(assetName)
                retainedPaths.insert(url.resolvingSymlinksInPath().standardizedFileURL.path)
            }
        }
        for assetName in pendingTextAssets.keys {
            let url = assetsDirectory.appendingPathComponent(assetName)
            retainedPaths.insert(url.resolvingSymlinksInPath().standardizedFileURL.path)
        }

        var removed = 0
        for dir in [imagesDirectory, thumbnailsDirectory, assetsDirectory] {
            guard let contents = try? FileManager.default.contentsOfDirectory(
                at: dir,
                includingPropertiesForKeys: [.isRegularFileKey],
                options: [.skipsHiddenFiles]
            ) else { continue }
            for fileURL in contents {
                let canonical = fileURL.resolvingSymlinksInPath().standardizedFileURL.path
                if !retainedPaths.contains(canonical) {
                    removeManagedAssetIfSafe(canonical)
                    removed += 1
                }
            }
        }
        return removed
    }

    private func spillLargeTextIfNeeded(
        _ item: ClipboardItem,
        precomputedHash: (byteCount: Int, hex: String)? = nil
    ) -> ClipboardItem {
        guard item.textAssetFileName == nil,
              case .text(let fullString) = item.type,
              fullString.utf8.count > Self.largeTextInlineByteLimit else {
            return item
        }

        let (totalBytes, sha256Hex) = precomputedHash ?? ClipboardItem.largeTextSHA256Hex(for: fullString)
        let previewString = String(fullString.purahSafeUTF8Prefix(maxBytes: Self.inlinePreviewByteLimit))
        let assetName = Self.sanitizedTextAssetFileName(for: item.id)
        let baseDir = storageDirectory
        let metadataDir = baseDir.appendingPathComponent("metadata", isDirectory: true)
        let assetURL = assetsDirectory.appendingPathComponent(assetName)
        let state = persistenceState

        let gen = state.beginAssetWrite(assetName: assetName, byteCount: totalBytes)
        pendingTextAssets[assetName] = (generation: gen, text: fullString)

        saveQueue.async { [weak self] in
            guard state.isAssetWriteActive(assetName: assetName, generation: gen) else {
                state.clearUnflushedAssetBytesIfGeneration(assetName: assetName, generation: gen)
                return
            }
            Self.ensureDirectories(at: baseDir)
            let stagingURL = metadataDir.appendingPathComponent(".staging_\(gen)_\(UUID().uuidString).tmp")
            do {
                try Data(fullString.utf8).write(to: stagingURL)
                let committed = try state.commitStagedAssetIfActive(assetName: assetName, generation: gen) {
                    if FileManager.default.fileExists(atPath: assetURL.path) {
                        try FileManager.default.removeItem(at: assetURL)
                    }
                    try FileManager.default.moveItem(at: stagingURL, to: assetURL)
                }
                if committed {
                    Task { @MainActor [weak self] in
                        if self?.pendingTextAssets[assetName]?.generation == gen {
                            self?.pendingTextAssets.removeValue(forKey: assetName)
                        }
                    }
                } else {
                    try? FileManager.default.removeItem(at: stagingURL)
                    state.clearUnflushedAssetBytesIfGeneration(assetName: assetName, generation: gen)
                }
            } catch {
                try? FileManager.default.removeItem(at: stagingURL)
                state.clearUnflushedAssetBytesIfGeneration(assetName: assetName, generation: gen)
                // Intentionally keep `pendingTextAssets[assetName]` in RAM so `fullText(for:)`
                // never loses user data if disk writes fail.
            }
        }

        return ClipboardItem(
            id: item.id,
            type: .text(previewString),
            timestamp: item.timestamp,
            isFavorite: item.isFavorite,
            textAssetFileName: assetName,
            fullTextByteCount: totalBytes,
            fullTextSHA256: sha256Hex
        )
    }

    private func removeManagedAssetIfSafe(_ path: String) {
        let root = storageDirectory
            .resolvingSymlinksInPath()
            .standardizedFileURL
            .path
        let candidate = URL(fileURLWithPath: path)
            .resolvingSymlinksInPath()
            .standardizedFileURL
            .path
        guard candidate.hasPrefix(root + "/") else { return }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: candidate, isDirectory: &isDirectory),
              !isDirectory.boolValue else { return }
        try? FileManager.default.removeItem(atPath: candidate)
    }

    // MARK: - Internal Processors
    public func addItem(_ item: ClipboardItem) {
        // The first copy can arrive while the launch read is still decoding;
        // settle that base synchronously so this item is inserted into the real
        // history rather than into `[]`.
        if !_historyLoaded { loadFromDisk() }

        let precomputedLargeTextHash: (byteCount: Int, hex: String)?
        let incomingKey: String
        if item.textAssetFileName == nil,
           item.fullTextSHA256 == nil,
           case .text(let fullString) = item.type,
           fullString.utf8.count > Self.largeTextInlineByteLimit {
            let computed = ClipboardItem.largeTextSHA256Hex(for: fullString)
            precomputedLargeTextHash = computed
            incomingKey = "text-sha256:\(computed.byteCount):\(computed.hex)"
        } else {
            precomputedLargeTextHash = nil
            incomingKey = item.deduplicationKey
        }

        if let latest = history.first, latest.deduplicationKey == incomingKey {
            return
        }
        if !item.isFavorite,
           let latestUnstarred = history.first(where: { !$0.isFavorite }),
           latestUnstarred.deduplicationKey == incomingKey {
            return
        }

        let insertedItem: ClipboardItem
        if let existingIdx = history.firstIndex(where: { $0.deduplicationKey == incomingKey }) {
            let existing = history.remove(at: existingIdx)
            let wasFavorite = existing.isFavorite
            var updated: ClipboardItem
            if existing.textAssetFileName != nil && item.textAssetFileName == nil {
                // Reuse the existing spilled text asset on disk instead of rewriting megabytes
                updated = ClipboardItem(
                    id: existing.id,
                    type: existing.type,
                    timestamp: item.timestamp,
                    isFavorite: wasFavorite || item.isFavorite,
                    textAssetFileName: existing.textAssetFileName,
                    fullTextByteCount: existing.fullTextByteCount,
                    fullTextSHA256: existing.fullTextSHA256
                )
            } else {
                updated = spillLargeTextIfNeeded(item, precomputedHash: precomputedLargeTextHash)
                updated.isFavorite = wasFavorite || item.isFavorite
            }
            if let oldAsset = existing.textAssetFileName,
               !oldAsset.isEmpty,
               oldAsset != updated.textAssetFileName {
                retireAndRemoveTextAsset(oldAsset)
            }
            insertedItem = updated
            if updated.isFavorite {
                history.insert(updated, at: 0)
            } else {
                let firstUnstarredIdx = history.firstIndex(where: { !$0.isFavorite }) ?? history.endIndex
                history.insert(updated, at: firstUnstarredIdx)
            }
        } else {
            let prepared = spillLargeTextIfNeeded(item, precomputedHash: precomputedLargeTextHash)
            insertedItem = prepared
            if prepared.isFavorite {
                history.insert(prepared, at: 0)
            } else {
                let firstUnstarredIdx = history.firstIndex(where: { !$0.isFavorite }) ?? history.endIndex
                history.insert(prepared, at: firstUnstarredIdx)
            }
        }

        // Enforce user-defined retention policy and disk quota instead of hardcoded count
        cleanExpiredItems()
        enforceDiskQuota()

        saveToDisk()
        onItemAdded?(insertedItem)
    }

    /// Extensions a Finder copy is read from directly.
    public static let copiedImageExtensions: Set<String> = [
        "png", "jpg", "jpeg", "gif", "heic", "heif", "tiff", "tif", "webp", "bmp"
    ]

    /// The picture a Finder copy carries, if it is one.
    ///
    /// Finder puts the file's *icon* on the pasteboard as TIFF as well as the file URL, and the
    /// image branch ran first — so copying a picture stored a 1024pt "PNG file" icon and the
    /// clipboard showed a blank card for an image that was perfectly readable on disk.
    public static func copiedImageFileURL(from pasteboard: NSPasteboard) -> URL? {
        let urls = pasteboard.readObjects(
            forClasses: [NSURL.self],
            options: [.urlReadingFileURLsOnly: true]
        ) as? [URL] ?? []
        return urls.first {
            copiedImageExtensions.contains($0.pathExtension.lowercased())
                && FileManager.default.fileExists(atPath: $0.path)
        }
    }

    private func processImage(pasteboard: NSPasteboard) -> ClipboardItem? {
        if let fileURL = Self.copiedImageFileURL(from: pasteboard),
           let fileData = try? Data(contentsOf: fileURL) {
            // Transcoded rather than written through: the extension says nothing reliable about
            // the bytes, and the stored file has to be a real PNG.
            return processImageData(fileData, isPNG: false)
        }
        guard let data = pasteboard.data(forType: .png) ?? pasteboard.data(forType: .tiff) else {
            return nil
        }
        return processImageData(data, isPNG: pasteboard.data(forType: .png) != nil)
    }


    /// Computes a deterministic SHA256 content hash by rendering the image thumbnail
    /// into a fixed 32x32 RGBA pixel buffer and appending pixel dimensions.
    public static func computeImageFingerprint(
        cgImage: CGImage,
        pixelWidth: Int,
        pixelHeight: Int,
        fallbackData: Data
    ) -> String {
        let targetSize = 32
        let bytesPerPixel = 4
        let bytesPerRow = targetSize * bytesPerPixel
        let totalBytes = targetSize * bytesPerRow
        var pixelData = [UInt8](repeating: 0, count: totalBytes)

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue

        if let context = CGContext(
            data: &pixelData,
            width: targetSize,
            height: targetSize,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) {
            context.interpolationQuality = .none
            context.draw(cgImage, in: CGRect(x: 0, y: 0, width: targetSize, height: targetSize))

            var buffer = Data(pixelData)
            var w = pixelWidth.littleEndian
            var h = pixelHeight.littleEndian
            withUnsafeBytes(of: &w) { buffer.append(contentsOf: $0) }
            withUnsafeBytes(of: &h) { buffer.append(contentsOf: $0) }

            let digest = SHA256.hash(data: buffer)
            return digest.map { String(format: "%02x", $0) }.joined()
        } else {
            var buffer = fallbackData
            var w = pixelWidth.littleEndian
            var h = pixelHeight.littleEndian
            withUnsafeBytes(of: &w) { buffer.append(contentsOf: $0) }
            withUnsafeBytes(of: &h) { buffer.append(contentsOf: $0) }
            let digest = SHA256.hash(data: buffer)
            return digest.map { String(format: "%02x", $0) }.joined()
        }
    }

    public func processImageData(_ data: Data, isPNG: Bool = false) -> ClipboardItem? {
        autoreleasepool {
            ensureStorageDirectories()
            guard let source = CGImageSourceCreateWithData(data as CFData, nil) else {
                return nil
            }

            guard let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                  let w = properties[kCGImagePropertyPixelWidth] as? Int,
                  let h = properties[kCGImagePropertyPixelHeight] as? Int,
                  w > 0, h > 0 else {
                return nil
            }

            let thumbOptions: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 100
            ]

            guard let thumbCGImage = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbOptions as CFDictionary) else {
                return nil
            }

            let contentHash = Self.computeImageFingerprint(cgImage: thumbCGImage, pixelWidth: w, pixelHeight: h, fallbackData: data)
            let fullFilename = "img_\(contentHash)_full.png"
            let thumbFilename = "img_\(contentHash)_thumb.png"
            let fullFileURL = imagesDirectory.appendingPathComponent(fullFilename)
            let thumbFileURL = thumbnailsDirectory.appendingPathComponent(thumbFilename)

            do {
                if !FileManager.default.fileExists(atPath: fullFileURL.path) {
                    if isPNG {
                        try data.write(to: fullFileURL, options: .atomic)
                    } else {
                        guard let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
                        let tempFullURL = imagesDirectory.appendingPathComponent("temp_\(UUID().uuidString).png")
                        guard let dest = CGImageDestinationCreateWithURL(tempFullURL as CFURL, "public.png" as CFString, 1, nil) else { return nil }
                        CGImageDestinationAddImage(dest, cgImage, nil)
                        guard CGImageDestinationFinalize(dest) else {
                            try? FileManager.default.removeItem(at: tempFullURL)
                            return nil
                        }
                        if FileManager.default.fileExists(atPath: fullFileURL.path) {
                            try? FileManager.default.removeItem(at: tempFullURL)
                        } else {
                            try FileManager.default.moveItem(at: tempFullURL, to: fullFileURL)
                        }
                    }
                }

                if !FileManager.default.fileExists(atPath: thumbFileURL.path) {
                    let tempThumbURL = thumbnailsDirectory.appendingPathComponent("temp_\(UUID().uuidString).png")
                    guard let thumbDest = CGImageDestinationCreateWithURL(tempThumbURL as CFURL, "public.png" as CFString, 1, nil) else {
                        return nil
                    }
                    CGImageDestinationAddImage(thumbDest, thumbCGImage, nil)
                    guard CGImageDestinationFinalize(thumbDest) else {
                        try? FileManager.default.removeItem(at: tempThumbURL)
                        return nil
                    }
                    if FileManager.default.fileExists(atPath: thumbFileURL.path) {
                        try? FileManager.default.removeItem(at: tempThumbURL)
                    } else {
                        try FileManager.default.moveItem(at: tempThumbURL, to: thumbFileURL)
                    }
                }

                let byteSize = (try? FileManager.default.attributesOfItem(atPath: fullFileURL.path)[.size] as? Int) ?? data.count

                return ClipboardItem(
                    type: .image(
                        filePath: fullFileURL.path,
                        thumbnailPath: thumbFileURL.path,
                        pixelWidth: w,
                        pixelHeight: h,
                        byteSize: byteSize
                    )
                )
            } catch {
                return nil
            }
        }
    }

    public func processColor(string: String) -> ClipboardItem? {
        guard string.utf8.count <= 64 else { return nil }
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        let range = NSRange(location: 0, length: trimmed.utf16.count)

        // 1. Hex Pattern (#RGB, #RRGGBB, #RRGGBBAA, or bare hex)
        if let digits = HexColor.digits(trimmed), let components = HexColor.parse(trimmed) {
            let standardHex = "#" + digits.uppercased()
            return ClipboardItem(type: .color(
                hex: standardHex,
                red: components.red,
                green: components.green,
                blue: components.blue,
                alpha: components.alpha
            ))
        }

        // 2. rgb(r, g, b) or rgba(r, g, b, a) Pattern
        let rgbRegex = try? NSRegularExpression(pattern: #"rgba?\(\s*(\d{1,3})\s*,\s*(\d{1,3})\s*,\s*(\d{1,3})(?:\s*,\s*([\d.]+))?\s*\)"#, options: .caseInsensitive)
        if let match = rgbRegex?.firstMatch(in: trimmed, range: range) {
            let nsStr = trimmed as NSString
            let rVal = Double(nsStr.substring(with: match.range(at: 1))) ?? 0
            let gVal = Double(nsStr.substring(with: match.range(at: 2))) ?? 0
            let bVal = Double(nsStr.substring(with: match.range(at: 3))) ?? 0
            var aVal: Double = 1.0
            if match.range(at: 4).location != NSNotFound {
                aVal = Double(nsStr.substring(with: match.range(at: 4))) ?? 1.0
            }

            let rNorm = min(max(rVal / 255.0, 0.0), 1.0)
            let gNorm = min(max(gVal / 255.0, 0.0), 1.0)
            let bNorm = min(max(bVal / 255.0, 0.0), 1.0)
            let aNorm = min(max(aVal, 0.0), 1.0)

            let rByte = Int(rNorm * 255.0)
            let gByte = Int(gNorm * 255.0)
            let bByte = Int(bNorm * 255.0)
            let hexStr = String(format: "#%02X%02X%02X", rByte, gByte, bByte)

            return ClipboardItem(type: .color(hex: hexStr, red: rNorm, green: gNorm, blue: bNorm, alpha: aNorm))
        }

        return nil
    }
}
