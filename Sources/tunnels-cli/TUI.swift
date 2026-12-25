import Foundation
import TunnelsCore
#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif

// `tunnels ui`: a full-screen terminal interface in the style of Omarchy's
// own TUIs (Impala, Wiremix). It draws only with the terminal's 16 colours,
// so it follows whatever Omarchy theme is active. Omarchy opens it floating
// at 875×600 from the bar.

/// Opens the interface here when this is a terminal, else in a new terminal
/// window (from the bar, a notification or a key binding).
/// `start` opens a form first: "new" or "import" (the bar panel's buttons).
func runUI(select: String?, start: String? = nil) -> Never {
    if isatty(0) == 1 && isatty(1) == 1 {
        TUI(select: select, start: start).run()
    }
    let me = Spawn.selfPath
    var tail = [me, "ui"]
    if let s = select { tail += ["--select", s] }
    if let start { tail.append("--" + start) }
    if let launcher = Spawn.which("omarchy-launch-or-focus-tui") {
        execArgv([launcher, "--app-id=org.omarchy.tunnels"] + tail)
    }
    if let term = Spawn.which("xdg-terminal-exec") { execArgv([term] + tail) }
    fail("tunnels ui needs a terminal. Run it in one.")
}

func execArgv(_ argv: [String]) -> Never {
    var c = argv.map { strdup($0) } + [nil]
    execv(argv[0], &c)
    fail("Could not start \(argv[0]): errno \(errno)")
}

final class TUI {
    // MARK: State (shared with the watch thread under `lock`)

    private let lock = NSLock()
    private var tunnels: [TunnelSummary] = []
    private var running = false
    /// A newer version, when tunnelsd's daily check found one.
    private var update: String?
    private var dirty = true

    private var selected = 0
    private var selectName: String?
    private var details: TunnelDetails?
    private var detailsFor: UUID?
    private var message = ""
    private var messageIsError = false
    private var confirmDelete: UUID?
    /// The last tunnel deleted here, for u (undo).
    private var lastDeleted: (id: UUID, name: String)?
    private var showHelp = false
    /// "What's on this server?" for one tunnel, with the selected row.
    private struct PortsView { var id: UUID; var name: String; var host: String; var listing: ServerPorts.Listing; var forwarded: [Int: Int]; var sel = 0 }
    private var portsView: PortsView?
    private var form: TunnelForm?
    private var original = termios()

    private var startAction: String?

    init(select: String?, start: String? = nil) { selectName = select; startAction = start }

    func run() -> Never {
        enterScreen()
        startWatching()
        switch startAction {
        case "new": openForm(nil)
        case "import": suspended { importHosts() }
        default: break
        }
        let winch = DispatchSource.makeSignalSource(signal: SIGWINCH, queue: .global())
        signal(SIGWINCH, SIG_IGN)
        winch.setEventHandler { [self] in lock.lock(); dirty = true; lock.unlock() }
        winch.resume()
        var lastSecond = time(nil)
        while true {
            if let key = readKey(timeoutMs: 200) {
                if !handle(key) { break }
                lock.lock(); dirty = true; lock.unlock()
            }
            let now = time(nil)
            lock.lock()
            let redraw = dirty || now != lastSecond
            dirty = false
            lock.unlock()
            if redraw { lastSecond = now; draw() }
        }
        leaveScreen()
        exit(0)
    }

    // MARK: Terminal

    private func enterScreen() {
        tcgetattr(0, &original)
        var raw = original
        cfmakeraw(&raw)
        raw.c_oflag |= tcflag_t(OPOST)
        tcsetattr(0, TCSAFLUSH, &raw)
        out("\u{1B}[?1049h\u{1B}[?25l\u{1B}[H\u{1B}[2J")
    }

    private func leaveScreen() {
        out("\u{1B}[0m\u{1B}[?25h\u{1B}[?1049l")
        tcsetattr(0, TCSAFLUSH, &original)
    }

