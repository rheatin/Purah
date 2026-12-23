// Tests/PurahCoreTests/VoiceHotKeyAndPlaybooksTests.swift
import Testing
import Foundation
import SwiftUI
import AppKit
@testable import PurahCore
@testable import PurahUI

@Suite("Wave 5: Native Voice Dictation, Quick-Ask Hotkey & Personal Playbooks", .serialized)
@MainActor
struct VoiceHotKeyAndPlaybooksTests {

    private final class InMemorySecretStore: SecretStore, @unchecked Sendable {
        private let lock = NSLock()
        private var map: [String: String] = [:]
        func secret(forKey key: String) -> String? { lock.withLock { map[key] } }
        func setSecret(_ value: String?, forKey key: String) {
            lock.withLock {
                if let value, !value.isEmpty { map[key] = value } else { map.removeValue(forKey: key) }
            }
        }
    }

    private final class LockedBox<T>: @unchecked Sendable {
        private let lock = NSLock()
        private var value: T
        init(_ value: T) { self.value = value }
        func get() -> T { lock.withLock { value } }
        func set(_ newValue: T) { lock.withLock { value = newValue } }
    }

    @MainActor
    private final class MockVoiceBackend: AIVoiceBackend {
        var partialHandler: (@MainActor (String) -> Void)?
        var levelHandler: (@MainActor (Float) -> Void)?
        var errorHandler: (@MainActor (String) -> Void)?
        var startError: Error?
        var stopError: Error?
        var finalTranscript: String = ""
        var receivedWhisperEndpoint: AIVoiceWhisperEndpoint?
        var didCancel: Bool = false

        func startRecording(
            onPartialTranscript: @escaping @MainActor (String) -> Void,
            onAudioLevel: @escaping @MainActor (Float) -> Void,
            onError: @escaping @MainActor (String) -> Void
        ) async throws {
            if let startError {
                throw startError
            }
            partialHandler = onPartialTranscript
            levelHandler = onAudioLevel
            errorHandler = onError
        }

        func stopRecording(whisperEndpoint: AIVoiceWhisperEndpoint?) async throws -> String {
            receivedWhisperEndpoint = whisperEndpoint
            if let stopError {
                throw stopError
            }
            return finalTranscript
        }

        func cancelRecording() async {
            didCancel = true
        }
    }

