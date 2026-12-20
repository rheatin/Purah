// Tests/PurahCoreTests/TerminalPluginTests.swift
import Testing
import SwiftUI
import AppKit
import Foundation
@testable import PurahCore
@testable import PurahUI

@MainActor
@Suite("Persistent Terminal Plugin Tests", .serialized)
struct TerminalPluginTests {
    /// The bridge's hook runs on its own queue, so the test reads the result
    /// through a lock rather than a bare captured `var`.
    private final class LockedBox<Value>: @unchecked Sendable {
        private let lock = NSLock()
        private var value: Value
        init(_ value: Value) { self.value = value }
        func get() -> Value { lock.lock(); defer { lock.unlock() }; return value }
        func set(_ newValue: Value) { lock.lock(); value = newValue; lock.unlock() }
    }

    @Test("A shell's /v1/done POST reaches the completion hook")
    func testCommandFinishedReachesTheHook() async throws {
        // The whole chain after the shell's curl: listener, bearer check,
        // route, form decode, hook. Isolated instance — never `shared`.
        let bridge = TerminalSuggestionBridge()
        defer { bridge.stop() }

        let fired = LockedBox<[String: String]?>(nil)
        bridge.onCommandFinished = { form in fired.set(form) }

        let endpoint = try #require(bridge.startIfNeeded(), "the bridge did not open a loopback port")

        var request = URLRequest(url: URL(string: "http://127.0.0.1:\(endpoint.port)/v1/done")!)
        request.httpMethod = "POST"
        request.setValue("Bearer \(endpoint.token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data("cmd=sleep&status=2&ms=10000".utf8)

        let (_, response) = try await URLSession.shared.data(for: request)
        #expect((response as? HTTPURLResponse)?.statusCode == 200)

        // The hook runs on the listener's queue; give it a moment to land.
        for _ in 0..<50 where fired.get() == nil {
            try? await Task.sleep(for: .milliseconds(20))
        }
        let form = try #require(fired.get(), "the bridge answered 200 but never called onCommandFinished")
        #expect(form["cmd"] == "sleep")
        #expect(form["status"] == "2")
        #expect(form["ms"] == "10000")
    }

    @Test("A shell's /v1/start POST reaches the start hook")
    func testCommandStartedReachesTheHook() async throws {
        // The pod's activity sweep is driven by this signal, so the route and
        // the bearer check matter as much as they do for completion.
        let bridge = TerminalSuggestionBridge()
        defer { bridge.stop() }

        let started = LockedBox(false)
        bridge.onCommandStarted = { started.set(true) }

        let endpoint = try #require(bridge.startIfNeeded(), "the bridge did not open a loopback port")

        var request = URLRequest(url: URL(string: "http://127.0.0.1:\(endpoint.port)/v1/start")!)
        request.httpMethod = "POST"
        request.setValue("Bearer \(endpoint.token)", forHTTPHeaderField: "Authorization")

        let (_, response) = try await URLSession.shared.data(for: request)
        #expect((response as? HTTPURLResponse)?.statusCode == 200)

        for _ in 0..<50 where started.get() == false {
            try? await Task.sleep(for: .milliseconds(20))
        }
        #expect(started.get(), "the bridge answered 200 but never called onCommandStarted")
    }

    @Test("The managed zsh rc pings for started commands, not just finished ones")
    func testZshRcReportsCommandStart() {
        // Without the preexec ping the terminal has no "a command is running"
        // signal at all: the shell process stays alive between commands.
        let rc = ZshSuggestionIntegration.zshrc
        #expect(rc.contains("/v1/start"))
        let preexec = rc.components(separatedBy: "__purah_preexec()").last ?? ""
        let precmd = preexec.components(separatedBy: "__purah_precmd()").first ?? ""
        #expect(precmd.contains("/v1/start"), "the start ping belongs in preexec")
    }

    @Test("The managed zsh rc composes with add-zle-hook-widget without invoking raw user: widget strings")
    func testZshRcComposesWithAddZleHookWidget() throws {
        let rc = ZshSuggestionIntegration.zshrc
        #expect(rc.contains("add-zle-hook-widget line-pre-redraw __purah_mode_chip"))
        #expect(rc.contains("${__purah_prior_pre_redraw#user:}"))

        // Execute a real zsh probe where add-zle-hook-widget has already registered
        // a line-pre-redraw hook (`widgets[zle-line-pre-redraw] == user:azhw:zle-line-pre-redraw`)
        // and verify our hook composes with zero stderr ("command not found").
        let script = """
        zmodload zsh/zle
        zmodload zsh/zleparameter
        autoload -Uz add-zle-hook-widget
        __existing_hook() { :; }
        __purah_mode_chip() { :; }
        add-zle-hook-widget line-pre-redraw __existing_hook
        add-zle-hook-widget line-pre-redraw __purah_mode_chip
        add-zle-hook-widget -L line-pre-redraw
        prior="${widgets[zle-line-pre-redraw]:-}"
        if [[ "$prior" == user:* ]]; then
          stripped="${prior#user:}"
          print -r -- "STRIPPED=$stripped"
        fi
        """
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/zsh")
        proc.arguments = ["-f", "-c", script]
        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = errPipe
        try proc.run()
        proc.waitUntilExit()

        let stdout = String(data: outPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        let stderr = String(data: errPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        #expect(proc.terminationStatus == 0)
        #expect(stderr.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, "Unexpected zsh stderr: \(stderr)")
        #expect(stdout.contains("__existing_hook"))
        #expect(stdout.contains("__purah_mode_chip"))
        #expect(stdout.contains("STRIPPED=azhw:zle-line-pre-redraw"))
    }

    @Test("TerminalPlugin manifest and capability specifications meet ergonomic guidelines")
    func testTerminalPluginManifestAndCapabilities() throws {
        let registry = PluginRegistry.shared
        let plugin = try #require(registry.plugin(for: "terminal") as? TerminalPlugin)

        #expect(plugin.manifest.id == "terminal")
        #expect(plugin.manifest.displayName == "Terminal")
        #expect(plugin.manifest.systemIcon == "apple.terminal.fill")
        #expect(plugin.manifest.defaultColorHex == "#00F5D4")
        #expect(plugin.manifest.defaultEdge == .left)
        #expect(plugin.manifest.preferredZone == .goldenAction)
        #expect(plugin.manifest.ergonomicWeight == 35.0)
        #expect(plugin.manifest.minLengthRatio == 0.20)

        let store = TestDefaults.makeWorkspaceStore("terminalplugintests")
        #expect(plugin.minimumDrawerHeight(store: store) == 120.0)
        #expect(store.minimumDrawerHeight(for: "terminal") == 120.0)

        let settingsView = plugin.makeSettingsView(store: store)
        #expect(settingsView != nil)

        let pod = SlotPod(
            id: "terminal",
            name: "Terminal",
            systemIcon: "apple.terminal.fill",
            edge: .left,
            range: .init(start: 0.94, length: 0.04),
            ambientStyle: .ghostDot,
            preferredZone: .quickFlick,
            ergonomicWeight: 20,
            minLength: 0.12,
            isEnabled: true,
            drawerWidth: 520
        )

        var expandCalled = false

        let context = PurahPluginContext(
            pod: pod,
            edge: .left,
            railWidth: 8.0,
            slotHeight: 80.0,
            drawerWidth: 520.0,
            isExpanded: true,
            isPinned: false,
            accentColor: .cyan,
            palette: ThemeManager.shared.palette,
            store: store,
            requestExpand: { expandCalled = true },
            requestDismiss: {},
            togglePin: {}
        )

        let railBar = plugin.makeRailBarView(context: context)
        _ = railBar
        let drawer = plugin.makeDrawerView(context: context)
        _ = drawer

        plugin.onRailBarTap(subItemId: nil, context: context)
        #expect(expandCalled == true)
    }

    @Test("TerminalManager maintains stable container and shell configuration")
    func testTerminalManagerConfiguration() {
        let manager = TerminalManager.shared
        #expect(manager.terminalTitle == "Terminal")
        #expect(manager.shellName == "zsh" || !manager.shellName.isEmpty)
        #expect(manager.containerView.wantsLayer == true)
        #expect(manager.containerView.autoresizingMask.contains(.width))
        #expect(manager.containerView.autoresizingMask.contains(.height))

        // Control functions execute safely without crashing
        manager.sendInterrupt()
        manager.sendEOF()
        manager.clearScreen()
        manager.focusTerminal()
    }

    @Test("TerminalManager ensures LocalProcessTerminalView and applies appearance")
    func testTerminalManagerEnsureViewAndAppearance() {
        let manager = TerminalManager.shared
        let coordinator = TerminalManagerCoordinator()
        let palette = ThemePalette.palette(for: .native)

        manager.ensureTerminalView(
            delegate: coordinator,
            fontFamily: "Auto (Nerd Font)",
            fontSize: 12.0,
            palette: palette
        )

        #expect(manager.terminalView != nil)
        #expect(manager.containerView.subviews.contains(where: { $0 === manager.terminalView }))

        if let termView = manager.terminalView {
            #expect(termView.optionAsMetaKey == true)
            #expect(termView.allowMouseReporting == true)
            #expect(termView.useBrightColors == true)
            #expect(termView.getTerminal().options.scrollback == TerminalManager.defaultScrollbackLines)
        }

        // Test applying appearance settings with Menlo font
        let nativePalette = ThemePalette.palette(for: .native)
        manager.applyAppearanceSettings(
            to: manager.terminalView!,
            fontFamily: "Menlo",
            fontSize: 14.0,
            palette: nativePalette
        )
        #expect(manager.terminalView?.font.pointSize == 14.0)
    }

    @Test("StableTerminalContainerView handles subview resizing with minimum threshold")
    func testStableTerminalContainerViewResizing() {
        let container = StableTerminalContainerView(frame: CGRect(x: 0, y: 0, width: 400, height: 300))
        let child = NSView(frame: container.bounds)
        container.addSubview(child)

        // Resizing to valid frame updates subview
        container.frame = CGRect(x: 0, y: 0, width: 500, height: 350)
        container.resizeSubviews(withOldSize: CGSize(width: 400, height: 300))
        #expect(child.frame.size.width == 500)

        // Resizing to degenerate size (< 10x10) is guarded and does not collapse subview
        container.frame = CGRect(x: 0, y: 0, width: 0, height: 0)
        container.resizeSubviews(withOldSize: CGSize(width: 500, height: 350))
        #expect(child.frame.size.width == 500)
    }

    @Test("TerminalFontManager discovers installed fonts and resolves cascade list")
    func testTerminalFontManager() {
        let families = TerminalFontManager.availableFamilies()
        #expect(!families.isEmpty)
        #expect(families.contains("Auto (Nerd Font)"))

        let font = TerminalFontManager.resolveFont(family: "Auto (Nerd Font)", size: 12)
        #expect(font.pointSize == 12)

        let customFont = TerminalFontManager.resolveFont(family: "Menlo", size: 14)
        #expect(customFont.pointSize == 14)
    }

    @Test("PersistentTerminalDrawerView instantiates and binds to store")
    func testTerminalDrawerViewInstantiation() {
        let store = TestDefaults.makeWorkspaceStore("terminalplugintests")
        let view = PersistentTerminalDrawerView(store: store)
        _ = view.body
    }

    @Test("SwiftTermRepresentable instantiates with font cascade")
    func testSwiftTermRepresentable() {
        let representable = SwiftTermRepresentable(
            fontFamily: "Auto (Nerd Font)",
            fontSize: 11.5,
            palette: ThemePalette.palette(for: .native)
        )
        #expect(representable.fontFamily == "Auto (Nerd Font)")
        #expect(representable.fontSize == 11.5)
    }

    @Test("Terminal drawer frame spans full 520pt width within 580pt canvas ensuring far-edge controls hit-test successfully")
    @MainActor
    func testTerminalDrawerCardFrameSpansFullWidth() {
        let store = TestDefaults.makeWorkspaceStore("terminalplugintests")
        let termPod = SlotPod(
            id: "terminal",
            name: "Terminal",
            systemIcon: "terminal",
            edge: .right,
            range: NormalizedRange(start: 0.2, length: 0.3),
            ambientStyle: .ghostDot,
            preferredZone: .glance,
            ergonomicWeight: 30.0,
            drawerWidth: 520.0
        )
        store.pods = [termPod]
        store.activeDrawerPodId = "terminal"

        let totalH = 1000.0
        let windowW = 580.0
        let frames = store.activeDrawerCardFrames(for: .right, totalHeight: totalH, windowWidth: windowW)
        #expect(!frames.isEmpty)
        let termFrame = frames[0]

        #expect(termFrame.width >= 520.0)

        // Point near the far-left outer edge of the card (where Pin and Settings buttons are)
        let farLeftPinPoint = NSPoint(x: windowW - 510.0, y: termFrame.midY)
        #expect(termFrame.contains(farLeftPinPoint), "Pin button region (510pt from right bezel) must be covered by card frame")
    }

    @Test("PurahTerminalView routes ⌘C, ⌘V, ⌘A, ⌘K shortcuts and exposes themed context menu entries")
    @MainActor
    func testPurahTerminalViewShortcutsAndMenu() {
        let terminalView = PurahTerminalView(frame: CGRect(x: 0, y: 0, width: 400, height: 300))

        // Native AppKit menu is suppressed so right-clicks render the themed PurahContextMenu.
        #expect(terminalView.menu(for: NSEvent()) == nil)

        let items = terminalView.contextMenuEntries().compactMap { entry -> PurahDropdownItem? in
            if case .item(let item) = entry { return item }
            return nil
        }
        #expect(items.map(\.id) == ["terminal-copy", "terminal-paste", "terminal-find", "terminal-select-all", "terminal-clear"])
        #expect(items.allSatisfy { !$0.title.isEmpty })
        #expect(items.first(where: { $0.id == "terminal-copy" })?.isDisabled == true)

        // Simulate ⌘A (Select All)
        let selectAllEvent = NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: [.command],
            timestamp: 0,
            windowNumber: 0,
            context: nil,
            characters: "a",
            charactersIgnoringModifiers: "a",
            isARepeat: false,
            keyCode: 0
        )!
        let handledA = terminalView.performKeyEquivalent(with: selectAllEvent)
        #expect(handledA == true)

        // Simulate ⌘K (Clear buffer)
        let clearEvent = NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: [.command],
            timestamp: 0,
            windowNumber: 0,
            context: nil,
            characters: "k",
            charactersIgnoringModifiers: "k",
            isARepeat: false,
            keyCode: 40
        )!
        let handledK = terminalView.performKeyEquivalent(with: clearEvent)
        #expect(handledK == true)
    }

    @Test("PurahTerminalView cleans up drag auto-scroll timer without memory leak on window move")
    @MainActor
    func testPurahTerminalViewAutoScrollLifecycle() {
        let terminalView = PurahTerminalView(frame: CGRect(x: 0, y: 0, width: 400, height: 300))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = terminalView

        #expect(terminalView.window === window)

        // Detaching from window must safely clean up all timers and local monitors
        terminalView.removeFromSuperview()
        #expect(terminalView.window == nil)
    }

    @Test("TerminalManager supports multi-tab creation, switching, closing, and shell path escaping")
    @MainActor
    func testTerminalMultiTabAndShellEscaping() {
        let manager = TerminalManager.shared
        manager.stopProcess()
        defer { manager.stopProcess() }
        #expect(manager.tabs.isEmpty)

        let tab1Id = manager.createNewTab()
        #expect(manager.tabs.count == 1)
        #expect(manager.activeTabId == tab1Id)
        #expect(manager.tabs[0].title.hasSuffix(" 1"))

        let tab2Id = manager.createNewTab()
        #expect(manager.tabs.count == 2)
        #expect(manager.activeTabId == tab2Id)
        #expect(manager.tabs[1].title.hasSuffix(" 2"))

        // Switch back to tab 1
        manager.selectTab(id: tab1Id)
        #expect(manager.activeTabId == tab1Id)
        #expect(manager.terminalView === manager.tabs[0].terminalView)

        // Cap at 5 tabs
        _ = manager.createNewTab()
        _ = manager.createNewTab()
        let tab5Id = manager.createNewTab()
        #expect(manager.tabs.count == 5)
        let overflowId = manager.createNewTab()
        #expect(manager.tabs.count == 5)
        #expect(overflowId == tab5Id)

        // Close active tab and verify fallback selection
        manager.closeTab(id: tab5Id)
        #expect(manager.tabs.count == 4)

        // Close all tabs -> automatically recreates tab 1
        for id in manager.tabs.map(\.id) {
            manager.closeTab(id: id)
        }
        #expect(manager.tabs.count == 1)
        #expect(manager.tabs[0].title.hasSuffix(" 1"))

        // Shell path escaping and cd Finder fallback
        let escaped = TerminalManager.shellEscapedPath("/Users/char/My Folder's Test")
        #expect(escaped == "'/Users/char/My Folder'\\''s Test'")

        let cdPath = manager.cdToFrontmostFinderDirectory()
        #expect(cdPath != nil)
        #expect(!(cdPath ?? "").isEmpty)
    }

    @Test("ScriptsPluginState supports live streaming output and stopRunningScript")
    @MainActor
    func testScriptRunwayStreamingAndStop() async {
        let storage = ScopedPluginStorage(pluginId: "test-scripts-\(UUID().uuidString)")
        let state = ScriptsPluginState(storage: storage)

        let tail = ScriptRunwayService.tailNonEmptyLines(from: "line1\n\nline2\nline3\nline4\nline5\n", maxLines: 4)
        #expect(tail == "line2\nline3\nline4\nline5")

        let echoAction = ScriptActionItem(
            id: "stream-test",
            name: "Stream Echo",
            systemIcon: "terminal",
            commandType: .shell,
            scriptContent: "printf 'step 1\\nstep 2\\nstep 3\\n'",
            description: "Streams three lines",
            showNotification: false
        )
        let res = await state.executeAction(echoAction)
        #expect(res.success == true)
        #expect(state.liveStreamingOutput.contains("step 3"))
        #expect(state.lastOutput?.contains("step 3") == true)

        state.stopRunningScript()
        #expect(state.isRunning == false)
        #expect(state.lastOutput == "Stopped by user")
        #expect(state.liveStreamingOutput == "Stopped by user")
    }

    @Test("Stop kills the command itself, not just the shell that started it")
    @MainActor
    func testStopKillsTheRunningCommand() async {
        // `sleep 8; echo late` makes zsh fork. A SIGTERM aimed at zsh alone
        // leaves `sleep` running and, because that process still holds the
        // output pipe, the run only ends when the sleep does — the old
        // behaviour, where "Stop" reported success and nothing stopped.
        let runway = ScriptRunwayService()
        let action = ScriptActionItem(
            id: "stop-kills-\(UUID().uuidString)",
            name: "Slow",
            systemIcon: "hourglass",
            commandType: .shell,
            scriptContent: "sleep 8; echo late",
            description: "Runs long enough to be stopped",
            showNotification: false
        )

        let run = Task { await runway.executeAction(action) }
        try? await Task.sleep(for: .milliseconds(700))
        #expect(runway.isRunning)

        let stoppedAt = Date()
        runway.stopRunningScript()
        let result = await run.value
        let elapsed = Date().timeIntervalSince(stoppedAt)

        #expect(result.message.contains("Stopped"))
        #expect(elapsed < 4.0, "Stop took \(elapsed)s: the child process survived the shell")
    }

    @Test("A second run is refused while the first one is still active")
    func testConcurrentRunIsRefusedInsteadOfReplacingTheProcess() async {
        let runway = ScriptRunwayService()
        let action = ScriptActionItem(
            id: "refuse-concurrent-\(UUID().uuidString)",
            name: "Slow",
            systemIcon: "hourglass",
            commandType: .shell,
            scriptContent: "sleep 3",
            description: "Occupies the single process slot",
            showNotification: false
        )

        let first = Task { await runway.executeAction(action) }
        try? await Task.sleep(for: .milliseconds(500))
        #expect(runway.isRunning)

        let second = await runway.executeAction(action)
        #expect(second.success == false)
        #expect(second.message.contains("Stop the running script first"))

        runway.stopRunningScript()
        _ = await first.value
    }

    @Test("TodoPlugin assigns overdue (#FF453A) and due-today (#FF9F0A) chromatic tints and setDueDate")
    @MainActor
    func testTodoUrgencyChromaticTintsAndSetDueDate() {
        let now = Date()
        let overdueTodo = TodoItem(
            id: "todo-overdue",
            title: "Overdue Task",
            listTitle: "Work",
            listColorHex: "#30D158",
            dueDate: now.addingTimeInterval(-3600),
            isCompleted: false
        )
        let overduePres = TodoPlugin.urgencyPresentation(for: overdueTodo, now: now)
        #expect(overduePres.tintColorHex == "#FF453A")
        #expect(overduePres.badge == "OVERDUE")

        // Completed overdue task should NOT show overdue alert tint
        var completedOverdue = overdueTodo
        completedOverdue.isCompleted = true
        let completedPres = TodoPlugin.urgencyPresentation(for: completedOverdue, now: now)
        #expect(completedPres.tintColorHex == "#30D158")
        #expect(completedPres.badge == nil)

        // Due today (future time today, or tested via Calendar.current.isDateInToday)
        if let endOfToday = Calendar.current.date(bySettingHour: 23, minute: 59, second: 0, of: now), endOfToday > now {
            let todayTodo = TodoItem(
                id: "todo-today",
                title: "Today Task",
                listTitle: "Work",
                listColorHex: "#30D158",
                dueDate: endOfToday,
                isCompleted: false
            )
            let todayPres = TodoPlugin.urgencyPresentation(for: todayTodo, now: now)
            #expect(todayPres.tintColorHex == "#FF9F0A")
            #expect(todayPres.badge == "TODAY")
        }

        // Test setDueDate on TodoPluginState
        let storage = ScopedPluginStorage(pluginId: "test-todo-\(UUID().uuidString)")
        let todoState = TodoPluginState(storage: storage)
        todoState.addTodo(title: "Check deadline")
        let addedId = todoState.todos.last!.id
        let tomorrowDate = TodoPluginState.dueTomorrowAt09(from: now)
        todoState.setDueDate(id: addedId, date: tomorrowDate)
        #expect(todoState.todos.first(where: { $0.id == addedId })?.dueDate == tomorrowDate)

        todoState.setDueDate(id: addedId, date: nil)
        #expect(todoState.todos.first(where: { $0.id == addedId })?.dueDate == nil)
    }

    @Test("NotesPluginState cross-tag search filtering and Music preferred height 295pt")
    @MainActor
    func testNotesCrossTagSearchAndMusicHeight() {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("purah_notes_search_\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let storage = ScopedPluginStorage(pluginId: "test-notes-search-\(UUID().uuidString)")
        let fileStorage = PurahPluginFileStorage(pluginId: "test-notes-search", customBaseDirectory: tempDir)
        let state = NotesPluginState(storage: storage, fileStorage: fileStorage)

        _ = state.createNote(title: "Kubernetes Deploy", tag: "Work", content: "kubectl apply -f cluster.yaml")
        _ = state.createNote(title: "Grocery List", tag: "General", content: "Matcha green tea and oat milk")

        let k8sMatches = state.searchNotes(query: "kubectl")
        #expect(k8sMatches.count == 1)
        #expect(k8sMatches.first?.tag == "Work")

        let matchaMatches = state.searchNotes(query: "matcha")
        #expect(matchaMatches.count == 1)
        #expect(matchaMatches.first?.title == "Grocery List")

        let store = TestDefaults.makeWorkspaceStore("terminalplugintests")
        #expect(store.preferredDrawerHeight(for: "music") == 295.0)

        let rawLrc = "[00:05.00] First line\n[00:12.00] Second active line\n[00:20.00] Third line"
        #expect(LyricsDisplayView.activeLyricLine(in: rawLrc, at: 14.0) == "Second active line")
    }

    @Test("Font change and frame resize compute identical terminal column counts (inline progress parity)")
    @MainActor
    func testFontChangeAndResizeComputeIdenticalColumns() {
        let frame = CGRect(x: 0, y: 0, width: 486, height: 340)
        let termView = PurahTerminalView(frame: frame)
        let palette = ThemePalette.palette(for: .native)

        TerminalManager.shared.applyAppearanceSettings(
            to: termView,
            fontFamily: "Menlo",
            fontSize: 11.5,
            palette: palette,
            forceFontUpdate: true,
            isDark: true
        )
        let colsAfterFont = termView.getTerminal().cols
        let rowsAfterFont = termView.getTerminal().rows
        #expect(colsAfterFont > 20)
        #expect(rowsAfterFont > 10)

        // Triggering AppKit setFrameSize with the exact same bounds must agree
        // with setupOptions / resetFont so PTY ws_col never exceeds rendered cols.
        termView.setFrameSize(frame.size)
        #expect(termView.getTerminal().cols == colsAfterFont)
        #expect(termView.getTerminal().rows == rowsAfterFont)

        // Changing font size must also stay identical across resetFont and setFrameSize.
        TerminalManager.shared.applyAppearanceSettings(
            to: termView,
            fontFamily: "Menlo",
            fontSize: 13.0,
            palette: palette,
            forceFontUpdate: true,
            isDark: true
        )
        let colsAfterLargerFont = termView.getTerminal().cols
        #expect(colsAfterLargerFont < colsAfterFont)
        termView.setFrameSize(frame.size)
        #expect(termView.getTerminal().cols == colsAfterLargerFont)
    }

    @Test("Dark and Light terminal color schemes keep 16 ANSI colors and distinct foreground polarity")
    @MainActor
    func testTerminalColorSchemePalettesAndContrast() throws {
        let dark = TerminalColorSchemePalette.spec(isDark: true)
        let light = TerminalColorSchemePalette.spec(isDark: false)

        #expect(dark.ansi16.count == 16)
        #expect(light.ansi16.count == 16)

        let darkFg = try #require(dark.foreground.usingColorSpace(.sRGB))
        let lightFg = try #require(light.foreground.usingColorSpace(.sRGB))
        let darkLum = TagTintContrast.relativeLuminance(.init(red: Double(darkFg.redComponent), green: Double(darkFg.greenComponent), blue: Double(darkFg.blueComponent), alpha: 1))
        let lightLum = TagTintContrast.relativeLuminance(.init(red: Double(lightFg.redComponent), green: Double(lightFg.greenComponent), blue: Double(lightFg.blueComponent), alpha: 1))

        #expect(darkLum > 0.70, "Dark mode terminal ink should be bright and crisp")
        #expect(lightLum < 0.05, "Light mode terminal ink should be deep charcoal")

        // Verify applying Light vs Dark updates nativeForegroundColor and keeps nativeBackgroundColor clear
        let termView = PurahTerminalView(frame: CGRect(x: 0, y: 0, width: 400, height: 240))
        let palette = ThemePalette.palette(for: .native)

        TerminalManager.shared.applyAppearanceSettings(to: termView, fontFamily: "Menlo", fontSize: 12, palette: palette, isDark: true)
        #expect(termView.nativeBackgroundColor.cgColor.alpha == 0)
        #expect(termView.nativeForegroundColor == dark.foreground)

        // SGR 7 reverse-video (used by zsh bracketed paste) must feed cleanly without crashing
        termView.feed(text: "\u{1B}[7mpasted-cmd\u{1B}[0m")
        let bufferText = String(data: termView.getTerminal().getBufferAsData(), encoding: .utf8) ?? ""
        #expect(bufferText.contains("pasted-cmd"))

        TerminalManager.shared.applyAppearanceSettings(to: termView, fontFamily: "Menlo", fontSize: 12, palette: palette, isDark: false)
        #expect(termView.nativeBackgroundColor.cgColor.alpha == 0)
        #expect(termView.nativeForegroundColor == light.foreground)
    }
}
