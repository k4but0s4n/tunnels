import CTunnelsGTK
import Foundation
import TunnelsCore

/// A host's settings. `h` nil: a new one, with what is already known.
func editHost(_ h: HostList.Host?, filled: SavedHost? = nil) {
    let hosts = Hosts.shared
    if let h {
        var s = hosts.file(h.saved?.id) ?? h.editable
        // ~/.ssh/config may name no key: start with the one a new host gets.
        if h.needsKey { s.identity = hosts.firstKey }
        HostEditor(s, source: h, isNew: hosts.file(s.id) == nil).open()
    } else {
        HostEditor(filled ?? SavedHost(host: "", user: NSUserName(), identity: hosts.firstKey), source: nil, isNew: true).open()
    }
}

func duplicateHost(_ h: SavedHost) {
    var c = h
    c.id = UUID()
    c.label = h.name + " copy"
    // The copy is a host of its own, not the one from ~/.ssh/config.
    c.configAlias = nil
    HostEditor(c, source: nil, isNew: true).open()
}

final class HostEditor {
    private var h: SavedHost
    private let source: HostList.Host?, isNew: Bool
    private let d: Dialog
    private let login = vbox(12), options = vbox(0), why = vbox(0)
    private var password = "", agentKeys: [AgentKey] = []
    private var hostField: W!

    init(_ h: SavedHost, source: HostList.Host?, isNew: Bool) {
        self.h = h
        self.source = source
        self.isNew = isNew
        d = Dialog(source.map { "Edit \($0.name)" } ?? (isNew ? "New host" : "Edit \(h.name)"), width: 620)
    }

    private var hosts: Hosts { Hosts.shared }
    private var identity: SavedIdentity? { hosts.identities.first { $0.id == h.identityID } }
    private func clear() { tg_clear(why) }
    private func again() { onMain { [self] in clear(); drawLogin(); drawOptions() } }

    func open() {
        let port = entry("\(h.port)", hint: "22") { [self] in h.port = Int($0) ?? 0; clear() }
        gtk_widget_set_hexpand(port, 0)
        tg_text_width(port, 5)
        named(port, "Port")
        hostField = entry(h.host, hint: "db.example.com, or paste an ssh command") { [self] in typedHost($0, port) }
        let group = entry(h.group ?? "", hint: "None") { [self] in h.group = Tunnel.cleanGroup($0) }
        d.add(source?.editNote.map { note($0) }, field("Name", entry(h.label, hint: h.host.isEmpty ? "web-1" : h.host) { [self] in h.label = $0 }), field("Address", hostField, text("Port", "dim"), port), login,
              field("Group", group, hosts.groups.isEmpty ? nil : menuButton(.down, "Pick a group", .soft) { [hosts] in hosts.groups.map { g in .item(g) { tg_text_set(group, g) } } }),
              field("Tags", entry(h.tags.joined(separator: ", "), hint: "prod, web") { [self] in h.tags = splitTags($0) }), options, why)
        let own = hosts.file(h.id)
        let live = Sessions.shared.live(on: source?.id ?? "") != nil
        let save = button("Save", nil, isNew && !live ? .soft : .primary) { [self] in finish(connect: false) }
        let go = button("Save and connect", nil, .primary) { [self] in finish(connect: true) }
        d.foot(own != nil ? button("Delete…", nil, .danger) { [self] in d.close(); after(0.25) { [self] in confirm("Delete \(h.name)?", "Its settings go. A tunnel to it, and your ~/.ssh/config, stay as they are.", "Delete") { Hosts.shared.delete(own!) } } } : nil,
               button("Cancel") { [self] in d.close() }, save, isNew && !live ? go : nil)
        drawLogin()
        drawOptions()
        d.open(focus: h.host.isEmpty ? hostField : nil, enter: isNew && !live ? go : save)
    }

