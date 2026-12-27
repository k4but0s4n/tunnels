import CTunnelsGTK
import Foundation
import TunnelsCore

/// A forward while it is edited: ports are text, so half-typed ones are fine.
struct ForwardDraft: Equatable {
    var base: Forward
    var listen: String, target: String

    init(_ f: Forward) {
        base = f
        listen = f.listenPort == 0 ? "" : "\(f.listenPort)"
        target = f.targetPort == 0 || f.kind == .dynamic ? "" : "\(f.targetPort)"
    }
    init(_ k: ForwardKind, _ l: Int = 0, _ t: Int = 0) {
        self.init(Forward(kind: k, listenPort: l, targetHost: k == .dynamic ? "" : "localhost", targetPort: t))
    }
    var forward: Forward {
        var f = base
        f.listenPort = Int(listen.trimmingCharacters(in: .whitespaces)) ?? 0
        f.targetPort = f.kind == .dynamic ? 0 : Int(target.trimmingCharacters(in: .whitespaces)) ?? 0
        if f.kind == .dynamic { f.targetHost = "" } else if f.targetHost.isEmpty { f.targetHost = "localhost" }
        if f.kind != .remote { f.bindAddress = nil }
        if f.kind != .local { (f.web, f.service, f.container, f.openPath, f.localName, f.targetSocket) = (nil, nil, nil, nil, nil, nil) }
        return f
    }
    var isComplete: Bool { let f = forward; return f.listenPort > 0 && (f.kind == .dynamic || f.targetPort > 0 || f.targetSocket != nil) }
    var line: String {
        let f = forward
        guard isComplete else { return "Fill in the ports" }
        switch f.kind {
        case .local: return "This computer \(f.listenPort) → " + (f.targetSocket ?? "\(f.targetHost):\(f.targetPort)")
        case .remote: return "Server \(f.listenPort) → \(f.targetHost):\(f.targetPort)"
        case .dynamic: return "SOCKS proxy at localhost:\(f.listenPort)"
        }
    }
}

/// New tunnel, and Edit tunnel.
final class Editor {
    private var t: Tunnel
    private let isNew: Bool
    private let old: Tunnel?
    private var port: String
    private var drafts: [ForwardDraft]
    private var checkPort = ""
    private var agentKeys: [AgentKey] = []
    private let dialog: Dialog
    private let form = wide(vbox(11)), side = size(vbox(12), 250), problems = vbox(6)
    private let picture = vbox(0), forwardList = vbox(8), extras = vbox(0), command = para("", "mono xs", selectable: true)
    private var hostNote: W!, keyRow: W!, save: W!, nameEntry: W!, copyCommand: W!
    /// Save or Test was pressed: what is still missing turns red.
    private var tried = false
    private var looked = 0
    private var notes: [String]
    /// "Describe it", and what AI made of the sentence.
    private let ask = vbox(9)
    private var sentence = ""
    private var described: AIDraft?
    private var asking: AICancel?
    private var askProblem: String?
    private var askParts: (entry: W, pick: W, go: W, said: W)?
    /// The sentence is being changed after it filled in the form.
    private var changing = false
    private var marks: [AIDraft.Field: W] = [:]
    /// The jump host is in the form twice after a description.
    private var through: W?, hop: W?
    private let done: () -> Void

    init(_ tunnel: Tunnel, isNew: Bool, notes: [String] = [], done: @escaping () -> Void = {}) {
        t = tunnel
        self.isNew = isNew
        old = isNew ? nil : tunnel
        self.notes = notes
        self.done = done
        port = "\(tunnel.port)"
        drafts = tunnel.forwards.isEmpty ? [ForwardDraft(.local)] : tunnel.forwards.map(ForwardDraft.init)
        checkPort = tunnel.healthCheck.map { "\($0.port)" } ?? ""
        let wider = isNew && AI.shared.settings.canDescribe && !isNarrow
        dialog = Dialog(isNew ? "New tunnel" : "Edit tunnel", width: wider ? 900 : 860, height: 720)
        if wider { size(side, 290) }
        // The form is laid out again after a paste, and these are put back in
        // it: taking them out must not free them.
        for w in kept { g_object_ref_sink(UnsafeMutableRawPointer(w)) }
    }

    deinit { for w in kept { g_object_unref(UnsafeMutableRawPointer(w)) } }

    /// "Describe it" is on top of the right side. In a narrow window that side
    /// is under the form, so it goes before the form.
    private var describes: Bool { isNew && AI.shared.settings.canDescribe }
    private let isNarrow = MainWindow.shared.room != .wide
    private var showsCommand = false

    private var kept: [W] { [problems, picture, forwardList, extras, command, ask] }

    func open() {
        build()
        dialog.add(isNarrow ? vbox(16, form, isNew ? side : nil) : hbox(20, form, side))
        save = button(isNew ? "Add tunnel" : "Save", nil, .primary) { [self] in commit() }
        dialog.foot(button("Test connection") { [self] in
            guard check() else { return }
            showTest(tunnel)
        }, button("Cancel") { [self] in dialog.close() }, save)
        dialog.closing { [self] in asking?.cancel(); asking = nil; done() }
        dialog.open(focus: isNew ? nameEntry : nil)
    }

