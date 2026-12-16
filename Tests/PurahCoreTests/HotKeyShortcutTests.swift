import Testing
import Foundation
@testable import PurahCore

@Suite("HotKey Shortcut & Freeze State Tests", .serialized)
@MainActor
struct HotKeyShortcutTests {
    @Test("Default shortcut formats as Option-Tab")
    func testDefaultShortcutFormat() {
        let shortcut = HotKeyShortcut.defaultShortcut
        #expect(shortcut.keyCode == 48) // Tab keycode
        #expect(shortcut.displayString.contains("⌥") && (shortcut.displayString.contains("Tab") || shortcut.displayString.contains("⇥")))
    }

    @Test("Default sculptor shortcut formats as Control-Option-E")
    func testDefaultSculptorShortcutFormat() {
        let shortcut = HotKeyShortcut.defaultSculptorShortcut
        #expect(shortcut.keyCode == 14) // E keycode
        #expect(shortcut.modifiers == 0x1800) // Control (0x1000) + Option (0x0800)
        #expect(shortcut.displayString == "⌃⌥E")
    }

    @Test("WorkspaceStore toggles freeze state and persists")
    @MainActor
    func testWorkspaceStoreFreezeToggle() {
        let store = TestDefaults.makeWorkspaceStore("hotkey_freeze")
        #expect(store.isRailsFrozen == false)
        store.toggleFreezeRails()
        #expect(store.isRailsFrozen == true)
        store.toggleFreezeRails()
        #expect(store.isRailsFrozen == false)
    }

    @Test("HotKeyShortcut persistence in PurahWorkspaceStore")
    @MainActor
    func testHotKeyPersistence() {
        let defaults = TestDefaults.make(TestDefaults.uniqueName("hotkey_persistence"))
        let store = PurahWorkspaceStore(userDefaults: defaults)
        let custom = HotKeyShortcut(keyCode: 9, modifiers: 0x0100) // ⌘V
        store.hotKeyShortcut = custom
        store.savePersistentState()

        let store2 = PurahWorkspaceStore(userDefaults: defaults)
        store2.loadPersistentState()
        #expect(store2.hotKeyShortcut == custom)

        // Reset
        store.hotKeyShortcut = .defaultShortcut
        store.savePersistentState()
    }

    @Test("Sculptor HotKeyShortcut persistence in PurahWorkspaceStore")
    @MainActor
    func testSculptorHotKeyPersistence() {
        let defaults = TestDefaults.make(TestDefaults.uniqueName("sculptor_hotkey_persistence"))
        let store = PurahWorkspaceStore(userDefaults: defaults)
        #expect(store.sculptorHotKeyShortcut == .defaultSculptorShortcut)

        let custom = HotKeyShortcut(keyCode: 12, modifiers: 0x1000 | 0x0100) // ⌃⌘Q
        store.sculptorHotKeyShortcut = custom
        store.savePersistentState()

        let store2 = PurahWorkspaceStore(userDefaults: defaults)
        store2.loadPersistentState()
        #expect(store2.sculptorHotKeyShortcut == custom)

        // Reset
        store.sculptorHotKeyShortcut = .defaultSculptorShortcut
        store.savePersistentState()
    }

    @Test("GlobalHotKeyManager dual registration supports both freeze and sculptor shortcuts independently")
    @MainActor
    func testDualGlobalHotKeyRegistration() {
        let manager = GlobalHotKeyManager.shared
        let freezeShortcut = HotKeyShortcut(keyCode: 48, modifiers: 0x0800) // ⌥⇥
        let sculptorShortcut = HotKeyShortcut(keyCode: 14, modifiers: 0x1800) // ⌃⌥E

        manager.register(shortcut: freezeShortcut)
        manager.registerSculptor(shortcut: sculptorShortcut)

        #expect(manager.currentShortcut == freezeShortcut)
        #expect(manager.currentSculptorShortcut == sculptorShortcut)

        // Unregister freeze should not clear sculptor
        manager.unregister()
        #expect(manager.currentShortcut == nil)
        #expect(manager.currentSculptorShortcut == sculptorShortcut)

        // Unregister sculptor
        manager.unregisterSculptor()
        #expect(manager.currentSculptorShortcut == nil)
    }

    @Test("HotKeyShortcut display string formatting with modifiers")
    func testDisplayStrings() {
        let shortcut = HotKeyShortcut(keyCode: 0, modifiers: 0x1000 | 0x0800 | 0x0200 | 0x0100) // ⌃⌥⇧⌘A
        #expect(shortcut.displayString == "⌃⌥⇧⌘A")

        let space = HotKeyShortcut(keyCode: 49, modifiers: 0x0100) // ⌘Space
        #expect(space.displayString == "⌘Space")
    }

    @Test("Custom shortcut formats with multiple modifiers")
    func testCustomShortcutFormatting() {
        let custom = HotKeyShortcut(keyCode: 4, modifiers: 0x0100 | 0x0800 | 0x1000) // ⌃⌥⌘H
        #expect(custom.displayString == "⌃⌥⌘H")
    }

    @Test("HotKeyShortcut Codable roundtrip")
    func testCodable() throws {
        let original = HotKeyShortcut(keyCode: 48, modifiers: 0x0800)
        let data = try JSONEncoder().encode(original)
        let decoded = try JSONDecoder().decode(HotKeyShortcut.self, from: data)
        #expect(decoded == original)
    }
}
