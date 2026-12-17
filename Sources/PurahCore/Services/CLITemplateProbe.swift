// Sources/PurahCore/Services/CLITemplateProbe.swift
import Foundation

/// Structured output wire format spoken by a local CLI agent.
public enum CLIStreamProtocol: String, Codable, Equatable, Sendable {
    case plainText
    case claudeStreamJSON
    case codexJSONLines
    case opencodeNDJSON
}

/// Complete invocation and capability contract discovered from a CLI binary's
/// two-stage `--help` output (`<binary> --help` + `<binary> <subcommand> --help`).
public struct CLIDiscoveredContract: Codable, Equatable, Sendable {
    public var subcommand: String?
    public var freshTemplate: String
    public var resumedTemplate: String?
    public var streamProtocol: CLIStreamProtocol
    public var sessionIDSource: SessionIDSource
    public var modelFlag: String?
    public var fileAttachmentFlag: String?
    public var mcpConfigFlag: String?
    public var supportsThinkingFlag: Bool
    public var supportsACPSubcommand: Bool
    public var summaryBadges: [String]

    public init(
        subcommand: String? = nil,
        freshTemplate: String = "{prompt}",
        resumedTemplate: String? = nil,
        streamProtocol: CLIStreamProtocol = .plainText,
        sessionIDSource: SessionIDSource = .none,
        modelFlag: String? = nil,
        fileAttachmentFlag: String? = nil,
        mcpConfigFlag: String? = nil,
        supportsThinkingFlag: Bool = false,
        supportsACPSubcommand: Bool = false,
        summaryBadges: [String] = []
    ) {
        self.subcommand = subcommand
        self.freshTemplate = freshTemplate
        self.resumedTemplate = resumedTemplate
        self.streamProtocol = streamProtocol
        self.sessionIDSource = sessionIDSource
        self.modelFlag = modelFlag
        self.fileAttachmentFlag = fileAttachmentFlag
        self.mcpConfigFlag = mcpConfigFlag
        self.supportsThinkingFlag = supportsThinkingFlag
        self.supportsACPSubcommand = supportsACPSubcommand
        self.summaryBadges = summaryBadges
    }

    private enum CodingKeys: String, CodingKey {
        case subcommand
        case freshTemplate
        case resumedTemplate
        case streamProtocol
        case sessionIDSource
        case modelFlag
        case fileAttachmentFlag
        case mcpConfigFlag
        case supportsThinkingFlag
        case supportsACPSubcommand
        case summaryBadges
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.subcommand = try container.decodeIfPresent(String.self, forKey: .subcommand)
        self.freshTemplate = try container.decodeIfPresent(String.self, forKey: .freshTemplate) ?? "{prompt}"
        self.resumedTemplate = try container.decodeIfPresent(String.self, forKey: .resumedTemplate)
        self.streamProtocol = try container.decodeIfPresent(CLIStreamProtocol.self, forKey: .streamProtocol) ?? .plainText
        self.sessionIDSource = try container.decodeIfPresent(SessionIDSource.self, forKey: .sessionIDSource) ?? .none
        self.modelFlag = try container.decodeIfPresent(String.self, forKey: .modelFlag)
        self.fileAttachmentFlag = try container.decodeIfPresent(String.self, forKey: .fileAttachmentFlag)
        self.mcpConfigFlag = try container.decodeIfPresent(String.self, forKey: .mcpConfigFlag)
        self.supportsThinkingFlag = try container.decodeIfPresent(Bool.self, forKey: .supportsThinkingFlag) ?? false
        self.supportsACPSubcommand = try container.decodeIfPresent(Bool.self, forKey: .supportsACPSubcommand) ?? false
        self.summaryBadges = try container.decodeIfPresent([String].self, forKey: .summaryBadges) ?? []
    }
}

public typealias CLICapabilityProbe = CLITemplateProbe

/// A candidate arguments template for a custom CLI, with where it came from.
public struct CLITemplateCandidate: Identifiable, Equatable, Sendable {
    /// The template as it would be typed, e.g. `-p {prompt}`.
    public let template: String
    /// The help line that suggested it, so the choice is not a guess.
    public let reason: String
    /// Higher wins. Ties keep the order they were found in.
    public let score: Int

