// Sources/PurahCore/Services/AIPermissionBridge.swift
import Foundation
import Network

// MARK: - Destructive Action Policy

/// Classifies tool calls into safe vs. destructive actions so the assistant can
/// run routine reads, edits, and commands uninterrupted while gating dangerous
/// operations behind user confirmation.
public enum AIDestructiveActionPolicy: Sendable {
    public struct Evaluation: Sendable, Equatable {
        public let isDestructive: Bool
        public let reason: String?
        public let approvalKey: String

        public init(isDestructive: Bool, reason: String? = nil, approvalKey: String) {
            self.isDestructive = isDestructive
            self.reason = reason
            self.approvalKey = approvalKey
        }
    }

    private static let readOnlyTools: Set<String> = [
        "read",
        "grep",
        "find",
        "ls",
        "purah_read_file",
        "purah_list_directory",
        "purah_search_files",
        "purah_read_workspace_pod"
    ]

    private static let fileWriteTools: Set<String> = [
        "write",
        "edit",
        "multiedit",
        "delete",
        "purah_write_file",
        "purah_edit_file",
        "purah_delete_file"
    ]

    private static let shellTools: Set<String> = [
        "bash",
        "sh",
        "zsh",
        "shell",
        "terminal",
        "run_command",
        "command_execution",
        "purah_run_shell"
    ]

    private static let sensitivePathPatterns: [(needle: String, label: String)] = [
        ("~/.ssh", "~/.ssh"),
        ("/.ssh/", ".ssh"),
        ("~/.aws", "~/.aws"),
        ("/.aws/", ".aws"),
        ("~/.gnupg", "~/.gnupg"),
        ("/.gnupg/", ".gnupg"),
        ("~/.kube", "~/.kube"),
        ("/.kube/", ".kube"),
        ("~/.netrc", "~/.netrc"),
        ("/.netrc", ".netrc"),
        ("~/.zshrc", "~/.zshrc"),
        ("~/.bashrc", "~/.bashrc"),
        ("~/.bash_profile", "~/.bash_profile"),
        ("~/.zprofile", "~/.zprofile"),
        ("/etc/", "/etc/"),
        ("/private/etc/", "/etc/"),
        ("/system/", "/System/"),
        ("/library/", "/Library/"),
        ("keychains", "Keychains")
    ]

    private static let approvalKeyLabels: [String: String] = [
        "bash:rm": "File deletion",
        "bash:privileged": "Privileged commands",
        "bash:git-destructive": "Destructive Git",
        "bash:system-bulk": "Bulk system actions",
        "bash:macos-config": "macOS settings",
        "bash:sensitive-redirect": "Sensitive path writes",
        "bash:pipe-shell": "Piped shell scripts",
        "write:sensitive": "Sensitive files"
    ]

    public static func humanReadableLabel(forApprovalKey key: String) -> String {
        // Scoped keys carry the concrete target (or a command fingerprint)
        // after the category, e.g. `bash:rm:/tmp/build` or
        // `bash:git-destructive:hash:1a2b…`. The button should read as a
        // sentence, not as a key.
        for (prefix, label) in approvalKeyLabels.sorted(by: { $0.key.count > $1.key.count }) {
            if key == prefix { return label }
            if key.hasPrefix(prefix + ":") {
                let detail = String(key.dropFirst(prefix.count + 1))
                if detail.hasPrefix("hash:") {
                    return "\(label) · this command"
                }
                let shown = detail.count > 28 ? String(detail.prefix(27)) + "…" : detail
                return "\(label) · \(shown)"
            }
        }
        if key.hasPrefix("tool:") {
            let suffix = String(key.dropFirst("tool:".count))
            return suffix.isEmpty ? key : suffix
        }
        return key
    }

    public static func canonicalPath(for rawPath: String) -> String {
        let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        let expanded = (trimmed as NSString).expandingTildeInPath
        let standardizedURL = URL(fileURLWithPath: expanded).standardizedFileURL
        let fm = FileManager.default
        if fm.fileExists(atPath: standardizedURL.path) {
            return standardizedURL.resolvingSymlinksInPath().standardizedFileURL.path
        }

        var current = standardizedURL
        var trailingComponents: [String] = []
        while current.path != "/" && !current.path.isEmpty {
            let parent = current.deletingLastPathComponent()
            if parent.path == current.path { break }
            trailingComponents.append(current.lastPathComponent)
            current = parent
            if fm.fileExists(atPath: current.path) {
                var resolved = current.resolvingSymlinksInPath().standardizedFileURL
                for component in trailingComponents.reversed() {
                    resolved.appendPathComponent(component)
                }
                return resolved.standardizedFileURL.path
            }
        }
        return standardizedURL.resolvingSymlinksInPath().standardizedFileURL.path
    }

    public static func isSensitivePath(_ rawPath: String) -> Bool {
        matchSensitivePath(rawPath) != nil
    }

    public static func evaluate(
        toolName: String,
        command: String? = nil,
        path: String? = nil
    ) -> Evaluation {
        let normalizedTool = toolName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        if let command, !command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           shellTools.contains(normalizedTool) || normalizedTool.contains("bash") || normalizedTool.contains("shell") || normalizedTool.contains("command") {
            let normalized = deobfuscateShellCommand(command)
            if let hit = evaluateShellCommand(raw: normalized, depth: 0) {
                return hit
            }
        }

        if let path, !path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           fileWriteTools.contains(normalizedTool) || normalizedTool.contains("write") || normalizedTool.contains("edit") || normalizedTool.contains("delete") {
            if let hit = matchSensitivePath(path) {
                return Evaluation(
                    isDestructive: true,
                    reason: "Modify sensitive path: \(hit)",
                    approvalKey: scopedApprovalKey(base: "write:sensitive", command: path, targets: [path])
                )
            }
        }

        return Evaluation(
            isDestructive: false,
            reason: nil,
            approvalKey: "tool:\(normalizedTool)"
        )
    }

    public static func requiresApproval(
        toolName: String,
        command: String? = nil,
        path: String? = nil,
        mode: AIExecutionPermissionMode
    ) -> Evaluation? {
        switch mode {
        case .fullAuto:
            return nil
        case .smartAuto:
            let evaluation = evaluate(toolName: toolName, command: command, path: path)
            return evaluation.isDestructive ? evaluation : nil
        case .confirmAll:
            let normalizedTool = toolName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if readOnlyTools.contains(normalizedTool) {
                return nil
            }
            let evaluation = evaluate(toolName: toolName, command: command, path: path)
            if evaluation.isDestructive {
                return evaluation
            }
            return Evaluation(
                isDestructive: false,
                reason: "Confirm All mode requires approval to run \(toolName).",
                approvalKey: "tool:\(normalizedTool)"
            )
        }
    }

