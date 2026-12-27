import CTunnelsGTK
import Foundation
import TunnelsCore

/// How long a share lasts.
let shareTimes: [(name: String, seconds: TimeInterval?)] = [("1 hour", 3600), ("8 hours", 8 * 3600), ("1 day", 86_400), ("Until I stop it", nil)]

private func save(_ t: Tunnel, new: Bool = false, _ then: @escaping (String?) -> Void) {
    Service.shared.ask(ControlRequest(command: new ? "add" : "update", tunnel: t)) { r in then(r?.ok == true ? nil : r?.message ?? Service.notRunning) }
}
private func change(_ t: Tunnel, _ done: String, _ f: (inout Tunnel) -> Void) {
    var x = Service.shared.tunnel(t.id) ?? t
    f(&x)
    save(x) { MainWindow.shared.toast($0 ?? done) }
}

/// Shares it once more. Its time ran out, or it was stopped: without a time
/// left it gets an hour, so nothing stays open because it was forgotten.
func shareAgain(_ t: Tunnel) {
    if let at = t.stopsAt, at > Date() { return Service.shared.run("resume", t.id.uuidString, quiet: true) }
    change(t, "Shared again, for 1 hour") { $0.paused = false; $0.stopsAt = Date().addingTimeInterval(3600) }
}

func stopTimes(_ t: Tunnel) -> [MenuItem] {
    shareTimes.map { n, s in .item(s == nil ? n : "In " + n) { change(t, s == nil ? "It stays shared until you stop it" : "It stops in \(n)") { $0.stopsAt = s.map { Date().addingTimeInterval($0) } } } }
}

func changePassword(_ t: Tunnel) {
    let d = Dialog("Password for \(t.name)", width: 440), why = vbox(0)
    let e = entry(t.sharePassword ?? ShareGate.newPassword(), mono: true)
    let ok = button("Save", nil, .primary) {
        let p = value(e).trimmingCharacters(in: .whitespaces)
        guard p.count >= 8 else { return fill(why, [note("Use a password of at least 8 characters.", .bad)]) }
        d.close()
        change(t, "The next visitor needs the new password") { $0.sharePassword = p }
    }
    tg_enter_presses_default(e)
    d.add(field("Password", e, iconButton(.retry, "Make a new password", .soft) { tg_text_set(e, ShareGate.newPassword()) }),
          para("The browser asks for it before anything opens. Any user name works. The link stays the same.", "dim s"), why)
    d.foot(t.sharePassword == nil ? nil : button("No password") { d.close(); change(t, "Anyone with the link can open it now") { $0.sharePassword = nil } }, button("Cancel") { d.close() }, ok)
    d.open(focus: e, enter: ok)
}

/// The dev servers running here. Tunnels' own ports are its ssh's or
/// tunnelsd's, which are no dev servers; a port that a paused tunnel would use
/// may well be one.
private func findServers(_ then: @escaping ([LocalServer]) -> Void) {
    background({ LocalServer.filter(LocalServer.scan()) }, then: then)
}

/// Through the free relay. Makes its key the first time.
private func relayShare(_ port: Int, _ set: @escaping (inout Tunnel) -> Void, _ then: @escaping (Result<UUID, Words>) -> Void) {
    background({ Result { try ShareRelay.ensureKey() } }) { r in
        switch r {
        case .failure(let e): then(.failure(Words("\(e)")))
        case .success(let key):
            var (t, new) = Share.relayed(port: port, among: Service.shared.tunnels, keyPath: key)
            set(&t)
            save(t, new: new) { then($0.map { .failure(Words($0)) } ?? .success(t.id)) }
        }
    }
}
private struct Words: Error { let s: String; init(_ s: String) { self.s = s } }

// MARK: Share a port

func sharePort(through server: Tunnel? = nil) { SharePort(through: server).open() }

