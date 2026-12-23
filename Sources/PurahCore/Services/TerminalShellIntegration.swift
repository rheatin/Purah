// Sources/PurahCore/Services/TerminalShellIntegration.swift
import Foundation
import os

/// Supported interactive shells for Purah's managed terminal integration.
public enum TerminalShellKind: String, CaseIterable, Sendable {
    case zsh
    case bash
    case fish

    public static func detect(shellPath: String) -> TerminalShellKind? {
        let name = (shellPath as NSString).lastPathComponent.lowercased()
        switch name {
        case "zsh": return .zsh
        case "bash": return .bash
        case "fish": return .fish
        default: return nil
        }
    }
}

/// Structured command-completion payload reported by Zsh, Bash, or Fish via `/v1/done`.
public struct TerminalCommandCompletion: Equatable, Sendable {
    public let command: String
    public let exitCode: Int32
    public let durationMs: Int

    public var isSuccess: Bool {
        exitCode == 0
    }

    public var formattedDuration: String {
        if durationMs < 1000 {
            return "\(max(durationMs, 0))ms"
        }
        let seconds = Double(durationMs) / 1000.0
        if seconds < 60.0 {
            return String(format: "%.1fs", seconds)
        }
        let mins = Int(seconds) / 60
        let remSec = Int(seconds) % 60
        return "\(mins)m \(remSec)s"
    }

    public init(command: String, exitCode: Int32, durationMs: Int) {
        self.command = command
        self.exitCode = exitCode
        self.durationMs = max(durationMs, 0)
    }

