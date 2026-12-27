import CTunnelsGTK
import Foundation
import TunnelsCore

/// Every tunnel in its group, and the picked one's details beside them.
final class TunnelsPage: Pane {
    static weak var current: TunnelsPage?

    private var picked: UUID?
    /// With little room: the details are shown over the list.
    private var opened = false
    private var details: TunnelDetails?
    private var detailsOf: UUID?
    private var reading: TrafficMeter.Reading?
    private let meter = TrafficMeter()
    private var asking = false

    private var service: Service { Service.shared }
    private var slim: Bool { MainWindow.shared.room == .slim }

    override init() {
        super.init()
        TunnelsPage.current = self
        every(2) { [weak self] in self?.sample(); return self != nil }
    }

    override func content() -> String {
        // Words that only move with the clock are not a change.
        let list = service.plain.map { s -> String in
            var s = s
            s.status = ""
            return "\(s)"
        }
        return "\(AI.shared.version) \(service.running) \(service.tried) \(list) \(service.tunnels.hashValue) \(shown?.uuidString ?? "") \(opened) \(WindowSettings.shared.foldedGroups) \(Service.shared.update ?? "") \(Projects.shared.files.map { "\($0) \($1)" }.sorted())"
    }

    /// The picked tunnel, else the one that needs you, else the first.
    private var shown: UUID? {
        if let p = picked, service.summary(p).map({ $0.share != true }) == true { return p }
        return service.plain.first { $0.state == "failed" }?.id ?? order.first?.id
    }
    private var order: [TunnelSummary] {
        sections.filter { !folded($0.0) }.flatMap(\.1)
    }
    /// The groups as they are shown. Shares have a page of their own.
    private var sections: [(String?, [TunnelSummary])] { GroupSections.make(service.plain, group: { $0.group }).map { ($0.name, $0.items) } }
    private func folded(_ g: String?) -> Bool { g.map { n in WindowSettings.shared.foldedGroups.contains { $0.lowercased() == n.lowercased() } } ?? false }

    func pick(_ id: UUID, open: Bool = true) {
        picked = id
        opened = open
        detailsOf = nil
        details = nil
        reading = nil
        update(force: true)
        sample()
    }

    override func key(_ k: UInt32, _ m: Mods) -> Bool {
        guard m.none, !service.plain.isEmpty else { return false }
        if k == Key.escape, slim, opened { opened = false; update(force: true); return true }
        guard k == Key.up || k == Key.down, let now = shown, let i = order.firstIndex(where: { $0.id == now }) else { return false }
        let j = k == Key.down ? i + 1 : i - 1
        guard order.indices.contains(j) else { return true }
        pick(order[j].id, open: false)
        if let w = tg_find(root, "row:" + order[j].id.uuidString) { gtk_widget_grab_focus(w) }
        return true
    }

    /// The details, the open connections and the speed, every two seconds
    /// while someone looks.
    private func sample() {
        guard MainWindow.shared.page == .tunnels, MainWindow.shared.isShown, service.running, !asking, let id = shown else { return }
        asking = true
        let meter = meter
        background({ () -> (TunnelDetails?, TrafficMeter.Reading?) in
            guard let d = (try? ControlClient().send(ControlRequest(command: "get", name: id.uuidString)))?.details else { return (nil, nil) }
            return (d, d.state.isUp ? d.pid.flatMap { meter.sample(d.tunnel, pid: $0) } : nil)
        }) { [self] d, r in
            asking = false
            guard shown == id, let d else { return }
            let first = detailsOf != id
            let before = details
            details = d
            detailsOf = id
            reading = r
            if first || before?.events != d.events || before?.state != d.state || before?.service != d.service || (before?.logins != d.logins) { update(force: true) } else { tick() }
        }
    }

