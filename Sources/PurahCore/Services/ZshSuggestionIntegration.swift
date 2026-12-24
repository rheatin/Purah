// Sources/PurahCore/Services/ZshSuggestionIntegration.swift
import Foundation

/// Installs the zsh side of `??`.
///
/// The alias has to exist in the *interactive shell*, which means it has to
/// arrive through one of zsh's startup files. Purah will not edit the person's
/// dotfiles — that is their file, and a merge there is a merge that eventually
/// loses. Instead the shell is launched with `ZDOTDIR` pointing at a managed
/// directory whose files source the real ones first and add the hooks second.
/// Removing the feature is then just not setting the variable.
///
/// `??` is an **alias**, not a function. zsh filename-generates command words:
/// with a two-character file in the working directory, a `??` command expands
/// to that filename and the shell reports "command not found: j1". Alias
/// expansion happens before globbing, so the alias always wins.
public enum ZshSuggestionIntegration {

    public static let fileNameMarker = "# Managed by Purah"

    public static var directory: URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return appSupport.appendingPathComponent("Purah/ShellIntegration/zsh", isDirectory: true)
    }

    /// Writes the managed startup files, replacing them only when their content
    /// changed. Returns the directory to hand to `ZDOTDIR`, or nil if it could
    /// not be written (in which case the shell starts untouched).
    @discardableResult
    public static func installIfNeeded() -> URL? {
        let fm = FileManager.default
        let dir = directory
        do {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        } catch {
            DiagnosticLogger.shared.warn("Terminal", "Could not create shell integration directory: \(error.localizedDescription)")
            return nil
        }

        let files: [(String, String)] = [
            (".zshenv", zshenv),
            (".zprofile", zprofile),
            (".zshrc", zshrc),
            (".zlogin", zlogin),
        ]
        for (name, content) in files {
            let url = dir.appendingPathComponent(name)
            if let existing = try? String(contentsOf: url, encoding: .utf8), existing == content {
                continue
            }
            do {
                try content.write(to: url, atomically: true, encoding: .utf8)
            } catch {
                DiagnosticLogger.shared.warn("Terminal", "Could not write \(name): \(error.localizedDescription)")
                return nil
            }
        }
        return dir
    }

    // MARK: - Startup files

    /// Sourced for every shell, so it must do nothing but hand off to the real
    /// `.zshenv` and put `ZDOTDIR` back so the rest of the managed chain loads.
    public static let zshenv = """
    \(fileNameMarker). Regenerated on launch; edits here are overwritten.
    #
    # The shell is started with ZDOTDIR pointing at this directory so Purah can
    # add `??` without editing your dotfiles. Each file in here sources the real
    # one from PURAH_REAL_ZDOTDIR and then restores ZDOTDIR to this directory.

    __purah_real_zdotdir="${PURAH_REAL_ZDOTDIR:-$HOME}"
    __purah_managed_zdotdir="${ZDOTDIR:-$HOME}"

    if [[ -f "$__purah_real_zdotdir/.zshenv" ]]; then
      ZDOTDIR="$__purah_real_zdotdir"
      source "$__purah_real_zdotdir/.zshenv"
    fi
    export ZDOTDIR="$__purah_managed_zdotdir"
    """

    public static let zprofile = """
    \(fileNameMarker). Regenerated on launch; edits here are overwritten.

    __purah_real_zdotdir="${PURAH_REAL_ZDOTDIR:-$HOME}"
    __purah_managed_zdotdir="${ZDOTDIR:-$HOME}"

    if [[ -f "$__purah_real_zdotdir/.zprofile" ]]; then
      ZDOTDIR="$__purah_real_zdotdir"
      source "$__purah_real_zdotdir/.zprofile"
    fi
    export ZDOTDIR="$__purah_managed_zdotdir"
    """

    public static let zlogin = """
    \(fileNameMarker). Regenerated on launch; edits here are overwritten.

    __purah_real_zdotdir="${PURAH_REAL_ZDOTDIR:-$HOME}"
    __purah_managed_zdotdir="${ZDOTDIR:-$HOME}"

    if [[ -f "$__purah_real_zdotdir/.zlogin" ]]; then
      ZDOTDIR="$__purah_real_zdotdir"
      source "$__purah_real_zdotdir/.zlogin"
    fi
    export ZDOTDIR="$__purah_managed_zdotdir"
    """

    /// The real `.zshrc` first — anything it defines (prompt, aliases, PATH)
    /// must look exactly like a normal shell — then the `??` hooks.
    public static let zshrc = """
    \(fileNameMarker). Regenerated on launch; edits here are overwritten.

    __purah_real_zdotdir="${PURAH_REAL_ZDOTDIR:-$HOME}"
    __purah_managed_zdotdir="${ZDOTDIR:-$HOME}"

    if [[ -f "$__purah_real_zdotdir/.zshrc" ]]; then
      ZDOTDIR="$__purah_real_zdotdir"
      source "$__purah_real_zdotdir/.zshrc"
    fi
    export ZDOTDIR="$__purah_managed_zdotdir"

    # --- `??` natural-language command suggestions -------------------------
    # `?? what you want in your own words` asks Purah for one command and puts
    # it on the input line. Nothing runs until you press Return.
    if [[ -n "$PURAH_AI_PORT" && -n "$PURAH_BRIDGE_TOKEN" ]]; then
      typeset -g __purah_last_status=0
      typeset -g __purah_last_command=""

      # The last few `??` exchanges, one per line: description, command, and the
      # grey explanation. The shell owns this rather than Purah because a
      # suggestion belongs to the terminal it was asked in — a second tab asks
      # its own questions and must not inherit them.
      typeset -ga __purah_turns=()
      typeset -g __purah_turns_max=3

      __purah_history() {
        print -r -- "${(F)__purah_turns}"
      }

      __purah_remember() {
        # Tabs separate the fields on the wire, so none may survive inside one.
        # Everything is clipped: this rides along with every later request.
        local d="$1" c="$2" e="$3"
        d="${d[1,300]}"
        c="${c[1,300]}"
        e="${e[1,300]}"
        __purah_turns+=("${d//$'\\t'/ }"$'\\t'"${c//$'\\t'/ }"$'\\t'"${e//$'\\t'/ }")
        if (( ${#__purah_turns} > __purah_turns_max )); then
          # `(@)` keeps the elements separate; without it the slice collapses
          # into one scalar joined by spaces and the history becomes one turn.
          __purah_turns=("${(@)__purah_turns[-$__purah_turns_max,-1]}")
        fi
      }

      # --- what this machine and this directory are ---------------------------
      # A command can be correct and still be the wrong answer: `rg` is not
      # installed, there is no `src/` here, or this is a Swift package rather
      # than a Node project. All of it is knowable locally in a few
      # milliseconds, and none of it was being said.
      typeset -g __purah_ctx_arch="" __purah_ctx_entries="" __purah_ctx_markers=""
      typeset -g __purah_ctx_git="" __purah_ctx_tools="" __purah_ctx_functions=""
      typeset -g __purah_ctx_recent=""

      __purah_collect() {
        emulate -L zsh
        local -a entries markers tools funcs hist recent
        local item

        __purah_ctx_arch="$(uname -m 2>/dev/null)"

        entries=("${(@f)$(command ls -A 2>/dev/null | head -n 40)}")

        for item in Package.swift package.json pyproject.toml setup.py go.mod \
                    Cargo.toml Makefile CMakeLists.txt Dockerfile docker-compose.yml \
                    .git .gitignore README.md; do
          [[ -e "$item" ]] && markers+=("$item")
        done
        # `(N)` is the null glob qualifier: no project here, no error. It has to
        # be a glob qualifier — `${(N)...}` is parameter expansion, and naming a
        # pattern inside it (`${(N)./*.xcodeproj}`) is a "bad substitution" that
        # the whole collector printed on every `??`.
        local -a xcodeProjects
        xcodeProjects=(*.xcodeproj(N))
        xcodeProjects=("${(@)xcodeProjects[1,2]}")
        for item in $xcodeProjects; do
          markers+=("${item:t}")
        done

        # One hash lookup per name, not a subprocess each.
        for item in rg fd bat eza jq yq gh git docker podman kubectl terraform \
                    make cmake swift node pnpm npm yarn bun deno python3 uv cargo \
                    rustc go ffmpeg magick trash brew; do
          (( $+commands[$item] )) && tools+=("$item")
        done

        funcs=("${(@k)functions}")
        funcs=("${(@)funcs[1,30]}")

        # First word of the commands just run: what the person is working on,
        # without the arguments that could carry a secret.
        hist=("${(@f)$(fc -ln -12 -1 2>/dev/null)}")
        for item in $hist; do
          item="${item##[[:space:]]#}"
          item="${item%%[[:space:]]*}"
          [[ -z "$item" ]] && continue
          [[ "$item" == "??" || "$item" == "???" || "$item" == "__purah_suggest" || "$item" == "__purah_explain" ]] && continue
          recent+=("$item")
        done
        recent=("${(@u)recent}")
        recent=("${(@)recent[1,6]}")

        __purah_ctx_entries="${(F)entries}"
        __purah_ctx_markers="${(F)markers}"
        __purah_ctx_tools="${(F)tools}"
        __purah_ctx_functions="${(F)funcs}"
        __purah_ctx_recent="${(F)recent}"

        # `-sb` gives branch and change list in one call; ignoring untracked
        # files keeps it fast in a large working tree.
        if command -v git >/dev/null 2>&1 && git rev-parse --git-dir >/dev/null 2>&1; then
          __purah_ctx_git="$(command git status -sb --untracked-files=no 2>/dev/null | head -n 12)"
        fi
      }

      # precmd keeps the last exit status and command line for `???`.
      typeset -g __purah_cmd_start=""
      typeset -g __purah_cmd_name=""
      typeset -g __purah_now=0

      # Milliseconds since the epoch, without the 19-digit arithmetic that
      # overflows zsh's 64-bit integers: `EPOCHREALTIME` carries nanosecond
      # digits, and stripping its dot produced a number larger than Int64
      # (the shell printed "number truncated after 19 digits" instead).
      __purah_now_ms() {
        local t="$EPOCHREALTIME"
        if [[ -z "$t" ]]; then
          # The module is loaded by default in an interactive shell, but a
          # shell that starts without it would otherwise fall back to
          # one-second resolution.
          zmodload zsh/datetime 2>/dev/null
          t="$EPOCHREALTIME"
        fi
        if [[ -z "$t" ]]; then
          __purah_now=$(( SECONDS * 1000 ))
          return
        fi
        local sec="${t%%.*}"
        local frac="${t#*.}000"
        frac="${frac[1,3]}"
        __purah_now=$(( sec * 1000 + 10#$frac ))
      }

      # preexec marks the start of a command the person actually ran. Without
      # it every precmd would look like a finished command, including the one
      # that runs before the very first prompt.
      __purah_preexec() {
        __purah_cmd_name="${1%%[[:space:]]*}"
        __purah_now_ms
        __purah_cmd_start="$__purah_now"

        # Tell Purah a command is running, so its pod shows the activity
        # sweep until the matching precmd. Backgrounded like the completion
        # ping: the command must not wait for the loopback round trip.
        if [[ -n "$PURAH_AI_PORT" ]] && command -v curl >/dev/null 2>&1; then
          /usr/bin/curl -sS -m 2 -X POST \\
            -H "Authorization: Bearer $PURAH_BRIDGE_TOKEN" \\
            "http://127.0.0.1:$PURAH_AI_PORT/v1/start" >/dev/null 2>&1 &!
        fi
      }

      __purah_precmd() {
        __purah_last_status=$?
        __purah_last_command="$(fc -ln -1 2>/dev/null)"
        __purah_last_command="${__purah_last_command##[[:space:]]#}"

        # Emit OSC 7 so the terminal tab title stays synced to the live working directory.
        printf '\\e]7;file://%s%s\\a' "${HOST:-localhost}" "${PWD// /%20}"

        # Tell Purah the command is over so its pod can report the result
        # while you are looking at something else. Fire-and-forget: no curl, no
        # listener, no answer must never delay the prompt.
        if [[ -n "$__purah_cmd_start" ]]; then
          __purah_now_ms
          local __purah_ms=$(( __purah_now - __purah_cmd_start ))
          __purah_cmd_start=""
          if command -v curl >/dev/null 2>&1; then
            /usr/bin/curl -sS -m 2 -X POST \\
              -H "Authorization: Bearer $PURAH_BRIDGE_TOKEN" \\
              --data-urlencode "cmd=$__purah_cmd_name" \\
              --data-urlencode "status=$__purah_last_status" \\
              --data-urlencode "ms=$__purah_ms" \\
              "http://127.0.0.1:$PURAH_AI_PORT/v1/done" >/dev/null 2>&1 &!
          fi
          __purah_cmd_name=""
        fi
      }
      autoload -Uz add-zsh-hook 2>/dev/null && add-zsh-hook preexec __purah_preexec
      autoload -Uz add-zsh-hook 2>/dev/null && add-zsh-hook precmd __purah_precmd

      __purah_ask() {
        emulate -L zsh
        local mode="$1"
        shift
        local description="$*"
        local response

        # A local model that reasons first can take 20-30 seconds, which is a
        # long time to stare at a prompt that looks stuck. The banner is
        # replaced by the answer once it arrives.
        print -P "%F{213}%BPurah 正在思考…%b%f"

        __purah_collect

        # `Expect:` suppresses curl's 100-continue wait on larger bodies.
        #
        # `aliases` is what makes the answer usable here rather than merely
        # correct: this shell shadows `find` with `fd`, and their options are
        # not the same. `history` is the last few `??` exchanges, so a follow-up
        # can be a follow-up.
        response=$(/usr/bin/curl -sS -m 120 -H "Expect:" \\
          -H "Authorization: Bearer $PURAH_BRIDGE_TOKEN" \\
          --data-urlencode "mode=$mode" \\
          --data-urlencode "description=$description" \\
          --data-urlencode "cwd=$PWD" \\
          --data-urlencode "last=$__purah_last_command" \\
          --data-urlencode "status=$__purah_last_status" \\
          --data-urlencode "path=$PATH" \\
          --data-urlencode "aliases=$(alias -L 2>/dev/null | head -n 60)" \\
          --data-urlencode "history=$(__purah_history)" \\
          --data-urlencode "arch=$__purah_ctx_arch" \\
          --data-urlencode "entries=$__purah_ctx_entries" \\
          --data-urlencode "markers=$__purah_ctx_markers" \\
          --data-urlencode "git=$__purah_ctx_git" \\
          --data-urlencode "tools=$__purah_ctx_tools" \\
          --data-urlencode "functions=$__purah_ctx_functions" \\
          --data-urlencode "recent=$__purah_ctx_recent" \\
          "http://127.0.0.1:$PURAH_AI_PORT/v1/suggest" 2>&1)

        # Drop the banner line so the answer takes its place.
        printf '\\e[1A\\e[2K\\r'

        if [[ -z "$response" ]]; then
          print -u2 "purah: no answer — is Purah running?"
          return 1
        fi

        local -a lines
        lines=("${(@f)response}")

        if [[ "${lines[1]}" != "#risk="* ]]; then
          if [[ "${lines[1]}" == "#error" ]]; then
            print -u2 "purah: ${lines[2]:-the assistant gave no reason}"
          else
            print -u2 "purah: ${lines[1]:-no answer} — is Purah running?"
          fi
          return 1
        fi

        local risk="${lines[1]#\\#risk=}"
        local command="${lines[2]}"
        local explanation="${lines[3]}"

        if [[ -z "$command" && -z "$explanation" ]]; then
          print -u2 "purah: the answer contained no command"
          return 1
        fi

        if [[ "$risk" == "dangerous" ]]; then
          print -P "%F{red}this one can destroy data — read it before pressing Return%f"
          [[ -n "$explanation" ]] && print -P "%F{red}$explanation%f"
        elif [[ "$risk" == "caution" ]]; then
          print -P "%F{yellow}• $explanation%f"
        elif [[ -n "$explanation" ]]; then
          print -P "%F{240}$explanation%f"
        fi

        # Recorded before the command is put on the line: the grey explanation
        # below is the one thing a later `???` cannot reconstruct, and it is
        # exactly what was offered.
        __purah_remember "$description" "$command" "$explanation"

        if [[ -n "$command" ]]; then
          print -z -- "$command"
        fi
      }

      __purah_suggest() {
        if [[ $# -eq 0 ]]; then
          print -u2 "usage: ?? <describe what you want to do>"
          return 1
        fi
        __purah_ask suggest "$@"
      }

      __purah_explain() {
        __purah_ask explain "$@"
      }

      alias '??'='__purah_suggest'
      alias '???'='__purah_explain'

      # Typing `??` is the mode indicator. Foreground colour and underline: a
      # background block paints the whole cell, fights every theme, and looks
      # like a selection rather than a state. The hint itself lives in the
      # drawer footer, so the input line stays clean.
      #
      # Underline, not italic: zle drops the `italic` attribute on the floor.
      # Probed with zsh 5.9 on xterm-256color — `region_highlight=(0 2 italic)`
      # emits no escape at all, while underline, standout and bold all do. An
      # italic chip was invisible no matter which font the terminal used.
      #
      # Anything already redrawing the line (e.g. add-zle-hook-widget, syntax
      # highlighters, autosuggestions) is composed cleanly rather than replaced.
      # Note: `${widgets[zle-line-pre-redraw]}` returns `"user:<fn>"` (or
      # `"builtin"`), NEVER a bare function name — invoking it directly fails
      # with `command not found: user:azhw:zle-line-pre-redraw` on every key.
      __purah_mode_chip() {
        # Drop our own entry from the previous frame by its exact text; the
        # pattern is quoted so `#` in the colour cannot be read as a glob.
        region_highlight=(${region_highlight:#"0 2 fg=#FF5FA2,bold,underline"})
        region_highlight=(${region_highlight:#"0 3 fg=#FF5FA2,bold,underline"})
        if [[ "$BUFFER" == \\?\\?\\?* ]]; then
          region_highlight+=("0 3 fg=#FF5FA2,bold,underline")
        elif [[ "$BUFFER" == \\?\\?* ]]; then
          region_highlight+=("0 2 fg=#FF5FA2,bold,underline")
        fi
      }

      if autoload -Uz add-zle-hook-widget 2>/dev/null; then
        add-zle-hook-widget line-pre-redraw __purah_mode_chip
      else
        typeset -g __purah_prior_pre_redraw="${widgets[zle-line-pre-redraw]:-}"
        if [[ "$__purah_prior_pre_redraw" == user:* ]]; then
          __purah_prior_pre_redraw="${__purah_prior_pre_redraw#user:}"
        else
          __purah_prior_pre_redraw=""
        fi
        zle-line-pre-redraw() {
          if [[ -n "$__purah_prior_pre_redraw" && "$__purah_prior_pre_redraw" != zle-line-pre-redraw ]] && (( $+functions[$__purah_prior_pre_redraw] )); then
            "$__purah_prior_pre_redraw" "$@"
          fi
          __purah_mode_chip
        }
        zle -N zle-line-pre-redraw
      fi
    fi
    """
}