    private func makeTempDir(_ prefix: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makeIsolatedState(
        defaults: UserDefaults,
        tempDir: URL,
        bridge: PurahPluginAIBridge = PurahPluginAIBridge(),
        voiceBackend: (any AIVoiceBackend)? = nil,
        transport: AIAssistantService.StreamTransport? = nil
    ) -> AIAssistantPluginState {
        let storage = ScopedPluginStorage(pluginId: "ai", defaults: defaults)
        let aiDir = tempDir.appendingPathComponent("ai", isDirectory: true)
        let repo = PurahDiskRepository<AIChatSession>(
            pluginId: "ai_wave5_test",
            customStorage: PurahPluginFileStorage(pluginId: "ai_wave5_test", customBaseDirectory: aiDir)
        )
        let service = AIAssistantService(transport: transport ?? { _, _, _, _ in "Playbook response." })
        let voiceService = AIVoiceInputService(backend: voiceBackend ?? MockVoiceBackend())
        let state = AIAssistantPluginState(
            storage: storage,
            repository: repo,
            secretStore: InMemorySecretStore(),
            aiService: service,
            pluginAIBridge: bridge,
            voiceInputService: voiceService
        )
        state.selectedProvider = .httpOpenAI
        state.openAIBaseURL = "https://mock.local/v1"
        state.openAIAPIKey = "sk-test"
        state.openAIModel = "gpt-4o-mini"
        return state
    }

    // MARK: - Feature #9A: Native Voice Dictation

    @Test("cleanSpokenTranscript strips spoken fillers while preserving technical words")
    func testCleanSpokenTranscript() {
        #expect(AIVoiceInputService.cleanSpokenTranscript("嗯 那个 帮我记一下") == "帮我记一下")
        #expect(AIVoiceInputService.cleanSpokenTranscript("嗯… 呃… 就是说，那个那个 查一下 Swift enum") == "查一下 Swift enum")
        #expect(AIVoiceInputService.cleanSpokenTranscript("Um, uh, summarize umbrella README.md") == "summarize umbrella README.md")
        #expect(AIVoiceInputService.cleanSpokenTranscript("帮我打开那个文件") == "帮我打开那个文件")
    }

    @Test("AIVoiceInputService streams partials, cleans finalized transcript, restores on cancel, and surfaces errors")
    func testVoiceInputLifecycleWithMockBackend() async throws {
        let suite = TestDefaults.uniqueName("wave5_voice_lifecycle")
        let defaults = TestDefaults.make(suite)
        defer { defaults.removePersistentDomain(forName: suite) }
        let tempDir = try makeTempDir("purah-wave5-voice")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let backend = MockVoiceBackend()
        let state = makeIsolatedState(defaults: defaults, tempDir: tempDir, voiceBackend: backend)
        state.currentInputText = "Draft:"

        await state.startVoiceDictation()
        #expect(state.voiceInputService.isRecording)

        backend.levelHandler?(0.65)
        backend.partialHandler?("嗯 那个 帮我记")
        #expect(state.currentInputText == "Draft: 嗯 那个 帮我记")
        if case .recording(_, let live, let level) = state.voiceInputService.state {
            #expect(live == "嗯 那个 帮我记")
            #expect(level == 0.65)
        } else {
            Issue.record("Expected .recording state")
        }

        backend.finalTranscript = "嗯 那个 帮我记一下"
        let finalized = await state.finishVoiceDictation(autoSend: false)
        #expect(finalized == "Draft: 帮我记一下")
        #expect(state.currentInputText == "Draft: 帮我记一下")
        #expect(state.voiceInputService.state == .idle)
        #expect(backend.receivedWhisperEndpoint?.baseURL == "https://mock.local/v1")
        #expect(backend.receivedWhisperEndpoint?.apiKey == "sk-test")

        // Cancel restores prior input
        state.currentInputText = "Keep me"
        await state.startVoiceDictation()
        backend.partialHandler?("partial noise")
        #expect(state.currentInputText == "Keep me partial noise")
        await state.cancelVoiceDictation()
        #expect(backend.didCancel)
        #expect(state.currentInputText == "Keep me")
        #expect(state.voiceInputService.state == .idle)

        // Error surfaces cleanly & dismisses back to idle
        backend.startError = AIVoiceInputError.microphoneDenied
        await state.startVoiceDictation()
        if case .failed(let msg) = state.voiceInputService.state {
            #expect(!msg.isEmpty)
        } else {
            Issue.record("Expected .failed state on microphone error")
        }
        state.voiceInputService.dismissError()
        #expect(state.voiceInputService.state == .idle)
    }

    // MARK: - Feature #9B: Global Quick-Ask Hotkey (⌃⌥A)

    @Test("PurahWorkspaceStore persists Quick-Ask hotkey & GlobalHotKeyManager registers ID 3 independently")
    func testQuickAskHotKeyPersistenceAndRegistration() {
        let suite = TestDefaults.uniqueName("wave5_quick_ask_hotkey")
        let defaults = TestDefaults.make(suite)
        defer { defaults.removePersistentDomain(forName: suite) }

        let store = PurahWorkspaceStore(userDefaults: defaults)
        #expect(store.isAIQuickAskHotKeyEnabled == true)
        #expect(store.aiQuickAskHotKeyShortcut == .defaultAIQuickAskShortcut)
        #expect(store.aiQuickAskHotKeyShortcut.keyCode == 0)
        #expect(store.aiQuickAskHotKeyShortcut.modifiers == 0x1800)
        #expect(store.aiQuickAskHotKeyShortcut.displayString == "⌃⌥A")

        let custom = HotKeyShortcut(keyCode: 49, modifiers: 0x1800) // ⌃⌥Space
        store.isAIQuickAskHotKeyEnabled = false
        store.aiQuickAskHotKeyShortcut = custom
        store.savePersistentState()

        let reloaded = PurahWorkspaceStore(userDefaults: defaults)
        #expect(reloaded.isAIQuickAskHotKeyEnabled == false)
        #expect(reloaded.aiQuickAskHotKeyShortcut == custom)

        // Conflict guard + reset in ShortcutRecorderState
        let recorder = ShortcutRecorderState(target: .aiQuickAsk)
        recorder.resetToDefault(store: reloaded)
        #expect(reloaded.aiQuickAskHotKeyShortcut == .defaultAIQuickAskShortcut)

        // GlobalHotKeyManager independent slot 3
        let manager = GlobalHotKeyManager.shared
        manager.register(shortcut: .defaultShortcut)
        manager.registerSculptor(shortcut: .defaultSculptorShortcut)
        manager.registerQuickAsk(shortcut: custom)
        #expect(manager.currentQuickAskShortcut == custom)
        #expect(manager.currentShortcut == .defaultShortcut)
        #expect(manager.currentSculptorShortcut == .defaultSculptorShortcut)
        manager.unregisterQuickAsk()
        #expect(manager.currentQuickAskShortcut == nil)
        #expect(manager.currentShortcut == .defaultShortcut)
        manager.unregister()
        manager.unregisterSculptor()
    }

    @Test("prepareQuickAsk attaches captured window & selection and requests composer focus")
    func testPrepareQuickAskState() throws {
        let suite = TestDefaults.uniqueName("wave5_prepare_quick_ask")
        let defaults = TestDefaults.make(suite)
        defer { defaults.removePersistentDomain(forName: suite) }
        let tempDir = try makeTempDir("purah-wave5-quickask")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let state = makeIsolatedState(defaults: defaults, tempDir: tempDir)
        state.selectedRoleId = "translate"

        let captured = AmbientScreenContext(
            appName: "Safari",
            bundleIdentifier: "com.apple.Safari",
            windowTitle: "Swift 6 Concurrency",
            browserURL: "https://swift.org",
            selectedText: "Sendable checking across actor boundaries",
            level: .lightL1
        )
        let priorFocus = state.focusRequestCounter
        state.prepareQuickAsk(capturedContext: captured)

        #expect(state.liveScreenContext == captured)
        #expect(state.isScreenContextAttached == true)
        #expect(state.capturedSelection == "Sendable checking across actor boundaries")
        #expect(state.capturedSourceApp == "Safari")
        #expect(state.selectedRoleId == "ask")
        #expect(state.pendingQuickAskFocus == true)
        #expect(state.focusRequestCounter == priorFocus + 1)
    }

    // MARK: - Feature #10: Personal Playbooks

    @Test("Built-in playbooks seed cleanly, CRUD persists, and pinToRail updates AIAssistantPlugin stepped items")
    func testPlaybooksCRUDAndSteppedRailMounting() throws {
        let suite = TestDefaults.uniqueName("wave5_playbooks_crud")
        let defaults = TestDefaults.make(suite)
        defer { defaults.removePersistentDomain(forName: suite) }
        let tempDir = try makeTempDir("purah-wave5-playbooks")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = PurahWorkspaceStore(userDefaults: defaults)
        let state = makeIsolatedState(defaults: defaults, tempDir: tempDir)
        let plugin = AIAssistantPlugin(state: state)
        plugin.onMount(store: store)
        plugin.setDecomposed(true, store: store)

        #expect(state.playbooks.count == 4)
        #expect(Set(state.playbooks.map(\.id)) == [
            "daily-timeblock",
            "clipboard-digest",
            "distill-active-page",
            "daily-worklog"
        ])