    private func typedHost(_ s: String, _ port: W) {
        clear()
        let t = s.trimmingCharacters(in: .whitespaces)
        guard t.hasPrefix("ssh "), let p = SavedHost.from(command: t) else { h.host = t; return }
        h.host = p.host
        if !p.user.isEmpty { h.user = p.user }
        if !p.jumps.isEmpty { h.jumps = p.jumps; h.proxy = nil }
        if !p.identity.isEmpty { h.identity = p.identity; h.auth = p.auth }
        if let a = p.agent { h.agent = a; h.auth = .agent }
        onMain { [self] in tg_text_set(hostField, h.host); tg_text_set(port, "\(p.port)"); again() }
    }

    // MARK: How it logs in

    private func drawLogin() {
        let i = identity
        let pick = menuButton(.down, "Use a saved login", .soft) { [self] in
            var m: [MenuItem] = [.check("Set it here", i == nil) { [self] in h.identityID = nil; again() }]
            if !hosts.identities.isEmpty { m.append(.line) }
            for x in hosts.identities { m.append(.check("\(x.name), \(x.summary)", x.id == h.identityID) { [self] in h.identityID = x.id; again() }) }
            m += [.line, .item("Save this login to use on other hosts…", enabled: i == nil && !h.user.isEmpty) { [self] in keepIdentity() }]
            if let i { m.append(.item("Remove “\(i.name)”", danger: true) { [self] in Hosts.shared.deleteIdentity(i); h = h.resolved([i]); h.identityID = nil; again() }) }
            return m
        }
        if let i {
            return fill(login, [field("User", wide(text("\(i.user), from the saved login “\(i.name)”")), pick), field("Log in with", wide(text(i.auth.title, "dim")))])
        }
        let kinds = SavedHost.Auth.allCases
        var rows: [W] = [field("User", entry(h.user, hint: "deploy") { [self] in h.user = $0.trimmingCharacters(in: .whitespaces); clear() }, pick),
                         field("Log in with", segments(kinds.map(\.title), at: kinds.firstIndex(of: h.auth) ?? 0) { [self] n in h.auth = kinds[n]; again() })]
        switch h.auth {
        case .key, .securityKey:
            let keys = SSHKeys.list().filter { $0.isSecurityKey == (h.auth == .securityKey) }
            let e = entry(tilde(h.identity), hint: h.auth == .key ? "~/.ssh/id_ed25519" : "~/.ssh/id_ed25519_sk", mono: true) { [self] in h.identity = ($0.trimmingCharacters(in: .whitespaces) as NSString).expandingTildeInPath; clear() }
            rows.append(field("Key file", e, keys.isEmpty ? nil : menuButton(.down, "Pick a key", .soft) { keys.map { k in .item(k.name, hint: k.shortType) { tg_text_set(e, tilde(k.path)) } } },
                              button("Choose…") { pickFile(MainWindow.shared.window, "Choose a private key", folder: SSHKeys.directory) { p in tg_text_set(e, tilde(p.hasSuffix(".pub") ? String(p.dropLast(4)) : p)) } }))
        case .password:
            let e = wide(tg_password_entry()!)
            css(e, "field")
            on(e, "changed") { [self] in password = value(e) }
            let say = para("", "dim s")
            rows.append(field("Password", e))
            rows.append(pad(say, 0, 0, 0, 116))
            rows.append(pad(note("A password can get you banned after a few typos. A key logs in once and never needs one.", .warn), 0, 0, 0, 116))
            let account = h.keychainAccount
            background({ Keyring.has(account) }) { s in
                setText(say, s == .yes ? "One is in your desktop's keyring. Type a new one to replace it." : s == .no ? "It goes to your desktop's keyring, never to a file. Leave it empty to be asked when you connect."
                        : "This desktop has no keyring, so ssh asks in the terminal each time and nothing is kept.")
                if s == .noKeyring { enabled(e, false) }
            }
        case .agent:
            let agents = AgentPreset.available()
            let socket = h.agent?.socket ?? agents.first?.socket ?? ProcessInfo.processInfo.environment["SSH_AUTH_SOCK"] ?? ""
            if h.agent == nil { h.agent = AgentKey(socket: socket, publicKey: "") }
            let say = para("Only this key is offered. The agent may ask you to approve each login.", "dim s")
            let e = entry(socket, hint: "~/.1password/agent.sock", mono: true) { [self] in h.agent?.socket = $0; clear() }
            let ask = { [self] in
                let s = h.agent?.socket.trimmingCharacters(in: .whitespaces) ?? ""
                guard !s.isEmpty else { return setText(say, "Enter the agent's socket path. 1Password: ~/.1password/agent.sock") }
                background({ AgentList.keys(socket: s) }) { [self] r in
                    guard d.showing, h.auth == .agent else { return }
                    switch r {
                    case .success(let k):
                        let fresh = k.map { AgentKey(socket: s, publicKey: $0.publicKey) }
                        let same = fresh == agentKeys
                        agentKeys = fresh
                        if h.agent?.publicKey.isEmpty == true, fresh.count == 1 { h.agent = fresh[0] }
                        if fresh.isEmpty { setText(say, "The agent offers no keys now.") } else if !same { drawLogin() }
                    case .failure(let f): setText(say, f.description)
                    }
                }
            }
            var names = agentKeys.map(\.label), at = agentKeys.firstIndex { $0.blob == h.agent?.blob } ?? -1
            if at < 0 { names.insert(h.agent?.publicKey.isEmpty != false ? "Choose a key" : h.agent!.label + " (not offered now)", at: 0); at = 0 }
            let extra = names.count - agentKeys.count
            rows += [field("Agent", e, agents.isEmpty ? nil : menuButton(.down, "Pick an agent", .soft) { agents.map { p in .item(p.name) { tg_text_set(e, p.socket); ask() } } }, iconButton(.retry, "Ask the agent for its keys", .soft) { ask() }),
                     field("Agent key", start(choice(names, at: at) { [self] n in if n >= extra { h.agent = agentKeys[n - extra]; clear() } })), pad(say, 0, 0, 0, 116)]
            if agentKeys.isEmpty { ask() }
        }
        fill(login, rows)
    }