    private var tunnel: Tunnel {
        var x = t
        x.name = x.name.trimmingCharacters(in: .whitespaces)
        x.port = Int(port.trimmingCharacters(in: .whitespaces)) ?? 0
        x.forwards = drafts.map(\.forward)
        x.group = Tunnel.cleanGroup(x.group)
        if var c = x.healthCheck { c.port = Int(checkPort.trimmingCharacters(in: .whitespaces)) ?? 0; x.healthCheck = c }
        if let o = old { x.paused = o.paused }
        return x
    }

    // MARK: The form

    private func build() {
        t = tunnel.port == 0 ? t : tunnel
        marks = [:]
        through = nil
        let config = SSHConfig.load()
        let aliases = config.hostAliases
        nameEntry = entry(t.name, hint: "Cloud web") { [self] in t.name = $0; clear() }
        let group = entry(t.group ?? "", hint: "Optional: Work, Home lab") { [self] in t.group = $0 }
        let groups = GroupSections.make(Service.shared.plain, group: { $0.group }).compactMap(\.name)
        let host = entry(t.host, hint: "server.example.com") { _ in }
        let user = entry(t.user, hint: "the name before @ in name@server") { [self] in t.user = $0; clear() }
        on(host, "changed") { [self] in
            var h = value(host)
            // "user@server" as typed in an ssh command.
            if let at = h.lastIndex(of: "@") {
                let u = String(h[..<at]).trimmingCharacters(in: .whitespaces)
                h = String(h[h.index(after: at)...])
                if !u.isEmpty { t.user = u; tg_text_set(user, u) }
                onMain { tg_text_set(host, h) }
            }
            t.host = h.trimmingCharacters(in: .whitespaces)
            clear(); look()
        }
        let portEntry = entry(port) { [self] in port = $0; clear() }
        gtk_widget_set_hexpand(portEntry, 0)
        tg_text_width(portEntry, 5)
        named(portEntry, "SSH port")
        hostNote = text("", "s sb")
        tg_label_ellipsis_off(hostNote)

        let kinds: [ForwardKind] = [.local, .remote, .dynamic]
        let kind = segments(["Forward", "Reverse", "SOCKS proxy"], at: kinds.firstIndex(of: drafts[0].base.kind) ?? 0) { [self] i in
            drafts[0].base.kind = kinds[i]
            if drafts[0].base.targetHost.isEmpty { drafts[0].base.targetHost = "localhost" }
            changed()
        }
        keyRow = vbox(8)
        if described?.filled.contains(.through) == true, let j = t.jump {
            through = entry(j.host, hint: "bastion.example.com") { [self] in
                t.jump?.host = $0.trimmingCharacters(in: .whitespaces)
                if let h = hop, value(h) != $0 { tg_text_set(h, $0) }
                clear()
            }
        }
        if describes { buildAsk() }
        fill(form, [
            describes && isNarrow ? css("card ask", ask) : nil,
            hbox(8, kind, spacer(), button("Paste ssh command…", .copy) { [self] in
                pasteCommand { [self] got, n in take(got, n) }
            }),
            picture,
            notes.isEmpty ? nil : vbox(6, list: notes.map { note($0) }),
            aliases.isEmpty ? nil : field("SSH config", choice(["Not used"] + aliases, at: (aliases.firstIndex(of: t.sshConfigHost ?? "").map { $0 + 1 }) ?? 0, search: aliases.count > 8) { [self] i in
                guard i > 0 else { t.sshConfigHost = nil; return }
                let (x, n) = SSHConfig.load().tunnel(from: aliases[i - 1])
                take(x, n)
            }),
            field("Name", nameEntry, mark(.name)),
            field("Group", group, groups.isEmpty ? nil : menuButton(.down, "Pick a group", .soft) { groups.map { g in .item(g) { tg_text_set(group, g) } } }),
            // A mark leaves too little room for the note beside it.
            described == nil ? field("Server", host, text("port", "dim s"), portEntry, hostNote)
                : vbox(4, field("Server", host, text("port", "dim s"), portEntry, mark(.server)), pad(hostNote, 0, 0, 0, 116)),
            through.map { field("Through", $0, mark(.through)) },
            field("User", user, mark(.user)),
            keyRow,
            heading("Forwards"), forwardList,
            start(button("Add another forward", .plus, .link) { [self] in drafts.append(ForwardDraft(.local)); changed(); editDraft(drafts.count - 1) }),
            extras, problems,
        ])
        for l in [host, user, nameEntry, group] { tg_enter_presses_default(l) }
        buildKey(); buildExtras(); changed(); look()

        buildSide()
    }

