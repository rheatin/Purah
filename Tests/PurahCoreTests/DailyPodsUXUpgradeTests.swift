// Tests/PurahCoreTests/DailyPodsUXUpgradeTests.swift
import Testing
import Foundation
import AppKit
import SwiftUI
@testable import PurahCore
@testable import PurahUI

@Suite("Daily Pods UX Upgrades (Clipboard, Quick Notes, Drop Shelf)", .serialized)
@MainActor
struct DailyPodsUXUpgradeTests {

    // MARK: - Helpers

    private func makeIsolatedShelfState(
        tag: String
    ) throws -> (state: ShelfPluginState, tempDir: URL, cleanup: () -> Void) {
        let suiteName = TestDefaults.uniqueName("DailyPodsShelf_\(tag)")
        let defaults = TestDefaults.make(suiteName)
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("daily-pods-shelf-\(tag)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)

        let storage = ScopedPluginStorage(pluginId: "shelf-\(tag)", defaults: defaults)
        let fileStorage = PurahPluginFileStorage(pluginId: "shelf-\(tag)", customBaseDirectory: tempDir)
        let state = ShelfPluginState(storage: storage, fileStorage: fileStorage)
        state.clearAllIncludingFavorites()
        return (state, tempDir, {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: tempDir)
        })
    }

    private func makeIsolatedNotesState(
        tag: String
    ) throws -> (state: NotesPluginState, tempDir: URL, cleanup: () -> Void) {
        let suiteName = TestDefaults.uniqueName("DailyPodsNotes_\(tag)")
        let defaults = TestDefaults.make(suiteName)
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("daily-pods-notes-\(tag)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)

        let storage = ScopedPluginStorage(pluginId: "notes-\(tag)", defaults: defaults)
        let fileStorage = PurahPluginFileStorage(pluginId: "notes-\(tag)", customBaseDirectory: tempDir)
        let state = NotesPluginState(storage: storage, fileStorage: fileStorage)
        return (state, tempDir, {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: tempDir)
        })
    }

    private func makeIsolatedContext(store: PurahWorkspaceStore, podIndex: Int = 0) -> PurahPluginContext {
        PurahPluginContext(
            pod: store.pods[podIndex],
            edge: .left,
            railWidth: 8,
            slotHeight: 160,
            drawerWidth: 360,
            isExpanded: true,
            isPinned: false,
            accentColor: .orange,
            palette: ThemeManager.shared.palette,
            store: store,
            requestExpand: {},
            requestDismiss: {},
            togglePin: {}
        )
    }

    // MARK: - 1. Clipboard UX Upgrades

    @Test("ClipboardItem formats CSS rgb/rgba snippets and compact relative age labels")
    func clipboardColorCSSAndRelativeAge() {
        let opaqueColor = ClipboardItem(type: .color(hex: "#FF8000", red: 1.0, green: 128.0 / 255.0, blue: 0.0, alpha: 1.0))
        #expect(opaqueColor.cssColorSnippet == "rgb(255, 128, 0)")

        let alphaColor = ClipboardItem(type: .color(hex: "#FF8000", red: 1.0, green: 0.5, blue: 0.0, alpha: 0.5))
        #expect(alphaColor.cssColorSnippet == "rgba(255, 128, 0, 0.50)")

        let textClip = ClipboardItem(type: .text("hello"))
        #expect(textClip.cssColorSnippet == nil)

        let now = Date(timeIntervalSince1970: 1_700_000_000)
        #expect(ClipboardItem(type: .text("future"), timestamp: now.addingTimeInterval(30)).relativeAgeLabel(relativeTo: now) == "now")
        #expect(ClipboardItem(type: .text("just-now"), timestamp: now.addingTimeInterval(-15)).relativeAgeLabel(relativeTo: now) == "now")
        #expect(ClipboardItem(type: .text("mins"), timestamp: now.addingTimeInterval(-300)).relativeAgeLabel(relativeTo: now) == "5m")
        #expect(ClipboardItem(type: .text("hours"), timestamp: now.addingTimeInterval(-7_200)).relativeAgeLabel(relativeTo: now) == "2h")
        #expect(ClipboardItem(type: .text("days"), timestamp: now.addingTimeInterval(-259_200)).relativeAgeLabel(relativeTo: now) == "3d")
        #expect(ClipboardItem(type: .text("weeks"), timestamp: now.addingTimeInterval(-1_209_600)).relativeAgeLabel(relativeTo: now) == "2w")
    }

