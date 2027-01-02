import CTunnelsGTK
import Foundation
import TunnelsCore

/// What the service says about the paired Macs, and the changes to them. The
/// service holds the connections; the window never logs in anywhere itself,
/// except to pair.
final class MacLinks {
    static let shared = MacLinks()

    private(set) var macs: [ConnectStatus] = []
    /// The pairings as they are saved, for the keys and the date.
    private(set) var saved: [UUID: ConnectFile.PairedMac] = [:]
    /// Why nothing can connect, such as damaged settings.
    private(set) var problem: String?
    /// The fingerprints of a Mac's key and of ours for it.
    private(set) var keys: [UUID: (its: String, own: String)] = [:]
    private var answers: [ConnectService: Bool] = [:]
    private var looked = Date.distantPast
    private var asking = false, ticks = 0
    /// The service has answered: until then nobody knows if there is a Mac.
    private(set) var loaded = false

    private var onPage: Bool { MainWindow.shared.page == .connect && MainWindow.shared.isShown }

    func start() {
        Service.shared.onChange.append { [self] in if !loaded { look() } }
        look()
        every(1) { [self] in
            ticks += 1
            if onPage || ticks % 10 == 0 { look() }
            return true
        }
    }

    /// Whether the services answer is looked at only now and then: each look
    /// is a connection that the service sees, and may log.
    func look() {
        guard !asking, Service.shared.running else { return }
        asking = true
        let probe = onPage && Date().timeIntervalSince(looked) > 30
        if probe { looked = Date() }
        Service.shared.ask(ControlRequest(command: probe ? "connect-status" : "connect-list")) { [self] r in
            asking = false
            took(r)
        }
    }

    private func took(_ r: ControlResponse?) {
        guard let r else { return }
        guard r.ok, let l = r.connect else {
            macs = []
            loaded = true
            problem = r.message ?? "Update the Tunnels service too: this window is newer."
            return MainWindow.shared.refresh()
        }
        problem = nil
        for m in l { for s in m.services { if let a = s.answers { answers[s.service] = a } } }
        let known = saved
        // The file is read only after the service could read it, so that the
        // service is the one to say what is wrong with it.
        background({ () -> ([UUID: ConnectFile.PairedMac], [UUID: (its: String, own: String)]) in
            let f = l.isEmpty ? [] : (try? ConnectStore().load())?.macs ?? []
            var k: [UUID: (its: String, own: String)] = [:]
            for m in f where known[m.id]?.hostKey != m.hostKey {
                k[m.id] = (Pairing.fingerprint(of: m.hostKey) ?? "", Pairing().ownFingerprint(m.id) ?? "")
            }
            return (Dictionary(f.map { ($0.id, $0) }) { a, _ in a }, k)
        }) { [self] f, k in
            saved = f
            keys.merge(k) { $1 }
            macs = l
            loaded = true
            MainWindow.shared.refresh()
        }
    }

    func answers(_ s: ConnectService) -> Bool? { answers[s] }

    /// Saves a change, then has the service apply it.
    func change(_ f: @escaping () throws -> Void) {
        background({ () -> String? in
            do { try f(); return nil } catch { return Wording.connectSettings(error) }
        }) { [self] p in
            if let p { MainWindow.shared.toast(p); MainWindow.shared.pane.update(force: true) }
            looked = .distantPast
            tell("connect-reload")
        }
    }

    func tell(_ command: String, _ id: UUID? = nil) {
        Service.shared.ask(ControlRequest(command: command, name: id?.uuidString)) { [self] r in
            if let r { took(r) } else { MainWindow.shared.toast(Service.notRunning) }
        }
    }

    /// For the sidebar: the worst of them.
    var hint: String {
        if problem != nil || macs.contains(where: { $0.state == "failed" }) { return "!" }
        if macs.isEmpty { return "" }
        if macs.contains(where: { $0.state == "up" }) { return "On" }
        return macs.allSatisfy { $0.state == "paused" } ? "Off" : "…"
    }
}

/// One computer used from another: what this one uses of others, and what
/// others use of this one.
final class ConnectPage: Pane {
    private enum Pick: Equatable { case out(UUID), here(IncomingService.ID) }
    static weak var current: ConnectPage?
    private var picked: Pick?
    private var opened = false
    /// The service in the panel.
    private var showing: IncomingService.ID?
    private var links: MacLinks { .shared }
    private var receive: Receive { .shared }
    private var slim: Bool { MainWindow.shared.room == .slim }