    public static func parse(from form: [String: String]) -> TerminalCommandCompletion {
        let cmd = (form["cmd"] ?? form["command"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let status = Int32(form["status"] ?? "") ?? 0
        let ms = Int(form["ms"] ?? form["duration_ms"] ?? "") ?? 0
        return TerminalCommandCompletion(
            command: cmd.isEmpty ? "command" : cmd,
            exitCode: status,
            durationMs: max(ms, 0)
        )
    }
}

/// Managed Bash shell integration (`--rcfile` wrapper) providing OSC 7 directory
/// reporting, command start/completion hooks with exit status & duration, and `??`/`???`.
public enum BashSuggestionIntegration {
    public static let fileNameMarker = "# Managed by Purah"
    public static let rcFileName = "purah.bashrc"

    public static var directory: URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return appSupport.appendingPathComponent("Purah/ShellIntegration/bash", isDirectory: true)
    }

    @discardableResult
    public static func installIfNeeded(baseDirectory: URL? = nil) -> URL? {
        let fm = FileManager.default
        let dir = baseDirectory ?? directory
        do {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        } catch {
            DiagnosticLogger.shared.warn("Terminal", "Could not create bash integration directory: \(error.localizedDescription)")
            return nil
        }
        let url = dir.appendingPathComponent(rcFileName)
        if let existing = try? String(contentsOf: url, encoding: .utf8), existing == bashrc {
            return url
        }
        do {
            try bashrc.write(to: url, atomically: true, encoding: .utf8)
            return url
        } catch {
            DiagnosticLogger.shared.warn("Terminal", "Could not write \(rcFileName): \(error.localizedDescription)")
            return nil
        }
    }

    public static let bashrc = """
    \(fileNameMarker). Regenerated on launch; edits here are overwritten.
    # Sources user login/interactive bash dotfiles first, then installs Purah hooks.

    if [[ -f "$HOME/.bash_profile" ]]; then
      source "$HOME/.bash_profile"
    elif [[ -f "$HOME/.bash_login" ]]; then
      source "$HOME/.bash_login"
    elif [[ -f "$HOME/.profile" ]]; then
      source "$HOME/.profile"
    fi
    if [[ -f "$HOME/.bashrc" ]]; then
      source "$HOME/.bashrc"
    fi

    __purah_bash_osc7() {
      local host="${HOSTNAME:-localhost}"
      printf '\\e]7;file://%s%s\\a' "$host" "${PWD// /%20}"
    }

    if [[ -n "$PURAH_AI_PORT" && -n "$PURAH_BRIDGE_TOKEN" ]]; then
      __purah_last_status=0
      __purah_last_command=""
      __purah_cmd_start=""
      __purah_cmd_name=""
      __purah_in_prompt=1

      __purah_now_ms() {
        if [[ -n "$EPOCHREALTIME" ]]; then
          local sec="${EPOCHREALTIME%%.*}"
          local frac="${EPOCHREALTIME#*.}000"
          frac="${frac:0:3}"
          printf '%s' "$(( sec * 1000 + 10#$frac ))"
        else
          printf '%s' "$(( SECONDS * 1000 ))"
        fi
      }

      __purah_bash_preexec() {
        [[ "$__purah_in_prompt" == "1" ]] && return
        [[ -n "$__purah_cmd_start" ]] && return
        local raw="$BASH_COMMAND"
        [[ "$raw" == __purah_* ]] && return
        __purah_cmd_name="${raw%%[[:space:]]*}"
        __purah_last_command="$raw"
        __purah_cmd_start="$(__purah_now_ms)"
        if command -v curl >/dev/null 2>&1; then
          (/usr/bin/curl -sS -m 2 -X POST \\
            -H "Authorization: Bearer $PURAH_BRIDGE_TOKEN" \\
            "http://127.0.0.1:$PURAH_AI_PORT/v1/start" >/dev/null 2>&1 &)
        fi
      }

      __purah_bash_precmd() {
        __purah_last_status=$?
        __purah_in_prompt=1
        __purah_bash_osc7
        if [[ -n "$__purah_cmd_start" ]]; then
          local now_ms
          now_ms="$(__purah_now_ms)"
          local elapsed_ms=$(( now_ms - __purah_cmd_start ))
          __purah_cmd_start=""
          if command -v curl >/dev/null 2>&1; then
            (/usr/bin/curl -sS -m 2 -X POST \\
              -H "Authorization: Bearer $PURAH_BRIDGE_TOKEN" \\
              --data-urlencode "cmd=$__purah_cmd_name" \\
              --data-urlencode "status=$__purah_last_status" \\
              --data-urlencode "ms=$elapsed_ms" \\
              "http://127.0.0.1:$PURAH_AI_PORT/v1/done" >/dev/null 2>&1 &)
          fi
          __purah_cmd_name=""
        fi
        __purah_in_prompt=0
      }

      trap '__purah_bash_preexec' DEBUG
      if [[ -n "$PROMPT_COMMAND" ]]; then
        PROMPT_COMMAND="__purah_bash_precmd; $PROMPT_COMMAND"
      else
        PROMPT_COMMAND="__purah_bash_precmd"
      fi

      __purah_ask() {
        local mode="$1"
        shift
        local description="$*"
        local response
        response=$(/usr/bin/curl -sS -m 120 -H "Expect:" \\
          -H "Authorization: Bearer $PURAH_BRIDGE_TOKEN" \\
          --data-urlencode "mode=$mode" \\
          --data-urlencode "description=$description" \\
          --data-urlencode "cwd=$PWD" \\
          --data-urlencode "last=$__purah_last_command" \\
          --data-urlencode "status=$__purah_last_status" \\
          --data-urlencode "path=$PATH" \\
          "http://127.0.0.1:$PURAH_AI_PORT/v1/suggest" 2>&1)
        if [[ -z "$response" ]]; then
          printf 'purah: no answer — is Purah running?\\n' >&2
          return 1
        fi
        local first_line second_line third_line
        {
          IFS= read -r first_line
          IFS= read -r second_line
          IFS= read -r third_line
        } <<< "$response"
        if [[ "$first_line" != "#risk="* ]]; then
          printf 'purah: %s\\n' "${second_line:-$first_line}" >&2
          return 1
        fi
        if [[ -z "$second_line" && -z "$third_line" ]]; then
          printf 'purah: the answer contained no command\\n' >&2
          return 1
        fi
        [[ -n "$third_line" ]] && printf '%s\\n' "$third_line"
        if [[ -n "$second_line" ]]; then
          printf '%s\\n' "$second_line"
          history -s -- "$second_line"
        fi
      }

      __purah_suggest() {
        if [[ $# -eq 0 ]]; then
          printf 'usage: ?? <describe what you want to do>\\n' >&2
          return 1
        fi
        __purah_ask suggest "$@"
      }

      __purah_explain() {
        __purah_ask explain "$@"
      }

      alias '??'='__purah_suggest'
      alias '???'='__purah_explain'
    fi
    """
}

/// Managed Fish shell integration (`-C "source <purah.fish>"`) providing OSC 7
/// directory reporting, `fish_preexec` / `fish_postexec` completion hooks with
/// exit code & `$CMD_DURATION`, and `??`/`???` functions using `commandline -r`.
public enum FishSuggestionIntegration {
    public static let fileNameMarker = "# Managed by Purah"
    public static let scriptFileName = "purah.fish"

