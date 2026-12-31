import Foundation
import TunnelsCore
#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif

// The `tunnels` command. Talks to the running app (macOS) or tunnelsd
// (Linux) over the control socket; when neither is running, works on the
// saved list so the change applies at the next start.

#if os(Linux)
let serviceName = "tunnelsd"
let startHint = "Start it with: systemctl --user enable --now tunnels"
#else
let serviceName = "Tunnels"
let startHint = "Open the Tunnels app."
#endif

func usage(_ code: Int32 = 2) -> Never {
    print("""
    Usage:
      tunnels list                  Show each tunnel and its state
      tunnels status --json         The same, as JSON
      tunnels pause NAME|@GROUP     Pause a tunnel, or every tunnel in a group
      tunnels resume NAME|@GROUP    Resume a tunnel, or a group
      tunnels reconnect NAME        Reconnect now (within the login limit)
      tunnels pause-all | resume-all
      tunnels add NAME -- ssh ...   New tunnel from an ssh command
      tunnels import [HOST...]      New tunnels from ~/.ssh/config (paused)
      tunnels edit NAME             Edit a tunnel in $EDITOR
      tunnels remove NAME           Delete a tunnel (kept 30 days)
      tunnels removed               Tunnels removed in the last 30 days
      tunnels restore NAME          Put a removed tunnel back, paused
      tunnels group NAME GROUP...   Put a tunnel in a group (--none: no group)
      tunnels on-demand NAME MIN|off Connect only when used; stop after MIN unused
      tunnels networks NAME only|not WIFI[,WIFI…] | any
                                    Run only on, or never on, some Wi-Fi networks
      tunnels wifi                  The Wi-Fi name this computer is on
      tunnels ssh NAME [--tmux|--zellij]
                                    A shell on NAME's server, over its tunnel's login when it's up
      tunnels test NAME             One test login (counts toward the limit)
      tunnels ports NAME            What listens on the server (no login if it's up; --json)
      tunnels forward NAME PORT [LOCAL]  Add a forward to PORT on the server
      tunnels ignore NAME PORT      Stop offering a new port on the server
      tunnels open NAME [PORT]      Open a forward in its app (psql, redis-cli, the browser…)
      tunnels share-check NAME      What the server allows for sharing (no login if it's up)
      tunnels share NAME PORT --url URL | --direct  [--password] [--for 2h]
                                    Share a port here at a public address, via NAME's server
      tunnels share --relay PORT [--password] [--for 2h]
                                    Share a port here through a free public relay (no server needed)
      tunnels requests NAME         Requests that reached a share (webhook inspector)
      tunnels servers               Dev servers listening on this computer
      tunnels run [--] COMMAND      Start this project's tunnels (.tunnels.toml), set
                                    their variables, run COMMAND, then pause them
      tunnels project               Review this project's .tunnels.toml and add its tunnels
      tunnels vpn                   Services on a network behind an OpenVPN firewall (see: tunnels vpn help)
      tunnels up | down             Start or pause this project's tunnels
      tunnels hook SHELL            Lines for your shell (bash, zsh or fish) that start a
                                    project's tunnels in its folder, once you said yes
      tunnels tray                  The menu in the GNOME, KDE or Xfce top bar
      tunnels mcp                   MCP server for AI agents (claude mcp add tunnels -- tunnels mcp)
      tunnels agents [allow|always|deny ID | forget]
                                    AI agents waiting for your answer
      tunnels trust NAME            Check and trust a new server's identity
      tunnels connect pair | status | help
                                    Let another computer use services on this one (Linux)
      tunnels connect invite        Use services of another computer from here (Linux)
      tunnels connect devices       The computers that connect to this one
      tunnels log NAME [-f]         History and ssh output
      tunnels explain NAME [--show] What is wrong with it, from the AI you connected
                                    (--show: only print what would be sent)
      tunnels diagnostics [--names] A report for a bug report (names hidden)
      tunnels watch                 One JSON line per change, for scripts
      tunnels app [NAME]            Open the window (Linux, with the tunnels-app package)
      tunnels ui [--new|--import]   The full-screen interface in a terminal
      tunnels update [--check]      Install the latest version (--check: only look)
      tunnels completion SHELL      Shell completion for bash, zsh or fish
      tunnels --version             Show the version
    NAME is the tunnel's name (any case) or a unique start of it.
    """)
    exit(code)
}

func fail(_ m: String, code: Int32 = 1) -> Never {
    FileHandle.standardError.write(Data((m + "\n").utf8))
    exit(code)
}

func printList(_ list: [TunnelSummary]) {
    if list.isEmpty {
        print("No tunnels yet. Add one with `tunnels add NAME -- ssh -L …` or `tunnels import`.")
        return
    }
    let width = min(max(list.map(\.name.count).max() ?? 0, 4), 30)
    let sections = GroupSections.make(list, group: \.group)
    let grouped = sections.contains { $0.name != nil }
    for (i, section) in sections.enumerated() {
        if grouped {
            if i > 0 { print("") }
            let up = section.items.filter { $0.state == "up" }.count
            print("\(section.name.map { "@" + $0 } ?? "No group")  (\(up) of \(section.items.count) up)")
        }
        let indent = grouped ? "  " : ""
        for s in section.items {
            let name = s.name.padding(toLength: width, withPad: " ", startingAt: 0)
            let pad = String(repeating: " ", count: width)
            print("\(indent)\(name)  \(s.status)")
            print("\(indent)\(pad)  \(s.description)")
            if let m = s.mode { print("\(indent)\(pad)  \(m)") }
            for p in s.newPorts ?? [] {
                print("\(indent)\(pad)  New on the server: \(p.port)" + (p.label.map { " (\($0))" } ?? "")
                      + " · tunnels forward \(shellQuote(s.name)) \(p.port)")
            }
        }
    }
}

func printJSON<T: Encodable>(_ v: T) {
    let e = JSONEncoder()
    e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    if let d = try? e.encode(v) { print(String(decoding: d, as: UTF8.self)) }
}

let client = ControlClient()

/// Sends a request to the service, or nil when it is not running.
func ask(_ req: ControlRequest) -> ControlResponse? {
    do { return try client.send(req) } catch { return nil }
}

/// Prints the answer and exits with its status.
func finish(_ r: ControlResponse) -> Never {
    if let m = r.message {
        if r.ok { print(m) } else { fail(m) }
    }
    exit(r.ok ? 0 : 1)
}

