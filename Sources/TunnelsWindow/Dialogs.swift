import CTunnelsGTK
import Foundation
import TunnelsCore

private func tell(_ r: ControlResponse?) { MainWindow.shared.toast(r?.message ?? Service.notRunning) }

/// A line of code with Copy.
func codeLine(_ s: String) -> W {
    css("card row", hbox(8, wide(para(s, "mono s", selectable: true)), iconButton(.copy, "Copy the command", .flat, small: true) { copy(s) }))
}

/// Several lines to type in, or to read.
func textArea(_ s: String, height: Int, mono: Bool = true, editable: Bool = true, _ change: @escaping (String) -> Void = { _ in }) -> (box: W, view: W) {
    let v = tg_text_view(s, editable ? 1 : 0)!
    css(v, editable ? "field" : "log"); if mono { css(v, "mono") }
    let sc = size(tg_scroll(v, 0)!, -1, height)
    on(tg_text_buffer(v), "changed") { change(areaText(v)) }
    return (sc, v)
}
func areaText(_ v: W) -> String {
    let p = tg_text_view_text(v)!
    defer { g_free(p) }
    return String(cString: p)
}

// MARK: Paste an ssh command

func pasteCommand(_ done: ((Tunnel, [String]) -> Void)? = nil) {
    let d = Dialog("Paste an ssh command", width: 560)
    let found = vbox(12)
    var got: SSHCommandParser.Result?
    let ok = button("Fill in the tunnel", nil, .primary) {
        guard let g = got else { return }
        d.close()
        if let done { done(g.tunnel, g.notes) } else { Editor(g.tunnel, isNew: true, notes: g.notes).open() }
    }
    enabled(ok, false)
    func read(_ s: String) {
        got = nil
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        defer { enabled(ok, got != nil) }
        guard !t.isEmpty else { return tg_clear(found) }
        switch SSHCommandParser.parse(t) {
        case .success(let r):
            got = r
            let x = r.tunnel
            var rows = [line("Server", "\(x.user.isEmpty ? "" : x.user + "@")\(x.host)" + (x.port == 22 ? "" : ", port \(x.port)"))]
            if !x.jumpChain.isEmpty { rows.append(line("Through", x.jumpChain.map(\.host).joined(separator: " → "))) }
            rows += x.forwards.map { f in line(f.kind == .local ? "Forward" : f.kind == .remote ? "Reverse" : "SOCKS proxy", ForwardDraft(f).line) }
            fill(found, [card(rows)] + r.notes.map { note($0) })
        case .failure(let e): fill(found, [note(e.description, .bad)])
        }
    }
    let a = textArea("", height: 96, read)
    named(a.view, "Your ssh command")
    d.add(text("Your command", "dim"), a.box, found)
    d.foot(nil, button("Cancel") { d.close() }, ok)
    d.open(focus: a.view)
    // What was just copied is probably it.
    pasted { s in
        if let s, s.trimmingCharacters(in: .whitespaces).hasPrefix("ssh "), areaText(a.view).isEmpty { tg_text_view_set(a.view, s) }
    }
}

// MARK: Test

