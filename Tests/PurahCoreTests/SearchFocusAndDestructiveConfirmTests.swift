// Tests/PurahCoreTests/SearchFocusAndDestructiveConfirmTests.swift
import Testing
import Foundation
import AppKit
import SwiftUI
@testable import PurahCore
@testable import PurahUI

@MainActor
private final class NonActivatingTestPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

private struct TestSearchWellHostView: View {
    @State var query: String
    let trigger: Int
    let selectAll: Bool

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
            TextField("Search...", text: $query)
                .textFieldStyle(.plain)
        }
        .padding(6)
        .purahAutoFocusTextField(trigger: trigger, selectAll: selectAll)
        .frame(width: 240, height: 36)
    }
}

@Suite("Search Auto-Focus & Destructive Two-Tap Confirmation Tests", .serialized)
@MainActor
struct SearchFocusAndDestructiveConfirmTests {

    private static func findAnchor(in view: NSView) -> PurahAutoFocusAnchorNSView? {
        if let anchor = view as? PurahAutoFocusAnchorNSView {
            return anchor
        }
        for subview in view.subviews {
            if let found = findAnchor(in: subview) {
                return found
            }
        }
        return nil
    }

    private static func makeTestContext(
        podId: String,
        store: PurahWorkspaceStore,
        storage: any PurahPluginStorage,
        fileStorage: PurahPluginFileStorage,
        onToast: @escaping @MainActor (String, String?) -> Void,
        onHaptic: @escaping @MainActor (PurahHapticType) -> Void
    ) -> PurahPluginContext {
        PurahPluginContext(
            pod: SlotPod(
                id: podId,
                name: podId,
                systemIcon: "doc.on.clipboard",
                edge: .left,
                range: NormalizedRange(start: 0.2, length: 0.2),
                ambientStyle: .ghostDot,
                preferredZone: .goldenAction,
                ergonomicWeight: 30
            ),
            edge: .left,
            railWidth: 8,
            slotHeight: 220,
            drawerWidth: 280,
            isExpanded: true,
            isPinned: false,
            accentColor: .orange,
            palette: ThemeManager.shared.palette,
            storage: storage,
            fileStorage: fileStorage,
            store: store,
            requestExpand: {},
            requestDismiss: {},
            togglePin: {},
            showToast: onToast,
            performHaptic: onHaptic
        )
    }

    // MARK: - Part 1: PurahAutoFocusAnchorNSView

    @Test("PurahAutoFocusAnchorNSView preserves Zero-Block Click-Through (hitTest returns nil)")
    func testAnchorHitTestReturnsNil() {
        let anchor = PurahAutoFocusAnchorNSView(frame: NSRect(x: 0, y: 0, width: 220, height: 32))
        #expect(anchor.hitTest(.zero) == nil)
        #expect(anchor.hitTest(NSPoint(x: 110, y: 16)) == nil)
        #expect(anchor.hitTest(NSPoint(x: 219, y: 31)) == nil)
    }

