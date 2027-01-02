import CTunnelsGTK
import Foundation
import TunnelsCore

/// The computers that connect to this one. The service has the receiver; the
/// window shows what it says and passes on what the person decides.
final class Receive {
    static let shared = Receive()

    private(set) var now = Incoming.Snapshot() { didSet { if now != oldValue { version += 1 } } }
    /// Goes up when anything here is new. Sets have no fixed order, so they
    /// can't be compared as text.
    private var version = 0
    private(set) var suggested: [Int] = []
    private(set) var loaded = false
    /// Why the service can't say, such as an older one.
    private(set) var problem: String?

    private var asking = false, ticks = 0
    /// A dialog that waits for something to change.
    private var watched: Bool { inviting != nil || shown != nil || waiting != nil }
    fileprivate var inviting: Dialog?
    /// An invitation that still works, also when its dialog is closed.
    struct Waiting {
        var code: Invitation
        var place: Int, host: String, port: String
        /// The copy of it on the clipboard.
        var secret: UnsafeMutablePointer<GdkContentProvider>?
        var until: Date?
    }
    private(set) var waiting: Waiting? { didSet { if (waiting == nil) != (oldValue == nil) { version += 1 } } }
    /// The dialog that shows it again has it from then on.
    fileprivate func takeWaiting() -> Waiting? {
        defer { waiting = nil }
        return waiting
    }
    fileprivate func keep(_ o: Waiting) { waiting = o }
    /// Drops it here, and takes its copy off the clipboard.
    fileprivate func forgetWaiting() {
        if let s = waiting?.secret { tg_copy_forget(s) }
        waiting = nil
    }
    func cancelWaiting() {
        forgetWaiting()
        send("cancel")
    }
    private var shown: PairingRequest?, dialog: Dialog?
    /// Closed without an answer: the page still has it.
    private var later: PairingRequest?

    var signature: String { "\(loaded) \(problem ?? "") \(version)" }

    func start() {
        Service.shared.onChange.append { [self] in if !loaded { look() } }
        look()
        every(1) { [self] in
            ticks += 1
            if watched || (MainWindow.shared.page == .connect && MainWindow.shared.isShown) || ticks % 5 == 0 { look() }
            return true
        }
    }

    func look() {
        guard !asking, Service.shared.running else { return }
        asking = true
        Service.shared.ask(ControlRequest(command: "incoming-status")) { [self] r in
            asking = false
            took(r)
        }
    }

    private func took(_ r: ControlResponse?) {
        guard let r else { return }
        guard let s = r.incoming else {
            (now, suggested, loaded) = (Incoming.Snapshot(), [], true)
            problem = "The Tunnels service is another version than this window. Start it again: systemctl --user restart tunnels"
            return MainWindow.shared.refresh()
        }
        let before = now
        (now, suggested, loaded, problem) = (s.now, s.suggested ?? [], true, nil)
        if waiting != nil, now.invitedUntil == nil, now.asking == nil, before.invitedUntil != nil || before.asking != nil {
            // Its dialog was closed, so this is the only word about it.
            if before.asking == nil, inviting == nil { MainWindow.shared.toast("The invitation ran out. Nobody was let in.") }
            forgetWaiting()
        }
        if let was = before.asking, now.asking != was { answered(was, before) }
        askIfNew()
        MainWindow.shared.refresh()
    }

    /// Has the service do it. `then` gets what went wrong, or nil.
    func send(_ command: String, _ change: Incoming.Change? = nil, _ then: @escaping (String?, ControlResponse?) -> Void = { p, _ in if let p { MainWindow.shared.toast(p) } }) {
        var r = ControlRequest(command: "incoming-" + command)
        r.incoming = change
        Service.shared.ask(r) { [self] a in
            if let a, a.incoming != nil { took(a) }
            // A switch that moved without anything changing goes back.
            if a?.ok != true, MainWindow.shared.page == .connect { MainWindow.shared.pane.update(force: true) }
            then(a == nil ? Service.notRunning : a!.ok ? nil : a!.message ?? "The change could not be made. Try again.", a)
        }
    }

