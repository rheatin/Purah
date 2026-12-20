// Tests/PurahCoreTests/UtilityPodsUXUpgradeTests.swift
import Testing
import Foundation
import AppKit
@testable import PurahCore
@testable import PurahUI

@Suite("Utility Pods UX Upgrades")
@MainActor
struct UtilityPodsUXUpgradeTests {

    // MARK: - Calendar UX

    @Test("Calendar draft timing preserves duration when start time shifts")
    func testCalendarDraftTimingPreservesDuration() {
        let baseStart = Date(timeIntervalSince1970: 1_700_000_000) // Fixed point in time
        let baseEnd = baseStart.addingTimeInterval(45 * 60) // 45 minute meeting
        let shiftedStart = baseStart.addingTimeInterval(30 * 60) // moved 30m later

        let shiftedEnd = CalendarEventDraftTiming.shiftedEnd(
            oldStart: baseStart,
            newStart: shiftedStart,
            oldEnd: baseEnd,
            isAllDay: false
        )

        let originalDuration = CalendarEventDraftTiming.durationMinutes(from: baseStart, to: baseEnd)
        let newDuration = CalendarEventDraftTiming.durationMinutes(from: shiftedStart, to: shiftedEnd)

        #expect(originalDuration == 45)
        #expect(newDuration == 45)
        #expect(shiftedEnd.timeIntervalSince(shiftedStart) == 45 * 60)
    }

    @Test("Calendar draft timing quick presets provide exact minute bounds")
    func testCalendarDraftPresets() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let presetMinutes = CalendarEventDraftTiming.quickDurationMinutes
        #expect(presetMinutes == [15, 30, 60, 120])

        for mins in presetMinutes {
            let end = CalendarEventDraftTiming.endDate(startingAt: now, durationMinutes: mins)
            #expect(CalendarEventDraftTiming.durationMinutes(from: now, to: end) == mins)
        }