    @Test("PurahAutoFocusAnchorNSView finds and focuses an embedded SwiftUI TextField in a non-activating NSPanel")
    func testAutoFocusInsideNonActivatingPanel() async throws {
        _ = NSApplication.shared

        let panel = NonActivatingTestPanel(
            contentRect: NSRect(x: 40, y: 40, width: 280, height: 80),
            styleMask: [.nonactivatingPanel, .borderless],
            backing: .buffered,
            defer: false
        )
        defer { panel.orderOut(nil) }

        let hostingView = NSHostingView(
            rootView: TestSearchWellHostView(query: "purah", trigger: 1, selectAll: true)
        )
        hostingView.frame = NSRect(x: 0, y: 0, width: 280, height: 80)
        panel.contentView = hostingView
        panel.orderFrontRegardless()
        hostingView.layoutSubtreeIfNeeded()

        // Allow SwiftUI's async mount + PurahAutoFocusAnchorNSView's main-queue turn to settle.
        for _ in 0..<12 {
            try await Task.sleep(for: .milliseconds(25))
            hostingView.layoutSubtreeIfNeeded()
            if let anchor = Self.findAnchor(in: hostingView),
               let textField = PurahAutoFocusAnchorNSView.findEditableTextField(near: anchor),
               panel.firstResponder === textField || panel.firstResponder === textField.currentEditor() {
                break
            }
        }

        let anchor = try #require(Self.findAnchor(in: hostingView))
        #expect(anchor.hitTest(NSPoint(x: 5, y: 5)) == nil)

        let textField = try #require(PurahAutoFocusAnchorNSView.findEditableTextField(near: anchor))
        let firstResponder = panel.firstResponder
        let isFocused = (firstResponder === textField)
            || (firstResponder === textField.currentEditor())
            || ((firstResponder as? NSTextView)?.delegate as? NSTextField === textField)
        #expect(isFocused, "Expected embedded NSTextField (or its field editor) to become firstResponder; got \(String(describing: firstResponder))")
    }

    @Test("PurahAutoFocusAnchorNSView does not steal focus on passive mount (trigger == 0) and focuses when trigger increments")
    func testPassiveMountDoesNotStealFocusUntilTriggered() async throws {
        _ = NSApplication.shared

        let panel = NonActivatingTestPanel(
            contentRect: NSRect(x: 40, y: 40, width: 280, height: 80),
            styleMask: [.nonactivatingPanel, .borderless],
            backing: .buffered,
            defer: false
        )
        defer { panel.orderOut(nil) }

        let hostingView = NSHostingView(
            rootView: TestSearchWellHostView(query: "passive", trigger: 0, selectAll: true)
        )
        hostingView.frame = NSRect(x: 0, y: 0, width: 280, height: 80)
        panel.contentView = hostingView
        panel.orderFrontRegardless()
        hostingView.layoutSubtreeIfNeeded()

        for _ in 0..<6 {
            try await Task.sleep(for: .milliseconds(25))
            hostingView.layoutSubtreeIfNeeded()
        }

        let anchor = try #require(Self.findAnchor(in: hostingView))
        let textField = try #require(PurahAutoFocusAnchorNSView.findEditableTextField(near: anchor))
        let passiveFirstResponder = panel.firstResponder
        let isFocusedPassively = (passiveFirstResponder === textField)
            || (textField.currentEditor() != nil && passiveFirstResponder === textField.currentEditor())
            || ((passiveFirstResponder as? NSTextView)?.delegate as? NSTextField === textField)
        #expect(!isFocusedPassively, "Passive mount with trigger == 0 must not steal focus; got \(String(describing: passiveFirstResponder))")

        // Now increment trigger to 1 (simulating explicit click/shortcut): must promote textField.
        hostingView.rootView = TestSearchWellHostView(query: "passive", trigger: 1, selectAll: true)
        hostingView.layoutSubtreeIfNeeded()

        for _ in 0..<12 {
            try await Task.sleep(for: .milliseconds(25))
            hostingView.layoutSubtreeIfNeeded()
            if panel.firstResponder === textField || panel.firstResponder === textField.currentEditor() {
                break
            }
        }

        let activeFirstResponder = panel.firstResponder
        let isFocused = (activeFirstResponder === textField)
            || (activeFirstResponder === textField.currentEditor())
            || ((activeFirstResponder as? NSTextView)?.delegate as? NSTextField === textField)
        #expect(isFocused, "Expected embedded NSTextField to become firstResponder once trigger incremented to 1; got \(String(describing: activeFirstResponder))")
    }

