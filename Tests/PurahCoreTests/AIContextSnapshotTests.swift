import Foundation
import Testing
@testable import PurahCore

@Suite("AI Context Snapshot")
struct AIContextSnapshotTests {

    @Test("Nothing enabled produces an empty block")
    func testDisabledSourcesAreNotRead() {
        let snapshot = AIContextBuilder.build(
            preferences: AIContextPreferences(),
            calendar: ["should not appear"],
            reminders: ["should not appear"]
        )
        #expect(snapshot.isEmpty)
        #expect(snapshot.promptBlock().isEmpty)
    }

    @Test("Enabled sources appear under their own heading")
    func testEnabledSections() {
        let prefs = AIContextPreferences(enabledSources: [.calendar, .reminders])
        let snapshot = AIContextBuilder.build(
            preferences: prefs,
            calendar: ["Standup 09:00"],
            reminders: ["Buy cat food"],
            clipboard: ["secret token"]
        )
        let block = snapshot.promptBlock()
        #expect(block.contains("Standup 09:00"))
        #expect(block.contains("Buy cat food"))
        #expect(!block.contains("secret token"))
        #expect(snapshot.sections.map(\.source) == [.calendar, .reminders])
    }

    @Test("Newlines are collapsed so a note cannot break the block")
    func testSanitizeLine() {
        let prefs = AIContextPreferences(enabledSources: [.notes])
        let snapshot = AIContextBuilder.build(
            preferences: prefs,
            notes: ["line one\nline two\n\nline three"]
        )
        #expect(snapshot.promptBlock().contains("line one line two line three"))
    }

    @Test("The character budget trims the last section first")
    func testBudgetTrimsTail() {
        let prefs = AIContextPreferences(enabledSources: [.calendar, .notes], characterBudget: 500)
        let snapshot = AIContextBuilder.build(
            preferences: prefs,
            calendar: ["calendar entry"],
            notes: (0..<12).map { "note number \($0) with some text" }
        )
        #expect(snapshot.promptBlock().count <= 500)
        #expect(snapshot.promptBlock().contains("calendar entry"))
        #expect(snapshot.sections.first(where: { $0.source == .notes })?.lines.count ?? 0 < 12)
    }

    @Test("Preferences round-trip through Codable without inventing sources")
    func testPreferencesRoundTrip() throws {
        let prefs = AIContextPreferences(enabledSources: [.vitals, .calendar], characterBudget: 1_200)
        let data = try JSONEncoder().encode(prefs)
        let decoded = try JSONDecoder().decode(AIContextPreferences.self, from: data)
        #expect(decoded == prefs)

        let legacy = #"{"enabledSources":["calendar","unknown"],"characterBudget":800}"#.data(using: .utf8)!
        let tolerant = try JSONDecoder().decode(AIContextPreferences.self, from: legacy)
        #expect(tolerant.enabledSources == [.calendar])
    }

    @Test("Clipboard context carries text, not just its type and time")
    func testClipboardLineCarriesContent() {
        let item = ClipboardItem(
            type: .text("ship the release\nwith the pinned identity"),
            timestamp: Date(timeIntervalSince1970: 1_700_000_000)
        )
        let line = AIContextFormatter.clipboardLine(item)
        #expect(line.contains("ship the release with the pinned identity"))
        #expect(!line.contains("\n"))
    }

    @Test("Note context carries the body and its tag")
    func testNoteLineCarriesBody() {
        let note = NoteDocument(
            title: "Release",
            tag: "Work",
            content: "Sign with Purah Local\nand verify the designated requirement"
        )
        let line = AIContextFormatter.noteLine(note)
        #expect(line.contains("Release [Work]"))
        #expect(line.contains("Sign with Purah Local and verify"))
    }

    @Test("Transform roles never receive workspace context")
    func testInjectionScope() {
        #expect(AIContextInjection.shouldAttach(role: nil, action: .ask))
        #expect(AIContextInjection.shouldAttach(role: AIRolePreset.from(action: .explainCode), action: nil))
        #expect(!AIContextInjection.shouldAttach(role: AIRolePreset.from(action: .translate), action: nil))
        #expect(!AIContextInjection.shouldAttach(role: nil, action: .polish))
        #expect(!AIContextInjection.shouldAttach(role: AIRolePreset(
            id: "custom-transform",
            title: "Custom",
            systemIcon: "wand",
            systemPrompt: "x",
            isTransform: true
        ), action: nil))
    }
}