    override var windowTitle: String { "Connect" }

    override func content() -> String {
        let l = links.macs.map { m -> String in
            var m = m
            m.status = "" // only moves with the clock
            return "\(m) \(m.services.map { links.answers($0.service) })"
        }
        return "\(links.loaded) \(Service.shared.running) \(Service.shared.tried) \(l) \(links.saved.count) \(links.problem ?? "") \(String(describing: picked)) \(opened) \(receive.signature) \(AI.shared.version)"
    }

    override func focus() { ConnectPage.current = self; links.look(); receive.look() }

    /// Shows a computer that uses this one, for its explanation.
    func pick(computer id: UUID) { pick(.out(id)) }

    private func now(_ id: UUID) -> ConnectStatus? { links.macs.first { $0.id == id } }

    private static func look(_ m: ConnectStatus) -> (glyph: Glyph, tone: String, words: String) {
        switch m.state {
        case "up": return (.check, "ok", "Connected" + (m.upSince.map { " for " + Wording.duration(max(0, Date().timeIntervalSince1970 - $0)) } ?? ""))
        case "failed": return (.alert, "bad", "Stopped")
        case "paused": return (.pause, "off", "Off")
        case "offline": return (.offline, "off", "Waiting for the network")
        case "waiting": return (.retry, "warn", m.status)
        default: return (.retry, "warn", "Connecting…")
        }
    }

    override func build() {
        let win = MainWindow.shared
        ConnectPage.current = self
        guard Service.shared.running else { return fill(root, [win.bar(windowTitle), Service.shared.tried ? serviceStopped() : vspacer()]) }
        let n = receive.now, all = n.computers.flatMap { n.list($0) }
        showing = nil
        var side: (title: String, make: () -> W)?
        var shown: UUID?
        func outOne(_ m: ConnectStatus) {
            shown = m.id
            side = (m.name, { [self] in
                guard let k = AI.shared.talks[m.id] else { return details(m) }
                return AI.shared.panel(k.explain.report.facts.tunnel, k, bare: slim)
            })
        }
        func hereOne(_ s: IncomingService) {
            if let c = n.computers.first(where: { $0.id == s.id.computer }) { side = (s.service.name, { [self] in details(s, c) }); showing = s.id }
        }
        switch picked {
        case .out(let id)?: links.macs.first { $0.id == id }.map(outOne)
        case .here(let id)?: all.first { $0.id == id }.map(hereOne)
        case nil: break
        }
        if slim, opened, let one = side {
            return fill(root, [win.bar(one.title, back: { [self] in opened = false; update(force: true) }, find: false), keptScroll(pad(one.make(), 4, 16, 16, 16))])
        }
        if side == nil { if let s = all.first { hereOne(s) } else if let m = links.macs.first { outOne(m) } }

        let total = n.computers.count + links.macs.count, used = n.on || !n.computers.isEmpty
        let pair = total == 0 && !n.on ? nil : slim ? iconButton(.plus, "Pair a computer", .primary) { pairComputer() } : button("Pair a computer…", .plus, .primary) { pairComputer() }
        let more = used ? menuButton(.dots, "More", .soft) { [self] in receive.menu() } : nil
        if let more { gtk_widget_set_name(more, "more") }
        let bar = win.bar(windowTitle, slim || total == 0 ? "" : "\(total) computer\(total == 1 ? "" : "s")", find: !slim, more, pair)
        guard links.loaded, receive.loaded else { return fill(root, [bar, vspacer()]) }
        let notes = [links.problem, receive.problem, n.problem].compactMap { $0 }
        if total == 0, !n.on, notes.isEmpty { return fill(root, [bar, keptScroll(firstTime())]) }

        let list = vbox(8, list: notes.map { note($0, .bad) })
        if n.asking == nil, receive.waiting != nil, let until = n.invitedUntil {
            let time = DateFormatter.localizedString(from: until, dateStyle: .none, timeStyle: .short)
            tg_append(list, note("Your invitation is waiting for the other computer, until \(time).", .warn,
                                 hbox(8, button("Show it") { invite() }, button("Cancel it") { [self] in receive.cancelWaiting() })))
        }
        if let r = n.asking {
            tg_append(list, note("\(SafeText.line(r.name)) used your invitation and waits for your answer.", .warn, button("Answer…", nil, .primary) { [self] in receive.answer() }))
        }
        if used {
            tg_append(list, text("Computers you use from here", "b m"))
            tg_append(list, strip(n))
            for c in n.computers { tg_append(list, group(c, n)) }
            if n.computers.isEmpty { tg_append(list, para("No computer is paired yet, so nobody can log in.", "dim s")) }
        }
        if !links.macs.isEmpty {
            tg_append(list, pad(text("Computers that use this one", "b m"), used ? 14 : 0, 0, 0, 0))
            for m in links.macs { tg_append(list, section(m)) }
            tg_append(list, para("Turning a service off stops it at once. Nothing else here can be opened from there.", "dim s"))
        }
        let left = wide(keptScroll(pad(list, 6, slim ? 14 : 18, 18, slim ? 14 : 20)))
        guard !slim, let one = side else { return fill(root, [bar, left]) }
        // An explanation scrolls by itself, and needs more room.
        let talks = shown.map { AI.shared.talks[$0] != nil } ?? false
        fill(root, [bar, tall(hbox(0, left, pad(size(css("panel", vbox(0, tall(talks ? one.make() : tg_scroll(one.make(), 0)))), talks ? 372 : 312), 4, 18, 18, 0)))])
    }

