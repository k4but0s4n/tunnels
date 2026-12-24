import Foundation
#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif

/// A project's tunnels that start when a shell enters its folder, and are
/// paused when the last one left. The shell only says where it is (see
/// `ShellHook`); everything is decided here:
///
/// - A file that wasn't approved, or isn't as it was then, starts nothing,
///   and nothing of what it says is read or shown.
/// - It only resumes tunnels that are in the list already and are as the
///   approved file says. It never adds or changes one, sets a variable or
///   runs a command.
/// - Only what it started itself is paused again.
public struct FolderTunnels: Codable, Equatable, Sendable {
    /// A project with a shell in its folder.
    public struct Active: Codable, Equatable, Sendable {
        /// The shells there, by process id.
        public var shells: Set<Int32> = []
        /// The tunnels started for them. Those that ran already aren't here.
        public var started: [UUID] = []
        /// When the last shell left.
        public var emptySince: Date?
        /// The process that pauses them afterwards.
        public var keeper: Int32?
        public init() {}
    }

    public var active: [String: Active] = [:]
    /// The file text the person was told about, by folder, so that it is said
    /// once and not at every visit.
    public var told: [String: Int] = [:]

    public init() {}

    /// How long tunnels stay up after the last shell left: `cd ..` and back
    /// is one login and not two.
    public static let stay: TimeInterval = 30

    // MARK: Entering and leaving

    public enum Entered: Equatable, Sendable {
        /// Nothing to do, or nothing to say again.
        case nothing
        case notApproved
        /// Approved once, and different since.
        case changed
        /// Start these.
        case start([UUID])
    }

    /// A shell is in `directory`, whose file reads `text`. `tunnels`: the list.
    public mutating func enter(_ directory: String, text: String, shell: Int32, approvals: ProjectApprovals, tunnels: [Tunnel],
                               sshHosts: (String) -> (host: String, user: String, port: Int)? = ProjectFile.sshConfigLookup,
                               alive: (Int32) -> Bool) -> Entered {
        leave(shell: shell, except: directory, at: Date(), alive: alive)
        guard ProjectApprovals.same(approvals.approved[directory], text) else {
            let mark = Self.mark(text)
            guard told[directory] != mark else { return .nothing }
            told[directory] = mark
            return approvals.approved[directory] == nil ? .notApproved : .changed
        }
        told[directory] = nil
        guard approvals.startsInFolder(directory, text: text) else { return .nothing }
        var a = active[directory] ?? Active()
        a.shells = a.shells.filter(alive)
        // Left over when the computer or the keeper stopped: it starts anew.
        let over = !(a.keeper.map(alive) ?? false)
        let first = a.shells.isEmpty && (a.started.isEmpty || over)
        a.shells.insert(shell)
        a.emptySince = nil
        // Another shell is there, or was until just now: whatever the person
        // paused since stays paused.
        guard first else { active[directory] = a; return .nothing }
        // One in the list can be from an earlier file, or edited since: then
        // it isn't what was approved, and `tunnels up` is needed first.
        let file = try? ProjectFile.parse(text, directory: directory, sshHosts: sshHosts)
        a.started = tunnels.filter { t in
            t.project == directory && !t.isShare && (t.paused || a.started.contains(t.id)) && file?.describes(t) == true
        }.map(\.id)
        a.keeper = nil
        active[directory] = a
        return a.started.isEmpty ? .nothing : .start(a.started)
    }

    /// The shell went somewhere else, or ended. The projects it was the last
    /// one in, with the tunnels that will be paused.
    @discardableResult
    public mutating func leave(shell: Int32, except: String? = nil, at now: Date, alive: (Int32) -> Bool) -> [(directory: String, tunnels: [UUID])] {
        var out: [(directory: String, tunnels: [UUID])] = []
        for (d, a) in active.sorted(by: { $0.key < $1.key }) where d != except && a.shells.contains(shell) {
            var a = a
            a.shells = a.shells.filter { $0 != shell && alive($0) }
            if a.shells.isEmpty {
                a.emptySince = now
                if !a.started.isEmpty { out.append((d, a.started)) }
            }
            active[d] = a.shells.isEmpty && a.started.isEmpty ? nil : a
        }
        return out
    }