    public var id: String { template }
}

public struct CLITemplateProbeResult: Sendable {
    public let candidates: [CLITemplateCandidate]
    public let helpExcerpt: String
    public let exitCode: Int32
    public let didTimeOut: Bool
}

/// Reads a CLI's own `--help` and proposes argument templates for it.
///
/// Adding a custom CLI meant guessing how it takes a prompt: an agent takes
/// `-p`, a runner takes `run`, and a miss is silent — the CLI either opens an
/// interactive session that never returns or ignores the prompt entirely.
/// The help text is the one source of truth the binary ships itself, so it is
/// worth reading before asking the user to guess.
///
/// The parse is deterministic on purpose. A model asked to read help text
/// invents flags that look plausible; a table of what the binary actually
/// printed can be checked, tested, and shown next to the choice.
public enum CLITemplateProbe {

    /// Longest help output kept. Anything past this is the licence appendix.
    public static let maximumHelpBytes = 64 * 1024

    /// Flags that take the prompt as their value, best first.
    ///
    /// `--print` is first because the agent CLIs people add here (`claude`,
    /// `codex`, `pi`) use it for their non-interactive mode, and a template
    /// that drops into an interactive session is the failure this feature
    /// exists to prevent.
    static let promptFlagPreference = [
        "--print", "-p", "--prompt", "-m", "--message",
        "-q", "--query", "--ask", "-i", "--input",
    ]

    /// Subcommands that mean "answer this and exit", best first.
    static let promptSubcommandPreference = [
        "exec", "run", "ask", "complete", "generate", "prompt", "chat",
    ]

    // MARK: - Probing

    /// Runs `<path> --help` and infers templates from what it printed.
    ///
    /// - Parameter timeout: A CLI that does not understand `--help` may start
    ///   an interactive session instead. It is killed at the deadline, and the
    ///   result says so, so the caller can explain that rather than pretend.
    public static func probe(executablePath: String, timeout: TimeInterval = 4.0) async -> CLITemplateProbeResult {
        let path = (executablePath as NSString).expandingTildeInPath
        guard FileManager.default.isExecutableFile(atPath: path) else {
            return CLITemplateProbeResult(candidates: fallbackCandidates(), helpExcerpt: "", exitCode: -1, didTimeOut: false)
        }

        let outcome = await runHelpBounded(path: path, arguments: ["--help"], timeout: timeout)
        let candidates = inferTemplates(from: outcome.text)

        // Plenty of hand-rolled CLIs implement `-h` and nothing else. One extra
        // run is cheaper than telling the person their binary documents nothing.
        if candidates.count <= 1, !outcome.didTimeOut {
            let shortForm = await runHelpBounded(path: path, arguments: ["-h"], timeout: timeout)
            let shortCandidates = inferTemplates(from: shortForm.text)
            if shortCandidates.count > candidates.count {
                return CLITemplateProbeResult(
                    candidates: shortCandidates,
                    helpExcerpt: shortForm.text,
                    exitCode: shortForm.exitCode,
                    didTimeOut: shortForm.didTimeOut
                )
            }
        }

        return CLITemplateProbeResult(
            candidates: candidates,
            helpExcerpt: outcome.text,
            exitCode: outcome.exitCode,
            didTimeOut: outcome.didTimeOut
        )
    }

    private struct HelpOutcome: Sendable {
        let text: String
        let exitCode: Int32
        let didTimeOut: Bool
    }