    private func pick(_ p: Pick) { picked = p; opened = true; update(force: true) }

    // MARK: The first time

    private func firstTime() -> W {
        func way(_ g: Glyph, _ title: String, _ words: String, _ who: String, _ b: W) -> W {
            let x = card([tall(pad(vbox(10, start(badge(g, "acc", 40)), para(title, "b m"), para(words, "dim"), vspacer(), para(who), b), 18, 18, 18, 18))])
            gtk_widget_set_size_request(x, 240, -1)
            return wide(x)
        }
        let a = way(.here, "Use another computer from here", "Its SSH, databases and web apps appear on 127.0.0.1 here, as if they ran on this computer.",
                    "You make an invitation here and paste it there.", button("Make an invitation…", nil, .primary) { invite() })
        let b = way(.laptop, "Let another computer use this one", "Choose what it may reach: SSH, a database, a web app. It gets nothing else, and no port opens here.",
                    "You paste an invitation made there.", button("Paste an invitation…", nil, .primary) { pasteInvitation() })
        let title = para("Use one computer from another", "b xl"), words = para("Between two Linux computers, two Macs, or one of each. The computer you want to use connects out to the other one, so nothing has to open on it.", "dim")
        let foot = para("Off until you use it. You approve every computer by its key.", "dim s")
        for l in [title, words, foot] { tg_label_center(l); center(l) }
        let two = slim ? vbox(12, a, b) : hbox(18, a, b)
        if !slim { gtk_box_set_homogeneous(tg_box(two), 1) }
        return tall(middle(pad(vbox(20, vbox(8, title, center(size(words, slim ? -1 : 560))), center(size(two, slim ? -1 : 760)), foot), 10, 20, 30, 20)))
    }

    // MARK: Computers used from here

    private func strip(_ n: Incoming.Snapshot) -> W {
        let place = "\(SSHCommandBuilder.bracket(n.address)):\(n.port)"
        let look: (Glyph, String, String, String)
        switch n.receiver {
        case _ where !n.on: look = (.pause, "off", "Other computers can't connect", n.computers.isEmpty ? "It is off." : "It is off. Paired computers connect again when you turn it on.")
        case .listening(let a, _): look = (.here, "acc", "Other computers can reach \(a)", Wording.reachLine(n.address, everyNetwork: n.everyNetwork) + ". Only a key you approved gets in.")
        case .starting, .off: look = (.retry, "warn", "Starting…", place)
        case .waiting(_, let p), .failed(let p): look = (.alert, "bad", "Not listening on \(place)", p)
        }
        let sw = toggle(n.on, "Let approved computers connect") { [self] on in receive.send(on ? "on" : "off") }
        gtk_widget_set_name(sw, "receive")
        let change = button("Change…") { reach() }
        gtk_widget_set_name(change, "reach")
        return card([css("row", hbox(12, badge(look.0, look.1), middle(wide(vbox(2, para(look.2, "sb"), para(look.3, "dim s")))), change, sw))])
    }