    /// Leaves the full screen to run something in the terminal (an editor,
    /// a prompt), then comes back.
    private func suspended(_ body: () -> Void) {
        leaveScreen()
        body()
        enterScreen()
        lock.lock(); dirty = true; lock.unlock()
    }

    private func out(_ s: String) {
        var d = Data(s.utf8)
        d.withUnsafeMutableBytes { raw in
            var off = 0
            while off < raw.count {
                let n = write(1, raw.baseAddress! + off, raw.count - off)
                if n <= 0 { if errno == EINTR { continue }; return }
                off += n
            }
        }
    }

    private func size() -> (cols: Int, rows: Int) {
        var ws = winsize()
        #if os(Linux)
        let ok = ioctl(1, UInt(TIOCGWINSZ), &ws) == 0
        #else
        let ok = ioctl(1, TIOCGWINSZ, &ws) == 0
        #endif
        return ok && ws.ws_col > 0 ? (Int(ws.ws_col), Int(ws.ws_row)) : (100, 30)
    }

    enum Key: Equatable {
        case char(Character), text(String), ctrl(Character)
        case up, down, left, right, enter, esc, tab, backtab, backspace, other
    }

    private func readKey(timeoutMs: Int32) -> Key? {
        var p = pollfd(fd: 0, events: Int16(POLLIN), revents: 0)
        guard poll(&p, 1, timeoutMs) > 0 else { return nil }
        var buf = [UInt8](repeating: 0, count: 4096)
        let n = read(0, &buf, buf.count)
        guard n > 0 else { return nil }
        let bytes = Array(buf[0..<n])
        if bytes == [27] { return .esc }
        if bytes.count >= 3 && bytes[0] == 27 && (bytes[1] == 91 || bytes[1] == 79) {
            switch bytes[2] {
            case 65: return .up
            case 66: return .down
            case 67: return .right
            case 68: return .left
            case 90: return .backtab
            default: return .other
            }
        }
        if bytes.count == 1 {
            switch bytes[0] {
            case 13, 10: return .enter
            case 9: return .tab
            case 127, 8: return .backspace
            case 1...26: return .ctrl(Character(UnicodeScalar(bytes[0] + 96)))
            default: break
            }
        }
        guard let s = String(bytes: bytes, encoding: .utf8), let c = s.first else { return .other }
        // Several characters at once is a paste (or fast typing).
        return s.count == 1 ? .char(c) : .text(s)
    }

    // MARK: Data

    private func startWatching() {
        let t = Thread { [self] in
            while true {
                do {
                    try ControlClient().watch { r in
                        lock.lock()
                        tunnels = GroupSections.make(r.tunnels ?? [], group: \.group).flatMap(\.items)
                        update = r.update
                        running = true
                        if let name = selectName, let i = tunnels.firstIndex(where: { $0.name.lowercased() == name.lowercased() || $0.id.uuidString == name }) {
                            selected = i
                            selectName = nil
                        }
                        selected = min(selected, max(0, tunnels.count - 1))
                        detailsFor = nil // fetch again
                        dirty = true
                        lock.unlock()
                        return true
                    }
                } catch {}
                lock.lock()
                if running || tunnels.isEmpty {
                    running = false
                    tunnels = GroupSections.make(TunnelStore().load().tunnels, group: \.group).flatMap(\.items).map {
                        TunnelSummary(id: $0.id, name: $0.name, paused: $0.paused, status: $0.paused ? "Paused" : "Not running",
                                      description: Wording.describe($0), state: "stopped", route: Wording.route($0), kind: Wording.kind($0),
                                      group: $0.group)
                    }
                    dirty = true
                }
                lock.unlock()
                sleep(2)
            }
        }
        t.start()
    }

    private var current: TunnelSummary? {
        lock.lock(); defer { lock.unlock() }
        return tunnels.indices.contains(selected) ? tunnels[selected] : nil
    }

    private func say(_ m: String, error: Bool = false) {
        lock.lock(); message = m; messageIsError = error; dirty = true; lock.unlock()
    }