    public static var directory: URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return appSupport.appendingPathComponent("Purah/ShellIntegration/fish", isDirectory: true)
    }

    @discardableResult
    public static func installIfNeeded(baseDirectory: URL? = nil) -> URL? {
        let fm = FileManager.default
        let dir = baseDirectory ?? directory
        do {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        } catch {
            DiagnosticLogger.shared.warn("Terminal", "Could not create fish integration directory: \(error.localizedDescription)")
            return nil
        }
        let url = dir.appendingPathComponent(scriptFileName)
        if let existing = try? String(contentsOf: url, encoding: .utf8), existing == fishScript {
            return url
        }
        do {
            try fishScript.write(to: url, atomically: true, encoding: .utf8)
            return url
        } catch {
            DiagnosticLogger.shared.warn("Terminal", "Could not write \(scriptFileName): \(error.localizedDescription)")
            return nil
        }
    }

    public static let fishScript = """
    \(fileNameMarker). Regenerated on launch; edits here are overwritten.

    function __purah_fish_osc7 --on-variable PWD --on-event fish_prompt
        set -l host (hostname 2>/dev/null; or echo localhost)
        set -l encoded (string replace -a ' ' '%20' -- "$PWD")
        printf '\\e]7;file://%s%s\\a' "$host" "$encoded"
    end
    __purah_fish_osc7

    if set -q PURAH_AI_PORT; and set -q PURAH_BRIDGE_TOKEN
        set -g __purah_last_status 0
        set -g __purah_last_command ""
        set -g __purah_cmd_name ""

        function __purah_fish_preexec --on-event fish_preexec
            set -l tokens (string split -n ' ' -- "$argv[1]")
            set -g __purah_cmd_name "$tokens[1]"
            set -g __purah_last_command "$argv[1]"
            if type -q curl
                /usr/bin/curl -sS -m 2 -X POST \\
                    -H "Authorization: Bearer $PURAH_BRIDGE_TOKEN" \\
                    "http://127.0.0.1:$PURAH_AI_PORT/v1/start" >/dev/null 2>&1 &
                disown 2>/dev/null
            end
        end

        function __purah_fish_postexec --on-event fish_postexec
            set -l last_status $status
            set -g __purah_last_status $last_status
            set -l dur_ms 0
            if set -q CMD_DURATION
                set dur_ms $CMD_DURATION
            end
            if test -n "$__purah_cmd_name"; and type -q curl
                /usr/bin/curl -sS -m 2 -X POST \\
                    -H "Authorization: Bearer $PURAH_BRIDGE_TOKEN" \\
                    --data-urlencode "cmd=$__purah_cmd_name" \\
                    --data-urlencode "status=$last_status" \\
                    --data-urlencode "ms=$dur_ms" \\
                    "http://127.0.0.1:$PURAH_AI_PORT/v1/done" >/dev/null 2>&1 &
                disown 2>/dev/null
            end
            set -g __purah_cmd_name ""
        end

        function __purah_fish_ask
            set -l mode $argv[1]
            set -l desc (string join ' ' -- $argv[2..])
            set -l path_joined (string join ':' -- $PATH)
            set -l response (/usr/bin/curl -sS -m 120 -H "Expect:" \\
                -H "Authorization: Bearer $PURAH_BRIDGE_TOKEN" \\
                --data-urlencode "mode=$mode" \\
                --data-urlencode "description=$desc" \\
                --data-urlencode "cwd=$PWD" \\
                --data-urlencode "last=$__purah_last_command" \\
                --data-urlencode "status=$__purah_last_status" \\
                --data-urlencode "path=$path_joined" \\
                "http://127.0.0.1:$PURAH_AI_PORT/v1/suggest" 2>&1)
            set -l lines (string split \\n -- "$response")
            if test (count $lines) -lt 2; or not string match -q '#risk=*' -- "$lines[1]"
                echo "purah: $lines[2]" >&2
                return 1
            end
            set -l cmd_line "$lines[2]"
            set -l exp_line ""
            if test (count $lines) -ge 3
                set exp_line "$lines[3]"
            end
            if test -z "$cmd_line"; and test -z "$exp_line"
                echo "purah: the answer contained no command" >&2
                return 1
            end
            if test -n "$exp_line"
                echo "$exp_line"
            end
            if test -n "$cmd_line"
                commandline -r -- "$cmd_line"
            end
        end

        function ?? --description 'Purah natural-language command suggestion'
            if test (count $argv) -eq 0
                echo 'usage: ?? <describe what you want to do>' >&2
                return 1
            end
            __purah_fish_ask suggest $argv
        end

        function ??? --description 'Purah diagnose the last failed command'
            __purah_fish_ask explain $argv
        end
    end
    """
}