    override func build() {
        let up = service.upLine
        let over = slim && opened
        let win = MainWindow.shared
        if over, let s = service.summary(shown) {
            if let k = AI.shared.talks[s.id], let t = service.tunnel(s.id) {
                fill(root, [win.bar(s.name, back: { [self] in opened = false; update(force: true) }, find: false), keptScroll(pad(AI.shared.panel(t, k, bare: true), 4, 16, 16, 16))])
                return
            }
            fill(root, [win.bar(s.name, back: { [self] in opened = false; update(force: true) }, find: false), keptScroll(pad(panel(s, bare: true), 4, 16, 16, 16))])
            return
        }
        let new = win.room == .slim ? iconButton(.plus, "New tunnel (Ctrl N)", .primary) { editTunnel() } : button("New tunnel", .plus, .primary) { editTunnel() }
        enabled(new, service.running)
        let bar = win.bar("Tunnels", up, new)
        guard service.running else {
            fill(root, [bar, service.tried ? serviceStopped() : vspacer()])
            return
        }
        guard !service.plain.isEmpty else {
            fill(root, [bar, empty()])
            return
        }
        let list = vbox(20)
        let all = sections
        for (name, items) in all { tg_append(list, group(name ?? (all.count > 1 ? "Personal" : "All tunnels"), real: name, items)) }
        tg_append(list, pad(text("Closing the window keeps every tunnel running.", "dim s"), 2, 0, 0, 2))
        let left = wide(keptScroll(pad(list, 6, slim ? 14 : 18, 18, slim ? 14 : 20)))
        guard !slim, let s = service.summary(shown) else { return fill(root, [bar, left]) }
        let talk = AI.shared.talks[s.id].flatMap { k in service.tunnel(s.id).map { AI.shared.panel($0, k, bare: false) } }
        let p = css("panel", vbox(0, tall(talk ?? panel(s, bare: false))))
        fill(root, [bar, tall(hbox(0, left, pad(size(p, talk == nil ? 312 : 372), 4, 18, 18, 0)))])
    }

    // MARK: The list

    private func group(_ title: String, real: String?, _ items: [TunnelSummary]) -> W {
        let isShut = folded(real)
        let running = items.contains { !$0.paused }
        // Every tunnel in one list has nothing to fold, so its name is only a name.
        let head = real == nil ? text(title, "b") : pressable(hbox(8, text(title, "b"), isShut ? text(Wording.names(items.map(\.name)), "dim s") : nil, drawn(isShut ? .right : .down, 14)),
                                                             name: title + (isShut ? ", folded" : ", open")) {
            guard let real else { return }
            if isShut { WindowSettings.shared.foldedGroups.removeAll { $0.lowercased() == real.lowercased() } } else { WindowSettings.shared.foldedGroups.append(real) }
            self.update(force: true)
        }
        gtk_widget_set_name(head, "group:" + title)
        // From a project's file: the group has its name.
        let project = items.lazy.compactMap { [self] in service.tunnel($0.id)?.project }.first { ($0 as NSString).lastPathComponent.lowercased() == real?.lowercased() }
        let file = project.flatMap { Projects.shared.files[$0] }
        let all = button(running ? "Pause group" : "Resume group", nil, .link) { [self] in
            if let real { service.run(running ? "pause" : "resume", "@" + real) } else {
                for t in items { service.run(running ? "pause" : "resume", t.id.uuidString, quiet: true) }
            }
        }
        gtk_widget_set_name(all, "all:" + title)
        let from = project.map { p -> W in
            let b = file == .changed ? button("Review the changes", .alert, .link) { openProject(p) } : button("Project", nil, .link) { openProject(p) }
            gtk_widget_set_name(b, "project:" + p)
            return help(b, tilde(p) + "/" + ProjectFile.fileName + (file == .changed ? " changed since you approved it" : ""))
        }
        let top = hbox(8, start(head), spacer(), from, all)
        return vbox(6, top, isShut ? nil : card(items.map(row)))
    }