    /// Sends a request and shows its answer (or `reword`'s, when it gives one).
    private func send(_ req: ControlRequest, reword: ((ControlResponse) -> String?)? = nil) {
        DispatchQueue.global().async { [self] in
            guard let r = try? ControlClient().send(req) else { say("\(serviceName) is not running. Press s to start it.", error: true); return }
            if let m = reword?(r) ?? r.message { say(m, error: !r.ok) }
        }
    }

    // MARK: Keys

    /// False to quit.
    private func handle(_ key: Key) -> Bool {
        if let f = form {
            switch f.handle(key) {
            case .stay: break
            case .cancel: form = nil
            case .save(let t): form = nil; save(t, editing: f.editing != nil)
            }
            return true
        }
        if showHelp { showHelp = false; return true }
        lock.lock(); let pv = portsView; lock.unlock()
        if var v = pv {
            switch key {
            case .down, .char("j"): v.sel = min(v.sel + 1, max(0, v.listing.ports.count - 1))
            case .up, .char("k"): v.sel = max(v.sel - 1, 0)
            case .enter, .char("f"):
                if v.listing.ports.indices.contains(v.sel) {
                    let p = v.listing.ports[v.sel]
                    if let local = v.forwarded[p.port] {
                        say("Already forwarded: localhost:\(local) reaches port \(p.port).")
                    } else {
                        send(ControlRequest(command: "forward", name: v.id.uuidString, port: p.port))
                        lock.lock(); portsView = nil; dirty = true; lock.unlock()
                        return true
                    }
                }
            default:
                lock.lock(); portsView = nil; dirty = true; lock.unlock()
                return true
            }
            lock.lock(); portsView = v; dirty = true; lock.unlock()
            return true
        }
        let t = current
        if let pending = confirmDelete {
            confirmDelete = nil
            if key == .char("y") || key == .char("Y") {
                lock.lock(); let name = tunnels.first(where: { $0.id == pending })?.name; lock.unlock()
                if let name { lastDeleted = (pending, name) }
                send(ControlRequest(command: "remove", name: pending.uuidString)) { [self] r in
                    r.ok ? "Deleted \(lastDeleted?.name ?? "it"). Press u to undo." : nil
                }
            } else { say("Kept it.") }
            return true
        }
        switch key {
        case .char("q"), .esc, .ctrl("c"): return false
        case .down, .char("j"):
            lock.lock(); selected = min(selected + 1, max(0, tunnels.count - 1)); lock.unlock()
        case .up, .char("k"):
            lock.lock(); selected = max(selected - 1, 0); lock.unlock()
        case .char("g"):
            lock.lock(); selected = 0; lock.unlock()
        case .char("G"):
            lock.lock(); selected = max(0, tunnels.count - 1); lock.unlock()
        case .enter, .char(" "):
            if let t { send(ControlRequest(command: t.paused ? "resume" : "pause", name: t.id.uuidString)) }
        case .char("r"):
            if let t { send(ControlRequest(command: "reconnect", name: t.id.uuidString)) }
        case .char("a"):
            // The selected tunnel's group: pause it if any of it runs, else resume it.
            if let t, let g = t.group {
                lock.lock(); let anyRunning = tunnels.contains { $0.group?.lowercased() == g.lowercased() && !$0.paused }; lock.unlock()
                send(ControlRequest(command: anyRunning ? "pause" : "resume", name: "@" + g))
            } else if t != nil { say("This tunnel is in no group. Put it in one with: tunnels group NAME GROUP") }
        case .char("u"):
            if let d = lastDeleted {
                lastDeleted = nil
                send(ControlRequest(command: "restore", name: d.id.uuidString))
            } else { say("Nothing to undo. See `tunnels removed` for the last 30 days.") }
        case .char("p"): send(ControlRequest(command: "pause-all"))
        case .char("P"): send(ControlRequest(command: "resume-all"))
        case .char("f"):
            if let t {
                say("Asking \(t.server ?? t.name) what listens on it (one login)…")
                let id = t.id, name = t.name
                DispatchQueue.global().async { [self] in
                    guard let r = try? ControlClient().send(ControlRequest(command: "ports", name: id.uuidString)) else {
                        say("\(serviceName) is not running. Press s to start it.", error: true); return
                    }
                    guard r.ok, let l = r.serverPorts else { say(r.message ?? "The server didn't answer.", error: true); return }
                    let saved = (try? ControlClient().send(ControlRequest(command: "get", name: id.uuidString)))?.details?.tunnel
                    var forwarded: [Int: Int] = [:]
                    if let saved { for p in l.ports { if let f = ServerPorts.existingForward(in: saved, to: p.port) { forwarded[p.port] = f.listenPort } } }
                    say(r.message ?? "")
                    lock.lock()
                    portsView = PortsView(id: id, name: name, host: saved?.host ?? name, listing: l, forwarded: forwarded)
                    dirty = true
                    lock.unlock()
                }
            }
        case .char("t"):
            if let t {
                say("Testing one login to \(t.server ?? t.name)…")
                send(ControlRequest(command: "test", name: t.id.uuidString))
            }
        case .char("o"):
            if let u = t?.url, let opener = Spawn.which("xdg-open") {
                DispatchQueue.global().async { _ = Spawn.run(opener, [u]) }
                say("Opening \(u)")
            } else if t != nil { say("This tunnel has no web page to open.") }
        case .char("d"), .char("x"):
            if let t { confirmDelete = t.id; say("Delete \(t.name)? y to delete, any other key to keep it.", error: true) }
        case .char("n"):
            openForm(nil)
        case .char("I"):
            suspended { importHosts() }
        case .char("e"):
            if let t {
                if let full = fullTunnel(t.id), TunnelForm.canEdit(full) {
                    openForm(full)
                } else {
                    // Several forwards, or a key from an agent: the JSON editor.
                    suspended { _ = runAttached(selfPath, ["edit", t.id.uuidString]); pause() }
                }
            }
        case .char("i"):
            if let t { suspended { _ = runAttached(selfPath, ["trust", t.id.uuidString]); pause() } }
        case .char("l"):
            if let t {
                suspended {
                    let pager = Spawn.which("less") != nil ? "less -R +G" : "cat"
                    _ = runAttached("/bin/sh", ["-c", "\"$0\" log \"$1\" | \(pager)", selfPath, t.id.uuidString])
                }
            }
        case .char("s"):
            if !isRunning, let sc = Spawn.which("systemctl") {
                DispatchQueue.global().async { [self] in
                    let r = Spawn.run(sc, ["--user", "enable", "--now", "tunnels"])
                    say(r?.status == 0 ? "Started the service." : "Could not start it. Try: systemctl --user enable --now tunnels", error: r?.status != 0)
                }
            }
        case .char("U"):
            suspended { _ = runAttached(selfPath, ["update"]); pause() }
        case .char("S"):
            // Share a port of this computer through a free relay (no server needed).
            suspended {
                print("Share which port on this computer? (Enter to cancel) ", terminator: "")
                fflush(stdout)
                guard let line = readLine()?.trimmingCharacters(in: .whitespaces), !line.isEmpty else { return }
                guard let port = Int(line), (1...65535).contains(port) else { print("That isn't a port."); pause(); return }
                print("A password on the link? (y/N) ", terminator: "")
                fflush(stdout)
                let pw = (readLine() ?? "").lowercased().hasPrefix("y")
                _ = runAttached(selfPath, ["share", "--relay", String(port)] + (pw ? ["--password"] : []))
                pause()
            }
        case .char("c"):
            // A shell on the server, over the tunnel's own login when it's up.
            if let t { suspended { if runAttached(selfPath, ["ssh", t.id.uuidString]) != 0 { pause() } } }
        case .char("?"): showHelp = true
        default: break
        }
        return true
    }