/// Everything needed to give a freshly launched shell (Zsh, Bash, or Fish) the
/// `??` hooks, OSC 7 directory updates, and command start/completion signals.
///
/// One entry point so `TerminalManager` stays a terminal and does not grow a
/// second job: install the managed startup files, make sure the loopback
/// listener is up, and write the variables the shell function reads.
public enum TerminalShellIntegration {

    /// The switch the user flips if they would rather have a bare shell.
    public static let defaultsKey = "purah.isTerminalCommandSuggestEnabled"

    public static var isEnabled: Bool {
        UserDefaults.standard.object(forKey: defaultsKey) as? Bool ?? true
    }

    /// The tail of the terminal as the person sees it. Supplied by the view,
    /// because only it holds the buffer.
    private static let tailSlot = OSAllocatedUnfairLock<(@Sendable () async -> String?)?>(initialState: nil)

    public static var terminalTail: (@Sendable () async -> String?)? {
        get { tailSlot.withLock { $0 } }
        set { tailSlot.withLock { $0 = newValue } }
    }

    private static let completionSlot = OSAllocatedUnfairLock<(@Sendable () -> Void)?>(initialState: nil)

    /// Legacy zero-argument completion hook kept for backward compatibility.
    public static var onCommandCompletion: (@Sendable () -> Void)? {
        get { completionSlot.withLock { $0 } }
        set { completionSlot.withLock { $0 = newValue } }
    }

    private static let completionResultSlot = OSAllocatedUnfairLock<(@Sendable (TerminalCommandCompletion) -> Void)?>(initialState: nil)

    /// Structured completion hook carrying command name, exit code, and duration (ms).
    public static var onCommandCompletionResult: (@Sendable (TerminalCommandCompletion) -> Void)? {
        get { completionResultSlot.withLock { $0 } }
        set { completionResultSlot.withLock { $0 = newValue } }
    }

    /// Called when the shell has started a command (`preexec`).
    private static let startSlot = OSAllocatedUnfairLock<(@Sendable () -> Void)?>(initialState: nil)

