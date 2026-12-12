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
    let me = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath().path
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
    private var dirty = true

    private var selected = 0
    private var selectName: String?
    private var details: TunnelDetails?
    private var detailsFor: UUID?
    private var message = ""
    private var messageIsError = false
    private var confirmDelete: UUID?
    private var showHelp = false
    private var original = termios()

    private var startAction: String?

    init(select: String?, start: String? = nil) { selectName = select; startAction = start }

    func run() -> Never {
        enterScreen()
        startWatching()
        switch startAction {
        case "new": suspended { newTunnel() }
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

    enum Key: Equatable { case char(Character), up, down, enter, esc, other }

    private func readKey(timeoutMs: Int32) -> Key? {
        var p = pollfd(fd: 0, events: Int16(POLLIN), revents: 0)
        guard poll(&p, 1, timeoutMs) > 0 else { return nil }
        var buf = [UInt8](repeating: 0, count: 16)
        let n = read(0, &buf, buf.count)
        guard n > 0 else { return nil }
        let bytes = Array(buf[0..<n])
        if bytes == [27] { return .esc }
        if bytes.count >= 3 && bytes[0] == 27 && (bytes[1] == 91 || bytes[1] == 79) {
            switch bytes[2] {
            case 65: return .up
            case 66: return .down
            default: return .other
            }
        }
        if bytes[0] == 13 || bytes[0] == 10 { return .enter }
        if bytes[0] == 3 { return .char("q") } // Ctrl-C
        if let s = String(bytes: bytes, encoding: .utf8), let c = s.first { return .char(c) }
        return .other
    }

    // MARK: Data

    private func startWatching() {
        let t = Thread { [self] in
            while true {
                do {
                    try ControlClient().watch { r in
                        lock.lock()
                        tunnels = r.tunnels ?? []
                        running = true
                        if let name = selectName, let i = tunnels.firstIndex(where: { $0.name.lowercased() == name.lowercased() }) {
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
                    tunnels = TunnelStore().load().tunnels.map {
                        TunnelSummary(id: $0.id, name: $0.name, paused: $0.paused, status: $0.paused ? "Paused" : "Not running",
                                      description: Wording.describe($0), state: "stopped", route: Wording.route($0), kind: Wording.kind($0))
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

    private func send(_ req: ControlRequest) {
        DispatchQueue.global().async { [self] in
            guard let r = try? ControlClient().send(req) else { say("\(serviceName) is not running. Press s to start it.", error: true); return }
            if let m = r.message { say(m, error: !r.ok) }
        }
    }

    // MARK: Keys

    /// False to quit.
    private func handle(_ key: Key) -> Bool {
        if showHelp { showHelp = false; return true }
        let t = current
        if let pending = confirmDelete {
            confirmDelete = nil
            if key == .char("y") || key == .char("Y") { send(ControlRequest(command: "remove", name: pending.uuidString)) } else { say("Kept it.") }
            return true
        }
        switch key {
        case .char("q"), .esc: return false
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
        case .char("p"): send(ControlRequest(command: "pause-all"))
        case .char("P"): send(ControlRequest(command: "resume-all"))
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
            suspended { newTunnel() }
        case .char("I"):
            suspended { importHosts() }
        case .char("e"):
            if let t { suspended { _ = runAttached(selfPath, ["edit", t.id.uuidString]); pause() } }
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
        case .char("?"): showHelp = true
        default: break
        }
        return true
    }

    private var isRunning: Bool { lock.lock(); defer { lock.unlock() }; return running }

    private let selfPath = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath().path

    private func pause() {
        print("\nPress Enter to go back.", terminator: "")
        fflush(stdout)
        _ = readLine()
    }

    /// The new-tunnel form, as plain prompts in the terminal.
    private func newTunnel() {
        func ask(_ q: String, _ def: String = "") -> String {
            print(def.isEmpty ? "\(q): " : "\(q) [\(def)]: ", terminator: "")
            fflush(stdout)
            let a = (readLine() ?? "").trimmingCharacters(in: .whitespaces)
            return a.isEmpty ? def : a
        }
        print("\u{1B}[1;34mNew tunnel\u{1B}[0m\n")
        print("Paste the ssh command you'd use, or press Enter to fill in the fields.")
        let pasted = ask("ssh command")
        var command = pasted
        let name = ask("Name")
        if command.isEmpty {
            let kind = ask("Kind: (f)orward, (r)everse or (s)ocks", "f").lowercased()
            let server = ask("Server, as user@host or user@host:port")
            let defaultKey = ["id_ed25519", "id_ecdsa", "id_rsa"].map { NSHomeDirectory() + "/.ssh/" + $0 }
                .first { FileManager.default.fileExists(atPath: $0) }.map { $0.replacingOccurrences(of: NSHomeDirectory(), with: "~") } ?? ""
            let key = ask("Key", defaultKey)
            let jump = ask("Jump host (optional)")
            var forward = ""
            switch kind.first {
            case "r":
                let remote = ask("Port to open on the server", "8080")
                let local = ask("Send it to, on this computer", "localhost:3000")
                forward = "-R \(remote):\(local.contains(":") ? local : "localhost:" + local)"
            case "s":
                forward = "-D " + ask("Local SOCKS port", "1080")
            default:
                let local = ask("Port on this computer", "9443")
                let remote = ask("To, as seen from the server", "localhost:\(local)")
                forward = "-L \(local):\(remote.contains(":") ? remote : "localhost:" + remote)"
            }
            var hostPart = server
            var portPart = ""
            if let colon = server.lastIndex(of: ":"), !server.contains("]"), Int(server[server.index(after: colon)...]) != nil {
                hostPart = String(server[..<colon]); portPart = " -p " + server[server.index(after: colon)...]
            }
            command = "ssh \(forward)" + (key.isEmpty ? "" : " -i \(shellQuote(key))") + portPart
                + (jump.isEmpty ? "" : " -J \(shellQuote(jump))") + " \(shellQuote(hostPart))"
        }
        print("")
        var argv = ["add"]
        if !name.isEmpty { argv.append(name) }
        argv += ["--", command]
        _ = runAttached(selfPath, argv)
        pause()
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
    private func c(_ code: String, _ s: String) -> String { "\(Self.esc)\(code)m\(s)\(Self.esc)0m" }

    /// Cuts or pads `s` (which may hold colour codes) to `w` visible columns.
    private func fit(_ s: String, _ w: Int) -> String {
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
        default: return "90"
        }
    }

    private func glyph(for state: String?) -> String {
        switch state {
        case "up": return "●"
        case "waiting", "connecting", "offline": return "◌"
        case "failed": return "!"
        case "paused": return "‖"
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
        lock.unlock()
        if isUp, list.indices.contains(sel) { fetchDetails(list[sel].id) }

        var screen: [String] = []
        let upCount = list.filter { $0.state == "up" }.count
        let title = isUp ? "Tunnels · \(upCount) up of \(list.count)" : "Tunnels · \(serviceName) is not running"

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
        for (i, s) in list.enumerated() {
            let col = color(for: s.state)
            var row = c(col, glyph(for: s.state)) + " " + fit(s.name, nameW) + "  " + c("90", fit(s.kind ?? "", kindW)) + "  "
                + fit(s.route ?? s.description, routeW) + "  " + c(col, liveStatus(s))
            if i == sel { row = "\(Self.esc)7m" + fit(row.replacingOccurrences(of: "\(Self.esc)0m", with: "\(Self.esc)0m\(Self.esc)7m"), w - 4) }
            lines.append(row)
        }
        let listH = min(max(5, list.count + 3), max(5, rows / 2))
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
        if !msg.isEmpty { screen.append(" " + c(msgErr ? "31" : "33", msg)) } else { screen.append("") }
        let keys: [(String, String)] = isUp
            ? [("j/k", "move"), ("↵", "pause/resume"), ("r", "reconnect"), ("o", "open"), ("n", "new"), ("e", "edit"),
               ("t", "test"), ("i", "trust"), ("l", "log"), ("d", "delete"), ("?", "help"), ("q", "quit")]
            : [("s", "start service"), ("n", "new"), ("e", "edit"), ("q", "quit")]
        screen.append(" " + keys.map { c("1", $0.0) + " " + c("90", $0.1) }.joined(separator: "  "))

        if help { screen = helpScreen(w, rows) }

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

    private func helpScreen(_ w: Int, _ h: Int) -> [String] {
        let lines = [
            "j k ↑ ↓   move               ↵ space   pause or resume",
            "r         reconnect now      p P       pause all, resume all",
            "o         open its web page  t         one test login",
            "n         new tunnel         e         edit in $EDITOR",
            "i         trust a new server l         history and ssh output",
            "I         import ~/.ssh/config  d     delete",
            "q esc     quit",
            "",
            "The anti-ban rules always apply: one key per tunnel, at most 3 logins",
            "per server in 10 minutes, and 2 refused logins stop a tunnel.",
            "",
            c("90", "Press any key."),
        ]
        return box("Keys", width: w, lines: lines, height: min(h, lines.count + 2))
    }
}