    private static func normalizeWhitespace(_ raw: String) -> String {
        raw.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func deobfuscateShellCommand(_ raw: String) -> String {
        var current = raw
            .replacingOccurrences(of: "\r\n", with: "; ")
            .replacingOccurrences(of: "\n", with: "; ")
            .replacingOccurrences(of: "\r", with: "; ")
        current = normalizeWhitespace(current)

        for _ in 0..<4 {
            let next = current
                .replacingOccurrences(of: #"\\([A-Za-z0-9_./-])"#, with: "$1", options: .regularExpression)
                .replacingOccurrences(of: "''", with: "")
                .replacingOccurrences(of: "\"\"", with: "")
                .replacingOccurrences(of: #"'([^'\s]+)'"#, with: "$1", options: .regularExpression)
                .replacingOccurrences(of: #""([^"\s]+)""#, with: "$1", options: .regularExpression)
            let normalizedNext = normalizeWhitespace(next)
            if normalizedNext == current { break }
            current = normalizedNext
        }
        return current
    }

    private static func matchSensitivePath(_ rawPath: String) -> String? {
        let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let expanded = (trimmed as NSString).expandingTildeInPath
        let canonical = canonicalPath(for: trimmed)

        for candidate in [trimmed.lowercased(), expanded.lowercased(), canonical.lowercased()] where !candidate.isEmpty {
            for entry in sensitivePathPatterns {
                if candidate.contains(entry.needle) {
                    return entry.label
                }
            }
            if matchesRegex(candidate, #"(?:^|/)\.ssh(?:/|$)"#) { return ".ssh" }
            if matchesRegex(candidate, #"(?:^|/)\.aws(?:/|$)"#) { return ".aws" }
            if matchesRegex(candidate, #"(?:^|/)\.gnupg(?:/|$)"#) { return ".gnupg" }
            if matchesRegex(candidate, #"(?:^|/)\.kube(?:/|$)"#) { return ".kube" }
            if matchesRegex(candidate, #"(?:^|/)\.netrc$"#) { return ".netrc" }
            if matchesRegex(candidate, #"(?:^|/)\.(?:zshrc|bashrc|bash_profile|zprofile)$"#) { return "shell profile" }
            if matchesRegex(candidate, #"^/(?:etc|private/etc)(?:/|$)"#) { return "/etc/" }
            if matchesRegex(candidate, #"^/system(?:/|$)"#) { return "/System/" }
            if matchesRegex(candidate, #"^/library(?:/|$)"#) { return "/Library/" }
        }
        return nil
    }

    private static func matchesRegex(_ text: String, _ pattern: String) -> Bool {
        text.range(of: pattern, options: .regularExpression) != nil
    }

    private static func stripLeadingWrappers(from segment: String) -> String {
        var current = normalizeWhitespace(segment)
        for _ in 0..<6 {
            var next = current
            // Strip leading environment variable assignments (KEY=VALUE ...)
            next = next.replacingOccurrences(
                of: #"^(?:[A-Za-z_][A-Za-z0-9_]*=(?:'[^']*'|"[^"]*"|\S*)\s+)+"#,
                with: "",
                options: .regularExpression
            )
            // Strip `env` wrapper with optional flags and KEY=VALUE pairs
            next = next.replacingOccurrences(
                of: #"^(?:/[^\s]+/)?env(?:\s+(?:-[iu0v]|--ignore-environment|-[uSC]\s+\S+|[A-Za-z_][A-Za-z0-9_]*=(?:'[^']*'|"[^"]*"|\S*)))*\s+"#,
                with: "",
                options: [.regularExpression, .caseInsensitive]
            )
            // Strip `command` (-p only, not -v/-V inspection), `nohup`, `time`, `exec`, `nice`
            next = next.replacingOccurrences(
                of: #"^(?:/[^\s]+/)?command(?:\s+-p)*\s+"#,
                with: "",
                options: [.regularExpression, .caseInsensitive]
            )
            next = next.replacingOccurrences(
                of: #"^(?:/[^\s]+/)?(?:nohup|time)(?:\s+-[a-zA-Z]+)*\s+"#,
                with: "",
                options: [.regularExpression, .caseInsensitive]
            )
            next = next.replacingOccurrences(
                of: #"^(?:/[^\s]+/)?exec(?:\s+(?:-[cl]|-a\s+\S+))*\s+"#,
                with: "",
                options: [.regularExpression, .caseInsensitive]
            )
            next = next.replacingOccurrences(
                of: #"^(?:/[^\s]+/)?nice(?:\s+(?:-n\s+\S+|-\d+))?\s+"#,
                with: "",
                options: [.regularExpression, .caseInsensitive]
            )
            // Strip `xargs` with its options
            next = next.replacingOccurrences(
                of: #"^(?:/[^\s]+/)?xargs(?:\s+(?:-[0rtpox]|-[nPLsEdIJ]\s*\S+|--[^\s]+))*\s+"#,
                with: "",
                options: [.regularExpression, .caseInsensitive]
            )
            // Normalize `/bin/rm`, `/usr/bin/sudo`, etc. on the head command token
            next = next.replacingOccurrences(
                of: #"^(?:/[A-Za-z0-9_.-]+)+/([A-Za-z0-9_.-]+)(?=\s|$)"#,
                with: "$1",
                options: .regularExpression
            )
            next = normalizeWhitespace(next)
            if next == current { break }
            current = next
        }
        return current
    }

    private static func splitShellSegments(_ cmd: String) -> [String] {
        var segments: [String] = []
        var current = ""
        var inSingleQuote = false
        var inDoubleQuote = false
        var escaped = false
        let chars = Array(cmd)
        var i = 0

        while i < chars.count {
            let ch = chars[i]
            if escaped {
                current.append(ch)
                escaped = false
                i += 1
                continue
            }
            if ch == "\\" && !inSingleQuote {
                current.append(ch)
                escaped = true
                i += 1
                continue
            }
            if ch == "'" && !inDoubleQuote {
                inSingleQuote.toggle()
                current.append(ch)
                i += 1
                continue
            }
            if ch == "\"" && !inSingleQuote {
                inDoubleQuote.toggle()
                current.append(ch)
                i += 1
                continue
            }
            if !inSingleQuote && !inDoubleQuote {
                if ch == ";" || ch == "|" || ch == "\n" || ch == "\r" {
                    let trimmed = normalizeWhitespace(current)
                    if !trimmed.isEmpty { segments.append(trimmed) }
                    current = ""
                    if ch == "|" && i + 1 < chars.count && chars[i + 1] == "|" {
                        i += 2
                    } else {
                        i += 1
                    }
                    continue
                }
                if ch == "&" && i + 1 < chars.count && chars[i + 1] == "&" {
                    let trimmed = normalizeWhitespace(current)
                    if !trimmed.isEmpty { segments.append(trimmed) }
                    current = ""
                    i += 2
                    continue
                }
            }
            current.append(ch)
            i += 1
        }
        let trimmed = normalizeWhitespace(current)
        if !trimmed.isEmpty { segments.append(trimmed) }
        return segments
    }

    private static func extractNestedShellBody(from segment: String) -> String? {
        let patterns = [
            #"^(?:sh|bash|zsh|dash|ksh)\s+(?:-[A-Za-z]+\s+)*-[A-Za-z]*c\s+(.+)$"#,
            #"^eval\s+(.+)$"#
        ]
        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { continue }
            let nsRange = NSRange(segment.startIndex..<segment.endIndex, in: segment)
            if let match = regex.firstMatch(in: segment, range: nsRange),
               match.numberOfRanges >= 2,
               let range = Range(match.range(at: 1), in: segment) {
                var body = String(segment[range]).trimmingCharacters(in: .whitespacesAndNewlines)
                if (body.hasPrefix("'") && body.hasSuffix("'")) || (body.hasPrefix("\"") && body.hasSuffix("\"")),
                   body.count >= 2 {
                    body = String(body.dropFirst().dropLast())
                }
                return deobfuscateShellCommand(body)
            }
        }
        return nil
    }

    // MARK: - Scoped approval keys

    /// Stable short fingerprint of a command, used as the approval scope when
    /// no concrete target can be read out of it. FNV-1a is enough here: the
    /// value only has to match the same command across launches.
    static func commandFingerprint(_ command: String) -> String {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in command.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x0000_0100_0000_01b3
        }
        return String(hash, radix: 16, uppercase: false)
    }

    /// Builds `base:scope`, where the scope is the concrete target when one can
    /// be read from the command and `hash:<fingerprint>` otherwise.
    ///
    /// A bare category (`bash:rm`) is too coarse for "always allow": approving
    /// one `rm -rf ./build` must not approve every future `rm -rf` for the rest
    /// of the session.
    private static func scopedApprovalKey(base: String, command: String, targets: [String]) -> String {
        let cleaned = targets
            .map { sanitizeScope($0) }
            .filter { !$0.isEmpty }
        if !cleaned.isEmpty && cleaned.count <= 2 {
            return "\(base):\(cleaned.joined(separator: ","))"
        }
        return "\(base):hash:\(commandFingerprint(command))"
    }

    private static func sanitizeScope(_ raw: String) -> String {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        text = text.trimmingCharacters(in: CharacterSet(charactersIn: "\"'`;"))
        text = normalizeWhitespace(text)
        guard text.count > 48 else { return text }
        return String(text.prefix(45)) + "…"
    }

    /// Non-flag tokens of a shell segment, in order, including the binary.
    private static func operands(of segment: String) -> [String] {
        var result: [String] = []
        var current = ""
        var quote: Character?
        func flush() {
            let token = current
            current = ""
            guard !token.isEmpty else { return }
            if token.hasPrefix("-") { return }
            result.append(token)
        }
        for ch in segment {
            if let activeQuote = quote {
                if ch == activeQuote { quote = nil } else { current.append(ch) }
                continue
            }
            if ch == "'" || ch == "\"" {
                quote = ch
                continue
            }
            if ch.isWhitespace {
                flush()
            } else {
                current.append(ch)
            }
        }
        flush()
        return result
    }

    /// Operands after the binary, i.e. the things the command acts on.
    private static func commandTargets(_ segment: String) -> [String] {
        Array(operands(of: segment).dropFirst())
    }

    /// The repository directory a `git -C <dir>` command points at, if any.
    private static func gitRepositoryTarget(_ segment: String) -> [String] {
        let tokens = segment.split(separator: " ").map(String.init)
        guard let idx = tokens.firstIndex(of: "-C"), idx + 1 < tokens.count else { return [] }
        let candidate = tokens[idx + 1].trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
        return candidate.isEmpty || candidate.hasPrefix("-") ? [] : [candidate]
    }

    /// The host of the first URL in a command, used to scope piped remote
    /// scripts. Empty when the command has no URL.
    private static func urlHost(in segment: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: #"https?://([^/\s"'|)]+)"#, options: [.caseInsensitive]) else {
            return []
        }
        let range = NSRange(segment.startIndex..<segment.endIndex, in: segment)
        guard let match = regex.firstMatch(in: segment, range: range),
              match.numberOfRanges >= 2,
              let hostRange = Range(match.range(at: 1), in: segment) else {
            return []
        }
        return [String(segment[hostRange])]
    }

    /// Removes a leading `sudo`/`doas` wrapper (and its options) so the command
    /// it elevates can be graded on its own — `sudo rm -rf ~/x` is a file
    /// deletion first and a privileged call second.
    private static func stripPrivilegePrefix(from segment: String) -> String {
        var current = segment.trimmingCharacters(in: .whitespacesAndNewlines)
        for _ in 0..<3 {
            let next = current.replacingOccurrences(
                of: #"^(?:sudo|doas)(?:\s+(?:-[A-Za-z]+|--[A-Za-z-]+|-[uCpg]\s+\S+))*\s+"#,
                with: "",
                options: [.regularExpression, .caseInsensitive]
            )
            if next == current { break }
            current = next
        }
        return current
    }

    /// Bodies hidden inside `$(...)`, backticks, subshell `(...)` and brace
    /// groups `{ ...; }`.
    ///
    /// A destructive command rarely sits at the start of the line: `echo $(rm
    /// -rf ~/x)` runs `rm` while the segment begins with `echo`. Extracting
    /// these bodies and evaluating each one is what closes that gap.
    static func extractEmbeddedSubcommands(from raw: String) -> [String] {
        var bodies: [String] = []
        let chars = Array(raw)
        var i = 0
        var escaped = false

        func readBalanced(open: Character, close: Character, from start: Int) -> (body: String, next: Int)? {
            var depth = 0
            var j = start
            var innerQuote: Character?
            var innerEscaped = false
            var body = ""
            while j < chars.count {
                let ch = chars[j]
                if innerEscaped {
                    body.append(ch)
                    innerEscaped = false
                    j += 1
                    continue
                }
                if ch == "\\" && innerQuote != "'" {
                    innerEscaped = true
                    body.append(ch)
                    j += 1
                    continue
                }
                if let q = innerQuote {
                    if ch == q { innerQuote = nil }
                    body.append(ch)
                    j += 1
                    continue
                }
                if ch == "'" || ch == "\"" {
                    innerQuote = ch
                    body.append(ch)
                    j += 1
                    continue
                }
                if ch == open {
                    depth += 1
                    if depth == 1 {
                        j += 1
                        continue
                    }
                } else if ch == close {
                    depth -= 1
                    if depth == 0 { return (body, j + 1) }
                }
                body.append(ch)
                j += 1
            }
            return nil
        }

        var inSingleQuote = false
        var inDoubleQuote = false
        while i < chars.count {
            let ch = chars[i]
            if escaped { escaped = false; i += 1; continue }
            if ch == "\\" && !inSingleQuote { escaped = true; i += 1; continue }
            if inSingleQuote {
                if ch == "'" { inSingleQuote = false }
                i += 1
                continue
            }
            if ch == "'" && !inDoubleQuote { inSingleQuote = true; i += 1; continue }
            if ch == "\"" { inDoubleQuote.toggle(); i += 1; continue }

            // `$( ... )` — active both unquoted and inside double quotes `"..."` in POSIX/zsh
            if ch == "$", i + 1 < chars.count, chars[i + 1] == "(" {
                if let result = readBalanced(open: "(", close: ")", from: i + 1) {
                    bodies.append(result.body)
                    i = result.next
                    continue
                }
            }
            // Backtick `...` — active both unquoted and inside double quotes `"..."` in POSIX/zsh
            if ch == "`" {
                var j = i + 1
                var body = ""
                var innerEscaped = false
                var closed = false
                while j < chars.count {
                    let c = chars[j]
                    if innerEscaped { body.append(c); innerEscaped = false; j += 1; continue }
                    if c == "\\" { innerEscaped = true; j += 1; continue }
                    if c == "`" { closed = true; break }
                    body.append(c)
                    j += 1
                }
                if closed {
                    bodies.append(body)
                    i = j + 1
                    continue
                }
            }
            if inDoubleQuote {
                i += 1
                continue
            }
            // Subshell `( ... )` at a command boundary (unquoted only).
            if ch == "(", isCommandBoundary(chars, index: i) {
                if let result = readBalanced(open: "(", close: ")", from: i) {
                    bodies.append(result.body)
                    i = result.next
                    continue
                }
            }
            // Brace group `{ ...; }` — standalone `{` only, so `${VAR}` and
            // brace expansion `{a,b}` are not mistaken for a command list.
            if ch == "{", isCommandBoundary(chars, index: i),
               i + 1 >= chars.count || chars[i + 1].isWhitespace {
                if let result = readBalanced(open: "{", close: "}", from: i) {
                    bodies.append(result.body)
                    i = result.next
                    continue
                }
            }
            i += 1
        }
        return bodies.filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    private static func isCommandBoundary(_ chars: [Character], index: Int) -> Bool {
        var j = index - 1
        while j >= 0, chars[j].isWhitespace { j -= 1 }
        guard j >= 0 else { return true }
        let prev = chars[j]
        return prev == ";" || prev == "&" || prev == "|" || prev == "(" || prev == "{"
    }

    private static func evaluateShellCommand(raw: String, depth: Int) -> Evaluation? {
        let loweredWhole = raw.lowercased()

        // 0. Remote pipe-to-shell (must inspect across pipe boundaries)
        if matchesRegex(
            loweredWhole,
            #"\b(?:curl|wget)\b[^|]*\|\s*(?:(?:sudo|env|command)\s+)*(?:/[^\s|]+/)?(?:sh|bash|zsh|dash|ksh)\b"#
        ) {
            return Evaluation(
                isDestructive: true,
                reason: "Detected remote script piped directly into a shell.",
                approvalKey: scopedApprovalKey(
                    base: "bash:pipe-shell",
                    command: loweredWhole,
                    targets: urlHost(in: loweredWhole)
                )
            )
        }

        // 0b. Embedded subcommands: `echo $(rm -rf x)`, `echo "$(rm -rf x)"`, `` `rm -rf x` ``,
        // `(rm -rf x)`, `{ rm -rf x; }`. Each body is graded as its own command,
        // and compound commands always bind their approval key to the full command fingerprint
        // so approving a benign/narrow first command can never piggyback a second destructive one.
        let embeddedBodies = depth < 4 ? extractEmbeddedSubcommands(from: raw) : []
        let segments = splitShellSegments(raw)
        let candidates = segments.isEmpty ? [raw] : segments
        let isCompound = candidates.count > 1 || !embeddedBodies.isEmpty

        func finalizeHit(_ hit: Evaluation) -> Evaluation {
            guard isCompound else { return hit }
            return Evaluation(
                isDestructive: hit.isDestructive,
                reason: hit.reason,
                approvalKey: "\(hit.approvalKey):compound:\(commandFingerprint(raw))"
            )
        }

        if depth < 4 {
            for body in embeddedBodies {
                let normalizedBody = deobfuscateShellCommand(body)
                if let hit = evaluateShellCommand(raw: normalizedBody, depth: depth + 1) {
                    return finalizeHit(hit)
                }
            }
        }

        for segment in candidates {
            let unwrapped = stripLeadingWrappers(from: segment)
            let cmd = unwrapped.lowercased()
            guard !cmd.isEmpty else { continue }

            // 1. Nested shell execution (`sh -c`, `bash -c`, `zsh -c`, `eval`)
            if let nestedBody = extractNestedShellBody(from: unwrapped) {
                if depth < 4, let nestedHit = evaluateShellCommand(raw: nestedBody, depth: depth + 1) {
                    return nestedHit
                }
                let nestedLower = nestedBody.lowercased()
                if matchesRegex(
                    nestedLower,
                    #"\b(?:rm|shred|srm|unlink|dd|mkfs(?:\.[a-z0-9]+)?|diskutil|fdisk|sudo|su|killall|rmtree|os\.remove|rmsync|fileutils\.rm)\b"#
                ) || matchesRegex(
                    nestedLower,
                    #"\bgit\s+(?:reset\s+--hard|push\s+.*(?:-f\b|--force|--force-with-lease)|clean\s+.*-[a-z]*f)"#
                ) || matchesRegex(
                    nestedBody,
                    #"\b(?:chmod|chown)\s+.*(?:-R|--recursive)\b|\bgit\s+branch\s+.*-D\b"#
                ) {
                    return Evaluation(
                        isDestructive: true,
                        reason: "Detected destructive keyword inside nested shell execution.",
                        approvalKey: scopedApprovalKey(
                            base: "bash:rm",
                            command: cmd,
                            targets: commandTargets(nestedLower)
                        )
                    )
                }
            }

            // 2. Force / recursive deletion, destructive find, and scripted deletion
            if matchesRegex(cmd, #"^rm\s+.*(-[a-z]*[rf][a-z]*|--recursive|--force)\b"#) {
                return finalizeHit(Evaluation(
                    isDestructive: true,
                    reason: "Detected forced or recursive deletion command (rm).",
                    approvalKey: scopedApprovalKey(base: "bash:rm", command: cmd, targets: commandTargets(cmd))
                ))
            }
            if matchesRegex(cmd, #"^(?:shred|srm|unlink)\b"#) {
                return finalizeHit(Evaluation(
                    isDestructive: true,
                    reason: "Detected destructive file removal command.",
                    approvalKey: scopedApprovalKey(base: "bash:rm", command: cmd, targets: commandTargets(cmd))
                ))
            }
            if matchesRegex(cmd, #"^rmdir\s+"#) {
                if cmd.contains("*") || cmd.contains(" /") || cmd.contains("~/") || cmd.contains("~ ") || cmd.contains("..") {
                    return finalizeHit(Evaluation(
                        isDestructive: true,
                        reason: "Detected directory deletion targeting wildcards or critical paths.",
                        approvalKey: scopedApprovalKey(base: "bash:rm", command: cmd, targets: commandTargets(cmd))
                    ))
                }
            }
            if matchesRegex(cmd, #"^find\b.*(?:-delete\b|-exec(?:dir)?\s+(?:/[^\s]+/)?(?:rm|shred|srm|unlink)\b)"#) {
                return finalizeHit(Evaluation(
                    isDestructive: true,
                    reason: "Detected destructive find command.",
                    approvalKey: scopedApprovalKey(base: "bash:rm", command: cmd, targets: commandTargets(cmd))
                ))
            }
            if matchesRegex(cmd, #"^(?:python[0-9.]*|perl|ruby|node)\b.*\s-(?:[a-z]*[ce]|-eval)\b.*(?:rmtree|unlink|rmsync|os\.remove|fileutils\.rm)"#) {
                return finalizeHit(Evaluation(
                    isDestructive: true,
                    reason: "Detected scripted file deletion command.",
                    approvalKey: scopedApprovalKey(base: "bash:rm", command: cmd, targets: [])
                ))
            }

            // 3. Privilege escalation & system-level changes
            // `sudo rm -rf ~/x` preserves a `sudo:` scope prefix so approving an unprivileged
            // deletion can never auto-approve an elevated command.
            if matchesRegex(cmd, #"^(?:sudo|doas)\b"#) {
                let elevated = stripPrivilegePrefix(from: unwrapped)
                if depth < 4, !elevated.isEmpty, elevated != unwrapped,
                   let hit = evaluateShellCommand(raw: deobfuscateShellCommand(elevated), depth: depth + 1) {
                    let elevatedHit = Evaluation(
                        isDestructive: hit.isDestructive,
                        reason: hit.reason,
                        approvalKey: hit.approvalKey.hasPrefix("sudo:") ? hit.approvalKey : "sudo:\(hit.approvalKey)"
                    )
                    return finalizeHit(elevatedHit)
                }
            }
            let systemPatterns: [(pattern: String, reason: String, key: String)] = [
                (#"^sudo\b"#, "Detected privilege escalation command (sudo).", "bash:privileged"),
                (#"^su\b"#, "Detected user-switching command (su).", "bash:privileged"),
                (#"^dscl\b"#, "Detected directory service modification command (dscl).", "bash:privileged"),
                (#"^diskutil\b"#, "Detected disk utility command (diskutil).", "bash:privileged"),
                (#"^mkfs(\.[a-z0-9]+)?\b"#, "Detected filesystem formatting command (mkfs).", "bash:privileged"),
                (#"^dd\b"#, "Detected low-level block write command (dd).", "bash:privileged"),
                (#"^fdisk\b"#, "Detected partition table modification command (fdisk).", "bash:privileged"),
                (#"^(?:shutdown|reboot|halt)\b"#, "Detected system shutdown or reboot command.", "bash:privileged"),
                (#"^nvram\b"#, "Detected NVRAM modification command.", "bash:privileged"),
                (#"^csrutil\b"#, "Detected SIP configuration command (csrutil).", "bash:privileged"),
                (#"^spctl\b"#, "Detected Gatekeeper policy command (spctl).", "bash:privileged"),
                (#"^launchctl\s+(?:unload|remove|bootout)\b"#, "Detected service unload/removal command (launchctl).", "bash:macos-config"),
                (#"^defaults\s+delete\b"#, "Detected system preferences deletion (defaults delete).", "bash:macos-config"),
                (#"^security\s+delete-"#, "Detected keychain deletion command (security delete-).", "bash:macos-config")
            ]
            for entry in systemPatterns {
                if matchesRegex(cmd, entry.pattern) {
                    return finalizeHit(Evaluation(
                        isDestructive: true,
                        reason: entry.reason,
                        approvalKey: scopedApprovalKey(
                            base: entry.key,
                            command: cmd,
                            targets: commandTargets(cmd)
                        )
                    ))
                }
            }

            // 4. Destructive Git operations
            let gitPatterns: [(pattern: String, reason: String)] = [
                (#"^git\s+(?:-[cC]\s+\S+\s+)?reset\s+--hard\b"#, "Detected destructive Git reset (git reset --hard)."),
                (#"^git\s+(?:-[cC]\s+\S+\s+)?push\s+.*(--force-with-lease|--force|-f(?:\s|$))"#, "Detected force push (git push --force)."),
                (#"^git\s+(?:-[cC]\s+\S+\s+)?clean\s+.*(-[a-z]*f[a-z]*|--force)"#, "Detected untracked file purge (git clean -f)."),
                (#"^git\s+(?:-[cC]\s+\S+\s+)?checkout\s+--\s+\."#, "Detected working tree discard (git checkout -- .).")
            ]
            for entry in gitPatterns {
                if matchesRegex(cmd, entry.pattern) {
                    return Evaluation(
                        isDestructive: true,
                        reason: entry.reason,
                        approvalKey: scopedApprovalKey(
                            base: "bash:git-destructive",
                            command: cmd,
                            targets: gitRepositoryTarget(unwrapped)
                        )
                    )
                }
            }
            // Check uppercase `-D` on original-cased command to avoid flagging safe `git branch -d`.
            if matchesRegex(unwrapped, #"(?i)^git\s+(?:-[cC]\s+\S+\s+)?branch\b"#) && matchesRegex(unwrapped, #"\bbranch\s+(?:.*\s)?-D(?:\s|$)"#) {
                return Evaluation(
                    isDestructive: true,
                    reason: "Detected force branch deletion (git branch -D).",
                    approvalKey: scopedApprovalKey(
                        base: "bash:git-destructive",
                        command: cmd,
                        targets: commandTargets(cmd).suffix(1).map { $0 }
                    )
                )
            }

            // 5. Bulk permission or process destruction
            if matchesRegex(unwrapped, #"(?i)^(?:chmod|chown)\s+.*(-[a-z]*[rR][a-z]*|--recursive)"#) {
                return Evaluation(
                    isDestructive: true,
                    reason: "Detected recursive permission or ownership change.",
                    approvalKey: scopedApprovalKey(
                        base: "bash:system-bulk",
                        command: cmd,
                        targets: commandTargets(cmd).suffix(1).map { $0 }
                    )
                )
            }
            if matchesRegex(cmd, #"^(?:killall\b|pkill\s+-9\b|kill\s+-9\b)"#) {
                return Evaluation(
                    isDestructive: true,
                    reason: "Detected bulk or forced process termination.",
                    approvalKey: scopedApprovalKey(
                        base: "bash:system-bulk",
                        command: cmd,
                        targets: Array(commandTargets(cmd).prefix(1))
                    )
                )
            }

            // 6. Redirection overwriting sensitive/system paths
            if unwrapped.contains(">") {
                if let redirectRegex = try? NSRegularExpression(pattern: #"(?:>>?|>\||2>)\s*['"]?([^\s'";&|]+)"#) {
                    let nsRange = NSRange(unwrapped.startIndex..<unwrapped.endIndex, in: unwrapped)
                    for match in redirectRegex.matches(in: unwrapped, range: nsRange) {
                        if match.numberOfRanges >= 2,
                           let targetRange = Range(match.range(at: 1), in: unwrapped) {
                            let targetPath = String(unwrapped[targetRange])
                            if let hit = matchSensitivePath(targetPath) {
                                return Evaluation(
                                    isDestructive: true,
                                    reason: "Detected shell redirection overwriting sensitive path: \(hit)",
                                    approvalKey: scopedApprovalKey(
                                        base: "bash:sensitive-redirect",
                                        command: cmd,
                                        targets: [targetPath]
                                    )
                                )
                            }
                        }
                    }
                }
            }
        }

        return nil
    }
}

// MARK: - Permission Bridge

/// Bridges an agent CLI's own permission prompts (and in-process subagent tool
/// approvals) to the UI.
///
/// The hook is an HTTP POST to this loopback listener. It blocks the tool call
/// until we answer, so the listener holds the request until the person decides
/// (or the timeout gives up and fails closed with `.deny`).
public final class AIPermissionBridge: @unchecked Sendable {

    public static let shared = AIPermissionBridge()

    /// Largest request body the loopback listener will hold.
    static let maximumRequestBytes = 1 << 20

    /// True when the listener is up and a hook can reach it.
    public var isListening: Bool {
        readyCondition.lock()
        defer { readyCondition.unlock() }
        return _isListening
    }

    public var port: UInt16? {
        lock.lock()
        let currentListener = _listener
        lock.unlock()
        return currentListener?.port.map { UInt16($0.rawValue) }
    }

    /// Timeout before an unanswered request automatically fails closed (`.deny`).
    /// Kept slightly under an external 60s HTTP hook ceiling.
    public var requestTimeoutSeconds: TimeInterval {
        get {
            lock.lock()
            defer { lock.unlock() }
            return _requestTimeoutSeconds
        }
        set {
            lock.lock()
            _requestTimeoutSeconds = max(1, newValue)
            lock.unlock()
        }
    }

    /// Raised on a background queue when the agent asks for permission.
    /// The handler must call `resolve(_:decision:)` exactly once.
    public var onRequest: (@Sendable (PendingToolPermissionRequest) -> Void)? {
        get {
            lock.lock()
            defer { lock.unlock() }
            return _onRequest
        }
        set {
            lock.lock()
            _onRequest = newValue
            lock.unlock()
        }
    }

    /// Raised when a pending request times out or is cancelled during `stop()`.
    public var onRequestExpired: (@Sendable (String) -> Void)? {
        get {
            lock.lock()
            defer { lock.unlock() }
            return _onRequestExpired
        }
        set {
            lock.lock()
            _onRequestExpired = newValue
            lock.unlock()
        }
    }

    /// Active execution permission mode used to grade incoming Claude `PermissionRequest` hooks.
    public var executionPermissionMode: AIExecutionPermissionMode {
        get {
            lock.lock()
            defer { lock.unlock() }
            return _executionPermissionMode
        }
        set {
            lock.lock()
            _executionPermissionMode = newValue
            lock.unlock()
        }
    }

    private var _listener: NWListener?
    private var _isListening: Bool = false
    private var _isStopping: Bool = false
    private let queue = DispatchQueue(label: "app.purah.ai.permission-bridge")
    private let lock = NSLock()
    private let readyCondition = NSCondition()
    private var _requestTimeoutSeconds: TimeInterval = 45
    private var _onRequest: (@Sendable (PendingToolPermissionRequest) -> Void)?
    private var _onRequestExpired: (@Sendable (String) -> Void)?
    private var _executionPermissionMode: AIExecutionPermissionMode = .smartAuto
    /// Requests awaiting a human answer, keyed by request id.
    private var waiting: [String: Waiter] = [:]
    /// In-process async approvals awaiting a human answer, keyed by request id.
    private var inProcessWaiting: [String: InProcessWaiter] = [:]
    /// Session-scoped approval keys granted via `.alwaysAllow`.
    private var sessionApprovedKeys: Set<String> = []
    /// Per-launch secret carried by the hook URL.
    private var pathToken: String = ""

    /// The path the CLI's hook must POST to.
    public var permissionPath: String {
        lock.lock()
        defer { lock.unlock() }
        if pathToken.isEmpty { pathToken = LoopbackBridgeToken.make() }
        return "/permission/\(pathToken)"
    }

    /// What the person decided, in the terms the hook speaks.
    public enum Decision: Sendable, Equatable {
        case allow
        /// Allow and persist for the rest of the session.
        case alwaysAllow
        case deny
    }

    private final class Waiter: @unchecked Sendable {
        let connection: LoopbackHTTPConnection
        let suggestions: Data?
        let sessionApprovalKey: String?

        init(connection: LoopbackHTTPConnection, suggestions: Data?, sessionApprovalKey: String?) {
            self.connection = connection
            self.suggestions = suggestions
            self.sessionApprovalKey = sessionApprovalKey
        }
    }

    private final class InProcessWaiter: @unchecked Sendable {
        let continuation: CheckedContinuation<Decision, Never>
        let sessionApprovalKey: String?

        init(continuation: CheckedContinuation<Decision, Never>, sessionApprovalKey: String?) {
            self.continuation = continuation
            self.sessionApprovalKey = sessionApprovalKey
        }
    }

    public init() {}

    // MARK: - Session Approvals

    public func isSessionApproved(_ key: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return sessionApprovedKeys.contains(key)
    }

    public func isPending(_ requestId: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return waiting[requestId] != nil || inProcessWaiting[requestId] != nil
    }

    public func approveForSession(_ key: String) {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        lock.lock()
        sessionApprovedKeys.insert(trimmed)
        lock.unlock()
    }

    public func clearSessionApprovals() {
        lock.lock()
        sessionApprovedKeys.removeAll()
        lock.unlock()
    }

    // MARK: - Lifecycle

    /// Starts the loopback listener on an ephemeral port.
    public func start() {
        lock.lock()
        guard _listener == nil else { lock.unlock(); return }
        _isStopping = false
        let parameters = NWParameters.tcp
        parameters.allowLocalEndpointReuse = true
        parameters.requiredInterfaceType = .loopback

        guard let listener = try? NWListener(using: parameters, on: .any) else {
            lock.unlock()
            return
        }
        self._listener = listener
        lock.unlock()

        readyCondition.lock()
        _isListening = false
        readyCondition.unlock()

        listener.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .ready:
                self.lock.lock()
                let isActive = (self._listener === listener && !self._isStopping)
                self.lock.unlock()

                self.readyCondition.lock()
                self._isListening = isActive
                self.readyCondition.broadcast()
                self.readyCondition.unlock()
            case .failed, .cancelled:
                self.readyCondition.lock()
                self._isListening = false
                self.readyCondition.broadcast()
                self.readyCondition.unlock()
            default:
                break
            }
        }

        listener.newConnectionHandler = { [weak self] connection in
            self?.accept(connection)
        }
        listener.start(queue: queue)
    }

    @discardableResult
    public func waitUntilListening(timeout: TimeInterval = 3) -> Bool {
        guard timeout > 0 else {
            readyCondition.lock()
            let ready = _isListening
            readyCondition.unlock()
            return ready
        }

        let deadline = Date().addingTimeInterval(timeout)
        if Thread.isMainThread {
            while Date() < deadline {
                readyCondition.lock()
                let ready = _isListening
                readyCondition.unlock()
                if ready { return true }
                RunLoop.current.run(mode: .default, before: Date(timeIntervalSinceNow: 0.01))
            }
        } else {
            readyCondition.lock()
            while !_isListening && Date() < deadline {
                if !readyCondition.wait(until: deadline) {
                    break
                }
            }
            let ready = _isListening
            readyCondition.unlock()
            return ready
        }

        readyCondition.lock()
        let ready = _isListening
        readyCondition.unlock()
        return ready
    }

    public func stop() {
        lock.lock()
        _isStopping = true
        let currentListener = _listener
        _listener = nil
        let pendingHTTP = waiting
        waiting.removeAll()
        let pendingInProcess = inProcessWaiting
        inProcessWaiting.removeAll()
        let expiredCallback = _onRequestExpired
        lock.unlock()

        readyCondition.lock()
        _isListening = false
        readyCondition.broadcast()
        readyCondition.unlock()

        currentListener?.cancel()

        // The generated hook scripts point at this port and are regenerated on
        // demand; leaving them in the temp directory only accumulates files.
        AIAssistantService.cleanupTemporaryPermissionArtifacts()

        // Nobody is going to answer these now; fail closed and notify UI.
        for (requestId, waiter) in pendingHTTP {
            Self.respond(to: waiter.connection, decision: .deny, suggestions: nil)
            expiredCallback?(requestId)
        }
        for (requestId, waiter) in pendingInProcess {
            waiter.continuation.resume(returning: .deny)
            expiredCallback?(requestId)
        }
    }

    // MARK: - Answering

    public func resolve(_ requestId: String, decision: Decision) {
        lock.lock()
        let httpWaiter = waiting.removeValue(forKey: requestId)
        let inProcessWaiter = inProcessWaiting.removeValue(forKey: requestId)
        if decision == .alwaysAllow {
            if let key = httpWaiter?.sessionApprovalKey ?? inProcessWaiter?.sessionApprovalKey,
               !key.isEmpty {
                sessionApprovedKeys.insert(key)
            }
        }
        lock.unlock()

        if let httpWaiter {
            Self.respond(to: httpWaiter.connection, decision: decision, suggestions: httpWaiter.suggestions)
        }
        if let inProcessWaiter {
            inProcessWaiter.continuation.resume(returning: decision)
        }
    }

    private func expire(_ requestId: String) {
        lock.lock()
        let httpWaiter = waiting.removeValue(forKey: requestId)
        let inProcessWaiter = inProcessWaiting.removeValue(forKey: requestId)
        let expiredCallback = _onRequestExpired
        lock.unlock()

        guard httpWaiter != nil || inProcessWaiter != nil else { return }

        if let httpWaiter {
            Self.respond(to: httpWaiter.connection, decision: .deny, suggestions: nil)
        }
        if let inProcessWaiter {
            inProcessWaiter.continuation.resume(returning: .deny)
        }
        expiredCallback?(requestId)
    }

    // MARK: - In-Process Approval

    public func requestInProcessApproval(
        toolName: String,
        commandPreview: String,
        context: String? = nil,
        isDestructive: Bool = false,
        sessionApprovalKey: String? = nil,
        sourceLabel: String? = nil
    ) async -> Decision {
        let normalizedKey = sessionApprovalKey?.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveKey = (normalizedKey?.isEmpty == false) ? normalizedKey : nil
        let normalizedSource = sourceLabel?.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveSource = (normalizedSource?.isEmpty == false) ? normalizedSource : nil

        if let effectiveKey, isSessionApproved(effectiveKey) {
            return .allow
        }

        let timeout = requestTimeoutSeconds
        let request = PendingToolPermissionRequest(
            toolName: toolName,
            commandPreview: commandPreview,
            context: context,
            suggestionPayload: nil,
            suggestionsDescription: effectiveKey,
            createdAt: Date(),
            timeoutSeconds: timeout,
            isDestructive: isDestructive,
            sessionApprovalKey: effectiveKey,
            sourceLabel: effectiveSource
        )

        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                lock.lock()
                // A task cancelled before it got here (or during the lock wait)
                // must not register a waiter that only the 45s timeout would
                // release: the caller is already gone and the banner would sit
                // on screen with nothing behind it.
                if _isStopping || Task.isCancelled {
                    lock.unlock()
                    continuation.resume(returning: .deny)
                    return
                }
                guard let handler = _onRequest else {
                    lock.unlock()
                    continuation.resume(returning: .deny)
                    return
                }
                inProcessWaiting[request.id] = InProcessWaiter(
                    continuation: continuation,
                    sessionApprovalKey: effectiveKey
                )
                lock.unlock()

                handler(request)

                queue.asyncAfter(deadline: .now() + timeout) { [weak self] in
                    self?.expire(request.id)
                }
            }
        } onCancel: { [weak self] in
            // Cancellation resumes `.deny` and fires `onRequestExpired`, so the
            // banner closes immediately instead of lingering until timeout.
            self?.expire(request.id)
        }
    }

    // MARK: - Accepting

    private func accept(_ connection: NWConnection) {
        let http = LoopbackHTTPConnection(connection: connection, queue: queue, maximumBodyBytes: Self.maximumRequestBytes)
        http.receive { [weak self] request in
            guard let self, let request else {
                return
            }
            guard request.path == self.permissionPath else {
                DiagnosticLogger.shared.warn("AI", "Permission bridge rejected a request on an unknown path")
                Self.respond(to: http, decision: .deny, suggestions: nil)
                return
            }
            self.handle(body: request.body, http: http)
        }
    }

    private func handle(body: Data, http: LoopbackHTTPConnection) {
        guard body.count <= Self.maximumRequestBytes else {
            Self.respond(to: http, decision: .deny, suggestions: nil)
            return
        }
        guard let object = try? JSONSerialization.jsonObject(with: body) as? [String: Any] else {
            Self.respond(to: http, decision: .deny, suggestions: nil)
            return
        }
        guard object["hook_event_name"] as? String == "PermissionRequest",
              let toolName = object["tool_name"] as? String else {
            Self.respond(to: http, decision: .deny, suggestions: nil)
            return
        }

        let explicitKey = (object["session_approval_key"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        var sessionKey = (explicitKey?.isEmpty == false) ? explicitKey : nil

        let suggestions: Data? = (object["permission_suggestions"]).flatMap {
            try? JSONSerialization.data(withJSONObject: $0)
        }

        var context = Self.context(from: object["tool_input"])
        let isDestructive: Bool
        if let explicitDestructive = object["is_destructive"] as? Bool {
            isDestructive = explicitDestructive
        } else {
            let inputDict = object["tool_input"] as? [String: Any]
            let command = (inputDict?["command"] as? String) ?? (inputDict?["cmd"] as? String)
            let path = (inputDict?["file_path"] as? String)
                ?? (inputDict?["path"] as? String)
                ?? (inputDict?["filePath"] as? String)
            let currentMode = executionPermissionMode
            guard let eval = AIDestructiveActionPolicy.requiresApproval(
                toolName: toolName,
                command: command,
                path: path,
                mode: currentMode
            ) else {
                Self.respond(to: http, decision: .allow, suggestions: nil)
                return
            }
            isDestructive = eval.isDestructive
            context = context ?? eval.reason
            sessionKey = eval.approvalKey
        }

        if let sessionKey, isSessionApproved(sessionKey) {
            Self.respond(to: http, decision: .allow, suggestions: suggestions)
            return
        }

        let timeout = requestTimeoutSeconds

        let request = PendingToolPermissionRequest(
            toolName: toolName,
            commandPreview: Self.preview(tool: toolName, input: object["tool_input"]),
            context: context,
            suggestionPayload: suggestions,
            suggestionsDescription: Self.describe(suggestions: suggestions) ?? sessionKey,
            createdAt: Date(),
            timeoutSeconds: timeout,
            isDestructive: isDestructive,
            sessionApprovalKey: sessionKey
        )

        lock.lock()
        if _isStopping || _listener == nil {
            lock.unlock()
            Self.respond(to: http, decision: .deny, suggestions: nil)
            return
        }
        guard let handler = _onRequest else {
            lock.unlock()
            Self.respond(to: http, decision: .deny, suggestions: nil)
            return
        }
        waiting[request.id] = Waiter(
            connection: http,
            suggestions: suggestions,
            sessionApprovalKey: sessionKey
        )
        lock.unlock()

        handler(request)

        queue.asyncAfter(deadline: .now() + timeout) { [weak self] in
            self?.expire(request.id)
        }
    }

    // MARK: - Payload shaping

    private static func preview(tool: String, input: Any?) -> String {
        guard let dict = input as? [String: Any] else {
            return (input as? String) ?? tool
        }
        for key in ["command", "file_path", "path", "pattern", "url", "prompt"] {
            if let text = dict[key] as? String, !text.isEmpty {
                return text
            }
        }
        for (_, value) in dict.sorted(by: { $0.key < $1.key }) {
            if let text = value as? String, !text.isEmpty {
                return text
            }
        }
        return tool
    }

    private static func context(from input: Any?) -> String? {
        guard let dict = input as? [String: Any] else { return nil }
        if let description = dict["description"] as? String, !description.isEmpty {
            return description
        }
        return nil
    }

    private static func describe(suggestions: Data?) -> String? {
        guard let suggestions,
              let entries = try? JSONSerialization.jsonObject(with: suggestions) as? [[String: Any]] else {
            return nil
        }
        for entry in entries {
            if let directories = entry["directories"] as? [String], let first = directories.first {
                return first
            }
            if let rules = entry["rules"] as? [[String: Any]],
               let content = rules.first?["ruleContent"] as? String {
                return content
            }
            if let mode = entry["mode"] as? String {
                return mode
            }
        }
        return nil
    }

    static func respond(to connection: LoopbackHTTPConnection, decision: Decision, suggestions: Data?) {
        var decisionObject: [String: Any] = [:]
        switch decision {
        case .allow, .alwaysAllow:
            decisionObject["behavior"] = "allow"
        case .deny:
            decisionObject["behavior"] = "deny"
            decisionObject["message"] = "The user declined this action in Purah."
        }

        if decision == .alwaysAllow,
           let suggestions,
           let parsed = try? JSONSerialization.jsonObject(with: suggestions) {
            decisionObject["updatedPermissions"] = parsed
        }

        let payload: [String: Any] = [
            "hookSpecificOutput": [
                "hookEventName": "PermissionRequest",
                "decision": decisionObject
            ]
        ]

        connection.respondJSON(status: 200, jsonObject: payload)
    }
}