    private func keepIdentity() {
        askLine("Name this login", "Name", h.user) { [self] name in
            let n = name.trimmingCharacters(in: .whitespaces)
            guard !n.isEmpty else { return }
            let i = SavedIdentity(name: n, user: h.user, auth: h.auth, identity: h.identity, agent: h.agent)
            if h.auth == .password, let p = password.isEmpty ? Keyring.load(h.id.uuidString) : password, let w = Keyring.save(i.id.uuidString, "Tunnels: \(n)", p) { return MainWindow.shared.toast(w) }
            guard Hosts.shared.saveIdentity(i) else { return }
            password = ""
            h.identityID = i.id
            again()
        }
    }

    // MARK: The rest

    private func drawOptions() {
        let modes = Reattach.allCases, snippets = SnippetStore().load()
        let route = h.proxy?.summary ?? (h.jumps.isEmpty ? "None" : h.jumps.map(\.host).joined(separator: " → "))
        let extra = [h.environment.isEmpty ? nil : h.environment.map(\.name).joined(separator: ", "), "keep alive every \(h.keepAlive) s", h.backspace == .controlH ? "Backspace sends ^H" : nil, h.charset].compactMap { $0 }.joined(separator: ", ")
        fill(options, [card([
            line("Jump hosts or proxy", route, button(route == "None" ? "Add" : "Change") { [self] in editRoute() }),
            line("Keep sessions", h.reattachMode == .off ? "As in Settings, or a plain shell" : "A closed session loses nothing", choice(["As in Settings", "tmux", "zellij"], at: modes.firstIndex(of: h.reattachMode) ?? 0) { [self] in h.reattach = modes[$0].rawValue; again() }),
            line("Run when the shell is up", snippets.first { $0.id == h.startupSnippet }?.command ?? "Nothing",
                 choice(["Nothing"] + snippets.map(\.name), at: (snippets.firstIndex { $0.id == h.startupSnippet } ?? -1) + 1) { [self] n in h.startupSnippet = n == 0 ? nil : snippets[n - 1].id; again() }),
            line("Theme and font", "\(h.theme ?? "As in Settings")" + (h.font.map { ", \($0)" } ?? "") + (h.fontSize.map { ", \(Int($0)) pt" } ?? ""), button("Change") { [self] in editLook() }),
            line("Forward the ssh agent", h.agentForwarding ? "While you're connected, anyone with root on this server can use your keys" : "Off is safer: the server could use your keys", toggle(h.agentForwarding, "Forward the ssh agent") { [self] in h.agentForwarding = $0; again() }),
            line("Environment, keep alive, Backspace, charset", extra, button("Change") { [self] in editMore() }),
        ] + (AI.shared.settings.canUseTerminal ? [line(Wording.AI.neverHost, Wording.AI.neverHostText, toggle(h.neverAI, Wording.AI.neverHost) { [self] in h.neverAI = $0; again() })] : []))])
    }