    /// Beside the form: a sentence or a template to start from, and the command.
    private func buildSide() {
        copyCommand = button(describes ? "Copy" : "Copy command", .copy, small: describes) { [self] in copy(SSHCommandBuilder().commandLine(for: tunnel), toast: "Copied the ssh command") }
        showCommand()
        let templates: [(Glyph, String, String, ForwardDraft)] = [
            (.globe, "Web app on my server", "Forward 8080", ForwardDraft(.local, 8080, 8080)),
            (.server, "Database", "Postgres 5432, MySQL 3306", ForwardDraft(.local, 5433, 5432)),
            (.shield, "Private browsing proxy", "SOCKS on 1080", ForwardDraft(.dynamic, 1080)),
            (.laptop, "Show my dev server", "Reverse to port 3000", ForwardDraft(.remote, 8080, 3000))]
        // Still in the box it was in the last time round.
        if let p = gtk_widget_get_parent(command) { tg_remove(p, command) }
        let top = describes && !isNarrow ? css("card ask", ask) : nil
        fill(side, [top] + (described.map(understood) ?? [
            isNew ? text("Start from a template", "b") : nil,
            isNew ? card(templates.map { g, a, b, d in
                pressable(hbox(11, css("acc", drawn(g, 18)), wide(vbox(1, text(a, "sb s"), text(b, "dim xs")))), "row", name: a) { [self] in
                    if drafts.count == 1, !drafts[0].isComplete { drafts = [d] } else { drafts.append(d) }
                    if t.name.isEmpty { t.name = ["Web app", "Database", "Browsing proxy", "Dev server"][templates.firstIndex { $0.1 == a }!]; tg_text_set(nameEntry, t.name) }
                    changed()
                }
            }) : nil,
        ]))
        let box = css("card row", vbox(0, command)), title = "The command Tunnels runs"
        if describes {
            visible(box, showsCommand)
            var fold: W!
            fold = pressable(hbox(6, drawn(showsCommand ? .down : .right, 13), text(title, "sb s")), name: title) { [self] in showsCommand.toggle(); onMain { [self] in buildSide() } }
            for w in [rule(), hbox(6, wide(fold), copyCommand), box] as [W] { tg_append(side, w) }
        } else {
            for w in [isNew ? size(hbox(0), -1, 4) : nil, text(title, "b"), box, start(copyCommand)] { if let w { tg_append(side, w) } }
        }
    }

    /// Fills the form from ~/.ssh/config or a pasted command, keeping what
    /// was typed as the name and group.
    private func take(_ x: Tunnel, _ n: [String]) {
        described = nil
        var c = x
        c.id = t.id; c.paused = t.paused; c.group = t.group
        if !t.name.isEmpty { c.name = t.name }
        (c.healthCheck, c.networkRule, c.onDemand) = (t.healthCheck, t.networkRule, t.onDemand)
        let mine = drafts.filter(\.isComplete)
        t = c
        port = "\(c.port)"
        drafts = !c.forwards.isEmpty ? c.forwards.map(ForwardDraft.init) : mine.isEmpty ? [ForwardDraft(.local)] : mine
        notes = n
        onMain { [self] in build() }
    }

    // MARK: Describe it

    /// One sentence fills in the form. Nothing is sent before "Fill in".
    private func buildAsk() {
        let ai = AI.shared, all = ai.settings.accounts
        guard let a = all.first else { return }
        let hint = pad(top(para(Wording.AI.describeHint, "dim")), 8, 11, 0, 11)
        gtk_widget_set_can_target(hint, 0)
        visible(hint, sentence.isEmpty)
        let area = textArea(sentence, height: 74, mono: false) { [self] in
            // Return asks, as in any other field. Pasted lines are one sentence.
            let isReturn = $0.count == sentence.count + 1 && $0.filter(\.isNewline).count == sentence.filter(\.isNewline).count + 1
            if !isReturn { sentence = $0 }
            visible(hint, $0.isEmpty)
            if isReturn { return onMain { [self] in buildAsk(); describe() } }
            if described != nil, !changing { changing = true; onMain { [self] in showAsk() } }
        }
        let e = area.view, field = tg_overlay(area.box)!
        tg_overlay_add(field, hint)
        named(e, Wording.AI.describe)
        let who = all.count > 1 ? menuButton(.down, "Choose the AI", .soft) { all.map { x in .item(x.name) { [self] in ai.prefer(x); buildAsk() } } } : nil
        let model = modelMenu(a, again: { [self] in if dialog.showing { buildAsk() } }) { [self] in ai.use($0, for: a); buildAsk() }
        let pick = hbox(6, wide(text(Wording.AI.reader(a), "dim s", middle: true)), who, model), go = hbox(0), said = para("", "s")
        askParts = (e, pick, go, said)
        fill(ask, [hbox(8, css("acc", drawn(.spark, 16)), text(Wording.AI.describe, "b")), field, pick, go])
        showAsk()
    }

    /// What its button does now, and the words under it.
    private func showAsk() {
        guard let (e, pick, go, said) = askParts else { return }
        let isDone = described != nil && !changing
        enabled(e, asking == nil); enabled(pick, asking == nil)
        css(said, "warn", askProblem != nil); css(said, "dim", askProblem == nil)
        setText(said, asking != nil ? Wording.AI.asking : askProblem ?? (isDone ? Wording.AI.describeDone : Wording.AI.describeText))
        let act = asking != nil ? button("Stop") { [self] in asking?.cancel(); asking = nil; onMain { [self] in showAsk() } }
            : isDone ? button(Wording.AI.change) { [self] in changing = true; onMain { [self] in showAsk(); gtk_widget_grab_focus(e) } }
            : wide(button(Wording.AI.fillIn, nil, .primary) { [self] in describe() })
        // Beside its button once it is short, and under it before.
        g_object_ref(UnsafeMutableRawPointer(said))
        if let p = gtk_widget_get_parent(said) { tg_remove(p, said) }
        fill(go, asking != nil || isDone ? [hbox(8, middle(wide(said)), middle(act))] : [vbox(8, act, said)])
        g_object_unref(UnsafeMutableRawPointer(said))
    }