    private func row(_ s: TunnelSummary) -> W {
        let look = StateLook(s)
        let route = service.tunnel(s.id).map { Wording.plainRoute($0) } ?? s.description
        let words = live("sb s \(look.ink)") { [self] in
            guard let s = service.summary(s.id) else { return "" }
            let w = StateLook(s).words
            return slim ? w.replacingOccurrences(of: "Reconnecting in", with: "In").replacingOccurrences(of: "Ready, connects when used", with: "Ready") : w
        }
        gtk_widget_set_hexpand(words, 0)
        tg_label_ellipsis_off(words)
        let b = wide(pressable(hbox(12, badge(look.glyph, look.tone), wide(middle(vbox(1, text(s.name, "sb"), text(route, "dim s")))), middle(words)), "row", name: "\(s.name), \(look.words), \(route)") { [self] in pick(s.id) })
        gtk_widget_set_name(b, "row:" + s.id.uuidString)
        onPress(b) { [self] n, _, _ in if n == 2 { openTunnel(s.id) } }
        let sw = pad(toggle(!s.paused, "Keep \(s.name) up") { [self] on in service.run(on ? "resume" : "pause", s.id.uuidString, quiet: true) }, 0, 14, 0, 0)
        gtk_widget_set_name(sw, "switch:" + s.id.uuidString)
        let r = hbox(0, b, sw)
        css(r, "sel", s.id == shown && !slim)
        css(b, "sel", s.id == shown && !slim)
        onPress(r, button: 3) { _, x, y in openMenu(r, tunnelMenu(s), at: (x, y)) }
        return r
    }

    // MARK: Nothing to show

    private func empty() -> W {
        let hosts = SSHConfig.load().hostAliases.count
        return blank(.tunnel, "acc", "Add your first tunnel",
                     "Reach a service on your server as if it ran on this computer, or let your server reach this computer. Tunnels keeps it up after sleep and network changes. It only offers the key you choose, and never more than 3 logins to a server in 10 minutes, so a server's ban rules never lock you out.",
                     button("New tunnel", .plus, .primary) { editTunnel() }, button("Paste an ssh command") { pasteCommand() },
                     hosts > 0 ? button("Add from ~/.ssh/config (\(hosts))") { showWelcome() } : nil)
    }

    // MARK: Details

    private func openTunnel(_ id: UUID) {
        guard let t = service.tunnel(id), service.summary(id)?.state == "up" || t.onDemand != nil else { return }
        if let f = t.forwards.first(where: { $0.localURL != nil }), let u = f.localURL { openLink(u.absoluteString) }
    }

    private func panel(_ s: TunnelSummary, bare: Bool) -> W {
        let look = StateLook(s)
        guard let t = service.tunnel(s.id) else { return vbox(0) }
        let d = detailsOf == s.id ? details : nil
        let out = vbox(13)
        let words = live("sb s \(look.ink)") { [self] in service.summary(s.id).map { StateLook($0).words } ?? "" }
        tg_append(out, hbox(10, badge(look.glyph, look.tone, 40), wide(middle(vbox(1, help(text(s.name, "b m"), s.name), words))),
                            middle(menuButton(.dots, "More for \(s.name)") { [self] in service.summary(s.id).map(tunnelMenu) ?? [] })))
        // Opening it would only show the same.
        let down = s.state == "up" && look.tone == "warn"
        if !down { for w in primary(s, t) { tg_append(out, w) } }
        let more = hbox(6, half(button("Terminal", .terminal) { Sessions.shared.open(tunnel: t) }),
                        half(button("Server's ports", .ports) { showPorts(t) }))
        if t.shareRelay == nil { tg_append(out, more) }
        tg_append(out, rule())

        let inner = vbox(13)
        if s.state == "failed" { tg_append(inner, failureNote(s, t)) }
        if down { tg_append(inner, serviceNote(t)) }
        for p in newPorts(t) { tg_append(inner, p) }
        tg_append(inner, facts(s, t, d))
        if s.state == "waiting", let p = s.problem { tg_append(inner, para(p, "dim s", selectable: true)) }
        tg_append(inner, rule())
        if s.state == "up" { tg_append(inner, traffic()) }
        tg_append(inner, day(s.id))
        if let c = t.healthCheck {
            tg_append(inner, vbox(3, text("Service check", "sb s"), para(s.state == "up" ? (s.service ?? "Checking the service…") : "Every minute while it's up: \(c.summary).", "dim s")))
        }
        if let e = d?.events.suffix(3).reversed(), !e.isEmpty {
            let l = vbox(5, text("Recently", "sb s"))
            for x in e { tg_append(l, hbox(8, top(size(text(clock(x.date), "dim xs"), 58)), wide(para(EventWords.sentence(x), "xs")))) }
            tg_append(inner, l)
        }
        // Paused, the large button at the top already says Resume.
        let foot = hbox(6, button("Edit", .edit) { editTunnel(t.id) }, button("Log", .menu) { showLog(t.id) }, spacer(),
                        s.paused ? nil : button("Pause", .pause) { [self] in service.run("pause", s.id.uuidString, quiet: true) })
        if bare { tg_append(out, inner); tg_append(out, foot) } else {
            let sc = tall(tg_scroll(inner, 0))
            tg_append(out, sc)
            tg_append(out, foot)
        }
        return out
    }
    private func half(_ b: W) -> W { wide(b) }

