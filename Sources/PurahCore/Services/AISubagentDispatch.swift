// Sources/PurahCore/Services/AISubagentDispatch.swift
import Foundation

// MARK: - Subagent Dispatch Commands

/// Structured command emitted by the Main Assistant inside a ```` ```purah-subagent ```` fence.
public enum AISubagentDispatchCommand: Equatable, Sendable {
    case dispatch(title: String, prompt: String, workingDirectory: String?)
    case cancel(jobId: String)
}

// MARK: - Subagent Dispatch Parser

/// Parses and strips ```` ```purah-subagent ```` fenced JSON directives from Main Assistant replies
/// and provides the byte-stable static subagent delegation instructions for prompt caching.
public enum AISubagentDispatchParser {
    public static let fenceTag = "purah-subagent"

    /// Turn-invariant subagent delegation rules with zero timestamps or dynamic state
    /// so provider prompt-cache prefixes remain 100% byte-identical across turns.
    public static let staticInstructionsBlock: String = """
    Background subagent delegation
    You are Purah's conversational Main Assistant. Stay warm, concise, and immediately responsive.

    When to answer directly:
    - Casual conversation, greetings, short Q&A, brainstorming, translations, quick explanations, or status checks about running tasks.

    When to delegate to a background subagent:
    - Multi-step investigations, file or codebase analysis, refactoring/implementation, running tests or builds, deep research, or heavy workspace tool workflows.
    - Prefer delegating heavy work to an isolated background worker so the conversation stays unblocked.
    - If subagent dispatcher tools (`purah_dispatch_subagent`, `purah_list_subagents`, `purah_cancel_subagent`) are available, call them directly.
    - Otherwise, emit one or more fenced `purah-subagent` JSON blocks after a brief, warm conversational acknowledgement:
    ```purah-subagent
    {"action":"dispatch","title":"Short task title","prompt":"Self-contained instructions for the background worker","workingDirectory":null}
    ```
    or to cancel a running or queued background job:
    ```purah-subagent
    {"action":"cancel","jobId":"sub_xxxxxx"}
    ```

    Rules:
    1. Keep your conversational reply brief and warm while a background task runs.
    2. Make every dispatched `prompt` self-contained with all relevant paths, goals, and constraints.
    3. Never fabricate completion results for a task you just dispatched.
    4. Omit `purah-subagent` blocks completely when answering directly.
    """

    /// Extracts all valid `AISubagentDispatchCommand` directives from ```` ```purah-subagent ````
    /// fenced blocks in `text`. Malformed blocks and unknown actions are safely ignored.
    public static func parse(_ text: String) -> [AISubagentDispatchCommand] {
        extractAll(from: text)
    }

    /// Alias for `parse(_:)` matching `AIActionDraftParser.extractAll(from:)`.
    public static func extractAll(from text: String) -> [AISubagentDispatchCommand] {
        let blocks = allSubagentBlockLines(text)
        guard !blocks.isEmpty else { return [] }

        var commands: [AISubagentDispatchCommand] = []
        for block in blocks {
            // Only parse closed fences or complete JSON payloads; ignore malformed/partial blocks.
            let body = block.body.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !body.isEmpty,
                  let data = body.data(using: .utf8),
                  let json = try? JSONSerialization.jsonObject(with: data) else {
                continue
            }

            if let dict = json as? [String: Any] {
                if let command = decodeCommand(from: dict) {
                    commands.append(command)
                }
            } else if let array = json as? [[String: Any]] {
                for dict in array {
                    if let command = decodeCommand(from: dict) {
                        commands.append(command)
                    }
                }
            }
        }
        return commands
    }