func requireRunning(_ what: String) -> Never {
    fail("\(serviceName) is not running, so \(what) can't happen now. \(startHint)")
}

// MARK: Offline: the saved file

let store = TunnelStore()

func loadSaved() -> [Tunnel] {
    let (list, warning) = store.load()
    if let w = warning { FileHandle.standardError.write(Data((w + "\n").utf8)) }
    return list
}

func saveOffline(_ list: [Tunnel]) {
    do { try store.save(list) } catch { fail("Could not save \(AppPaths.tunnelsFile.path): \(error)") }
}

/// Adds or replaces a tunnel: through the service when it runs, else in the
/// file, with the same checks.
func upsert(_ t: Tunnel, adding: Bool) {
    if let r = ask(ControlRequest(command: adding ? "add" : "update", tunnel: t)) { finish(r) }
    var list = loadSaved()
    let others = list.filter { $0.id != t.id }
    if adding, others.contains(where: { $0.name.lowercased() == t.name.lowercased() }) {
        fail("A tunnel called \"\(t.name)\" already exists. Pick another name.")
    }
    let problems = TunnelValidator.validate(t, others: others, checkSystem: false).filter { !$0.isWarning }
    if !problems.isEmpty { fail(problems.map(\.message).joined(separator: "\n")) }
    if let i = list.firstIndex(where: { $0.id == t.id }) { list[i] = t } else { list.append(t) }
    saveOffline(list)
    print(adding ? "Added \(t.name). It starts when \(serviceName) starts." : "Saved \(t.name).")
    exit(0)
}

func findOffline(_ name: String) -> (Tunnel, [Tunnel]) {
    let list = loadSaved()
    do { return (try TunnelManager.find(name, in: list), list) } catch { fail("\(error)") }
}

/// The tunnel itself, from the service or the file.
func lookup(_ name: String) -> Tunnel {
    if let r = ask(ControlRequest(command: "get", name: name)) {
        guard r.ok, let d = r.details else { fail(r.message ?? "No tunnel is called \"\(name)\".") }
        return d.tunnel
    }
    return findOffline(name).0
}

/// Runs a program on this terminal and waits for it. Returns its exit code.
func runAttached(_ path: String, _ arguments: [String]) -> Int32 {
    let argv = [path] + arguments
    var cargs = argv.map { strdup($0) } + [nil]
    defer { cargs.forEach { free($0) } }
    var pid: pid_t = 0
    guard posix_spawn(&pid, path, nil, nil, &cargs, environ) == 0 else { return -1 }
    var status: Int32 = 0
    while waitpid(pid, &status, 0) == -1 { if errno != EINTR { return -1 } }
    return (status >> 8) & 0xff
}

/// `tunnels share --relay PORT`: a share through a free public relay, for
/// people without a server. Waits for the relay to give the address.
func shareThroughRelay(_ args: [String]) -> Never {
    var words: [String] = []
    var lasts: TimeInterval?, shareName: String?, password: String?
    var i = 0
    while i < args.count {
        let a = args[i]
        func value() -> String { i += 1; guard i < args.count else { fail("\(a) needs a value.", code: 2) }; return args[i] }
        switch a {
        case "--relay": break
        case "--password": password = ShareGate.newPassword()
        case "--for": guard let d = Wording.parseDuration(value()) else { fail("Write the time as 30m, 2h or 1d.", code: 2) }; lasts = d
        case "--as": shareName = value()
        default: words.append(a)
        }
        i += 1
    }
    guard words.count == 1, let localPort = Int(words[0]), (1...65535).contains(localPort) else {
        fail("tunnels share --relay LOCAL-PORT [--password] [--for 2h] [--as NAME]", code: 2)
    }
    let relay = ShareRelay.defaultRelay
    let key: String
    do { key = try ShareRelay.ensureKey() } catch { fail("\(error)") }
    var share = Share.make(relay: relay, localPort: localPort, keyPath: key,
                           stopsAt: lasts.map { Date().addingTimeInterval($0) }, name: shareName)
    share.sharePassword = password
    print("Sharing port \(localPort) through \(relay.name). Traffic to the address passes through their servers. \(relay.note)")
    guard let added = ask(ControlRequest(command: "add", tunnel: share)) else {
        requireRunning("a relay share (the address only exists while it runs)")
    }
    guard added.ok else { finish(added) }
    if HostKeys.knownFingerprints(host: relay.host, port: relay.port).isEmpty {
        print("""

        \(relay.host) is new to this computer, so the share waits until you trust it:
          tunnels trust "\(share.name)"
        Then run: tunnels list   to see the address.
        """)
        exit(0)
    }
    print("Waiting for the address…")
    let deadline = Date().addingTimeInterval(45)
    while Date() < deadline {
        if let r = ask(ControlRequest(command: "status")),
           let s = r.tunnels?.first(where: { $0.id == share.id }) {
            if let u = s.url, relay.url(in: u) != nil {
                print("\nPublic address: \(u)")
                if let pw = password { print("Password: \(pw)   (any user name works)") }
                if let q = Spawn.which("qrencode") { _ = runAttached(q, ["-t", "ANSIUTF8", u]) }
                print("Stop sharing: tunnels remove \"\(share.name)\"")
                exit(0)
            }
            if let p = s.problem, s.state == "failed" { fail(p) }
        }
        usleep(500_000)
    }
    fail("\(relay.name) didn't give an address within 45 seconds. See: tunnels log \"\(share.name)\"")
}

/// Shows what an AI agent asks for and has the person type yes, in a
/// terminal: the command alone, as an agent would run it, isn't an answer.
func confirmAgent(_ id: String) {
    guard isatty(0) == 1, isatty(1) == 1 else { fail("Only you can allow this. Run tunnels agents allow \(id) in a terminal yourself.") }
    guard let r = ask(ControlRequest(command: "agents")) else { requireRunning("an answer") }
    let lines = (r.message ?? "").components(separatedBy: "\n")
    guard id.count >= 6, let i = lines.firstIndex(where: { l in
        let shown = l.prefix(8).lowercased()
        return shown.count == 8 && id.lowercased().hasPrefix(shown.prefix(id.count))
    }) else { fail("That request isn't waiting any more.") }
    print(lines[i...].prefix(2).joined(separator: "\n"))
    // The key is chosen in the form, which this isn't.
    if lines[i].contains(" wants to add the tunnel ") { fail("Open Tunnels to look at the filled-in form and choose the key. To say no: tunnels agents deny \(id)") }
    print("Allow it? Type yes: ", terminator: "")
    fflush(stdout)
    guard readLine()?.trimmingCharacters(in: .whitespaces).lowercased() == "yes" else { print("Not allowed."); exit(1) }
}