/// One real login, and where it stopped.
func showTest(_ t: Tunnel) {
    let d = Dialog("Test connection", width: 540)
    let steps = vbox(0), more = vbox(10), left = text("One login, counted toward the limit", "dim s")
    enum S { case waiting, running, ok, failed, skipped }
    let key = t.agent == nil ? tilde(t.keyPath) : t.keyDescription
    var rows: [(String, String, S)] = []
    // Whether there is somewhere to hand ssh a password from, and whether
    // this dialog has added the key with one.
    var keyring = false, added = false
    func draw() {
        fill(steps, [card(rows.map { title, sub, s in
            let look: (Glyph, String) = s == .ok ? (.check, "ok") : s == .failed ? (.alert, "bad") : s == .running ? (.retry, "acc") : (.dots, "off")
            return css("row", hbox(12, badge(look.0, look.1), middle(wide(vbox(1, text(title, "sb"), para(s == .running ? "Checking…" : s == .skipped ? "Not reached" : sub, "dim s"))))))
        })])
    }
    func stop(_ i: Int, _ why: String, _ help: [String] = [], command: String? = nil, _ buttons: W?...) {
        rows[i].1 = why; rows[i].2 = .failed
        for j in rows.indices where j > i { rows[j].2 = .skipped }
        draw()
        let b = hbox(8)
        for x in buttons { if let x { tg_append(b, x) } }
        let run = command.map { [para("On the server, signed in as “\(t.user)”, run this to accept your key:"), codeLine($0)] } ?? []
        fill(more, [help.isEmpty ? nil : text("What to check", "b")] + help.map { para($0) } + run + [b])
    }
    func run() {
        let via = t.jump.map { " through \(Wording.shortHost($0.host))" } ?? ""
        rows = [("Find the server", "", .running), ("Connect", "To \(t.host), port \(t.port)\(via)", .waiting), ("Check the server's identity", "", .waiting), ("Log in with your key", key, .waiting)]
        tg_clear(more)
        draw()
        let first = t.jump?.host ?? t.host, firstPort = t.jump?.port ?? t.port
        background({ (TunnelValidator.resolves(first), !HostKeys.knownFingerprints(host: first, port: firstPort).isEmpty, !HostKeys.knownFingerprints(host: t.host, port: t.port).isEmpty, Keyring.isThere) }) { found, firstKnown, known, there in
            keyring = there
            guard found else {
                return stop(0, "\(first) can't be found. Check the name, and connect to your VPN if it needs one.", ["Is the name spelled right?", "Does it need a VPN, or a jump host?"])
            }
            rows[0].1 = "\(first) found"; rows[0].2 = .ok
            guard firstKnown, known else {
                rows[1].2 = .skipped
                setText(left, "No login was sent")
                let j = !firstKnown || t.jump == nil
                return stop(2, j ? "This computer doesn't know \(Wording.shortHost(first))'s identity yet, so ssh would refuse to connect. Check it once; then Tunnels remembers it." : Wording.hostKeyUnknown(t), [],
                            j ? button("Check its identity", nil, .primary) { d.close(); showTrust(t) } : nil)
            }
            rows[1].2 = .running
            draw()
            Service.shared.ask(ControlRequest(command: "test", tunnel: t), wait: true) { r in
                guard let r else { return stop(1, Service.notRunning) }
                if let l = r.logins { setText(left, "Logins left: " + Wording.loginsLeft(used: l.used, limit: l.limit, freesAt: l.freesAt, now: Date())) }
                let said = r.output ?? []
                let show: W? = said.isEmpty ? nil : button("Show ssh output") { showText("ssh output", said.joined(separator: "\n")) }
                rows[1].2 = .ok
                let same = "Its key matches the one in ~/.ssh/known_hosts"
                let server = "Is the server on, and is port \(t.port) open in its firewall?"
                switch (r.stage ?? "", r.reason ?? "") {
                case ("done", _), ("ssh", "connected"):
                    rows[2].1 = same; rows[2].2 = .ok
                    rows[3].1 = r.message ?? "Logged in"; rows[3].2 = .ok
                    draw()
                    fill(more, [note(added ? "Your key is on the server, and it works." : "It works.", .ok, show)])
                    // One that stopped for the refused key starts again.
                    if added, Service.shared.list.contains(where: { $0.id == t.id && !$0.paused && $0.state == "failed" }) {
                        Service.shared.ask(ControlRequest(command: "reconnect", name: t.name)) { _ in }
                    }
                case ("ssh", "refused"):
                    rows[2].1 = same; rows[2].2 = .ok
                    let pub = t.publicKeyText
                    if let pub, keyring, let h = SavedHost.passwordLogin(for: t), let command = SSHKeys.manualInstallCommand(publicKey: pub) {
                        stop(3, "The server refused \(key) for the user “\(t.user)”.")
                        return offerKey(h, pub, command, show)
                    }
                    let command = pub.flatMap { SSHKeys.manualInstallCommand(publicKey: $0) }
                    stop(3, "The server refused \(key) for the user “\(t.user)”.", ["Is “\(t.user)” the right user name on this server?"]
                         + (command == nil ? ["Is this key's public half in the server's ~/.ssh/authorized_keys?"] : []), command: command,
                         pub.map { p in button("Copy the public key", .copy) { copy(p, toast: "Copied the public key") } }, show)
                case ("ssh", "changed"), ("ssh", "unknown"):
                    stop(2, r.message ?? "", [], button(r.reason == "changed" ? "What changed" : "Check its identity", nil, .primary) { d.close(); showTrust(t) }, show)
                case ("preflight", _), ("loginLimit", _):
                    rows[1].2 = .skipped; rows[2].2 = .skipped
                    stop(3, r.message ?? "")
                    if let path = Wording.lockedKey(of: t, said: r.message ?? "") {
                        let unlock = button("Unlock key…", nil, .primary) {
                            askToUnlock(path) {
                                // The saved tunnel that stopped for this key starts again.
                                if Service.shared.list.contains(where: { $0.id == t.id && !$0.paused && $0.state == "failed" }) {
                                    Service.shared.run("reconnect", t.id.uuidString, quiet: true)
                                }
                                if d.showing { run() }
                            }
                        }
                        fill(more, [codeLine(Wording.keyUnlockCommand(path)), hbox(8, unlock)])
                    }
                case ("timeout", _): stop(1, r.message ?? "", [server], show)
                default: stop(1, r.message ?? "It didn't work.", [server, "Could your address be blocked by the server?"], show)
                }
            }
        }
    }
    /// The server's password, once, instead of a command to carry over.
    func offerKey(_ h: SavedHost, _ pub: String, _ command: String, _ show: W?) {
        let e = tg_password_entry()!
        css(e, "field")
        named(e, "Password of \(t.user)")
        let why = vbox(0), manual = vbox(8)
        var add: W!
        add = button("Add my key", nil, .primary) {
            let p = value(e)
            guard !p.isEmpty else { return }
            // Kept in the keyring's memory, for this one login.
            if let w = Keyring.save(h.keychainAccount, "Tunnels: \(h.address)", p, keep: false) { return fill(why, [note(w, .bad)]) }
            enabled(add, false); enabled(e, false)
            fill(why, [para("Adding your key…", "dim")])
            keyLogin(h, adding: pub) { problem in
                Keyring.forget(h.keychainAccount)
                guard d.showing else { return }
                guard let problem else { added = true; return run() }
                enabled(add, true); enabled(e, true)
                fill(why, [note(problem, .bad)])
            }
        }
        on(e, "activate") { gtk_widget_activate(add) }
        var by: W!
        by = button("Do it by hand instead", nil, .flat) {
            visible(by, false)
            fill(manual, [para("On the server, signed in as “\(t.user)”, run this:"), codeLine(command)])
        }
        fill(more, [text("Add your key to the server", "b"),
                    para("Type the password of “\(t.user)” on \(t.host). Tunnels adds your public key, tests it, and doesn't keep the password."),
                    hbox(8, wide(e), add), why, hbox(8, by, show), manual])
        gtk_widget_grab_focus(e)
    }
    d.add(steps, more)
    d.foot(left, button("Close", nil, .primary) { d.close() })
    d.open()
    run()
}

