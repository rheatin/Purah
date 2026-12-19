// Tests/PurahCoreTests/DrawerSwitchPerformanceRegressionTests.swift
import AppKit
import Foundation
import QuartzCore
import SwiftUI
import Testing
@testable import PurahApp
@testable import PurahCore
@testable import PurahUI

@MainActor
private final class DrawerSwitchFrameRecorder: NSObject {
    var timestamps: [CFTimeInterval] = []
    var cpuTimesMs: [Double] = []
    private var displayLink: CADisplayLink?

    private static func mainThreadCPUMs() -> Double {
        var ts = timespec()
        clock_gettime(CLOCK_THREAD_CPUTIME_ID, &ts)
        return Double(ts.tv_sec) * 1000.0 + Double(ts.tv_nsec) / 1_000_000.0
    }

    func start(on window: NSWindow) {
        timestamps.removeAll(keepingCapacity: true)
        cpuTimesMs.removeAll(keepingCapacity: true)
        let link = window.displayLink(target: self, selector: #selector(tick(_:)))
        link.add(to: .main, forMode: .common)
        self.displayLink = link
    }

    @objc private func tick(_ link: CADisplayLink) {
        timestamps.append(CACurrentMediaTime())
        cpuTimesMs.append(Self.mainThreadCPUMs())
    }

    func stop() -> (frameCount: Int, medianMs: Double, maxMs: Double, dropped60: Int, medCPUMs: Double, maxCPUMs: Double, top5: [Double]) {
        displayLink?.invalidate()
        displayLink = nil
        guard timestamps.count >= 2 else { return (0, 0, 0, 0, 0, 0, []) }
        var deltas: [Double] = []
        var cpuDeltas: [Double] = []
        deltas.reserveCapacity(timestamps.count - 1)
        cpuDeltas.reserveCapacity(timestamps.count - 1)
        for i in 1..<timestamps.count {
            deltas.append((timestamps[i] - timestamps[i - 1]) * 1000.0)
            cpuDeltas.append(max(0, cpuTimesMs[i] - cpuTimesMs[i - 1]))
        }
        let sorted = deltas.sorted()
        let sortedCPU = cpuDeltas.sorted()
        let med = sorted[sorted.count / 2]
        let maxV = sorted.last ?? 0
        let medCPU = sortedCPU[sortedCPU.count / 2]
        let maxCPU = sortedCPU.last ?? 0
        let dropped60 = deltas.filter { $0 > 22.0 }.count
        return (deltas.count, med, maxV, dropped60, medCPU, maxCPU, Array(sorted.suffix(5).reversed()))
    }
}

@Suite("Drawer Switch Performance & Frame-Drop Regression Tests", .serialized)
@MainActor
struct DrawerSwitchPerformanceRegressionTests {

    private static func sampleMarkdown(repeatCount: Int = 4) -> String {
        let block = """
        # Architecture Notes

        Quick reference for **Purah** ambient workspace and `SwiftUI` + `AppKit` integration.

        - Zero-block click-through on `AmbientRailWindow`
        - Co-planar bezel slide matching `barHeight`
        - [Reference link](https://example.com/docs)

        ```swift
        func renderFrame(dt: TimeInterval) -> Bool {
            return dt <= 1.0 / 120.0
        }
        ```

        > Keep animations inside the frame budget on ProMotion displays.

        """
        return String(repeating: block, count: repeatCount)
    }