    @Test("ClipboardPluginState keyboard navigation, quick slots, favorite toggle, and delete advance selection")
    func clipboardKeyboardSelectionAndQuickActions() {
        let suiteName = TestDefaults.uniqueName("DailyPodsClipState")
        let defaults = TestDefaults.make(suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let (service, cleanup) = SystemClipboardSyncService.createIsolatedTestService()
        defer { cleanup() }

        let clip1 = ClipboardItem(id: "c1", type: .text("First alpha snippet"))
        let clip2 = ClipboardItem(id: "c2", type: .color(hex: "#33AAFF", red: 0.2, green: 0.67, blue: 1.0, alpha: 1.0))
        let clip3 = ClipboardItem(id: "c3", type: .text("Second beta snippet"))
        service.addItem(clip1)
        service.addItem(clip2)
        service.addItem(clip3)

        let storage = ScopedPluginStorage(pluginId: "clipboard-ux-test", defaults: defaults)
        let state = ClipboardPluginState(storage: storage, service: service)
        // History is newest-first: [c3, c2, c1]
        #expect(state.filteredItems.map(\.id) == ["c3", "c2", "c1"])

        state.openSearch()
        #expect(state.isSearchPresented)
        #expect(state.selectedItemId == "c3")

        let beforeNonce = state.keyboardScrollNonce
        #expect(state.selectOffset(1)?.id == "c2")
        #expect(state.keyboardScrollNonce == beforeNonce + 1)
        #expect(state.selectOffset(10)?.id == "c1")
        #expect(state.selectOffset(-1)?.id == "c2")

        // Filter summary reflects category and query cleanly
        state.selectedFilter = .color
        state.searchText = "33AA"
        state.syncSelectionForActiveFilter()
        #expect(state.activeFilterSummary.contains("33AA"))
        #expect(state.selectedItemId == "c2")

        state.clearFilters()
        state.syncSelectionForActiveFilter()
        #expect(state.activeFilterSummary.isEmpty)

        // Quick slot copy (1-based) without touching global pasteboard
        let slot1 = state.copyFilteredItem(at: 1, writeToPasteboard: false)
        #expect(slot1?.id == "c3")
        #expect(state.copyFilteredItem(at: 99, writeToPasteboard: false) == nil)

        // Toggle favorite on selected
        let starred = state.toggleFavoriteForSelected()
        #expect(starred?.isFavorite == true)

        // Delete advances selection to next remaining item
        state.selectedItemId = "c2"
        let deletedId = state.deleteSelectedItem()
        #expect(deletedId == "c2")
        #expect(state.selectedItemId == "c1")

        state.closeSearch()
        #expect(!state.isSearchPresented)
    }

    @Test("ClipboardHoverPreviewController screen hit-test includes right/top bezel edges and clamps sidecar frame")
    func hoverPreviewScreenHitTestAndSidecarClamping() {
        let secondaryFrame = NSRect(x: 1920, y: 0, width: 2560, height: 1440)
        // Exact maxX / maxY edge coordinates missed by NSRect.contains must succeed
        #expect(ClipboardHoverPreviewController.screenFrameContainsCursor(secondaryFrame, cursor: NSPoint(x: 4480, y: 720)))
        #expect(ClipboardHoverPreviewController.screenFrameContainsCursor(secondaryFrame, cursor: NSPoint(x: 3000, y: 1440)))
        #expect(!ClipboardHoverPreviewController.screenFrameContainsCursor(secondaryFrame, cursor: NSPoint(x: 100, y: 720)))

        let visibleRect = NSRect(x: 0, y: 0, width: 1440, height: 900)
        let leftFrame = ClipboardHoverPreviewController.computeSidecarFrame(
            fittingSize: NSSize(width: 340, height: 220),
            visibleRect: visibleRect,
            edge: .left,
            drawerWidth: 360,
            anchorY: 50
        )
        #expect(leftFrame.minX == 364)
        #expect(leftFrame.minY >= 10)
        #expect(leftFrame.maxY <= visibleRect.maxY - 10)

        let rightFrame = ClipboardHoverPreviewController.computeSidecarFrame(
            fittingSize: NSSize(width: 340, height: 220),
            visibleRect: visibleRect,
            edge: .right,
            drawerWidth: 360,
            anchorY: 890
        )
        #expect(rightFrame.maxX <= visibleRect.maxX - 360)
        #expect(rightFrame.maxY <= visibleRect.maxY - 10)
    }

    // MARK: - 2. Quick Notes UX Upgrades

    @Test("NoteText.checklistCounts counts GFM tasks accurately across bullet styles and indentation")
    func notesChecklistCounts() {
        let sample = """
        # Sprint
        - [x] Ship clipboard shortcuts
          * [ ] Polish Drop Shelf
        + [X] Verify build
        - Regular bullet [not a task]
        Plain prose with [x] inside
        """
        let counts = NoteText.checklistCounts(in: sample)
        #expect(counts.completed == 2)
        #expect(counts.total == 3)
        #expect(NoteText.checklistCounts(in: "No brackets here").total == 0)
    }

    @Test("NoteSearch.contextSnippet strips Markdown prefixes and windows long matching lines")
    func notesSearchContextSnippet() {
        let md = """
        # Weekly Plan
        - [ ] Coordinate the Purah release checklist with engineering and design
        """
        let snippet = NoteSearch.contextSnippet(for: "release checklist", in: md, maxLength: 40)
        #expect(snippet != nil)
        #expect(snippet?.contains("release checklist") == true)
        #expect(snippet?.hasPrefix("- [ ]") == false)

        let headingSnippet = NoteSearch.contextSnippet(for: "Weekly", in: md, maxLength: 60)
        #expect(headingSnippet == "Weekly Plan")
        #expect(NoteSearch.contextSnippet(for: "missing-term", in: md) == nil)
    }

    @Test("NotesPluginState multi-token relevance search, quick capture reuse, adjacent cycling, and dirty flag")
    func notesStateSearchCaptureCyclingAndDirty() throws {
        let (state, _, cleanup) = try makeIsolatedNotesState(tag: "ux")
        defer { cleanup() }

        let bodyMatch = state.createNote(title: "Random Scratch", tag: "work", content: "Discussed release checklist in standup")
        let titleMatch = state.createNote(title: "Release Checklist", tag: "work", content: "Items to verify")
        state.toggleFavorite(id: titleMatch.id)

        // Multi-token + relevance ranking puts exact title match ahead of content-only match
        let ranked = state.searchNotes(query: "release checklist")
        #expect(ranked.map(\.id) == [titleMatch.id, bodyMatch.id])

        // Dirty flag flips true on scheduleSave and clears on saveIfDirty
        #expect(!state.isDirty)
        state.updateNoteContent(id: titleMatch.id, content: "Updated items")
        state.scheduleSave(after: .seconds(60))
        #expect(state.isDirty)
        state.saveIfDirty()
        #expect(!state.isDirty)

        // captureQuickNote creates fresh note when current has content, then reuses blank note
        let captured1 = state.captureQuickNote(tag: "work")
        #expect(captured1.id != titleMatch.id)
        #expect(captured1.content.isEmpty)
        let countAfterFirst = state.documents.count
        let captured2 = state.captureQuickNote(tag: "work")
        #expect(captured2.id == captured1.id)
        #expect(state.documents.count == countAfterFirst)

        // Adjacent note cycling wraps cleanly in both directions
        let startId = state.selectedNoteId
        let next = state.selectAdjacentNote(delta: 1)
        #expect(next != nil && next?.id != startId)
        let back = state.selectAdjacentNote(delta: -1)
        #expect(back?.id == startId)
    }

    @Test("QuickNotesPlugin append_note handoff appends to active note with spacing")
    func notesAppendHandoffTarget() throws {
        let suiteName = TestDefaults.uniqueName("DailyPodsNotesHandoff")
        let defaults = TestDefaults.make(suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let (state, _, cleanup) = try makeIsolatedNotesState(tag: "handoff")
        defer { cleanup() }

        let store = PurahWorkspaceStore(userDefaults: defaults)
        let context = makeIsolatedContext(store: store)
        let plugin = QuickNotesPlugin(state: state)

        let existing = state.createNote(title: "Meeting", content: "Agenda:")
        state.selectedNoteId = existing.id

        let payload = PurahHandoffPayload.text("Action item 1", title: "Clip", sourcePluginId: "clipboard")
        #expect(plugin.receiveHandoff(payload, targetId: "append_note", context: context))
        #expect(state.currentDocument?.content == "Agenda:\n\nAction item 1")
    }

    @Test("PurahNotesNSTextView toggles wrap formatting, toggles/promotes checklists, and smart-pastes URLs")
    func notesEditorToggleWrapChecklistAndSmartPaste() {
        let textStorage = NSTextStorage()
        let layoutManager = NSLayoutManager()
        let textContainer = NSTextContainer(containerSize: NSSize(width: 320, height: 10_000))
        layoutManager.addTextContainer(textContainer)
        textStorage.addLayoutManager(layoutManager)
        let textView = PurahNotesNSTextView(frame: NSRect(x: 0, y: 0, width: 320, height: 200), textContainer: textContainer)

        // Wrap and unwrap bold (**)
        textView.string = "hello world"
        textView.setSelectedRange(NSRange(location: 0, length: 5))
        textView.wrapSelectedText(prefix: "**", suffix: "**")
        #expect(textView.string == "**hello** world")
        #expect(textView.selectedRange() == NSRange(location: 2, length: 5))

        // Second call unwraps cleanly
        textView.wrapSelectedText(prefix: "**", suffix: "**")
        #expect(textView.string == "hello world")
        #expect(textView.selectedRange() == NSRange(location: 0, length: 5))

        // Strikethrough unwrap when selection encloses markers
        textView.string = "~~done~~"
        textView.setSelectedRange(NSRange(location: 0, length: 8))
        textView.wrapSelectedText(prefix: "~~", suffix: "~~")
        #expect(textView.string == "done")

        // Checklist promotion & toggle across plain, bullet, and task lines
        textView.string = "  Plain line\n- Bullet item\n- [ ] Open task"
        textView.setSelectedRange(NSRange(location: 0, length: (textView.string as NSString).length))
        textView.toggleChecklistOnSelectedLines()
        #expect(textView.string == "  - [ ] Plain line\n- [ ] Bullet item\n- [x] Open task")

        // Empty trailing line inserts checklist prefix
        textView.string = "First\n"
        textView.setSelectedRange(NSRange(location: 6, length: 0))
        textView.toggleChecklistOnSelectedLines()
        #expect(textView.string == "First\n- [ ] ")

        // Smart URL paste over selected label text
        #expect(
            PurahNotesNSTextView.markdownLinkForSmartPaste(
                pastedString: "https://apple.com/macos",
                selectedText: "macOS"
            ) == "[macOS](https://apple.com/macos)"
        )
        #expect(
            PurahNotesNSTextView.markdownLinkForSmartPaste(
                pastedString: "not a url",
                selectedText: "macOS"
            ) == nil
        )
        #expect(
            PurahNotesNSTextView.markdownLinkForSmartPaste(
                pastedString: "https://apple.com",
                selectedText: "https://existing.com"
            ) == nil
        )
        #expect(
            PurahNotesNSTextView.markdownLinkForSmartPaste(
                pastedString: "https://apple.com",
                selectedText: "line1\nline2"
            ) == nil
        )
    }

    // MARK: - 3. Drop Shelf UX Upgrades

    @Test("ShelfFileItem decodes legacy JSON without sizeBytes and preserves sizeBytes when encoded")
    func shelfFileItemSizeBytesCodableBackwardsCompatibility() throws {
        let legacyJSON = """
        {
            "id": "legacy-1",
            "name": "report.pdf",
            "sizeDescription": "12 KB",
            "fileExtension": "pdf",
            "timestamp": 1700000000,
            "isFavorite": false,
            "ingestMode": "link"
        }
        """
        let decodedLegacy = try JSONDecoder().decode(ShelfFileItem.self, from: Data(legacyJSON.utf8))
        #expect(decodedLegacy.sizeBytes == nil)
        #expect(decodedLegacy.effectiveByteCount == 0)

        let modern = ShelfFileItem(
            id: "modern-1",
            name: "archive.zip",
            sizeDescription: "4 KB",
            sizeBytes: 4_096,
            fileExtension: "zip"
        )
        let roundTripped = try JSONDecoder().decode(ShelfFileItem.self, from: try JSONEncoder().encode(modern))
        #expect(roundTripped.sizeBytes == 4_096)
        #expect(roundTripped.effectiveByteCount == 4_096)
    }

    @Test("ShelfPluginState tracks file sizes, batch selection actions, pasteboard copy, and safe removeSelectedFiles")
    func shelfBatchSelectionSizeCopyAndRemove() throws {
        let (state, tempDir, cleanup) = try makeIsolatedShelfState(tag: "batch")
        defer { cleanup() }

        let fileA = tempDir.appendingPathComponent("alpha.txt")
        let fileB = tempDir.appendingPathComponent("beta.txt")
        let fileC = tempDir.appendingPathComponent("gamma.txt")
        try Data(repeating: 0x41, count: 1_500).write(to: fileA)
        try Data(repeating: 0x42, count: 2_500).write(to: fileB)
        try Data(repeating: 0x43, count: 4_000).write(to: fileC)

        let itemA = try #require(state.addFile(url: fileA, mode: .link))
        let itemB = try #require(state.addFile(url: fileB, mode: .link))
        let itemC = try #require(state.addFile(url: fileC, mode: .moved))

        #expect(state.totalByteCount == 8_000)
        #expect(state.movedCount == 1)
        #expect(state.batchExportByteCount == 8_000)
        #expect(!state.batchExportSizeDescription.isEmpty)

        // Toggle select all on and off
        #expect(state.toggleSelectAll() == true)
        #expect(state.selectedFileIds.count == 3)
        #expect(state.selectedByteCount == 8_000)
        #expect(state.toggleSelectAll() == false)
        #expect(state.selectedFileIds.isEmpty)

        // Select subset (A + B)
        state.toggleSelection(id: itemA.id)
        state.toggleSelection(id: itemB.id)
        #expect(state.selectedByteCount == 4_000)
        #expect(!state.selectedSizeDescription.isEmpty)
        #expect(state.revealURLsForBatch().count == 2)

        // Copy selected files to isolated pasteboard (never touches NSPasteboard.general)
        let isolatedPB = NSPasteboard(name: .init("purah.test.shelf.\(UUID().uuidString)"))
        defer { isolatedPB.releaseGlobally() }
        let copiedURLs = state.copyFilesToPasteboard(pasteboard: isolatedPB)
        #expect(copiedURLs.count == 2)
        let pastedURLs = isolatedPB.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]
        #expect(pastedURLs?.count == 2)

        // Star all selected, then unstar all selected
        #expect(state.toggleFavoriteForSelected() == true)
        #expect(state.starredCount == 2)
        #expect(state.allSelectedAreFavorite)
        #expect(state.toggleFavoriteForSelected() == false)
        #expect(state.starredCount == 0)

        // Remove only selected files (A + B), preserving C
        let removed = state.removeSelectedFiles()
        #expect(Set(removed) == Set([itemA.id, itemB.id]))
        #expect(state.files.map(\.id) == [itemC.id])
        #expect(state.selectedFileIds.isEmpty)

        // Refusing to delete moved file when recycleHandler fails keeps row visible
        struct RecycleError: Error {}
        state.recycleHandler = { _ in throw RecycleError() }
        state.selectSingle(id: itemC.id)
        let failedRemove = state.removeSelectedFiles()
        #expect(failedRemove.isEmpty)
        #expect(state.files.map(\.id) == [itemC.id])
    }

    @Test("ShelfStashDropDelegate ingests pasteboard file URLs and text snippets cleanly for Cmd+V paste")
    func shelfPasteboardIngestion() throws {
        let (state, tempDir, cleanup) = try makeIsolatedShelfState(tag: "paste")
        defer { cleanup() }

        let isolatedPB = NSPasteboard(name: .init("purah.test.shelf.paste.\(UUID().uuidString)"))
        defer { isolatedPB.releaseGlobally() }

        let sampleURL = tempDir.appendingPathComponent("stashed.md")
        try Data("# Note".utf8).write(to: sampleURL)
        isolatedPB.clearContents()
        isolatedPB.writeObjects([sampleURL as NSURL])

        let fileOutcome = ShelfStashDropDelegate.ingestPasteboardOutcome(isolatedPB, state: state, mode: .link)
        #expect(fileOutcome?.didIngest == true)
        #expect(state.files.count == 1)
        #expect(state.files.first?.name == "stashed.md")

        isolatedPB.clearContents()
        isolatedPB.setString("Quick snippet pasted via Cmd+V", forType: .string)
        let snippetOutcome = ShelfStashDropDelegate.ingestPasteboardOutcome(isolatedPB, state: state, mode: .link)
        #expect(snippetOutcome?.didIngest == true)
        #expect(state.files.count == 2)
        #expect(state.files.first?.ingestMode == .owned)
    }
}