    public static var onCommandStarted: (@Sendable () -> Void)? {
        get { startSlot.withLock { $0 } }
        set { startSlot.withLock { $0 = newValue } }
    }

    @MainActor
    public static var onDiagnosticRequested: (@MainActor (_ query: String, _ lastCommand: String?, _ exitStatus: Int?, _ cwd: String?, _ path: String?) -> Void)?

    @MainActor
    public static var onDiagnosticCompleted: (@MainActor (_ query: String, _ lastCommand: String?, _ exitStatus: Int?, _ cwd: String?, _ path: String?, _ result: Result<CommandSuggestion, Error>) -> Void)?

    /// Installs the files and brings the listener up ahead of time.
    public static func prewarm() {
        guard isEnabled else { return }
        let bridge = TerminalSuggestionBridge.shared
        if bridge.onSuggest == nil {
            bridge.onSuggest = { mode, form in
                let query = form["description"] ?? ""
                let cwd = form["cwd"] ?? NSHomeDirectory()
                let lastCommand = form["last"]
                let exitStatus32 = Int32(form["status"] ?? "")
                let exitStatus = exitStatus32.map(Int.init)
                let path = form["path"]
                let history = form["history"]
                let aliases = form["aliases"]
                let environment = ShellEnvironmentSnapshot.parse(form)

                if mode == .explain {
                    await MainActor.run {
                        onDiagnosticRequested?(query, lastCommand, exitStatus, cwd, path)
                    }
                    let recentOutput = await terminalTail?()
                    do {
                        let suggestion = try await CommandSuggestionService.shared.suggest(
                            mode: mode,
                            description: query,
                            workingDirectory: cwd,
                            lastCommand: lastCommand,
                            lastExitStatus: exitStatus32,
                            pathList: path,
                            history: history,
                            aliases: aliases,
                            environment: environment,
                            recentOutput: recentOutput
                        )
                        await MainActor.run {
                            onDiagnosticCompleted?(query, lastCommand, exitStatus, cwd, path, .success(suggestion))
                        }
                        return suggestion
                    } catch {
                        await MainActor.run {
                            onDiagnosticCompleted?(query, lastCommand, exitStatus, cwd, path, .failure(error))
                        }
                        throw error
                    }
                }

                return try await CommandSuggestionService.shared.suggest(
                    mode: mode,
                    description: query,
                    workingDirectory: cwd,
                    lastCommand: lastCommand,
                    lastExitStatus: exitStatus32,
                    pathList: path,
                    history: history,
                    aliases: aliases,
                    environment: environment,
                    recentOutput: nil
                )
            }
        }
        if bridge.onCommandFinished == nil {
            bridge.onCommandFinished = { form in
                let completion = TerminalCommandCompletion.parse(from: form)
                completionResultSlot.withLock { $0 }?(completion)
                completionSlot.withLock { $0 }?()
            }
        }
        if bridge.onCommandStarted == nil {
            bridge.onCommandStarted = {
                startSlot.withLock { $0 }?()
            }
        }
        _ = ZshSuggestionIntegration.installIfNeeded()
        _ = BashSuggestionIntegration.installIfNeeded()
        _ = FishSuggestionIntegration.installIfNeeded()
        _ = bridge.startIfNeeded()
    }