    /// Runs the process with its output going to files.
    ///
    /// Files rather than pipes: `readDataToEndOfFile` after `waitUntilExit` can
    /// deadlock once the CLI writes more than a pipe buffer, and a help screen
    /// easily does.
    private static func runHelpBounded(path: String, arguments: [String], timeout: TimeInterval) async -> HelpOutcome {
        await Task.detached(priority: .userInitiated) {
            guard let executablePath = ProcessLaunchSanitizer.executablePath(path) else {
                return HelpOutcome(text: "CLI path is invalid.", exitCode: -1, didTimeOut: false)
            }
            let arguments = ProcessLaunchSanitizer.argumentList(arguments)
            let process = Process()
            process.executableURL = URL(fileURLWithPath: executablePath)
            process.arguments = arguments

            let tempDir = FileManager.default.temporaryDirectory
            let outURL = tempDir.appendingPathComponent("purah-help-\(UUID().uuidString).out")
            let errURL = tempDir.appendingPathComponent("purah-help-\(UUID().uuidString).err")
            FileManager.default.createFile(atPath: outURL.path, contents: nil)
            FileManager.default.createFile(atPath: errURL.path, contents: nil)
            defer {
                try? FileManager.default.removeItem(at: outURL)
                try? FileManager.default.removeItem(at: errURL)
            }

            guard let outHandle = try? FileHandle(forWritingTo: outURL),
                  let errHandle = try? FileHandle(forWritingTo: errURL) else {
                return HelpOutcome(text: "", exitCode: -1, didTimeOut: false)
            }
            process.standardOutput = outHandle
            process.standardError = errHandle
            // A CLI with no `--help` may wait for a prompt; EOF ends that
            // rather than the timeout having to.
            process.standardInput = FileHandle.nullDevice

            do {
                try process.run()
            } catch {
                try? outHandle.close()
                try? errHandle.close()
                return HelpOutcome(text: "", exitCode: -1, didTimeOut: false)
            }

            let deadline = Date().addingTimeInterval(timeout)
            while process.isRunning && Date() < deadline {
                try? await Task.sleep(for: .milliseconds(20))
            }
            let didTimeOut = process.isRunning
            if didTimeOut {
                // SIGTERM first: an interactive session gets a chance to clean
                // up. A shell wrapper that forked a child can outlive it, so
                // SIGKILL follows once the grace period runs out.
                process.terminate()
                let graceDeadline = Date().addingTimeInterval(2)
                while process.isRunning && Date() < graceDeadline {
                    try? await Task.sleep(for: .milliseconds(20))
                }
                if process.isRunning {
                    kill(process.processIdentifier, SIGKILL)
                    let hardDeadline = Date().addingTimeInterval(1)
                    while process.isRunning && Date() < hardDeadline {
                        try? await Task.sleep(for: .milliseconds(20))
                    }
                }
            }
            // Deliberately not `waitUntilExit()`: it blocks until Foundation's
            // own reaping source fires, and in a test bundle that source
            // occasionally never does — the child is gone, nothing is waiting
            // on the pid, and the suite sits there for the rest of the hour.
            // Reading the cached status is enough, and cannot block.
            let exitStatus: Int32 = process.isRunning ? -1 : process.terminationStatus
            try? outHandle.close()
            try? errHandle.close()

            let stdout = (try? Data(contentsOf: outURL)) ?? Data()
            let stderr = (try? Data(contentsOf: errURL)) ?? Data()
            var combined = stdout
            if !stderr.isEmpty {
                combined.append(Data("\n".utf8))
                combined.append(stderr)
            }
            let clipped = combined.prefix(maximumHelpBytes)
            let text = String(decoding: clipped, as: UTF8.self)
            return HelpOutcome(text: text, exitCode: exitStatus, didTimeOut: didTimeOut)
        }.value
    }

    // MARK: - Inference

    /// A binary whose conventions we know from its name.
    public struct KnownFamily: Sendable, Equatable {
        public let family: String
        public let template: String
        /// The built-in invocation convention when this family is also one of
        /// Purah's first-class CLI choices.
        public let executable: AICLIExecutable?
    }

    /// Name → convention, so an obvious binary answers without being run.
    ///
    /// Forks keep their parent's command line far more often than they change
    /// it, and the fork's own name is the cheapest evidence available. A miss
    /// costs one `--help` run, so this table stays short and only lists names
    /// that are not also ordinary English words.
    static let knownFamilies: [(prefix: String, family: KnownFamily)] = [
        ("claude", KnownFamily(family: "Claude Code", template: "-p {prompt}", executable: .claude)),
        ("pi", KnownFamily(family: "Pi", template: "-p {prompt}", executable: .pi)),
        ("codex", KnownFamily(family: "Codex", template: "exec {prompt}", executable: .codex)),
        ("opencode", KnownFamily(family: "opencode", template: "run {prompt}", executable: nil)),
        ("optimus", KnownFamily(family: "Optimus", template: "run --thinking --format json {prompt}", executable: nil)),
        ("gemini", KnownFamily(family: "Gemini CLI", template: "-p {prompt}", executable: nil)),
        ("aider", KnownFamily(family: "Aider", template: "--message {prompt}", executable: nil)),
        ("ollama", KnownFamily(family: "Ollama", template: "run llama3.2 {prompt}", executable: nil)),
    ]