    private func group(_ c: ConnectFile.PairedComputer, _ n: Incoming.Snapshot) -> W {
        let up = n.connected.contains(c.id), name = SafeText.line(c.name)
        let seen = up ? "Connected" : c.lastSeen.map { "Last seen " + Wording.lastUsed($0, now: Date()).lowercased() } ?? "Not connected yet"
        let more = menuButton(.dots, "More for \(name)") { [self] in receive.menu(c) }
        gtk_widget_set_name(more, "morec:" + c.id.uuidString)
        let l = n.list(c)
        return vbox(4, hbox(8, text(name, "b"), text(seen, up ? "ok s" : "dim s"), spacer(), more),
                    n.twice.contains(c.id) ? note(Wording.loggedInTwice(c.name), .bad) : nil,
                    n.encryptionNote(c).map { note($0, .warn) },
                    l.isEmpty ? card([css("row", para("It offers nothing yet. Add a service on \(name), under Connect.", "dim"))]) : card(l.map { row($0, c) }))
    }

    private static func look(_ l: IncomingService.Look) -> (Glyph, String) {
        switch l {
        case .available: return (.check, "ok")
        case .checking: return (.retry, "warn")
        case .noAnswer, .refused: return (.alert, "bad")
        case .notConnected: return (.offline, "off")
        case .asks: return (.bell, "warn")
        case .off: return (.pause, "off")
        }
    }

    private func row(_ s: IncomingService, _ c: ConnectFile.PairedComputer) -> W {
        let look = Self.look(s.look), v = s.service, name = SafeText.line(v.name), id = "\(c.id):\(v.name)"
        let there = v.isLocal ? "Port \(v.port) on \(SafeText.line(c.name))" : "\(v.host), port \(v.port), through \(SafeText.line(c.name))"
        let words = Wording.incomingLook(s.look)
        let b = wide(pressable(hbox(12, badge(look.0, look.1), middle(wide(vbox(1, text(name, "sb"), para(s.localPort.map { "127.0.0.1:\($0)" } ?? there, "dim s")))),
                                    middle(text(words, "sb s " + (look.1 == "off" ? "dim" : look.1)))), name: "\(name) on \(SafeText.line(c.name)), \(words)") { [self] in pick(.here(s.id)) })
        gtk_widget_set_name(b, "svc:" + id)
        let sw = toggle(s.localPort != nil, "Use \(name) of \(SafeText.line(c.name))") { [self] on in receive.set(s, on: on) }
        gtk_widget_set_name(sw, "take:" + id)
        enabled(sw, s.canAllow)
        if !s.canAllow { help(sw, "It can be turned on while \(SafeText.line(c.name)) is connected") }
        return css(s.id == showing && !slim ? "row sel" : "row", hbox(12, b, sw))
    }

    private func details(_ s: IncomingService, _ c: ConnectFile.PairedComputer) -> W {
        let look = Self.look(s.look), v = s.service, name = SafeText.line(c.name), up = s.look == .available
        let out = vbox(13, hbox(10, badge(look.0, look.1, 40), wide(middle(vbox(1, para("\(SafeText.line(v.name)) on \(name)", "b m"), text(Wording.incomingLook(s.look), "sb s \(look.1 == "off" ? "dim" : look.1)"))))))
        if let p = s.localPort {
            let first: W, second: W?, third: W
            if s.isSSH {
                let host = Hosts.shared.list().all.first { ["127.0.0.1", "localhost"].contains($0.server.host) && $0.server.port == p }
                first = button("Open Terminal", .terminal, .primary) {
                    if let host { return connect(.host(host)) }
                    // The first time its own identity is checked and the login
                    // is chosen, as for any new server.
                    var h = SavedHost(host: "127.0.0.1", port: p, user: "", identity: Hosts.shared.firstKey)
                    h.label = name
                    connect(.command(h))
                }
                second = host.map { h in button("Files", .folder) { Sessions.shared.openFiles(Sessions.shared.live(on: h.id) ?? Sessions.shared.open(h)) } }
                if let second { enabled(second, up) }
                third = button("Copy command", .copy) { copy("ssh -p \(p) " + (host.map { $0.server.user.isEmpty ? "" : $0.server.user + "@" } ?? "") + "127.0.0.1", toast: "Copied the ssh command") }
                enabled(first, up)
            } else {
                first = button("Copy address", .copy, .primary) { copy("127.0.0.1:\(p)", toast: "Copied 127.0.0.1:\(p)") }
                second = nil
                third = button("Open in the browser", .open) { openLink("http://127.0.0.1:\(p)") }
                enabled(third, up)
            }
            tg_append(out, first)
            tg_append(out, hbox(6, second.map(wide), wide(third)))
        }
        if let h = Wording.incomingHelp(s, on: c.name) { tg_append(out, note(h, look.1 == "bad" ? .bad : look.1 == "warn" ? .warn : .info)) }
        tg_append(out, rule())
        let f = vbox(6)
        if let p = s.localPort {
            let b = button("Change…", nil, .link) { [self] in receive.changePort(s, c) }
            gtk_widget_set_name(b, "port")
            tg_append(f, fact("Here", "127.0.0.1:\(p)", b))
        }
        tg_append(f, fact("Leads to", v.isLocal ? "port \(v.port) on \(name)" : "\(SSHCommandBuilder.bracket(v.host)):\(v.port), through \(name)"))
        tg_append(f, fact("Paired", day(c.pairedAt)))
        tg_append(f, fact("Its key", HostKeys.grouped(c.fingerprint), tone: "mono"))
        tg_append(out, f)
        if s.isSSH { tg_append(out, para("SSH stays encrypted from this computer to \(name). Tunnels passes it on and can't read it.", "dim s")) }
        tg_append(out, button("Revoke \(name)…", nil, .danger) { [self] in receive.revoke(c) })
        return out
    }