    /// The one thing you most likely want now.
    private func primary(_ s: TunnelSummary, _ t: Tunnel) -> [W] {
        let id = s.id.uuidString
        if s.paused { return [button("Resume", .play, .primary) { [self] in service.run("resume", id, quiet: true) }] }
        if s.state != "up", s.state != "standby" { return [button("Reconnect now", .retry, .primary) { [self] in service.run("reconnect", id, quiet: true) }] }
        if let p = t.publicURL { return [button("Copy link", .copy, .primary) { copy(p, toast: "Copied \(p)") }] }
        guard let f = t.forwards.first(where: { $0.kind == .local && $0.localURL != nil }) ?? t.forwards.first(where: { $0.kind == .local }) ?? t.forwards.first else { return [] }
        if let u = f.localURL {
            let path = Forward.cleanPath(f.openPath)
            return [button(path.isEmpty ? "Open in browser" : "Open " + path, .open, .primary) { openLink(u.absoluteString) }]
        }
        let a = address(f, t)
        return [button("Copy address", .copy, .primary) { copy(a, toast: "Copied \(a)") }]
    }

    private func facts(_ s: TunnelSummary, _ t: Tunnel, _ d: TunnelDetails?) -> W {
        let b = vbox(5)
        for f in t.forwards {
            let a = address(f, t)
            let name = f.label ?? (f.kind == .remote ? "On the server" : "This computer")
            let n = f.kind == .remote || s.state != "up" ? 0 : reading?.perPort[f.listenPort] ?? 0
            let r = fact(name, a, hbox(4, n > 0 ? text(Wording.forwardConnections(n), "dim xs") : nil,
                                       iconButton(.copy, "Copy \(a)", .flat, small: true) { copy(a, toast: "Copied \(a)") }))
            help(r, Wording.describe(f))
            tg_append(b, r)
        }
        tg_append(b, fact("Server", t.host + (t.port == 22 ? "" : ":\(t.port)")))
        tg_append(b, fact("Login", "\(t.user), with \(t.keyDescription)"))
        if !t.jumpChain.isEmpty { tg_append(b, fact("Through", t.jumpChain.map(\.host).joined(separator: " → "))) }
        if Wording.showsLogins(t), let l = d?.logins {
            let row = fact("Logins left", "")
            let v = gtk_widget_get_next_sibling(gtk_widget_get_first_child(row))!
            let f = { setText(v, Wording.loginsLeft(used: l.used, limit: l.limit, freesAt: l.freesAt, now: Date())) }
            f(); ticks.append(f)
            tg_append(b, row)
        }
        if let m = s.mode { tg_append(b, fact("Connects", m)) }
        return b
    }