    @Test("PurahAutoFocusAnchorNSView disambiguates multiple NSTextFields by well geometry")
    func testAutoFocusDisambiguatesMultipleTextFields() throws {
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 300, height: 100))

        let replaceField = NSTextField(frame: NSRect(x: 10, y: 10, width: 200, height: 22))
        replaceField.isEditable = true
        replaceField.isEnabled = true

        let findField = NSTextField(frame: NSRect(x: 10, y: 60, width: 200, height: 22))
        findField.isEditable = true
        findField.isEnabled = true

        let anchor = PurahAutoFocusAnchorNSView(frame: NSRect(x: 6, y: 56, width: 210, height: 30))

        container.addSubview(replaceField)
        container.addSubview(findField)
        container.addSubview(anchor)

        let matched = try #require(PurahAutoFocusAnchorNSView.findEditableTextField(near: anchor))
        #expect(matched === findField)
    }

    // MARK: - Part 2: Two-Tap Destructive Confirmation Contracts

    @Test("ClipboardClearHistoryButton arms with hint toast on 1st tap and clears only unstarred items on 2nd tap")
    func testClipboardTwoTapConfirmContract() throws {
        let suiteName = TestDefaults.uniqueName("ClipboardTwoTapConfirm")
        let defaults = TestDefaults.make(suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("clipboard-twotap-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)

        let (service, cleanupService) = SystemClipboardSyncService.createIsolatedTestService()
        defer { cleanupService() }

        let storage = ScopedPluginStorage(pluginId: "clipboard-twotap", defaults: defaults)
        let fileStorage = PurahPluginFileStorage(pluginId: "clipboard-twotap", customBaseDirectory: tempDir)
        let store = PurahWorkspaceStore(userDefaults: defaults)
        let clipboardState = ClipboardPluginState(storage: storage, service: service)

        let starred = ClipboardItem(type: .text("Keep this starred clip"), isFavorite: true)
        let transientA = ClipboardItem(type: .text("Transient clip A"), isFavorite: false)
        let transientB = ClipboardItem(type: .text("Transient clip B"), isFavorite: false)
        service.addItem(starred)
        service.addItem(transientA)
        service.addItem(transientB)
        clipboardState.items = service.history

        var toasts: [(message: String, icon: String?)] = []
        var haptics: [PurahHapticType] = []
        let context = Self.makeTestContext(
            podId: "clipboard",
            store: store,
            storage: storage,
            fileStorage: fileStorage,
            onToast: { msg, icon in toasts.append((msg, icon)) },
            onHaptic: { haptics.append($0) }
        )

        let armer = PurahTwoTapDestructiveArmer()
        #expect(armer.timeout == .seconds(3))
        let button = ClipboardClearHistoryButton(state: clipboardState, context: context, armer: armer)

        // 1st tap: arms + emits hint toast + haptic, deletes nothing.
        button.performTap()
        #expect(armer.isArmed == true)
        #expect(clipboardState.items.count == 3)
        #expect(toasts.count == 1)
        #expect(toasts[0].message == "destructive.tapAgainToast".localized)
        #expect(toasts[0].icon == "trash.fill")
        #expect(haptics == [.alignment])

        // 2nd tap: disarms + clears unstarred items while preserving starred items.
        button.performTap()
        #expect(armer.isArmed == false)
        #expect(clipboardState.items.count == 1)
        #expect(clipboardState.items.first?.id == starred.id)
        #expect(toasts.count == 2)
        #expect(haptics == [.alignment, .levelChange])
    }

    @Test("ShelfHeaderTools arms with hint toast on 1st tap and clears unstarred shelf files with completion toast on 2nd tap")
    func testDropShelfTwoTapConfirmContract() throws {
        let suiteName = TestDefaults.uniqueName("DropShelfTwoTapConfirm")
        let defaults = TestDefaults.make(suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("dropshelf-twotap-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)

        let storage = ScopedPluginStorage(pluginId: "shelf-twotap", defaults: defaults)
        let fileStorage = PurahPluginFileStorage(pluginId: "shelf-twotap", customBaseDirectory: tempDir)
        let store = PurahWorkspaceStore(userDefaults: defaults)
        let shelfState = ShelfPluginState(storage: storage, fileStorage: fileStorage)
        shelfState.clearAllIncludingFavorites()

        let starredURL = tempDir.appendingPathComponent("keep-starred.txt")
        let transientURL = tempDir.appendingPathComponent("drop-me.txt")
        try Data("starred".utf8).write(to: starredURL)
        try Data("transient".utf8).write(to: transientURL)

        shelfState.addFile(url: starredURL)
        shelfState.addFile(url: transientURL)
        let starredId = try #require(shelfState.files.first(where: { $0.name == "keep-starred.txt" })?.id)
        shelfState.toggleFavorite(id: starredId)
        #expect(shelfState.files.count == 2)

        var toasts: [(message: String, icon: String?)] = []
        var haptics: [PurahHapticType] = []
        let context = Self.makeTestContext(
            podId: "shelf",
            store: store,
            storage: storage,
            fileStorage: fileStorage,
            onToast: { msg, icon in toasts.append((msg, icon)) },
            onHaptic: { haptics.append($0) }
        )

        let armer = PurahTwoTapDestructiveArmer()
        let tools = ShelfHeaderTools(state: shelfState, context: context, armer: armer)

        // 1st tap: arms + emits hint toast without deleting.
        tools.performClearTap()
        #expect(armer.isArmed == true)
        #expect(shelfState.files.count == 2)
        #expect(toasts.count == 1)
        #expect(toasts[0].message == "destructive.tapAgainToast".localized)
        #expect(toasts[0].icon == "trash.fill")
        #expect(haptics == [.alignment])

        // 2nd tap: clears unstarred files, preserves starred file, emits completion toast.
        tools.performClearTap()
        #expect(armer.isArmed == false)
        #expect(shelfState.files.count == 1)
        #expect(shelfState.files.first?.id == starredId)
        #expect(shelfState.files.first?.isFavorite == true)
        #expect(toasts.count == 2)
        #expect(toasts[1].message == "dropshelf.clearedToast".localized)
        #expect(haptics == [.alignment, .levelChange])
    }

    @Test("PurahTwoTapDestructiveArmer auto-disarms safely after expiry without confirming")
    func testTwoTapArmerExpiresSafely() async throws {
        let armer = PurahTwoTapDestructiveArmer(timeout: .milliseconds(60))
        var armCount = 0
        var confirmCount = 0

        armer.handleTap(onArm: { armCount += 1 }, onConfirm: { confirmCount += 1 })
        #expect(armer.isArmed == true)
        #expect(armCount == 1)
        #expect(confirmCount == 0)

        try await Task.sleep(for: .milliseconds(140))
        #expect(armer.isArmed == false)
        #expect(confirmCount == 0)

        // A tap after expiry must re-arm rather than immediately confirming.
        armer.handleTap(onArm: { armCount += 1 }, onConfirm: { confirmCount += 1 })
        #expect(armer.isArmed == true)
        #expect(armCount == 2)
        #expect(confirmCount == 0)
        armer.disarm()
    }

    // MARK: - Part 3: Trilingual Localization Coverage

    @Test("All new destructive confirmation and DropShelf cleared keys exist in en, zh-Hans, and zh-Hant")
    func testNewLocalizationKeysAcrossAllLanguages() {
        let keys = [
            "destructive.tapAgainShort",
            "destructive.tapAgainToast",
            "destructive.twoTapHelp",
            "destructive.confirmDeleteHelp",
            "dropshelf.clearedToast"
        ]
        let suiteName = TestDefaults.uniqueName("DestructiveConfirmL10n")
        let defaults = TestDefaults.make(suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let loc = LocalizationManager(userDefaults: defaults)

        for language in [AppLanguage.english, .chinese, .traditionalChinese] {
            loc.currentLanguage = language
            let tableKeys = Set(LocalizationManager.keys(for: language))
            for key in keys {
                #expect(tableKeys.contains(key), "\(language.rawValue) is missing key \(key)")
                let value = loc.localized(key)
                #expect(!value.isEmpty && value != key, "\(language.rawValue) failed to resolve \(key)")
            }
        }
    }
}