    // MARK: Computers that use this one

    private func section(_ m: ConnectStatus) -> W {
        let look = Self.look(m), id = m.id.uuidString, up = m.state == "up"
        let name = pressable(hbox(8, text(m.name, "b"), live("s \(look.tone == "off" ? "dim" : look.tone)") { [self] in now(m.id).map { Self.look($0).words } ?? "" }, drawn(.right, 14)),
                             name: "\(m.name), \(look.words), details") { [self] in pick(.out(m.id)) }
        gtk_widget_set_name(name, "mac:" + id)
        let add = slim ? iconButton(.plus, "Add a service for \(m.name)") { [self] in addService(m) } : button("Add a service…", .plus, .link) { [self] in addService(m) }
        gtk_widget_set_name(add, "add:" + id)
        let more = menuButton(.dots, "More for \(m.name)") { [self] in
            [m.state == "paused" || m.state == "failed" ? .item("Connect") { self.links.tell("connect-start", m.id) } : .item("Disconnect") { self.links.tell("connect-stop", m.id) },
             .item("Log") { self.log(m) }, .line, .item("Forget…", danger: true) { self.forget(m) }]
        }
        gtk_widget_set_name(more, "morem:" + id)
        let rows = m.services.map { row(m, $0.service, $0) } + (m.off ?? []).map { row(m, $0, nil) }
        return vbox(4, hbox(8, start(name), spacer(), add, more),
                    m.problem.flatMap { up || m.state == "paused" ? nil : problem($0, m) },
                    rows.isEmpty ? card([css("row", text("Nothing yet. Add a service to share it.", "dim"))]) : card(rows))
    }

    /// `s` is nil for a service that is off here.
    private func row(_ m: ConnectStatus, _ v: ConnectService, _ s: ConnectStatus.Service?) -> W {
        let place = v.isLocal ? "Port \(v.port) here" : "\(v.host), port \(v.port): another machine, reached through this one"
        let look: (Glyph, String, String), sub: String
        if let s, s.macPort != 0 {
            sub = place + ", 127.0.0.1:\(s.macPort) on \(m.name)"
            if links.answers(v) == false { look = (.alert, "warn", "Nothing answers here") }
            else if m.state == "up" { look = (.check, "ok", "Ready") }
            else { look = (.offline, "off", "Not connected") }
        } else {
            sub = place
            look = s == nil ? (.pause, "off", "Off") : (.clock, "warn", "Waiting for approval on \(SafeText.line(m.name))")
        }
        let key = m.id.uuidString + ":" + v.name
        let sw = toggle(s != nil, "Let \(m.name) use \(v.name)") { [self] on in links.change { try Pairing().setOffered(v, on, to: m.id) } }
        gtk_widget_set_name(sw, "use:" + key)
        let more = menuButton(.dots, "More for \(v.name)") { [self] in [.item("Remove from the list", danger: true) { self.remove(v, m, on: s != nil) }] }
        gtk_widget_set_name(more, "more:" + key)
        return css("row", hbox(12, badge(look.0, look.1), middle(wide(vbox(1, text(v.name, "sb"), para(slim ? "\(look.2). \(sub)" : sub, "dim s")))),
                               slim ? nil : middle(text(look.2, "sb s " + (look.1 == "off" ? "dim" : look.1))), more, sw))
    }

    private func remove(_ v: ConnectService, _ m: ConnectStatus, on: Bool) {
        links.change {
            if on { try Pairing().setOffered(v, false, to: m.id) }
            try Pairing().dropOff(v, to: m.id)
        }
    }