func showText(_ title: String, _ s: String) {
    let d = Dialog(title, width: 700)
    d.add(textArea(s, height: 380, editable: false).box)
    d.foot(button("Copy", .copy) { copy(s) }, button("Close", nil, .primary) { d.close() })
    d.open()
}

// MARK: Trust

/// Who the server says it is: to check once, or because it changed. A
/// changed key is never accepted for the person.
func showTrust(_ t: Tunnel, then: @escaping () -> Void = {}) {
    let j = t.jump.map { !HostKeys.knownFingerprints(host: $0.host, port: $0.port).isEmpty } ?? true
    let unknown = TunnelManager.unknownServer(of: t)
    guard let server = unknown else { return showChanged(t) }
    // Behind a port here is another computer, which has a name.
    let isPort = ["127.0.0.1", "localhost"].contains(server.host) && t.jump == nil && !t.name.isEmpty && t.name != server.host
    let name = isPort ? SafeText.line(t.name) : Wording.shortHost(server.host)
    let d = Dialog("Is this really \(name)?", width: 560)
    if j, t.jump != nil {
        d.add(para(Wording.hostKeyUnknown(t), selectable: true))
        d.foot(nil, button("Close", nil, .primary) { d.close() })
        return d.open()
    }
    var print: String?
    let box = css("card row", vbox(5, text("Fingerprint", "dim s"), text("Asking \(name)…", "dim")))
    let how = vbox(0), why = vbox(0)
    let ok = button("It matches, trust \(name)", nil, .primary) {
        guard let p = print else { return }
        Service.shared.ask(ControlRequest(command: "trust", tunnel: t, fingerprint: p)) { r in
            guard let r, r.ok else { return fill(why, [note(r?.message ?? Service.notRunning, .bad)]) }
            d.close(); tell(r); then()
        }
    }
    enabled(ok, false)
    // A relay is someone else's server: nobody here can look on it.
    let relay = t.shareRelay != nil
    d.add(para("This computer has never connected to \(isPort ? "\(name), at port \(server.port) here" : server.host). " + (relay ? "It is a public service, so you can't look on the server itself. Compare the fingerprint with another computer that already uses it. If it ever changes, Tunnels stops and tells you."
              : "Compare its fingerprint with the one on the server, or the one its owner or hosting panel shows."), selectable: true),
          box, relay ? nil : text("On the server, run", "dim s"), how, why)
    d.foot(nil, button("Not now") { d.close() }, ok)
    d.open()
    Service.shared.ask(ControlRequest(command: "scan", tunnel: t), wait: true) { r in
        guard let k = r?.hostKeys?.first else {
            fill(box, [text("Fingerprint", "dim s"), para(r?.message ?? Service.notRunning, "bad", selectable: true)])
            return
        }
        print = k.fingerprint
        fill(box, [text("Fingerprint, \(k.type.lowercased())", "dim s"), para(HostKeys.grouped(k.fingerprint), "mono b m", selectable: true)])
        fill(how, relay ? [] : [codeLine("ssh-keygen -lf /etc/ssh/ssh_host_\(k.type.lowercased())_key.pub")])
        fill(why, [note("Asking for the key used one of the \(ServerKey(host: server.host, port: server.port).isPrivate ? 10 : 3) logins allowed every 10 minutes. It will be added to ~/.ssh/known_hosts, as ssh does.")])
        enabled(ok, true)
    }
}