    private var isRunning: Bool { lock.lock(); defer { lock.unlock() }; return running }

    private let selfPath = Spawn.selfPath

    private func pause() {
        print("\nPress Enter to go back.", terminator: "")
        fflush(stdout)
        _ = readLine()
    }

    // MARK: The form

    private func fullTunnel(_ id: UUID) -> Tunnel? {
        if let r = try? ControlClient().send(ControlRequest(command: "get", name: id.uuidString)), let t = r.details?.tunnel { return t }
        return TunnelStore().load().tunnels.first { $0.id == id }
    }

    private func openForm(_ t: Tunnel?) {
        let f = TunnelForm(editing: t)
        f.onChecksChanged = { [weak self] in
            guard let self else { return }
            self.lock.lock(); self.dirty = true; self.lock.unlock()
        }
        form = f
    }

    /// Saves what the form made. A server this computer doesn't know yet is
    /// met first (its fingerprint, then yes), with the tunnel paused, so the
    /// first connection never fails on an unknown host key.
    private func save(_ t: Tunnel, editing: Bool) {
        let unknown = TunnelManager.unknownServer(of: t) != nil
        var toSend = t
        if unknown && !editing { toSend.paused = true }
        guard let r = try? ControlClient().send(ControlRequest(command: editing ? "update" : "add", tunnel: toSend)) else {
            // The service is not running: save the file; it starts with the service.
            let store = TunnelStore()
            var list = store.load().tunnels
            if let i = list.firstIndex(where: { $0.id == t.id }) { list[i] = t } else { list.append(t) }
            do { try store.save(list); say("Saved \(t.name). It starts when \(serviceName) starts.") } catch {
                say("Could not save: \(error)", error: true)
            }
            return
        }
        guard r.ok else { say(r.message ?? "Not saved.", error: true); return }
        lock.lock(); selectName = t.name; lock.unlock()
        if unknown {
            suspended {
                print("\u{1B}[1;34mMeet the server\u{1B}[0m\n")
                var trusted = false
                for _ in 0..<2 where TunnelManager.unknownServer(of: t) != nil {
                    trusted = runAttached(selfPath, ["trust", t.id.uuidString]) == 0
                    if !trusted { break }
                }
                if trusted && TunnelManager.unknownServer(of: t) == nil {
                    if !editing && !t.paused { _ = try? ControlClient().send(ControlRequest(command: "resume", name: t.id.uuidString)) }
                    print("\nTrusted. \(t.name) is starting.")
                } else {
                    print("\n\(t.name) is saved, paused. Press i on it to check the server again, then ↵ to start it.")
                }
                pause()
            }
        } else {
            say(r.message ?? "Saved \(t.name).")
        }
    }

