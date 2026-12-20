// Sources/PurahUI/Plugins/States/NotesPluginState.swift
import SwiftUI
import AppKit
import Foundation
import Darwin
import Observation
import PurahCore

/// Releases a security-scoped URL bookmark grant cleanly on deallocation,
/// avoiding actor-isolation issues inside `@MainActor` `deinit`.
private final class SecurityScopeGrant: @unchecked Sendable {
    private let url: URL
    private let active: Bool

    init(url: URL) {
        self.url = url
        self.active = url.startAccessingSecurityScopedResource()
    }

    deinit {
        if active {
            url.stopAccessingSecurityScopedResource()
        }
    }
}

/// Watches an external Markdown folder (directories + active file) using
/// `DispatchSourceFileSystemObject` and tears down every descriptor cleanly.
private final class ExternalFolderWatcher: @unchecked Sendable {
    private let lock = NSLock()
    private var sources: [any DispatchSourceFileSystemObject] = []
    private let queue = DispatchQueue(label: "com.purah.notes.externalFolderWatcher", qos: .utility)

    func watch(
        directories: [URL],
        files: [URL],
        onChange: @escaping @Sendable () -> Void
    ) {
        stop()

        var seenPaths = Set<String>()
        var targets: [URL] = []
        for dir in directories.prefix(64) {
            let path = dir.standardizedFileURL.path
            if seenPaths.insert(path).inserted {
                targets.append(dir)
            }
        }
        for file in files.prefix(32) {
            let path = file.standardizedFileURL.path
            if seenPaths.insert(path).inserted {
                targets.append(file)
            }
        }

        var created: [any DispatchSourceFileSystemObject] = []
        created.reserveCapacity(targets.count)
        for target in targets {
            let fd = open(target.path, O_EVTONLY)
            guard fd >= 0 else { continue }
            let source = DispatchSource.makeFileSystemObjectSource(
                fileDescriptor: fd,
                eventMask: [.write, .rename, .delete, .extend, .attrib],
                queue: queue
            )
            source.setEventHandler {
                onChange()
            }
            source.setCancelHandler {
                close(fd)
            }
            source.resume()
            created.append(source)
        }

        lock.lock()
        sources = created
        lock.unlock()
    }

    func stop() {
        lock.lock()
        let current = sources
        sources = []
        lock.unlock()
        for source in current {
            source.cancel()
        }
    }

    deinit {
        stop()
    }
}

public struct NoteGroup: Identifiable, Equatable, Sendable {
    public static let untaggedID = "notes.group.untagged"

    public let tag: NoteTag?
    public let documents: [NoteDocument]
    public let isCurrentTag: Bool

    public var id: String {
        tag?.name ?? Self.untaggedID
    }
}

@Observable
@MainActor
public final class NotesPluginState: Sendable {
    public static let followThemeFontSentinel = ""
    public static let defaultEditorFontSize: Double = 11.5
    public static let minEditorFontSize: Double = 10.0
    public static let maxEditorFontSize: Double = 18.0
    public static let externalRootTag = "Root"

    private enum StorageKeys {
        static let externalFolderPath = "externalFolderPath"
        static let externalFolderBookmark = "externalFolderBookmark"
        static let externalFavoritePaths = "externalFavoritePaths"
    }

    public var noteContent: NoteContent
    public var documents: [NoteDocument]
    public var availableTags: [NoteTag]
    public var selectedNoteId: String? {
        didSet {
            if isUsingExternalFolder, oldValue != selectedNoteId {
                refreshExternalWatcher()
            }
        }
    }
    public var isPreviewMode: Bool
    public var retentionPeriod: PurahRetentionPeriod
    public var diskQuota: PurahDiskQuota
    public var autoPrune: Bool

    /// When non-nil, Quick Notes operates directly against this user-selected
    /// Markdown folder (e.g. Obsidian vault / iCloud folder) non-destructively.
    public private(set) var externalFolderURL: URL?

    public var isUsingExternalFolder: Bool {
        externalFolderURL != nil
    }

    public var activeNotesDirectory: URL {
        externalFolderURL ?? fileStorage.dataDirectory
    }

    public var activeAssetsDirectory: URL {
        if let root = externalFolderURL,
           let relativePath = currentDocument?.externalRelativePath {
            return root.appendingPathComponent(relativePath).deletingLastPathComponent()
        }
        return fileStorage.assetsDirectory
    }

    // MARK: - Live editor state
    //
    // The header's search button toggles a bar the drawer renders, and the
    // drawer is rebuilt every time it opens, so these cannot live in either
    // view alone.

    public var isFinding: Bool = false
    public var findFocusNonce: Int = 0
    public var findScope: NoteFindScope = .current
    public var findQuery: String = ""
    public var replaceQuery: String = ""
    public var showsReplace: Bool = false
    public var findIndex: Int = 0
    /// Observable dirty indicator: flips `true` once at the start of a coalesced
    /// typing burst and `false` once flushed to disk (zero per-keystroke churn).
    public private(set) var isDirty: Bool = false
    public var isNoteAITransforming: Bool = false
    public var noteAIHint: String?
    public var editorFontFamily: String = NotesPluginState.followThemeFontSentinel
    public var editorFontSize: Double = NotesPluginState.defaultEditorFontSize

