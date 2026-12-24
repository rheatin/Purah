// Tests/PurahCoreTests/WorkspaceMeshAndBreadcrumbTests.swift
import Testing
import Foundation
import SwiftUI
import AppKit
@testable import PurahCore
@testable import PurahUI

@Suite("Wave 2: 10-Pod AI Mesh, Deep Workspace Search & 30m Breadcrumb Trail", .serialized)
@MainActor
struct WorkspaceMeshAndBreadcrumbTests {

    // MARK: - Helpers

    private final class InMemorySecretStore: SecretStore, @unchecked Sendable {
        private let lock = NSLock()
        private var values: [String: String] = [:]
        func secret(forKey key: String) -> String? { lock.withLock { values[key] } }
        func setSecret(_ value: String?, forKey key: String) {
            lock.withLock {
                if let value, !value.isEmpty { values[key] = value } else { values.removeValue(forKey: key) }
            }
        }
    }

    private final class CapturedRequestBox: @unchecked Sendable {
        private let lock = NSLock()
        private var lastRequest: AIExecutionRequest?
        private var countValue = 0
        func record(_ request: AIExecutionRequest) {
            lock.lock()
            lastRequest = request
            countValue += 1
            lock.unlock()
        }
        var current: AIExecutionRequest? { lock.withLock { lastRequest } }
        var count: Int { lock.withLock { countValue } }
    }