private func showChanged(_ t: Tunnel) {
    let name = Wording.shortHost(t.host)
    let d = Dialog("\(name) has a different identity", width: 560)
    let now = vbox(4, text("Reading…", "dim"))
    let known = HostKeys.knownFingerprints(host: t.host, port: t.port)
    var seen: [String] = []
    d.add(note("Tunnels stopped. This happens when a server is reinstalled, or when someone intercepts the connection. Ask whoever runs \(name) before you go on.", .bad),
          css("card row", vbox(9, text("This computer knows", "dim s"), vbox(4, list: (known.isEmpty ? ["Nothing"] : known.map(HostKeys.grouped)).map { para($0, "mono sb", selectable: true) }),
                               rule(), text("The server sends now", "dim s"), now)),
          text("Once whoever runs the server confirms it, run", "dim s"),
          codeLine("ssh-keygen -R '\(HostKeys.knownHostsName(host: t.host, port: t.port))'"))
    d.foot(button("Copy both", .copy) { copy("Known: " + known.joined(separator: ", ") + "\nNow: " + seen.joined(separator: ", ")) },
           button("Keep it stopped", nil, .primary) { d.close() })
    d.open()
    guard t.jump == nil else { return fill(now, [para("Behind the jump host, so it can't be read from here.", "dim")]) }
    Service.shared.ask(ControlRequest(command: "seen", tunnel: t), wait: true) { r in
        guard let k = r?.hostKeys, !k.isEmpty else { return fill(now, [para(r?.message ?? Service.notRunning, "dim")]) }
        seen = k.map(\.fingerprint)
        fill(now, k.map { para($0.type + "  " + HostKeys.grouped($0.fingerprint), "mono sb bad", selectable: true) })
    }
}

// MARK: Log and history