/// `tunnels explain NAME`. On a Mac the app asks: it has the Keychain and
/// Apple's model. On Linux this does, with the desktop's keyring.
func explain(_ name: String, show: Bool) -> Never {
    func run(_ show: Bool) -> ControlResponse {
        #if os(macOS)
        var q = ControlRequest(command: "explain", name: name)
        q.show = show
        // A model on this Mac takes its time.
        guard let r = try? ControlClient().send(q, timeout: 200) else { requireRunning("this") }
        return r
        #else
        guard let r = ask(ControlRequest(command: "get", name: name)) else { requireRunning("this") }
        guard let d = r.details else { finish(r) }
        return AIExplain.run(d, tunnels: TunnelStore().load().tunnels, settings: AISettings.load(), engine: AIEngine(secrets: DesktopKeyring()),
                             environment: .current(appVersion: TunnelsVersion.string), show: show)
        #endif
    }
    let color = isatty(1) == 1 && ProcessInfo.processInfo.environment["NO_COLOR"] == nil
    let dim = { (s: String) in color ? "\u{1B}[2m\(s)\u{1B}[0m" : s }
    let first = run(true)
    guard first.ok, let e = first.explained else { finish(first) }
    if show {
        print(e.report + "\n\n" + dim(Wording.AI.commandShow))
        exit(0)
    }
    if let who = e.confirm {
        guard isatty(0) == 1, isatty(1) == 1 else { fail(Wording.AI.commandByHand) }
        print(Wording.AI.sendTitle(who) + "\n\n" + e.report + "\n")
        print(Wording.AI.commandAsk, terminator: "")
        fflush(stdout)
        guard readLine()?.trimmingCharacters(in: .whitespaces).lowercased() == "yes" else { print("Nothing was sent."); exit(1) }
    }
    let r = run(false)
    guard r.ok, let x = r.explained, let a = x.answer else { finish(r) }
    if let u = x.usage { print(dim(u) + "\n") }
    let name = ask(ControlRequest(command: "get", name: name))?.details?.tunnel.name ?? name
    print(Wording.AI.printed(a, name: name, dim: dim, bold: { color ? "\u{1B}[1m\($0)\u{1B}[0m" : $0 }))
    exit(0)
}

/// The project file near this folder, approved by the person (asking once,
/// and again when it changed). Exits when there is none or they say no.
func approvedProject(askIfNeeded: Bool) -> ProjectFile {
    let cwd = FileManager.default.currentDirectoryPath
    guard let path = ProjectFile.find(from: cwd) else {
        fail("No \(ProjectFile.fileName) in this folder or above it. See docs/projects.md for what to put in one.")
    }
    let project: ProjectFile
    do { project = try ProjectFile.load(path) } catch { fail("\(error)") }
    var approvals = ProjectApprovals.load()
    if approvals.isApproved(project) { return project }
    let name = SafeText.line(project.name)
    if let old = approvals.approved[project.directory], let (gone, new) = project.changes(from: old) {
        print("\(name)'s \(ProjectFile.fileName) isn't as it was when you approved it (\(SafeText.line(path))):\n")
        if gone.isEmpty && new.isEmpty { print("  The tunnels are the same. Something else in the file is different.") }
        for line in gone { print("  - " + line) }
        for line in new { print("  + " + line) }
        print("\nAll of it now:\n")
    } else {
        print("\(name) asks for these tunnels (\(SafeText.line(path))):\n")
    }
    for line in project.summary { print("  • " + line) }
    print("\nThey use your own keys. Nothing connects until you say yes; a change to the file asks again.")
    guard askIfNeeded, isatty(0) == 1 else { fail("Not approved yet. Run tunnels project in a terminal to review it.") }
    print("Add them? Type yes: ", terminator: "")
    fflush(stdout)
    guard readLine()?.trimmingCharacters(in: .whitespaces).lowercased() == "yes" else { print("Nothing was added."); exit(1) }
    approvals.approve(project)
    do { try approvals.save() } catch { fail("Could not save \(ProjectApprovals.file.path): \(error)") }
    return project
}

/// The second yes, after the file's own: start them on entering the folder.
func askToStartInFolder(_ project: ProjectFile) {
    guard isatty(0) == 1 else { return }
    if ProjectApprovals.load().startsInFolder(project.directory, text: project.text) {
        print("They start when you enter this folder. The switch for that is in Settings, or answer no here.")
    }
    print("Start them when you enter this folder? Type yes: ", terminator: "")
    fflush(stdout)
    let yes = readLine()?.trimmingCharacters(in: .whitespaces).lowercased() == "yes"
    var approvals = ProjectApprovals.load()
    guard approvals.setStartsInFolder(yes, project.directory, text: project.text) else { fail("The file changed while you were asked. Run tunnels project again.") }
    do { try approvals.save() } catch { fail("Could not save \(ProjectApprovals.file.path): \(error)") }
    guard yes else { print("They don't start by themselves."); return }
    let shell = ((ProcessInfo.processInfo.environment["SHELL"] ?? "") as NSString).lastPathComponent
    let known = ShellHook.shells.contains(shell) ? shell : "zsh"
    print("Your shell needs this line in \(ShellHook.file(known)), if it isn't there yet:\n  \(ShellHook.line(known))")
}