    /// Returns `text` with all ```` ```purah-subagent ... ``` ```` fenced blocks removed
    /// (including trailing unclosed fences mid-stream), trimmed cleanly for display.
    public static func strippingSubagentBlocks(_ text: String) -> String {
        let blocks = allSubagentBlockLines(text)
        guard !blocks.isEmpty else { return text }

        var lines = text.components(separatedBy: .newlines)
        for block in blocks.reversed() {
            let upper = block.close < lines.count ? block.close + 1 : lines.count
            guard block.open < upper, upper <= lines.count else { continue }
            lines.removeSubrange(block.open..<upper)
        }
        return lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func decodeCommand(from dict: [String: Any]) -> AISubagentDispatchCommand? {
        guard let rawAction = (dict["action"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased(),
              !rawAction.isEmpty else {
            return nil
        }

        switch rawAction {
        case "dispatch":
            guard let rawPrompt = (dict["prompt"] as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines),
                  !rawPrompt.isEmpty else {
                return nil
            }
            let rawTitle = (dict["title"] as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let resolvedTitle = rawTitle.isEmpty
                ? AISubagentIntentClassifier.deriveTitle(from: rawPrompt)
                : rawTitle

            let rawWorkDir = ((dict["workingDirectory"] as? String) ?? (dict["working_directory"] as? String))?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let workDir = (rawWorkDir?.isEmpty == false) ? rawWorkDir : nil

            return .dispatch(title: resolvedTitle, prompt: rawPrompt, workingDirectory: workDir)

        case "cancel":
            let rawJobId = ((dict["jobId"] as? String) ?? (dict["job_id"] as? String))?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !rawJobId.isEmpty else { return nil }
            return .cancel(jobId: rawJobId)

        default:
            return nil
        }
    }

    private static func allSubagentBlockLines(
        _ text: String
    ) -> [(body: [String], open: Int, close: Int)] {
        let lines = text.components(separatedBy: .newlines)
        let isFence: (String) -> Bool = {
            $0.trimmingCharacters(in: .whitespaces).hasPrefix("```")
        }
        let isSubagentOpen: (String) -> Bool = {
            let trimmed = $0.trimmingCharacters(in: .whitespaces).lowercased()
            let prefix = "```" + fenceTag
            guard trimmed.hasPrefix(prefix) else { return false }
            let rest = trimmed.dropFirst(prefix.count)
            return rest.isEmpty || rest.first?.isWhitespace == true
        }

        var blocks: [(body: [String], open: Int, close: Int)] = []
        var cursor = 0
        while cursor < lines.count {
            if isSubagentOpen(lines[cursor]) {
                let open = cursor
                let searchStart = open + 1
                let close: Int
                if searchStart < lines.count,
                   let foundClose = lines[searchStart...].firstIndex(where: isFence) {
                    close = foundClose
                } else {
                    close = lines.count
                }
                let body = searchStart <= close ? Array(lines[searchStart..<close]) : []
                blocks.append((body: body, open: open, close: close))
                cursor = close < lines.count ? close + 1 : lines.count
            } else {
                cursor += 1
            }
        }
        return blocks
    }
}

// MARK: - Subagent Intent Classifier

/// Lightweight deterministic router deciding whether a `localCLI` Main Assistant turn should
/// be offloaded immediately to a background subagent or stay in fast conversational flow.
public enum AISubagentIntentClassifier {
    public struct Classification: Equatable, Sendable {
        public let shouldOffload: Bool
        public let title: String
        public let normalizedPrompt: String

        public init(shouldOffload: Bool, title: String, normalizedPrompt: String) {
            self.shouldOffload = shouldOffload
            self.title = title
            self.normalizedPrompt = normalizedPrompt
        }
    }

    public static let maxTitleChars: Int = 42

    private static let explicitPrefixes = ["/task", "/subagent"]

    private static let statusOrControlPhrases: [String] = [
        "在干嘛", "在做什么", "刚才的任务", "后台任务", "任务怎么样", "任务进度", "进度如何",
        "停掉后台", "停掉任务", "取消任务", "取消后台", "停止任务", "停止后台",
        "what are you doing", "how is the task", "how's the task", "task status",
        "subagent status", "background task", "cancel task", "cancel the task",
        "stop task", "stop the task", "list subagents", "running tasks"
    ]

    private static let casualGreetings: Set<String> = [
        "hi", "hello", "hey", "yo", "sup", "thanks", "thank you", "thx", "ok", "okay",
        "good morning", "good afternoon", "good evening", "good night",
        "你好", "您好", "嗨", "哈喽", "早上好", "下午好", "晚上好", "晚安", "谢谢", "感谢", "好的", "收到", "嗯"
    ]

    private static let pathMarkers: [String] = [
        "/users/", "~/", "./", "../", "/tmp/", "/var/", "/opt/", "/etc/",
        "package.swift", "cargo.toml", "package.json", "pyproject.toml", "dockerfile",
        ".xcodeproj", ".xcworkspace"
    ]

    private static let fileExtensions: [String] = [
        ".swift", ".py", ".ts", ".tsx", ".js", ".jsx", ".json", ".yaml", ".yml",
        ".toml", ".rs", ".go", ".java", ".kt", ".c", ".cpp", ".h", ".hpp", ".m",
        ".mm", ".sh", ".bash", ".zsh", ".sql", ".md", ".rb", ".php", ".css", ".html"
    ]

    private static let heavyEnglishPhrases: [String] = [
        "search the repo", "search repo", "search the codebase", "search codebase",
        "run tests", "run the tests", "run unit tests", "swift test", "swift build",
        "npm test", "pnpm test", "pytest", "cargo test", "go test",
        "fix the bug", "fix bug", "write tests", "add tests", "find all",
        "scan the repo", "inspect the repo", "inspect files", "check the repo",
        "code review", "review the diff", "git diff", "git log", "deep research",
        "build the project", "compile the", "check all files"
    ]

    private static let heavyEnglishVerbs: [String] = [
        "refactor", "implement", "debug", "analyze", "analyse",
        "investigate", "audit", "benchmark", "migrate", "grep", "compile"
    ]

    private static let heavyChinesePhrases: [String] = [
        "重构", "排查", "分析代码", "分析一下代码", "分析仓库", "分析项目",
        "检查仓库", "检查代码", "检查项目", "运行测试", "跑测试", "跑一下测试",
        "搜索文件", "搜索代码", "搜一下代码", "查找文件", "批量", "遍历",
        "帮我实现", "实现这个", "实现一下", "修复这个", "修一下", "帮我改",
        "审计", "编译", "深度调研", "整理项目", "扫描目录", "查看仓库"
    ]

    private static let longPromptImperatives: [String] = [
        "please", "help me", "create", "update", "write", "check", "fix",
        "add", "remove", "generate", "compare", "summarize", "build", "inspect",
        "帮我", "请", "生成", "修改", "整理", "列出", "对比", "总结", "检查", "实现", "分析"
    ]

    private static let pureQuestionOpeners: [String] = [
        "what is ", "what's ", "who is ", "why is ", "how does ", "explain what ",
        "define ", "translate ", "翻译", "什么是", "是什么意思", "怎么看"
    ]

    public static func classifyForCLIMainTurn(
        prompt: String,
        hasAttachments: Bool = false
    ) -> Classification {
        let trimmed = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return Classification(shouldOffload: false, title: "", normalizedPrompt: "")
        }

        // 1. Explicit `/task <rest>` or `/subagent <rest>` always offloads.
        if let stripped = stripExplicitCommandPrefix(from: trimmed) {
            guard !stripped.isEmpty else {
                return Classification(shouldOffload: false, title: "", normalizedPrompt: trimmed)
            }
            return Classification(
                shouldOffload: true,
                title: deriveTitle(from: stripped),
                normalizedPrompt: stripped
            )
        }

        let lower = trimmed.lowercased()

        // 2. Conversational status checks, cancellation intents, and greetings stay on Main Assistant.
        if !hasAttachments {
            if statusOrControlPhrases.contains(where: { lower.contains($0) }) {
                return Classification(shouldOffload: false, title: "", normalizedPrompt: trimmed)
            }
            let normalizedGreeting = lower.trimmingCharacters(in: CharacterSet.punctuationCharacters.union(.whitespacesAndNewlines))
            if casualGreetings.contains(normalizedGreeting) {
                return Classification(shouldOffload: false, title: "", normalizedPrompt: trimmed)
            }
        }

        // 3. Attachments almost always signal file/image inspection or heavy processing.
        if hasAttachments {
            return Classification(
                shouldOffload: true,
                title: deriveTitle(from: trimmed),
                normalizedPrompt: trimmed
            )
        }

        // 4. Concrete file/path references strongly indicate a workspace/codebase task.
        let hasPathSignal = containsPathOrFileReference(lower)
        if hasPathSignal {
            return Classification(
                shouldOffload: true,
                title: deriveTitle(from: trimmed),
                normalizedPrompt: trimmed
            )
        }

        // 5. Short conceptual Q&A or translation without file/path targets stays conversational.
        let looksLikePureQuestion = pureQuestionOpeners.contains(where: { lower.hasPrefix($0) })
            && trimmed.count <= 160
            && !trimmed.contains("\n")

        if !looksLikePureQuestion {
            if heavyChinesePhrases.contains(where: { lower.contains($0) })
                || heavyEnglishPhrases.contains(where: { lower.contains($0) })
                || containsWordBoundaryMatch(in: lower, words: heavyEnglishVerbs)
                || containsBuildActionSignal(in: lower) {
                return Classification(
                    shouldOffload: true,
                    title: deriveTitle(from: trimmed),
                    normalizedPrompt: trimmed
                )
            }
        }

        // 6. Long multi-paragraph task instructions (> 220 chars) with imperatives offload.
        if trimmed.count > 220,
           trimmed.contains("\n") || trimmed.components(separatedBy: CharacterSet(charactersIn: ".!?。！？")).filter({ !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }).count >= 2,
           longPromptImperatives.contains(where: { lower.contains($0) }) {
            return Classification(
                shouldOffload: true,
                title: deriveTitle(from: trimmed),
                normalizedPrompt: trimmed
            )
        }

        return Classification(shouldOffload: false, title: "", normalizedPrompt: trimmed)
    }

    /// Derives a concise task title (`<= maxChars`, default 42) from a task prompt.
    public static func deriveTitle(from text: String, maxChars: Int = maxTitleChars) -> String {
        let firstLine = text
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first(where: { !$0.isEmpty }) ?? ""

        let collapsed = firstLine
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")

        guard !collapsed.isEmpty else { return "Background Task" }

        var cleaned = collapsed
        let politePrefixes = [
            "please ", "can you ", "could you ", "help me ",
            "请帮我", "麻烦帮我", "帮我", "请你", "请"
        ]
        let lower = cleaned.lowercased()
        for prefix in politePrefixes {
            if lower.hasPrefix(prefix), cleaned.count > prefix.count + 2 {
                cleaned = String(cleaned.dropFirst(prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
                break
            }
        }

        if cleaned.isEmpty {
            cleaned = collapsed
        }

        // Capitalize leading ASCII letter for clean display.
        if let first = cleaned.first, first.isASCII, first.isLowercase {
            cleaned = first.uppercased() + cleaned.dropFirst()
        }

        return AISubagentManager.truncateCleanly(cleaned, maxChars: maxChars)
    }

    // MARK: - Signal Helpers

    private static func stripExplicitCommandPrefix(from trimmed: String) -> String? {
        let lower = trimmed.lowercased()
        for prefix in explicitPrefixes {
            if lower == prefix {
                return ""
            }
            if lower.hasPrefix(prefix) {
                let boundaryIdx = trimmed.index(trimmed.startIndex, offsetBy: prefix.count)
                if trimmed[boundaryIdx].isWhitespace {
                    return String(trimmed[boundaryIdx...]).trimmingCharacters(in: .whitespacesAndNewlines)
                }
            }
        }
        return nil
    }

    private static func containsPathOrFileReference(_ lower: String) -> Bool {
        if pathMarkers.contains(where: { lower.contains($0) }) {
            return true
        }
        for ext in fileExtensions {
            var searchStart = lower.startIndex
            while let range = lower.range(of: ext, range: searchStart..<lower.endIndex) {
                // Require an identifier character immediately before the dot (e.g. `foo.swift`)
                // and a non-alphanumeric boundary after the extension so `.json` does not match `.jsonic`.
                let hasPrecedingIdent: Bool = {
                    guard range.lowerBound > lower.startIndex else { return false }
                    let prev = lower[lower.index(before: range.lowerBound)]
                    return prev.isLetter || prev.isNumber || prev == "_" || prev == "-" || prev == "*"
                }()
                let hasTrailingBoundary: Bool = {
                    guard range.upperBound < lower.endIndex else { return true }
                    let next = lower[range.upperBound]
                    return !(next.isLetter || next.isNumber)
                }()
                if hasPrecedingIdent && hasTrailingBoundary {
                    return true
                }
                searchStart = range.upperBound
            }
        }
        return false
    }

    private static func containsWordBoundaryMatch(in lower: String, words: [String]) -> Bool {
        for word in words {
            var searchStart = lower.startIndex
            while let range = lower.range(of: word, range: searchStart..<lower.endIndex) {
                let beforeOK: Bool = {
                    guard range.lowerBound > lower.startIndex else { return true }
                    let prev = lower[lower.index(before: range.lowerBound)]
                    return !(prev.isASCII && (prev.isLetter || prev.isNumber))
                }()
                let afterOK: Bool = {
                    guard range.upperBound < lower.endIndex else { return true }
                    let next = lower[range.upperBound]
                    return !(next.isASCII && (next.isLetter || next.isNumber))
                }()
                if beforeOK && afterOK {
                    return true
                }
                searchStart = range.upperBound
            }
        }
        return false
    }

    /// Detects imperative uses of `build` (e.g. "build and test", "build this app") while
    /// avoiding casual phrases like "how to build a habit".
    private static func containsBuildActionSignal(in lower: String) -> Bool {
        guard containsWordBoundaryMatch(in: lower, words: ["build"]) else { return false }
        let devTargets = ["app", "project", "package", "target", "repo", "code", "binary", "release", "test", "tests", "swift", "xcode", "docker"]
        return devTargets.contains(where: { containsWordBoundaryMatch(in: lower, words: [$0]) })
    }
}