    // MARK: Details

    private func details(_ m: ConnectStatus) -> W {
        let look = Self.look(m), id = m.id
        let words = live("sb s \(look.tone == "off" ? "dim" : look.tone)") { [self] in now(id).map { Self.look($0).words } ?? "" }
        let out = vbox(13, hbox(10, badge(look.glyph, look.tone, 40), wide(middle(vbox(1, text(m.name, "b m"), words)))), rule())
        if m.state == "failed" { tg_append(out, note(m.problem ?? "It stopped.", .bad)) }
        let f = vbox(6, fact("Address", m.address))
        if let k = links.keys[id] {
            if !k.its.isEmpty { tg_append(f, fact("Its key", HostKeys.grouped(k.its), tone: "mono")) }
            if !k.own.isEmpty { tg_append(f, fact("This key", HostKeys.grouped(k.own), tone: "mono")) }
        }
        if let d = links.saved[id]?.pairedAt { tg_append(f, fact("Paired", day(d))) }
        if let l = m.logins { tg_append(f, fact("Logins left", Wording.loginsLeft(used: l.used, limit: l.limit, freesAt: l.freesAt, now: Date()))) }
        tg_append(out, f)
        tg_append(out, para("Tunnels connects only if \(m.name) proves that it has its key. Anything else is refused.", "dim s"))
        let off = m.state == "failed" || m.state == "paused"
        tg_append(out, button(m.state == "failed" ? "Try again" : off ? "Connect" : "Disconnect", off ? .retry : .pause) { [self] in links.tell(off ? "connect-start" : "connect-stop", id) })
        tg_append(out, hbox(6, wide(button("Log", .menu) { [self] in log(m) }), wide(button("Forget it…", nil, .danger) { [self] in forget(m) })))
        return out
    }

    private func day(_ d: Date) -> String {
        let f = DateFormatter()
        f.dateStyle = .medium
        f.timeStyle = .none
        return f.string(from: d)
    }

    private func log(_ m: ConnectStatus) { showLinkLog(m.id, m.name) }

    private func problem(_ p: String, _ m: ConnectStatus) -> W {
        let bad = m.state == "failed"
        guard AI.shared.settings.canExplain, let saved = links.saved[m.id] else { return note(p, bad ? .bad : .warn) }
        return css(bad ? "note bad" : "note warn", vbox(10, para(p, selectable: true), hbox(7, button(Wording.AI.explain, .spark, .primary, small: true) { AI.shared.explain(computer: saved) },
                    button(Wording.AI.seeLog, .menu, .soft, small: true) { [self] in log(m) })))
    }

    private func forget(_ m: ConnectStatus) {
        confirm("Forget \(m.name)?", "The connection ends and this computer's key for it is deleted. To connect again, pair with a new invitation. Also revoke this computer on \(m.name), under Connect.", "Forget") { [self] in
            opened = false
            links.change { try Pairing().forget(m.id) }
        }
    }

    private func addService(_ m: ConnectStatus) {
        askService(taken: m.services.map(\.service.name) + (m.off ?? []).map(\.name)) { [self] v in
            links.change { try Pairing().setOffered(v, true, to: m.id) }
        }
    }
}

func showLinkLog(_ id: UUID, _ name: String) {
    Service.shared.ask(ControlRequest(command: "connect-log", name: id.uuidString)) { r in
        guard let l = r?.connect?.first(where: { $0.id == id })?.log else { return MainWindow.shared.toast(r?.message ?? Service.notRunning) }
        showText("Log of \(name)", l.isEmpty ? "Nothing yet." : l.map { SafeText.line($0) }.joined(separator: "\n"))
    }
}

// MARK: A service