    /// Looked at now and then by the keeper. Tunnels to pause now; nil: go
    /// on. An empty list: there is nothing left to keep.
    public mutating func due(_ directory: String, at now: Date, alive: (Int32) -> Bool) -> [UUID]? {
        guard var a = active[directory] else { return [] }
        a.shells = a.shells.filter(alive)
        guard a.shells.isEmpty else { a.emptySince = nil; active[directory] = a; return nil }
        // Its window was closed: nothing said so.
        guard let since = a.emptySince else { a.emptySince = now; active[directory] = a; return nil }
        let gone = now.timeIntervalSince(since)
        guard gone >= Self.stay || gone < 0 else { active[directory] = a; return nil }
        active[directory] = nil
        return a.started
    }

    /// Tunnels that are still on from before the computer or the service
    /// stopped, with nobody left to pause them. They stay off.
    public mutating func leftOver(alive: (Int32) -> Bool) -> Set<UUID> {
        var out: Set<UUID> = []
        for (d, a) in active where a.shells.filter(alive).isEmpty || !(a.keeper.map(alive) ?? false) {
            out.formUnion(a.started)
            active[d] = nil
        }
        return out
    }

    /// The person started them by hand (`tunnels up`): they aren't paused by
    /// leaving any more.
    public mutating func keep(_ directory: String) {
        active[directory]?.started = []
        if active[directory]?.shells.isEmpty == true { active[directory] = nil }
    }

    /// Enough to see that a text is another one. It decides only whether
    /// something is said again, never what is allowed.
    static func mark(_ s: String) -> Int {
        Int(truncatingIfNeeded: s.utf8.reduce(UInt64(0xcbf2_9ce4_8422_2325)) { ($0 ^ UInt64($1)) &* 0x100_0000_01b3 } >> 1)
    }

    /// A process of this user.
    public static func isAlive(_ pid: Int32) -> Bool { pid > 1 && kill(pid, 0) == 0 }

    // MARK: The file

    public static var file: URL { AppPaths.directory.appendingPathComponent("folders.json") }

    /// An empty file. Its time is that of the last look at a project file, for
    /// the shell to compare.
    public static var looked: URL { AppPaths.directory.appendingPathComponent("folders.looked") }
    public static func look() { try? AppPaths.writePrivate(Data(), to: looked) }

    public static func load(from url: URL = file) -> FolderTunnels {
        guard let d = try? Data(contentsOf: url) else { return FolderTunnels() }
        return (try? JSONDecoder().decode(FolderTunnels.self, from: d)) ?? FolderTunnels()
    }

    /// Reads, changes and writes it, one shell after the other.
    public static func change<T>(at url: URL = file, _ body: (inout FolderTunnels) -> T) throws -> T {
        try AppPaths.makePrivateFolder(url.deletingLastPathComponent())
        let fd = open(url.path + ".lock", O_RDWR | O_CREAT | O_CLOEXEC | O_NOFOLLOW, 0o600)
        if fd >= 0 { flock(fd, LOCK_EX) }
        defer { if fd >= 0 { close(fd) } }
        var all = load(from: url)
        let before = all
        let r = body(&all)
        if all != before { try AppPaths.writePrivate(try JSONEncoder().encode(all), to: url) }
        return r
    }
}

/// The lines a shell runs to say where it is. The person adds them to their
/// own shell file: `eval "$(tunnels hook zsh)"`. They look for a project
/// file with the shell's own tests, and start `tunnels` only when the shell
/// goes into or out of a project, or when its file is newer than the last look.
public enum ShellHook {
    public static let shells = ["zsh", "bash", "fish"]

    public static func file(_ shell: String) -> String {
        switch shell {
        case "bash": return "~/.bashrc"
        case "fish": return "~/.config/fish/config.fish"
        default: return "~/.zshrc"
        }
    }

    /// The line to add.
    public static func line(_ shell: String) -> String { shell == "fish" ? "tunnels hook fish | source" : "eval \"$(tunnels hook \(shell))\"" }