/// A port, through one's own server or the free relay, and how: a password,
/// the inspector, and when it stops.
private final class SharePort {
    private let d: Dialog
    /// "Describe it" beside the form, or before it when there is no room.
    private let describes = AI.shared.settings.canDescribe, isWide = MainWindow.shared.room == .wide
    private lazy var ask = AskBox(hint: Wording.AI.shareHint, text: Wording.AI.shareText, done: Wording.AI.shareDone, isOpen: { [self] in d.showing }) { [self, servers = choices.map(\.name)] q, a, cancel in
        let x = try AIShare.ask(q, AI.shared.engine, a, running: LocalServer.filter(LocalServer.scan()), servers: servers, times: shareTimes.compactMap(\.seconds), cancel: cancel).0
        return { [self] in take(x) }
    }
    private var described: AIShareDraft?
    private var marks: [AIShareDraft.Field: W] = [:]
    private let form = vbox(12), side = vbox(13), plain = para("", "dim s", selectable: true)
    private var port = "", found: LocalServer?
    private var relay = false
    /// An address that is set up already, or nil for a new one.
    private var ready: Tunnel?
    private var base: Tunnel?
    private var direct = false, domain = "", serverPort = "\(Share.suggestedServerPort(used: []))", nginx = false
    private var asks = false, password = ShareGate.newPassword(), inspect = true, lasts = 0
    private var checked: Share.Check?, checkWords: String?, checking = false
    private var busy = false
    private let bases: [Tunnel], addresses: [Tunnel]
    private let foundBox = hbox(8), via = vbox(12), extra = vbox(12), pass = vbox(0), warn = vbox(0), why = vbox(0), foot = hbox(8)
    private var kept: [W] { [extra, check, sharing, foundBox, via, pass, warn, why, plain] }
    private var portField: W!

    init(through server: Tunnel?) {
        d = Dialog("Share a port", width: describes && isWide ? 896 : 560)
        let all = Service.shared.tunnels
        addresses = Share.reusable(all)
        // One of each login: which tunnel it came from makes no difference.
        var seen = Set<String>()
        bases = ([server].compactMap { $0 } + all).filter { $0.shareRelay == nil && !$0.isShare && seen.insert("\($0.user)@\($0.host):\($0.port) \($0.keyPath)").inserted }
        base = server ?? bases.first { Service.shared.summary($0.id)?.state == "up" } ?? bases.first
        if server == nil { ready = addresses.first }
        relay = server == nil && ready == nil && bases.isEmpty
        if let p = ready?.sharePassword { asks = true; password = p }
    }

    func open() {
        // They move in and out of rows that are built again.
        for w in kept { g_object_ref_sink(w) }
        d.closing { [self] in after(0) { [self] in for w in kept { g_object_unref(w) } } }
        d.closing { [self] in if describes { ask.close() } }
        if !describes { d.add(form) } else if isWide { d.add(hbox(20, wide(form), size(side, 296))) } else { d.add(vbox(16, form, side)) }
        build()
        d.open(focus: portField, enter: sharing)
        findServers { [self] l in
            guard d.showing, let f = l.first else { return }
            found = f
            if port.isEmpty { tg_text_set(portField, "\(f.port)") } else { drawFound() }
        }
    }

    private func build() {
        marks = [:]
        portField = size(entry(port, hint: "3000") { [self] in port = $0.trimmingCharacters(in: .whitespaces); drawFound(); drawExtra(); again(.port) }, 90)
        tg_enter_presses_default(portField)
        let row = field("Port", portField, wide(foundBox), mark(.port))
        gtk_widget_set_hexpand(portField, 0)
        let awake = Preferences.load().keepAwakeWhileSharing
        if describes { ask.build() }
        fill(form, [describes && !isWide ? css("card ask", ask.box) : nil,
              row, field("Through", segments(["Your server", "Free relay"], at: relay ? 1 : 0) { [self] in relay = $0 == 1; draw(); again(.through) }, described.map { _ in spacer() }, mark(.through)), via,
              card([vbox(0, line("Ask for a password", "Before anything opens. Any user name works.", mark(.password), toggle(asks, "Ask for a password") { [self] in asks = $0; drawPassword(); again(.password) }), pass),
                    line("Inspect requests", "Keeps the last \(ShareInspector.capacity), in memory only", toggle(inspect, "Inspect requests") { [self] in inspect = $0 }),
                    line("Keep this computer awake", "While anything is shared", toggle(awake, "Keep this computer awake") { on in changePreferences { $0.keepAwakeWhileSharing = on } }),
                    line("Stop sharing after", "", mark(.stops), named(choice(shareTimes.map(\.name), at: lasts) { [self] in lasts = $0; again(.stops) }, "Stop sharing after"))]),
              warn, why])
        draw(); drawFound(); drawPassword(); buildSide()
    }