/// Asks for a name and a place. Another machine is allowed only on purpose.
private func askService(taken: [String], _ done: @escaping (ConnectService) -> Void) {
    let d = Dialog("Add a service", width: 460)
    let hint = vbox(0)
    var name = "", host = "127.0.0.1", port = "", sure = false, warned = ""
    var got: ConnectService?
    let ok = button("Add", nil, .primary) { if let g = got { d.close(); done(g) } }
    func judge() {
        let h = host.trimmingCharacters(in: .whitespaces)
        let v = ConnectService(name: name.trimmingCharacters(in: .whitespaces), host: h, port: Int(port.trimmingCharacters(in: .whitespaces)) ?? 0)
        let leads = Receive.shared.now.leads(v)
        let twice = taken.contains { $0.lowercased() == v.name.lowercased() }, far = v.isValid && !v.isLocal
        got = v.isValid && !twice && leads == nil && taken.count < ConnectService.most && (!far || sure) ? v : nil
        enabled(ok, got != nil)
        let say = twice ? "twice" : leads != nil ? "leads" : taken.count >= ConnectService.most ? "full" : far ? "far " + h : ""
        guard say != warned else { return }
        warned = say
        sure = false
        if far { got = nil; enabled(ok, false) }
        fill(hint, [twice ? note("There is a service with this name already.", .warn)
            : say == "leads" ? note("That port leads to \(SafeText.line(leads ?? "")). Only its owner can let others use it.", .warn)
            : say == "full" ? note("\(ConnectService.most) services at most.", .warn)
            : far ? vbox(8, note("\(h) is another machine. The other computer will reach it through this one.", .warn), checkbox("Let it be reached", false) { sure = $0; judge() }) : nil])
    }
    let n = entry("", hint: "Database") { name = $0; judge() }, p = entry("", hint: "5432") { port = $0; judge() }, h = entry(host) { host = $0; judge() }
    for e in [n, p, h] { tg_enter_presses_default(e) }
    d.add(field("Name", n), field("Port", p), field("On", h),
          para("127.0.0.1 is this computer.", "dim s"), hint)
    d.foot(nil, button("Cancel") { d.close() }, ok)
    judge()
    d.open(focus: n, enter: ok)
}

// MARK: Pairing

/// Which way first: it decides where the invitation is made.
func pairComputer() {
    let d = Dialog("Pair a computer", width: 540)
    var here = true
    d.add(text("What do you want to do?", "sb"),
          options([("Use another computer from here", "You make an invitation here and paste it there"),
                   ("Let another computer use this one", "You paste an invitation that was made there")], at: 0) { here = $0 == 0 },
          pad(text("Who has to reach whom", "sb"), 6, 0, 0, 0),
          para("The computer that is used connects to the one that uses it. So it has to reach that one, over your network, a VPN or a public address. The other way round doesn't matter: its firewall and router stay as they are.", "dim s"),
          para("If this computer can already reach the one you want to use, you don't need Connect: add a tunnel or a terminal host for it.", "dim s"))
    let ok = button("Continue", nil, .primary) { d.close(); after(0.25) { if here { invite() } else { pasteInvitation() } } }
    d.foot(button("Cancel") { d.close() }, ok)
    d.open(focus: ok, enter: ok)
}

/// One of several answers, each with a line that explains it.
func options(_ all: [(String, String)], at: Int, _ pick: @escaping (Int) -> Void) -> W {
    var checks: [W] = [], rows: [W] = []
    for (i, a) in all.enumerated() {
        let c = tg_check(nil, i == at ? 1 : 0)!
        named(c, a.0 + ". " + a.1)
        if let first = checks.first { tg_check_group(c, first) }
        checks.append(c)
        let r = css("row", hbox(12, middle(c), wide(vbox(1, text(a.0, "sb"), para(a.1, "dim s")))))
        css(r, "sel", i == at)
        onRelease(r) { _, _, _ in tg_check_set(c, 1) }
        rows.append(r)
        on(c, "toggled") {
            css(r, "sel", tg_check_on(c) != 0)
            if tg_check_on(c) != 0 { pick(i) }
        }
    }
    return card(rows)
}