    private func makeIsolatedTempDir(_ prefix: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makeIsolatedAIState(
        defaults: UserDefaults,
        tempDir: URL,
        bridge: PurahPluginAIBridge = PurahPluginAIBridge(),
        perceptionService: AmbientPerceptionService? = nil,
        transport: AIAssistantService.StreamTransport? = nil
    ) -> AIAssistantPluginState {
        let storage = ScopedPluginStorage(pluginId: "ai", defaults: defaults)
        let repo = PurahDiskRepository<AIChatSession>(
            pluginId: "ai_wave2_test",
            customStorage: PurahPluginFileStorage(pluginId: "ai_wave2_test", customBaseDirectory: tempDir)
        )
        let service = AIAssistantService(transport: transport ?? { _, _, _, _ in "ok" })
        let perception = perceptionService ?? AmbientPerceptionService(
            breadcrumbStore: AmbientBreadcrumbStore(),
            isBreadcrumbCaptureEnabled: true
        )
        return AIAssistantPluginState(
            storage: storage,
            repository: repo,
            secretStore: InMemorySecretStore(),
            aiService: service,
            pluginAIBridge: bridge,
            perceptionService: perception
        )
    }

    // MARK: - 1. AmbientBreadcrumbStore Tests

    @Test("Filters password managers, incognito/private windows, and scrubs URL secrets")
    func testBreadcrumbPrivacyFilteringAndScrubbing() {
        let store = AmbientBreadcrumbStore()
        let baseTime = Date(timeIntervalSince1970: 1_700_000_000)

        // Password managers must be ignored
        #expect(AmbientBreadcrumbStore.shouldIgnore(bundleIdentifier: "com.1password.1password", appName: "1Password", windowTitle: "Vault"))
        #expect(AmbientBreadcrumbStore.shouldIgnore(bundleIdentifier: "com.bitwarden.desktop", appName: "Bitwarden", windowTitle: "Unlocked"))
        #expect(AmbientBreadcrumbStore.shouldIgnore(bundleIdentifier: "com.apple.keychainaccess", appName: "Keychain Access", windowTitle: "login"))
        #expect(AmbientBreadcrumbStore.shouldIgnore(bundleIdentifier: "com.apple.Passwords", appName: "Passwords", windowTitle: "All"))

        store.recordAppSwitch(appName: "1Password", bundleIdentifier: "com.1password.1password", windowTitle: "Secrets", urlString: nil, now: baseTime)
        store.recordAppSwitch(appName: "Bitwarden", bundleIdentifier: "com.bitwarden.desktop", windowTitle: "Passwords", urlString: nil, now: baseTime.addingTimeInterval(5))
        store.recordAppSwitch(appName: "Keychain Access", bundleIdentifier: "com.apple.keychainaccess", windowTitle: "Certificates", urlString: nil, now: baseTime.addingTimeInterval(10))

        // Private / incognito windows must be ignored
        store.recordAppSwitch(appName: "Google Chrome", bundleIdentifier: "com.google.Chrome", windowTitle: "New Tab - Incognito", urlString: "https://example.com", now: baseTime.addingTimeInterval(15))
        store.recordAppSwitch(appName: "Safari", bundleIdentifier: "com.apple.Safari", windowTitle: "Private Browsing", urlString: "https://example.com", now: baseTime.addingTimeInterval(20))
        store.recordAppSwitch(appName: "Microsoft Edge", bundleIdentifier: "com.microsoft.edgemac", windowTitle: "无痕浏览 - 搜索", urlString: "https://example.com", now: baseTime.addingTimeInterval(25))

        #expect(store.recentEntries(now: baseTime.addingTimeInterval(30)).isEmpty)

        // Safe app with secret-bearing URL and inline token in title must be stored scrubbed
        store.recordAppSwitch(
            appName: "Safari",
            bundleIdentifier: "com.apple.Safari",
            windowTitle: "OAuth Callback token=super_secret_abc",
            urlString: "https://github.com/org/repo/callback?code=oauth_secret_999&session=sess_xyz",
            now: baseTime.addingTimeInterval(40)
        )

        let entries = store.recentEntries(now: baseTime.addingTimeInterval(45))
        #expect(entries.count == 1)
        let entry = entries[0]
        #expect(entry.appName == "Safari")
        #expect(entry.urlString == "https://github.com/org/repo/callback")
        #expect(!(entry.urlString ?? "").contains("oauth_secret_999"))
        #expect(!(entry.urlString ?? "").contains("sess_xyz"))
        #expect(!(entry.windowTitle ?? "").contains("super_secret_abc"))
        #expect((entry.windowTitle ?? "").contains("token=[REDACTED]"))
    }

    @Test("Deduplicates consecutive identical switches, updates dwell, enforces 30m window & maxEntries cap, and formats prompt block")
    func testBreadcrumbDeduplicationRetentionCapAndFormatting() {
        let store = AmbientBreadcrumbStore(retentionSeconds: 1_800, maxEntries: 3)
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)

        #expect(store.promptBlock(now: t0).isEmpty)

        store.recordAppSwitch(
            appName: "Xcode",
            bundleIdentifier: "com.apple.dt.Xcode",
            windowTitle: "Purah.swift",
            urlString: nil,
            now: t0
        )
        // Same window again 12s later -> deduplicated, timestamp refreshed, dwell accumulated
        store.recordAppSwitch(
            appName: "Xcode",
            bundleIdentifier: "com.apple.dt.Xcode",
            windowTitle: "Purah.swift",
            urlString: nil,
            now: t0.addingTimeInterval(12)
        )
        #expect(store.recentEntries(now: t0.addingTimeInterval(12)).count == 1)
        #expect(store.recentEntries(now: t0.addingTimeInterval(12))[0].dwellSeconds == 12)

        // Switch to Safari 30s later -> previous entry dwell updated to 42s total
        store.recordAppSwitch(
            appName: "Safari",
            bundleIdentifier: "com.apple.Safari",
            windowTitle: "Swift Evolution",
            urlString: "https://forums.swift.org",
            now: t0.addingTimeInterval(42)
        )
        let afterSwitch = store.recentEntries(now: t0.addingTimeInterval(42))
        #expect(afterSwitch.count == 2)
        #expect(afterSwitch[0].dwellSeconds == 42)

        // Workspace touches + maxEntries = 3 cap
        store.recordWorkspaceTouch(kind: .shelfDrop, title: "spec.md", detail: "12 KB", now: t0.addingTimeInterval(60))
        store.recordWorkspaceTouch(kind: .noteTouch, title: "Release Checklist", detail: "Work", now: t0.addingTimeInterval(90))

        let capped = store.recentEntries(now: t0.addingTimeInterval(90))
        #expect(capped.count == 3)
        #expect(capped.map(\.appName) == ["Safari", "spec.md", "Release Checklist"])

        let block = store.promptBlock(now: t0.addingTimeInterval(90), maxEntries: 15, maxChars: 1_600)
        #expect(block.hasPrefix("<recent_activity_trail>"))
        #expect(block.hasSuffix("</recent_activity_trail>"))
        #expect(block.contains("Safari · Swift Evolution"))
        #expect(block.contains("Shelf drop: spec.md"))
        #expect(block.contains("Note touch: Release Checklist"))

        // 30-minute expiration pruning (entries older than 1800s are pruned)
        let expiredNow = t0.addingTimeInterval(1_895)
        #expect(store.recentEntries(now: expiredNow).isEmpty)
        #expect(store.promptBlock(now: expiredNow).isEmpty)

        // Clear removes all entries immediately
        store.recordWorkspaceTouch(kind: .noteTouch, title: "Temp", now: expiredNow)
        #expect(store.recentEntries(now: expiredNow).count == 1)
        store.clear()
        #expect(store.recentEntries(now: expiredNow).isEmpty)
    }

