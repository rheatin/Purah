// Tests/PurahCoreTests/PurahURLCommandTests.swift
import Foundation
import Testing
@testable import PurahCore
@testable import PurahApp

@Suite("Purah URL Scheme Automation")
struct PurahURLCommandTests {
    @Test("Parses drawer open, close, and freeze routes")
    func parsesDrawerAndFreezeRoutes() throws {
        #expect(PurahURLCommand.parse(try #require(URL(string: "purah://open/notes"))) == .openDrawer(podId: "notes"))
        #expect(PurahURLCommand.parse(try #require(URL(string: "PURAH://open?pod=ai"))) == .openDrawer(podId: "ai"))
        #expect(PurahURLCommand.parse(try #require(URL(string: "purah://close"))) == .closeDrawer)
        #expect(PurahURLCommand.parse(try #require(URL(string: "purah://dismiss"))) == .closeDrawer)
        #expect(PurahURLCommand.parse(try #require(URL(string: "purah://toggle-freeze"))) == .toggleFreeze)
        #expect(PurahURLCommand.parse(try #require(URL(string: "purah://freeze"))) == .toggleFreeze)
    }

    @Test("Parses settings, note creation, and AI prompt routes with URL decoding")
    func parsesSettingsNoteAndAIRoutes() throws {
        #expect(
            PurahURLCommand.parse(try #require(URL(string: "purah://settings/market?plugin=ai")))
                == .openSettings(tab: "market", pluginId: "ai")
        )
        #expect(
            PurahURLCommand.parse(try #require(URL(string: "purah://note/new?title=Standup&tag=Work&content=Hello%20%E4%B8%96%E7%95%8C")))
                == .createNote(title: "Standup", content: "Hello 世界", tag: "Work")
        )
        // AI prompts default to staging in the composer (autoSend == false) unless explicitly opted in.
        #expect(
            PurahURLCommand.parse(try #require(URL(string: "purah://ai/ask?prompt=Summarize%20clipboard")))
                == .askAI(prompt: "Summarize clipboard", autoSend: false)
        )
        #expect(
            PurahURLCommand.parse(try #require(URL(string: "purah://ai/ask?prompt=Ping&send=true")))
                == .askAI(prompt: "Ping", autoSend: true)
        )
    }

    @Test("Rejects non-purah schemes, unknown hosts, empty prompts, and traversal identifiers")
    func rejectsMalformedAndUnsafeURLs() throws {
        #expect(PurahURLCommand.parse(try #require(URL(string: "https://open/notes"))) == nil)
        #expect(PurahURLCommand.parse(try #require(URL(string: "purah://unknown/action"))) == nil)
        #expect(PurahURLCommand.parse(try #require(URL(string: "purah://open/../etc"))) == nil)
        #expect(PurahURLCommand.parse(try #require(URL(string: "purah://open"))) == nil)
        #expect(PurahURLCommand.parse(try #require(URL(string: "purah://ai/ask?prompt=%20%20"))) == nil)
        #expect(PurahURLCommand.parse(try #require(URL(string: "purah://note/delete"))) == nil)
    }

    @Test("Info.plist registers the purah URL scheme")
    func infoPlistDeclaresPurahScheme() throws {
        let plistURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Sources/PurahApp/Resources/Info.plist")
        let data = try Data(contentsOf: plistURL)
        let plist = try #require(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
        let urlTypes = try #require(plist["CFBundleURLTypes"] as? [[String: Any]])
        let schemes = urlTypes.flatMap { $0["CFBundleURLSchemes"] as? [String] ?? [] }
        #expect(schemes.contains("purah"))
    }

    @Test("Parses profile and theme quick-switch routes")
    func parsesProfileAndThemeRoutes() throws {
        #expect(
            PurahURLCommand.parse(try #require(URL(string: "purah://profile/Deep%20Work")))
                == .switchProfile(nameOrId: "Deep Work")
        )
        #expect(
            PurahURLCommand.parse(try #require(URL(string: "purah://profile?name=Coding")))
                == .switchProfile(nameOrId: "Coding")
        )
        #expect(
            PurahURLCommand.parse(try #require(URL(string: "purah://theme/sheikah-slate")))
                == .switchTheme(themeId: "sheikah-slate")
        )
        #expect(
            PurahURLCommand.parse(try #require(URL(string: "purah://theme?id=daylight-paper")))
                == .switchTheme(themeId: "daylight-paper")
        )
        #expect(PurahURLCommand.parse(try #require(URL(string: "purah://theme/../bad"))) == nil)
    }

    @Test("AppIntents delegate cleanly through PurahAppIntentsDispatcher")
    @MainActor
    func appIntentsDelegateToDispatcher() async throws {
        var recorded: [PurahURLCommand] = []
        let previous = PurahAppIntentsDispatcher.commandHandler
        PurahAppIntentsDispatcher.commandHandler = { command in
            recorded.append(command)
            return true
        }
        defer { PurahAppIntentsDispatcher.commandHandler = previous }

        _ = try await OpenPurahDrawerIntent(podId: "notes").perform()
        _ = try await ClosePurahDrawerIntent().perform()
        _ = try await CreatePurahNoteIntent(noteTitle: "Daily", content: "Ship v0.10.0", tag: "Work").perform()
        _ = try await AskPurahAIIntent(prompt: "Draft changelog", autoSend: false).perform()
        _ = try await TogglePurahFreezeIntent().perform()
        _ = try await SwitchPurahProfileIntent(profileName: "Focus").perform()

        #expect(recorded == [
            .openDrawer(podId: "notes"),
            .closeDrawer,
            .createNote(title: "Daily", content: "Ship v0.10.0", tag: "Work"),
            .askAI(prompt: "Draft changelog", autoSend: false),
            .toggleFreeze,
            .switchProfile(nameOrId: "Focus")
        ])
    }

    @Test("AppDelegate.handleURLCommand ignores drawer-opening routes while rails are frozen")
    @MainActor
    func frozenRailsGuardBlocksDrawerOpeningURLCommands() {
        let suite = TestDefaults.uniqueName("url_command_frozen_guard")
        let defaults = TestDefaults.make(suite)
        defer { defaults.removePersistentDomain(forName: suite) }

        let store = PurahWorkspaceStore(userDefaults: defaults)
        if let idx = store.pods.firstIndex(where: { $0.id == "notes" }) {
            store.pods[idx].isEnabled = true
        }
        if let idx = store.pods.firstIndex(where: { $0.id == "ai" }) {
            store.pods[idx].isEnabled = true
        }
        store.isRailsFrozen = true
        store.dismissActiveDrawer()

        let delegate = AppDelegate(store: store)
        delegate.handleURLCommand(.openDrawer(podId: "notes"))
        #expect(store.activeDrawerPodId == nil)
        #expect(store.activeDrawerItemId == nil)

        delegate.handleURLCommand(.createNote(title: "Frozen Note", content: "Body", tag: ""))
        #expect(store.activeDrawerPodId == nil)

        delegate.handleURLCommand(.askAI(prompt: "Summarize", autoSend: false))
        #expect(store.activeDrawerPodId == nil)

        // toggleFreeze must still unfreeze rails cleanly, after which openDrawer succeeds
        delegate.handleURLCommand(.toggleFreeze)
        #expect(store.isRailsFrozen == false)

        delegate.handleURLCommand(.openDrawer(podId: "notes"))
        #expect(store.activeDrawerPodId == "notes")
    }
}