    /// Lists the ssh config's hosts and imports the ones picked. They
    /// arrive paused, so nothing logs in until the person resumes one.
    private func importHosts() {
        print("\u{1B}[1;34mImport from ~/.ssh/config\u{1B}[0m\n")
        guard runAttached(selfPath, ["import"]) == 0 else { pause(); return }
        print("\nHosts to import, separated by spaces (Enter for none): ", terminator: "")
        fflush(stdout)
        let picked = (readLine() ?? "").split(whereSeparator: { $0 == " " || $0 == "," }).map(String.init)
        if picked.isEmpty { return }
        print("")
        _ = runAttached(selfPath, ["import"] + picked)
        pause()
    }

    // MARK: Drawing

    private static let esc = "\u{1B}["
    func c(_ code: String, _ s: String) -> String { "\(Self.esc)\(code)m\(s)\(Self.esc)0m" }

    /// Cuts or pads `s` (which may hold colour codes) to `w` visible columns.
    func fit(_ s: String, _ w: Int) -> String {
        var outS = ""
        var visible = 0
        var inEsc = false
        for ch in s {
            if inEsc { outS.append(ch); if ch.isLetter { inEsc = false }; continue }
            if ch == "\u{1B}" { inEsc = true; outS.append(ch); continue }
            if visible >= w { continue }
            outS.append(ch)
            visible += 1
        }
        if visible < w { outS += String(repeating: " ", count: w - visible) }
        return outS + "\(Self.esc)0m"
    }