func showLog(_ id: UUID? = nil) {
    let d = Dialog("Log and history", width: 860, height: 640)
    var at = id ?? Service.shared.list.first?.id
    let left = vbox(0), right = wide(vbox(11)), log = textArea("", height: 230, editable: false)
    let slim = MainWindow.shared.room == .slim
    var last: TunnelDetails?, shownLog = ""
    func names() {
        let c = card(Service.shared.list.map { s in
            let b = pressable(vbox(1, text(s.name, "sb s"), text(StateLook(s).words, "dim xs")), "row tight", name: s.name) { at = s.id; last = nil; names(); load() }
            css(b, "sel", s.id == at)
            return b
        })
        fill(left, [slim ? nil : c])
    }
    func load() {
        guard let id = at else { return }
        Service.shared.ask(ControlRequest(command: "get", name: id.uuidString)) { r in
            guard at == id, let x = r?.details else { return }
            let text0 = x.log.joined(separator: "\n")
            if text0 != shownLog { shownLog = text0; tg_text_view_set(log.view, text0.isEmpty ? "Nothing yet." : text0) }
            guard last?.events != x.events || last?.tunnel.id != x.tunnel.id else { return }
            last = x
            let now = Date(), h = Service.shared.history, sum = h.summary(id, now: now)
            let parts = h.segments(id, now: now, count: 48)
            let bars = canvas(-1, 26) { cr, w, h, _ in
                let p = Style.shared.palette, step = w / Double(parts.count)
                for (i, s) in parts.enumerated() {
                    let high = s == "up" ? h : s == "down" ? h * 0.46 : 5
                    ink(cr, s == "up" ? p.ok : s == "down" ? p.warn : p.off)
                    cairo_rectangle(cr, Double(i) * step, h - high, step - 3, high); cairo_fill(cr)
                }
            }
            named(bars, "Last 24 hours: " + sum.text)
            let looks: (EventKind) -> (Glyph, String) = {
                switch $0 {
                case .connected, .reconnected: return (.check, "ok")
                case .dropped, .waiting: return (.retry, "warn")
                case .refused, .failed: return (.alert, "bad")
                case .paused: return (.pause, "off")
                case .started, .resumed: return (.play, "off")
                }
            }
            let cal = Calendar.current
            let events = x.events.suffix(20).reversed().map { e -> W in
                let l = looks(e.kind)
                let day = cal.isDateInToday(e.date) ? "" : cal.isDateInYesterday(e.date) ? "Yesterday, " : "\(cal.component(.day, from: e.date))/\(cal.component(.month, from: e.date)), "
                return css("row tight", hbox(10, badge(l.0, l.1, 22), wide(para(EventWords.sentence(e), "s", selectable: true)), text(day + clock(e.date), "dim s")))
            }
            g_object_ref(log.box)
            if let p = gtk_widget_get_parent(log.box) { tg_remove(p, log.box) }
            fill(right, [
                hbox(8, wide(text("Last 24 hours", "b")), text(sum.text, "dim s")), bars,
                text("What happened", "b"), events.isEmpty ? para("Nothing since the service started.", "dim s") : card(events),
                hbox(8, wide(text("ssh output", "b")), button("Copy", .copy, small: true) { copy(shownLog, toast: "Copied the log") },
                     button("Save as…", small: true) { pickFile(MainWindow.shared.window, "Save the log", name: x.tunnel.name + ".log", save: true) { p in
                         MainWindow.shared.toast((try? shownLog.write(toFile: p, atomically: true, encoding: .utf8)) == nil ? "It couldn't be saved there." : "Saved") } }),
                log.box])
            g_object_unref(log.box)
        }
    }
    names(); load()
    d.add(slim ? vbox(12, choice(Service.shared.list.map(\.name), at: Service.shared.list.firstIndex { $0.id == at } ?? 0) { i in at = Service.shared.list[i].id; last = nil; load() }, right)
          : hbox(16, top(size(left, 200)), right))
    d.open()
    every(2) { if d.showing { load() }; return d.showing }
}

// MARK: The server's ports

func showPorts(_ t: Tunnel) {
    let name = Wording.shortHost(t.host)
    let d = Dialog("What's on \(name)", width: 560)
    let box = vbox(12)
    func load() {
        fill(box, [note("Asking \(name)…")])
        Service.shared.ask(ControlRequest(command: "ports", name: t.id.uuidString), wait: true) { r in
            guard let l = r?.serverPorts else { return fill(box, [note(r?.message ?? Service.notRunning, .bad)]) }
            let fresh = Set((Service.shared.summary(t.id)?.newPorts ?? []).map(\.port))
            let rows = l.ports.sorted { $0.port < $1.port }.map { p -> W in
                let has = (Service.shared.tunnel(t.id) ?? t).forwards.first { $0.kind == .local && $0.targetPort == p.port && Wording.isLocal($0.targetHost) }
                let sub = p.container.map { "In a container, \($0)" } ?? (p.localOnly ? "Only the server itself reaches it" : "Open on the server's network too")
                return line(":\(p.port) \(p.process ?? p.image ?? "")", sub, fresh.contains(p.port) ? tag("New", on: true) : nil,
                            has.map { text("On localhost:\($0.listenPort)", "ok sb s") } ?? button("Forward") {
                                Service.shared.ask(ControlRequest(command: "forward", name: t.id.uuidString, port: p.port)) { r in tell(r); if r?.ok == true { after(0.4, load) } }
                            })
            }
            fill(box, [rows.isEmpty ? note("Nothing listens there, as far as this user can see.") : card(rows), note(r?.message ?? "")])
        }
    }
    d.add(box)
    d.foot(button("Refresh", .retry) { load() }, button("Done", nil, .primary) { d.close() })
    d.open()
    load()
}