    private func describe() {
        let q = sentence.trimmingCharacters(in: .whitespacesAndNewlines), ai = AI.shared
        guard asking == nil, !q.isEmpty, let a = ai.settings.accounts.first else { return }
        let cancel = AICancel(), tunnels = Service.shared.tunnels
        asking = cancel
        askProblem = nil
        // Not from inside the signal of a widget that goes away.
        onMain { [self] in showAsk() }
        ai.work({ [engine = ai.engine] in try AIDescribe.ask(q, engine, a, tunnels: tunnels, cancel: cancel).0 }) { [self] r in
            // Stopped, or closed.
            guard asking === cancel else { return }
            asking = nil
            switch r {
            case .success(let d): take(d)
            case .failure(let p): askProblem = Wording.AI.problem(p, a); showAsk()
            }
        }
    }

    /// The group stays, and so do a name and a key that the person chose.
    private func take(_ d: AIDraft) {
        let mine = t.name.isEmpty || isFilled(.name) ? nil : t.name
        var c = d.tunnel
        c.id = t.id; c.group = t.group
        if let mine { c.name = mine }
        if !d.filled.contains(.key), !isFilled(.key) { (c.keyPath, c.agent) = (t.keyPath, t.agent) }
        if c.jump?.keyPath.isEmpty == true { c.jump?.keyPath = c.keyPath }
        (c.healthCheck, c.networkRule, c.onDemand) = (t.healthCheck, t.networkRule, t.onDemand)
        t = c
        port = "\(c.port)"
        drafts = c.forwards.map(ForwardDraft.init)
        notes = []
        described = d
        changing = false
        build()
        tg_announce(ask, Wording.AI.describeDone)
    }

    /// AI filled in this field, and nobody changed it since.
    private func isFilled(_ f: AIDraft.Field) -> Bool {
        guard let d = described, d.filled.contains(f) else { return false }
        switch f {
        case .name: return t.name == d.tunnel.name
        case .server: return t.host == d.tunnel.host
        case .through: return t.jump?.host == d.tunnel.jump?.host
        case .user: return t.user == d.tunnel.user
        case .key: return t.agent == d.tunnel.agent && t.keyPath == d.tunnel.keyPath
        }
    }

    private func mark(_ f: AIDraft.Field) -> W? {
        guard described != nil else { return nil }
        let w = size(hbox(4), 74)
        marks[f] = w
        show(f, w)
        return w
    }
    private func show(_ f: AIDraft.Field, _ w: W) {
        fill(w, isFilled(f) ? [css("acc", drawn(.spark, 12)), text(Wording.AI.filledIn, "acc sb xs")] : f == .key ? [text(Wording.AI.yourChoice, "warn sb xs")] : [])
    }

    /// Beside the form that a sentence filled in.
    private func understood(_ d: AIDraft) -> [W?] {
        func said(_ g: Glyph, _ c: String, _ s: String) -> W { hbox(9, top(css(c, drawn(g, 15, weight: 2.2))), wide(para(s, "s", selectable: true))) }
        var out: [W?] = []
        if !d.understood.isEmpty { out += [text(Wording.AI.understoodTitle, "b"), vbox(9, list: d.understood.map { said(.check, "ok", $0) })] }
        if !d.choose.isEmpty {
            out += [out.isEmpty ? nil : rule(), text(Wording.AI.chooseTitle, "b"), vbox(9, list: d.choose.map { said($0 == Wording.AI.chooseKey ? .key : .edit, "warn", $0) })]
        }
        if let p = d.plain { out += [rule(), text(Wording.AI.plainTitle, "b"), para(p, "dim s", selectable: true)] }
        return out
    }