    /// "New on cloud: 3000, node", with Forward and Ignore.
    private func newPorts(_ t: Tunnel) -> [W] {
        guard let s = service.summary(t.id), s.state == "up", let new = s.newPorts else { return [] }
        return new.prefix(3).map { p in
            css("note info", vbox(7, text(Wording.newPortTitle(p, tunnel: t), "sb"), text(Wording.newPortDetail(p), "dim"),
                                  hbox(6, button("Forward", nil, .primary, small: true) { [self] in
                                      service.ask(ControlRequest(command: "forward", name: t.id.uuidString, port: p.port)) { MainWindow.shared.toast($0?.message ?? Service.notRunning) }
                                  }, button("Ignore", nil, .soft, small: true) { [self] in
                                      service.ask(ControlRequest(command: "ignore-port", name: t.id.uuidString, port: p.port)) { MainWindow.shared.toast($0?.message ?? Service.notRunning) }
                                  })))
        }
    }

    private func traffic() -> W {
        let words = live("dim xs") { [self] in
            guard let r = reading else { return "" }
            return (r.hasBytes ? "↓ \(Wording.speed(r.down)) ↑ \(Wording.speed(r.up)) " : "") + Wording.forwardConnections(r.connections)
        }
        let plot = canvas(-1, 40) { [self] cr, w, h, _ in
            let v = reading?.history ?? []
            let top = max(v.max() ?? 0, 1)
            ink(cr, Style.shared.palette.acc)
            cairo_set_line_width(cr, 2)
            cairo_set_line_join(cr, CAIRO_LINE_JOIN_ROUND)
            if v.count < 2 { cairo_move_to(cr, 0, h - 2); cairo_line_to(cr, w, h - 2) }
            for (i, x) in v.enumerated() where v.count > 1 {
                let p = (Double(i) / Double(v.count - 1) * w, h - 2 - x / top * (h - 6))
                if i == 0 { cairo_move_to(cr, p.0, p.1) } else { cairo_line_to(cr, p.0, p.1) }
            }
            cairo_stroke(cr)
        }
        ticks.append { gtk_widget_queue_draw(plot) }
        return vbox(6, hbox(8, wide(text("Traffic", "sb s")), words), plot)
    }

    /// The last 24 hours, in bars and a sentence.
    private func day(_ id: UUID) -> W {
        let h = service.history, now = Date()
        let drops = h.drops(id, now: now)
        let sum = h.summary(id, now: now)
        let words = Wording.daySummary(drops: drops, percentUp: sum.percentUp, now: now, time: clock)
        let parts = h.segments(id, now: now, count: 32)
        let bars = canvas(-1, 26) { cr, w, h, _ in
            let p = Style.shared.palette, step = w / Double(parts.count)
            for (i, s) in parts.enumerated() {
                // Shorter too, so a gap isn't told by colour alone.
                let high = s == "up" ? h : s == "down" ? h * 0.46 : 5
                ink(cr, s == "up" ? p.ok : s == "down" ? p.warn : p.off)
                cairo_rectangle(cr, Double(i) * step, h - high, step - 3, high)
                cairo_fill(cr)
            }
        }
        named(bars, "Last 24 hours: \(words)" + (sum.percentUp.map { ", \($0)% up" } ?? ""))
        help(bars, sum.percentUp.map { "\($0)% up" } ?? "No history yet")
        return vbox(7, hbox(8, text("Last 24 hours", "sb s"), end(wide(text(words, "dim xs")))), bars)
    }

}

private func address(_ f: Forward, _ t: Tunnel) -> String { (f.kind == .remote ? Wording.shortHost(t.host) : "localhost") + ":\(f.listenPort)" }

/// ssh-add in a terminal here, then the tunnel again.
func unlockThenReconnect(_ path: String, _ id: UUID) {
    let name = (path as NSString).lastPathComponent
    askInTerminal("Unlock \(name)", "ssh-add asks for its passphrase and gives the key to your ssh agent, until you log out. Tunnels doesn't keep the passphrase.", SSHKeys.unlockCommand(path: path)) { ok in
        if ok { Service.shared.run("reconnect", id.uuidString, quiet: true) }
    }
}