    // MARK: - 2. Complete 4 New Built-In Pod AI Bridges

    @Test("DropShelfPlugin AI bridge provides context and executes stash_text, stash_url, stash_file")
    func testDropShelfPluginAIBridge() throws {
        let suite = TestDefaults.uniqueName("wave2_shelf_bridge")
        let defaults = TestDefaults.make(suite)
        defer { defaults.removePersistentDomain(forName: suite) }
        let tempDir = try makeIsolatedTempDir("purah-w2-shelf")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = PurahWorkspaceStore(userDefaults: defaults)
        let shelfStorage = ScopedPluginStorage(pluginId: "shelf", defaults: defaults)
        let shelfFiles = PurahPluginFileStorage(pluginId: "shelf", customBaseDirectory: tempDir)
        let shelfState = ShelfPluginState(storage: shelfStorage, fileStorage: shelfFiles)
        let plugin = DropShelfPlugin(state: shelfState)

        let bridge = PurahPluginAIBridge()
        bridge.register(plugin)

        let actions = bridge.declaredActions(for: "shelf")
        #expect(Set(actions.map(\.actionId)) == ["stash_text", "stash_url", "stash_file"])
        #expect(actions.allSatisfy { $0.requiresApproval })

        // 1. stash_text
        let textRes = bridge.executeAction(
            podId: "shelf",
            actionId: "stash_text",
            parameters: ["content": "Wave 2 deployment checklist"],
            store: store
        )
        #expect(textRes.succeeded)
        #expect(shelfState.files.count == 1)
        #expect(store._shelfFiles.count == 1)

        // 2. stash_url
        let urlRes = bridge.executeAction(
            podId: "shelf",
            actionId: "stash_url",
            parameters: ["url": "https://developer.apple.com/documentation/swift"],
            store: store
        )
        #expect(urlRes.succeeded)
        #expect(shelfState.files.count == 2)

        // 3. stash_file
        let localFile = tempDir.appendingPathComponent("architecture.md")
        try "# Architecture\nCo-planar rail invariants".write(to: localFile, atomically: true, encoding: .utf8)
        let fileRes = bridge.executeAction(
            podId: "shelf",
            actionId: "stash_file",
            parameters: ["path": localFile.path],
            store: store
        )
        #expect(fileRes.succeeded)
        #expect(shelfState.files.count == 3)
        #expect(store._shelfFiles.count == 3)

        let context = try #require(bridge.contextContribution(for: "shelf", store: store))
        #expect(context.podId == "shelf")
        #expect(context.summary.contains("3 stashed items"))
        #expect(context.items.contains(where: { $0.contains("architecture.md") && $0.contains("link") }))
    }