    private func small(_ s: String, _ hint: String, _ chars: Int, _ f: @escaping (String) -> Void) -> W {
        let e = entry(s, hint: hint, f)
        gtk_widget_set_hexpand(e, 0)
        tg_text_width(e, gint(chars))
        return e
    }

    private func editRoute() {
        let d = Dialog("Jump hosts or proxy", width: 600)
        let box = vbox(12)
        var jumps = h.jumps, kind = 0, at = "127.0.0.1", port = 1080, command = ""
        if !jumps.isEmpty { kind = 1 }
        switch h.proxy {
        case .socks5(let a, let p)?: (kind, at, port) = (2, a, p)
        case .http(let a, let p)?: (kind, at, port) = (3, a, p)
        case .command(let c)?: (kind, command) = (4, c)
        case nil: break
        }
        let key = hosts.firstKey, user = h.user
        func draw() {
            var rows: [W?] = [segments(["None", "Jump hosts", "SOCKS5", "HTTP", "Command"], at: kind) { n in
                kind = n
                if n == 1, jumps.isEmpty { jumps = [JumpHost(host: "", user: user, keyPath: key)] }
                onMain(draw)
            }]
            switch kind {
            case 1:
                rows.append(para("From this computer on, in order. Each one is a login of its own, with its own key, and counts toward its own limit.", "dim s"))
                for i in jumps.indices {
                    let k = entry(tilde(jumps[i].keyPath), hint: "~/.ssh/id_ed25519", mono: true) { jumps[i].keyPath = ($0 as NSString).expandingTildeInPath }
                    rows.append(css("card row", vbox(8, hbox(8, named(small(jumps[i].user, "user", 9) { jumps[i].user = $0 }, "User"), text("@", "dim"), named(entry(jumps[i].host, hint: "bastion.example.com") { jumps[i].host = $0.trimmingCharacters(in: .whitespaces) }, "Jump host"),
                                                            named(small("\(jumps[i].port)", "22", 5) { jumps[i].port = Int($0) ?? 0 }, "Port"), iconButton(.close, "Remove this jump host") { jumps.remove(at: i); onMain(draw) }),
                                                    hbox(8, text("Key file", "dim s"), named(k, "Key file")))))
                }
                rows.append(start(button("Add a jump host", .plus) { jumps.append(JumpHost(host: "", user: user, keyPath: key)); onMain(draw) }))
            case 2, 3: rows.append(field("Proxy", entry(at, hint: "127.0.0.1") { at = $0 }, text("Port", "dim"), named(small("\(port)", "1080", 6) { port = Int($0) ?? 0 }, "Port")))
            case 4: rows += [field("Command", entry(command, hint: "cloudflared access ssh --hostname %h", mono: true) { command = $0 }), para("%h is the server and %p its port.", "dim s")]
            default: rows.append(para("Tunnels connects straight to the server.", "dim s"))
            }
            fill(box, rows)
        }
        draw()
        d.add(box)
        d.foot(nil, button("Cancel") { d.close() }, button("Done", nil, .primary) { [self] in
            h.jumps = kind == 1 ? jumps.filter { !$0.host.isEmpty } : []
            let a = at.trimmingCharacters(in: .whitespaces)
            h.proxy = kind == 2 ? .socks5(host: a.isEmpty ? "127.0.0.1" : a, port: port) : kind == 3 ? .http(host: a.isEmpty ? "127.0.0.1" : a, port: port) : kind == 4 ? .command(command) : nil
            d.close()
            again()
        })
        d.open()
    }