    private func box(_ title: String, width w: Int, lines: [String], height h: Int) -> [String] {
        let inner = w - 2
        let t = " \(title) "
        var top = c("90", "┌─") + c("1;34", t) + c("90", String(repeating: "─", count: max(0, inner - 1 - t.count)) + "┐")
        if t.count + 1 > inner { top = c("90", "┌" + String(repeating: "─", count: inner) + "┐") }
        var rows = [top]
        for i in 0..<max(0, h - 2) {
            let l = i < lines.count ? lines[i] : ""
            rows.append(c("90", "│") + " " + fit(l, inner - 2) + " " + c("90", "│"))
        }
        rows.append(c("90", "└" + String(repeating: "─", count: inner) + "┘"))
        return rows
    }

    private func color(for state: String?) -> String {
        switch state {
        case "up": return "32"
        case "waiting", "connecting", "offline": return "33"
        case "failed": return "31"
        case "standby": return "36"
        default: return "90"
        }
    }

    private func glyph(for state: String?) -> String {
        switch state {
        case "up": return "●"
        case "waiting", "connecting", "offline": return "◌"
        case "failed": return "!"
        case "paused": return "‖"
        case "standby": return "○"
        default: return "·"
        }
    }

    /// The status with a live countdown or uptime.
    private func liveStatus(_ s: TunnelSummary) -> String {
        let now = Date().timeIntervalSince1970
        if s.state == "up", let since = s.upSince { return "Up \(Wording.duration(now - since))" }
        if s.state == "waiting", let at = s.retryAt {
            let left = Wording.duration(max(0, at - now))
            return s.waitReason == "loginLimit" ? "Waiting \(left) (limit)" : "Retry in \(left)"
        }
        if s.state == "failed" { return "Stopped" }
        if s.state == "offline" { return "No network" }
        if s.state == "up", let n = s.connections, n > 0 { return "\(s.status) · \(n) open" }
        return s.status
    }

    private func fetchDetails(_ id: UUID) {
        guard detailsFor != id else { return }
        detailsFor = id
        if let r = try? ControlClient().send(ControlRequest(command: "get", name: id.uuidString)) {
            details = r.details
        } else {
            details = nil
        }
    }