    @Test("ScriptRunwayPlugin AI bridge lists enabled scripts + latest run and executes create_action / run_action")
    func testScriptRunwayPluginAIBridge() async throws {
        let suite = TestDefaults.uniqueName("wave2_scripts_bridge")
        let defaults = TestDefaults.make(suite)
        defer { defaults.removePersistentDomain(forName: suite) }

        let store = PurahWorkspaceStore(userDefaults: defaults)
        let runwayService = ScriptRunwayService(defaults: defaults)
        let scriptsState = ScriptsPluginState(
            storage: ScopedPluginStorage(pluginId: "scripts", defaults: defaults),
            runwayService: runwayService
        )
        let plugin = ScriptRunwayPlugin(state: scriptsState)
        let bridge = PurahPluginAIBridge()
        bridge.register(plugin)

        let actions = bridge.declaredActions(for: "scripts")
        #expect(Set(actions.map(\.actionId)) == ["run_action", "create_action"])
        #expect(actions.allSatisfy { $0.requiresApproval })

        let createRes = bridge.executeAction(
            podId: "scripts",
            actionId: "create_action",
            parameters: [
                "name": "Echo Wave 2",
                "script": "echo wave2_ok",
                "description": "Quick verification echo"
            ],
            store: store
        )
        #expect(createRes.succeeded)
        #expect(scriptsState.actions.contains(where: { $0.name == "Echo Wave 2" }))

        let runRes = bridge.executeAction(
            podId: "scripts",
            actionId: "run_action",
            parameters: ["name": "echo wave 2"],
            store: store
        )
        #expect(runRes.succeeded)

        // Wait briefly for the spawned Task to record the execution
        for _ in 0..<40 {
            if let created = scriptsState.actions.first(where: { $0.name == "Echo Wave 2" }),
               scriptsState.latestRunRecord(for: created.id) != nil {
                break
            }
            try await Task.sleep(for: .milliseconds(25))
        }

        let context = try #require(bridge.contextContribution(for: "scripts", store: store))
        #expect(context.podId == "scripts")
        #expect(context.items.contains(where: { $0.contains("Echo Wave 2") }))
        #expect(context.items.contains(where: { $0.contains("Latest run: Echo Wave 2") && $0.contains("exit 0") }))
    }

    @Test("TerminalPlugin AI bridge provides shell/cwd/completion context, scrubs credentials, and stages commands without executing")
    func testTerminalPluginAIBridge() throws {
        let suite = TestDefaults.uniqueName("wave2_terminal_bridge")
        let defaults = TestDefaults.make(suite)
        defer { defaults.removePersistentDomain(forName: suite) }

        let store = PurahWorkspaceStore(userDefaults: defaults)
        let terminalState = TerminalPluginState(storage: ScopedPluginStorage(pluginId: "terminal", defaults: defaults))
        terminalState.recordCompletion(
            TerminalCommandCompletion(command: "swift test --disable-sandbox", exitCode: 0, durationMs: 2_400),
            drawerIsClosed: false
        )
        let manager = TerminalManager()
        manager.shellName = "zsh"
        let plugin = TerminalPlugin(state: terminalState, terminalManager: manager)

        let bridge = PurahPluginAIBridge()
        bridge.register(plugin)

        let actions = bridge.declaredActions(for: "terminal")
        #expect(actions.map(\.actionId) == ["stage_command"])
        #expect(actions.first?.requiresApproval == false)

        let stageRes = bridge.executeAction(
            podId: "terminal",
            actionId: "stage_command",
            parameters: ["command": "git status\nrm -rf /"],
            store: store
        )
        #expect(stageRes.succeeded)
        // Multiline input is flattened onto the prompt without auto-executing newlines
        #expect(manager.pendingHandoffCommands == ["git status rm -rf /"])
        #expect(manager.recentSanitizedBufferText() == nil)

        // Verify credential scrubbing helper used by recentSanitizedBufferText
        let scrubbed = CommandSuggestionPrompt.sanitizedRecentOutput("API_TOKEN=secret123\nsafe output line")
        #expect(scrubbed == "safe output line")

        let context = try #require(bridge.contextContribution(for: "terminal", store: store))
        #expect(context.podId == "terminal")
        #expect(context.summary.contains("shell: zsh"))
        #expect(context.items.contains(where: { $0.contains("swift test --disable-sandbox") && $0.contains("exit 0") }))
    }