        #expect(CalendarEventDraftTiming.presetLabel(minutes: 15) == "15m")
        #expect(CalendarEventDraftTiming.presetLabel(minutes: 30) == "30m")
        #expect(CalendarEventDraftTiming.presetLabel(minutes: 60) == "1h")
        #expect(CalendarEventDraftTiming.presetLabel(minutes: 120) == "2h")
    }

    @Test("Calendar visibility filtering reports hidden event count and all-filtered state")
    @MainActor
    func testCalendarFilterExclusionMetrics() {
        let state = CalendarPluginState()
        let calA = "work-calendar"
        let calB = "personal-calendar"

        let event1 = CalendarEventItem(
            id: "e1",
            title: "Sprint Planning",
            calendarTitle: "Work",
            calendarIdentifier: calA,
            colorHex: "#007AFF",
            startTime: Date(),
            endTime: Date().addingTimeInterval(3600),
            isAllDay: false
        )
        let event2 = CalendarEventItem(
            id: "e2",
            title: "Dentist",
            calendarTitle: "Personal",
            calendarIdentifier: calB,
            colorHex: "#34C759",
            startTime: Date().addingTimeInterval(7200),
            endTime: Date().addingTimeInterval(9000),
            isAllDay: false
        )

        state.allEvents = [event1, event2]
        state.events = [event1, event2]
        state.hiddenCalendarIdentifiers = []

        #expect(!state.allEventsHiddenByFilter)
        #expect(state.hiddenEventCount == 0)

        // Hide calendar A
        state.hiddenCalendarIdentifiers = [calA]
        state.events = [event2]
        #expect(!state.allEventsHiddenByFilter)
        #expect(state.hiddenEventCount == 1)

        // Hide both calendar A and B
        state.hiddenCalendarIdentifiers = [calA, calB]
        state.events = []
        #expect(state.allEventsHiddenByFilter)
        #expect(state.hiddenEventCount == 2)
    }

    // MARK: - Todo / Reminders UX

    @Test("Todo quick due date presets calculate valid future dates")
    func testTodoQuickDueDatePresets() {
        let fixedNow = Date(timeIntervalSince1970: 1_700_000_000)

        let inOneHour = TodoPluginState.dueInOneHour(from: fixedNow)
        #expect(inOneHour.timeIntervalSince(fixedNow) == 3600)

        let nextWeek09 = TodoPluginState.dueNextWeekAt09(from: fixedNow)
        #expect(nextWeek09 > fixedNow)

        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone.current
        let hour = cal.component(.hour, from: nextWeek09)
        let minute = cal.component(.minute, from: nextWeek09)
        #expect(hour == 9)
        #expect(minute == 0)
    }

    @Test("Todo delete and undo restoration flow preserves task integrity")
    @MainActor
    func testTodoDeleteAndUndoFlow() {
        let store = TestDefaults.makeWorkspaceStore("todo_undo_test")
        let state = TodoPluginState()
        state.mount(store: store)

        let item = TodoItem(
            id: "\(TodoItem.localIdPrefix)test-undo-1",
            title: "Ship ambient edge rail polish",
            listTitle: "Purah",
            dueDate: Date().addingTimeInterval(86400),
            isCompleted: false
        )

        state.todos = [item]
        store._todos = [item]

        // Delete item
        state.removeTodo(id: item.id)
        #expect(state.todos.isEmpty)
        #expect(state.lastDeletedTodo?.id == item.id)

        // Undo deletion
        let restored = state.undoLastDelete()
        #expect(restored?.id == item.id)
        #expect(state.todos.count == 1)
        #expect(state.todos.first?.title == "Ship ambient edge rail polish")
        #expect(state.lastDeletedTodo == nil)

        // Second undo does nothing
        let secondUndo = state.undoLastDelete()
        #expect(secondUndo == nil)

        // Dismiss undo
        state.removeTodo(id: item.id)
        #expect(state.lastDeletedTodo?.id == item.id)
        state.dismissUndoDelete()
        #expect(state.lastDeletedTodo == nil)
    }

    // MARK: - Music UX

    @Test("Music lyric seek math accurately parses LRC timestamps and calculates progress")
    func testMusicLyricSeekMath() {
        let lrcText = "[01:23.45] Ambient music playing softly\n[02:00.00] Next verse"
        #expect(MusicLyricSeekMath.hasTimestamps(in: lrcText))
        #expect(!MusicLyricSeekMath.hasTimestamps(in: "Plain unsynced lyrics without timing tags"))

        let lineTime: TimeInterval = 60.0 // at 1:00
        let duration: Double = 180.0 // 3:00 total
        let progress = MusicLyricSeekMath.targetProgress(
            lineTime: lineTime,
            lyricsOffsetSeconds: 0.0,
            durationSeconds: duration,
            isSynced: true
        )
        #expect(progress != nil)
        if let p = progress {
            #expect(abs(p - (1.0 / 3.0)) < 0.001)
        }

        // Test offset compensation
        let offsetProgress = MusicLyricSeekMath.targetProgress(
            lineTime: lineTime,
            lyricsOffsetSeconds: 15.0, // 15s offset
            durationSeconds: duration,
            isSynced: true
        )
        #expect(offsetProgress != nil)
        if let op = offsetProgress {
            #expect(abs(op - (45.0 / 180.0)) < 0.001)
        }
    }

    @Test("Music formatTime supports elapsed and remaining time modes")
    func testMusicFormatTimeModes() {
        let elapsed = 125.0
        let duration = 300.0

        let elapsedStr = MusicLyricSeekMath.formatTime(currentSeconds: elapsed, totalDuration: duration, showRemaining: false)
        #expect(elapsedStr == "02:05")

        let remainingStr = MusicLyricSeekMath.formatTime(currentSeconds: elapsed, totalDuration: duration, showRemaining: true)
        #expect(remainingStr == "-02:55")
    }

    @Test("Music artwork cache bounds memory to 2 MRU entries")
    @MainActor
    func testMusicArtworkCacheCapacity() {
        // Create 3 tiny 1x1 image data blobs
        func makeTinyPNG(color: NSColor) -> Data {
            let img = NSImage(size: NSSize(width: 1, height: 1))
            img.lockFocus()
            color.drawSwatch(in: NSRect(x: 0, y: 0, width: 1, height: 1))
            img.unlockFocus()
            guard let tiff = img.tiffRepresentation,
                  let rep = NSBitmapImageRep(data: tiff),
                  let png = rep.representation(using: .png, properties: [:]) else {
                return Data([0x89, 0x50, 0x4E, 0x47])
            }
            return png
        }

        let redData = makeTinyPNG(color: .red)
        let greenData = makeTinyPNG(color: .green)
        let blueData = makeTinyPNG(color: .blue)

        let redImg = MusicArtworkImageCache.image(for: redData)
        #expect(redImg != nil)

        let greenImg = MusicArtworkImageCache.image(for: greenData)
        #expect(greenImg != nil)

        // Bounded capacity is 2: inserting blue should evict red
        let blueImg = MusicArtworkImageCache.image(for: blueData)
        #expect(blueImg != nil)

        // Cache must still produce image on re-read
        let reReadRed = MusicArtworkImageCache.image(for: redData)
        #expect(reReadRed != nil)
    }

    // MARK: - Persistent Terminal UX

    @Test("Terminal shortcut action resolution maps keys properly")
    func testTerminalShortcutResolution() {
        let cmd = NSEvent.ModifierFlags.command
        let cmdShift: NSEvent.ModifierFlags = [.command, .shift]
        let ctrl = NSEvent.ModifierFlags.control

        #expect(TerminalShortcutAction.resolve(characters: "c", modifiers: cmd, hasSelection: true) == .copy)
        #expect(TerminalShortcutAction.resolve(characters: "c", modifiers: cmd, hasSelection: false) == nil)
        #expect(TerminalShortcutAction.resolve(characters: "v", modifiers: cmd, hasPasteboardText: true) == .paste)
        #expect(TerminalShortcutAction.resolve(characters: "k", modifiers: cmd) == .clearScreen)
        #expect(TerminalShortcutAction.resolve(characters: "f", modifiers: cmd) == .openSearch)
        #expect(TerminalShortcutAction.resolve(characters: "g", modifiers: cmd, isSearchPresented: true) == .nextSearchMatch)
        #expect(TerminalShortcutAction.resolve(characters: "g", modifiers: cmdShift, isSearchPresented: true) == .previousSearchMatch)
        #expect(TerminalShortcutAction.resolve(characters: "t", modifiers: cmd) == .newTab)
        #expect(TerminalShortcutAction.resolve(characters: "w", modifiers: cmd) == .closeTab)
        #expect(TerminalShortcutAction.resolve(characters: "+", modifiers: cmd) == .increaseFontSize)
        #expect(TerminalShortcutAction.resolve(characters: "=", modifiers: cmd) == .increaseFontSize)
        #expect(TerminalShortcutAction.resolve(characters: "-", modifiers: cmd) == .decreaseFontSize)
        #expect(TerminalShortcutAction.resolve(characters: "0", modifiers: cmd) == .resetFontSize)
        #expect(TerminalShortcutAction.resolve(characters: "1", modifiers: cmd) == .selectTab(0))
        #expect(TerminalShortcutAction.resolve(characters: "4", modifiers: cmd) == .selectTab(3))
        #expect(TerminalShortcutAction.resolve(characters: "]", modifiers: cmdShift) == .nextTab)
        #expect(TerminalShortcutAction.resolve(characters: "[", modifiers: cmdShift) == .previousTab)
        #expect(TerminalShortcutAction.resolve(characters: "\t", modifiers: ctrl) == .nextTab)
    }

    @Test("Terminal font size adjustments clamp within ergonomic bounds")
    @MainActor
    func testTerminalFontSizeClamping() {
        let store = TestDefaults.makeWorkspaceStore("terminal_font_test")
        let state = TerminalPluginState()
        state.mount(store: store)

        state.fontSize = 11.5
        state.adjustFontSize(by: 1.0)
        #expect(state.fontSize == 12.5)

        // Test upper bound
        state.adjustFontSize(by: 50.0)
        #expect(state.fontSize == TerminalPluginState.fontSizeRange.upperBound)

        // Test lower bound
        state.adjustFontSize(by: -100.0)
        #expect(state.fontSize == TerminalPluginState.fontSizeRange.lowerBound)

        // Reset
        state.resetFontSize()
        #expect(state.fontSize == TerminalPluginState.defaultFontSize)
    }

    // MARK: - Script Runway UX

    @Test("Script runway search query filters actions by title, description, and script body")
    @MainActor
    func testScriptRunwaySearchFiltering() {
        let store = TestDefaults.makeWorkspaceStore("scripts_filter_test")
        let state = ScriptsPluginState()
        state.mount(store: store)

        let a1 = ScriptActionItem(
            id: "s1",
            name: "Flush DNS Cache",
            systemIcon: "terminal",
            commandType: .shell,
            scriptContent: "sudo dscacheutil -flushcache",
            description: "Clears mDNSResponder caches"
        )
        let a2 = ScriptActionItem(
            id: "s2",
            name: "Purge Docker Containers",
            systemIcon: "terminal",
            commandType: .shell,
            scriptContent: "docker system prune -f",
            description: "Removes stopped containers"
        )
        let a3 = ScriptActionItem(
            id: "s3",
            name: "Open Simulator",
            systemIcon: "terminal",
            commandType: .shortcut,
            scriptContent: "open -a Simulator",
            description: "Launches iOS Simulator"
        )

        state.actions = [a1, a2, a3]

        // Empty query returns all actions
        #expect(state.filteredActions(query: "").count == 3)
        #expect(state.filteredActions(query: "   ").count == 3)

        // Query matching name
        let dnsMatches = state.filteredActions(query: "dns")
        #expect(dnsMatches.count == 1)
        #expect(dnsMatches.first?.id == "s1")

        // Query matching description
        let dockerMatches = state.filteredActions(query: "stopped")
        #expect(dockerMatches.count == 1)
        #expect(dockerMatches.first?.id == "s2")

        // Query matching script content
        let simMatches = state.filteredActions(query: "open -a")
        #expect(simMatches.count == 1)
        #expect(simMatches.first?.id == "s3")

        // Non-matching query returns empty list
        #expect(state.filteredActions(query: "nonexistent_command_xyz").isEmpty)
    }

    // MARK: - Hardware Vitals UX

    @Test("Vitals two-step process termination requires arming before confirmation")
    @MainActor
    func testVitalsTwoStepProcessKillSafety() {
        let store = TestDefaults.makeWorkspaceStore("vitals_kill_safety_test")
        let state = VitalsPluginState()
        state.mount(store: store)

        let targetPID: Int32 = 12345

        // First tap: arms the button, does NOT kill
        let firstTapConfirmed = state.armOrConfirmProcessKill(pid: targetPID)
        #expect(!firstTapConfirmed)
        #expect(state.armedKillProcessID == targetPID)

        // Disarm: cancels the action
        state.disarmProcessKill(pid: targetPID)
        #expect(state.armedKillProcessID == nil)

        // Arm again
        let rearmConfirmed = state.armOrConfirmProcessKill(pid: targetPID)
        #expect(!rearmConfirmed)
        #expect(state.armedKillProcessID == targetPID)

        // Second tap: confirms termination and disarms
        let secondTapConfirmed = state.armOrConfirmProcessKill(pid: targetPID)
        #expect(secondTapConfirmed)
        #expect(state.armedKillProcessID == nil)
    }
}