    private func buildKey() {
        let agents = AgentPreset.available()
        let byAgent = t.agent != nil
        let which = field("Key", segments(["A key file", "From an ssh agent"], at: byAgent ? 1 : 0) { [self] i in
            if i == 1 {
                let env = ProcessInfo.processInfo.environment["SSH_AUTH_SOCK"] ?? ""
                t.agent = AgentKey(socket: agents.first?.socket ?? env, publicKey: "")
            } else { t.agent = nil }
            clear()
            onMain { [self] in buildKey() }
        }, mark(.key))
        if let a = t.agent {
            let sock = entry(a.socket, hint: "~/path/to/agent.sock", mono: true) { [self] in t.agent?.socket = $0 }
            var names = agentKeys.map(\.label), at = agentKeys.firstIndex { $0.blob == a.blob } ?? -1
            if at < 0 { names.insert(a.publicKey.isEmpty ? "Choose a key" : a.label + " (not offered now)", at: 0); at = 0 }
            let extra = names.count - agentKeys.count
            let pick = choice(names, at: at) { [self] i in if i >= extra { t.agent = agentKeys[i - extra]; clear() } }
            let say = para("Only this key is offered. The agent may ask you to approve each login.", "dim s")
            let ask = { [self] in
                let s = t.agent?.socket.trimmingCharacters(in: .whitespaces) ?? ""
                guard !s.isEmpty else { return setText(say, "Enter the agent's socket path. 1Password: ~/.1password/agent.sock") }
                background({ AgentList.keys(socket: s) }) { [self] r in
                    guard t.agent != nil else { return }
                    switch r {
                    case .success(let k):
                        let fresh = k.map { AgentKey(socket: s, publicKey: $0.publicKey) }
                        let same = fresh == agentKeys
                        agentKeys = fresh
                        if t.agent?.publicKey.isEmpty == true, fresh.count == 1 { t.agent = fresh[0] }
                        if !same { buildKey() }
                    case .failure(let f): setText(say, f.description)
                    }
                }
            }
            fill(keyRow, [which,
                          field("Agent", sock, agents.isEmpty ? nil : menuButton(.down, "Pick an agent", .soft) { agents.map { p in .item(p.name) { tg_text_set(sock, p.socket); ask() } } },
                                iconButton(.retry, "Ask the agent for its keys", .soft) { ask() }),
                          field("Agent key", start(pick)), pad(say, 0, 0, 0, 116)])
            if agentKeys.isEmpty { ask() }
        } else {
            let say = text("", "s")
            let judge = { [self] in
                let p = t.keyPath
                background({ TunnelValidator.keyProblem(p) ?? (KeyInspector.isEncrypted(path: p) ? "It has a passphrase: add it to your ssh agent, and pick it there." : nil) }) { why in
                    css(say, "bad", why != nil && !p.isEmpty); css(say, "ok", why == nil)
                    setText(say, p.isEmpty ? "Only this key is offered, never a second one." : why ?? "This key can be used")
                }
            }
            let keys = SSHKeys.list()
            let e = entry(tilde(t.keyPath), hint: "~/.ssh/id_ed25519", mono: true) { [self] in
                t.keyPath = ($0.trimmingCharacters(in: .whitespaces) as NSString).expandingTildeInPath
                clear(); judge()
            }
            fill(keyRow, [which, field("Key file", e, keys.isEmpty ? nil : menuButton(.down, "Pick a key", .soft) {
                keys.map { k in .item(k.name, hint: k.shortType) { tg_text_set(e, tilde(k.path)) } }
            }, button("Choose…") { [self] in pickFile(MainWindow.shared.window, "Choose a private key", folder: SSHKeys.directory) { [self] p in _ = self; tg_text_set(e, tilde(p)) } }),
                          pad(say, 0, 0, 0, 116)])
            judge()
        }
    }

