// Tests/PurahCoreTests/AICLIStreamDecoderTests.swift
import Foundation
import Testing
@testable import PurahCore

@Suite("AI CLI stream decoding")
struct AICLIStreamDecoderTests {

    @Test("The init event names the session")
    func testSessionEvent() {
        let line = #"{"type":"system","subtype":"init","session_id":"abc-123","tools":[]}"#
        #expect(AICLIStreamDecoder.decode(line: line) == .session("abc-123"))
    }

    @Test("A system line without a session id is not a session")
    func testSystemWithoutID() {
        #expect(AICLIStreamDecoder.decode(line: #"{"type":"system","subtype":"notice"}"#) == nil)
    }

    @Test("Assistant text arrives as one chunk")
    func testAssistantText() {
        let line = #"{"type":"assistant","message":{"content":[{"type":"text","text":"Hello"},{"type":"tool_use","name":"Bash"},{"type":"text","text":" there"}]}}"#
        #expect(AICLIStreamDecoder.decode(line: line) == .text("Hello there"))
    }

    @Test("An assistant event with tool_use emits toolStart")
    func testAssistantToolUse() {
        let line = #"{"type":"assistant","message":{"content":[{"type":"tool_use","id":"tu_1","name":"Bash","input":{"command":"git status"}}]}}"#
        #expect(AICLIStreamDecoder.decode(line: line) == .toolStart(id: "tu_1", name: "Bash", summary: "git status"))
    }

    @Test("The result event ends the turn")
    func testResult() {
        #expect(AICLIStreamDecoder.decode(line: #"{"type":"result","result":"done","is_error":false}"#) == .finished)
    }

    @Test("Codex reports its thread and answer")
    func testCodexThreadAndAnswer() {
        #expect(
            AICLIStreamDecoder.decode(
                line: #"{"type":"thread.started","thread_id":"abc-123"}"#
            ) == .session("abc-123")
        )
        #expect(
            AICLIStreamDecoder.decode(
                line: #"{"type":"item.completed","item":{"id":"item_3","type":"agent_message","text":"hello"}}"#
            ) == .text("hello")
        )
        #expect(
            AICLIStreamDecoder.decode(line: #"{"type":"turn.completed","usage":{"input_tokens":1}}"#)
                == .finished
        )
    }

    @Test("Codex lifecycle events emit toolStart/toolEnd and reasoning emits thinking")
    func testCodexLifecycleAndReasoning() {
        #expect(
            AICLIStreamDecoder.decode(
                line: #"{"type":"item.started","item":{"id":"item_1","type":"command_execution","command":"ls -la"}}"#
            ) == .toolStart(id: "item_1", name: "bash", summary: "ls -la")
        )
        #expect(
            AICLIStreamDecoder.decode(
                line: #"{"type":"item.completed","item":{"id":"item_2","type":"reasoning","text":"why"}}"#
            ) == .thinking("why")
        )
    }

    @Test("Pi --mode json streams session, text_delta, thinking_delta, and tool execution events")
    func testPiJSONStreamEvents() {
        #expect(
            AICLIStreamDecoder.decode(line: #"{"type":"session","id":"pi-sess-42","version":3}"#)
                == .session("pi-sess-42")
        )
        #expect(
            AICLIStreamDecoder.decode(
                line: #"{"type":"message_update","assistantMessageEvent":{"type":"text_delta","delta":"Hello "}}"#
            ) == .text("Hello ")
        )
        #expect(
            AICLIStreamDecoder.decode(
                line: #"{"type":"message_update","assistantMessageEvent":{"type":"thinking_delta","delta":"checking files"}}"#
            ) == .thinking("checking files")
        )
        #expect(
            AICLIStreamDecoder.decode(
                line: #"{"type":"tool_execution_start","toolCallId":"tc_1","toolName":"bash","args":{"command":"git status"}}"#
            ) == .toolStart(id: "tc_1", name: "bash", summary: "git status")
        )
        #expect(
            AICLIStreamDecoder.decode(
                line: #"{"type":"tool_execution_end","toolCallId":"tc_1","toolName":"bash","isError":false,"result":"clean"}"#
            ) == .toolEnd(id: "tc_1", name: "bash", isError: false, preview: "clean")
        )
        #expect(
            AICLIStreamDecoder.decode(line: #"{"type":"agent_end","messages":[]}"#) == .finished
        )
    }

    @Test("Claude stream_event delivers partial text and thinking deltas")
    func testClaudePartialStreamEvents() {
        #expect(
            AICLIStreamDecoder.decode(
                line: #"{"type":"stream_event","event":{"type":"content_block_delta","delta":{"type":"text_delta","text":"Hi"}}}"#
            ) == .text("Hi")
        )
        #expect(
            AICLIStreamDecoder.decode(
                line: #"{"type":"stream_event","event":{"type":"content_block_delta","delta":{"type":"thinking_delta","thinking":"step 1"}}}"#
            ) == .thinking("step 1")
        )
    }

    @Test("Anything else — unknown types, partial events, junk — is skipped")
    func testUnknown() {
        #expect(AICLIStreamDecoder.decode(line: #"{"type":"stream_event","event":{}}"#) == nil)
        #expect(AICLIStreamDecoder.decode(line: "not json") == nil)
        #expect(AICLIStreamDecoder.decode(line: "") == nil)
    }

    @Test("A session saved before CLI sessions existed still decodes")
    func testLegacySessionDecodes() throws {
        let legacy = #"""
        {"id":"s1","title":"Old chat","messages":[],"createdAt":700000000,"updatedAt":700000000,"isFavorite":false,"providerKind":"apple_intelligence","estimatedByteSize":0}
        """#
        let session = try JSONDecoder().decode(AIChatSession.self, from: Data(legacy.utf8))
        #expect(session.id == "s1")
        #expect(session.cliSessionId == nil)
    }
}
