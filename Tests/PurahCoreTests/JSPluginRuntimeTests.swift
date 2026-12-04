// Tests/PurahCoreTests/JSPluginRuntimeTests.swift
import Testing
import Foundation
@testable import PurahCore

@Suite("JS Plugin Runtime")
@MainActor
struct JSPluginRuntimeTests {

    @Test("Decodes and round-trips every PurahDeclarativeNode variant")
    func testDeclarativeNodeAllVariantsRoundTrip() throws {
        let root: PurahDeclarativeNode = .vstack(
            spacing: 10,
            alignment: "leading",
            children: [
                .hstack(
                    spacing: 8,
                    alignment: "center",
                    children: [
                        .text(text: "Hydration", style: .title, colorHex: "#00D1FF", lineLimit: 1),
                        .spacer(minLength: 4),
                        .badge(text: "75%", colorHex: "#30D158")
                    ]
                ),
                .card(
                    title: "Daily Goal",
                    subtitle: "6 of 8 cups",
                    children: [
                        .metricRing(
                            value: "1.5",
                            unit: "L",
                            subtitle: "Today",
                            progress: 0.75,
                            rightTitle: "On Track",
                            rightSubtitle: "0.5L left",
                            colorHex: "#0A84FF"
                        ),
                        .divider,
                        .barChart(
                            bars: [
                                .init(id: "mon", label: "M", ratio: 0.6, isHighlighted: false, colorHex: nil),
                                .init(id: "tue", label: "T", ratio: 0.9, isHighlighted: true, colorHex: "#30D158")
                            ],
                            height: 44
                        ),
                        .progressRow(
                            title: "Morning Target",
                            subtitle: "Before noon",
                            trailing: "100%",
                            progress: 1.0,
                            colorHex: "#30D158",
                            actionId: "row-morning"
                        ),
                        .button(
                            id: "add-cup",
                            title: "+250 ml",
                            systemIcon: "drop.fill",
                            subtitle: "Quick log",
                            style: .accent,
                            colorHex: "#0A84FF",
                            help: "Log one cup of water"
                        ),
                        .buttonRow(items: [
                            .init(id: "undo", title: "Undo", systemIcon: "arrow.uturn.backward", style: .ghost, help: "Undo last"),
                            .init(id: "reset", title: "Reset", systemIcon: "trash", style: .destructive, help: "Reset day")
                        ])
                    ]
                )
            ]
        )

        let data = try JSONEncoder().encode(root)
        let json = try #require(String(data: data, encoding: .utf8))
        let decoded = try #require(PurahDeclarativeNode.decode(json))
        #expect(decoded == root)

        let listJSON = "[\(json), {\"type\": \"divider\"}]"
        let list = PurahDeclarativeNode.decodeList(listJSON)
        #expect(list.count == 2)
        #expect(list[0] == root)
        #expect(list[1] == .divider)
    }

    @Test("Rejects malformed JSON and unknown node types at the boundary")
    func testDeclarativeNodeRejectsMalformedPayloads() {
        #expect(PurahDeclarativeNode.decode("not json") == nil)
        #expect(PurahDeclarativeNode.decode("{}") == nil)
        #expect(PurahDeclarativeNode.decode(#"{"type":"script","code":"alert(1)"}"#) == nil)
        #expect(PurahDeclarativeNode.decode(#"{"type":"text"}"#) == nil)
        #expect(PurahDeclarativeNode.decode(#"{"type":"metricRing","value":"42"}"#) == nil)
        #expect(PurahDeclarativeNode.decode(#"{"type":"button","title":"Missing ID"}"#) == nil)
        #expect(PurahDeclarativeNode.decode(#"{"type":"text","text":"Hi","style":"unknownStyle"}"#) == nil)
        #expect(PurahDeclarativeNode.decodeList("not an array").isEmpty)
        #expect(PurahDeclarativeNode.decodeList(#"[{"type":"unknown"}]"#).isEmpty)
    }

    @Test("PurahJSPluginRuntimeState distinguishes ready and error states")
    func testRuntimeStateEquatable() {
        #expect(PurahJSPluginRuntimeState.ready == .ready)
        #expect(PurahJSPluginRuntimeState.error("boom") == .error("boom"))
        #expect(PurahJSPluginRuntimeState.ready != .error("boom"))
    }
}
