// Sources/PurahCore/Services/AICLIStreamDecoder.swift
import Foundation

/// One meaningful event decoded from a local agent CLI's structured output stream.
///
/// Supports:
/// - Pi (`--mode json`)
/// - Claude (`--output-format stream-json --verbose --include-partial-messages`)
/// - Codex (`exec --json`)
/// - OpenCode/Optimus (`step_start` session reporting)
public enum AICLIStreamEvent: Equatable, Sendable {
    /// The CLI named the conversation it is running.
    case session(String)
    /// A piece of the answer (incremental delta or complete message text).
    case text(String)
    /// A piece of reasoning/thinking text.
    case thinking(String)
    /// A tool call began executing.
    case toolStart(id: String, name: String, summary: String)
    /// A tool call finished executing.
    case toolEnd(id: String, name: String, isError: Bool, preview: String)
    /// The turn is over.
    case finished
}

public enum AICLIStreamDecoder {
    private static let maxPreviewLength = 240

    /// Returns the first decoded event for backward compatibility.
    public static func decode(line: String) -> AICLIStreamEvent? {
        decodeEvents(line: line).first
    }

    /// Returns `true` when `line` is a Claude complete `assistant` message event.
    /// Callers that already consumed `stream_event` deltas can skip it to avoid
    /// duplicating the assistant's text.
    public static func isClaudeCompleteAssistantEvent(line: String) -> Bool {
        guard let object = parseJSONObject(line: line),
              let type = object["type"] as? String else {
            return false
        }
        return type == "assistant"
    }