    public static func knownFamily(for executablePath: String) -> KnownFamily? {
        let basename = (executablePath as NSString).lastPathComponent.lowercased()
        let name = basename.trimmingCharacters(in: CharacterSet(charactersIn: "."))
        // A short name has to match exactly: "pi" is a prefix of "pip", "pilot"
        // and a dozen other things that are not AI agents.
        return knownFamilies.first { entry in
            name == entry.prefix || (entry.prefix.count >= 4 && name.hasPrefix(entry.prefix))
        }?.family
    }

    /// What this binary most likely takes, best first: its own name first, then
    /// whatever its `--help` documents.
    public struct Inference: Sendable {
        public let candidates: [CLITemplateCandidate]
        /// True when `--help` never returned, which is worth saying out loud.
        public let didTimeOut: Bool
        public let knownFamily: KnownFamily?
    }

    public static func infer(for executablePath: String) async -> Inference {
        var candidates: [CLITemplateCandidate] = []
        let known = knownFamily(for: executablePath)
        if let known {
            candidates.append(CLITemplateCandidate(
                template: known.template,
                reason: "\(known.family) takes its prompt this way",
                score: 100
            ))
        }
        let probed = await probe(executablePath: executablePath)
        var seen = Set(candidates.map(\.template))
        for candidate in probed.candidates where !seen.contains(candidate.template) {
            seen.insert(candidate.template)
            candidates.append(candidate)
        }
        return Inference(
            candidates: Array(candidates.prefix(4)),
            didTimeOut: probed.didTimeOut,
            knownFamily: known
        )
    }

    /// Turns help output into ranked templates. Pure, so it can be tested on
    /// captured help text without running anything.
    public static func inferTemplates(from help: String) -> [CLITemplateCandidate] {
        let lines = help
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }

        var candidates: [CLITemplateCandidate] = []
        var seen = Set<String>()

        func add(_ template: String, reason: String, score: Int) {
            guard !seen.contains(template) else { return }
            seen.insert(template)
            candidates.append(CLITemplateCandidate(template: template, reason: reason, score: score))
        }

        for line in lines {
            let lowered = line.lowercased()

            // A flag that takes the prompt: `-p, --print <prompt>  Print the answer`.
            if let flag = leadingFlag(in: line) {
                let mentionsPrompt = lowered.contains("prompt") || lowered.contains("message")
                    || lowered.contains("query") || lowered.contains("question")
                let rank = promptFlagPreference.firstIndex(of: flag)
                if mentionsPrompt || rank != nil {
                    let score = (mentionsPrompt ? 3 : 1) + (rank.map { 4 - min($0, 3) } ?? 0)
                    add("\(flag) {prompt}", reason: line, score: score)
                }
            }

            // A subcommand that answers and exits. Some CLIs print the bare
            // command in a table, while others repeat the program name first.
            func addSubcommand(_ command: String) {
                guard command.count >= 2, command.count <= 20,
                      promptSubcommandPreference.contains(command)
                else { return }
                let rank = promptSubcommandPreference.firstIndex(of: command) ?? 9
                add("\(command) {prompt}", reason: line, score: 4 - min(rank, 3))
            }

            let words = line.split(whereSeparator: \.isWhitespace).map(String.init)
            if let firstWord = words.first {
                addSubcommand(firstWord)
            }
            for index in words.indices.dropFirst() {
                guard index + 1 < words.count,
                      isPositionalPlaceholder(words[index + 1])
                else { continue }
                addSubcommand(words[index])
            }
        }