/// Why it stopped, with what helps. `before`: closes what it is in.
func failureNote(_ s: TunnelSummary, _ t: Tunnel, before: @escaping () -> Void = {}) -> W {
    let m = s.problem ?? "It stopped."
    let unknown = m == Wording.hostKeyUnknown(t), changed = m == Wording.hostKeyChanged(t)
    let buttons = tg_flow(6)!
    func explain() {
        guard AI.shared.settings.canExplain, !t.isShare else { return }
        tg_flow_add(buttons, button(Wording.AI.explain, .spark, .soft, small: true) { before(); AI.shared.explain(t.id) })
    }
    if let path = Wording.lockedKey(of: t, said: m) {
        let name = (path as NSString).lastPathComponent
        let command = Wording.keyUnlockCommand(path)
        tg_flow_add(buttons, button("Unlock key…", nil, .danger, small: true) { before(); unlockThenReconnect(path, t.id) })
        tg_flow_add(buttons, button("Copy command", .copy, .soft, small: true) { copy(command, toast: "Copied the command") })
        tg_flow_add(buttons, button("Try again", nil, .soft, small: true) { Service.shared.run("reconnect", t.id.uuidString, quiet: true) })
        explain()
        tg_flow_add(buttons, button("See the log", nil, .soft, small: true) { before(); showLog(t.id) })
        return css("note bad", vbox(9, para("The key \(name) has a passphrase and is locked. Unlock it once, here or in a terminal. Tunnels doesn't see or keep the passphrase."),
                                    css("card row", para(command, "mono s", selectable: true)), buttons))
    }
    if unknown || changed {
        tg_flow_add(buttons, button(unknown ? "Check its identity" : "What changed", nil, .danger, small: true) { before(); showTrust(t) { if t.isShare, let f = t.forwards.first(where: { $0.kind == .remote }) { showShare(t.id, port: f.targetPort, trusted: true) } } })
    } else {
        tg_flow_add(buttons, button(m == Wording.refusedStop ? "Choose a key" : "Edit tunnel", nil, .danger, small: true) { before(); editTunnel(t.id) })
        tg_flow_add(buttons, button("Try again", nil, .soft, small: true) { Service.shared.run("reconnect", t.id.uuidString, quiet: true) })
    }
    explain()
    tg_flow_add(buttons, button("See the log", nil, .soft, small: true) { before(); showLog(t.id) })
    // The service's words name a command; here there is a button for it.
    let words = unknown && t.jump == nil ? "This computer has never connected to \(t.host). Check its identity once, before Tunnels logs in." : Wording.stopped(t, message: m)
    return css("note bad", vbox(9, para(words, selectable: true), buttons))
}

// MARK: The menu