    /// Adds shell-specific integration hooks and bridge variables to a shell's
    /// environment across Zsh, Bash, and Fish.
    ///
    /// - Returns: true when the environment was prepared. False means the shell
    ///   will start exactly as it would without Purah.
    @discardableResult
    public static func prepare(
        environment: inout [String: String],
        shellPath: String,
        baseDirectory: URL? = nil,
        endpointOverride: TerminalSuggestionBridge.Endpoint? = nil
    ) -> Bool {
        guard isEnabled else { return false }
        guard let shellKind = TerminalShellKind.detect(shellPath: shellPath) else { return false }

        let endpoint: TerminalSuggestionBridge.Endpoint
        if let endpointOverride {
            endpoint = endpointOverride
        } else {
            let bridge = TerminalSuggestionBridge.shared
            if bridge.onSuggest == nil {
                prewarm()
            }
            guard let started = bridge.startIfNeeded() else { return false }
            endpoint = started
        }

        switch shellKind {
        case .zsh:
            let managedDirectory: URL?
            if let baseDirectory {
                let zshDir = baseDirectory.appendingPathComponent("zsh", isDirectory: true)
                do {
                    try FileManager.default.createDirectory(at: zshDir, withIntermediateDirectories: true)
                    for (name, content) in [
                        (".zshenv", ZshSuggestionIntegration.zshenv),
                        (".zprofile", ZshSuggestionIntegration.zprofile),
                        (".zshrc", ZshSuggestionIntegration.zshrc),
                        (".zlogin", ZshSuggestionIntegration.zlogin)
                    ] {
                        try content.write(to: zshDir.appendingPathComponent(name), atomically: true, encoding: .utf8)
                    }
                    managedDirectory = zshDir
                } catch {
                    managedDirectory = nil
                }
            } else {
                managedDirectory = ZshSuggestionIntegration.installIfNeeded()
            }
            guard let managedDirectory else { return false }

            let inherited = environment["ZDOTDIR"]
            let realDirectory: String = {
                guard let inherited, !inherited.isEmpty,
                      URL(fileURLWithPath: inherited).standardizedFileURL != managedDirectory.standardizedFileURL
                else { return NSHomeDirectory() }
                return inherited
            }()

            environment["PURAH_REAL_ZDOTDIR"] = realDirectory
            environment["PURAH_MANAGED_ZDOTDIR"] = managedDirectory.path
            environment["ZDOTDIR"] = managedDirectory.path
            environment["PURAH_AI_PORT"] = String(endpoint.port)
            environment["PURAH_BRIDGE_TOKEN"] = endpoint.token
            return true

        case .bash:
            let bashDir = baseDirectory?.appendingPathComponent("bash", isDirectory: true)
            guard let rcFile = BashSuggestionIntegration.installIfNeeded(baseDirectory: bashDir) else {
                return false
            }
            environment["PURAH_BASH_RCFILE"] = rcFile.path
            environment["PURAH_AI_PORT"] = String(endpoint.port)
            environment["PURAH_BRIDGE_TOKEN"] = endpoint.token
            return true

        case .fish:
            let fishDir = baseDirectory?.appendingPathComponent("fish", isDirectory: true)
            guard let scriptFile = FishSuggestionIntegration.installIfNeeded(baseDirectory: fishDir) else {
                return false
            }
            environment["PURAH_FISH_INTEGRATION"] = scriptFile.path
            environment["PURAH_AI_PORT"] = String(endpoint.port)
            environment["PURAH_BRIDGE_TOKEN"] = endpoint.token
            return true
        }
    }

    /// Resolves shell launch arguments and `execName` so Zsh, Bash, and Fish
    /// each load Purah's managed integration without modifying user dotfiles.
    public static func launchConfiguration(
        for shellPath: String,
        environment: [String: String]
    ) -> (args: [String], execName: String) {
        let lastComponent = (shellPath as NSString).lastPathComponent
        switch TerminalShellKind.detect(shellPath: shellPath) {
        case .bash:
            if let rcFile = environment["PURAH_BASH_RCFILE"], !rcFile.isEmpty {
                return (args: ["--rcfile", rcFile, "-i"], execName: lastComponent)
            }
        case .fish:
            if let fishFile = environment["PURAH_FISH_INTEGRATION"], !fishFile.isEmpty {
                let escaped = fishFile.replacingOccurrences(of: "'", with: "\\'")
                return (args: ["-C", "source '\(escaped)'"], execName: "-\(lastComponent)")
            }
        case .zsh, .none:
            break
        }
        return (args: [], execName: "-\(lastComponent)")
    }
}
