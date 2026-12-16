// Tests/PurahCoreTests/Phase6ScriptsTerminalHandoffMusicTests.swift
import Foundation
import Testing
import AppKit
@testable import PurahCore
@testable import PurahUI

@Suite("Phase 6.3 Scripts, Terminal, Handoff & Music Tests", .serialized)
@MainActor
struct Phase6ScriptsTerminalHandoffMusicTests {

    // MARK: - 1. Scripts Login-Shell PATH, Per-Script cwd, Concurrency & Run History

    @Test("Login-shell PATH merge preserves order, deduplicates, and guarantees Homebrew fallback")
    func testScriptsLoginShellPATHMergeAndProbeFallback() async {
        let merged = ScriptRunwayService.mergePATH(
            loginPATH: "/Users/dev/.cargo/bin:/opt/homebrew/bin:/usr/bin",
            existingPATH: "/usr/bin:/usr/local/bin",
            fallback: ScriptRunwayService.fallbackLoginShellPATH
        )
        let components = merged.split(separator: ":").map(String.init)
        #expect(components.first == "/Users/dev/.cargo/bin")
        #expect(components.contains("/opt/homebrew/bin"))
        #expect(components.contains("/usr/local/bin"))
        #expect(components.filter { $0 == "/usr/bin" }.count == 1)

        ScriptRunwayService.resetCachedLoginShellPATH()
        defer { ScriptRunwayService.resetCachedLoginShellPATH() }

        let fallbackResult = await ScriptRunwayService.resolveLoginShellPATH(
            shellPath: "/bin/zsh",
            timeout: 0.2,
            probe: { _, _ in nil }
        )
        #expect(fallbackResult.contains("/opt/homebrew/bin"))
        #expect(fallbackResult.contains("/usr/local/bin"))

        ScriptRunwayService.resetCachedLoginShellPATH()
        let probedResult = await ScriptRunwayService.resolveLoginShellPATH(
            shellPath: "/bin/zsh",
            timeout: 0.2,
            probe: { _, _ in "/custom/nvm/bin:/opt/homebrew/bin" }
        )
        #expect(probedResult.hasPrefix("/custom/nvm/bin:"))
    }

