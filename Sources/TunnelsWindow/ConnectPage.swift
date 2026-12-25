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

/// The computers that may use services on this one, and which services. For
/// now each of them is a Mac, the only system that can receive.
final class ConnectPage: Pane {
    private var picked: UUID?
    private var opened = false
    private var links: MacLinks { .shared }
    private var slim: Bool { MainWindow.shared.room == .slim }

    override var windowTitle: String { "Connect" }

    override func content() -> String {
        let l = links.macs.map { m -> String in
            var m = m
            m.status = "" // only moves with the clock
            return "\(m) \(m.services.map { links.answers($0.service) })"
        }
        return "\(links.loaded) \(Service.shared.running) \(Service.shared.tried) \(l) \(links.saved.count) \(links.problem ?? "") \(picked?.uuidString ?? "") \(opened)"
    }

    override func focus() { links.look() }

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
        guard Service.shared.running else { return fill(root, [win.bar(windowTitle), Service.shared.tried ? serviceStopped() : vspacer()]) }
        if slim, opened, let m = links.macs.first(where: { $0.id == picked }) {
            return fill(root, [win.bar(m.name, back: { [self] in opened = false; update(force: true) }, find: false), keptScroll(pad(details(m), 4, 16, 16, 16))])
        }
        let pair = slim ? iconButton(.plus, "Pair with a computer", .primary) { pairComputer() } : button("Pair with a computer…", .plus, .primary) { pairComputer() }
        let bar = win.bar(windowTitle, find: !slim, pair)
        if let p = links.problem { return fill(root, [bar, pad(note(p, .bad), 6, 20, 18, 20), vspacer()]) }
        guard links.loaded else { return fill(root, [bar, vspacer()]) }
        guard let one = links.macs.first(where: { $0.id == picked }) ?? links.macs.first else {
            return fill(root, [bar, blank(.laptop, "acc", "Let another computer use this one",
                                          "It can use SSH, a database or a web app that runs here, even when it can't connect to this computer. This computer connects out, so no port opens here, and the other one reaches only what you choose. For now the other computer has to be a Mac.",
                                          button("Pair with a computer…", .plus, .primary) { pairComputer() })])
        }
        let list = vbox(20, list: links.macs.map { section($0) })
        tg_append(list, para("Turning a service off here stops it at once. Nothing else here can be opened from the other computer.", "dim s"))
        let left = wide(keptScroll(pad(list, 6, slim ? 14 : 18, 18, slim ? 14 : 20)))
        guard !slim else { return fill(root, [bar, left]) }
        fill(root, [bar, tall(hbox(0, left, pad(size(css("panel", vbox(0, tall(tg_scroll(details(one), 0)))), 312), 4, 18, 18, 0)))])
    }

    // MARK: One Mac

    private func section(_ m: ConnectStatus) -> W {
        let look = Self.look(m), id = m.id.uuidString
        let name = pressable(hbox(8, text(m.name, "b"), drawn(.right, 14)), name: "\(m.name), \(look.words), details") { [self] in picked = m.id; opened = true; update(force: true) }
        gtk_widget_set_name(name, "mac:" + id)
        let up = m.state == "up", host = links.saved[m.id]?.host ?? m.address
        let sw = toggle(m.state != "paused", "Connection to \(m.name)") { [self] on in links.tell(on ? "connect-start" : "connect-stop", m.id) }
        gtk_widget_set_name(sw, "link:" + id)
        let title = live("sb") { [self] in up ? "Connected to \(host)" : now(m.id).map { Self.look($0).words } ?? "" }
        let sub = m.problem.flatMap { up || m.state == "paused" ? nil : $0 } ?? "This computer connects out. It opens no port here."
        let link = css("row", hbox(12, badge(look.glyph, look.tone), middle(wide(vbox(2, title, para(sub, "dim s", selectable: m.state == "failed")))), sw))
        let add = button("Add a service…", .plus, .link) { [self] in addService(m) }
        gtk_widget_set_name(add, "add:" + id)
        let rows = m.services.map { row(m, $0.service, $0) } + (m.off ?? []).map { row(m, $0, nil) }
        return vbox(6, hbox(8, start(name), spacer()), card([link]),
                    pad(hbox(8, wide(text("What \(m.name) may use", "b")), add), 8, 0, 0, 0),
                    rows.isEmpty ? card([css("row", text("Nothing yet. Add a service to share it.", "dim"))]) : card(rows))
    }

    /// `s` is nil for a service that is off here.
    private func row(_ m: ConnectStatus, _ v: ConnectService, _ s: ConnectStatus.Service?) -> W {
        let place = v.isLocal ? "Port \(v.port) on this computer" : "\(v.host), port \(v.port): another machine, reached through this one"
        let look: (Glyph, String, String)
        if let s {
            let dead = links.answers(v) == false
            if s.macPort == 0 { look = (.clock, "warn", "Waiting for approval on \(m.name)") }
            else if dead { look = (.alert, "warn", "Nothing answers here") }
            else { look = (m.state == "up" ? .check : .dots, m.state == "up" ? "ok" : "off", "127.0.0.1:\(s.macPort) on \(m.name)") }
        } else { look = (.pause, "off", "Off") }
        let key = m.id.uuidString + ":" + v.name
        let sw = toggle(s != nil, "Let \(m.name) use \(v.name)") { [self] on in links.change { try Pairing().setOffered(v, on, to: m.id) } }
        gtk_widget_set_name(sw, "use:" + key)
        let more = menuButton(.dots, "More for \(v.name)") { [self] in [.item("Remove from the list", danger: true) { self.remove(v, m, on: s != nil) }] }
        gtk_widget_set_name(more, "more:" + key)
        return css("row", hbox(12, badge(look.0, look.1), middle(wide(vbox(1, text(v.name, "sb"), para(look.2 + "\n" + place, "dim s")))), more, sw))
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
        let out = vbox(13, hbox(10, badge(.laptop, "acc", 40), wide(middle(vbox(1, text(m.name, "b m"), words)))), rule())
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
        if m.state == "failed" { tg_append(out, button("Try again", .retry) { [self] in links.tell("connect-start", id) }) }
        tg_append(out, hbox(6, wide(button("Log", .menu) { [self] in log(m) }), wide(button("Forget it…", nil, .danger) { [self] in forget(m) })))
        return out
    }

    private func day(_ d: Date) -> String {
        let f = DateFormatter()
        f.dateStyle = .medium
        f.timeStyle = .none
        return f.string(from: d)
    }

    private func log(_ m: ConnectStatus) {
        Service.shared.ask(ControlRequest(command: "connect-log", name: m.id.uuidString)) { r in
            guard let l = r?.connect?.first(where: { $0.id == m.id })?.log else { return MainWindow.shared.toast(r?.message ?? Service.notRunning) }
            showText("Log of \(m.name)", l.isEmpty ? "Nothing yet." : l.map { SafeText.line($0) }.joined(separator: "\n"))
        }
    }

    private func forget(_ m: ConnectStatus) {
        confirm("Forget \(m.name)?", "The connection ends and this computer's key for it is deleted. To connect again, pair with a new invitation. Also revoke this computer on \(m.name), under Incoming.", "Forget") { [self] in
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
        let twice = taken.contains { $0.lowercased() == v.name.lowercased() }, far = v.isValid && !v.isLocal
        got = v.isValid && !twice && taken.count < ConnectService.most && (!far || sure) ? v : nil
        enabled(ok, got != nil)
        let say = twice ? "twice" : taken.count >= ConnectService.most ? "full" : far ? "far " + h : ""
        guard say != warned else { return }
        warned = say
        sure = false
        if far { got = nil; enabled(ok, false) }
        fill(hint, [twice ? note("There is a service with this name already.", .warn)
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

func pairComputer() {
    let d = Dialog("Pair with a computer", width: 540)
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
    func form(_ problem: String?) {
        cancel = nil
        let mac = vbox(0)
        fill(state, [
            problem.map { note($0, .bad) },
            vbox(6, text("Invitation", "sb"), field, para("On the other computer, which has to be a Mac for now, open Tunnels, then Incoming, then Pair a computer.", "dim s")), mac,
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
        background({ Result { try Pairing().pair(with: i, name: name, services: offer, cancel: c) { f in onMain { if d.showing { waiting(f) } } } } }) { r in
            switch r {
            case .success(let mac):
                MacLinks.shared.change {}
                MainWindow.shared.toast("Paired with \(mac.name)")
                d.close()
            case .failure(let e):
                guard d.showing, !c.isCancelled else { return }
                form((e as? Pairing.Problem).map(Wording.pairing) ?? Wording.connectSettings(e))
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
        for w in [field, ok!, picks] { g_object_unref(w) }
    }
    d.add(state)
    drawPicks()
    form(nil)
    d.open(focus: field, enter: ok)
}