func pasteInvitation() {
    let d = Dialog("Let another computer use this one", width: 540)
    let state = vbox(12)
    var invitation: Invitation?, cancel: Pairing.Cancel?
    var services: [(service: ConnectService, on: Bool)] = [(.ssh, true)]
    // It is as good as a password for ten minutes, so it is never shown.
    let field = wide(tg_password_entry()!)
    gtk_password_entry_set_show_peek_icon(OpaquePointer(field), 0)
    css(field, "field")
    named(field, "Invitation")
    var ok: W!
    func judge() { enabled(ok, invitation != nil && services.contains { $0.on }) }

    let picks = vbox(0)
    func drawPicks() {
        let rows = services.enumerated().map { i, s in
            line(s.service.name, s.service.isLocal ? "Port \(s.service.port) on this computer" : "\(s.service.host), port \(s.service.port)",
                 toggle(s.on, "Offer \(s.service.name)") { services[i].on = $0; judge() })
        }
        fill(picks, [card(rows)])
        judge()
    }
    var talk: PairingAI?
    func form(_ problem: String?, _ report: AIReport? = nil) {
        cancel = nil
        talk?.close()
        talk = nil
        let mac = vbox(0)
        fill(state, [
            problem.map { p in
                guard let r = report else { return note(p, .bad) }
                return css("note bad", vbox(10, para(p, selectable: true), start(button(Wording.AI.explain, .spark, .primary, small: true) {
                    talk = PairingAI(d, state, r) { form(nil) }
                })))
            },
            vbox(6, text("Invitation", "sb"), field, para("Made on the other computer: Tunnels, then Connect, then Pair a computer. On a Mac with Tunnels 3 it is under Incoming.", "dim s")), mac,
            hbox(8, wide(text("What it may use", "sb")), button("Another service…", .plus, .link) {
                askService(taken: services.map(\.service.name)) { services.append(($0, true)); drawPicks() }
            }), picks,
            para("Next, approve this computer on the other one. Both screens then show the same key.", "dim s"),
        ])
        d.foot(nil, button("Cancel") { d.close() }, ok)
        read = {
            let t = value(field)
            invitation = try? Invitation(text: t)
            judge()
            guard let i = invitation else { return fill(mac, [t.isEmpty ? nil : note(Wording.notAnInvitation, .warn)]) }
            fill(mac, [css("card row", vbox(4, text("Computer at \(i.host), port \(i.port)", "sb"),
                                            para(Pairing.fingerprint(of: i.hostKey).map(HostKeys.grouped) ?? "", "mono s", selectable: true),
                                            para("Its key, from the invitation. Anything else is refused.", "dim s")))])
        }
        read()
        gtk_widget_grab_focus(field)
    }
    var read: () -> Void = {}
    func waiting(_ fingerprint: String?) {
        fill(state, fingerprint.map { f in
            [text("Approve this computer on the other one", "b l"), para("It shows a key. Approve only if it is this one:"),
             css("card row", para(HostKeys.grouped(f), "mono", selectable: true)), para("Waiting for the other computer…", "dim s")]
        } ?? [para("Connecting…", "dim")])
        d.foot(nil, button("Cancel") { d.close() })
    }
    func go() {
        guard let i = invitation else { return }
        let c = Pairing.Cancel(), offer = services.filter(\.on).map(\.service)
        cancel = c
        invitation = nil
        gtk_editable_set_text(OpaquePointer(field), "")
        waiting(nil)
        let host = ProcessInfo.processInfo.hostName, name = ConnectService.isLabel(host, max: 64) ? host : "Linux computer"
        background({ Result { try Pairing().pair(with: i, name: name, services: offer, cancel: c, mayLogIn: Pairing.askService) { f in onMain { if d.showing { waiting(f) } } } } }) { r in
            switch r {
            case .success(let mac):
                MacLinks.shared.change {}
                MainWindow.shared.toast("Paired with \(mac.name)")
                d.close()
            case .failure(let e):
                guard d.showing, !c.isCancelled else { return }
                let p = e as? Pairing.Problem
                form(p.map(Wording.pairing) ?? Wording.connectSettings(e), p.flatMap { $0.canBeExplained && AI.shared.settings.canExplain ? pairingReport($0, i, c.said) : nil })
                // Nothing got there, so the invitation still works. After the
                // form, which has the place that it is read into.
                if case .unreachable? = p { gtk_editable_set_text(OpaquePointer(field), i.text) }
            }
        }
    }
    ok = button("Pair", nil, .primary, go)
    // They are taken out and put back when the dialog shows something else.
    for w in [field, ok!, picks] { g_object_ref_sink(w) }
    on(field, "changed") { read() }
    on(field, "activate") { if gtk_widget_get_sensitive(ok) != 0 { go() } }
    d.closing {
        cancel?.cancel()
        talk?.close()
        for w in [field, ok!, picks] { g_object_unref(w) }
    }
    d.add(state)
    drawPicks()
    form(nil)
    // What runs here is offered, and off: only the person turns it on.
    background({ LocalServer.filter(LocalServer.scan()) }) { l in
        guard d.showing, invitation == nil, services.count == 1 else { return }
        for s in l.prefix(4) {
            let v = ConnectService(name: s.program.prefix(1).uppercased() + s.program.dropFirst() + " \(s.port)", host: "127.0.0.1", port: s.port)
            if v.isValid, Receive.shared.now.leads(v) == nil, s.port != Receive.shared.now.port { services.append((v, false)) }
        }
        drawPicks()
    }
    d.open(focus: field, enter: ok)
}