    private func buildExtras() {
        func setting(_ title: String, _ sub: String, _ isOn: Bool, _ more: W?, _ change: @escaping (Bool) -> Void) -> W {
            let r = line(title, sub, toggle(isOn, title) { [self] v in change(v); clear(); onMain { [self] in buildExtras() } })
            return isOn && more != nil ? vbox(0, r, pad(more!, 0, 14, 12, 14)) : r
        }
        func small(_ s: String, _ hint: String, _ chars: Int, _ f: @escaping (String) -> Void) -> W {
            let e = entry(s, hint: hint, f); gtk_widget_set_hexpand(e, 0); tg_text_width(e, gint(chars)); return e
        }
        var way: W?
        hop = nil
        if let j = t.jump {
            let h = entry(j.host, hint: "bastion.example.com") { [self] in
                t.jump?.host = $0.trimmingCharacters(in: .whitespaces)
                if let w = through, value(w) != $0 { tg_text_set(w, $0) }
                clear()
            }
            hop = h
            let k = entry(tilde(j.keyPath), hint: "~/.ssh/id_ed25519", mono: true) { [self] in t.jump?.keyPath = ($0 as NSString).expandingTildeInPath; clear() }
            way = vbox(8, field("Jump host", h, text("port", "dim s"), named(small("\(j.port)", "22", 5) { [self] in t.jump?.port = Int($0) ?? 0; clear() }, "Jump host port")),
                       field("User", entry(j.user) { [self] in t.jump?.user = $0.trimmingCharacters(in: .whitespaces); clear() }),
                       field("Key file", k, button("Choose…") { pickFile(MainWindow.shared.window, "Choose a private key", folder: SSHKeys.directory) { p in tg_text_set(k, tilde(p)) } }))
        }
        var check: W?
        if let c = t.healthCheck {
            let kinds: [HealthCheck.Kind] = [.web, .port]
            check = vbox(8, segments(["A web page answers", "The port answers"], at: kinds.firstIndex(of: c.kind) ?? 0) { [self] i in t.healthCheck?.kind = kinds[i]; onMain { [self] in buildExtras() } },
                         c.kind == .web
                         ? hbox(8, segments(["https", "http"], at: c.https ? 0 : 1) { [self] i in t.healthCheck?.https = i == 0 }, text("localhost:", "dim"), small(checkPort, "port", 6) { [self] in checkPort = $0; clear() },
                                entry(c.path, hint: "/") { [self] in t.healthCheck?.path = $0 })
                         : hbox(8, text("Port on this computer", "dim"), small(checkPort, "port", 6) { [self] in checkPort = $0; clear() }),
                         para(c.kind == .web ? "Fine when any page comes back, even a login page. A server error, no answer in 10 s or a closed connection means the service is down."
                              : "Fine when the connection opens and stays open. For databases and other services that aren't web pages.", "dim s"))
        }
        let demand = t.onDemand.map { d in
            hbox(8, text("Stop after", "dim"), small("\(d.idleMinutes)", "10", 4) { [self] in t.onDemand = OnDemand(idleMinutes: Int($0) ?? OnDemand.defaultIdleMinutes) }, wide(text("minutes with nothing connected", "dim")))
        }
        let net = t.networkRule.map { r in
            hbox(8, segments(["Only on", "Not on"], at: r.mode == .onlyOn ? 0 : 1) { [self] i in t.networkRule?.mode = i == 0 ? .onlyOn : .notOn },
                 entry(r.networks.joined(separator: ", "), hint: "Studio, Home") { [self] in
                     t.networkRule?.networks = $0.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }; clear()
                 })
        }
        let hasLocal = drafts.contains { $0.base.kind == .local }
        let c = setting("Check that the service answers", "Knocks on the port on this computer every minute. It never logs in again.", t.healthCheck != nil, check) { [self] v in
            guard v else { t.healthCheck = nil; return }
            let f = drafts.first { $0.base.kind == .local && $0.isComplete }?.forward
            checkPort = f.map { "\($0.listenPort)" } ?? ""
            let web = f?.webScheme ?? .http
            t.healthCheck = HealthCheck(kind: web == .none ? .port : .web, port: f?.listenPort ?? 0, https: web == .https)
        }
        enabled(c, hasLocal || t.healthCheck != nil)
        fill(extras, [card([
            setting("Go through a jump host", t.jumpChain.count > 1 ? "\(t.jumpChain.count) servers, from the ssh config" : "With its own key and login limit", t.jump != nil, way) { [self] v in
                t.jump = v ? JumpHost(host: "", user: t.user, keyPath: t.agent == nil ? t.keyPath : "") : nil
                t.viaJumps = nil
            },
            c,
            setting("Only while something uses it", "Logs in when an app first connects, and stops when nothing does.", t.onDemand != nil, demand) { [self] v in t.onDemand = v ? OnDemand() : nil },
            setting("Depends on the Wi-Fi network", t.networkRule == nil ? "Works on any network now" : "Names, with a comma between them", t.networkRule != nil, net) { [self] v in t.networkRule = v ? NetworkRule(mode: .onlyOn, networks: []) : nil },
        ])])
    }

    /// The forwards, the picture and the command after one changed.
    private func changed() {
        clear()
        listForwards()
        draw()
    }

    private func listForwards() {
        fill(forwardList, [card(drafts.enumerated().map { i, d in
            let f = d.forward
            let names = [f.label, f.service, f.container].compactMap { $0 }.first
            return hbox(6, wide(pressable(hbox(10, wide(text(d.line, d.isComplete ? "" : tried ? "bad" : "dim", middle: true)), names.map { tag($0) }, drawn(.edit, 15)), "row", name: "Edit forward: " + d.line) { [self] in editDraft(i) }),
                        drafts.count > 1 ? pad(iconButton(.close, "Remove this forward", small: true) { [self] in drafts.remove(at: i); changed() }, 0, 8, 0, 0) : nil)
        })])
    }

    /// Only a command that would run: not one with blanks in it.
    private func showCommand() {
        let ready = !t.host.isEmpty && !t.user.trimmingCharacters(in: .whitespaces).isEmpty && drafts.allSatisfy(\.isComplete)
        setText(command, ready ? SSHCommandBuilder().commandLine(for: tunnel) : "Fill in the server, the user and the ports to see it.")
        css(command, "mono", ready); css(command, "dim", !ready)
        if let copyCommand { enabled(copyCommand, ready) }
    }

    private func draw() {
        let d = drafts[0], f = d.forward
        let here = f.kind == .remote ? (f.targetPort) : f.listenPort, there = f.kind == .local ? f.targetPort : f.kind == .remote ? f.listenPort : 0
        func stop(_ g: Glyph, _ a: String, _ b: String) -> W {
            size(vbox(3, center(badge(g, "acc", 38)), center(text(a, "sb s")), center(text(b, "dim xs"))), 116)
        }
        func link(_ s: String) -> W { wide(middle(vbox(4, size(css("cable", hbox(0)), -1, 3), center(text(s, "dim xs"))))) }
        let server = t.host.isEmpty ? "your server" : Wording.shortHost(t.host)
        let end = f.kind == .dynamic ? "any address" : f.kind == .remote ? "" : f.targetSocket != nil ? "a socket" : Wording.isLocal(f.targetHost) ? (f.label ?? f.service ?? "Service") : Wording.shortHost(f.targetHost)
        fill(picture, [css("card row", vbox(8, hbox(6, stop(.laptop, "This computer", here > 0 ? "port \(here)" : "a port"), link(f.kind == .remote ? "← encrypted SSH" : "encrypted SSH"),
                                                    stop(.server, server, f.kind == .remote && there > 0 ? "port \(there)" : t.jump.map { $0.host.isEmpty ? "" : "\(Wording.shortHost($0.host)) first" } ?? " "),
                                                    f.kind == .remote ? nil : size(middle(css("rule", hbox(0))), 34, 1),
                                                    f.kind == .remote ? nil : stop(f.kind == .dynamic ? .globe : .ports, end, f.kind == .local && there > 0 ? "port \(there)" : " ")),
                                            para(d.isComplete ? Wording.describe(f) + "." : "Fill in the ports to see where the traffic goes.", "dim s")))])
        showCommand()
    }

    private func editDraft(_ i: Int) {
        guard drafts.indices.contains(i) else { return }
        forwardDialog(drafts[i], tunnel: old, server: tunnel) { [self] d in
            guard drafts.indices.contains(i) else { return }
            drafts[i] = d
            changed()
            buildExtras()
        }
    }

    // MARK: Checks

    private func clear() {
        tg_clear(problems)
        for (f, w) in marks { show(f, w) }
        showCommand()
    }

    private func look() {
        looked += 1
        let mine = looked, h = t.jump?.host ?? t.host
        setText(hostNote, "")
        guard !h.isEmpty else { return }
        after(0.7) { [self] in
            guard looked == mine, dialog.showing || dialog.widget == nil else { return }
            background({ TunnelValidator.resolves(h) }) { [self] ok in
                guard looked == mine else { return }
                css(hostNote, "ok", ok); css(hostNote, "warn", !ok)
                setText(hostNote, ok ? "Found" : "Can't be found")
                draw()
            }
        }
    }

    @discardableResult private func check() -> Bool {
        tried = true
        listForwards()
        let x = tunnel
        let others = Service.shared.tunnels.filter { $0.id != x.id }
        let held = Set((old?.paused == false ? old!.forwards : []).filter { $0.kind != .remote }.map(\.listenPort))
        let list = TunnelValidator.validate(x, others: others, portsHeldByThisTunnel: held)
        fill(problems, list.map { note($0.message, $0.isWarning ? .warn : .bad) })
        let bad = list.contains { !$0.isWarning }
        if bad { after(0.05) { [self] in showProblems() } }
        return !bad
    }
    private func showProblems() {
        guard let s = gtk_widget_get_ancestor(problems, gtk_scrolled_window_get_type()) else { return }
        tg_scroll_to(s, 1e6)
        tg_announce(problems, "Something needs fixing")
    }

    private func commit() {
        guard check() else { return }
        let x = old.map { tunnel.keepingHiddenFields(of: $0) } ?? tunnel
        enabled(save, false)
        Service.shared.ask(ControlRequest(command: isNew ? "add" : "update", tunnel: x)) { [self] r in
            enabled(save, true)
            guard let r, r.ok else {
                fill(problems, [note(r?.message ?? Service.notRunning, .bad)])
                return showProblems()
            }
            dialog.close()
            MainWindow.shared.toast(r.message ?? "Saved")
            if isNew { TunnelsPage.current?.pick(x.id, open: false); MainWindow.shared.show(.tunnels) }
        }
    }
}