    private func draw() {
        let (cols, rows) = size()
        let w = max(40, cols)
        lock.lock()
        let list = tunnels
        let sel = selected
        let isUp = running
        let msg = message, msgErr = messageIsError
        let help = showHelp
        let newer = update
        lock.unlock()
        if isUp, list.indices.contains(sel) { fetchDetails(list[sel].id) }

        var screen: [String] = []
        let upCount = list.filter { $0.state == "up" }.count
        var title = isUp ? "Tunnels · \(upCount) up of \(list.count)" : "Tunnels · \(serviceName) is not running"
        if let v = newer { title += " · \(v) available" }

        // The list.
        var lines: [String] = []
        let nameW = min(22, max(8, list.map(\.name.count).max() ?? 8))
        let statusW = 20
        let kindW = 8
        let routeW = max(10, w - 4 - 2 - nameW - kindW - statusW - 6)
        lines.append(c("90", "  " + fit("Name", nameW) + "  " + fit("Kind", kindW) + "  " + fit("Route", routeW) + "  Status"))
        if list.isEmpty {
            lines.append("")
            lines.append(isUp ? "No tunnels yet. Press n to add one, or run `tunnels import` for hosts in ~/.ssh/config."
                              : "Press s to start the service (systemctl --user enable --now tunnels).")
        }
        let grouped = list.contains { $0.group != nil }
        var headers = 0
        for (i, s) in list.enumerated() {
            if grouped, i == 0 || list[i - 1].group?.lowercased() != s.group?.lowercased() {
                let members = list.filter { $0.group?.lowercased() == s.group?.lowercased() }
                let up = members.filter { $0.state == "up" }.count
                lines.append(c("1", s.group.map { "@" + $0 } ?? "No group") + c("90", "  \(up) of \(members.count) up"))
                headers += 1
            }
            let col = color(for: s.state)
            var row = c(col, glyph(for: s.state)) + " " + fit(s.name, nameW) + "  " + c("90", fit(s.kind ?? "", kindW)) + "  "
                + fit(s.route ?? s.description, routeW) + "  " + c(col, liveStatus(s))
            if i == sel { row = "\(Self.esc)7m" + fit(row.replacingOccurrences(of: "\(Self.esc)0m", with: "\(Self.esc)0m\(Self.esc)7m"), w - 4) }
            lines.append(row)
        }
        let listH = min(max(5, list.count + headers + 3), max(5, rows / 2))
        screen += box(title, width: w, lines: lines, height: listH)

        // Details and history.
        let footerH = 2
        let restH = max(0, rows - listH - footerH)
        if restH >= 5, isUp, let d = details, list.indices.contains(sel), d.tunnel.id == list[sel].id {
            let t = d.tunnel
            var left: [String] = []
            func kv(_ k: String, _ v: String) -> String { c("90", fit(k, 10)) + v }
            left.append(kv("Server", (t.user.isEmpty ? "" : t.user + "@") + t.host + (t.port == 22 ? "" : ":\(t.port)")))
            if let j = t.jump { left.append(kv("Via", (j.user.isEmpty ? "" : j.user + "@") + j.host)) }
            left.append(kv("Key", t.agent.map { "\($0.agentName): \($0.label)" } ?? t.keyPath))
            for f in t.forwards { left.append(kv("Forward", Wording.describe(f))) }
            if let s = list[sel].service { left.append(kv("Service", s)) }
            if let m = Wording.modeLine(t) { left.append(kv("Mode", m)) }
            if let p = d.lastProblem ?? list[sel].problem {
                left.append("")
                left.append(c(list[sel].state == "failed" ? "31" : "33", p))
            }
            let f = DateFormatter()
            f.dateFormat = "HH:mm"
            var right: [String] = []
            for ev in d.events.reversed().prefix(restH) {
                let col: String
                switch ev.kind {
                case .connected, .reconnected: col = "32"
                case .dropped, .waiting: col = "33"
                case .refused, .failed: col = "31"
                default: col = "37"
                }
                right.append(c("90", f.string(from: ev.date)) + "  " + c(col, ev.kind.rawValue.capitalized) + (ev.detail.map { c("90", ": " + $0) } ?? ""))
            }
            if right.isEmpty { right.append(c("90", "Nothing yet.")) }
            if w >= 90 {
                let lw = w / 2, rw = w - lw
                let lb = box(t.name, width: lw, lines: wrap(left, lw - 4), height: restH)
                let rb = box("History", width: rw, lines: right, height: restH)
                for i in 0..<restH { screen.append(lb[i] + rb[i]) }
            } else {
                screen += box(t.name, width: w, lines: wrap(left, w - 4) + [""] + right, height: restH)
            }
        } else {
            for _ in 0..<restH { screen.append("") }
        }

        // Footer.
        if !msg.isEmpty { screen.append(" " + c(msgErr ? "31" : "33", msg)) }
        else if let v = newer { screen.append(" " + c("36", "Tunnels \(v) is available (you have \(TunnelsVersion.string)). Press U to update.")) }
        else { screen.append("") }
        let keys: [(String, String)] = isUp
            ? [("j/k", "move"), ("↵", "pause/resume"), ("r", "reconnect"), ("o", "open"), ("n", "new"), ("e", "edit"),
               ("t", "test"), ("f", "ports"), ("c", "shell"), ("S", "share"), ("i", "trust"), ("l", "log"), ("d", "delete"), ("?", "help"), ("q", "quit")]
            : [("s", "start service"), ("n", "new"), ("e", "edit"), ("q", "quit")]
        screen.append(" " + keys.map { c("1", $0.0) + " " + c("90", $0.1) }.joined(separator: "  "))

        if help { screen = helpScreen(w, rows) }
        lock.lock(); let pv = portsView; lock.unlock()
        if let v = pv { screen = portsScreen(v, w, rows) }
        if let f = form { screen = formScreen(f, w, rows) }

        var frame = "\(Self.esc)H"
        for (i, l) in screen.prefix(rows).enumerated() {
            frame += fit(l, w) + (i < rows - 1 ? "\r\n" : "")
        }
        out(frame)
    }