// MARK: Welcome

func welcomeIfNew() {
    guard Service.shared.tried, !WindowSettings.shared.welcomed else { return }
    WindowSettings.shared.welcomed = true
    if Service.shared.running, Service.shared.list.isEmpty, !SSHConfig.load().hostAliases.isEmpty { showWelcome() }
}

func showWelcome() {
    WindowSettings.shared.welcomed = true
    let d = Dialog("Welcome to Tunnels", width: 600)
    let list = vbox(12)
    struct Found { var alias: String, detail: String, state: String, usable: Bool, jump: Bool }
    var found: [Found] = [], picked = Set<String>()
    let go = button("Continue", nil, .primary) {
        d.close()
        let queue = found.map(\.alias).filter(picked.contains)
        func next(_ i: Int) {
            guard i < queue.count else { return }
            let (t, notes) = SSHConfig.load().tunnel(from: queue[i])
            Editor(t, isNew: true, notes: notes) { after(0.25) { next(i + 1) } }.open()
        }
        after(0.25) { next(0) }
    }
    func count() {
        enabled(go, !picked.isEmpty)
        tg_button_child(go, tg_label(picked.isEmpty ? "Continue" : "Continue with \(picked.count) server\(picked.count == 1 ? "" : "s")"))
    }
    let title = para("Bring in the servers you already use", "b xl")
    tg_label_center(title)
    d.add(center(css("acc", drawn(.tunnel, 52))), title, center(text("Found in ~/.ssh/config. Tunnels reads this file and never changes it.", "dim s")), list,
          note("Tick the ones to make a tunnel to, and say what to reach on each. All of them are on the Terminal page already. Your tunnels run in the background, also with this window closed."))
    d.foot(button("Start from scratch") { d.close(); after(0.25) { editTunnel() } }, go)
    count()
    d.open()
    background({ () -> [Found] in
        let c = SSHConfig.load()
        return c.hostAliases.map { a in
            let r = c.resolve(a)
            var s = "Ready", ok = true
            if r.identityAgent == nil {
                if let k = r.identityFile, TunnelValidator.keyProblem(k) == nil { if KeyInspector.isEncrypted(path: k) { s = "Key has a passphrase" } } else { s = "Needs a key"; ok = false }
            }
            return Found(alias: a, detail: "\(r.user)@\(r.hostName)" + (r.port == 22 ? "" : ", port \(r.port)") + (r.proxyJump.map { ", through \($0)" } ?? ""), state: s, usable: ok, jump: r.proxyJump != nil)
        }
    }) { f in
        found = f
        if f.count <= 4 { picked = Set(f.filter(\.usable).map(\.alias)) }
        count()
        fill(list, [f.isEmpty ? note("No servers are in ~/.ssh/config yet.") : card(f.map { h in
            let c = checkbox(nil, picked.contains(h.alias)) { v in if v { picked.insert(h.alias) } else { picked.remove(h.alias) }; count() }
            named(c, h.alias)
            enabled(c, h.usable)
            return line(h.alias, h.detail, left: middle(c), h.jump ? tag("Jump host") : nil, tag(h.state))
        })])
    }
}

// MARK: Import and export

func exportTunnels() {
    let list = Service.shared.tunnels
    guard !list.isEmpty else { return MainWindow.shared.toast("There are no tunnels to export yet.") }
    pickFile(MainWindow.shared.window, "Export tunnels", name: "tunnels-export.json", save: true) { p in
        do {
            try TunnelStore.export(list, to: URL(fileURLWithPath: p))
            MainWindow.shared.toast("Exported \(list.count) tunnel\(list.count == 1 ? "" : "s"). Keys stay here: only their paths are in the file.")
        } catch { MainWindow.shared.toast("\(error)") }
    }
}