    private func editLook() {
        let d = Dialog("Theme and font", width: 480)
        let themes = TerminalTheme.all.map(\.name), fonts = monoFonts(), sizes = Array(9...28)
        d.add(field("Theme", start(choice(["As in Settings"] + themes, at: (themes.firstIndex(of: h.theme ?? "") ?? -1) + 1, search: true) { [self] n in h.theme = n == 0 ? nil : themes[n - 1] })),
              field("Font", start(choice(["As in Settings"] + fonts, at: (fonts.firstIndex(of: h.font ?? "") ?? -1) + 1, search: true) { [self] n in h.font = n == 0 ? nil : fonts[n - 1] })),
              field("Size", start(choice(["As in Settings"] + sizes.map { "\($0) pt" }, at: (sizes.firstIndex(of: Int(h.fontSize ?? 0)) ?? -1) + 1) { [self] n in h.fontSize = n == 0 ? nil : Double(sizes[n - 1]) })),
              note("A red theme for production servers makes them hard to mistake."))
        d.closing { [self] in again() }
        d.foot(nil, button("Done", nil, .primary) { d.close() })
        d.open()
    }

    private func editMore() {
        let d = Dialog("Environment, keep alive, Backspace, charset", width: 560)
        let vars = vbox(8), sets = ["UTF-8", "ISO-8859-1", "ISO-8859-15"], waits = [15, 30, 60, 120, 300, 600]
        func draw() {
            fill(vars, h.environment.indices.map { i in
                hbox(8, named(small(h.environment[i].name, "LANG", 14) { [self] in h.environment[i].name = $0 }, "Name"), text("=", "dim"), named(entry(h.environment[i].value) { [self] in h.environment[i].value = $0 }, "Value"),
                     iconButton(.close, "Remove this one") { [self] in h.environment.remove(at: i); onMain(draw) })
            } + [start(button("Add a variable", .plus) { [self] in h.environment.append(.init(name: "", value: "")); onMain(draw) })])
        }
        draw()
        d.add(para("The server only takes names its sshd allows (AcceptEnv), often LANG and LC_*.", "dim s"), vars,
              field("Keep alive", start(choice(waits.map { "Every \($0) s" }, at: waits.firstIndex(of: h.keepAlive) ?? 1) { [self] in h.keepAlive = waits[$0] })),
              field("Backspace", segments(["^? (Delete)", "^H"], at: h.backspace == .delete ? 0 : 1) { [self] in h.backspace = $0 == 0 ? .delete : .controlH }),
              field("Charset", segments(sets, at: sets.firstIndex(of: h.charset) ?? 0) { [self] in h.charset = sets[$0] }))
        d.closing { [self] in h.environment.removeAll { $0.name.trimmingCharacters(in: .whitespaces).isEmpty }; again() }
        d.foot(nil, button("Done", nil, .primary) { d.close() })
        d.open()
    }

    // MARK: Saving

    private func finish(connect: Bool) {
        h.label = h.label.trimmingCharacters(in: .whitespaces)
        let r = h.resolved(hosts.identities)
        if let p = r.problem { return fill(why, [note(p, .bad)]) }
        if h.identityID == nil {
            if r.auth == .password, !password.isEmpty {
                if let w = Keyring.save(h.keychainAccount, "Tunnels: \(r.address)", password) { return fill(why, [note(w, .bad)]) }
            } else if r.auth != .password, let old = hosts.file(h.id), old.auth == .password {
                // Switched away from a password: don't keep it around.
                Keyring.forget(h.id.uuidString)
            }
        }
        guard hosts.save(h) else { return }
        if let source { hosts.became(source, h) } else { HostsPage.current?.pick(HostList.Host.savedID(h.id)) }
        d.close()
        MainWindow.shared.refresh()
        guard connect, let n = hosts.list().all.first(where: { $0.saved?.id == h.id }) else { return }
        after(0.25) { Sessions.shared.open(n) }
    }
}

func monoFonts() -> [String] {
    guard let p = tg_mono_fonts(MainWindow.shared.window) else { return [] }
    defer { g_free(p) }
    return String(cString: p).split(separator: "\n").map(String.init).sorted { $0.lowercased() < $1.lowercased() }
}