    // MARK: Describe it

    /// One's own servers in the form, by every name they have in it.
    private var choices: [(name: String, tunnel: Tunnel, isReady: Bool)] {
        (addresses.map { ($0, true) } + bases.map { ($0, false) }).flatMap { t, isReady in
            ([t.name, t.host, Wording.shortHost(t.host)] + (isReady ? [t.publicURL.flatMap { Share.domain(of: $0) }].compactMap { $0 } : [])).map { ($0, t, isReady) }
        }
    }

    private func buildSide() {
        guard describes else { return }
        var rows: [W?] = [isWide ? css("card ask", ask.box) : nil]
        if let x = described {
            rows += understoodRows(x.understood, x.choose) + [rule(), text(Wording.AI.plainTitle, "b"), plain]
            say()
        } else {
            rows += [text(Wording.AI.suchAs, "b")] + Wording.AI.shareExamples((ready ?? base).map { Wording.shortHost($0.host) }).map { css("card row", para($0, "s")) }
        }
        fill(side, rows)
    }

    /// What pressing Share does now, also after the form was changed.
    private func say() { setText(plain, Int(port).map { Wording.AI.plainShare(port: $0, password: asks, stops: shareTimes[lasts].seconds) } ?? "") }

    private func take(_ x: AIShareDraft) {
        if let p = x.port { port = "\(p)" }
        if let r = x.relay { relay = r }
        if let hit = choices.first(where: { $0.name == x.server }) {
            if hit.isReady { ready = hit.tunnel } else { (ready, base) = (nil, hit.tunnel) }
            (checked, checkWords) = (nil, nil)
        }
        if x.password { asks = true }
        switch x.stops {
        case .after(let t)?: lasts = shareTimes.firstIndex { $0.seconds == t } ?? lasts
        case .never?: lasts = shareTimes.firstIndex { $0.seconds == nil } ?? lasts
        case nil: break
        }
        described = x
        build()
    }

    private func mark(_ f: AIShareDraft.Field) -> W? {
        guard let x = described else { return nil }
        let w = hbox(4, list: filledMark(x.filled.contains(f), choose: f == .through))
        middle(w)
        marks[f] = w
        return w
    }
    /// The person changed it: it is theirs now.
    private func again(_ f: AIShareDraft.Field) {
        guard described != nil else { return }
        if let w = marks[f] { fill(w, []) }
        say()
    }

    private lazy var sharing: W = button("Share", nil, .primary) { [self] in share() }
    private lazy var check: W = button("Check the server") { [self] in checkServer() }

    private func draw() {
        d.foot(check, button("Cancel") { [self] in d.close() }, sharing)
        visible(check, !relay && (ready != nil || base != nil))
        drawVia()
        drawWarning()
    }

    private func drawFound() {
        let hit = found.flatMap { "\($0.port)" == port ? $0 : nil }
        fill(foundBox, [hit.map { text("\($0.name), found running", "dim s") }])
    }

    private func drawPassword() {
        let e = entry(password, mono: true) { [self] in password = $0.trimmingCharacters(in: .whitespaces) }
        named(e, "The share's password")
        fill(pass, asks ? [pad(hbox(8, e, iconButton(.retry, "Make a new password", .soft) { tg_text_set(e, ShareGate.newPassword()) }), 0, 14, 10, 14)] : [])
        drawWarning()
    }