    /// Decodes zero, one, or multiple events from a single NDJSON line.
    public static func decodeEvents(line: String) -> [AICLIStreamEvent] {
        guard let object = parseJSONObject(line: line),
              let type = object["type"] as? String else {
            return []
        }

        switch type {
        // MARK: - Pi (`--mode json`)
        case "session":
            if let id = nonEmptyString(object["id"]) {
                return [.session(id)]
            }
            return []

        case "message_update":
            guard let event = object["assistantMessageEvent"] as? [String: Any],
                  let eventType = event["type"] as? String else {
                return []
            }
            switch eventType {
            case "text_delta":
                if let delta = event["delta"] as? String, !delta.isEmpty {
                    return [.text(delta)]
                }
                return []
            case "thinking_delta":
                if let delta = event["delta"] as? String, !delta.isEmpty {
                    return [.thinking(delta)]
                }
                return []
            case "toolcall_start":
                let name = nonEmptyString(event["toolName"]) ?? "tool"
                let id = (event["id"] as? String) ?? ""
                return [.toolStart(id: id, name: name, summary: "")]
            default:
                return []
            }

        case "tool_execution_start":
            let id = (object["toolCallId"] as? String) ?? (object["id"] as? String) ?? ""
            let name = nonEmptyString(object["toolName"]) ?? "tool"
            let summary = summarizeArgs(object["args"])
            return [.toolStart(id: id, name: name, summary: summary)]

        case "tool_execution_end":
            let id = (object["toolCallId"] as? String) ?? (object["id"] as? String) ?? ""
            let name = nonEmptyString(object["toolName"]) ?? "tool"
            let isError = (object["isError"] as? Bool) ?? false
            let preview = extractPreview(from: object["result"])
            return [.toolEnd(id: id, name: name, isError: isError, preview: preview)]

        case "message_end":
            if let message = object["message"] as? [String: Any],
               (message["stopReason"] as? String) == "error",
               let errMsg = nonEmptyString(message["errorMessage"]) {
                return [.text(errMsg)]
            }
            return []

        case "agent_end":
            return [.finished]

        // MARK: - Claude (`--output-format stream-json --verbose --include-partial-messages`)
        case "system":
            if let id = nonEmptyString(object["session_id"]) {
                return [.session(id)]
            }
            return []

        case "stream_event":
            guard let event = object["event"] as? [String: Any],
                  let eventType = event["type"] as? String else {
                return []
            }
            switch eventType {
            case "content_block_delta":
                guard let delta = event["delta"] as? [String: Any],
                      let deltaType = delta["type"] as? String else {
                    return []
                }
                if deltaType == "text_delta", let text = delta["text"] as? String, !text.isEmpty {
                    return [.text(text)]
                }
                if deltaType == "thinking_delta", let thinking = delta["thinking"] as? String, !thinking.isEmpty {
                    return [.thinking(thinking)]
                }
                return []
            case "content_block_start":
                guard let block = event["content_block"] as? [String: Any],
                      block["type"] as? String == "tool_use" else {
                    return []
                }
                let id = (block["id"] as? String) ?? ""
                let name = nonEmptyString(block["name"]) ?? "tool"
                return [.toolStart(id: id, name: name, summary: "")]
            default:
                return []
            }

        case "assistant":
            let blocks = (object["message"] as? [String: Any])?["content"] as? [[String: Any]] ?? []
            var events: [AICLIStreamEvent] = []
            let text = blocks
                .filter { $0["type"] as? String == "text" }
                .compactMap { $0["text"] as? String }
                .joined()
            if !text.isEmpty {
                events.append(.text(text))
            }
            for block in blocks where block["type"] as? String == "tool_use" {
                let id = (block["id"] as? String) ?? ""
                let name = nonEmptyString(block["name"]) ?? "tool"
                let summary = summarizeArgs(block["input"])
                events.append(.toolStart(id: id, name: name, summary: summary))
            }
            return events

        case "user":
            let blocks = (object["message"] as? [String: Any])?["content"] as? [[String: Any]] ?? []
            var events: [AICLIStreamEvent] = []
            for block in blocks where block["type"] as? String == "tool_result" {
                let id = (block["tool_use_id"] as? String) ?? ""
                let isError = (block["is_error"] as? Bool) ?? false
                let preview = extractPreview(from: block["content"])
                events.append(.toolEnd(id: id, name: "tool", isError: isError, preview: preview))
            }
            return events

        case "result":
            let isError = (object["is_error"] as? Bool) ?? false
            if isError, let errMsg = nonEmptyString(object["result"]) {
                return [.text(errMsg), .finished]
            }
            return [.finished]

        // MARK: - Codex (`exec --json`)
        case "thread.started":
            if let id = nonEmptyString(object["thread_id"]) {
                return [.session(id)]
            }
            return []

        case "item.started":
            guard let item = object["item"] as? [String: Any],
                  let kind = item["type"] as? String else {
                return []
            }
            let id = (item["id"] as? String) ?? ""
            switch kind {
            case "command_execution":
                let command = summarizeText((item["command"] as? String) ?? "")
                return [.toolStart(id: id, name: "bash", summary: command)]
            case "file_change":
                let summary = summarizeFileChanges(item)
                return [.toolStart(id: id, name: "edit", summary: summary)]
            case "mcp_tool_call":
                let name = nonEmptyString(item["tool"]) ?? "mcp"
                let summary = summarizeArgs(item["arguments"] ?? item["args"])
                return [.toolStart(id: id, name: name, summary: summary)]
            default:
                return []
            }

        case "item.completed":
            guard let item = object["item"] as? [String: Any],
                  let kind = item["type"] as? String else {
                return []
            }
            let id = (item["id"] as? String) ?? ""
            switch kind {
            case "agent_message":
                if let text = item["text"] as? String, !text.isEmpty {
                    return [.text(text)]
                }
                return []
            case "reasoning":
                if let text = item["text"] as? String, !text.isEmpty {
                    return [.thinking(text)]
                }
                return []
            case "command_execution":
                let exitCode = (item["exit_code"] as? Int) ?? 0
                let preview = extractPreview(from: item["aggregated_output"] ?? item["output"] ?? item["command"])
                return [.toolEnd(id: id, name: "bash", isError: exitCode != 0, preview: preview)]
            case "file_change":
                let preview = summarizeFileChanges(item)
                return [.toolEnd(id: id, name: "edit", isError: false, preview: preview)]
            case "mcp_tool_call":
                let name = nonEmptyString(item["tool"]) ?? "mcp"
                let isError = (item["error"] != nil) || ((item["is_error"] as? Bool) ?? false)
                let preview = extractPreview(from: item["error"] ?? item["result"])
                return [.toolEnd(id: id, name: name, isError: isError, preview: preview)]
            default:
                return []
            }

        case "turn.completed":
            return [.finished]

        // MARK: - OpenCode / Optimus
        case "step_start":
            if let id = nonEmptyString(object["sessionID"]) ?? nonEmptyString(object["session_id"]) {
                return [.session(id)]
            }
            return []

        default:
            return []
        }
    }