    /// The editor currently on screen. The AI transform runs from the header
    /// button, whose view has no way to reach the drawer's own view state.
    @ObservationIgnored public weak var activeTextView: PurahNotesNSTextView?
    /// Warm reusable `NSScrollView` hosting `PurahNotesNSTextView` so switching
    /// away from and back into Notes avoids tearing down and re-styling AppKit
    /// text layout from scratch on every drawer transition.
    @ObservationIgnored public var cachedEditorScrollView: NSScrollView?
    @ObservationIgnored private var hasPendingDiskWrite: Bool = false
    public let storage: any PurahPluginStorage
    public let fileStorage: PurahPluginFileStorage
    /// Debounce interval for external folder watcher reloads (injectable for tests).
    @ObservationIgnored public var externalReloadDebounce: Duration = .milliseconds(250)
    @ObservationIgnored private weak var boundStore: PurahWorkspaceStore?
    /// Pending coalesced flush. Typing goes through `updateNoteContent` on
    /// every keystroke, and the old implementation re-wrote `index.json` plus
    /// *every* document's `.md` file each time — a long notebook turned a
    /// paragraph into megabytes of main-thread disk IO.
    @ObservationIgnored private var coalescedSaveTask: Task<Void, Never>?
    @ObservationIgnored private var externalReloadTask: Task<Void, Never>?
    /// True when `index.json` could not be read on launch. The in-memory list is
    /// then one synthetic scratchpad, and reconciling the directory against it
    /// would delete every real note file. The stale-file sweep stays off for
    /// the session; renaming still works, only the cleanup waits for a launch
    /// whose index reads cleanly.
    @ObservationIgnored private var sweepDisabled = false
    /// IDs of external-folder notes modified inside Purah that still need writing.
    /// Untouched external files are never rewritten.
    @ObservationIgnored private var dirtyExternalNoteIds: Set<String> = []
    @ObservationIgnored private var externalFavoritePaths: Set<String> = []
    @ObservationIgnored private var watchedExternalDirectories: [URL] = []
    @ObservationIgnored private var securityScopeGrant: SecurityScopeGrant?
    @ObservationIgnored private let folderWatcher = ExternalFolderWatcher()

    public var quickNote: NoteContent {
        get { noteContent }
        set { noteContent = newValue }
    }

    public var text: String {
        get { currentDocument?.content ?? noteContent.text }
        set {
            if let doc = currentDocument {
                updateNoteContent(id: doc.id, content: newValue)
            } else {
                updateText(newValue)
            }
        }
    }

    public var currentDocument: NoteDocument? {
        if let id = selectedNoteId, let matched = documents.first(where: { $0.id == id }) {
            return matched
        }
        return documents.first
    }

    /// The note menu mirrors the `data/<Tag>/<note>.md` tree (or the mounted
    /// external folder's subdirectory tree when an external vault is active).
    ///
    /// Empty tags remain as folders, the current tag is lifted first, and an
    /// untagged folder appears only when it actually holds a note.
    public func noteGroups(currentTag: String) -> [NoteGroup] {
        if isUsingExternalFolder {
            var uniqueNames: [String] = []
            var seen = Set<String>()
            for doc in documents {
                let name = doc.tag.isEmpty ? Self.externalRootTag : doc.tag
                if seen.insert(name).inserted {
                    uniqueNames.append(name)
                }
            }
            uniqueNames.sort { lhs, rhs in
                if lhs == Self.externalRootTag { return true }
                if rhs == Self.externalRootTag { return false }
                return lhs.localizedCaseInsensitiveCompare(rhs) == .orderedAscending
            }
            let effectiveCurrent = currentTag.isEmpty ? Self.externalRootTag : currentTag
            if let currentIndex = uniqueNames.firstIndex(of: effectiveCurrent),
               currentIndex != uniqueNames.startIndex {
                let current = uniqueNames.remove(at: currentIndex)
                uniqueNames.insert(current, at: uniqueNames.startIndex)
            }
            return uniqueNames.map { name in
                NoteGroup(
                    tag: externalTag(named: name),
                    documents: documents.filter {
                        ($0.tag.isEmpty ? Self.externalRootTag : $0.tag) == name
                    },
                    isCurrentTag: name == effectiveCurrent
                )
            }
        }

        var orderedTags = availableTags
        if let currentIndex = orderedTags.firstIndex(where: { $0.name == currentTag }),
           currentIndex != orderedTags.startIndex {
            let current = orderedTags.remove(at: currentIndex)
            orderedTags.insert(current, at: orderedTags.startIndex)
        }

        var groups = orderedTags.map { tag in
            NoteGroup(
                tag: tag,
                documents: documents.filter { $0.tag == tag.name },
                isCurrentTag: tag.name == currentTag
            )
        }

        // A stale index or an older directory can carry a tag that is no
        // longer in availableTags. Keep those notes reachable in the only
        // switch-note menu, using the neutral fold colour for the ad-hoc tag.
        let knownTagNames = Set(orderedTags.map(\.name))
        var seenOrphanTags: Set<String> = []
        for document in documents {
            let name = document.tag
            guard !name.isEmpty,
                  !knownTagNames.contains(name),
                  seenOrphanTags.insert(name).inserted else {
                continue
            }
            groups.append(
                NoteGroup(
                    tag: NoteTag(name: name, colorHex: "#8E8E93"),
                    documents: documents.filter { $0.tag == name },
                    isCurrentTag: name == currentTag
                )
            )
        }

        let untagged = documents.filter { $0.tag.isEmpty }
        if !untagged.isEmpty {
            groups.append(
                NoteGroup(
                    tag: nil,
                    documents: untagged,
                    isCurrentTag: currentTag.isEmpty
                )
            )
        }
        return groups
    }

    /// The tag a note carries, if that tag still exists.
    public func tag(named name: String) -> NoteTag? {
        if let builtIn = availableTags.first(where: { $0.name == name }) {
            return builtIn
        }
        if isUsingExternalFolder, !name.isEmpty {
            return externalTag(named: name)
        }
        return nil
    }

    private func externalTag(named name: String) -> NoteTag {
        if let existing = availableTags.first(where: { $0.name == name }) {
            return existing
        }
        if name == Self.externalRootTag {
            return NoteTag(name: name, colorHex: Self.tagPalette[0])
        }
        let stableHash = name.unicodeScalars.reduce(UInt64(5381)) { (($0 << 5) &+ $0) &+ UInt64($1.value) }
        let colorHex = Self.tagPalette[Int(stableHash % UInt64(Self.tagPalette.count))]
        return NoteTag(name: name, colorHex: colorHex)
    }