    private func wrap(_ lines: [String], _ w: Int) -> [String] {
        var outL: [String] = []
        for l in lines {
            // Only plain text wraps; coloured lines are short labels.
            if l.count <= w || l.contains("\u{1B}[90m") { outL.append(l); continue }
            var cur = ""
            var code = ""
            var text = l
            if l.hasPrefix("\u{1B}["), let m = l.firstIndex(of: "m") {
                code = String(l[...m]); text = String(l[l.index(after: m)...]).replacingOccurrences(of: "\u{1B}[0m", with: "")
            }
            for word in text.split(separator: " ") {
                if cur.count + word.count + 1 > w, !cur.isEmpty { outL.append(code + cur); cur = "" }
                cur += (cur.isEmpty ? "" : " ") + word
            }
            if !cur.isEmpty { outL.append(code + cur) }
        }
        return outL
    }

    private func formScreen(_ f: TunnelForm, _ w: Int, _ h: Int) -> [String] {
        var screen = box(f.title, width: w, lines: f.render(self, width: w, height: h - 3), height: h - 2)
        screen.append(f.message.isEmpty ? "" : " " + c(f.messageIsError ? "31" : "33", f.message))
        let keys: [(String, String)] = [("⇥", "next field"), ("⇧⇥", "back"), ("← →", "kind"), ("^u", "clear"), ("^s", "save"), ("esc", "cancel")]
        screen.append(" " + keys.map { c("1", $0.0) + " " + c("90", $0.1) }.joined(separator: "  "))
        return screen
    }

    private func portsScreen(_ v: PortsView, _ w: Int, _ h: Int) -> [String] {
        var lines: [String] = []
        if v.listing.ports.isEmpty { lines.append(c("90", "Nothing to show.")) }
        for (i, p) in v.listing.ports.enumerated() {
            let reach = v.forwarded[p.port].map { c("32", "→ localhost:\($0)") } ?? ""
            let row = fit(String(p.port), 7) + fit(p.localOnly ? "server only" : "open", 13) + fit(p.label ?? "", 24) + reach
            lines.append((i == v.sel ? c("7", "›") : " ") + " " + row)
        }
        lines.append("")
        lines.append(c("90", "↵ forward it to this computer   j k move   any other key closes"))
        return box("On \(v.host) · \(v.name)", width: w, lines: lines, height: min(h, lines.count + 2))
    }

    private func helpScreen(_ w: Int, _ h: Int) -> [String] {
        let lines = [
            "j k ↑ ↓   move               ↵ space   pause or resume",
            "r         reconnect now      p P       pause all, resume all",
            "o         open its web page  t         one test login",
            "f         what's on the server (one login), ↵ to forward a port",
            "n         new tunnel         e         edit",
            "i         trust a new server l         history and ssh output",
            "I         import ~/.ssh/config  d     delete",
            "a         pause or resume the group  u  undo the last delete",
            "c         a shell on its server  S  share a port here (free relay)",
            "U         update Tunnels     q esc     quit",
            "",
            "The anti-ban rules always apply: one key per tunnel, at most 3 logins",
            "per server in 10 minutes, and 2 refused logins stop a tunnel.",
            "",
            c("90", "Press any key."),
        ]
        return box("Keys", width: w, lines: lines, height: min(h, lines.count + 2))
    }
}