    // MARK: A computer that asks

    /// It opens by itself for whoever made the invitation, and never over
    /// another dialog.
    func askIfNew() {
        guard shown == nil, let r = now.asking, r != later, MainWindow.shared.isShown else { return }
        if let d = inviting { inviting = nil; d.quiet(); return after(0.25) { [self] in askIfNew() } }
        if MainWindow.shared.dialogs.isEmpty { show(r) }
    }

    /// From the page or the notification.
    func answer() {
        later = nil
        look()
        askIfNew()
    }

    private func show(_ r: PairingRequest) {
        shown = r
        let d = approve(r, suggested)
        dialog = d
        d.closing { [self] in
            later = r
            (dialog, shown) = (nil, nil)
            onMain { MainWindow.shared.refresh() }
        }
    }

    private func answered(_ r: PairingRequest, _ before: Incoming.Snapshot) {
        dialog?.quiet()
        (dialog, shown, later) = (nil, nil, nil)
        let old = Set(before.computers.map(\.id)), name = SafeText.line(r.name)
        MainWindow.shared.toast(now.computers.contains { !old.contains($0.id) } ? "\(name) can connect now" : "The pairing with \(name) ended. Nothing was kept.")
    }

    // MARK: What can be done

    func menu() -> [MenuItem] {
        [.item("Activity") { showActivity() }, .item("Who can reach this computer…") { reach() }, .line,
         .item("New key for this computer…", danger: true) { [self] in
             confirm("Make a new key for this computer?", "Every computer you use from here is removed, because each one trusts the old key only. Pair them again afterwards. Do this if someone else may have got hold of this computer's key.", "Make a new key") { self.send("new-key") }
         }]
    }

    func menu(_ c: ConnectFile.PairedComputer) -> [MenuItem] {
        [.item("Rename…") { [self] in askLine("Rename \(SafeText.line(c.name))", "Name", c.name, yes: "Rename") { self.send("rename", .init(id: c.id, name: $0.trimmingCharacters(in: .whitespaces))) } },
         .item("Copy its key's fingerprint") { copy(c.fingerprint, toast: "Copied the fingerprint") },
         .item(c.postQuantum == true ? "Don\u{2019}t require post-quantum encryption" : "Require post-quantum encryption") { [self] in
             send("encryption", .init(id: c.id, postQuantum: c.postQuantum != true)) { p, _ in
                 MainWindow.shared.toast(p ?? (c.postQuantum == true ? "Standard encryption is allowed again" : "Only post-quantum encryption gets in now"))
             }
         }, .line,
         .item("Revoke…", danger: true) { [self] in revoke(c) }]
    }

    func revoke(_ c: ConnectFile.PairedComputer) {
        let name = SafeText.line(c.name)
        confirm("Revoke \(name)?", "Its connection closes at once, and what you have open through it ends. It can't log in here again until you pair it with a new invitation. Nothing on \(name) itself is changed or deleted.", "Revoke") { [self] in
            send("revoke", .init(id: c.id)) { p, _ in MainWindow.shared.toast(p ?? "Revoked \(name)") }
        }
    }

    /// Turned on, it gets a port that is free now.
    func set(_ s: IncomingService, on: Bool) { send("allow", .init(id: s.id.computer, service: s.service, ports: on ? nil : [0])) }

    func changePort(_ s: IncomingService, _ c: ConnectFile.PairedComputer) {
        askLine("Port for \(SafeText.line(s.service.name)) on \(SafeText.line(c.name))", "127.0.0.1:", "\(s.localPort ?? 0)", yes: "Use this port") { [self] t in
            guard let p = Int(t.trimmingCharacters(in: .whitespaces)), p > 0 else { return MainWindow.shared.toast(Wording.incoming(.badPorts)) }
            send("allow", .init(id: c.id, service: s.service, ports: [p]))
        }
    }
}