    public func searchNotes(query: String) -> [NoteDocument] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return documents
        }
        let tokens = trimmed
            .split(whereSeparator: { $0.isWhitespace })
            .map(String.init)
            .filter { !$0.isEmpty }

        var scored: [(doc: NoteDocument, score: Int, index: Int)] = []
        scored.reserveCapacity(documents.count)

        for (index, doc) in documents.enumerated() {
            let directTitleMatch = doc.title.localizedCaseInsensitiveContains(trimmed)
            let directTagMatch = doc.tag.localizedCaseInsensitiveContains(trimmed)
            let directContentMatch = doc.content.localizedCaseInsensitiveContains(trimmed)
            let directMatch = directTitleMatch || directTagMatch || directContentMatch

            var allTokensMatch = false
            if !directMatch && tokens.count > 1 {
                allTokensMatch = tokens.allSatisfy { token in
                    doc.title.localizedCaseInsensitiveContains(token)
                        || doc.tag.localizedCaseInsensitiveContains(token)
                        || doc.content.localizedCaseInsensitiveContains(token)
                }
            }

            guard directMatch || allTokensMatch else { continue }

            var score = 0
            if doc.title.localizedCaseInsensitiveCompare(trimmed) == .orderedSame {
                score += 1_000
            } else if doc.title.lowercased().hasPrefix(trimmed.lowercased()) {
                score += 600
            } else if directTitleMatch {
                score += 350
            } else if tokens.count > 1 && tokens.allSatisfy({ doc.title.localizedCaseInsensitiveContains($0) }) {
                score += 260
            }

            if directTagMatch {
                score += 180
            }
            if directContentMatch {
                score += 100
            } else if allTokensMatch {
                score += 70
            }
            if doc.isFavorite {
                score += 35
            }

            scored.append((doc, score, index))
        }

        scored.sort { lhs, rhs in
            if lhs.score != rhs.score {
                return lhs.score > rhs.score
            }
            return lhs.index < rhs.index
        }
        return scored.map(\.doc)
    }

    public init(
        storage: any PurahPluginStorage = ScopedPluginStorage(pluginId: "notes"),
        fileStorage: PurahPluginFileStorage = PurahPluginFileStorage(pluginId: "notes")
    ) {
        self.storage = storage
        self.fileStorage = fileStorage

        self.availableTags = storage.codable(forKey: "availableTags", as: [NoteTag].self) ?? Self.defaultTags
        self.isPreviewMode = storage.string(forKey: "isPreviewMode") != nil ? storage.bool(forKey: "isPreviewMode") : true
        self.retentionPeriod = storage.codable(forKey: "retentionPeriod", as: PurahRetentionPeriod.self) ?? .forever
        self.diskQuota = storage.codable(forKey: "diskQuota", as: PurahDiskQuota.self) ?? .mb100
        self.autoPrune = storage.string(forKey: "autoPrune") != nil ? storage.bool(forKey: "autoPrune") : true
        self.editorFontFamily = storage.string(forKey: "editorFontFamily") ?? Self.followThemeFontSentinel
        let savedFontSize = storage.double(forKey: "editorFontSize")
        self.editorFontSize = savedFontSize > 0 ? savedFontSize : Self.defaultEditorFontSize
        self.externalFavoritePaths = storage.codable(forKey: StorageKeys.externalFavoritePaths, as: Set<String>.self) ?? []

        // Load legacy single-note content if present
        let legacyContent: NoteContent = {
            if let saved = storage.codable(forKey: "noteContent", as: NoteContent.self) {
                return saved
            } else if let legacyText = UserDefaults.standard.string(forKey: "purah.quickNote.text") {
                let legacyMod = (UserDefaults.standard.object(forKey: "purah.quickNote.lastModified") as? Date) ?? Date()
                return NoteContent(text: legacyText, lastModified: legacyMod)
            } else {
                return NoteContent()
            }
        }()
        self.noteContent = legacyContent
        self.documents = []
        self.selectedNoteId = nil

        if let restoredExternal = Self.resolvePersistedExternalFolder(from: storage) {
            self.securityScopeGrant = SecurityScopeGrant(url: restoredExternal)
            self.externalFolderURL = restoredExternal.resolvingSymlinksInPath().standardizedFileURL
            self.reloadExternalFolder()
        } else {
            self.loadBuiltInDocuments(fallbackContent: legacyContent)
        }
    }

    private static func resolvePersistedExternalFolder(from storage: any PurahPluginStorage) -> URL? {
        if let bookmarkData = storage.codable(forKey: StorageKeys.externalFolderBookmark, as: Data.self) {
            var isStale = false
            if let resolved = try? URL(
                resolvingBookmarkData: bookmarkData,
                options: [.withSecurityScope],
                relativeTo: nil,
                bookmarkDataIsStale: &isStale
            ) {
                var isDir: ObjCBool = false
                if FileManager.default.fileExists(atPath: resolved.path, isDirectory: &isDir), isDir.boolValue {
                    if isStale,
                       let refreshed = try? resolved.bookmarkData(
                           options: .withSecurityScope,
                           includingResourceValuesForKeys: nil,
                           relativeTo: nil
                       ) {
                        storage.setCodable(refreshed, forKey: StorageKeys.externalFolderBookmark)
                    }
                    return resolved
                }
            }
        }
        if let path = storage.string(forKey: StorageKeys.externalFolderPath), !path.isEmpty {
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue {
                return URL(fileURLWithPath: path, isDirectory: true)
            }
        }
        return nil
    }

    private func loadBuiltInDocuments(fallbackContent: NoteContent) {
        // Load multi-document collection from disk index.json
        //
        // `loadIndex` returns nil for "no file" and for "could not be read",
        // and quarantines the second. The fallback below is then one synth
        // scratchpad, and a sweep from that state would delete every note
        // file the person has. Note files on disk with nothing in the index
        // is that state; a fresh install has none, so the sweep still runs
        // there and a renamed note's old file is still removed.
        var loadedDocs: [NoteDocument] = fileStorage.loadIndex([NoteDocument].self) ?? []
        self.sweepDisabled = loadedDocs.isEmpty
            && Self.containsMarkdown(in: fileStorage.dataDirectory)

        if loadedDocs.isEmpty {
            let initialDoc = NoteDocument(
                id: "initial-scratchpad",
                title: "Quick Scratchpad",
                content: fallbackContent.text,
                timestamp: fallbackContent.lastModified,
                isFavorite: false
            )
            loadedDocs = [initialDoc]
        }

        self.documents = loadedDocs
        self.selectedNoteId = loadedDocs.first?.id
        if let first = loadedDocs.first {
            self.noteContent = NoteContent(text: first.content, lastModified: first.timestamp)
        }
    }

    // MARK: - External Markdown Folder (Obsidian / iCloud / Local Vault)

    /// Mounts an external folder as the active Markdown vault.
    ///
    /// Non-destructive: scans `.md` files recursively while preserving original
    /// filenames, frontmatter, and every unmanaged file in the folder.
    @discardableResult
    public func mountExternalFolder(_ url: URL) -> Bool {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir),
              isDir.boolValue else {
            return false
        }

        saveToDisk()
        stopWatchingExternalFolder()
        securityScopeGrant = nil

        let grant = SecurityScopeGrant(url: url)
        let resolvedURL = url.resolvingSymlinksInPath().standardizedFileURL

        storage.set(resolvedURL.path, forKey: StorageKeys.externalFolderPath)
        if let bookmarkData = try? url.bookmarkData(
            options: .withSecurityScope,
            includingResourceValuesForKeys: nil,
            relativeTo: nil
        ) {
            storage.setCodable(bookmarkData, forKey: StorageKeys.externalFolderBookmark)
        } else {
            storage.removeObject(forKey: StorageKeys.externalFolderBookmark)
        }

        self.securityScopeGrant = grant
        self.externalFolderURL = resolvedURL
        self.dirtyExternalNoteIds.removeAll()
        self.externalFavoritePaths = storage.codable(forKey: StorageKeys.externalFavoritePaths, as: Set<String>.self) ?? []

        reloadExternalFolder()
        return true
    }

    /// Detaches the external Markdown folder and switches back to Purah's
    /// built-in managed notes storage without touching any external files.
    public func useBuiltInStorage() {
        saveToDisk()
        stopWatchingExternalFolder()
        securityScopeGrant = nil

        storage.removeObject(forKey: StorageKeys.externalFolderPath)
        storage.removeObject(forKey: StorageKeys.externalFolderBookmark)
        externalFolderURL = nil
        dirtyExternalNoteIds.removeAll()

        let fallback = storage.codable(forKey: "noteContent", as: NoteContent.self) ?? NoteContent()
        loadBuiltInDocuments(fallbackContent: fallback)
        if let boundStore {
            boundStore._quickNote = noteContent
        }
    }

    /// Recursively scans the mounted external folder for `.md` files and updates
    /// in-memory documents without overwriting any unsaved in-progress Purah edits.
    public func reloadExternalFolder() {
        guard let root = externalFolderURL else { return }
        let standardizedRoot = root.resolvingSymlinksInPath().standardizedFileURL
        let rootPrefix = standardizedRoot.path.hasSuffix("/")
            ? standardizedRoot.path
            : standardizedRoot.path + "/"

        var discoveredDirs: [URL] = [standardizedRoot]
        var scannedDocs: [NoteDocument] = []
        let dirtyById = Dictionary(
            uniqueKeysWithValues: documents
                .filter { dirtyExternalNoteIds.contains($0.id) }
                .map { ($0.id, $0) }
        )

        if let enumerator = FileManager.default.enumerator(
            at: standardizedRoot,
            includingPropertiesForKeys: [.isRegularFileKey, .isDirectoryKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) {
            for case let itemURL as URL in enumerator {
                let values = try? itemURL.resourceValues(forKeys: [.isRegularFileKey, .isDirectoryKey, .contentModificationDateKey])
                if values?.isDirectory == true {
                    discoveredDirs.append(itemURL.standardizedFileURL)
                    continue
                }
                guard values?.isRegularFile == true,
                      itemURL.pathExtension.lowercased() == "md" else {
                    continue
                }

                let resolvedItem = itemURL.resolvingSymlinksInPath().standardizedFileURL
                guard resolvedItem.path.hasPrefix(rootPrefix) else { continue }
                let relativePath = String(resolvedItem.path.dropFirst(rootPrefix.count))
                guard !relativePath.isEmpty else { continue }

                let docId = "ext:\(relativePath)"
                if let dirtyDoc = dirtyById[docId] {
                    scannedDocs.append(dirtyDoc)
                    continue
                }

                guard let content = try? String(contentsOf: resolvedItem, encoding: .utf8) else {
                    continue
                }

                let parentRelative = (relativePath as NSString).deletingLastPathComponent
                let tagName = parentRelative.isEmpty ? Self.externalRootTag : parentRelative
                let fileStem = resolvedItem.deletingPathExtension().lastPathComponent
                let title = NoteDocument.deriveTitle(from: content, fallback: fileStem)
                let modified = values?.contentModificationDate ?? Date()

                scannedDocs.append(
                    NoteDocument(
                        id: docId,
                        title: title,
                        tag: tagName,
                        content: content,
                        timestamp: modified,
                        isFavorite: externalFavoritePaths.contains(relativePath),
                        externalRelativePath: relativePath
                    )
                )
            }
        }

        scannedDocs.sort { lhs, rhs in
            if lhs.timestamp != rhs.timestamp {
                return lhs.timestamp > rhs.timestamp
            }
            return (lhs.externalRelativePath ?? lhs.id) < (rhs.externalRelativePath ?? rhs.id)
        }

        watchedExternalDirectories = discoveredDirs
        documents = scannedDocs

        if let selected = selectedNoteId, documents.contains(where: { $0.id == selected }) {
            // Keep existing selection
        } else {
            selectedNoteId = documents.first?.id
        }

        if let current = currentDocument {
            noteContent = NoteContent(text: current.content, lastModified: current.timestamp)
        } else {
            noteContent = NoteContent(text: "", lastModified: Date())
        }
        if let boundStore {
            boundStore._quickNote = noteContent
        }

        refreshExternalWatcher()
    }

    private func refreshExternalWatcher() {
        guard let root = externalFolderURL else {
            stopWatchingExternalFolder()
            return
        }
        let dirs = watchedExternalDirectories.isEmpty ? [root] : watchedExternalDirectories
        var files: [URL] = []
        if let relative = currentDocument?.externalRelativePath {
            files.append(root.appendingPathComponent(relative))
        }
        folderWatcher.watch(directories: dirs, files: files) { [weak self] in
            Task { @MainActor [weak self] in
                self?.scheduleExternalFolderReload()
            }
        }
    }

    private func scheduleExternalFolderReload() {
        guard isUsingExternalFolder else { return }
        externalReloadTask?.cancel()
        let delay = externalReloadDebounce
        externalReloadTask = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self, self.isUsingExternalFolder else { return }
            self.externalReloadTask = nil
            self.reloadExternalFolder()
        }
    }

    private func stopWatchingExternalFolder() {
        externalReloadTask?.cancel()
        externalReloadTask = nil
        folderWatcher.stop()
        watchedExternalDirectories = []
    }

    private func externalURL(for doc: NoteDocument) -> URL? {
        guard let root = externalFolderURL, let relativePath = doc.externalRelativePath else {
            return nil
        }
        return root.appendingPathComponent(relativePath)
    }

    private func uniqueExternalRelativePath(forTitle title: String, subdirectory: String, in root: URL) -> String {
        let baseName = PurahExportPathManager.markdownFileName(title, fallback: "Note")
        let nsName = baseName as NSString
        let stem = nsName.deletingPathExtension
        let ext = nsName.pathExtension.isEmpty ? "md" : nsName.pathExtension

        var attempt = 1
        while true {
            let fileName = attempt == 1 ? "\(stem).\(ext)" : "\(stem)-\(attempt).\(ext)"
            let relative = subdirectory.isEmpty ? fileName : "\(subdirectory)/\(fileName)"
            let candidate = root.appendingPathComponent(relative)
            if !FileManager.default.fileExists(atPath: candidate.path) {
                return relative
            }
            attempt += 1
        }
    }

    public func load() {
        if let savedRetention = storage.codable(forKey: "retentionPeriod", as: PurahRetentionPeriod.self) {
            self.retentionPeriod = savedRetention
        }
        if let savedQuota = storage.codable(forKey: "diskQuota", as: PurahDiskQuota.self) {
            self.diskQuota = savedQuota
        }
        if storage.string(forKey: "autoPrune") != nil {
            self.autoPrune = storage.bool(forKey: "autoPrune")
        }
        self.editorFontFamily = storage.string(forKey: "editorFontFamily") ?? Self.followThemeFontSentinel
        let savedFontSize = storage.double(forKey: "editorFontSize")
        self.editorFontSize = savedFontSize > 0 ? savedFontSize : Self.defaultEditorFontSize

        if isUsingExternalFolder {
            reloadExternalFolder()
            return
        }

        if let saved = storage.codable(forKey: "noteContent", as: NoteContent.self) {
            self.noteContent = saved
        }
        if let decoded = fileStorage.loadIndex([NoteDocument].self) {
            self.documents = decoded
        }
    }

    public func save() {
        saveToDisk()
    }

    /// Flushes pending edits only when something was actually dirtied since the
    /// last disk write. Used by `QuickNoteDrawerView.onDisappear` so casually
    /// switching away from Notes never blocks the main thread on atomic file IO.
    public func saveIfDirty() {
        guard coalescedSaveTask != nil || hasPendingDiskWrite || !dirtyExternalNoteIds.isEmpty || isDirty else {
            return
        }
        saveToDisk()
    }

    /// Flushes everything to disk immediately.
    public func saveToDisk() {
        coalescedSaveTask?.cancel()
        coalescedSaveTask = nil
        hasPendingDiskWrite = false
        writeToDisk()
    }

    /// Coalesces rapid edits into one disk write. Used by the typing path so a
    /// burst of keystrokes produces a single flush instead of one per key.
    public func scheduleSave(after delay: Duration = .milliseconds(400)) {
        hasPendingDiskWrite = true
        if !isDirty {
            isDirty = true
        }
        coalescedSaveTask?.cancel()
        coalescedSaveTask = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self else { return }
            self.coalescedSaveTask = nil
            self.hasPendingDiskWrite = false
            self.writeToDisk()
        }
    }

    private func writeToDisk() {
        if isDirty {
            isDirty = false
        }
        storage.set(isPreviewMode, forKey: "isPreviewMode")
        storage.setCodable(retentionPeriod, forKey: "retentionPeriod")
        storage.setCodable(diskQuota, forKey: "diskQuota")
        storage.set(autoPrune, forKey: "autoPrune")
        storage.set(editorFontFamily, forKey: "editorFontFamily")
        storage.set(editorFontSize, forKey: "editorFontSize")

        if let externalRoot = externalFolderURL {
            // CRITICAL SAFETY: External folder mode is strictly non-destructive.
            // Only write files explicitly edited or created inside Purah, never
            // overwrite built-in index.json, and NEVER call removeStaleMarkdown.
            storage.setCodable(externalFavoritePaths, forKey: StorageKeys.externalFavoritePaths)
            guard !dirtyExternalNoteIds.isEmpty else { return }
            let dirtyIds = dirtyExternalNoteIds
            dirtyExternalNoteIds.removeAll()
            for doc in documents where dirtyIds.contains(doc.id) {
                guard let relativePath = doc.externalRelativePath else { continue }
                let targetURL = externalRoot.appendingPathComponent(relativePath)
                let parentDir = targetURL.deletingLastPathComponent()
                try? FileManager.default.createDirectory(at: parentDir, withIntermediateDirectories: true)
                try? doc.content.data(using: .utf8)?.write(to: targetURL, options: .atomic)
            }
            return
        }

        storage.setCodable(noteContent, forKey: "noteContent")
        storage.setCodable(availableTags, forKey: "availableTags")

        // 1. Atomic index.json
        fileStorage.saveIndex(documents)

        // 2. One Markdown file per note, grouped into a directory per tag
        for tag in availableTags {
            let dir = fileStorage.dataDirectory.appendingPathComponent(tag.name, isDirectory: true)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }

        var written: Set<URL> = []
        let urls = resolvedFileURLs()
        for doc in documents {
            let dir = directory(for: doc)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            guard let url = urls[doc.id] else { continue }
            try? doc.content.data(using: .utf8)?.write(to: url, options: .atomic)
            written.insert(url.standardizedFileURL)
        }
        removeStaleMarkdown(keeping: written)
    }

    public func setEditorFontFamily(_ family: String) {
        editorFontFamily = family
        storage.set(family, forKey: "editorFontFamily")
    }

    public func setEditorFontSize(_ size: Double) {
        let clampedSize = min(max(size, Self.minEditorFontSize), Self.maxEditorFontSize)
        editorFontSize = clampedSize
        storage.set(clampedSize, forKey: "editorFontSize")
    }

    /// Each note's file, with colliding titles kept apart.
    ///
    /// The file is named after the title, and the title is the note's `#`
    /// heading — so two notes called "Ideas" in the same tag resolved to the
    /// same path and the second write silently replaced the first. Every
    /// duplicate now carries its id, which is stable across launches and does
    /// not depend on which note happens to be first in the list.
    private func resolvedFileURLs() -> [String: URL] {
        var counts: [URL: Int] = [:]
        for doc in documents {
            counts[fileURL(for: doc).standardizedFileURL, default: 0] += 1
        }
        var result: [String: URL] = [:]
        for doc in documents {
            let url = fileURL(for: doc)
            if counts[url.standardizedFileURL, default: 0] > 1 {
                let name = url.lastPathComponent as NSString
                let stem = name.deletingPathExtension
                result[doc.id] = directory(for: doc).appendingPathComponent(
                    "\(stem)-\(doc.id.prefix(8)).\(name.pathExtension)"
                )
            } else {
                result[doc.id] = url
            }
        }
        return result
    }

    /// Whether any Markdown note file is on disk, at the root or under a tag.
    private static func containsMarkdown(in directory: URL) -> Bool {
        guard let enumerator = FileManager.default.enumerator(
            at: directory,
            includingPropertiesForKeys: nil
        ) else { return false }
        for case let url as URL in enumerator where url.pathExtension.lowercased() == "md" {
            return true
        }
        return false
    }

    /// Deletes `.md` files this index no longer points at.
    ///
    /// The file is named after the title, and the title follows the note's `#`
    /// heading — so renaming the heading (or moving a note to another tag)
    /// changed the path and left the old file behind, and one note became two
    /// Markdown files in Finder. Writing alone can never clean that up, so the
    /// directory is reconciled against what was just written.
    private func removeStaleMarkdown(keeping written: Set<URL>) {
        // Never sweep an external Markdown vault under any circumstance.
        guard !isUsingExternalFolder else { return }
        // The list in memory is what the index said. If the index could not be
        // read, that list is a placeholder and "not written this pass" means
        // nothing — sweeping from it deleted every note on the machine.
        guard !sweepDisabled else { return }
        let manager = FileManager.default
        var directories = [fileStorage.dataDirectory]
        if let children = try? manager.contentsOfDirectory(
            at: fileStorage.dataDirectory,
            includingPropertiesForKeys: [.isDirectoryKey]
        ) {
            directories += children.filter {
                (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
            }
        }
        for directory in directories {
            guard let names = try? manager.contentsOfDirectory(atPath: directory.path) else { continue }
            for name in names where name.hasSuffix(".md") {
                let url = directory.appendingPathComponent(name).standardizedFileURL
                if !written.contains(url) {
                    try? manager.removeItem(at: url)
                }
            }
        }
    }

    /// Untagged notes live at the root of `data/`; a tag is a subdirectory, so
    /// the Markdown tree still reads like a folder of notes in Finder.
    private func directory(for doc: NoteDocument) -> URL {
        doc.tag.isEmpty
            ? fileStorage.dataDirectory
            : fileStorage.dataDirectory.appendingPathComponent(doc.tag, isDirectory: true)
    }

    private func fileURL(for doc: NoteDocument) -> URL {
        directory(for: doc).appendingPathComponent(
            PurahExportPathManager.markdownFileName(doc.title, fallback: doc.id)
        )
    }

    public func updateText(_ newText: String) {
        noteContent.text = newText
        noteContent.lastModified = Date()

        if let doc = currentDocument {
            updateNoteContent(id: doc.id, content: newText)
        } else {
            saveToDisk()
            if let boundStore {
                boundStore._quickNote = noteContent
            }
        }
    }

    public func updateNoteContent(id: String, content: String) {
        guard let idx = documents.firstIndex(where: { $0.id == id }) else { return }
        documents[idx].content = content
        documents[idx].timestamp = Date()
        let fallbackTitle: String
        if let relativePath = documents[idx].externalRelativePath {
            fallbackTitle = ((relativePath as NSString).lastPathComponent as NSString).deletingPathExtension
        } else {
            fallbackTitle = documents[idx].title
        }
        documents[idx].title = NoteDocument.deriveTitle(from: content, fallback: fallbackTitle)

        if isUsingExternalFolder {
            dirtyExternalNoteIds.insert(id)
        }

        noteContent.text = content
        noteContent.lastModified = documents[idx].timestamp

        // Typing path: never block the keystroke on disk IO.
        scheduleSave()
        if let boundStore {
            boundStore._quickNote = noteContent
        }
    }

    public func createNote(title: String? = nil, tag: String = "", content: String = "") -> NoteDocument {
        let docTitle = title ?? NoteDocument.deriveTitle(from: content, fallback: "New Note")
        let doc: NoteDocument
        if let externalRoot = externalFolderURL {
            let trimmedTag = tag.trimmingCharacters(in: .whitespacesAndNewlines)
            let subdirectory = (trimmedTag.isEmpty || trimmedTag == Self.externalRootTag) ? "" : trimmedTag
            let relativePath = uniqueExternalRelativePath(forTitle: docTitle, subdirectory: subdirectory, in: externalRoot)
            let effectiveTag = subdirectory.isEmpty ? Self.externalRootTag : subdirectory
            doc = NoteDocument(
                id: "ext:\(relativePath)",
                title: docTitle,
                tag: effectiveTag,
                content: content,
                timestamp: Date(),
                isFavorite: false,
                externalRelativePath: relativePath
            )
            dirtyExternalNoteIds.insert(doc.id)
        } else {
            doc = NoteDocument(
                title: docTitle,
                tag: tag,
                content: content,
                timestamp: Date(),
                isFavorite: false
            )
        }
        documents.insert(doc, at: 0)
        selectedNoteId = doc.id
        noteContent.text = content
        noteContent.lastModified = doc.timestamp
        isPreviewMode = !content.isEmpty

        saveToDisk()
        if isUsingExternalFolder {
            refreshExternalWatcher()
        }
        if let boundStore {
            boundStore._quickNote = noteContent
        }
        return doc
    }

    /// Fast scratchpad capture (`⌘N` / header `+`): reuses the currently selected note
    /// if it is already blank in the target tag (preventing duplicate empty files),
    /// otherwise flushes pending edits and creates a fresh note in the active tag.
    @discardableResult
    public func captureQuickNote(tag: String? = nil) -> NoteDocument {
        let targetTag = tag ?? currentDocument?.tag ?? ""
        if isFinding {
            isFinding = false
            findIndex = 0
            findFocusNonce = 0
        }
        if let current = currentDocument,
           current.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           (tag == nil || current.tag == targetTag) {
            selectedNoteId = current.id
            return current
        }
        saveIfDirty()
        return createNote(tag: targetTag)
    }

    /// Cycles to the previous (`-1`) or next (`+1`) note in `documents` (`⌘⇧[` / `⌘⇧]`).
    @discardableResult
    public func selectAdjacentNote(delta: Int) -> NoteDocument? {
        guard !documents.isEmpty else { return nil }
        saveIfDirty()
        let currentIndex: Int
        if let id = selectedNoteId, let idx = documents.firstIndex(where: { $0.id == id }) {
            currentIndex = idx
        } else {
            currentIndex = 0
        }
        let nextIndex = (currentIndex + delta + documents.count) % documents.count
        let target = documents[nextIndex]
        selectedNoteId = target.id
        return target
    }

    public func deleteNote(id: String) {
        guard let idx = documents.firstIndex(where: { $0.id == id }) else { return }

        if isUsingExternalFolder {
            let removed = documents.remove(at: idx)
            dirtyExternalNoteIds.remove(id)
            if let relativePath = removed.externalRelativePath {
                externalFavoritePaths.remove(relativePath)
                if let url = externalURL(for: removed) {
                    try? FileManager.default.removeItem(at: url)
                }
            }
        } else {
            // Resolve the path while the note is still in the list: a duplicate
            // title's file carries an id suffix that only exists in that context.
            let removedURL = resolvedFileURLs()[id]
            let removed = documents.remove(at: idx)

            // Remove disk file if it exists
            try? FileManager.default.removeItem(at: removedURL ?? fileURL(for: removed))
        }

        if selectedNoteId == id {
            selectedNoteId = documents.first?.id
        }

        if let current = currentDocument {
            noteContent.text = current.content
            noteContent.lastModified = current.timestamp
        } else {
            noteContent.text = ""
        }

        saveToDisk()
        if let boundStore {
            boundStore._quickNote = noteContent
        }
    }

    public func toggleFavorite(id: String) {
        guard let idx = documents.firstIndex(where: { $0.id == id }) else { return }
        documents[idx].isFavorite.toggle()
        if isUsingExternalFolder, let relativePath = documents[idx].externalRelativePath {
            if documents[idx].isFavorite {
                externalFavoritePaths.insert(relativePath)
            } else {
                externalFavoritePaths.remove(relativePath)
            }
        }
        saveToDisk()
    }

    // MARK: - Tags

    /// The palette tags are drawn from. A tag's colour is its identity in the
    /// drawer — the dot is the only thing shown — so these have to stay
    /// distinguishable from each other and from the pod's own yellow.
    public static let tagPalette: [String] = [
        "#8E8E93", "#0A84FF", "#30D158", "#FF9F0A",
        "#FF375F", "#BF5AF2", "#64D2FF", "#FFD60A"
    ]

    public static let defaultTags: [NoteTag] = [
        NoteTag(name: "General", colorHex: "#8E8E93"),
        NoteTag(name: "Work", colorHex: "#0A84FF"),
        NoteTag(name: "Ideas", colorHex: "#FFD60A"),
        NoteTag(name: "Snippets", colorHex: "#BF5AF2")
    ]

    @discardableResult
    public func addTag(name: String, colorHex: String) -> NoteTag? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !availableTags.contains(where: { $0.name == trimmed }) else { return nil }
        let tag = NoteTag(name: trimmed, colorHex: colorHex)
        availableTags.append(tag)
        saveToDisk()
        return tag
    }

    /// Removing a tag never removes a note: its notes simply become untagged.
    public func deleteTag(name: String) {
        guard let idx = availableTags.firstIndex(where: { $0.name == name }) else { return }
        availableTags.remove(at: idx)
        if !isUsingExternalFolder {
            for i in documents.indices where documents[i].tag == name {
                documents[i].tag = ""
            }
        }
        saveToDisk()
    }

    public func setTag(_ name: String?, for noteId: String) {
        guard let idx = documents.firstIndex(where: { $0.id == noteId }) else { return }
        if let externalRoot = externalFolderURL,
           let oldRelative = documents[idx].externalRelativePath {
            let trimmed = (name ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let targetSubdir = (trimmed.isEmpty || trimmed == Self.externalRootTag) ? "" : trimmed
            let fileName = (oldRelative as NSString).lastPathComponent
            let newRelative = targetSubdir.isEmpty ? fileName : "\(targetSubdir)/\(fileName)"
            guard newRelative != oldRelative else { return }

            let sourceURL = externalRoot.appendingPathComponent(oldRelative)
            let destURL = externalRoot.appendingPathComponent(newRelative)
            guard !FileManager.default.fileExists(atPath: destURL.path) else { return }

            // Flush any pending edit before moving.
            if dirtyExternalNoteIds.contains(noteId) {
                saveToDisk()
            }
            try? FileManager.default.createDirectory(
                at: destURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            do {
                try FileManager.default.moveItem(at: sourceURL, to: destURL)
                let wasFavorite = documents[idx].isFavorite
                let wasSelected = selectedNoteId == noteId
                let newId = "ext:\(newRelative)"
                let effectiveTag = targetSubdir.isEmpty ? Self.externalRootTag : targetSubdir
                documents[idx] = NoteDocument(
                    id: newId,
                    title: documents[idx].title,
                    tag: effectiveTag,
                    content: documents[idx].content,
                    timestamp: documents[idx].timestamp,
                    isFavorite: wasFavorite,
                    externalRelativePath: newRelative
                )
                if externalFavoritePaths.remove(oldRelative) != nil {
                    externalFavoritePaths.insert(newRelative)
                }
                if wasSelected {
                    selectedNoteId = newId
                }
                saveToDisk()
                refreshExternalWatcher()
            } catch {
                // Leave file untouched if move fails.
            }
            return
        }

        documents[idx].tag = name ?? ""
        saveToDisk()
    }

    public func tagCount(_ name: String) -> Int {
        documents.filter { $0.tag == name }.count
    }

    public func clear() {
        if let doc = currentDocument {
            updateNoteContent(id: doc.id, content: "")
        } else {
            noteContent.text = ""
            noteContent.lastModified = Date()
            saveToDisk()
            if let boundStore {
                boundStore._quickNote = noteContent
            }
        }
    }

    /// Removes non-favorite notes, deletes their .md files from fileStorage.dataDirectory,
    /// and ensures at least one note remains under the Star Protection Immunity Rule.
    /// No-op in external folder mode so unmanaged vault files can never be bulk-deleted.
    public func clearNonFavoriteNotes() {
        guard !isUsingExternalFolder else { return }
        let urls = resolvedFileURLs()
        let nonFavorites = documents.filter { !$0.isFavorite }
        for doc in nonFavorites {
            if let url = urls[doc.id] { try? FileManager.default.removeItem(at: url) }
        }
        documents.removeAll { !$0.isFavorite }
        if documents.isEmpty {
            let scratchpad = NoteDocument(
                id: "initial-scratchpad",
                title: "Quick Scratchpad",
                content: "",
                timestamp: Date(),
                isFavorite: false
            )
            documents = [scratchpad]
        }
        if let id = selectedNoteId, !documents.contains(where: { $0.id == id }) {
            selectedNoteId = documents.first?.id
        }
        if let current = currentDocument {
            noteContent.text = current.content
            noteContent.lastModified = current.timestamp
        } else {
            noteContent.text = ""
            noteContent.lastModified = Date()
        }
        saveToDisk()
        if let boundStore {
            boundStore._quickNote = noteContent
        }
    }

    public func mount(store: PurahWorkspaceStore) {
        self.boundStore = store
        if isUsingExternalFolder {
            reloadExternalFolder()
        } else if !store._quickNote.text.isEmpty && self.documents.isEmpty {
            _ = createNote(title: "Quick Scratchpad", content: store._quickNote.text)
        }
    }

    public func unmount(store: PurahWorkspaceStore) {
        saveToDisk()
        stopWatchingExternalFolder()
        if boundStore === store {
            boundStore = nil
        }
    }

    // MARK: - Markdown Formatting Helpers
    public func toggleChecklist(at lineIndex: Int) {
        guard let doc = currentDocument else { return }
        let lines = doc.content.components(separatedBy: "\n")
        guard lines.indices.contains(lineIndex) else { return }

        var modifiedLines = lines
        let targetLine = lines[lineIndex]
        if let toggled = QuickNotesMarkdownHelper.togglingChecklist(in: targetLine) {
            modifiedLines[lineIndex] = toggled
        }

        let newContent = modifiedLines.joined(separator: "\n")
        updateNoteContent(id: doc.id, content: newContent)
    }
}