    private func drawWarning() {
        fill(warn, [note((relay ? "Traffic passes through \(ShareRelay.defaultRelay.name), which Tunnels doesn't run. The link is new each time. " : "")
                         + (asks ? "Anyone with the address and password can open this port while it is shared." : "Anyone with the address can open this port while it is shared."), .warn)])
    }

    private func drawVia() {
        fill(why, [])
        if relay { return fill(via, []) }
        var rows: [W?] = []
        if !addresses.isEmpty {
            let names = addresses.map { "\(Share.domain(of: $0.publicURL ?? "") ?? $0.host), on \(Wording.shortHost($0.host))" }
            rows.append(field("Address", wide(choice(names + ["Set up a new address…"], at: ready.flatMap { r in addresses.firstIndex { $0.id == r.id } } ?? names.count) { [self] i in
                ready = i < addresses.count ? addresses[i] : nil
                (checked, checkWords) = (nil, nil)
                onMain { [self] in draw() }
            })))
            if let r = ready, let p = r.forwards.first(where: { $0.kind == .remote })?.targetPort, !r.paused {
                rows.append(para("It is sharing port \(p) now. That one stops when this one starts.", "dim s"))
            }
        }
        if ready == nil {
            if bases.isEmpty {
                rows.append(note("Sharing through your server uses a tunnel's login. Add a tunnel to your server first, or use the free relay.", .info, button("New tunnel", nil, .link) { [self] in d.close(); editTunnel() }))
            } else {
                rows.append(field("Server", wide(choice(bases.map { "\($0.name), \($0.host)" }, at: base.flatMap { b in bases.firstIndex { $0.id == b.id } } ?? 0) { [self] i in base = bases[i]; (checked, checkWords) = (nil, nil); drawExtra() })))
                rows.append(field("People open", segments(["Address, HTTPS", "Port, HTTP"], at: direct ? 1 : 0) { [self] i in direct = i == 1; onMain { [self] in drawVia() } }))
                if !direct { rows.append(field("Address", entry(domain, hint: "share.example.net") { [self] in domain = $0; drawExtra() })) }
                let p = size(entry(serverPort) { [self] in serverPort = $0; drawExtra() }, 90)
                let r = field("Server port", p, wide(text("Any free port there, 8000 to 8999", "dim s")))
                gtk_widget_set_hexpand(p, 0)
                rows.append(r)
            }
        }
        rows.append(extra)
        fill(via, rows)
        drawExtra()
    }

    private var publicURL: String { direct ? Share.directURL(host: base?.host ?? "", serverPort: Int(serverPort) ?? 0) : Share.normalizedURL(domain) }

    /// What the server needs for a new address, and what a check found.
    private func drawExtra() {
        var rows: [W?] = []
        if let w = checkWords {
            let bad = ready == nil ? checked.map { Share.problems($0, mode: direct ? .direct : .proxy, serverPort: Int(serverPort) ?? 0) } ?? [] : []
            rows += [note(w, checked == nil ? .bad : bad.isEmpty ? .ok : .info)] + bad.map { note($0, .warn) }
        }
        if ready == nil, let b = base {
            if direct {
                rows.append(note("Plain HTTP: anyone who finds \(publicURL) can open it, and nothing is encrypted on the way.", .warn))
            } else if let host = Share.domain(of: publicURL), let p = Int(serverPort) {
                let s = nginx ? Share.nginxSnippet(domain: host, serverPort: p) : Share.caddySnippet(domain: host, serverPort: p)
                rows.append(vbox(8, hbox(8, wide(text("Once, on \(Wording.shortHost(b.host))", "sb")), segments(["Caddy", "nginx"], at: nginx ? 1 : 0) { [self] i in nginx = i == 1; onMain { [self] in drawExtra() } }),
                                 para(nginx ? "Add this to nginx, reload it, and point \(host) at the server in your DNS." : "Add this to /etc/caddy/Caddyfile, reload Caddy, and point \(host) at the server in your DNS. Caddy gets the certificate by itself.", "dim s"),
                                 codeLine(s)))
            }
        }
        fill(extra, rows)
    }