    /// Extracts an OpenCode/Optimus session identifier (`sessionID` or `session_id`)
    /// from any NDJSON event line when present.
    public static func extractOpenCodeSessionID(from line: String) -> String? {
        guard let object = parseJSONObject(line: line) else { return nil }
        return nonEmptyString(object["sessionID"]) ?? nonEmptyString(object["session_id"])
    }

    // MARK: - Helpers

    private static func parseJSONObject(line: String) -> [String: Any]? {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let data = trimmed.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        return object
    }

    private static func nonEmptyString(_ value: Any?) -> String? {
        guard let text = value as? String else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func summarizeArgs(_ args: Any?) -> String {
        guard let args else { return "" }
        if let text = args as? String {
            return summarizeText(text)
        }
        if let dict = args as? [String: Any] {
            for key in ["command", "path", "file_path", "pattern", "query"] {
                if let value = dict[key] as? String {
                    let compact = summarizeText(value)
                    if !compact.isEmpty { return compact }
                }
            }
            for (_, value) in dict.sorted(by: { $0.key < $1.key }) {
                if let text = value as? String {
                    let compact = summarizeText(text)
                    if !compact.isEmpty { return compact }
                }
            }
        }
        return ""
    }

    private static func summarizeFileChanges(_ item: [String: Any]) -> String {
        if let changes = item["changes"] as? [[String: Any]] {
            let paths = changes.compactMap { nonEmptyString($0["path"]) }
            if !paths.isEmpty {
                return summarizeText(paths.joined(separator: ", "))
            }
        }
        if let path = nonEmptyString(item["path"]) {
            return summarizeText(path)
        }
        return ""
    }

    private static func extractPreview(from value: Any?) -> String {
        guard let value else { return "" }
        if let text = value as? String {
            return truncatePreview(text)
        }
        if let array = value as? [[String: Any]] {
            let joined = array.compactMap { block -> String? in
                if let text = block["text"] as? String { return text }
                if let content = block["content"] as? String { return content }
                return nil
            }.joined(separator: "\n")
            return truncatePreview(joined)
        }
        if let dict = value as? [String: Any] {
            if let text = dict["text"] as? String {
                return truncatePreview(text)
            }
            if let content = dict["content"] {
                let nested = extractPreview(from: content)
                if !nested.isEmpty { return nested }
            }
            if let message = dict["message"] as? String {
                return truncatePreview(message)
            }
            if let data = try? JSONSerialization.data(withJSONObject: dict),
               let raw = String(data: data, encoding: .utf8) {
                return truncatePreview(raw)
            }
        }
        return ""
    }

    private static func summarizeText(_ raw: String) -> String {
        let singleLine = raw
            .replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return truncatePreview(singleLine)
    }

    private static func truncatePreview(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count > maxPreviewLength else { return trimmed }
        let idx = trimmed.index(trimmed.startIndex, offsetBy: maxPreviewLength)
        return String(trimmed[..<idx])
    }
}