/// For the sidebar: a question first, then trouble, then what is on.
var connectHint: String {
    let r = Receive.shared
    if r.now.asking != nil { return "Asks" }
    if case .failed = r.now.receiver { return "!" }
    if case .waiting = r.now.receiver { return "!" }
    let out = MacLinks.shared.hint
    return out == "!" || out == "On" || !r.now.on ? out : "On"
}

private func narrow(_ e: W, _ chars: Int32) -> W {
    tg_text_width(e, chars)
    gtk_widget_set_hexpand(e, 0)
    return middle(e)
}

// MARK: Invite

/// Makes an invitation. Until this computer listens where the other one can
/// reach it, there is nothing to invite to.
func invite() {
    let r = Receive.shared, networks = LocalNetwork.list()
    let d = Dialog("Use another computer from here", width: 540)
    func onlyHere() -> Bool { r.now.address.hasPrefix("127.") }
    // One that still waits is shown again, not replaced.
    let was = r.now.invitedUntil == nil ? nil : r.takeWaiting()
    var place = was?.place ?? (networks.isEmpty ? 1 : 0), code = was?.code, secret = was?.secret, shows = false, busy = false, ended = false
    var cancelled = false, restore = was
    let below = vbox(12)

    func usual() -> String {
        if place == 1 && (onlyHere() || r.now.everyNetwork) { return "10.0.2.2" }
        if place == 2 && onlyHere() { return "" }
        return r.now.everyNetwork ? networks.first?.address ?? "" : onlyHere() ? "" : r.now.address
    }
    var host = "", port = ""
    /// With the address as it is typed: it says nothing about who may come in.
    func ready() -> Invitation? { Int(port.trimmingCharacters(in: .whitespaces)).flatMap { p in try? code?.at(host: host.trimmingCharacters(in: .whitespaces), port: p) } }
    func forget() { if let s = secret { secret = nil; tg_copy_forget(s) } }
    func cancel() { cancelled = true; d.close() }

    let line = vbox(0), left = text("", "sb s")
    func drawCode() {
        guard code != nil else {
            setText(left, "")
            return fill(line, [ended ? hbox(12, wide(para("This invitation has ended. Nobody was let in.", "dim")), button("New invitation", .retry) { make() }) : para("Making an invitation…", "dim")])
        }
        let text0 = ready()?.text
        let shown = text(shows ? text0 ?? "" : "tunnels1-" + String(repeating: "•", count: 24), "mono s", middle: true)
        named(shown, shows ? "The invitation" : "The invitation, hidden")
        let cp = button("Copy", .copy, .primary) {
            guard let t = ready()?.text else { return }
            forget()
            secret = tg_copy_secret(t)
            MainWindow.shared.toast("Copied the invitation")
        }
        enabled(cp, text0 != nil)
        fill(line, [hbox(8, wide(css("well", shown)), button(shows ? "Hide" : "Show") { shows.toggle(); drawCode() }, cp),
                    text0 == nil ? para("Type an address and a port first.", "warn s") : nil])
    }
    func make() {
        guard !busy else { return }
        (busy, ended, code) = (true, false, nil)
        forget()
        drawCode()
        // The address is put in when it is copied: it may still be typed over.
        func ask(_ tries: Int) {
            guard d.showing else { busy = false; return }
            r.send("invite", .init(address: "127.0.0.1")) { p, a in
                if let t = a?.invitation, let i = try? Invitation(text: t) {
                    (busy, code) = (false, i)
                    if !d.showing { r.send("cancel"); return }
                    return drawCode()
                }
                // It needs a moment to start listening.
                if tries > 0, a?.incoming.map({ $0.now.on && ($0.now.receiver == .starting || $0.now.receiver == .off) }) == true { return after(0.4) { ask(tries - 1) } }
                (busy, ended) = (false, true)
                fill(line, [note(p ?? "No invitation could be made.", .bad, button("Try again", .retry) { make() })])
            }
        }
        if r.now.on { ask(20) } else { r.send("on") { p, _ in if let p { busy = false; fill(line, [note(p, .bad)]) } else { ask(25) } } }
    }
    func draw() {
        host = restore?.host ?? usual()
        port = restore?.port ?? "\(r.now.port)"
        restore = nil
        if place != 1 && onlyHere() {
            d.foot(nil, button("Cancel") { cancel() })
            return fill(below, [note("This computer listens for itself and its virtual machines only, so the other one can't reach it yet.", .warn),
                                start(button("Choose who can reach it…", nil, .primary) { r.inviting = nil; cancel(); after(0.25) { reach { invite() } } })])
        }
        let h = narrow(entry(host, hint: "192.168.1.20") { host = $0; drawCode() }, 15), p = narrow(entry(port) { port = $0; drawCode() }, 6)
        named(h, "Address of this computer, seen from the other one"); named(p, "Port")
        let cmd = "tunnels connect pair"
        fill(below, [hbox(10, wide(para("This computer, seen from there", "dim s")), h, text("port", "dim s"), p),
                     hbox(8, wide(text("Invitation", "sb")), left), line,
                     para("Treat it like a password. On the other computer, open Tunnels, then Connect, and paste it. If it has no window there, run this and paste it when asked:", "dim s"), codeLine(cmd)])
        d.foot(nil, button("Cancel the invitation") { cancel() },
               button("Close, keep waiting", nil, .primary) { d.close() })
        if code == nil { make() } else { drawCode() }
    }
    d.add(text("Where is the other computer?", "sb"),
          options([("On my network", networks.isEmpty ? "This computer is on no network now" : "A home server, a laptop or a Mac"),
                   ("A virtual machine on this computer", "With QEMU's own network it reaches this one at 10.0.2.2"),
                   ("Somewhere else", "Over a VPN, or an address you type")], at: place) { place = $0; draw() }, below)
    // They are taken out and put back.
    for w in [line, left] { g_object_ref_sink(w) }
    // Closed, it stays open unless it was cancelled, and the page says so.
    func stop() {
        r.inviting = nil
        if !cancelled, let c = code, r.now.invitedUntil != nil {
            return r.keep(.init(code: c, place: place, host: host, port: port, secret: secret, until: r.now.invitedUntil))
        }
        forget()
        r.forgetWaiting()
        if r.now.invitedUntil != nil || busy { r.send("cancel") }
    }
    d.closing(stop)
    r.inviting = d
    d.open()
    draw()
    every(1) {
        guard d.showing else {
            // Not kept: its copy must not stay on the clipboard.
            if r.waiting == nil { forget() }
            for w in [line, left] { g_object_unref(w) }
            return false
        }
        if code != nil {
            let s = r.now.invitedUntil.map { Int($0.timeIntervalSinceNow) } ?? 0
            if s <= 0, r.now.asking == nil, !busy { (code, ended) = (nil, true); forget(); drawCode() } else { setText(left, "Works once, for \(max(0, s) / 60) min \(max(0, s) % 60) s") }
        }
        return true
    }
}