    private func checkServer() {
        guard let t = ready ?? base, !checking else { return }
        checking = true
        enabled(check, false)
        checkWords = nil
        fill(extra, [text("Checking \(Wording.shortHost(t.host)). It is one login.", "dim s")])
        Service.shared.ask(ControlRequest(command: "share-check", name: t.id.uuidString), wait: true) { [self] r in
            checking = false
            enabled(check, true)
            checked = r?.shareCheck
            checkWords = r?.message ?? Service.notRunning
            if ready == nil, let c = checked, let p = Int(serverPort), c.usedPorts.contains(p) {
                // Draws the field again, with a port nobody uses.
                serverPort = "\(Share.suggestedServerPort(used: Set(c.usedPorts)))"
                checkWords! += " Port \(p) is taken there, so this uses \(serverPort)."
            }
            if d.showing { drawVia() }
        }
    }

    private func share() {
        func stop(_ s: String) { busy = false; enabled(sharing, true); fill(why, [note(s, .bad)]); d.reveal(why) }
        guard !busy else { return }
        guard let p = Int(port), (1...65535).contains(p) else { return stop("Write the port your program listens on, such as 3000.") }
        if asks, password.count < 8 { return stop("Use a password of at least 8 characters.") }
        let until = shareTimes[lasts].seconds.map { Date().addingTimeInterval($0) }, pw = asks ? password : nil, inspect = inspect
        func set(_ t: inout Tunnel) { t.stopsAt = until; t.sharePassword = pw; t.shareInspect = inspect ? nil : false }
        func done(_ id: UUID) { d.close(); showShare(id, port: p) }
        if relay {
            busy = true; enabled(sharing, false)
            return relayShare(p, set) { r in switch r { case .success(let id): done(id); case .failure(let e): stop(e.s) } }
        }
        var t: Tunnel
        if let r = ready { t = Share.repointed(Service.shared.tunnel(r.id) ?? r, toLocalPort: p, lasts: nil) } else {
            guard let b = base else { return stop("Add a tunnel to your server first, or use the free relay.") }
            guard let sp = Int(serverPort), (1...65535).contains(sp) else { return stop("Write the port on the server, such as 8000.") }
            if !direct, Share.domain(of: publicURL) == nil { return stop("Write the address people will open, such as share.example.net.") }
            t = Share.make(from: b, localPort: p, serverPort: sp, mode: direct ? .direct : .proxy, publicURL: publicURL, name: Share.freeName(port: p, among: Service.shared.tunnels))
        }
        set(&t)
        busy = true; enabled(sharing, false)
        save(t, new: ready == nil) { e in if let e { stop(e) } else { done(t.id) } }
    }
}

// MARK: It is shared