/// Adds or updates the project's tunnels in the running service. Returns
/// them, and the ids that were paused before.
func syncProject(_ project: ProjectFile, resume: Bool) -> ([Tunnel], Set<UUID>) {
    let saved = loadSaved()
    var tunnels = project.tunnels(existing: saved) { ProjectFile.defaultKey(for: $0) }
    let wasPaused = Set(tunnels.filter(\.paused).map(\.id))
    for i in tunnels.indices {
        if resume { tunnels[i].paused = false }
        let exists = saved.contains { $0.id == tunnels[i].id }
        guard let r = ask(ControlRequest(command: exists ? "update" : "add", tunnel: tunnels[i])) else {
            requireRunning("project tunnels")
        }
        if !r.ok { fail("\(tunnels[i].name): \(r.message ?? "couldn't be saved.")") }
    }
    var approvals = ProjectApprovals.load()
    approvals.lastUsed[project.directory] = Date()
    try? approvals.save()
    return (tunnels, wasPaused)
}

/// `tunnels run [--] COMMAND…`: the project's tunnels up, their variables
/// set, then the command; the tunnels it started are paused again after.
func runInProject(_ args: [String]) -> Never {
    var command = args
    if command.first == "--" { command.removeFirst() }
    let project = approvedProject(askIfNeeded: true)
    let (tunnels, wasPaused) = syncProject(project, resume: true)
    let ids = Set(tunnels.map(\.id))
    print("Starting \(tunnels.count) tunnel\(tunnels.count == 1 ? "" : "s") for \(project.name)…")
    let deadline = Date().addingTimeInterval(30)
    var last: [TunnelSummary] = []
    while Date() < deadline {
        last = ask(ControlRequest(command: "status"))?.tunnels?.filter { ids.contains($0.id) } ?? []
        if last.count == ids.count && last.allSatisfy({ $0.state == "up" }) { break }
        if let bad = last.first(where: { $0.state == "failed" }) {
            fail("\(bad.name): \(bad.problem ?? bad.status)\(bad.problem?.contains("identity") == true ? "\nTrust it with: tunnels trust \"\(bad.name)\"" : "")")
        }
        usleep(300_000)
    }
    for s in last where s.state != "up" { print("  \(s.name): \(s.status)") }
    let env = project.environment
    if command.isEmpty {
        for k in env.keys.sorted() { print("export \(k)=\(shellQuote(env[k]!))") }
        exit(0)
    }
    for (k, v) in env { setenv(k, v, 1) }
    guard let exe = Spawn.which(command[0]) else { fail("\(command[0]): command not found.") }
    let code = runAttached(exe, Array(command.dropFirst()))
    for id in wasPaused { _ = ask(ControlRequest(command: "pause", name: id.uuidString)) }
    exit(code < 0 ? 127 : code)
}

// MARK: Commands

var args = Array(CommandLine.arguments.dropFirst())
guard let cmd = args.first else {
    if isatty(1) == 1 && isatty(0) == 1 { runUI(select: nil) }
    usage()
}
args.removeFirst()

/// The words after the command, as one name ("tunnels pause Cloud web").
func nameArg(_ words: [String] = args) -> String {
    let n = words.joined(separator: " ").trimmingCharacters(in: .whitespaces)
    if n.isEmpty { usage() }
    return n
}

switch cmd {
case "-h", "--help", "help":
    usage(0)

case "-v", "--version", "version":
    print("tunnels \(TunnelsVersion.string)")
    exit(0)

case "list", "ls", "status":
    let json = args.contains("--json")
    if let r = ask(ControlRequest(command: "status")), let list = r.tunnels {
        if json { printJSON(list); exit(0) }
        printList(list)
        if let v = r.update { print("\nTunnels \(v) is available (you have \(TunnelsVersion.string)). Run: tunnels update") }
        exit(0)
    }
    let saved = loadSaved()
    var list = saved.map {
        TunnelSummary(id: $0.id, name: $0.name, paused: $0.paused,
                      status: $0.paused ? "Paused" : "Will start with \(serviceName)", description: Wording.describe($0),
                      state: $0.paused ? "paused" : "stopped", route: Wording.route($0), kind: Wording.kind($0), group: $0.group)
    }
    for i in list.indices { list[i].mode = saved.first { $0.id == list[i].id }.flatMap { Wording.modeLine($0) } }
    if json { printJSON(list); exit(0) }
    print("(\(serviceName) is not running; showing the saved list.)")
    printList(list)
    exit(0)

case "watch":
    do {
        try client.watch { r in
            if let d = try? JSONEncoder().encode(r) { print(String(decoding: d, as: UTF8.self)); fflush(stdout) }
            return true
        }
        fail("\(serviceName) stopped.")
    } catch {
        fail("\(serviceName) is not running. \(startHint)")
    }

case "pause", "resume":
    let name = nameArg()
    if let r = ask(ControlRequest(command: cmd, name: name)) { finish(r) }
    if name.hasPrefix("@") {
        var list = loadSaved()
        let g: String
        do { g = try TunnelManager.findGroup(name, in: list) } catch { fail("\(error)") }
        for i in list.indices where list[i].isIn(group: g) { list[i].paused = (cmd == "pause") }
        saveOffline(list)
        print(cmd == "pause" ? "\(g) will stay paused when \(serviceName) starts." : "\(g) will start when \(serviceName) starts.")
        exit(0)
    }
    var (t, list) = findOffline(name)
    t.paused = (cmd == "pause")
    if let i = list.firstIndex(where: { $0.id == t.id }) { list[i] = t }
    saveOffline(list)
    print(cmd == "pause" ? "\(t.name) will stay paused when \(serviceName) starts." : "\(t.name) will start when \(serviceName) starts.")
    exit(0)

case "pause-all", "resume-all":
    if let r = ask(ControlRequest(command: cmd)) { finish(r) }
    var list = loadSaved()
    for i in list.indices { list[i].paused = (cmd == "pause-all") }
    saveOffline(list)
    print(cmd == "pause-all" ? "Every tunnel will stay paused." : "Every tunnel will start when \(serviceName) starts.")
    exit(0)

case "ports":
    // tunnels ports NAME [--json]
    let json = args.contains("--json")
    let name = nameArg(args.filter { $0 != "--json" })
    if !json { print("Asking the server what listens on it (over the tunnel if it's up, else one login within the limit of 3 in 10 minutes)…") }
    guard let r = ask(ControlRequest(command: "ports", name: name)) else { requireRunning("a listing") }
    guard r.ok, let listing = r.serverPorts else { fail(r.message ?? "The server didn't answer.") }
    if json { printJSON(listing); exit(0) }
    let t = lookup(name)
    print(r.message ?? "")
    if listing.ports.isEmpty { exit(0) }
    print("")
    let rows = listing.ports.map { p -> [String] in
        let reach = ServerPorts.existingForward(in: t, to: p.port).map { "localhost:\($0.listenPort)" } ?? ""
        return [String(p.port), p.localOnly ? "server only" : "open", p.label ?? "", reach]
    }
    let head = ["PORT", "LISTENS", "WHAT", "FORWARDED HERE"]
    let widths = (0..<head.count).map { i in ([head[i]] + rows.map { $0[i] }).map(\.count).max() ?? 0 }
    for row in [head] + rows {
        print(row.enumerated().map { i, x in i == row.count - 1 ? x : x.padding(toLength: widths[i], withPad: " ", startingAt: 0) }.joined(separator: "  "))
    }
    if let first = listing.ports.first(where: { ServerPorts.existingForward(in: t, to: $0.port) == nil }) {
        print("\nForward one: tunnels forward \(t.name) \(first.port)")
    }
    exit(0)

case "forward":
    // tunnels forward NAME PORT [LOCAL]
    var words = args
    var numbers: [Int] = []
    while let last = words.last, let n = Int(last), numbers.count < 2 { numbers.insert(n, at: 0); words.removeLast() }
    guard let remote = numbers.first, !words.isEmpty else { fail("tunnels forward NAME PORT [LOCAL-PORT]", code: 2) }
    let local = numbers.count > 1 ? numbers[1] : nil
    let name = nameArg(words)
    if let r = ask(ControlRequest(command: "forward", name: name, port: remote, localPort: local)) { finish(r) }
    let (t, list) = findOffline(name)
    if let f = ServerPorts.existingForward(in: t, to: remote) { print("\(t.name) already reaches port \(remote) on localhost:\(f.listenPort)."); exit(0) }
    let taken = Set(list.flatMap { $0.forwards.filter { $0.kind != .remote }.map(\.listenPort) })
    let port = local ?? ServerPorts.suggestedLocalPort(for: remote, taken: taken)
    upsert(ServerPorts.adding(remote, local: port, to: t), adding: false)

case "ignore":
    // tunnels ignore NAME PORT: a new port on the server, never offered again.
    guard args.count >= 2, let port = Int(args.last!) else { fail("tunnels ignore NAME PORT", code: 2) }
    let name = nameArg(Array(args.dropLast()))
    guard let r = ask(ControlRequest(command: "ignore-port", name: name, port: port)) else { requireRunning("new ports") }
    finish(r)

case "open":
    // tunnels open NAME [PORT]: the forward in the app that fits it.
    var words = args
    var port: Int?
    if words.count >= 2, let n = Int(words.last!) { port = n; words.removeLast() }
    let t = lookup(nameArg(words))
    let local = t.forwards.filter { $0.kind == .local }
    let picked: Forward? = port.map { p in local.first { $0.listenPort == p || $0.targetPort == p } } ?? local.first
    guard let f = picked else {
        fail(port.map { "\(t.name) has no forward on port \($0)." } ?? "\(t.name) has no forward to open.")
    }
    let app = OpenWith.app(for: f, settings: .load())
    if let c = OpenWith.command(for: f, app: app) {
        // Run it right here, in this terminal.
        print(c)
        let words = c.split(separator: " ").map(String.init)
        var argv = words.map { strdup($0) } + [nil]
        execvp(words[0], &argv)
        fail("Couldn't run \(words[0]): is it installed?")
    }
    if app == .copyAddress { print(OpenWith.address(for: f)); exit(0) }
    guard let url = OpenWith.url(for: f, app: app) else { print(OpenWith.address(for: f)); exit(0) }
    #if os(macOS)
    var openArgs = [url.absoluteString]
    if app == .tablePlus { openArgs = ["-a", "TablePlus"] + openArgs }
    if app == .postico { openArgs = ["-a", "Postico 2"] + openArgs }
    let opener = "/usr/bin/open"
    #else
    let openArgs = [url.absoluteString]
    let opener = "/usr/bin/xdg-open"
    #endif
    print("Opening \(url.absoluteString)")
    guard let r = Spawn.run(opener, openArgs), r.status == 0 else { fail("Couldn't open \(url.absoluteString).") }
    exit(0)

case "share-check":
    let name = nameArg()
    print("Checking what the server allows for sharing (over the tunnel if it's up, else one login within the limit of 3 in 10 minutes)…")
    guard let r = ask(ControlRequest(command: "share-check", name: name)) else { requireRunning("a check") }
    guard r.ok, let c = r.shareCheck else { fail(r.message ?? "The server didn't answer.") }
    print(r.message ?? "")
    let port = Share.suggestedServerPort(used: Set(c.usedPorts))
    for mode in Share.Mode.allCases {
        let problems = Share.problems(c, mode: mode, serverPort: port)
        print("\n" + (mode == .proxy ? "Through a web server (HTTPS): " : "Directly (HTTP): ") + (problems.isEmpty ? "ready." : ""))
        for p in problems { print("  - " + p) }
    }
    print("\nFree port on the server for a share: \(port)")
    exit(0)

case "share" where args.contains("--relay"):
    // tunnels share --relay LOCAL-PORT [--for 2h] [--as NAME]
    shareThroughRelay(args)

case "share":
    // tunnels share NAME LOCAL-PORT (--url https://share.example.net | --direct) [--server-port N] [--for 2h] [--as NAME]
    var words: [String] = []
    var url: String?, direct = false, serverPort: Int?, lasts: TimeInterval?, shareName: String?, password: String?
    var i = 0
    while i < args.count {
        let a = args[i]
        func value() -> String { i += 1; guard i < args.count else { fail("\(a) needs a value.", code: 2) }; return args[i] }
        switch a {
        case "--url": url = value()
        case "--direct": direct = true
        case "--server-port": guard let n = Int(value()) else { fail("--server-port needs a number.", code: 2) }; serverPort = n
        case "--for": guard let d = Wording.parseDuration(value()) else { fail("Write the time as 30m, 2h or 1d.", code: 2) }; lasts = d
        case "--as": shareName = value()
        case "--password": password = ShareGate.newPassword()
        default: words.append(a)
        }
        i += 1
    }
    guard let last = words.last, let localPort = Int(last), words.count >= 2 else {
        fail("tunnels share NAME LOCAL-PORT --url https://share.example.net   (or --direct)", code: 2)
    }
    if url == nil && !direct { fail("Say where people open it: --url https://share.example.net (a domain your web server answers), or --direct for http://server:port.", code: 2) }
    let base = lookup(nameArg(Array(words.dropLast())))
    var used: Set<Int> = []
    if let r = ask(ControlRequest(command: "share-check", name: base.id.uuidString)) {
        print("Checked the server first (one login).")
        if let c = r.shareCheck {
            used = Set(c.usedPorts)
            let port = serverPort ?? Share.suggestedServerPort(used: used)
            let problems = Share.problems(c, mode: direct ? .direct : .proxy, serverPort: port)
            if !problems.isEmpty { fail(problems.joined(separator: "\n")) }
        } else if let m = r.message { print(m) }
    }
    let port = serverPort ?? Share.suggestedServerPort(used: used)
    let publicURL = url.map(Share.normalizedURL) ?? Share.directURL(host: base.host, serverPort: port)
    var share = Share.make(from: base, localPort: localPort, serverPort: port, mode: direct ? .direct : .proxy,
                           publicURL: publicURL, stopsAt: lasts.map { Date().addingTimeInterval($0) }, name: shareName)
    share.sharePassword = password
    if !direct, let domain = Share.domain(of: publicURL) {
        print("\nOn \(base.host), add this to Caddy's settings (/etc/caddy/Caddyfile), then reload Caddy:\n")
        print(Share.caddySnippet(domain: domain, serverPort: port))
        print("\nand point \(domain) at the server in your DNS. nginx works too: see docs/sharing.md.")
    }
    print("\nPublic address: \(publicURL)")
    if let q = Spawn.which("qrencode") { _ = runAttached(q, ["-t", "ANSIUTF8", publicURL]) }
    if let pw = password { print("Password: \(pw)   (any user name works)") }
    upsert(share, adding: true)

case "ssh", "shell":
    let name = nameArg(args.filter { !$0.hasPrefix("--") })
    let reattach = args.contains("--tmux") ? "tmux" : args.contains("--zellij") ? "zellij" : "off"
    guard let r = ask(ControlRequest(command: "terminal", name: name, reattach: reattach)) else { requireRunning("a shell") }
    guard r.ok, let sshArgs = r.arguments else { fail(r.message ?? "Couldn't open a shell.") }
    if let m = r.message { FileHandle.standardError.write(Data("\(m)\n".utf8)) }
    // Become ssh, so the terminal, signals and exit code are its own.
    let argv = ([SSHCommandBuilder.systemSSH] + sshArgs).map { strdup($0) } + [nil]
    execv(SSHCommandBuilder.systemSSH, argv)
    fail("Couldn't start \(SSHCommandBuilder.systemSSH): \(String(cString: strerror(errno)))")

case "reconnect", "test":
    let name = nameArg()
    if cmd == "test" { print("Testing one login (it counts toward the limit of 3 in 10 minutes)…") }
    guard let r = ask(ControlRequest(command: cmd, name: name)) else { requireRunning(cmd == "test" ? "a test" : "a reconnect") }
    finish(r)

case "remove", "rm", "delete":
    let name = nameArg()
    if let r = ask(ControlRequest(command: "remove", name: name)) { finish(r) }
    let (t, list) = findOffline(name)
    RemovedStore().add(t)
    saveOffline(list.filter { $0.id != t.id })
    print(Wording.removed(t.name))
    exit(0)

case "removed":
    let list: [RemovedSummary]
    if let r = ask(ControlRequest(command: "removed")) { list = r.removed ?? [] } else { list = RemovedStore().load().map(RemovedSummary.init) }
    if args.contains("--json") { printJSON(list); exit(0) }
    if list.isEmpty { print("Nothing was removed in the last 30 days."); exit(0) }
    let width = min(max(list.map(\.name.count).max() ?? 0, 4), 30)
    for r in list {
        let secs = Date().timeIntervalSince1970 - r.removedAt
        let ago = secs < 60 ? "just now" : Wording.duration(secs) + " ago"
        print("\(r.name.padding(toLength: width, withPad: " ", startingAt: 0))  removed \(ago)  \(r.description)")
    }
    print("Put one back with: tunnels restore NAME")
    exit(0)

case "restore", "undo":
    let name = nameArg()
    if let r = ask(ControlRequest(command: "restore", name: name)) { finish(r) }
    let removed = RemovedStore().load()
    let found: Tunnel
    do { found = try TunnelManager.find(name, in: removed.map(\.tunnel)) } catch { fail("\(error)") }
    var t = RemovedStore().take(found.id)!
    var list = loadSaved()
    if list.contains(where: { $0.name.lowercased() == t.name.lowercased() }) { t.name += " (restored)" }
    if list.contains(where: { $0.id == t.id }) { t.id = UUID() }
    t.paused = true
    list.append(t)
    saveOffline(list)
    print(Wording.restored(t.name))
    exit(0)

case "group":
    // tunnels group NAME GROUP   or   tunnels group NAME --none
    // A multi-word name needs quotes: tunnels group "Cloud web" Work
    guard let first = args.first else { usage() }
    let rest = Array(args.dropFirst())
    let none = rest.contains("--none")
    let group = none ? nil : Tunnel.cleanGroup(rest.joined(separator: " "))
    if !none && group == nil { fail("Say which group, or --none: tunnels group \(shellQuote(first)) Work", code: 2) }
    if let r = ask(ControlRequest(command: "group", name: first, group: group)) { finish(r) }
    var (t, list) = findOffline(first)
    t.group = group
    if let i = list.firstIndex(where: { $0.id == t.id }) { list[i] = t }
    saveOffline(list)
    print(group.map { "Moved \(t.name) to \($0)." } ?? "\(t.name) is in no group now.")
    exit(0)

case "on-demand", "ondemand":
    // tunnels on-demand NAME 10   |   tunnels on-demand NAME off
    guard args.count >= 2 else { fail("Say the tunnel and the minutes, or off: tunnels on-demand NAME 10", code: 2) }
    let last = args.last!.lowercased()
    let name = args.dropLast().joined(separator: " ")
    var t = lookup(name)
    if last == "off" || last == "no" {
        t.onDemand = nil
    } else if let m = Int(last.replacingOccurrences(of: "min", with: "")), m > 0 {
        t.onDemand = OnDemand(idleMinutes: m)
    } else {
        fail("Give the minutes unused before it stops (such as 10), or off.", code: 2)
    }
    upsert(t, adding: false)

case "networks", "network":
    // tunnels networks NAME only Home,Studio | not Office | any
    guard let mi = args.firstIndex(where: { ["only", "not", "any", "off"].contains($0.lowercased()) }), mi > 0 else {
        fail("tunnels networks NAME only WIFI[,WIFI…]   (or: not WIFI…, any)", code: 2)
    }
    var t = lookup(args[..<mi].joined(separator: " "))
    let mode = args[mi].lowercased()
    if mode == "any" || mode == "off" {
        t.networkRule = nil
    } else {
        guard let rule = NetworkRule.parse(args[mi...].joined(separator: " ")) else {
            fail("Name at least one Wi-Fi network. This computer is on: \(WiFiName.current() ?? "no Wi-Fi")", code: 2)
        }
        t.networkRule = rule
    }
    upsert(t, adding: false)

case "wifi":
    print(WiFiName.current() ?? "Not on Wi-Fi (or its name can't be read).")
    exit(0)

case "completion":
    guard let shell = args.first, let script = Completion.script(for: shell) else {
        fail("Say which shell: tunnels completion bash | zsh | fish", code: 2)
    }
    print(script)
    exit(0)

case "names":
    // For shell completion: tunnel names, then @groups, one per line.
    let list = ask(ControlRequest(command: "status"))?.tunnels?.map { ($0.name, $0.group) } ?? loadSaved().map { ($0.name, $0.group) }
    for (n, _) in list { print(n) }
    var seen = Set<String>()
    for case let (_, g?) in list where seen.insert(g.lowercased()).inserted { print("@" + g) }
    if args.contains("--removed") {
        for r in RemovedStore().load() { print(r.tunnel.name) }
    }
    exit(0)

case "add", "new":
    // tunnels add NAME -- ssh -L 9443:localhost:9443 user@server
    // tunnels add NAME "ssh -L …"
    var words = args
    if !words.contains("--"), words.count >= 2, words.last!.hasPrefix("ssh ") {
        words = Array(words.dropLast()) + ["--", words.last!]
    }
    guard let dash = words.firstIndex(of: "--"), dash + 1 < words.count else {
        fail("Give a name and the ssh command you'd use, after --:\n  tunnels add \"Cloud web\" -- ssh -L 9443:localhost:9443 deploy@server.example.com", code: 2)
    }
    let name = words[..<dash].joined(separator: " ").trimmingCharacters(in: .whitespaces)
    let rest = Array(words[(dash + 1)...])
    let text = rest.count == 1 ? rest[0] : rest.map(shellQuote).joined(separator: " ")
    switch SSHCommandParser.parse(text, name: name.isEmpty ? nil : name) {
    case .failure(let e): fail(e.description)
    case .success(let r):
        for n in r.notes { print("Note: \(n)") }
        upsert(r.tunnel, adding: true)
    }

case "import":
    let config = SSHConfig.load()
    let hosts = config.hostAliases
    if args.isEmpty {
        if hosts.isEmpty { fail("No Host entries found in \(SSHConfig.defaultPath).") }
        print("Hosts in \(SSHConfig.defaultPath):")
        for h in hosts {
            let (t, _) = config.tunnel(from: h)
            let what = t.forwards.isEmpty ? "no forwards" : t.forwards.map(Wording.describe).joined(separator: "; ")
            print("  \(h.padding(toLength: max(14, h.count), withPad: " ", startingAt: 0))  \(t.user)@\(t.host): \(what)")
        }
        print("Import some with: tunnels import HOST [HOST…]. They start paused.")
        exit(0)
    }
    var existing = (ask(ControlRequest(command: "status"))?.tunnels?.map(\.name)) ?? loadSaved().map(\.name)
    var added = 0
    for alias in args {
        guard hosts.contains(where: { $0.lowercased() == alias.lowercased() }) else {
            print("\(alias): not a Host in \(SSHConfig.defaultPath); skipped.")
            continue
        }
        var (t, notes) = config.tunnel(from: alias)
        if t.forwards.isEmpty {
            print("\(alias): no LocalForward, RemoteForward or DynamicForward; skipped. Add it with `tunnels add`.")
            continue
        }
        var name = t.name
        var n = 2
        while existing.contains(where: { $0.lowercased() == name.lowercased() }) { name = "\(t.name) \(n)"; n += 1 }
        t.name = name
        // Imported tunnels start paused, so nothing logs in by surprise.
        t.paused = true
        for note in notes { print("\(alias): \(note)") }
        if let r = ask(ControlRequest(command: "add", tunnel: t)) {
            if !r.ok { print("\(alias): \(r.message ?? "not added")"); continue }
        } else {
            var list = loadSaved()
            list.append(t)
            saveOffline(list)
        }
        existing.append(name)
        added += 1
        print("Imported \(name), paused. Resume it with: tunnels resume \(shellQuote(name))")
    }
    exit(added > 0 ? 0 : 1)

case "edit":
    let t = lookup(nameArg())
    let e = JSONEncoder()
    e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    let file = FileManager.default.temporaryDirectory.appendingPathComponent("tunnel-\(t.id.uuidString.prefix(8)).json")
    guard let data = try? e.encode(t), FileManager.default.createFile(atPath: file.path, contents: data,
                                                                     attributes: [.posixPermissions: 0o600]) else {
        fail("Could not write a temporary file.")
    }
    defer { try? FileManager.default.removeItem(at: file) }
    let editor = ProcessInfo.processInfo.environment["VISUAL"] ?? ProcessInfo.processInfo.environment["EDITOR"] ?? "nano"
    // $EDITOR may carry its own arguments ("code -w"), so a shell reads it.
    let status = runAttached("/bin/sh", ["-c", editor + " \"$1\"", "sh", file.path])
    guard status == 0 else { fail("The editor exited with an error; nothing was saved.") }
    guard let edited = try? Data(contentsOf: file) else { fail("Could not read the edited file.") }
    guard var new = try? JSONDecoder().decode(Tunnel.self, from: edited) else {
        fail("That isn't a valid tunnel any more (check the JSON). Nothing was saved.")
    }
    new.id = t.id
    if new == t { print("No changes."); exit(0) }
    upsert(new, adding: false)

case "explain":
    explain(nameArg(args.filter { $0 != "--show" }), show: args.contains("--show"))

case "log", "logs":
    let follow = args.contains("-f") || args.contains("--follow")
    let name = nameArg(args.filter { $0 != "-f" && $0 != "--follow" })
    guard let r = ask(ControlRequest(command: "get", name: name)) else { requireRunning("a log") }
    guard r.ok, let d = r.details else { finish(r) }
    let f = DateFormatter()
    f.dateFormat = "MMM d HH:mm:ss"
    print("\(d.tunnel.name): \(Wording.statusLine(d.state))")
    if let p = d.lastProblem { print(p) }
    print("\nHistory")
    for ev in d.events.suffix(30) {
        print("  \(f.string(from: ev.date))  \(ev.kind.rawValue)\(ev.detail.map { ": " + $0 } ?? "")")
    }
    print("\nssh output")
    for l in d.log.suffix(follow ? 40 : 200) { print("  " + l) }
    print("\nCommand\n  \(d.command)")
    guard follow else { exit(0) }
    var seen = d.log.last
    while true {
        sleep(1)
        guard let r = ask(ControlRequest(command: "get", name: d.tunnel.id.uuidString)), let n = r.details else { exit(0) }
        var start = n.log.startIndex
        if let s = seen, let i = n.log.lastIndex(of: s) { start = n.log.index(after: i) }
        for l in n.log[start...] { print("  " + l) }
        fflush(stdout)
        seen = n.log.last ?? seen
    }

case "trust":
    let name = nameArg()
    print("Asking the server for its identity. This connects without logging in, and counts toward the limit of 3 in 10 minutes.")
    guard let r = ask(ControlRequest(command: "scan", name: name)) else { requireRunning("a check") }
    guard r.ok, let keys = r.hostKeys, let key = keys.first else { finish(r) }
    let server = r.message ?? name
    print("""

    \(server) says its identity is:

      \(key.type)  \(HostKeys.grouped(key.fingerprint))

    Compare it with what the server's owner sees. On the server they can run:
      ssh-keygen -lf /etc/ssh/ssh_host_\(key.type.lowercased())_key.pub

    """)
    print("Does it match? Type yes to trust it: ", terminator: "")
    fflush(stdout)
    guard let answer = readLine(), answer.trimmingCharacters(in: .whitespaces).lowercased() == "yes" else {
        print("Not trusted. Nothing was changed.")
        exit(1)
    }
    guard let t = ask(ControlRequest(command: "trust", name: name, fingerprint: key.fingerprint)) else { requireRunning("trusting") }
    finish(t)

case "connect":
    connectCommand(args)

case "vpn":
    vpnCommand(args)

case "run":
    runInProject(args)

case "up", "down":
    // This project's tunnels on or off, without running a command.
    let project = approvedProject(askIfNeeded: cmd == "up")
    let (tunnels, _) = syncProject(project, resume: false)
    for t in tunnels { _ = ask(ControlRequest(command: cmd == "up" ? "resume" : "pause", name: t.id.uuidString)) }
    // By hand now, so leaving the folder doesn't pause them.
    _ = try? FolderTunnels.change { $0.keep(project.directory) }
    print("\(cmd == "up" ? "Starting" : "Paused") \(tunnels.count) tunnel\(tunnels.count == 1 ? "" : "s") for \(project.name).")
    exit(0)

case "mcp":
    // For AI agents: claude mcp add tunnels -- tunnels mcp
    MCPServer.run()

case "agents":
    // tunnels agents [allow|always|deny ID]: AI agents waiting for an answer.
    if args.count == 2, ["allow", "once", "always", "deny"].contains(args[0]) {
        let answer = args[0] == "allow" ? "once" : args[0]
        #if !os(macOS)
        if answer != "deny" { confirmAgent(args[1]) }
        #endif
        guard let r = ask(ControlRequest(command: "agent-answer", name: args[1], answer: answer)) else { requireRunning("an answer") }
        finish(r)
    }
    if args.first == "forget" {
        guard let r = ask(ControlRequest(command: "agent-forget")) else { requireRunning("this") }
        finish(r)
    }
    guard let r = ask(ControlRequest(command: "agents")) else { requireRunning("the list") }
    print(r.message ?? "")
    if r.message?.contains("wants to") == true {
        #if os(macOS)
        print("\nAnswer in the window Tunnels opened, or say no with: tunnels agents deny ID")
        #else
        print("\nAnswer with: tunnels agents allow|always|deny ID")
        #endif
    }
    exit(0)

case "project":
    // Review and approve the project file, and add its tunnels (paused).
    let project = approvedProject(askIfNeeded: true)
    let (tunnels, _) = syncProject(project, resume: false)
    print("\(project.name): \(tunnels.count) tunnel\(tunnels.count == 1 ? "" : "s"), in the group \(project.name).")
    for line in project.summary { print("  • " + line) }
    print("")
    askToStartInFolder(project)
    print("\nStart them with your command: tunnels run -- npm run dev")
    exit(0)

case "hook":
    guard let shell = args.first,
          let script = ShellHook.script(shell, program: Spawn.selfPath, looked: FolderTunnels.looked.path) else {
        fail("Say which shell: tunnels hook bash | zsh | fish", code: 2)
    }
    print(script)
    exit(0)

case "folder":
    // Started by the lines of `tunnels hook`, never by hand.
    folderCommand(args)

case "servers":
    // Dev servers listening on this computer, for tunnels share --relay PORT.
    let own = Set(loadSaved().flatMap { $0.forwards.filter { $0.kind != .remote }.map(\.listenPort) })
    let list = LocalServer.filter(LocalServer.scan(), excluding: own)
    if list.isEmpty { print("No dev server is listening on this computer."); exit(0) }
    for s in list { print(":\(s.port)".padding(toLength: 8, withPad: " ", startingAt: 0) + s.name.padding(toLength: 24, withPad: " ", startingAt: 0) + s.detail()) }
    print("\nShare one: tunnels share --relay PORT")
    exit(0)

case "requests":
    // The webhook inspector's list, oldest first.
    let name = nameArg()
    guard let r = ask(ControlRequest(command: "requests", name: name)) else { requireRunning("the request list") }
    finish(r)

case "diagnostics":
    // A report for a bug report. Names hidden unless --names.
    guard let r = ask(ControlRequest(command: "diagnostics", name: args.contains("--names") ? "names" : nil)) else {
        requireRunning("diagnostics")
    }
    print(r.message ?? "")

case "form":
    runFormCommand(args)

case "tray":
    runTray(args)

case "app":
    #if os(Linux)
    let what = args.first { !$0.hasPrefix("--") }
    if LinuxWindow.open(what) { exit(0) }
    if args.contains("--or-ui") { runUI(select: what, start: nil) }
    fail(LinuxWindow.program == nil
        ? "The window isn't installed. Install the tunnels-app package, or use tunnels ui."
        : "There is no desktop to open the window on. Use tunnels ui.")
    #else
    fail("On a Mac, open Tunnels from the Applications folder.")
    #endif

case "ui":
    var select: String?
    if let i = args.firstIndex(of: "--select"), i + 1 < args.count { select = args[i + 1] }
    runUI(select: select, start: args.contains("--new") ? "new" : args.contains("--import") ? "import" : nil)

case "update", "upgrade":
    runUpdate(args)

case "reload":
    guard let r = ask(ControlRequest(command: "reload")) else { requireRunning("a reload") }
    finish(r)

default:
    FileHandle.standardError.write(Data("Unknown command \(cmd).\n".utf8))
    usage()
}