        let baseSubCount = plugin.subItemCount(store: store)
        #expect(baseSubCount == state.enabledRoles.count)

        // Pin a built-in playbook to the Edge Rail
        state.togglePlaybookPinToRail(id: "daily-timeblock")
        #expect(plugin.subItemCount(store: store) == baseSubCount + 1)
        let ctx = PurahPluginContext(
            pod: store.pods.first(where: { $0.id == "ai" })!,
            edge: .right,
            railWidth: 4,
            slotHeight: 280,
            drawerWidth: 390,
            isExpanded: true,
            isPinned: false,
            accentColor: .purple,
            palette: ThemeManager.shared.palette,
            store: store,
            requestExpand: {},
            requestDismiss: {},
            togglePin: {}
        )
        let items = plugin.steppedItems(context: ctx)
        #expect(items.contains(where: { $0.id == "ai-playbook-daily-timeblock" }))
        #expect(plugin.ownsSubItemId("ai-playbook-daily-timeblock", store: store))
        #expect(plugin.makeSteppedDrawerView(subItemId: "ai-playbook-daily-timeblock", context: ctx) != nil)

        // Custom Playbook CRUD + Persistence
        let custom = state.savePromptAsPlaybook(
            title: "Release Checklist",
            prompt: "Verify tests and summarize {input}",
            icon: "checkmark.seal.fill"
        )
        #expect(state.playbooks.count == 5)