    @Test("ScriptActionItem decodes legacy JSON without workingDirectory and executes in custom cwd")
    func testScriptsWorkingDirectoryBackwardCompatAndExecution() async throws {
        let legacyJSON = """
        {
            "id": "legacy-script",
            "name": "Legacy",
            "systemIcon": "terminal",
            "commandType": "shell",
            "scriptContent": "echo hi",
            "description": "No cwd",
            "showNotification": false
        }
        """
        let decoded = try JSONDecoder().decode(ScriptActionItem.self, from: Data(legacyJSON.utf8))
        #expect(decoded.workingDirectory == nil)
        #expect(decoded.normalizedWorkingDirectory == nil)

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("purah-script-cwd-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let service = ScriptRunwayService(defaults: TestDefaults.make("scripts-cwd-service"))
        let action = ScriptActionItem(
            id: "cwd-check",
            name: "Check CWD",
            systemIcon: "terminal",
            commandType: .shell,
            scriptContent: "pwd",
            description: "Print working directory",
            showNotification: false,
            workingDirectory: tempDir.path
        )
        let result = await service.executeAction(action)
        #expect(result.success)
        let expectedPath = tempDir.resolvingSymlinksInPath().path
        #expect(result.message.contains(expectedPath))
        #expect(service.latestRunRecord(for: action.id)?.exitCode == 0)
        #expect(service.latestRunRecord(for: action.id)?.succeeded == true)
    }

    @Test("Independent scripts run concurrently while duplicate runs of the same script are blocked")
    func testScriptsConcurrentPerActionExecution() async {
        let service = ScriptRunwayService(defaults: TestDefaults.make("scripts-concurrent-service"))
        let first = ScriptActionItem(
            id: "concurrent-a",
            name: "Script A",
            systemIcon: "terminal",
            commandType: .shell,
            scriptContent: "sleep 0.25 && echo DONE_A",
            description: "Slow A",
            showNotification: false
        )
        let second = ScriptActionItem(
            id: "concurrent-b",
            name: "Script B",
            systemIcon: "terminal",
            commandType: .shell,
            scriptContent: "echo DONE_B",
            description: "Fast B",
            showNotification: false
        )

        let taskA = Task { @MainActor in
            await service.executeAction(first)
        }
        try? await Task.sleep(for: .milliseconds(50))
        #expect(service.isRunning(actionId: first.id))
        #expect(service.isRunning)

        // Running the SAME script A concurrently is refused
        let duplicateResult = await service.executeAction(first)
        #expect(!duplicateResult.success)

        // Running an INDEPENDENT script B concurrently succeeds!
        let resultB = await service.executeAction(second)
        #expect(resultB.success)
        #expect(resultB.message.contains("DONE_B"))

        let resultA = await taskA.value
        #expect(resultA.success)
        #expect(resultA.message.contains("DONE_A"))
        #expect(!service.isRunning)
        #expect(service.runningActionIds.isEmpty)
    }

    @Test("ScriptRunRecord enforces 16 KB output cap and retains at most 10 runs per action")
    func testScriptsRunHistoryCapAndTruncation() async {
        let oversized = String(repeating: "A", count: ScriptRunRecord.maximumOutputBytes + 4_096)
        let bounded = ScriptRunRecord.boundedOutput(from: oversized, alreadyTruncated: false)
        #expect(bounded.wasTruncated)
        #expect(bounded.text.utf8.count <= ScriptRunRecord.maximumOutputBytes)

        let service = ScriptRunwayService(defaults: TestDefaults.make("scripts-history-service"))
        let action = ScriptActionItem(
            id: "history-cap",
            name: "History Cap",
            systemIcon: "terminal",
            commandType: .shell,
            scriptContent: "echo run-line",
            description: "Run many times",
            showNotification: false
        )
        for _ in 0..<(ScriptRunRecord.maximumRecordsPerAction + 3) {
            let res = await service.executeAction(action)
            #expect(res.success)
        }
        let history = service.runHistory(for: action.id)
        #expect(history.count == ScriptRunRecord.maximumRecordsPerAction)
        #expect(history.first?.exitCode == 0)
        #expect((history.first?.durationSeconds ?? -1) >= 0)
    }

    // MARK: - 2. Terminal OSC 7, Live Titles, Search, Scrollback & Bash/Fish Integration

    @Test("OSC 7 parser decodes percent-encoded file URLs, home paths, and root directory")
    func testTerminalOSC7ParserAndLiveTitles() {
        let parsedRepo = TerminalManager.parseOSC7Directory(
            "file://MacBook.local/Users/alice/My%20Project",
            homeDirectory: "/Users/alice"
        )
        #expect(parsedRepo?.path == "/Users/alice/My Project")
        #expect(parsedRepo?.displayName == "My Project")

        let parsedHome = TerminalManager.parseOSC7Directory(
            "file:///Users/alice",
            homeDirectory: "/Users/alice"
        )
        #expect(parsedHome?.path == "/Users/alice")
        #expect(parsedHome?.displayName == "~")

        let parsedRoot = TerminalManager.parseOSC7Directory(
            "file://localhost/",
            homeDirectory: "/Users/alice"
        )
        #expect(parsedRoot?.path == "/")
        #expect(parsedRoot?.displayName == "/")

        // Verify live per-tab title updates via OSC 7 and terminal title escape sequences
        let manager = TerminalManager()
        let coordinator = TerminalManagerCoordinator()
        let palette = ThemePalette.palette(for: .native)
        manager.ensureTerminalView(
            delegate: coordinator,
            fontFamily: "Menlo",
            fontSize: 12,
            palette: palette
        )
        guard let initialTab = manager.tabs.first(where: { $0.id == manager.activeTabId }) ?? manager.tabs.first else {
            Issue.record("Expected active terminal tab and view")
            return
        }
        let termView = initialTab.terminalView
        #expect(!initialTab.displayTitle.isEmpty)

        manager.updateCurrentDirectory("file://host/tmp/purah%20workspace", for: termView)
        let afterOSC7 = manager.tabs.first(where: { $0.id == initialTab.id })
        #expect(afterOSC7?.currentDirectory == "/tmp/purah workspace")
        #expect(afterOSC7?.currentDirectoryName == "purah workspace")
        #expect(afterOSC7?.displayTitle == "purah workspace")

        manager.updateTerminalTitle("vim README.md", for: termView)
        let afterTitle = manager.tabs.first(where: { $0.id == initialTab.id })
        #expect(afterTitle?.customTitle == "vim README.md")
        #expect(afterTitle?.displayTitle == "vim README.md")
    }

    @Test("Terminal default scrollback is 5,000 lines, search matches navigate cleanly, and busy cd is guarded")
    func testTerminalScrollbackSearchAndBusyCdGuard() {
        #expect(TerminalManager.defaultScrollbackLines == 5_000)

        let defaults = TestDefaults.make("terminal-p6-state")
        let storage = ScopedPluginStorage(pluginId: "terminal", defaults: defaults)
        let state = TerminalPluginState(storage: storage)
        #expect(state.scrollbackLines == 5_000)

        state.scrollbackLines = 10_000
        state.save()
        let reloaded = TerminalPluginState(storage: storage)
        #expect(reloaded.scrollbackLines == 10_000)

        // Pure search matching
        let matches = TerminalManager.findMatches(
            query: "error",
            in: "line 1 ok\nError: build failed\nwarning\nfatal ERROR in main"
        )
        #expect(matches.count == 2)
        #expect(matches[0].lineIndex == 1)
        #expect(matches[1].lineIndex == 3)

        // Busy guard on cdToFrontmostFinderDirectory
        let store = TestDefaults.makeWorkspaceStore("terminal-busy-cd")
        let manager = TerminalManager()
        manager.workspaceStore = store
        manager.isForegroundCommandRunning = true
        var warningToast: String?
        store.onCapacityWarningToast = { msg in warningToast = msg }

        let blocked = manager.cdToFrontmostFinderDirectory()
        #expect(blocked == nil)
        #expect(warningToast == "terminal.cdBlockedWhileBusy".localized)
    }

    @Test("Bash and Fish shell integration scripts stage into isolated temp dir and emit completion events")
    func testTerminalBashAndFishIntegrationAndCompletionAlerts() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("purah-shell-int-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        #expect(TerminalShellKind.detect(shellPath: "/bin/zsh") == .zsh)
        #expect(TerminalShellKind.detect(shellPath: "/opt/homebrew/bin/bash") == .bash)
        #expect(TerminalShellKind.detect(shellPath: "/opt/homebrew/bin/fish") == .fish)

        let endpoint = TerminalSuggestionBridge.Endpoint(port: 54321, token: "test-token")

        // Bash staging
        var bashEnv = ["HOME": tempDir.path]
        TerminalShellIntegration.prepare(
            environment: &bashEnv,
            shellPath: "/bin/bash",
            baseDirectory: tempDir,
            endpointOverride: endpoint
        )
        let bashRCPath = bashEnv["PURAH_BASH_RCFILE"]
        #expect(bashRCPath != nil)
        let bashContent = try String(contentsOfFile: bashRCPath!, encoding: .utf8)
        #expect(bashContent.contains("PROMPT_COMMAND"))
        #expect(bashContent.contains("trap '__purah_bash_preexec' DEBUG"))
        #expect(bashContent.contains("\\e]7;file://"))
        #expect(bashContent.contains("/v1/done"))
        let bashLaunch = TerminalShellIntegration.launchConfiguration(for: "/bin/bash", environment: bashEnv)
        #expect(bashLaunch.args.contains("--rcfile"))

        // Fish staging
        var fishEnv = ["HOME": tempDir.path]
        TerminalShellIntegration.prepare(
            environment: &fishEnv,
            shellPath: "/opt/homebrew/bin/fish",
            baseDirectory: tempDir,
            endpointOverride: endpoint
        )
        let fishScriptPath = fishEnv["PURAH_FISH_INTEGRATION"]
        #expect(fishScriptPath != nil)
        let fishContent = try String(contentsOfFile: fishScriptPath!, encoding: .utf8)
        #expect(fishContent.contains("fish_preexec"))
        #expect(fishContent.contains("fish_postexec"))
        #expect(fishContent.contains("CMD_DURATION"))
        #expect(fishContent.contains("\\e]7;file://"))
        let fishLaunch = TerminalShellIntegration.launchConfiguration(for: "/opt/homebrew/bin/fish", environment: fishEnv)
        #expect(fishLaunch.args.contains("-C"))

        // Completion success vs error differentiation
        let ok = TerminalCommandCompletion.parse(from: ["command": "swift test", "status": "0", "duration_ms": "1420"])
        #expect(ok.isSuccess)
        #expect(ok.exitCode == 0)
        #expect(ok.formattedDuration == "1.4s")

        let fail = TerminalCommandCompletion.parse(from: ["command": "make release", "status": "2", "duration_ms": "350"])
        #expect(!fail.isSuccess)
        #expect(fail.exitCode == 2)
        #expect(fail.formattedDuration == "350ms")

        let store = TestDefaults.makeWorkspaceStore("terminal-completion-alerts")
        let termDefaults = TestDefaults.make("terminal-completion-state")
        let termState = TerminalPluginState(storage: ScopedPluginStorage(pluginId: "terminal", defaults: termDefaults))
        var toasts: [(String, String?)] = []
        store.onToast = { msg, icon in toasts.append((msg, icon)) }

        TerminalPlugin.handleCommandCompletion(ok, state: termState, store: store)
        #expect(!termState.hasFailedCompletionAlert)
        #expect(toasts.last?.1 == "checkmark.circle.fill")

        TerminalPlugin.handleCommandCompletion(fail, state: termState, store: store)
        #expect(termState.hasFailedCompletionAlert)
        #expect(toasts.last?.1 == "exclamationmark.triangle.fill")
        #expect(toasts.last?.0.contains("2") == true)
    }

    // MARK: - 3. Complete 10-Pod Cross-Pod Handoff Graph & Drag Intent Badges

    @Test("Full 10-pod Handoff graph routes AI/Calendar/Vitals/Scripts/Music sends and Clipboard/Scripts receives")
    func testCompleteTenPodHandoffGraphAndBadges() {
        let store = TestDefaults.makeWorkspaceStore("ten-pod-handoff")
        let registry = PluginRegistry()

        let (clipService, clipCleanup) = SystemClipboardSyncService.createIsolatedTestService()
        defer { clipCleanup() }

        let clipState = ClipboardPluginState(
            storage: ScopedPluginStorage(pluginId: "clipboard", defaults: TestDefaults.make("handoff-clip")),
            service: clipService
        )
        let scriptsState = ScriptsPluginState(
            storage: ScopedPluginStorage(pluginId: "scripts", defaults: TestDefaults.make("handoff-scripts")),
            runwayService: ScriptRunwayService(defaults: TestDefaults.make("handoff-scripts-svc"))
        )
        let notesState = NotesPluginState(
            storage: ScopedPluginStorage(pluginId: "notes", defaults: TestDefaults.make("handoff-notes"))
        )
        let todoState = TodoPluginState(
            storage: ScopedPluginStorage(pluginId: "todos", defaults: TestDefaults.make("handoff-todos"))
        )
        let dropState = ShelfPluginState(
            storage: ScopedPluginStorage(pluginId: "dropshelf", defaults: TestDefaults.make("handoff-drop"))
        )
        let aiState = AIAssistantPluginState(
            storage: ScopedPluginStorage(pluginId: "ai", defaults: TestDefaults.make("handoff-ai"))
        )
        let termState = TerminalPluginState(
            storage: ScopedPluginStorage(pluginId: "terminal", defaults: TestDefaults.make("handoff-term"))
        )
        let calState = CalendarPluginState(
            storage: ScopedPluginStorage(pluginId: "calendar", defaults: TestDefaults.make("handoff-cal"))
        )
        let vitalsState = VitalsPluginState(
            storage: ScopedPluginStorage(pluginId: "vitals", defaults: TestDefaults.make("handoff-vitals"))
        )
        let musicState = MusicPluginState(
            storage: ScopedPluginStorage(pluginId: "music", defaults: TestDefaults.make("handoff-music")),
            syncService: SystemMusicSyncService()
        )

        let aiPlugin = AIAssistantPlugin(state: aiState)
        let clipPlugin = ClipboardPlugin(state: clipState)
        let notesPlugin = QuickNotesPlugin(state: notesState)
        let todosPlugin = TodoPlugin(state: todoState)
        let dropPlugin = DropShelfPlugin(state: dropState)
        let termPlugin = TerminalPlugin(state: termState)
        let scriptsPlugin = ScriptRunwayPlugin(state: scriptsState)
        let calPlugin = CalendarPlugin(state: calState)
        let vitalsPlugin = HardwareVitalsPlugin(state: vitalsState)
        let musicPlugin = MusicPlugin(state: musicState)

        let allPlugins: [any PurahPodPlugin] = [
            aiPlugin, clipPlugin, notesPlugin, todosPlugin, dropPlugin,
            termPlugin, scriptsPlugin, calPlugin, vitalsPlugin, musicPlugin
        ]
        for plugin in allPlugins {
            registry.register(plugin)
        }
        store.pods = allPlugins.map { plugin in
            SlotPod(
                id: plugin.manifest.id,
                name: plugin.manifest.displayName,
                systemIcon: plugin.manifest.systemIcon,
                edge: plugin.manifest.defaultEdge,
                range: NormalizedRange(start: 0.0, length: 0.1),
                ambientStyle: .segmentGauge,
                preferredZone: plugin.manifest.preferredZone,
                ergonomicWeight: plugin.manifest.ergonomicWeight,
                isEnabled: true
            )
        }

        // 1) AI sends reply -> destinations include Notes, Clipboard, Todos, Terminal, Scripts (and exclude AI)
        let aiPayload = AIAssistantDrawerView.replyHandoffPayload(
            text: "```bash\nbrew update && brew upgrade\n```",
            roleTitle: "Terminal Helper"
        )
        #expect(aiPayload != nil)
        let aiDestinations = PurahHandoffRouter.availableDestinations(
            for: .text,
            excluding: "ai",
            store: store,
            registry: registry
        )
        let aiDestPodIds = Set(aiDestinations.map(\.pluginId))
        #expect(!aiDestPodIds.contains("ai"))
        #expect(aiDestPodIds.contains("notes"))
        #expect(aiDestPodIds.contains("clipboard"))
        #expect(aiDestPodIds.contains("todo"))
        #expect(aiDestPodIds.contains("terminal"))
        #expect(aiDestPodIds.contains("scripts"))

        // 2) AI -> Scripts creates a draft action extracting the fenced shell command (without running it)
        let initialActionCount = scriptsState.actions.count
        let savedToScripts = PurahHandoffRouter.deliver(
            aiPayload!,
            toPluginId: "scripts",
            targetId: "new_script",
            store: store,
            registry: registry
        )
        #expect(savedToScripts)
        #expect(scriptsState.actions.count == initialActionCount + 1)
        #expect(scriptsState.actions.last?.scriptContent == "brew update && brew upgrade")
        #expect(scriptsState.actions.last?.commandType == .shell)

        // 3) Scripts sends run output -> Clipboard receives cleanly
        let sampleAction = scriptsState.actions.last!
        let sampleRecord = ScriptRunRecord(
            actionId: sampleAction.id,
            actionName: sampleAction.name,
            exitCode: 0,
            durationSeconds: 0.42,
            output: "Already up-to-date.",
            wasTruncated: false,
            succeeded: true
        )
        let scriptOutPayload = ScriptRunwayPlugin.handoffPayload(for: sampleAction, record: sampleRecord)
        #expect(scriptOutPayload?.sourcePluginId == "scripts")
        let deliveredToClipboard = PurahHandoffRouter.deliver(
            scriptOutPayload!,
            toPluginId: "clipboard",
            targetId: "copy",
            store: store,
            registry: registry
        )
        #expect(deliveredToClipboard)
        let latestClipText = clipState.items.first.flatMap { clipState.fullText(for: $0) } ?? ""
        #expect(latestClipText.contains("Already up-to-date."))

        // 4) Clipboard also accepts color handoff cleanly
        let colorDelivered = clipState.receiveHandoff(
            PurahHandoffPayload.color("#FF6B35"),
            writeToSystemPasteboard: false
        )
        #expect(colorDelivered)
        #expect(clipState.items.first?.type.colorHex == "#FF6B35")

        // 5) Calendar event -> sends to Clipboard / Notes
        let now = Date()
        let event = CalendarEventItem(
            id: "evt-1",
            title: "Architecture Sync",
            location: "Room 402",
            calendarTitle: "Engineering",
            url: URL(string: "https://meet.example.com/sync"),
            notes: "Review Phase 6.3 handoff graph",
            startTime: now,
            endTime: now.addingTimeInterval(1800)
        )
        let calPayload = CalendarPlugin.handoffPayload(for: event)
        #expect(calPayload.sourcePluginId == "calendar")
        #expect(calPayload.text?.contains("Architecture Sync") == true)
        #expect(calPayload.text?.contains("Room 402") == true)
        #expect(calPayload.text?.contains("https://meet.example.com/sync") == true)
        #expect(PurahHandoffRouter.deliver(calPayload, toPluginId: "clipboard", store: store, registry: registry))

        // 6) Vitals system summary & process summary -> sends cleanly
        var metrics = HardwareVitalsInfo()
        metrics.chipModelName = "Apple M4 Max"
        metrics.cpuUsage = 0.42
        metrics.memoryUsage = 0.65
        metrics.memoryUsedGB = 20.8
        metrics.memoryTotalGB = 32.0
        let sysPayload = HardwareVitalsPlugin.systemSummaryPayload(metrics: metrics)
        #expect(sysPayload.sourcePluginId == "vitals")
        #expect(sysPayload.text?.contains("Apple M4 Max") == true)
        #expect(sysPayload.text?.contains("CPU: 42%") == true)
        #expect(PurahHandoffRouter.deliver(sysPayload, toPluginId: "clipboard", store: store, registry: registry))

        let proc = ProcessInfoItem(id: 4242, name: "swift-frontend", cpuPercent: 88.5, memoryPercent: 3.2, memoryMB: 1024)
        let procPayload = HardwareVitalsPlugin.processSummaryPayload(process: proc)
        #expect(procPayload.sourcePluginId == "vitals")
        #expect(procPayload.text?.contains("swift-frontend (PID 4242)") == true)

        // 7) Music Now Playing -> sends cleanly
        let track = MusicTrackInfo(
            title: "Time",
            artist: "Hans Zimmer",
            album: "Inception",
            sourceApp: "Spotify",
            sourceBundleId: "com.spotify.client"
        )
        let musicPayload = MusicPlugin.handoffPayload(for: track)
        #expect(musicPayload?.sourcePluginId == "music")
        #expect(musicPayload?.text?.contains("Time — Hans Zimmer") == true)

        // 8) Drag-over intent badges exist for every receiving pod and nil for non-drop pods
        #expect(PurahHandoffRouter.dragIntentBadge(for: aiPlugin)?.title == "handoff.target.ask_ai".localized)
        #expect(PurahHandoffRouter.dragIntentBadge(for: notesPlugin)?.title == "handoff.target.new_note".localized)
        #expect(PurahHandoffRouter.dragIntentBadge(for: clipPlugin)?.title == "handoff.badge.copy".localized)
        #expect(PurahHandoffRouter.dragIntentBadge(for: scriptsPlugin)?.title == "handoff.badge.save_script".localized)
        #expect(PurahHandoffRouter.dragIntentBadge(for: termPlugin)?.title == "handoff.badge.run".localized)
        #expect(PurahHandoffRouter.dragIntentBadge(for: todosPlugin)?.title == "handoff.target.new_todo".localized)
        #expect(PurahHandoffRouter.dragIntentBadge(for: dropPlugin)?.title == "handoff.badge.stash".localized)
        #expect(PurahHandoffRouter.dragIntentBadge(for: calPlugin) == nil)
        #expect(PurahHandoffRouter.dragIntentBadge(for: vitalsPlugin) == nil)
        #expect(PurahHandoffRouter.dragIntentBadge(for: musicPlugin) == nil)
    }

    // MARK: - 4. Perl-Free Music Fallback (Apple Music + Spotify) & Dynamic Launcher

    @Test("Perl-free Music fallback supports Apple Music and Spotify with ms duration normalization")
    func testMusicPerlFreeAppleMusicAndSpotifyFallback() async {
        let bridge = SystemMediaRemoteBridge.shared
        bridge.isAvailableOverride = false
        bridge.perlHelperAvailableOverride = false
        defer {
            bridge.isAvailableOverride = nil
            bridge.perlHelperAvailableOverride = nil
        }
        #expect(!bridge.isAvailable)
        #expect(!bridge.isPerlHelperAvailable)

        #expect(SystemMusicSyncService.appleMusicPollScript().contains("tell application \"Music\""))
        #expect(SystemMusicSyncService.spotifyPollScript().contains("tell application \"Spotify\""))

        #expect(SystemMusicSyncService.parseSpotifyDurationSeconds(215_000) == 215.0)
        #expect(SystemMusicSyncService.parseSpotifyDurationSeconds(198.5) == 198.5)
        #expect(SystemMusicSyncService.parseSpotifyDurationSeconds(0) == 180.0)

        let pausedApple = ScriptedPlayerSnapshot(
            sourceApp: "Apple Music",
            sourceBundleId: "com.apple.Music",
            isPlaying: false,
            title: "Paused Song",
            artist: "Artist A",
            album: "Album A",
            positionSeconds: 12,
            durationSeconds: 200
        )
        let playingSpotify = ScriptedPlayerSnapshot(
            sourceApp: "Spotify",
            sourceBundleId: "com.spotify.client",
            isPlaying: true,
            title: "Midnight City",
            artist: "M83",
            album: "Hurry Up, We're Dreaming",
            positionSeconds: 45,
            durationSeconds: 243
        )
        let winner = SystemMusicSyncService.resolveFallbackSnapshot(
            appleMusic: pausedApple,
            spotify: playingSpotify,
            preferredBundleId: "com.apple.Music"
        )
        #expect(winner == playingSpotify)

        let pausedSpotify = ScriptedPlayerSnapshot(
            sourceApp: "Spotify",
            sourceBundleId: "com.spotify.client",
            isPlaying: false,
            title: "Midnight City",
            artist: "M83",
            album: "Hurry Up, We're Dreaming",
            positionSeconds: 45,
            durationSeconds: 243
        )
        let preferredWinner = SystemMusicSyncService.resolveFallbackSnapshot(
            appleMusic: pausedApple,
            spotify: pausedSpotify,
            preferredBundleId: "com.spotify.client"
        )
        #expect(preferredWinner == pausedSpotify)

        // End-to-end pollCurrentPlayingState populates store for Spotify without MediaRemote/Perl
        let store = TestDefaults.makeWorkspaceStore("music-fallback-poll")
        let service = SystemMusicSyncService()
        service.allowsFallbackPollingInTests = true
        service.mediaRemoteAvailabilityChecker = { false }
        service.scriptedPlayerPollProvider = { playingSpotify }

        await service.pollCurrentPlayingState(store: store)
        #expect(store._musicTrack.title == "Midnight City")
        #expect(store._musicTrack.artist == "M83")
        #expect(store._musicTrack.sourceApp == "Spotify")
        #expect(store._musicTrack.sourceBundleId == "com.spotify.client")
        #expect(store._musicTrack.isPlaying)
        #expect(store._musicTrack.durationSeconds == 243)

        // Switch snapshot to Apple Music and verify update
        let playingApple = ScriptedPlayerSnapshot(
            sourceApp: "Apple Music",
            sourceBundleId: "com.apple.Music",
            isPlaying: true,
            title: "Clair de Lune",
            artist: "Debussy",
            album: "Suite bergamasque",
            positionSeconds: 30,
            durationSeconds: 300
        )
        service.scriptedPlayerPollProvider = { playingApple }
        await service.pollCurrentPlayingState(store: store)
        #expect(store._musicTrack.title == "Clair de Lune")
        #expect(store._musicTrack.sourceApp == "Apple Music")
        #expect(store._musicTrack.sourceBundleId == "com.apple.Music")
    }

    @Test("Dynamic Music player launcher resolves Spotify, Apple Music, or custom player instead of hardcoded music://")
    func testMusicDynamicPlayerLaunchTargetResolution() {
        let spotifyLast = SystemMusicSyncService.preferredPlayerLaunchTarget(
            lastBundleId: "com.spotify.client",
            runningBundleChecker: { _ in false },
            installedBundleChecker: { $0 == "com.spotify.client" || $0 == "com.apple.Music" }
        )
        #expect(spotifyLast.bundleId == "com.spotify.client")
        #expect(spotifyLast.displayName == "Spotify")
        #expect(spotifyLast.schemeURL == URL(string: "spotify://"))

        let spotifyRunning = SystemMusicSyncService.preferredPlayerLaunchTarget(
            lastBundleId: nil,
            runningBundleChecker: { $0 == "com.spotify.client" },
            installedBundleChecker: { $0 == "com.spotify.client" || $0 == "com.apple.Music" }
        )
        #expect(spotifyRunning.bundleId == "com.spotify.client")
        #expect(spotifyRunning.schemeURL == URL(string: "spotify://"))

        let appleInstalled = SystemMusicSyncService.preferredPlayerLaunchTarget(
            lastBundleId: nil,
            runningBundleChecker: { _ in false },
            installedBundleChecker: { $0 == "com.apple.Music" }
        )
        #expect(appleInstalled.bundleId == "com.apple.Music")
        #expect(appleInstalled.displayName == "Apple Music")
        #expect(appleInstalled.schemeURL == URL(string: "music://"))

        let netease = SystemMusicSyncService.preferredPlayerLaunchTarget(
            lastBundleId: "com.netease.163music",
            runningBundleChecker: { _ in false },
            installedBundleChecker: { $0 == "com.netease.163music" }
        )
        #expect(netease.bundleId == "com.netease.163music")
        #expect(netease.displayName == "NetEase Music")
        #expect(netease.schemeURL == nil)
    }
}