// MARK: Approve

private func approve(_ r: PairingRequest, _ suggested: [Int]) -> Dialog {
    let name = SafeText.line(r.name)
    let d = Dialog("\(name) wants to connect", width: 540), why = vbox(0)
    var same = false, sent = false
    // SSH protects itself. Anything else is the person's choice.
    var on = r.services.map { $0.port == 22 && $0.isLocal }
    var ports = r.services.indices.map { suggested.indices.contains($0) && suggested[$0] > 0 ? "\(suggested[$0])" : "" }
    var ok: W!
    func chosen() -> [Int]? {
        var out: [Int] = []
        for i in on.indices {
            guard on[i] else { out.append(0); continue }
            guard let p = Int(ports[i].trimmingCharacters(in: .whitespaces)), (1024...65535).contains(p), !out.contains(p) else { return nil }
            out.append(p)
        }
        return out
    }
    func judge() { enabled(ok, same && !sent && chosen() != nil) }
    ok = button("Approve \(name)", nil, .primary) {
        guard let p = chosen(), same, !sent else { return }
        sent = true
        judge()
        fill(why, [para("Waiting for \(name) to confirm…", "dim s")])
        Receive.shared.send("approve", .init(request: r, name: r.name, ports: p)) { p, _ in
            guard let p, d.showing else { return }
            sent = false
            judge()
            fill(why, [note(p, .bad)])
        }
    }
    let rows = r.services.enumerated().map { i, s -> W in
        let e = narrow(entry(ports[i], mono: true) { ports[i] = $0; judge() }, 6)
        named(e, "Port on this computer for \(SafeText.line(s.name))")
        enabled(e, on[i])
        return css("row", hbox(12, toggle(on[i], "Use \(SafeText.line(s.name))") { on[i] = $0; enabled(e, $0); judge() },
                               middle(wide(vbox(1, text(SafeText.line(s.name), "sb"), para(s.isLocal ? "Port \(s.port) on \(name)" : "\(s.host), port \(s.port): another machine, through \(name)", "dim s")))),
                               text("127.0.0.1:", "dim s"), middle(e)))
    }
    d.add(para("It used your invitation just now. The name is what the computer calls itself.", "dim s"),
          css("card row", vbox(4, text("Its key", "sb"), para(HostKeys.grouped(r.fingerprint), "mono", selectable: true))),
          checkbox("The other computer shows the same key", false) { same = $0; judge() },
          text("What you want to use from it", "sb"),
          rows.isEmpty ? para("It offers nothing yet. You can allow services later.", "dim") : card(rows),
          para("\(name) gets no shell, no files and no commands here. You can change this or revoke it at any time.", "dim s"),
          para("Every program on this computer can use these ports, also web pages open in a browser. Turn on a service that asks for no password only if that is fine.", "dim s"), why)
    d.foot(button("Refuse") { Receive.shared.send("refuse", .init(request: r)) }, ok)
    judge()
    // No key approves it: a stray Enter must not.
    d.open()
    return d
}