extension Wording {
    static func isLocal(_ h: String) -> Bool { ["localhost", "127.0.0.1", "::1", ""].contains(h.lowercased()) }
}

func editTunnel(_ id: UUID? = nil) {
    if let t = Service.shared.tunnel(id) { return Editor(t, isNew: false).open() }
    Editor(Tunnel(name: "", host: "", user: "", keyPath: SSHKeys.list().first { !$0.encrypted }?.path ?? "", forwards: []), isNew: true).open()
}

func duplicateTunnel(_ t: Tunnel) {
    var c = t
    c.id = UUID()
    c.name = t.name + " copy"
    let taken = Set(Service.shared.tunnels.flatMap { $0.forwards.filter { $0.kind != .remote }.map(\.listenPort) })
    var used = taken
    c.forwards = t.forwards.map { f in
        var f = f
        f.id = UUID()
        f.localName = nil
        if f.kind != .remote, let p = PortOwner.nextFreePort(after: f.listenPort, taken: used) { f.listenPort = p; used.insert(p) }
        return f
    }
    Editor(c, isNew: true).open()
}

func removeTunnel(_ t: Tunnel) {
    confirm("Remove \(t.name)?", "It disconnects now. It can be put back for 30 days, in Settings under General.", "Remove") { Service.shared.run("remove", t.id.uuidString) }
}

/// Add or change one forward of a saved tunnel.
func editForward(_ t: Tunnel, _ f: Forward?) {
    forwardDialog(f.map(ForwardDraft.init) ?? ForwardDraft(.local), tunnel: t, server: t) { d in
        var x = t
        if let i = x.forwards.firstIndex(where: { $0.id == d.base.id }) { x.forwards[i] = d.forward } else { x.forwards.append(d.forward) }
        Service.shared.ask(ControlRequest(command: "update", tunnel: x)) { MainWindow.shared.toast($0?.message ?? Service.notRunning) }
    }
}