func tunnelMenu(_ s: TunnelSummary) -> [MenuItem] {
    guard let t = Service.shared.tunnel(s.id) else { return [] }
    let id = s.id.uuidString
    var m: [MenuItem] = [
        s.paused ? .item("Resume") { Service.shared.run("resume", id, quiet: true) } : .item("Pause") { Service.shared.run("pause", id, quiet: true) },
        .item("Reconnect now", hint: "One login") { Service.shared.run("reconnect", id, quiet: true) },
    ]
    if t.shareRelay == nil {
        m += [.item("Terminal on this server") { Sessions.shared.open(tunnel: t) },
              .item("Test connection…") { showTest(t) },
                  .item("Share a port through it…") { sharePort(through: t) },
              .item("What's on this server…") { showPorts(t) }]
    }
    m.append(.line)
    for f in t.forwards {
        if let u = f.localURL { m.append(.item("Open \(u.absoluteString)", enabled: s.state == "up" || s.state == "standby") { openLink(u.absoluteString) }) }
        let a = address(f, t)
        m.append(.item("Copy \(a)") { copy(a, toast: "Copied \(a)") })
    }
    if let p = t.publicURL { m.append(.item("Copy \(p)") { copy(p, toast: "Copied \(p)") }) }
    m += [.line, .item("Edit…") { editTunnel(t.id) }]
    if t.shareRelay == nil { m.append(.item("Add a forward…") { editForward(t, nil) }) }
    if t.shareRelay == nil, !t.isShare {
        let groups = GroupSections.make(Service.shared.plain, group: { $0.group }).compactMap(\.name)
        m.append(.sub("Group", groups.map { g in .check(g, t.isIn(group: g)) { setGroup(t, t.isIn(group: g) ? nil : g) } }
                      + (groups.isEmpty ? [] : [.line]) + [.item("New group…") { askLine("New group", "Name", yes: "Move here") { setGroup(t, $0) } }]
                      + (t.group == nil ? [] : [.item("No group") { setGroup(t, nil) }])))
    }
    m += [.item("Duplicate…") { duplicateTunnel(t) }, .item("Log") { showLog(t.id) }, .item("Copy the ssh command") {
        Service.shared.ask(ControlRequest(command: "get", name: id)) { r in if let c = r?.details?.command { copy(c, toast: "Copied the ssh command") } }
    }, .line, .item("Remove", danger: true) { removeTunnel(t) }]
    return m
}

private func setGroup(_ t: Tunnel, _ g: String?) {
    Service.shared.ask(ControlRequest(command: "group", name: t.id.uuidString, group: g)) { MainWindow.shared.toast($0?.message ?? Service.notRunning) }
}

/// Its page, with it picked.
func showTunnel(_ id: UUID) {
    if Service.shared.summary(id)?.share == true { MainWindow.shared.show(.shared); SharedPage.current?.pick(id) } else { MainWindow.shared.show(.tunnels); TunnelsPage.current?.pick(id) }
}

func serviceStopped() -> W {
    blank(.alert, "warn", "Tunnels isn't running",
          "The background service holds your tunnels, and it isn't answering. Start it and the ones that were up come back.",
          button("Start it", .play, .primary) { Service.shared.startService() })
}

/// A picture, a title and a few words where a page has nothing yet.
func blank(_ g: Glyph, _ tone: String, _ title: String, _ words: String, _ buttons: W?...) -> W {
    let p = para(words, "dim", chars: 60)
    tg_label_center(p)
    let b = tg_flow(8)!
    center(b)
    let row = hbox(8)
    for x in buttons { if let x { tg_append(row, x) } }
    let t = para(title, "b xl")
    tg_label_center(t)
    return tall(middle(center(pad(vbox(14, center(badge(g, tone, 64)), t, p, center(row)), 20, 20, 60, 20))))
}

/// "~/.ssh/id_ed25519" for a path in the home folder.
func tilde(_ p: String) -> String {
    let h = NSHomeDirectory()
    return p.hasPrefix(h + "/") ? "~" + p.dropFirst(h.count) : p
}

func clock(_ d: Date) -> String {
    let f = DateFormatter()
    f.dateStyle = .none
    f.timeStyle = .short
    return f.string(from: d)
}

extension UptimeLog {
    /// When it went from up to down, in the last 24 hours.
    func drops(_ id: UUID, now: Date) -> [Date] {
        let l = marks[id] ?? []
        return zip(l, l.dropFirst()).filter { $0.kind == "up" && $1.kind == "down" && now.timeIntervalSince($1.date) < 86_400 }.map(\.1.date)
    }
}

enum EventWords {
    static func label(_ k: EventKind) -> String {
        switch k {
        case .started: return "Started"
        case .connected: return "Connected"
        case .reconnected: return "Back up"
        case .dropped: return "Dropped"
        case .refused: return "The server refused the key"
        case .failed: return "Stopped"
        case .paused: return "Paused"
        case .resumed: return "Resumed"
        case .waiting: return "Waiting"
        }
    }
    static func sentence(_ e: TunnelEvent) -> String { label(e.kind) + (e.detail.map { ": " + $0 } ?? "") }
}