    @Test("NotesPluginState.saveIfDirty skips clean disk IO and flushes pending edits immediately")
    func testNotesSaveIfDirtyOnlyWritesWhenDirty() throws {
        let suiteName = TestDefaults.uniqueName("notes_dirty_save")
        let defaults = TestDefaults.make(suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("purah-notes-dirty-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let fileStorage = PurahPluginFileStorage(pluginId: "notes", customBaseDirectory: tempDir)
        let state = NotesPluginState(
            storage: ScopedPluginStorage(pluginId: "notes", defaults: defaults),
            fileStorage: fileStorage
        )
        state.save()

        let indexURL = fileStorage.dataDirectory.appendingPathComponent("index.json")
        let initialMod = try FileManager.default.attributesOfItem(atPath: indexURL.path)[.modificationDate] as? Date

        // Clean disappear: must NOT rewrite index.json
        Thread.sleep(forTimeInterval: 0.05)
        state.saveIfDirty()
        let afterCleanMod = try FileManager.default.attributesOfItem(atPath: indexURL.path)[.modificationDate] as? Date
        #expect(afterCleanMod == initialMod)

        // Dirty edit: scheduleSave -> saveIfDirty MUST flush immediately
        Thread.sleep(forTimeInterval: 0.05)
        if let docId = state.currentDocument?.id {
            state.updateNoteContent(id: docId, content: "# Updated Note\nSaved on disappear")
        }
        state.saveIfDirty()
        let afterDirtyMod = try FileManager.default.attributesOfItem(atPath: indexURL.path)[.modificationDate] as? Date
        #expect(afterDirtyMod != initialMod)
        let reloaded = fileStorage.loadIndex([NoteDocument].self)
        #expect(reloaded?.first?.content.contains("Saved on disappear") == true)
    }

    @Test("CalendarPluginState.syncEventsIfStale honors cooldown when already populated")
    func testCalendarSyncIfStaleCooldown() {
        let suiteName = TestDefaults.uniqueName("cal_stale_cooldown")
        let defaults = TestDefaults.make(suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }

        final class Counter: @unchecked Sendable {
            private let lock = NSLock()
            private var value = 0
            func increment() { lock.lock(); value += 1; lock.unlock() }
            func get() -> Int { lock.lock(); defer { lock.unlock() }; return value }
        }
        let store = PurahWorkspaceStore(userDefaults: defaults)
        let fetchCalls = Counter()
        let state = CalendarPluginState(
            storage: ScopedPluginStorage(pluginId: "calendar", defaults: defaults),
            permissionStatus: { .denied },
            eventFetcher: { _ in
                fetchCalls.increment()
                return []
            }
        )
        let t0 = Date()
        _ = state.syncEventsIfStale(into: store, minInterval: 15, now: t0)
        #expect(!state.events.isEmpty)
        let firstCount = state.events.count

        // Within cooldown window, returns nil without rewriting
        let task = state.syncEventsIfStale(into: store, minInterval: 15, now: t0.addingTimeInterval(3))
        #expect(task == nil)
        #expect(state.events.count == firstCount)
        #expect(fetchCalls.get() == 0)
    }

    @Test("CADisplayLink drawer switch regression across Clipboard, Notes, Shelf, and right-edge pods")
    func testCADisplayLinkDrawerSwitchFrameRates() async throws {
        _ = NSApplication.shared
        guard let screen = NSScreen.main ?? NSScreen.screens.first else { return }

        let savedTheme = ThemeManager.shared.activeThemePackId
        defer {
            ThemeManager.shared.activeThemePackId = savedTheme
            PluginRegistry.shared.registerBuiltInPlugins()
        }

        let suiteName = TestDefaults.uniqueName("drawer_switch_perf_after")
        let defaults = TestDefaults.make(suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("purah-perf-after-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let (clipService, cleanupClip) = SystemClipboardSyncService.createIsolatedTestService()
        defer { cleanupClip() }

        let clipState = ClipboardPluginState(
            storage: ScopedPluginStorage(pluginId: "clipboard", defaults: defaults),
            service: clipService
        )
        let baseDate = Date()
        clipState.items = (0..<40).map { i in
            ClipboardItem(
                id: "clip-\(i)",
                type: .text("Clipboard entry #\(i): " + String(repeating: "SwiftUI frame timing payload. ", count: 6)),
                timestamp: baseDate.addingTimeInterval(Double(-i * 15))
            )
        }
        clipState.isDecomposed = true
        clipState.maxRailItems = 4

        let notesState = NotesPluginState(
            storage: ScopedPluginStorage(pluginId: "notes", defaults: defaults),
            fileStorage: PurahPluginFileStorage(pluginId: "notes", customBaseDirectory: tempDir.appendingPathComponent("notes", isDirectory: true))
        )
        notesState.updateText(Self.sampleMarkdown(repeatCount: 4))
        for i in 1..<5 {
            _ = notesState.createNote(title: "Note \(i)", tag: "General")
            notesState.updateText(Self.sampleMarkdown(repeatCount: 3))
        }
        notesState.save()

        let shelfState = ShelfPluginState(
            storage: ScopedPluginStorage(pluginId: "shelf", defaults: defaults),
            fileStorage: PurahPluginFileStorage(pluginId: "shelf", customBaseDirectory: tempDir.appendingPathComponent("shelf", isDirectory: true))
        )
        let aiState = AIAssistantPluginState(storage: ScopedPluginStorage(pluginId: "ai", defaults: defaults))
        let calState = CalendarPluginState(
            storage: ScopedPluginStorage(pluginId: "calendar", defaults: defaults),
            permissionStatus: { .denied }
        )
        let todoState = TodoPluginState(storage: ScopedPluginStorage(pluginId: "todo", defaults: defaults))
        let musicState = MusicPluginState(storage: ScopedPluginStorage(pluginId: "music", defaults: defaults))
        let scriptsState = ScriptsPluginState(storage: ScopedPluginStorage(pluginId: "scripts", defaults: defaults))
        let termState = TerminalPluginState(storage: ScopedPluginStorage(pluginId: "terminal", defaults: defaults))
        let vitalsState = VitalsPluginState(
            storage: ScopedPluginStorage(pluginId: "vitals", defaults: defaults),
            vitalsService: HardwareVitalsService(storageDirectory: tempDir.appendingPathComponent("vitals", isDirectory: true))
        )

        let store = PurahWorkspaceStore(userDefaults: defaults)
        store.isDynamicBreathingEnabled = true
        store.isAlertMasterEnabled = false
        store.pods = [
            SlotPod(id: "vitals", nameKey: "pod.vitals", defaultName: "Vitals", systemIcon: "gauge.with.dots.needle.67percent", edge: .left, range: .init(start: 0.02, length: 0.31), ambientStyle: .ghostDot, preferredZone: .glance, ergonomicWeight: 1, isEnabled: true, drawerWidth: 260),
            SlotPod(id: "shelf", nameKey: "pod.shelf", defaultName: "Shelf", systemIcon: "tray.and.arrow.down", edge: .left, range: .init(start: 0.34, length: 0.195), ambientStyle: .ghostDot, preferredZone: .goldenAction, ergonomicWeight: 1, isEnabled: true, drawerWidth: 260),
            SlotPod(id: "clipboard", nameKey: "pod.clipboard", defaultName: "Clipboard", systemIcon: "doc.on.clipboard", edge: .left, range: .init(start: 0.538, length: 0.19), ambientStyle: .ghostDot, preferredZone: .goldenAction, ergonomicWeight: 1, isEnabled: true, drawerWidth: 380),
            SlotPod(id: "notes", nameKey: "pod.notes", defaultName: "Notes", systemIcon: "note.text", edge: .left, range: .init(start: 0.732, length: 0.192), ambientStyle: .ghostDot, preferredZone: .goldenAction, ergonomicWeight: 1, isEnabled: true, drawerWidth: 320),
            SlotPod(id: "calendar", nameKey: "pod.calendar", defaultName: "Calendar", systemIcon: "calendar", edge: .right, range: .init(start: 0.02, length: 0.176), ambientStyle: .ghostDot, preferredZone: .glance, ergonomicWeight: 1, isEnabled: true, drawerWidth: 260),
            SlotPod(id: "todo", nameKey: "pod.todo", defaultName: "Todo", systemIcon: "checklist", edge: .right, range: .init(start: 0.205, length: 0.148), ambientStyle: .ghostDot, preferredZone: .goldenAction, ergonomicWeight: 1, isEnabled: true, drawerWidth: 260),
            SlotPod(id: "ai", nameKey: "pod.ai", defaultName: "AI", systemIcon: "sparkles", edge: .right, range: .init(start: 0.362, length: 0.205), ambientStyle: .ghostDot, preferredZone: .goldenAction, ergonomicWeight: 1, isEnabled: true, drawerWidth: 420),
            SlotPod(id: "terminal", nameKey: "pod.terminal", defaultName: "Terminal", systemIcon: "terminal", edge: .right, range: .init(start: 0.576, length: 0.118), ambientStyle: .ghostDot, preferredZone: .goldenAction, ergonomicWeight: 1, isEnabled: true, drawerWidth: 520),
            SlotPod(id: "music", nameKey: "pod.music", defaultName: "Music", systemIcon: "music.note", edge: .right, range: .init(start: 0.704, length: 0.125), ambientStyle: .ghostDot, preferredZone: .goldenAction, ergonomicWeight: 1, isEnabled: true, drawerWidth: 360),
            SlotPod(id: "scripts", nameKey: "pod.scripts", defaultName: "Scripts", systemIcon: "applescript", edge: .right, range: .init(start: 0.838, length: 0.122), ambientStyle: .ghostDot, preferredZone: .goldenAction, ergonomicWeight: 1, isEnabled: true, drawerWidth: 260),
        ]

        PluginRegistry.shared.register(HardwareVitalsPlugin(state: vitalsState), store: store)
        PluginRegistry.shared.register(DropShelfPlugin(state: shelfState), store: store)
        PluginRegistry.shared.register(ClipboardPlugin(state: clipState), store: store)
        PluginRegistry.shared.register(QuickNotesPlugin(state: notesState), store: store)
        PluginRegistry.shared.register(CalendarPlugin(state: calState), store: store)
        PluginRegistry.shared.register(TodoPlugin(state: todoState), store: store)
        PluginRegistry.shared.register(AIAssistantPlugin(state: aiState), store: store)
        PluginRegistry.shared.register(TerminalPlugin(state: termState), store: store)
        PluginRegistry.shared.register(MusicPlugin(state: musicState), store: store)
        PluginRegistry.shared.register(ScriptRunwayPlugin(state: scriptsState), store: store)

        ThemeManager.shared.activeThemePackId = "daylight-paper"

        let leftWindow = AmbientRailWindow(edge: .left, screen: screen, store: store)
        let rightWindow = AmbientRailWindow(edge: .right, screen: screen, store: store)
        defer {
            leftWindow.close()
            rightWindow.close()
        }
        leftWindow.alphaValue = 0.01
        rightWindow.alphaValue = 0.01
        leftWindow.orderBack(nil)
        rightWindow.orderBack(nil)
        leftWindow.setExpanded(true)
        rightWindow.setExpanded(true)
        try await Task.sleep(for: .milliseconds(100))

        let recorder = DrawerSwitchFrameRecorder()
        @discardableResult
        func measure(_ label: String, window: AmbientRailWindow, steps: [(Double, () -> Void)], tailSec: Double = 0.35) async throws -> (med: Double, max: Double, drop60: Int) {
            recorder.start(on: window)
            for (delay, action) in steps {
                if delay > 0 { try await Task.sleep(for: .milliseconds(Int((delay * 1000).rounded()))) }
                action()
            }
            try await Task.sleep(for: .milliseconds(Int((tailSec * 1000).rounded())))
            let r = recorder.stop()
            let padded = label.padding(toLength: 42, withPad: " ", startingAt: 0)
            let top = r.top5.map { String(format: "%.1f", $0) }.joined(separator: ",")
            print("  \(padded) fr=\(String(format: "%2d", r.frameCount)) wallMed=\(String(format: "%5.1f", r.medianMs))ms max=\(String(format: "%5.1f", r.maxMs))ms cpuMed=\(String(format: "%4.1f", r.medCPUMs))ms cpuMax=\(String(format: "%5.1f", r.maxCPUMs))ms drop60=\(String(format: "%2d", r.dropped60)) top5=[\(top)]")
            return (r.medianMs, r.maxMs, r.dropped60)
        }

        let chip0 = "clip-0"
        let chip1 = "clip-1"
        let chip2 = "clip-2"
        let chip3 = "clip-3"
        let clipMore = PurahPluginSubItem.moreItemsID(forPod: "clipboard")

        // Warm up Notes editor once so warm switches reflect steady-state switching
        store.activateDrawer(podId: "notes")
        try await Task.sleep(for: .milliseconds(200))
        #expect(notesState.cachedEditorScrollView != nil)
        store.activateDrawer(podId: "shelf")
        try await Task.sleep(for: .milliseconds(250))

        print("\n=== AFTER-FIX CADISPLAYLINK RESULTS (daylight-paper, breathing=ON) ===")
        let r1 = try await measure("shelf -> clipboard(chip0)", window: leftWindow, steps: [(0.05, { store.activateDrawer(podId: "clipboard", itemId: chip0) })])
        let r2 = try await measure("clipboard(chip0) -> notes", window: leftWindow, steps: [(0.05, { store.activateDrawer(podId: "notes") })])
        let r3 = try await measure("notes -> shelf", window: leftWindow, steps: [(0.05, { store.activateDrawer(podId: "shelf") })])
        let r4 = try await measure("shelf -> notes", window: leftWindow, steps: [(0.05, { store.activateDrawer(podId: "notes") })])
        let r5 = try await measure("notes -> clipboard(chip0)", window: leftWindow, steps: [(0.05, { store.activateDrawer(podId: "clipboard", itemId: chip0) })])

        store.activateDrawer(podId: "shelf")
        try await Task.sleep(for: .milliseconds(200))
        _ = try await measure("SWEEP: shelf->4 chips->N+->notes (40ms)", window: leftWindow, steps: [
            (0.04, { store.activateDrawer(podId: "clipboard", itemId: chip0) }),
            (0.04, { store.activateDrawer(podId: "clipboard", itemId: chip1) }),
            (0.04, { store.activateDrawer(podId: "clipboard", itemId: chip2) }),
            (0.04, { store.activateDrawer(podId: "clipboard", itemId: chip3) }),
            (0.04, { store.activateDrawer(podId: "clipboard", itemId: clipMore) }),
            (0.04, { store.activateDrawer(podId: "notes") }),
        ])

        clipState.isDecomposed = false
        store.invalidateLayoutCache()
        store.activateDrawer(podId: "shelf")
        try await Task.sleep(for: .milliseconds(200))
        _ = try await measure("COMPOSITE: shelf->clipboard->notes->shelf", window: leftWindow, steps: [
            (0.15, { store.activateDrawer(podId: "clipboard") }),
            (0.20, { store.activateDrawer(podId: "notes") }),
            (0.20, { store.activateDrawer(podId: "shelf") }),
        ])

        _ = try await measure("LEFT: shelf -> vitals -> shelf", window: leftWindow, steps: [
            (0.10, { store.activateDrawer(podId: "vitals") }),
            (0.25, { store.activateDrawer(podId: "shelf") }),
        ])

        store.activateDrawer(podId: "calendar")
        try await Task.sleep(for: .milliseconds(250))
        _ = try await measure("RIGHT: calendar -> todo", window: rightWindow, steps: [(0.05, { store.activateDrawer(podId: "todo") })])
        _ = try await measure("RIGHT: todo -> ai", window: rightWindow, steps: [(0.05, { store.activateDrawer(podId: "ai") })])
        _ = try await measure("RIGHT: ai -> terminal", window: rightWindow, steps: [(0.05, { store.activateDrawer(podId: "terminal") })])
        _ = try await measure("RIGHT: terminal -> music", window: rightWindow, steps: [(0.05, { store.activateDrawer(podId: "music") })])
        _ = try await measure("RIGHT: music -> scripts", window: rightWindow, steps: [(0.05, { store.activateDrawer(podId: "scripts") })])
        _ = try await measure("RIGHT: scripts -> calendar", window: rightWindow, steps: [(0.05, { store.activateDrawer(podId: "calendar") })])

        // Verify steady-state left-rail switches stay smooth (no 30 FPS lock!)
        #expect(r1.med < 22.0)
        #expect(r2.med < 22.0)
        #expect(r3.med < 22.0)
        #expect(r4.med < 22.0)
        #expect(r5.med < 22.0)
    }
}