/// One forward: a port, a container by name, or a socket on the server.
func forwardDialog(_ d0: ForwardDraft, tunnel saved: Tunnel?, server: Tunnel, _ done: @escaping (ForwardDraft) -> Void) {
    var d = d0
    let dialog = Dialog(d0.isComplete ? "Edit forward" : "New forward", width: 540)
    let box = vbox(12), why = vbox(0)
    var listing: ServerPorts.Listing?
    var asked = false
    var reach = d.base.container != nil ? 1 : d.base.targetSocket != nil ? 2 : 0
    func build() {
        let kinds: [ForwardKind] = [.local, .remote, .dynamic]
        let free = text("", "s sb")
        func judge() {
            let p = Int(d.listen) ?? 0
            guard d.base.kind != .remote, p > 0 else { return setText(free, "") }
            let mine = saved?.forwards.contains { $0.listenPort == p && $0.kind != .remote } == true && saved?.paused == false
            background({ mine || TunnelValidator.isLocalPortFree(p) ? nil : (PortOwner.systemLookupName(p) ?? "another program") }) { who in
                css(free, "ok", who == nil); css(free, "bad", who != nil)
                setText(free, who.map { "Used by \($0)" } ?? "Free")
            }
        }
        func number(_ s: String, _ name: String, _ f: @escaping (String) -> Void) -> W {
            let e = entry(s, hint: "port", f); gtk_widget_set_hexpand(e, 0); tg_text_width(e, 7); return named(e, name)
        }
        let listen = number(d.listen, "Port") { d.listen = $0; tg_clear(why); judge() }
        let label = field("Label", entry(d.base.label ?? "", hint: "Optional: Orders database") { d.base.label = $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0 })
        var rows: [W?] = [field("Direction", start(segments(["Forward", "Reverse", "SOCKS proxy"], at: kinds.firstIndex(of: d.base.kind)!) { i in
            d.base.kind = kinds[i]
            if d.base.targetHost.isEmpty { d.base.targetHost = "localhost" }
            onMain(build)
        }))]
        let target = entry(d.base.targetHost, hint: "localhost") { d.base.targetHost = $0.trimmingCharacters(in: .whitespaces) }
        switch d.base.kind {
        case .local:
            rows.append(field("Reach", start(segments(["A port", "A container", "A socket"], at: reach) { i in
                reach = i
                if i != 1 { d.base.container = nil }
                if i != 2 { d.base.targetSocket = nil }
                onMain(build)
            })))
            if reach == 0 { rows.append(field("On the server", target, number(d.target, "Port on the server") { d.target = $0; tg_clear(why) })) }
            if reach == 1 {
                let found = (listing?.ports ?? []).filter { $0.container != nil }
                if let saved, listing == nil, !asked {
                    asked = true
                    Service.shared.ask(ControlRequest(command: "ports", name: saved.id.uuidString), wait: true) { r in
                        listing = r?.serverPorts ?? ServerPorts.Listing(ports: [], docker: false, complete: false)
                        if let m = r?.message, r?.ok != true { MainWindow.shared.toast(m) }
                        build()
                    }
                }
                if saved == nil {
                    rows.append(note("Save the tunnel first. Then Tunnels can list the server's containers here."))
                } else if listing == nil {
                    rows.append(note("Asking \(Wording.shortHost(server.host)) for its containers…"))
                } else if found.isEmpty {
                    rows.append(note("No container on \(Wording.shortHost(server.host)) publishes a port, or this user may not ask Docker.", .warn))
                } else {
                    rows.append(card(found.map { p in
                        let on = d.base.container == p.container && d.target == "\(p.port)"
                        let b = pressable(hbox(10, wide(vbox(1, text(p.container ?? "", "sb"), text([p.image, "port \(p.port)"].compactMap { $0 }.joined(separator: ", "), "dim s"))), on ? css("acc", drawn(.check, 17)) : nil), "row", name: "\(p.container ?? ""), port \(p.port)") {
                            d.base.container = p.container
                            d.base.service = p.process ?? p.image
                            d.base.targetHost = "localhost"
                            d.target = "\(p.port)"
                            if d.listen.isEmpty { d.listen = "\(ServerPorts.suggestedLocalPort(for: p.port, taken: Set(Service.shared.tunnels.flatMap { $0.forwards.map(\.listenPort) })))" }
                            onMain(build)
                        }
                        css(b, "sel", on)
                        return b
                    }))
                    if d.base.container != nil { rows.append(note(Wording.followsContainer(d.base.container!))) }
                }
            }
            if reach == 2 {
                rows.append(field("Socket", entry(d.base.targetSocket ?? "", hint: "/var/run/docker.sock", mono: true) { d.base.targetSocket = $0.trimmingCharacters(in: .whitespaces); tg_clear(why) }))
            }
            rows.append(field("This computer", listen, wide(free)))
            rows.append(label)
            let names: [WebScheme?] = [nil, .http, .https, WebScheme.none]
            rows.append(field("Opens as", start(choice(["Guess from the port", "A web page, http", "A web page, https", "Not a web page"], at: names.firstIndex(of: d.base.web) ?? 0) { d.base.web = names[$0] })))
            rows.append(field("Page", entry(d.base.openPath ?? "", hint: "Optional: /admin") { d.base.openPath = Forward.cleanPath($0).isEmpty ? nil : Forward.cleanPath($0) }))
        case .remote:
            rows.append(field("On the server", listen, wide(text("others there can reach it when it listens on all addresses", "dim s"))))
            rows.append(field("Listens on", entry(d.base.bindAddress ?? "", hint: "Only the server itself (localhost)") { let v = $0.trimmingCharacters(in: .whitespaces); d.base.bindAddress = v.isEmpty ? nil : v }))
            rows.append(field("This computer", target, number(d.target, "Port on this computer") { d.target = $0; tg_clear(why) }))
            rows.append(label)
        case .dynamic:
            rows.append(field("This computer", listen, wide(free)))
            rows.append(label)
            rows.append(note("Set a browser's SOCKS proxy to localhost and this port, and its pages come from the server."))
        }
        rows.append(why)
        fill(box, rows)
        judge()
    }
    build()
    dialog.add(box)
    dialog.foot(button("Cancel") { dialog.close() }, button("Done", nil, .primary) {
        guard d.isComplete || (reach == 2 && d.base.targetSocket.map(Forward.isValidSocketPath) == true && (Int(d.listen) ?? 0) > 0) else {
            return fill(why, [note(reach == 1 && d.base.kind == .local && d.base.container == nil ? "Pick a container." : "Fill in the ports: numbers from 1 to 65535.", .bad)])
        }
        dialog.close()
        done(d)
    })
    dialog.open()
}

extension PortOwner {
    static func systemLookupName(_ p: Int) -> String? { lookup(p)?.name }
}