func importTunnels() {
    pickFile(MainWindow.shared.window, "Import tunnels") { p in
        let list: [Tunnel]
        do { list = try TunnelStore.importTunnels(from: URL(fileURLWithPath: p)) } catch { return MainWindow.shared.toast("\(error)") }
        background({ () -> (Int, String?) in
            var n = 0, problem: String?
            for t in list {
                var t = t
                t.paused = true
                let r = try? ControlClient().send(ControlRequest(command: "add", tunnel: t))
                if r?.ok == true { n += 1 } else { problem = r?.message ?? Service.notRunning }
            }
            return (n, problem)
        }) { n, problem in
            MainWindow.shared.toast((n > 0 ? "Imported \(n) tunnel\(n == 1 ? "" : "s"), paused. Check them, then resume. " : "") + (problem ?? ""))
        }
    }
}

// MARK: Shortcuts

func showShortcuts() {
    let d = Dialog("Keyboard shortcuts", width: 560)
    shortcutCards().forEach { d.add($0) }
    d.open()
}

/// Keys that work while another app is in front. The desktop holds them: on
/// Omarchy the installers bind them, elsewhere the person does.
private func fromAnyApp() -> [W] {
    let config = ProcessInfo.processInfo.environment["XDG_CONFIG_HOME"].flatMap { $0.isEmpty ? nil : $0 } ?? NSHomeDirectory() + "/.config"
    let bound = (try? String(contentsOfFile: config + "/hypr/bindings.lua", encoding: .utf8))?
        .split(whereSeparator: \.isNewline).filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("--") }.joined(separator: "\n") ?? ""
    var keys: [(String, String)] = []
    if bound.contains("SUPER + CTRL + U\", \"Tunnels\"") { keys.append(("The Tunnels panel", "Super Ctrl U")) }
    if bound.contains("tunnels-app' --find") { keys.append(("Connect or find", "Super Ctrl Alt K")) }
    if bound.contains("tunnels-app' --quick-share") { keys.append(("Quick share", "Super Ctrl Alt S")) }
    var out: [W] = [text("From any app", "b")]
    if !keys.isEmpty { out.append(card(keys.map { a, k in css("row tight", hbox(8, wide(text(a)), keycap(k))) })) }
    let unbound = [("Connect or find", "tunnels-app --find"), ("Quick share", "tunnels-app --quick-share")].filter { name, _ in !keys.contains { $0.0 == name } }
    if !unbound.isEmpty {
        out.append(para("To open these from any app, give each command a key in your desktop's keyboard settings.", "dim s"))
        out += unbound.flatMap { name, command in [text(name, "s"), codeLine(command)] }
    }
    return [vbox(6, list: out)]
}

func shortcutCards() -> [W] {
    func part(_ title: String, _ l: [(String, String)]) -> W {
        vbox(6, text(title, "b"), card(l.map { a, k in css("row tight", hbox(8, wide(text(a)), keycap(k))) }))
    }
    return fromAnyApp() + [part("In this window", [("Connect or find", "Ctrl Shift K"), ("New session", "Ctrl Shift T"), ("Hide or show the sidebar", "F9")]),
          part("Outside a terminal", [("New tunnel", "Ctrl N"), ("Tunnels, Terminal, Snippets, Shared links", "Ctrl 1 to 4"), ("Quick share", "Ctrl Shift S"), ("Settings", "Ctrl ,"), ("Close the window", "Ctrl W"), ("Quit", "Ctrl Q")]),
          part("In a session", [("Copy and paste", "Ctrl Shift C, V"), ("Find in what it printed", "Ctrl Shift F"), ("Split right, split down", "Ctrl Shift D, E"), ("Next pane", "Ctrl Shift arrows"),
                                ("Previous and next command", "Ctrl Shift ↑ ↓ in one pane"), ("Files", "Ctrl Shift O"), ("Snippets", "Ctrl Shift S"), ("Close the pane", "Ctrl Shift W"), ("Bigger, smaller, usual text", "Ctrl + − 0")])]
}