    /// `program`: the whole path of `tunnels`, so that one in a project's
    /// folder never runs instead. `looked`: the file whose time is that of the
    /// last look.
    public static func script(_ shell: String, program: String, looked: String) -> String? {
        let t = shellQuote(program), l = shellQuote(looked)
        switch shell {
        case "zsh":
            return """
            # Tunnels: start a project's tunnels in its folder. For ~/.zshrc:  \(line(shell))
            _tunnels_folder() {
                emulate -L zsh
                local d=$PWD f=
                while [[ $d == /* ]]; do
                    if [[ -f $d/.tunnels.toml ]]; then f=$d/.tunnels.toml; break; fi
                    [[ $d == / ]] && break
                    d=${d:h}
                done
                if [[ $f == "${_tunnels_at-}" ]] && [[ -z $f || ! $f -nt \(l) ]]; then return 0; fi
                _tunnels_at=$f
                [[ -x \(t) ]] && \(t) folder </dev/null
                return 0
            }
            _tunnels_folder_end() { [[ -n ${_tunnels_at-} && -x \(t) ]] && \(t) folder --leave </dev/null >/dev/null 2>&1; return 0 }
            autoload -Uz add-zsh-hook
            add-zsh-hook precmd _tunnels_folder
            add-zsh-hook zshexit _tunnels_folder_end
            """
        case "bash":
            return """
            # Tunnels: start a project's tunnels in its folder. For ~/.bashrc:  \(line(shell))
            _tunnels_folder() {
                local was=$? d=$PWD f=
                while [[ $d == /* ]]; do
                    if [[ -f $d/.tunnels.toml ]]; then f=$d/.tunnels.toml; break; fi
                    d=${d%/*}
                done
                if [[ -z $d && -f /.tunnels.toml ]]; then f=/.tunnels.toml; fi
                if [[ $f == "${_tunnels_at-}" ]] && [[ -z $f || ! $f -nt \(l) ]]; then return $was; fi
                _tunnels_at=$f
                [[ -x \(t) ]] && \(t) folder </dev/null
                return $was
            }
            case "$(declare -p PROMPT_COMMAND 2>/dev/null)" in
                *_tunnels_folder*) ;;
                "declare -a"*) PROMPT_COMMAND=(_tunnels_folder "${PROMPT_COMMAND[@]}") ;;
                *) PROMPT_COMMAND="_tunnels_folder${PROMPT_COMMAND:+;$PROMPT_COMMAND}" ;;
            esac
            """
        case "fish":
            return """
            # Tunnels: start a project's tunnels in its folder. For config.fish:  \(line(shell))
            function _tunnels_folder --on-event fish_prompt
                set -l was $status
                set -l d $PWD
                set -l f ''
                while string match -q '/*' -- $d
                    if test -f $d/.tunnels.toml
                        set f $d/.tunnels.toml
                        break
                    end
                    test $d = /; and break
                    set d (string replace -r '/[^/]*$' '' -- $d)
                    test -z "$d"; and set d /
                end
                if test "$f" = "$_tunnels_at"
                    if test -z "$f"; or not test "$f" -nt \(fish(looked))
                        return $was
                    end
                end
                set -g _tunnels_at $f
                test -x \(fish(program)); and \(fish(program)) folder </dev/null
                return $was
            end
            function _tunnels_folder_end --on-event fish_exit
                test -n "$_tunnels_at"; and test -x \(fish(program)); and \(fish(program)) folder --leave </dev/null >/dev/null 2>&1
            end
            """
        default: return nil
        }
    }

    /// In fish a backslash counts inside single quotes.
    private static func fish(_ s: String) -> String {
        "'" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "'", with: "\\'") + "'"
    }
}

extension Wording {
    private static func folderNames(_ l: [String]) -> String { l.map { SafeText.line($0, limit: 40) }.joined(separator: ", ") }

    public static func folderNotApproved(_ project: String) -> [String] {
        ["\(SafeText.line(project, limit: 60)) has a \(ProjectFile.fileName) you haven't approved.", "Nothing was started. To look at it: tunnels project"]
    }

    public static let folderChanged = ["\(ProjectFile.fileName) changed. Nothing new was started.", "To see what changed: tunnels project"]

    /// "● Staging DB, Redis: starting  (2 logins)"
    public static func folderStarting(_ names: [String], logins: Int) -> String {
        "● \(folderNames(names)): starting" + (logins == 0 ? "" : "  (\(logins) login\(logins == 1 ? "" : "s"))")
    }

    public static func folderLeaving(_ names: [String]) -> String { "‖ \(folderNames(names)): pausing in \(Int(FolderTunnels.stay)) seconds" }
}