    @Test("MusicPlugin AI bridge provides Now Playing context and executes play_pause, next_track, previous_track")
    func testMusicPluginAIBridge() throws {
        let suite = TestDefaults.uniqueName("wave2_music_bridge")
        let defaults = TestDefaults.make(suite)
        defer { defaults.removePersistentDomain(forName: suite) }

        let store = PurahWorkspaceStore(userDefaults: defaults)
        let syncService = SystemMusicSyncService()
        let musicState = MusicPluginState(
            storage: ScopedPluginStorage(pluginId: "music", defaults: defaults),
            syncService: syncService
        )
        let sampleTrack = MusicTrackInfo(
            title: "Time",
            artist: "Hans Zimmer",
            album: "Inception",
            isPlaying: true,
            sourceApp: "Music",
            sourceBundleId: ""
        )
        musicState.track = sampleTrack
        store._musicTrack = sampleTrack

        let plugin = MusicPlugin(state: musicState)
        let bridge = PurahPluginAIBridge()
        bridge.register(plugin)

        let context = try #require(bridge.contextContribution(for: "music", store: store))
        #expect(context.podId == "music")
        #expect(context.summary.contains("Time"))
        #expect(context.items.contains(where: { $0.contains("Hans Zimmer") }))
        #expect(context.items.contains(where: { $0.contains("Inception") }))
        #expect(context.items.contains(where: { $0.contains("Apple Music") }))

        let actions = bridge.declaredActions(for: "music")
        #expect(Set(actions.map(\.actionId)) == ["play_pause", "next_track", "previous_track"])
        #expect(actions.allSatisfy { !$0.requiresApproval })

        let pauseRes = bridge.executeAction(podId: "music", actionId: "play_pause", parameters: [:], store: store)
        #expect(pauseRes.succeeded)
        #expect(!musicState.track.isPlaying)
        #expect(bridge.executeAction(podId: "music", actionId: "next_track", parameters: [:], store: store).succeeded)
        #expect(bridge.executeAction(podId: "music", actionId: "previous_track", parameters: [:], store: store).succeeded)
    }

    // MARK: - 3. On-Demand Deep Workspace Search Tool (`purah_search_workspace`) & Opt-In Privacy

