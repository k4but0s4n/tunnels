import Foundation

/// The small file that makes a server's bash or zsh say where a command
/// starts and ends (OSC 133, as Ghostty, iTerm and VS Code use). It is put on
/// a server only when the person says so, after seeing it; it prints a few
/// invisible bytes around each prompt and does nothing else. fish 4 does this
/// by itself.
public enum ShellMarks {
    public enum Shell: String, CaseIterable, Sendable {
        case bash, zsh
        public var file: String { "~/.config/tunnels/shell.\(rawValue)" }
        public var rc: String { self == .bash ? "~/.bashrc" : "~/.zshrc" }
        /// The one line added at the end of the shell's own file.
        public var line: String { "[ ! -r \(file) ] || . \(file) # Tunnels" }
    }

    public static func script(_ s: Shell) -> String { s == .bash ? bash : zsh }

    static let bash = #"""
    # Added by Tunnels, with your OK: marks where each command starts and ends,
    # so the terminal can jump between them and tell you when one is done.
    # It sends nothing anywhere. To take it out, delete this file and the line
    # in ~/.bashrc that ends in "# Tunnels".
    case $- in *i*) ;; *) return 0 ;; esac
    [ -z "$__tunnels_on" ] || return 0
    [ "${BASH_VERSINFO[0]}" -gt 4 ] || { [ "${BASH_VERSINFO[0]}" -eq 4 ] && [ "${BASH_VERSINFO[1]}" -ge 4 ]; } || return 0
    [ "$TERM" != dumb ] || return 0
    __tunnels_on=1
    __tunnels_ran=
    __tunnels_first() {
      local code=$?
      [ -z "$__tunnels_ran" ] || printf '\033]133;D;%s\007' "$code"
      __tunnels_ran=
      printf '\033]133;A\007'
      return "$code"
    }
    __tunnels_last() {
      local code=$?
      case $PS1 in *'133;B'*) ;; *) PS1=$PS1'\[\033]133;B\007\]' ;; esac
      return "$code"
    }
    PS0=$PS0'\033]133;C\007${__tunnels_on:$((__tunnels_ran=1,0)):0}'
    PROMPT_COMMAND=__tunnels_first${PROMPT_COMMAND:+$'\n'$PROMPT_COMMAND}
    if [ "${#PROMPT_COMMAND[@]}" -gt 1 ]; then PROMPT_COMMAND+=(__tunnels_last)
    else PROMPT_COMMAND=$PROMPT_COMMAND$'\n'__tunnels_last; fi

    """#

    static let zsh = #"""
    # Added by Tunnels, with your OK: marks where each command starts and ends,
    # so the terminal can jump between them and tell you when one is done.
    # It sends nothing anywhere. To take it out, delete this file and the line
    # in ~/.zshrc that ends in "# Tunnels".
    [[ -o interactive && -z "$__tunnels_on" && "$TERM" != dumb ]] || return 0
    __tunnels_on=1
    __tunnels_ran=
    __tunnels_precmd() {
      local code=$?
      [[ -z "$__tunnels_ran" ]] || printf '\033]133;D;%s\007' "$code"
      __tunnels_ran=
      printf '\033]133;A\007'
      [[ "$PS1" == *'133;B'* ]] || PS1="$PS1"$'%{\033]133;B\007%}'
      return $code
    }
    __tunnels_preexec() { __tunnels_ran=1; printf '\033]133;C\007'; }
    autoload -Uz add-zsh-hook
    add-zsh-hook precmd __tunnels_precmd
    add-zsh-hook preexec __tunnels_preexec

    """#

    /// What the server answered.
    public enum Answer: Equatable, Sendable {
        case done(Shell)
        /// Its login shell is another one (fish does this by itself).
        case otherShell
        case failed
    }

    static let marker = "@@tunnels shell "

    /// Only asks which shell the person has there. Changes nothing.
    public static var askCommand: String {
        "s=${SHELL##*/}; case $s in \(Shell.allCases.map(\.rawValue).joined(separator: "|"))) echo \"\(marker)$s\" ;; *) echo '\(marker)other' ;; esac"
    }

    /// The command that adds the file and the line, for a POSIX shell. It is
    /// fixed text: nothing from the server or the person goes in it. The
    /// shell's own file is copied first, once, and only ever gets one line.
    public static var addCommand: String {
        let cases = Shell.allCases.map { s in
            "\(s.rawValue)) rc=\(s.rc); f=\(s.file); l=\(shellQuote(s.line)); t=\(shellQuote(script(s))) ;;"
        }.joined(separator: " ")
        return "umask 077; s=${SHELL##*/}; case $s in \(cases) *) echo '\(marker)other'; exit 0 ;; esac; "
            + "{ mkdir -p ~/.config/tunnels && printf '%s' \"$t\" > \"$f.new\" && mv -f \"$f.new\" \"$f\" && "
            + "{ [ ! -e \"$rc\" ] || [ -e \"$rc.before-tunnels\" ] || cp -p \"$rc\" \"$rc.before-tunnels\"; } && "
            + "{ grep -qxF -- \"$l\" \"$rc\" 2>/dev/null || printf '\\n%s\\n' \"$l\" >> \"$rc\"; }; } "
            + "&& echo \"\(marker)$s\" || echo '\(marker)failed'"
    }

    /// Takes both out again. The rest of the shell's file stays as it is now.
    public static var removeCommand: String {
        let each = Shell.allCases.map { s in
            "rc=\(s.rc); l=\(shellQuote(s.line)); if grep -qxF -- \"$l\" \"$rc\" 2>/dev/null; then "
                + "o=$(grep -vxF -- \"$l\" \"$rc\"; echo x) && printf '%s' \"${o%x}\" > \"$rc\" || ok=; fi; rm -f \(s.file);"
        }.joined(separator: " ")
        return "umask 077; ok=1; \(each) rmdir ~/.config/tunnels 2>/dev/null; [ -n \"$ok\" ] && echo '\(marker)removed' || echo '\(marker)failed'"
    }

    public static func answer(_ output: String) -> Answer {
        for l in output.split(whereSeparator: \.isNewline) where l.hasPrefix(marker) {
            let w = l.dropFirst(marker.count)
            if let s = Shell(rawValue: String(w)) { return .done(s) }
            if w == "other" { return .otherShell }
        }
        return .failed
    }

    public static func removed(_ output: String) -> Bool {
        output.split(whereSeparator: \.isNewline).contains { $0 == marker + "removed" }
    }
}

extension Wording {
    public static func marksAsk(host: String) -> String { "Let \(SafeText.line(host, limit: 60)) say when a command ends?" }
    public static func marksBody(host: String, _ s: ShellMarks.Shell) -> String {
        "Its shell doesn’t say so yet. Tunnels can add a small file and one line to \(s.rc) on \(SafeText.line(host, limit: 60)), over this session’s connection. It marks where each command starts and ends. It sends nothing anywhere."
    }
    public static func marksNote(_ s: ShellMarks.Shell) -> String {
        "Your \(s.rc) is copied first. Right-click the host to take this out again. fish does it by itself."
    }
}