        // Structured output, when the CLI offers it: the assistant parses
        // better from JSON than from prose when the CLI can produce it.
        let offersJSON = help.contains("--json") || help.lowercased().contains("--format")
        if offersJSON, let best = candidates.max(by: { $0.score < $1.score }) {
            let jsonFlag = help.contains("--json") ? "--json" : "--format json"
            add(
                "\(best.template) \(jsonFlag)",
                reason: "help offers structured output (\(jsonFlag))",
                score: best.score - 1
            )
        }

        // Always offer the bare form last: some CLIs take the prompt as the
        // only positional argument and say nothing about it.
        add("{prompt}", reason: "no documented flag; most CLIs accept a positional prompt", score: 0)

        return candidates
            .enumerated()
            .sorted { a, b in
                a.element.score == b.element.score ? a.offset < b.offset : a.element.score > b.element.score
            }
            .map(\.element)
            .prefix(4)
            .map { $0 }
    }

    /// The flags an entry opens with, e.g. `-p, --print <prompt>  Print…` → `--print`.
    ///
    /// Long form wins when both are listed: it is the one that reads clearly in
    /// a template. Only the run of leading `-`-prefixed tokens is considered,
    /// so the description that follows can never be mistaken for a flag.
    static func leadingFlag(in line: String) -> String? {
        var names: [String] = []
        for token in line.split(separator: " ") {
            let bare = token.trimmingCharacters(in: CharacterSet(charactersIn: ","))
            guard bare.hasPrefix("-"), bare != "-" else { break }
            names.append(contentsOf: bare.split(separator: ",").map(String.init))
        }
        guard !names.isEmpty else { return nil }
        return names.first(where: { $0.hasPrefix("--") }) ?? names.first
    }

    static func isPositionalPlaceholder(_ token: String) -> Bool {
        (token.hasPrefix("[") && token.hasSuffix("]"))
            || (token.hasPrefix("<") && token.hasSuffix(">"))
    }

    static func fallbackCandidates() -> [CLITemplateCandidate] {
        [CLITemplateCandidate(
            template: "{prompt}",
            reason: "the binary was not readable, so nothing could be inferred",
            score: 0
        )]
    }

    private static let executionSubcommandPreference = ["run", "exec", "ask"]
    private static let recognizedSubcommandNames: Set<String> = ["run", "exec", "ask", "acp", "resume"]

    /// Two-stage bounded `--help` capability probe:
    /// Stage 1 runs `<binary> --help` (fallback `-h`) to discover subcommands (`run`, `exec`, `ask`, `acp`)
    /// and top-level options; Stage 2 runs `<binary> <subcommand> --help` when an execution subcommand
    /// is present to extract structured streaming, session continuation, model, file, and MCP flags.
    public static func probeCapabilities(
        executablePath: String,
        timeout: TimeInterval = 4.0
    ) async -> (inference: Inference, contract: CLIDiscoveredContract) {
        let path = (executablePath as NSString).expandingTildeInPath
        let binaryName = (path as NSString).lastPathComponent
        let known = knownFamily(for: path)

        guard FileManager.default.isExecutableFile(atPath: path) else {
            let fallbackTemplate = known?.template ?? "{prompt}"
            var candidates: [CLITemplateCandidate] = []
            if let known {
                candidates.append(CLITemplateCandidate(
                    template: known.template,
                    reason: "\(known.family) takes its prompt this way",
                    score: 100
                ))
            }
            for item in fallbackCandidates() where !candidates.contains(where: { $0.template == item.template }) {
                candidates.append(item)
            }
            let inference = Inference(
                candidates: Array(candidates.prefix(4)),
                didTimeOut: false,
                knownFamily: known
            )
            return (inference, CLIDiscoveredContract(freshTemplate: fallbackTemplate))
        }

        var stage1 = await runHelpBounded(path: path, arguments: ["--help"], timeout: timeout)
        var stage1Candidates = inferTemplates(from: stage1.text)
        if stage1Candidates.count <= 1, !stage1.didTimeOut {
            let shortForm = await runHelpBounded(path: path, arguments: ["-h"], timeout: timeout)
            let shortCandidates = inferTemplates(from: shortForm.text)
            if shortCandidates.count > stage1Candidates.count || stage1.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                stage1 = shortForm
                stage1Candidates = shortCandidates
            }
        }

        let topSubcommands = detectSubcommands(in: stage1.text, binaryName: binaryName)
        let detectedSubcommand = executionSubcommandPreference.first { topSubcommands.contains($0) }

        var subcommandHelp: String? = nil
        var stage2TimedOut = false
        if let sub = detectedSubcommand, !stage1.didTimeOut {
            var stage2 = await runHelpBounded(path: path, arguments: [sub, "--help"], timeout: timeout)
            if stage2.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !stage2.didTimeOut {
                let shortSub = await runHelpBounded(path: path, arguments: [sub, "-h"], timeout: timeout)
                if !shortSub.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    stage2 = shortSub
                }
            }
            stage2TimedOut = stage2.didTimeOut
            if !stage2.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                subcommandHelp = stage2.text
            }
        }

        let contract = discoverContract(
            binaryName: binaryName,
            topLevelHelp: stage1.text,
            subcommand: detectedSubcommand,
            subcommandHelp: subcommandHelp
        )

        var mergedCandidates: [CLITemplateCandidate] = []
        var seen = Set<String>()
        func appendCandidate(_ item: CLITemplateCandidate) {
            guard !seen.contains(item.template) else { return }
            seen.insert(item.template)
            mergedCandidates.append(item)
        }

        if let known {
            appendCandidate(CLITemplateCandidate(
                template: known.template,
                reason: "\(known.family) takes its prompt this way",
                score: 100
            ))
        }
        if contract.freshTemplate != "{prompt}" {
            appendCandidate(CLITemplateCandidate(
                template: contract.freshTemplate,
                reason: "Discovered from --help capability contract",
                score: 95
            ))
        }
        for candidate in stage1Candidates {
            appendCandidate(candidate)
        }

        let inference = Inference(
            candidates: Array(mergedCandidates.prefix(4)),
            didTimeOut: stage1.didTimeOut || stage2TimedOut,
            knownFamily: known
        )
        return (inference, contract)
    }

    /// Pure deterministic parser turning Stage 1 (`topLevelHelp`) and optional Stage 2 (`subcommandHelp`)
    /// help text into a typed `CLIDiscoveredContract` without spawning any processes.
    public static func discoverContract(
        binaryName: String,
        topLevelHelp: String,
        subcommand: String? = nil,
        subcommandHelp: String? = nil
    ) -> CLIDiscoveredContract {
        let topSubcommands = detectSubcommands(in: topLevelHelp, binaryName: binaryName)
        let supportsACP = topSubcommands.contains("acp")

        let resolvedSubcommand: String? = {
            if let explicit = subcommand?.trimmingCharacters(in: .whitespacesAndNewlines), !explicit.isEmpty {
                return explicit
            }
            return executionSubcommandPreference.first { topSubcommands.contains($0) }
        }()

        let targetHelp: String = {
            if resolvedSubcommand != nil,
               let subHelp = subcommandHelp?.trimmingCharacters(in: .whitespacesAndNewlines),
               !subHelp.isEmpty {
                return subHelp
            }
            return topLevelHelp
        }()

        let options = parseOptionEntries(from: targetHelp)
        func findOption(_ flag: String) -> ParsedOptionEntry? {
            options.first { $0.flags.contains(flag) }
        }
        func hasFlag(_ flag: String) -> Bool {
            findOption(flag) != nil
        }

        let supportsThinking = hasFlag("--thinking")

        let streamProtocol: CLIStreamProtocol
        let streamArgs: [String]
        if let outFmt = findOption("--output-format"),
           outFmt.fullText.lowercased().contains("stream-json") {
            streamProtocol = .claudeStreamJSON
            streamArgs = hasFlag("--verbose")
                ? ["--output-format", "stream-json", "--verbose"]
                : ["--output-format", "stream-json"]
        } else if let fmt = findOption("--format"),
                  fmt.fullText.lowercased().contains("json") {
            streamProtocol = .opencodeNDJSON
            streamArgs = supportsThinking
                ? ["--thinking", "--format", "json"]
                : ["--format", "json"]
        } else if hasFlag("--json") {
            streamProtocol = .codexJSONLines
            streamArgs = hasFlag("--skip-git-repo-check")
                ? ["--json", "--skip-git-repo-check"]
                : ["--json"]
        } else {
            streamProtocol = .plainText
            streamArgs = supportsThinking ? ["--thinking"] : []
        }

        let promptTokens: [String] = {
            if resolvedSubcommand != nil {
                return ["{prompt}"]
            }
            if let printOpt = options.first(where: { $0.flags.contains("--print") || $0.flags.contains("-p") }) {
                let lowered = printOpt.fullText.lowercased()
                let isPrintOrPrompt = printOpt.flags.contains("--print")
                    || lowered.contains("print")
                    || lowered.contains("prompt")
                    || lowered.contains("non-interactive")
                if isPrintOrPrompt {
                    let chosen = printOpt.flags.contains("-p") ? "-p" : "--print"
                    return [chosen, "{prompt}"]
                }
            }
            let explicitPromptFlags = ["--prompt", "--message", "--query", "--ask", "-q"]
            for flag in explicitPromptFlags where hasFlag(flag) {
                return [flag, "{prompt}"]
            }
            if let mOpt = findOption("-m"),
               !mOpt.flags.contains("--model"),
               (mOpt.fullText.lowercased().contains("message") || mOpt.fullText.lowercased().contains("prompt")),
               !mOpt.fullText.lowercased().contains("model") {
                return ["-m", "{prompt}"]
            }
            return ["{prompt}"]
        }()

        var freshTokens: [String] = []
        if let sub = resolvedSubcommand {
            freshTokens.append(sub)
        }
        freshTokens.append(contentsOf: streamArgs)
        freshTokens.append(contentsOf: promptTokens)
        let freshTemplate = freshTokens.joined(separator: " ")

        let sessionFlag: String? = {
            if hasFlag("--resume") { return "--resume" }
            if hasFlag("--session-id") { return "--session-id" }
            if hasFlag("--session") { return "--session" }
            if let sOpt = findOption("-s"), sOpt.fullText.lowercased().contains("session") {
                return "-s"
            }
            return nil
        }()

        let resumedTemplate: String? = {
            if let sFlag = sessionFlag {
                var tokens: [String] = []
                if let sub = resolvedSubcommand {
                    tokens.append(sub)
                }
                tokens.append(contentsOf: [sFlag, "{session}"])
                tokens.append(contentsOf: streamArgs)
                tokens.append(contentsOf: promptTokens)
                return tokens.joined(separator: " ")
            }
            if let sub = resolvedSubcommand,
               detectSubcommands(in: targetHelp, binaryName: binaryName).contains("resume") {
                var tokens: [String] = [sub, "resume", "{session}"]
                tokens.append(contentsOf: streamArgs)
                tokens.append(contentsOf: promptTokens)
                return tokens.joined(separator: " ")
            }
            return nil
        }()

        let sessionIDSource: SessionIDSource = {
            guard resumedTemplate != nil else { return .none }
            switch streamProtocol {
            case .claudeStreamJSON:
                return .claudeStreamJSON
            case .codexJSONLines:
                return .codexJSONLines
            case .opencodeNDJSON:
                return .opencodeJSONSession
            case .plainText:
                if sessionFlag == "--session-id" || sessionFlag == "--session" || sessionFlag == "-s" {
                    return .callerSupplied
                }
                return .none
            }
        }()

        let modelFlag: String? = {
            if hasFlag("--model") { return "--model" }
            if let mOpt = findOption("-m"), mOpt.fullText.lowercased().contains("model") {
                return "-m"
            }
            return nil
        }()

        let fileAttachmentFlag: String? = {
            if hasFlag("--file") { return "--file" }
            if hasFlag("--attach") { return "--attach" }
            if hasFlag("--image") { return "--image" }
            if let fOpt = findOption("-f") {
                let lower = fOpt.fullText.lowercased()
                if lower.contains("file") || lower.contains("attach") || lower.contains("image") {
                    return "-f"
                }
            }
            return nil
        }()

        let mcpConfigFlag: String? = hasFlag("--mcp-config") ? "--mcp-config" : nil

        var badges: [String] = []
        if streamProtocol != .plainText { badges.append("json-stream") }
        if resumedTemplate != nil { badges.append("session") }
        if fileAttachmentFlag != nil { badges.append("file") }
        if modelFlag != nil { badges.append("model") }
        if mcpConfigFlag != nil { badges.append("mcp") }
        if supportsACP { badges.append("acp") }

        return CLIDiscoveredContract(
            subcommand: resolvedSubcommand,
            freshTemplate: freshTemplate,
            resumedTemplate: resumedTemplate,
            streamProtocol: streamProtocol,
            sessionIDSource: sessionIDSource,
            modelFlag: modelFlag,
            fileAttachmentFlag: fileAttachmentFlag,
            mcpConfigFlag: mcpConfigFlag,
            supportsThinkingFlag: supportsThinking,
            supportsACPSubcommand: supportsACP,
            summaryBadges: badges
        )
    }

    private struct ParsedOptionEntry: Sendable {
        var flags: [String]
        var fullText: String
    }

    private static func parseOptionEntries(from help: String) -> [ParsedOptionEntry] {
        var entries: [ParsedOptionEntry] = []
        for rawLine in help.split(whereSeparator: \.isNewline) {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { continue }
            let leadingSpaces = rawLine.prefix(while: { $0 == " " || $0 == "\t" }).count

            if trimmed.hasPrefix("-"), trimmed != "-", trimmed != "--" {
                let flags = extractLeadingFlags(from: trimmed)
                if !flags.isEmpty {
                    entries.append(ParsedOptionEntry(flags: flags, fullText: trimmed))
                    continue
                }
            }

            if leadingSpaces >= 4,
               !trimmed.hasSuffix(":"),
               !entries.isEmpty {
                entries[entries.count - 1].fullText += " " + trimmed
            }
        }
        return entries
    }

    private static func extractLeadingFlags(from trimmedLine: String) -> [String] {
        var flags: [String] = []
        for rawToken in trimmedLine.split(whereSeparator: \.isWhitespace) {
            let cleaned = rawToken.trimmingCharacters(in: CharacterSet(charactersIn: ",;|"))
            guard cleaned.hasPrefix("-"), cleaned != "-", cleaned != "--" else { break }
            for piece in cleaned.split(separator: ",") {
                let bareEq = piece.split(separator: "=", maxSplits: 1).first.map(String.init) ?? String(piece)
                let bareBracket = bareEq.split(separator: "[", maxSplits: 1).first.map(String.init) ?? bareEq
                let bareAngle = bareBracket.split(separator: "<", maxSplits: 1).first.map(String.init) ?? bareBracket
                if bareAngle.hasPrefix("-"), bareAngle.count >= 2 {
                    flags.append(bareAngle)
                }
            }
        }
        return flags
    }

    static func detectSubcommands(in help: String, binaryName: String) -> Set<String> {
        let cleanBinary = (binaryName as NSString).lastPathComponent
            .trimmingCharacters(in: CharacterSet(charactersIn: "."))
            .lowercased()
        var found = Set<String>()
        var inCommandsSection = false

        for rawLine in help.split(whereSeparator: \.isNewline) {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { continue }
            let lowered = trimmed.lowercased()

            if lowered.hasSuffix(":") {
                inCommandsSection = lowered.contains("command")
                continue
            }
            guard !trimmed.hasPrefix("-") else { continue }

            let leadingSpaces = rawLine.prefix(while: { $0 == " " || $0 == "\t" }).count
            let words = trimmed.split(whereSeparator: \.isWhitespace).map(String.init)
            guard let first = words.first else { continue }

            if (inCommandsSection || leadingSpaces >= 2),
               recognizedSubcommandNames.contains(first) {
                found.insert(first)
            }

            if words.count >= 2 {
                let firstNorm = first.trimmingCharacters(in: CharacterSet(charactersIn: ".")).lowercased()
                let second = words[1]
                let matchesBinary = !cleanBinary.isEmpty && (firstNorm == cleanBinary || cleanBinary.hasPrefix(firstNorm))
                if (matchesBinary || inCommandsSection) && recognizedSubcommandNames.contains(second) {
                    found.insert(second)
                }
            }
        }
        return found
    }
}