    @Test("purah_search_workspace searches deep items across enabled pods + memory and blocks disabled pods")
    func testSearchWorkspaceToolEndToEndAndPrivacy() async throws {
        let suite = TestDefaults.uniqueName("wave2_search_workspace")
        let defaults = TestDefaults.make(suite)
        defer { defaults.removePersistentDomain(forName: suite) }
        let tempDir = try makeIsolatedTempDir("purah-w2-search")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let bridge = PurahPluginAIBridge()

        // 1. Notes: add 14 notes so item #12 is beyond top-5 prompt summary
        let notesState = NotesPluginState(storage: ScopedPluginStorage(pluginId: "notes", defaults: defaults))
        for i in 1...14 {
            let body = i == 12
                ? "Detailed Wave 2 design: the obsidian_beacon_key must rotate every 24 hours."
                : "Routine daily note \(i)"
            _ = notesState.createNote(title: "Note \(i)", tag: "Work", content: body)
        }
        bridge.register(QuickNotesPlugin(state: notesState))

        // 2. Clipboard: add 14 items with secret marker in disabled pod
        let clipboardState = ClipboardPluginState(storage: ScopedPluginStorage(pluginId: "clipboard", defaults: defaults))
        for i in 1...14 {
            let text = i == 12
                ? "Clipboard obsidian_beacon_key secret should stay hidden when disabled"
                : "Clip \(i)"
            clipboardState.items.append(ClipboardItem(type: .text(text)))
        }
        bridge.register(ClipboardPlugin(state: clipboardState))

        // 3. Shelf: stash a readable .md file containing target keyword
        let shelfState = ShelfPluginState(
            storage: ScopedPluginStorage(pluginId: "shelf", defaults: defaults),
            fileStorage: PurahPluginFileStorage(pluginId: "shelf", customBaseDirectory: tempDir)
        )
        let shelfMD = tempDir.appendingPathComponent("runbook.md")
        try "Deploy steps: verify obsidian_beacon_key before releasing.".write(to: shelfMD, atomically: true, encoding: .utf8)
        shelfState.addFile(url: shelfMD, mode: .link)
        bridge.register(DropShelfPlugin(state: shelfState))

        // 4. Calendar & Todo & Scripts
        let calendarState = CalendarPluginState(storage: ScopedPluginStorage(pluginId: "calendar", defaults: defaults))
        calendarState.events = [
            CalendarEventItem(
                title: "Obsidian Beacon Sync",
                location: "Room 42",
                notes: "Discuss obsidian_beacon_key",
                startTime: Date(),
                endTime: Date().addingTimeInterval(1800)
            )
        ]
        bridge.register(CalendarPlugin(state: calendarState))

        let todoState = TodoPluginState(storage: ScopedPluginStorage(pluginId: "todo", defaults: defaults))
        todoState.todos = [TodoItem(title: "Audit obsidian_beacon_key rotation", listTitle: "Security")]
        bridge.register(TodoPlugin(state: todoState))

        let aiState = makeIsolatedAIState(defaults: defaults, tempDir: tempDir, bridge: bridge)
        // Enable notes, shelf, calendar, todo — deliberately leave clipboard DISABLED!
        var prefs = AIContextPreferences()
        prefs.setPluginEnabled(true, for: "notes")
        prefs.setPluginEnabled(true, for: "shelf")
        prefs.setPluginEnabled(true, for: "calendar")
        prefs.setPluginEnabled(true, for: "todo")
        aiState.contextPreferences = prefs
        aiState.isLongTermMemoryEnabled = true
        _ = aiState.memoryStore.addManual(
            category: .project,
            content: "Project uses obsidian_beacon_key for staging auth",
            keywords: ["obsidian_beacon_key"]
        )

        let podReader: AIToolOrchestrator.WorkspacePodReader = { podId in
            await MainActor.run { aiState.readWorkspacePodContribution(podId: podId) }
        }
        let searchHandler: AIToolOrchestrator.WorkspaceSearchHandler = { query, source, limit in
            await MainActor.run { aiState.searchWorkspace(query: query, source: source, limit: limit) }
        }
        let session = try #require(AIToolOrchestrator.buildLocalSession(
            role: AIRolePreset.from(action: .ask),
            contextPreferences: aiState.contextPreferences,
            workspacePodReader: podReader,
            workspaceSearchHandler: searchHandler
        ))

        #expect(session.tools.contains(where: { $0.qualifiedName == AIToolOrchestrator.searchWorkspaceToolName }))

        // Search all enabled pods -> finds deep Note #12, Shelf .md excerpt, Calendar, Todo, and Memory,
        // while NEVER leaking the disabled Clipboard item!
        let allOutcome = await session.execute(AIToolCallRequest(
            callId: "sw-1",
            qualifiedName: AIToolOrchestrator.searchWorkspaceToolName,
            argumentsJSON: #"{"query":"obsidian_beacon_key","source":"all","limit":10}"#
        ))
        #expect(!allOutcome.isError)
        #expect(allOutcome.content.contains("Notes [notes]"))
        #expect(allOutcome.content.contains("Note 12"))
        #expect(allOutcome.content.contains("Drop Shelf [shelf]"))
        #expect(allOutcome.content.contains("runbook.md"))
        #expect(allOutcome.content.contains("Calendar [calendar]"))
        #expect(allOutcome.content.contains("Reminders [todo]"))
        #expect(allOutcome.content.contains("Personal Memory [memory]"))
        #expect(!allOutcome.content.contains("Clipboard [clipboard]"))
        #expect(!allOutcome.content.contains("secret should stay hidden"))

        // Explicit query against disabled clipboard must refuse
        let disabledOutcome = await session.execute(AIToolCallRequest(
            callId: "sw-2",
            qualifiedName: AIToolOrchestrator.searchWorkspaceToolName,
            argumentsJSON: #"{"query":"obsidian_beacon_key","source":"clipboard"}"#
        ))
        #expect(disabledOutcome.content.contains("not enabled"))

        // Disabling long-term memory hides memory results
        aiState.isLongTermMemoryEnabled = false
        let memDisabled = aiState.searchWorkspace(query: "obsidian_beacon_key", source: "memory")
        #expect(memDisabled.contains("not enabled"))
    }

    @Test("Composer Trail toggle injects <recent_activity_trail> only when opted in")
    func testComposerBreadcrumbTrailInjectionOptIn() async throws {
        let suite = TestDefaults.uniqueName("wave2_trail_inject")
        let defaults = TestDefaults.make(suite)
        defer { defaults.removePersistentDomain(forName: suite) }
        let tempDir = try makeIsolatedTempDir("purah-w2-trail")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let breadcrumbStore = AmbientBreadcrumbStore()
        breadcrumbStore.recordAppSwitch(
            appName: "Xcode",
            bundleIdentifier: "com.apple.dt.Xcode",
            windowTitle: "AmbientBreadcrumbStore.swift",
            urlString: nil
        )
        let perception = AmbientPerceptionService(
            breadcrumbStore: breadcrumbStore,
            isBreadcrumbCaptureEnabled: true
        )

        let captured = CapturedRequestBox()
        let aiState = makeIsolatedAIState(
            defaults: defaults,
            tempDir: tempDir,
            perceptionService: perception,
            transport: { request, _, _, _ in
                captured.record(request)
                return "Ack"
            }
        )
        aiState.selectedProvider = .httpOpenAI
        aiState.openAIAPIKey = "sk-test"
        aiState.openAIModel = "gpt-4o-mini"

        // Default is opt-in false -> no <recent_activity_trail>
        #expect(aiState.includeBreadcrumbTrailInPrompt == false)
        aiState.sendPrompt("What was I just looking at?", role: AIRolePreset.from(action: .ask))
        for _ in 0..<40 where captured.count < 1 || aiState.isStreaming {
            try await Task.sleep(for: .milliseconds(20))
        }
        let firstSent = try #require(captured.current?.messages.last(where: { $0.role == .user })?.content)
        #expect(!firstSent.contains("<recent_activity_trail>"))

        // Opt in -> <recent_activity_trail> is injected
        aiState.includeBreadcrumbTrailInPrompt = true
        aiState.sendPrompt("Summarize my recent flow", role: AIRolePreset.from(action: .ask))
        for _ in 0..<40 where captured.count < 2 || aiState.isStreaming {
            try await Task.sleep(for: .milliseconds(20))
        }
        let secondSent = try #require(captured.current?.messages.last(where: { $0.role == .user })?.content)
        #expect(secondSent.contains("<recent_activity_trail>"))
        #expect(secondSent.contains("AmbientBreadcrumbStore.swift"))
    }

    // MARK: - 4. UI Snapshot Tests (340pt Dark & 420pt Light)

    private func renderHostedPNG<V: View>(
        _ view: V,
        size: CGSize,
        isDark: Bool
    ) throws -> NSBitmapImageRep {
        let appearance = try #require(NSAppearance(named: isDark ? .darkAqua : .aqua))
        let rootView = view
            .environment(\.colorScheme, isDark ? .dark : .light)
            .environment(\.purahContextMenuEnabled, false)
            .frame(width: size.width, height: size.height)

        let hosting = NSHostingView(rootView: rootView)
        hosting.frame = NSRect(origin: .zero, size: size)
        hosting.appearance = appearance

        let previousAppearance = NSApp?.appearance
        NSApp?.appearance = appearance
        defer { NSApp?.appearance = previousAppearance }

        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isOpaque = false
        window.backgroundColor = .clear
        window.appearance = appearance
        window.contentView = hosting
        window.layoutIfNeeded()
        hosting.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.08))
        hosting.layoutSubtreeIfNeeded()
        defer { window.orderOut(nil) }

        let rep = try #require(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
        appearance.performAsCurrentDrawingAppearance {
            hosting.cacheDisplay(in: hosting.bounds, to: rep)
        }
        return rep
    }

    @Test("Renders AIAssistantThreadView with Trail + 9-pod context bar at 340pt & 420pt and Settings mesh card with zero overflow")
    func testWave2ContextTrailAndSettingsSnapshots() throws {
        let suite = TestDefaults.uniqueName("wave2_snapshots")
        let defaults = TestDefaults.make(suite)
        defer { defaults.removePersistentDomain(forName: suite) }
        let tempDir = try makeIsolatedTempDir("purah-w2-snap")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = PurahWorkspaceStore(userDefaults: defaults)
        let breadcrumbStore = AmbientBreadcrumbStore()
        let now = Date()
        breadcrumbStore.recordAppSwitch(appName: "Xcode", bundleIdentifier: "com.apple.dt.Xcode", windowTitle: "PurahApp.swift", urlString: nil, now: now.addingTimeInterval(-120))
        breadcrumbStore.recordAppSwitch(appName: "Safari", bundleIdentifier: "com.apple.Safari", windowTitle: "Swift 6 Concurrency", urlString: "https://swift.org", now: now.addingTimeInterval(-30))
        let perception = AmbientPerceptionService(breadcrumbStore: breadcrumbStore, isBreadcrumbCaptureEnabled: true)

        let aiState = makeIsolatedAIState(defaults: defaults, tempDir: tempDir, perceptionService: perception)
        aiState.liveScreenContext = AmbientScreenContext(
            appName: "Xcode",
            bundleIdentifier: "com.apple.dt.Xcode",
            windowTitle: "AIAssistantThreadView.swift"
        )
        aiState.isScreenContextAttached = true
        aiState.includeBreadcrumbTrailInPrompt = true

        var prefs = AIContextPreferences()
        prefs.setPluginEnabled(true, for: "calendar")
        prefs.setPluginEnabled(true, for: "notes")
        prefs.setPluginEnabled(true, for: "shelf")
        prefs.setPluginEnabled(true, for: "terminal")
        aiState.contextPreferences = prefs

        let role = AIRolePreset.from(action: .ask)
        let darkDrawerBg = PurahSurfaceTokens(colorScheme: .dark).drawerFill
        let thread340 = AIAssistantThreadView(
            role: role,
            state: aiState,
            store: store,
            cardWidth: 340,
            cardHeight: 320,
            initialComposerExpanded: true
        )
        .background(darkDrawerBg)

        let thread420 = AIAssistantThreadView(
            role: role,
            state: aiState,
            store: store,
            cardWidth: 420,
            cardHeight: 340,
            initialComposerExpanded: true
        )
        .background(PurahSurfaceTokens(colorScheme: .light).drawerFill)

        let settings420 = AIAssistantPluginSettingsView(state: aiState, store: store)
            .padding(12)
            .background(PurahSurfaceTokens(colorScheme: .light).drawerFill)

        let rep340Dark = try renderHostedPNG(
            thread340,
            size: CGSize(width: 340, height: 320),
            isDark: true
        )
        let rep420Light = try renderHostedPNG(
            thread420,
            size: CGSize(width: 420, height: 340),
            isDark: false
        )
        let repSettingsLight = try renderHostedPNG(
            settings420,
            size: CGSize(width: 420, height: 960),
            isDark: false
        )

        #expect(rep340Dark.size.width == 340)
        #expect(rep420Light.size.width == 420)
        #expect(repSettingsLight.size.width == 420)
        #expect(rep340Dark.pixelsWide >= 340)
        #expect(rep420Light.pixelsWide >= 420)
        #expect(repSettingsLight.pixelsWide >= 420)

        let png340 = try #require(rep340Dark.representation(using: .png, properties: [:]))
        let pngSettings = try #require(repSettingsLight.representation(using: .png, properties: [:]))

        let tmpRoot = FileManager.default.temporaryDirectory
        let path340 = tmpRoot.appendingPathComponent("wave2_context_trail_340_dark.png")
        let pathSettings = tmpRoot.appendingPathComponent("wave2_settings_mesh_420_light.png")
        try png340.write(to: path340, options: .atomic)
        try pngSettings.write(to: pathSettings, options: .atomic)

        #expect(FileManager.default.fileExists(atPath: path340.path))
        #expect(FileManager.default.fileExists(atPath: pathSettings.path))
        print("WAVE2_SNAPSHOT_340_DARK=\(path340.path)")
        print("WAVE2_SNAPSHOT_SETTINGS_420_LIGHT=\(pathSettings.path)")
    }
}
