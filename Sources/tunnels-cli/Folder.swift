import Foundation
import TunnelsCore
#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif

// `tunnels folder`: a shell went into or out of a project's folder. What may
// happen then is FolderTunnels' to say; this only asks the service for it. It
// never adds a tunnel, asks a question or passes anything on to the shell.

/// "tunnels ● Staging DB: starting", with the lines after it below.
private func say(_ lines: [String]) {
    let env = ProcessInfo.processInfo.environment
    let plain = isatty(1) != 1 || env["NO_COLOR"] != nil || env["TERM"] == "dumb"
    for (i, l) in lines.enumerated() {
        print((i > 0 ? "        " : plain ? "tunnels " : "\u{1B}[1;34mtunnels\u{1B}[0m ") + l)
    }
}

func folderCommand(_ args: [String]) -> Never {
    if args.first == "--keep", args.count == 2 { keepFolder(args[1]) }
    // The shell that started this. It isn't taken from the command line.
    let shell = getppid()
    let alive = FolderTunnels.isAlive
    let path = args.first == "--leave" ? nil : ProjectFile.find(from: FileManager.default.currentDirectoryPath)
    // Before it is read: a file that changes from now on is a newer one.
    if path != nil { FolderTunnels.look() }
    let text = path.flatMap { try? ProjectFile.read($0) }
    let directory = path.map { ($0 as NSString).deletingLastPathComponent }
    var list: [Tunnel] = []
    let result = try? FolderTunnels.change { all -> ([[UUID]], FolderTunnels.Entered) in
        // Read now that no other shell and no keeper changes anything.
        let approvals = ProjectApprovals.load()
        list = loadSaved()
        let left = all.leave(shell: shell, except: directory, at: Date(), alive: alive).map(\.tunnels)
        guard let directory, let text else { return (left, .nothing) }
        return (left, all.enter(directory, text: text, shell: shell, approvals: approvals, tunnels: list, alive: alive))
    }
    guard let (left, entered) = result else { exit(0) }
    for ids in left {
        let names = list.filter { ids.contains($0.id) }.map(\.name)
        if !names.isEmpty { say([Wording.folderLeaving(names)]) }
    }
    guard let directory else { exit(0) }
    switch entered {
    case .nothing: break
    case .notApproved: say(Wording.folderNotApproved((directory as NSString).lastPathComponent))
    case .changed: say(Wording.folderChanged)
    case .start(let ids):
        guard client.isServing else {
            _ = try? FolderTunnels.change { $0.active[directory] = nil }
            say(["\(serviceName) isn't running, so nothing was started."])
            break
        }
        // First who pauses them, then the start.
        guard let keeper = startKeeper(directory) else {
            _ = try? FolderTunnels.change { $0.active[directory] = nil }
            break
        }
        // Gone or another's by now, because the service started again: then
        // nobody would pause them, so they aren't started.
        let kept = try? FolderTunnels.change { all -> Bool in
            guard let a = all.active[directory], a.keeper == nil, a.started == ids else { return false }
            all.active[directory]?.keeper = keeper
            return true
        }
        guard kept == true else { break }
        for id in ids { _ = ask(ControlRequest(command: "resume", name: id.uuidString)) }
        let mine = list.filter { ids.contains($0.id) }
        say([Wording.folderStarting(mine.map(\.name), logins: mine.filter { $0.onDemand == nil }.count)])
    }
    exit(0)
}

/// `tunnels folder --keep FOLDER`, on its own in the background.
private func startKeeper(_ directory: String) -> Int32? {
    let me = Spawn.selfPath
    #if os(Linux)
    var actions = posix_spawn_file_actions_t()
    #else
    var actions: posix_spawn_file_actions_t?
    #endif
    posix_spawn_file_actions_init(&actions)
    defer { posix_spawn_file_actions_destroy(&actions) }
    posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
    posix_spawn_file_actions_addopen(&actions, 1, "/dev/null", O_WRONLY, 0)
    posix_spawn_file_actions_addopen(&actions, 2, "/dev/null", O_WRONLY, 0)
    let words = [me, "folder", "--keep", directory]
    var argv = words.map { strdup($0) } + [nil]
    defer { argv.forEach { free($0) } }
    var pid: pid_t = 0
    return posix_spawn(&pid, me, &actions, nil, &argv, environ) == 0 ? pid : nil
}

/// Pauses a project's tunnels once no shell has been in its folder for a
/// while, also when a window was just closed. It ends with that.
private func keepFolder(_ directory: String) -> Never {
    // Not ended together with the window it was started from.
    setsid()
    signal(SIGHUP, SIG_IGN)
    _ = chdir("/")
    let me = getpid()
    while true {
        sleep(5)
        var mine = true
        let due = try? FolderTunnels.change { all -> [UUID]? in
            // Another one took over, or `tunnels up` made them the person's own.
            guard all.active[directory]?.keeper == me else { mine = false; return [] }
            let ids = all.due(directory, at: Date(), alive: FolderTunnels.isAlive)
            // Before another shell may look: it would see them still on, and
            // not start them again.
            pause(ids ?? [])
            return ids
        }
        guard mine else { exit(0) }
        guard (due ?? nil) != nil else { continue }
        exit(0)
    }
}

private func pause(_ ids: [UUID]) {
    for id in ids where ask(ControlRequest(command: "pause", name: id.uuidString)) == nil {
        var list = loadSaved()
        for i in list.indices where list[i].id == id { list[i].paused = true }
        saveOffline(list)
    }
}