// MARK: Who can reach this computer

func reach(_ then: @escaping () -> Void = {}) {
    let s = Receive.shared.now, networks = LocalNetwork.list()
    let d = Dialog("Who can reach this computer", width: 540)
    // From an invitation it is a network that is wanted.
    let wants = s.address.hasPrefix("127.") && !networks.isEmpty && s.computers.isEmpty
    var way = s.everyNetwork ? 2 : s.address.hasPrefix("127.") && !wants ? 0 : networks.isEmpty && s.address.hasPrefix("127.") ? 0 : 1
    var address = !s.everyNetwork && !s.address.hasPrefix("127.") ? s.address : networks.first?.address ?? ""
    var port = "\(s.port)", sure = false
    let below = vbox(12), wall = vbox(8), why = vbox(0)
    var ok: W!
    func target() -> String { way == 0 ? "127.0.0.1" : way == 2 ? "0.0.0.0" : address }
    func number() -> Int? { Int(port.trimmingCharacters(in: .whitespaces)).flatMap { (1024...65535).contains($0) ? $0 : nil } }
    func judge() {
        let words = way == 2 ? "Listen on every network" : "Listen on \(target())"
        if let l = gtk_widget_get_first_child(ok).flatMap({ gtk_widget_get_first_child($0) }) { setText(l, words) }
        named(ok, words)
        enabled(ok, number() != nil && !target().isEmpty && (way != 2 || sure))
        guard way != 0, let f = Firewall.on(), let p = number() else { return fill(wall, []) }
        let range = way == 2 ? "0.0.0.0/0" : networks.first { $0.address == address }?.range ?? address + "/32"
        fill(wall, [text("Your firewall may block this port", "sb"),
                    para("\(f.name) is on here. Tunnels never changes it. To let \(way == 2 ? "every network" : "your network") in, run this in a terminal:", "dim s"),
                    codeLine(f.command(from: range, port: p))])
    }
    ok = button("Listen", nil, .primary) {
        guard let p = number() else { return }
        enabled(ok, false)
        Receive.shared.send("address", .init(address: target(), port: p, everyNetwork: way == 2)) { bad, _ in
            if let bad { fill(why, [note(bad, .bad)]); return judge() }
            // Chosen for others to come: it is turned on with the address.
            d.close()
            after(0.25, then)
        }
    }
    func draw() {
        let e = narrow(entry(port) { port = $0; judge() }, 6)
        named(e, "Port")
        var names = networks.map { "\($0.interface), \($0.address)" }, at = networks.firstIndex { $0.address == address }
        if at == nil, !address.isEmpty { names.append("\(address), not here now"); at = names.count - 1 }
        let which = way == 1 && !names.isEmpty ? wide(named(choice(names, at: at ?? 0) { i in if networks.indices.contains(i) { address = networks[i].address; after(0.05, draw) } }, "Network")) : spacer()
        fill(below, [hbox(10, way == 1 ? text("Network", "dim s") : nil, which, text("Port", "dim s"), e),
                     way == 1 ? note("Everyone on this network can reach the port and try to log in. Without a key you approved they are refused. On another network, Tunnels stops listening. It never switches to a wider address by itself.", .warn) : nil,
                     way == 1 ? Wording.virtualMachineOnly(address).map { note($0, .bad) } : nil,
                     way == 2 ? note("Everyone on every network this computer joins, public Wi-Fi too, can reach the port and try to log in. Without a key you approved they are refused.", .warn) : nil,
                     way == 2 ? checkbox("Listen on every network", sure) { sure = $0; judge() } : nil])
        judge()
    }
    d.add(para("Paired computers log in on this address. Anyone who can reach it still needs a key you approved.", "dim s"),
          options([("Only this computer and its virtual machines", "127.0.0.1"),
                   ("One network", networks.isEmpty ? "This computer is on no network now" : "Computers at home or at work"),
                   ("Every network", "0.0.0.0. Asks you to confirm")], at: way) { way = $0; draw() }, below, wall,
          para("The ports you use, such as 127.0.0.1:2223, stay on this computer only.", "dim s"),
          s.computers.isEmpty ? nil : para("Paired computers keep the address they were paired with. Pair them again if it changes for them.", "dim s"), why)
    d.foot(button("Cancel") { d.close() }, ok)
    draw()
    d.open()
}

