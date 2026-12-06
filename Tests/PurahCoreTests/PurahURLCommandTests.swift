// Tests/PurahCoreTests/PurahURLCommandTests.swift
import Foundation
import Testing
@testable import PurahCore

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
}