        var edited = custom
        edited.pinToRail = true
        state.updatePlaybook(edited)
        #expect(plugin.subItemCount(store: store) == baseSubCount + 2)

        let reloaded = makeIsolatedState(defaults: defaults, tempDir: tempDir)
        #expect(reloaded.playbooks.contains(where: { $0.id == custom.id && $0.pinToRail }))

        reloaded.deletePlaybook(id: custom.id)
        #expect(!reloaded.playbooks.contains(where: { $0.id == custom.id }))
    }

    @Test("Slash autocomplete matches Playbooks and runPlaybook injects scoped context + trail without mutating contextPreferences")
    func testPlaybookSlashAndNonMutatingExecution() async throws {
        let suite = TestDefaults.uniqueName("wave5_playbook_execution")
        let defaults = TestDefaults.make(suite)
        defer { defaults.removePersistentDomain(forName: suite) }
        let tempDir = try makeTempDir("purah-wave5-exec")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = PurahWorkspaceStore(userDefaults: defaults)
        store._calendarEvents = [
            CalendarEventItem(
                id: "pb-evt",
                title: "Architecture Design Sync",
                startTime: Date().addingTimeInterval(1800),
                endTime: Date().addingTimeInterval(3600)
            )
        ]
        store._todos = [
            TodoItem(title: "Ship Wave 5 Playbooks", isCompleted: false)
        ]

        let bridge = PurahPluginAIBridge()
        let calState = CalendarPluginState(storage: ScopedPluginStorage(pluginId: "calendar", defaults: defaults))
        calState.events = store._calendarEvents
        bridge.register(CalendarPlugin(state: calState))

        let todoState = TodoPluginState(storage: ScopedPluginStorage(pluginId: "todo", defaults: defaults))
        todoState.todos = store._todos
        bridge.register(TodoPlugin(state: todoState))

        let capturedPromptBox = LockedBox<String>("")
        let state = makeIsolatedState(
            defaults: defaults,
            tempDir: tempDir,
            bridge: bridge,
            transport: { request, _, _, _ in
                capturedPromptBox.set(request.messages.last?.content ?? "")
                return "Scheduled your afternoon timeblocks."
            }
        )
        state.boundStore = store

        // Record a breadcrumb entry for daily-worklog trail test
        state.perceptionService.allowBreadcrumbCaptureInTests = true
        state.perceptionService.breadcrumbStore.clear()
        state.perceptionService.breadcrumbStore.recordAppSwitch(
            appName: "Xcode",
            bundleIdentifier: "com.apple.dt.Xcode",
            windowTitle: "AIVoiceInputService.swift",
            urlString: nil
        )

        // Ensure global preferences start completely OFF
        #expect(state.contextPreferences.enabledSources.isEmpty)
        #expect(state.includeBreadcrumbTrailInPrompt == false)

        // Slash matching
        state.currentInputText = "/daily"
        state.checkSlashTrigger(in: state.currentInputText, cursorLocation: 6, editing: .composer)
        #expect(state.isSlashMenuVisible)
        #expect(state.filteredSlashCommands.contains(where: { $0.trigger == "daily-worklog" }))
        #expect(state.filteredSlashCommands.contains(where: { $0.trigger == "daily-timeblock" }))

        let worklogItem = try #require(state.filteredSlashCommands.first(where: { $0.trigger == "daily-worklog" }))
        state.selectSlashCommand(worklogItem)

        try await Task.sleep(for: .milliseconds(120))

        let sentPrompt = capturedPromptBox.get()
        #expect(sentPrompt.contains("Architecture Design Sync"))
        #expect(sentPrompt.contains("Ship Wave 5 Playbooks"))
        #expect(sentPrompt.contains("Xcode"))
        // Global user preferences must remain untouched!
        #expect(state.contextPreferences.enabledSources.isEmpty)
        #expect(state.includeBreadcrumbTrailInPrompt == false)
    }

    // MARK: - UI Snapshot Tests

    private func renderPNG<V: View>(
        _ view: V,
        size: CGSize,
        isDark: Bool,
        accentColor: Color,
        to url: URL
    ) throws {
        let appearanceName: NSAppearance.Name = isDark ? .darkAqua : .vibrantLight
        let appearance = NSAppearance(named: appearanceName)!
        let root = view
            .environment(\.colorScheme, isDark ? .dark : .light)
            .frame(width: size.width, height: size.height)
            .background(isDark ? Color(white: 0.10) : Color(white: 0.96))

        let hosting = NSHostingView(rootView: root)
        hosting.frame = NSRect(origin: .zero, size: size)
        hosting.appearance = appearance

        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.appearance = appearance
        window.backgroundColor = .clear
        window.contentView = hosting
        window.layoutIfNeeded()
        hosting.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.08))
        hosting.layoutSubtreeIfNeeded()

        guard let rep = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else {
            Issue.record("Failed to allocate bitmapImageRep for \(url.lastPathComponent)")
            return
        }
        appearance.performAsCurrentDrawingAppearance {
            hosting.cacheDisplay(in: hosting.bounds, to: rep)
        }
        guard let png = rep.representation(using: .png, properties: [:]) else {
            Issue.record("Failed to encode PNG for \(url.lastPathComponent)")
            return
        }
        try png.write(to: url, options: .atomic)
        window.orderOut(nil)

        let fitting = hosting.fittingSize
        #expect(fitting.width <= size.width + 1.0, "Horizontal overflow at \(size.width)pt: fitting.width=\(fitting.width)")
        #expect(hosting.bounds.width <= size.width + 0.5)
    }

    @Test("UI Snapshot: Voice recording bar + Welcome Playbooks at 340pt Dark & Settings Quick-Ask + Playbooks at 420pt Light")
    func testVoicePlaybooksAndSettingsUISnapshots() async throws {
        let suite = TestDefaults.uniqueName("wave5_ui_snapshots")
        let defaults = TestDefaults.make(suite)
        defer { defaults.removePersistentDomain(forName: suite) }
        let tempDir = try makeTempDir("purah-wave5-snapshots")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = PurahWorkspaceStore(userDefaults: defaults)
        let backend = MockVoiceBackend()
        let state = makeIsolatedState(defaults: defaults, tempDir: tempDir, voiceBackend: backend)
        await state.startVoiceDictation()
        backend.levelHandler?(0.72)
        backend.partialHandler?("帮我整理今天下午的时间块并生成工作日报")

        let askRole = AIRolePreset.from(action: .ask)
        let outDir = URL(fileURLWithPath: "/Users/char/.optimus/tmp/ses_-e5efd5f1933ffe9o2yjnuQ7Dw", isDirectory: true)
        try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

        let darkURL = outDir.appendingPathComponent("wave5_voice_playbooks_340_dark.png")
        let lightURL = outDir.appendingPathComponent("wave5_settings_playbooks_420_light.png")

        let darkView = AIAssistantThreadView(
            role: askRole,
            state: state,
            store: store,
            cardWidth: 328,
            cardHeight: 428,
            initialComposerExpanded: true
        )
        try renderPNG(
            darkView,
            size: CGSize(width: 340, height: 440),
            isDark: true,
            accentColor: Color(hex: askRole.colorHex),
            to: darkURL
        )

        _ = await state.cancelVoiceDictation()
        state.togglePlaybookPinToRail(id: "daily-timeblock")

        let settingsView = ScrollView(.vertical) {
            AIAssistantPluginSettingsView(state: state, store: store)
        }
        try renderPNG(
            settingsView,
            size: CGSize(width: 420, height: 860),
            isDark: false,
            accentColor: Color(hex: askRole.colorHex),
            to: lightURL
        )

        #expect(FileManager.default.fileExists(atPath: darkURL.path))
        #expect(FileManager.default.fileExists(atPath: lightURL.path))
        let darkSize = (try FileManager.default.attributesOfItem(atPath: darkURL.path)[.size] as? Int) ?? 0
        let lightSize = (try FileManager.default.attributesOfItem(atPath: lightURL.path)[.size] as? Int) ?? 0
        #expect(darkSize > 1000)
        #expect(lightSize > 1000)
    }

    @Test("Wave 6 UI Snapshot: English 340pt Dark Voice+Playbooks fade & Chinese 420pt Light Settings HTTP Profiles+Playbooks")
    func testWave6VoicePlaybooksAndSettingsUISnapshots() async throws {
        let suite = TestDefaults.uniqueName("wave6_ui_snapshots")
        let defaults = TestDefaults.make(suite)
        defer { defaults.removePersistentDomain(forName: suite) }
        let tempDir = try makeTempDir("purah-wave6-snapshots")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let previousLanguage = LocalizationManager.shared.currentLanguage
        defer { LocalizationManager.shared.currentLanguage = previousLanguage }

        let store = PurahWorkspaceStore(userDefaults: defaults)
        let backend = MockVoiceBackend()
        let state = makeIsolatedState(defaults: defaults, tempDir: tempDir, voiceBackend: backend)
        let askRole = AIRolePreset.from(action: .ask)

        let outDir = URL(fileURLWithPath: "/Users/char/.optimus/tmp/ses_-e5efd5f1933ffe9o2yjnuQ7Dw", isDirectory: true)
        try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

        // 1. English 340pt Dark Voice + Welcome Playbooks fade mask
        LocalizationManager.shared.currentLanguage = .english
        await state.startVoiceDictation()
        backend.levelHandler?(0.72)
        backend.partialHandler?("Organize afternoon timeblocks and draft worklog")

        let enDarkURL = outDir.appendingPathComponent("wave6_voice_playbooks_340_en_dark.png")
        let enDarkView = AIAssistantThreadView(
            role: askRole,
            state: state,
            store: store,
            cardWidth: 328,
            cardHeight: 428,
            initialComposerExpanded: true
        )
        try renderPNG(
            enDarkView,
            size: CGSize(width: 340, height: 440),
            isDark: true,
            accentColor: Color(hex: askRole.colorHex),
            to: enDarkURL
        )

        _ = await state.cancelVoiceDictation()

        // 2. Chinese 420pt Light Settings HTTP Profiles + Personal Playbooks (个人例程 + 新增自定义)
        LocalizationManager.shared.currentLanguage = .chinese
        state.togglePlaybookPinToRail(id: "daily-timeblock")
        let zhLightURL = outDir.appendingPathComponent("wave6_settings_profiles_playbooks_420_light.png")
        let settingsView = ScrollView(.vertical) {
            AIAssistantPluginSettingsView(state: state, store: store)
        }
        try renderPNG(
            settingsView,
            size: CGSize(width: 420, height: 920),
            isDark: false,
            accentColor: Color(hex: askRole.colorHex),
            to: zhLightURL
        )

        #expect(FileManager.default.fileExists(atPath: enDarkURL.path))
        #expect(FileManager.default.fileExists(atPath: zhLightURL.path))
        let enSize = (try FileManager.default.attributesOfItem(atPath: enDarkURL.path)[.size] as? Int) ?? 0
        let zhSize = (try FileManager.default.attributesOfItem(atPath: zhLightURL.path)[.size] as? Int) ?? 0
        #expect(enSize > 1000)
        #expect(zhSize > 1000)
    }
}