// MARK: Activity

func showActivity() {
    Receive.shared.send("activity") { p, a in
        guard let all = a?.incoming?.activity else { return MainWindow.shared.toast(p ?? Service.notRunning) }
        let d = Dialog("Activity", width: 600), today = DateFormatter(), before = DateFormatter()
        today.timeStyle = .short
        before.setLocalizedDateFormatFromTemplate("dMMMjmm")
        func look(_ k: ConnectActivity.Kind) -> (Glyph, String) {
            switch k {
            case .connected, .approved, .turnedOn, .serviceAllowed: return (.check, "ok")
            case .loginRefused, .receiverProblem: return (.alert, "bad")
            case .portRefused: return (.alert, "warn")
            case .invited, .pairingAsked, .newIdentity: return (.key, "acc")
            case .disconnected: return (.offline, "off")
            case .turnedOff, .invitationClosed, .pairingEnded, .refused, .revoked, .serviceRefused: return (.close, "off")
            }
        }
        let newest = Array(all.reversed())
        d.add(newest.isEmpty ? para("Nothing has happened yet.", "dim") : card(newest.map { a in
            let w = Wording.activity(a), l = look(a.kind)
            return line(w.title, w.detail, left: badge(l.0, l.1), size(text((Calendar.current.isDateInToday(a.date) ? today : before).string(from: a.date), "dim s"), 100))
        }), para("Kept on this computer only. It never holds keys, invitations or what you send.", "dim s"))
        let iso = ISO8601DateFormatter()
        let cp = button("Copy", .copy) {
            copy(newest.map { let w = Wording.activity($0); return "\(iso.string(from: $0.date))  \(w.title). \(w.detail)" }.joined(separator: "\n"), toast: "Copied the activity")
        }
        enabled(cp, !newest.isEmpty)
        d.foot(cp, button("Done", nil, .primary) { d.close() })
        d.open()
    }
}