/// The code to scan and the link, as soon as there is one. The link is
/// copied by itself, once.
func showShare(_ id: UUID, port: Int, trusted: Bool = false) {
    let s = Service.shared
    let d = Dialog("Sharing port \(port)", width: 460)
    let box = vbox(12), stops = text("", "dim s")
    center(stops)
    var drawn0 = "", copied = false
    func draw() {
        guard let t = s.tunnel(id), let sum = s.summary(id) else { return }
        let url = shareAddress(sum, t), up = sum.state == "up"
        setText(stops, [t.sharePassword.map { "Password \($0)" }, t.stopsAt.map { "stops in " + Wording.duration(max(0, $0.timeIntervalSinceNow)) } ?? "until you stop it"].compactMap { $0 }.joined(separator: ", "))
        let sig = "\(url ?? "") \(sum.state ?? "") \(sum.problem ?? "") \(t.sharePassword ?? "")"
        guard sig != drawn0 else { return }
        drawn0 = sig
        if up, let url {
            if !copied { copied = true; copy(url, toast: "The link is copied") }
            let l = para(url, "b", selectable: true)
            tg_label_center(l)
            fill(box, [center(qrCode(url, 232)), l, stops, button("Copy link", .copy, .primary) { copy(url, toast: "Copied \(url)") },
                       button("See its requests") { d.close(); MainWindow.shared.show(.shared); SharedPage.current?.pick(id, open: false) },
                       button("Stop sharing", nil, .danger) { d.close(); s.run("pause", id.uuidString) }])
        } else if sum.state == "failed", !trusted, sum.problem == Wording.hostKeyUnknown(t), t.jump == nil {
            // The first time through a relay: its identity, then on with it.
            d.close()
            after(0.2) { showTrust(t) { showShare(id, port: port, trusted: true) } }
        } else if sum.state == "failed", sum.problem != Wording.hostKeyUnknown(t) {
            fill(box, [failureNote(sum, t) { d.close() }, button("Stop sharing", nil, .soft) { d.close(); s.run("pause", id.uuidString) }])
        } else {
            fill(box, [note(sum.paused ? "It is stopped." : sum.state == "waiting" ? sum.problem ?? StateLook(sum).words + "." : t.shareRelay != nil ? "Waiting for the address from \(t.host)…" : "Connecting to \(Wording.shortHost(t.host))…"),
                       sum.paused ? nil : button("Stop sharing") { d.close(); s.run("pause", id.uuidString) }])
        }
    }
    d.add(box)
    d.open()
    draw()
    every(0.3) { if d.showing { draw() }; return d.showing }
}

// MARK: Quick share

/// The dev servers running here, each with Share beside it.
func quickShare() {
    let d = Dialog("Quick share", width: 560), list = vbox(10), why = vbox(0)
    let ready = Share.reusable(Service.shared.tunnels)
    var through = ready.first
    func share(_ p: Int) {
        fill(why, [])
        let lasts: TimeInterval = 3600
        func done(_ r: Result<UUID, Words>) {
            switch r { case .success(let id): d.close(); showShare(id, port: p); case .failure(let e): fill(why, [note(e.s, .bad)]) }
        }
        if let r = through {
            let t = Share.repointed(Service.shared.tunnel(r.id) ?? r, toLocalPort: p, lasts: lasts)
            save(t) { done($0.map { .failure(Words($0)) } ?? .success(t.id)) }
        } else { relayShare(p, { $0.stopsAt = Date().addingTimeInterval(lasts) }, done) }
    }
    func look() {
        fill(list, [text("Looking for dev servers…", "dim")])
        findServers { l in
            guard d.showing else { return }
            guard !l.isEmpty else {
                return fill(list, [note("No dev server is running on this computer."), hbox(8, button("Look again") { look() }, button("Share another port…") { d.close(); sharePort() })])
            }
            var first: W?
            let rows = l.enumerated().map { i, x -> W in
                let b = button("Share", nil, i == 0 ? .primary : .soft) { share(x.port) }
                named(b, "Share port \(x.port), \(x.name)")
                if i == 0 { first = b }
                return line(":\(x.port) \(SafeText.line(x.name, limit: 60))", SafeText.line(x.detail().replacingOccurrences(of: " · ", with: ", "), limit: 120), b)
            }
            fill(list, [card(rows)])
            if let first { gtk_widget_grab_focus(first) }
        }
    }
    let note1 = para("", "dim s")
    func words() { setText(note1, "The link is copied as soon as it is up, and it stops after 1 hour." + (through == nil ? " Traffic passes through \(ShareRelay.defaultRelay.name), which Tunnels doesn't run." : "")) }
    words()
    d.add(list, note1, why)
    let names = ready.map { Share.domain(of: $0.publicURL ?? "") ?? $0.host } + ["Free relay, \(ShareRelay.defaultRelay.name)"]
    d.foot(hbox(8, middle(text("Through", "dim s")), named(choice(names, at: 0) { through = $0 < ready.count ? ready[$0] : nil; words() }, "Through")), button("Close") { d.close() })
    d.open()
    look()
}
