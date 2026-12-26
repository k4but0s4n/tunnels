import CTunnelsGTK
import Foundation
import TunnelsCore

/// The keys in ~/.ssh, the ssh agents of this computer, and the logins that
/// several hosts share. Tunnels reads the public halves; ssh-keygen and
/// ssh-add do the rest, and ask for a passphrase themselves.
final class KeysPage: Pane {
    private struct Row: Equatable { var key: SSHKeyFile, state: SSHKeys.State, print: String }
    private struct Agent: Equatable { var agent: LocalAgent, keys: Int?, says: String }

    private var rows: [Row] = [], agents: [Agent] = []
    private var read = false, loading = false, again = false
    private var picked: String?
    private var opened = false
    private var stamp: Date?
    private var slim: Bool { MainWindow.shared.room == .slim }

    private func uses(_ k: SSHKeyFile) -> [SSHKeys.Use] {
        SSHKeys.uses(of: k.path, tunnels: Service.shared.tunnels, hosts: Hosts.shared.saved, identities: Hosts.shared.identities)
    }
    /// The server that refused it last, as far as a stopped tunnel tells.
    private func refused(_ k: SSHKeyFile) -> String? {
        Service.shared.tunnels.first { t in
            t.agent == nil && (t.keyPath as NSString).expandingTildeInPath == k.path && Service.shared.summary(t.id).map { $0.state == "failed" && $0.problem == Wording.refusedStop } == true
        }.map { Wording.shortHost($0.host) }
    }

    override func content() -> String {
        let now = (try? FileManager.default.attributesOfItem(atPath: SSHKeys.directory))?[.modificationDate] as? Date
        if now != stamp { stamp = now; load() }
        return "\(read) \(rows) \(agents) \(rows.map { [uses($0.key).map { $0.name + $0.kind }.joined(), refused($0.key) ?? ""] }) \(Hosts.shared.identities) \(Hosts.shared.saved.map(\.identityID))"
    }
    override func focus() { load() }

    func pick(_ path: String) { picked = path; load() }

    func load() {
        guard !loading else { again = true; return }
        (loading, again) = (true, false)
        background({ () -> ([Row], [Agent]) in
            let keys = SSHKeys.list().map { Row(key: $0, state: SSHKeys.state(of: $0), print: SSHKeys.fingerprint(of: $0) ?? "") }
            let agents = LocalAgent.found().map { a -> Agent in
                switch AgentList.keys(socket: a.socket) {
                case .success(let k): return Agent(agent: a, keys: k.count, says: "\(k.count) key\(k.count == 1 ? "" : "s")")
                case .failure(.empty): return Agent(agent: a, keys: 0, says: "No keys: it may be locked, or none was added")
                case .failure: return Agent(agent: a, keys: nil, says: "It doesn't answer")
                }
            }
            return (keys, agents)
        }) { [self] r in
            let new = r.0 != rows || r.1 != agents || !read
            (rows, agents) = r
            (read, loading) = (true, false)
            if again { load() }
            if new, gtk_widget_get_parent(root) != nil { update(force: false) }
        }
    }

    // MARK: The page

    override func build() {
        let win = MainWindow.shared
        let bar = win.bar("Keys", rows.isEmpty ? "" : "\(rows.count) in ~/.ssh", find: false,
                          slim ? iconButton(.download, "Import a key", .soft) { [self] in importKey() } : button("Import…") { [self] in importKey() },
                          slim ? iconButton(.plus, "Generate a key", .primary) { generateKey() } : button("Generate key", .plus, .primary) { generateKey() })
        guard read else { return fill(root, [bar]) }
        let one = rows.first { $0.key.path == picked } ?? rows.first
        if slim, opened, let one {
            return fill(root, [win.bar(one.key.name, back: { [self] in opened = false; update(force: true) }, find: false), keptScroll(pad(details(one), 4, 16, 16, 16))])
        }
        let head = css("row", hbox(12, wide(text("Key", "headcell")), slim ? nil : size(text("Type", "headcell"), 96), slim ? nil : size(text("Used by", "headcell"), 150), size(text("State", "headcell"), 160)))
        let keys = rows.map { r -> W in
            let (words, tone) = state(r), k = r.key, type = k.isSecurityKey ? "Security key" : k.shortType
            let b = pressable(hbox(12, css("acc", drawn(.key, 15)), wide(text(k.name, "sb", middle: true)), slim ? nil : size(text(type), 96), slim ? nil : size(text(SSHKeys.usedBy(uses(k))), 150), size(text(words, "sb s \(tone)"), 160)),
                              "row", name: "\(k.name), \(type), \(words)") { [self] in picked = k.path; opened = true; update(force: true) }
            gtk_widget_set_name(b, "key:" + k.path)
            css(b, "sel", k.path == one?.key.path && !slim)
            return b
        }
        let running = agents.map { a in
            line(a.agent.name, a.says + (a.agent.isDefault ? ". ssh and Tunnels ask this one" : ""), left: badge(a.keys == nil ? .alert : a.keys == 0 ? .pause : .check, a.keys == nil ? "warn" : a.keys == 0 ? "off" : "ok"),
                 text(a.keys == nil ? "Not running" : "Running", a.keys == nil ? "sb s warn" : "sb s ok"))
        }
        let logins = Hosts.shared.identities.map { i -> W in
            let n = Hosts.shared.saved.filter { $0.identityID == i.id }.count
            return line(i.name, "\(i.summary), " + (n == 0 ? "not used yet" : "used by \(n) host\(n == 1 ? "" : "s")"), named(button("Edit") { editIdentity(i) }, "Edit \(i.name)"))
        }
        let left = wide(keptScroll(pad(vbox(12,
            keys.isEmpty ? blank(.key, "acc", "No keys in ~/.ssh yet", "A key logs you in without a password. Generate one, then install it on your servers.", button("Generate key", .plus, .primary) { generateKey() }) : card([head] + keys),
            pad(heading("Agents on this computer", iconButton(.retry, "Look again", .flat, small: true) { [self] in load() }), 8, 0, 0, 0),
            running.isEmpty ? para("No ssh agent is running. You need one only for keys with a passphrase.", "dim s") : card(running),
            pad(heading("Identities", button("New identity", .plus) { editIdentity(nil) }), 8, 0, 0, 0),
            logins.isEmpty ? para("A user name and how it logs in, for several hosts at once. Change it here, and they all follow.", "dim s") : card(logins)), 6, slim ? 14 : 18, 18, slim ? 14 : 20)))
        guard !slim, let one else { return fill(root, [bar, left]) }
        fill(root, [bar, tall(hbox(0, left, pad(size(css("panel", vbox(0, scroll(details(one)))), 312), 4, 18, 18, 0)))])
    }

    private func state(_ r: Row) -> (String, String) {
        if let s = refused(r.key) { return ("Refused by \(s)", "bad") }
        return (r.state.words, r.state == .locked ? "warn" : "ok")
    }

    private func details(_ r: Row) -> W {
        let k = r.key, used = uses(k), hasAgent = agents.contains { $0.agent.isDefault && $0.keys != nil }
        let pass = k.isSecurityKey ? "None: you touch the security key at each login" : !k.encrypted ? "None" : r.state == .locked ? "Yes, locked" : "Yes, unlocked"
        return vbox(12, hbox(10, css("acc", drawn(.key, 22)), wide(para(k.name, "b l", selectable: true))),
                    vbox(8, fact("File", tilde(k.path)), fact("Passphrase", pass)),
                    refused(k).map { note("\($0) refused it. Install it there, or choose another key for that tunnel.", .bad) },
                    r.state == .locked ? note(hasAgent ? "Tunnels can't use it until it is unlocked in your ssh agent." : "Tunnels can't use it: there is no ssh agent to unlock it in.", .warn) : nil,
                    r.state == .locked && hasAgent ? button("Unlock…", nil, .primary) { [self] in unlock(k) } : nil,
                    text("Fingerprint", "dim s"), para(HostKeys.grouped(r.print), "mono s", selectable: true),
                    button("Copy public key", .copy, r.state == .locked ? .soft : .primary) { copy(k.publicKey, toast: "Copied the public key") },
                    button("Install on a server…", .server) { installKey(k) },
                    k.isSecurityKey ? nil : button(k.encrypted ? "Change the passphrase…" : "Add a passphrase…") { [self] in passphrase(k) },
                    rule(), text("Used by", "dim s"), used.isEmpty ? para("Nothing yet") : vbox(4, list: used.map { u in hbox(8, wide(text(u.name)), text(u.kind, "dim s")) }),
                    slim ? nil : vspacer(),
                    button("Show in file manager", .folder) { openLink(URL(fileURLWithPath: SSHKeys.directory, isDirectory: true).absoluteString) })
    }

    // MARK: What a key can do

    private func importKey() {
        pickFile(MainWindow.shared.window, "Choose a private key to copy into ~/.ssh") { [self] p in
            do { let new = try SSHKeys.copyIn(p); pick(new); MainWindow.shared.toast("Copied \((new as NSString).lastPathComponent) into ~/.ssh") } catch { MainWindow.shared.toast("\(error)") }
        }
    }

    private func unlock(_ k: SSHKeyFile) {
        askInTerminal("Unlock \(k.name)", "ssh-add asks for its passphrase and gives the key to your ssh agent, until you log out. Tunnels doesn't keep the passphrase.", SSHKeys.unlockCommand(path: k.path)) { [self] ok in
            load()
            if ok { MainWindow.shared.toast("\(k.name) is unlocked") }
        }
    }

    private func passphrase(_ k: SSHKeyFile) {
        askInTerminal(k.encrypted ? "Change the passphrase of \(k.name)" : "Add a passphrase to \(k.name)",
                      "ssh-keygen asks for it. Tunnels doesn't keep it, and nobody can recover it for you." + (k.encrypted ? "" : " A tunnel can use the key only while it is unlocked in your ssh agent."), SSHKeys.passphraseCommand(path: k.path)) { [self] ok in
            load()
            if ok { MainWindow.shared.toast("Changed the passphrase of \(k.name)") }
        }
    }
}

/// Runs an ssh tool in a small terminal, so that it asks the person itself:
/// nothing typed there is read or kept by Tunnels.
func askInTerminal(_ title: String, _ words: String, _ command: String, _ done: @escaping (Bool) -> Void) {
    let d = Dialog(title, width: 640), t = Term()
    Sessions.shared.style(t, nil)
    let box = size(css("pane alone", hbox(0, t.root)), -1, 230)
    gtk_widget_set_overflow(box, GTK_OVERFLOW_HIDDEN)
    let more = vbox(0)
    var over = false, told = false
    d.add(para(words, "dim"), box, more)
    d.foot(nil, button("Cancel") { d.close() })
    let tell = { (ok: Bool) in if !told { told = true; done(ok) } }
    t.onEnd = { code in
        over = true
        // It says for itself what went wrong.
        guard code == 0 else {
            fill(more, [note("It didn't finish. What it said is above.", .warn)])
            let close = button("Close", nil, .primary) { d.close() }
            d.foot(nil, close)
            gtk_widget_grab_focus(close)
            return
        }
        // Before the dialog goes: closing it counts as giving up.
        tell(true)
        d.close()
    }
    d.closing { if !over { t.terminate() }; tell(false) }
    d.open(focus: t.vte)
    after(0.3) {
        guard d.showing else { return }
        LocalAgent.useRunningAgent()
        var env = ProcessInfo.processInfo.environment
        env["TERM"] = "xterm-256color"
        // Here, not in a window of the desktop's that looks like someone else's.
        env["SSH_ASKPASS_REQUIRE"] = "never"
        t.start("/bin/sh", ["-c", command], env)
        t.focus()
    }
}

// MARK: Generate a key

func generateKey() {
    let d = Dialog("Generate a key", width: 560)
    let user = NSUserName(), here = ProcessInfo.processInfo.hostName
    var name = "id_ed25519", n = 2
    while SSHKeys.nameProblem(name) != nil { name = "id_ed25519_\(n)"; n += 1 }
    var comment = "\(user)@\(here)", onSecurityKey = false, pass = true, unlock = true, next = false
    let agent = LocalAgent.found().contains { $0.isDefault }
    let options = vbox(0), why = vbox(0)
    var ok: W!
    let judge = {
        let p = SSHKeys.nameProblem(name)
        enabled(ok, p == nil)
        fill(why, [p.map { note($0, .bad) }])
    }
    let file = entry(name, mono: true) { name = $0.trimmingCharacters(in: .whitespaces); judge() }
    func draw() {
        let more = line("Install it on a server next", "Adds it to authorized_keys there", toggle(next, "Install it on a server next") { next = $0 })
        fill(options, [vbox(12, card(onSecurityKey ? [more] : [
            line("Protect it with a passphrase", "Recommended. ssh-keygen asks for it next", toggle(pass, "Protect it with a passphrase") { pass = $0; onMain(draw) }),
            pass && agent ? line("Unlock it now", "Adds the key to your ssh agent, until you log out", toggle(unlock, "Unlock it now") { unlock = $0 }) : nil, more].compactMap { $0 }),
            onSecurityKey ? note("Plug in your security key. ssh-keygen may ask for its PIN, then you touch it.")
                : pass && !agent ? note("No ssh agent is running, and Tunnels needs one to use a key with a passphrase.", .warn)
                : pass ? nil : note("Anyone who can read the file can use the key.", .warn))])
    }
    ok = button("Generate", nil, .primary) {
        let path = SSHKeys.directory + "/" + name
        try? FileManager.default.createDirectory(atPath: SSHKeys.directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        // Also when only unlocking it failed, the key is there.
        let made = {
            guard let k = SSHKeys.list().first(where: { $0.path == path }) else { return }
            MainWindow.shared.show(.keys)
            (MainWindow.shared.pane as? KeysPage)?.pick(path)
            MainWindow.shared.toast("\(name) is in ~/.ssh")
            if next { after(0.3) { installKey(k) } }
        }
        if onSecurityKey || pass {
            let command = SSHKeys.generateCommand(name: name, comment: comment, securityKey: onSecurityKey, passphrase: pass && !onSecurityKey, unlock: unlock && agent)
            d.close()
            after(0.25) {
                askInTerminal("Generate \(name)", onSecurityKey ? "Touch your security key when it blinks." : "Choose a passphrase. Tunnels doesn't keep it, and nobody can recover it for you.", command) { _ in made() }
            }
            return
        }
        enabled(ok, false)
        let args = SSHKeys.generateArguments(name: name, comment: comment)
        background({ Spawn.run("/usr/bin/ssh-keygen", args)?.status == 0 }) { worked in
            guard worked else { enabled(ok, true); return fill(why, [note("ssh-keygen couldn't make the key.", .bad)]) }
            d.close()
            made()
        }
    }
    d.add(field("Kind", segments(["ed25519", "On a security key"], at: 0) { i in
        onSecurityKey = i == 1
        if name.hasPrefix("id_ed25519") {
            var new = onSecurityKey ? "id_ed25519_sk" : "id_ed25519", n = 2
            while SSHKeys.nameProblem(new) != nil { new = "id_ed25519\(onSecurityKey ? "_sk" : "")_\(n)"; n += 1 }
            onMain { tg_text_set(file, new) }
        }
        onMain(draw)
    }), field("File name", file), field("Comment", entry(comment) { comment = $0 }), options, why)
    d.foot(nil, button("Cancel") { d.close() }, ok)
    draw()
    judge()
    tg_enter_presses_default(file)
    d.open(focus: file, enter: ok)
}

// MARK: Identities

/// A user name and how it logs in, shared by hosts.
func editIdentity(_ old: SavedIdentity?) {
    let hosts = Hosts.shared, keys = SSHKeys.list()
    var i = old ?? SavedIdentity(name: "", user: NSUserName(), identity: hosts.firstKey), password = ""
    var kept = Keyring.Has.no
    let d = Dialog(old.map { "Edit \($0.name)" } ?? "New identity", width: 540)
    let how = vbox(12), why = vbox(0)
    // An agent's key is chosen in a host's settings, and stays as it is here.
    let kinds: [SavedHost.Auth] = [.key, .password, .securityKey] + (old?.auth == .agent ? [.agent] : [])
    var ok: W!
    func judge() {
        tg_clear(why)
        let login = i.auth == .password ? !password.isEmpty || kept != .no : i.auth == .agent || !i.identity.isEmpty
        enabled(ok, !i.name.trimmingCharacters(in: .whitespaces).isEmpty && !i.user.isEmpty && login)
    }
    func draw() {
        switch i.auth {
        case .password:
            let e = wide(tg_password_entry()!), say = para("", "dim s")
            css(e, "field")
            on(e, "changed") { password = value(e); judge() }
            fill(how, [field("Password", e), pad(say, 0, 0, 0, 116)])
            let id = i.id.uuidString
            background({ Keyring.has(id) }) { has in
                kept = has
                setText(say, has == .yes ? "One is in your desktop's keyring. Type a new one to replace it." : has == .no ? "It goes to your desktop's keyring, never to a file."
                    : "This desktop has no keyring, so ssh asks in the terminal each time and nothing is kept.")
                enabled(e, has != .noKeyring)
                judge()
            }
        case .agent: fill(how, [field("Agent key", wide(text(i.agent?.label ?? "", "dim")))])
        case .key, .securityKey:
            let l = keys.filter { $0.isSecurityKey == (i.auth == .securityKey) }
            var names = l.map(\.name), at = l.firstIndex { $0.path == (i.identity as NSString).expandingTildeInPath } ?? -1
            // One kept elsewhere stays, until another is picked.
            let other = i.identity
            if at < 0 { names.insert(other.isEmpty ? "Choose a key" : tilde(other), at: 0); at = 0 }
            let extra = names.count - l.count
            fill(how, [field("Key", start(choice(names, at: at) { n in i.identity = n >= extra ? l[n - extra].path : other; judge() }))])
        }
    }
    ok = button("Save", nil, .primary) {
        i.name = i.name.trimmingCharacters(in: .whitespaces)
        if i.auth == .password, !password.isEmpty, let w = Keyring.save(i.id.uuidString, "Tunnels: \(i.name)", password) { return fill(why, [note(w, .bad)]) }
        guard hosts.saveIdentity(i) else { return }
        if i.auth != .password, old?.auth == .password { Keyring.forget(i.id.uuidString) }
        d.close()
        MainWindow.shared.refresh()
    }
    let name = entry(i.name, hint: "ops") { i.name = $0; judge() }
    d.add(field("Name", name), field("User", entry(i.user, hint: "deploy") { i.user = $0.trimmingCharacters(in: .whitespaces); judge() }),
          field("Log in with", segments(kinds.map(\.title), at: kinds.firstIndex(of: i.auth) ?? 0) { n in
              i.auth = kinds[n]
              // A key file of the other kind doesn't fit.
              if i.auth == .key || i.auth == .securityKey, let k = keys.first(where: { $0.path == i.identity }), k.isSecurityKey != (i.auth == .securityKey) { i.identity = "" }
              onMain { draw(); judge() }
          }), how, why)
    let used = hosts.saved.filter { $0.identityID == i.id }.count
    d.foot(old.map { o in button("Delete…", nil, .danger) {
        d.close()
        after(0.25) { confirm("Delete “\(o.name)”?", used == 0 ? "No host uses it." : "\(used) host\(used == 1 ? "" : "s") that use\(used == 1 ? "s" : "") it keep\(used == 1 ? "s" : "") this login as \(used == 1 ? "its" : "their") own.", "Delete") { hosts.deleteIdentity(o); MainWindow.shared.refresh() } }
    } }, button("Cancel") { d.close() }, ok)
    draw()
    judge()
    tg_enter_presses_default(name)
    d.open(focus: name, enter: ok)
}

/// One login: what ssh said, in words, when it didn't work.
func keyLogin(_ h: SavedHost, adding key: String?, _ then: @escaping (String?) -> Void) {
    Service.shared.ask(ControlRequest(command: "key-login", saved: h, publicKey: key)) { r in
        guard let r, r.ok, let args = r.arguments else { return then(r?.message ?? Service.notRunning) }
        let me = (try? FileManager.default.destinationOfSymbolicLink(atPath: "/proc/self/exe")) ?? CommandLine.arguments[0]
        let env = SSHCommandBuilder.askpassEnvironment(for: h, helper: me).mapValues { Optional($0) }
        background({ Spawn.start(SSHCommandBuilder.systemSSH, args, environment: env)?.result() }) { out in
            guard let out else { return then("ssh didn't start.") }
            guard out.status != 0 else { return then(nil) }
            // ssh's own failure is 255; any other is the server's shell.
            guard out.status == 255 else { return then("The server couldn't save it: \(out.stderr.split(separator: "\n").last.map { String($0.filter { !$0.isASCII || $0 >= " " }.prefix(200)) } ?? "it didn't say why.")") }
            let why = FailureClassifier.classify(lines: out.stderr.split(separator: "\n").map(String.init), authenticated: false, exitCode: 255)
            then(why == .loginRefused ? "The server refused the \(h.auth == .password ? "password. It may be wrong, or the server takes no passwords" : "key")." : Wording.problem(why, tunnel: h.server))
        }
    }
}

// MARK: Install on a server

/// Puts a key on a server: one login the way it logs in now, to add the key,
/// and one with only the key, to see that it works. Never tried again by
/// itself.
func installKey(_ k: SSHKeyFile) {
    let hosts = Hosts.shared
    let all = hosts.list().all.filter { h in !h.needsKey && !(h.server.agent == nil && h.saved?.auth != .password && (h.server.keyPath as NSString).expandingTildeInPath == k.path) }
    let d = Dialog("Install \(k.name) on a server", width: 560)
    guard !all.isEmpty else {
        d.add(para("There is no other server to log in to. Add a host with the login it has now, such as its password, then come back.", "dim"))
        d.foot(nil, button("Cancel") { d.close() }, button("New host", .plus, .primary) { d.close(); after(0.25) { editHost(nil) } })
        return d.open()
    }
    enum S { case running, ok, failed }
    var at = 0, steps: [(String, String, S)] = [], busy = false, done = false, forget = true, switchTo = true
    let list = vbox(0), options = vbox(0), left = text("", "dim s"), more = vbox(10)
    var go: W!, stop: W!, pick: W!
    var host: HostList.Host { all[at] }
    /// As it is used now, with a shared login filled in.
    func login() -> SavedHost { host.saved.map { $0.resolved(hosts.identities) } ?? host.editable }

    func draw() { fill(list, steps.isEmpty ? [] : [card(steps.map { title, sub, s in
        css("row", hbox(12, badge(s == .ok ? .check : s == .failed ? .alert : .retry, s == .ok ? "ok" : s == .failed ? "bad" : "acc"), middle(wide(vbox(1, text(title, "sb"), sub.isEmpty ? nil : para(sub, "dim s", selectable: true))))))
    })]) }
    func begin(_ title: String, _ sub: String = "") { steps.append((title, sub, .running)); draw() }
    func end(_ sub: String? = nil) { steps[steps.count - 1].2 = .ok; if let sub { steps[steps.count - 1].1 = sub }; draw() }
    func rest() { busy = false; enabled(go, true); enabled(pick, true); tg_button_child(stop, tg_label("Cancel")) }
    func fail(_ why: String, _ w: W? = nil) {
        steps[steps.count - 1].2 = .failed
        steps[steps.count - 1].1 = why
        draw()
        fill(more, [w])
        rest()
        budget()
    }
    func budget() {
        let n = at
        Service.shared.ask(ControlRequest(command: "logins", tunnel: host.server)) { r in
            guard n == at else { return }
            guard let l = r?.logins else { setText(left, r?.message ?? Service.notRunning); return enabled(go, false) }
            setText(left, (done ? "Logins left: " : "Takes 2 logins. Left: ") + Wording.loginsLeft(used: l.used, limit: l.limit, freesAt: l.freesAt, now: Date()))
            if !busy { enabled(go, l.limit - l.used >= 2) }
        }
    }
    func drawOptions() {
        let own = host.saved.flatMap { hosts.file($0.id) }
        fill(options, [own == nil ? note("Only the server changes. \(host.isFromConfig ? "Your ~/.ssh/config" : "The tunnel") keeps the login it has.") : card([
            line("Log in with this key from now on", "Now: " + (login().auth == .key ? (login().identity as NSString).lastPathComponent : login().auth.title.lowercased()), toggle(switchTo, "Log in with this key from now on") { switchTo = $0; onMain(drawOptions) }),
            switchTo && login().auth == .password && own?.identityID == nil ? line("Forget the password", "Takes it out of your desktop's keyring", toggle(forget, "Forget the password") { forget = $0 }) : nil].compactMap { $0 })])
    }

    func run(asked: Bool = false) {
        guard !busy else { return }
        let h = login(), target = host
        tg_clear(more)
        steps = []
        begin("Check the server's identity")
        guard TunnelManager.unknownServer(of: h.server) == nil else {
            return fail("This computer doesn't know \(target.name) yet. No login was sent.", start(button("Check its identity", nil, .primary) { showTrust(h.server) { onMain { run() } } }))
        }
        end("Its key is in ~/.ssh/known_hosts")
        guard let pub = SSHKeys.list().first(where: { $0.path == k.path })?.publicKey, let by_hand = SSHKeys.installCommand(publicKey: pub) else {
            begin("Read the public key")
            return fail("\(k.name).pub is gone or can't be read.")
        }
        // A locked key would only fail at the end, after a login was spent.
        guard SSHKeys.state(of: k) != .locked else {
            begin("Use the key")
            return fail("\(k.name) is locked. Unlock it on the Keys page first. No login was sent.")
        }
        busy = true
        enabled(go, false); enabled(pick, false)
        func start2() {
            begin("Log in with \(h.auth == .password ? "the password" : "the login it has now")", "Login 1")
            keyLogin(h, adding: pub) { why in
                // One that was just typed and didn't work isn't tried again.
                if h.auth == .password, once || typed && why != nil { Keyring.forget(h.keychainAccount) }
                // Closed meanwhile: no second login, and the host stays as it is.
                guard d.showing else { return }
                if let why { return fail(why) }
                end("The key is in ~/.ssh/authorized_keys, and the others stayed")
                var with = h
                (with.identityID, with.auth, with.identity, with.agent) = (nil, k.isSecurityKey ? .securityKey : .key, k.path, nil)
                begin("Log in with only the key", k.isSecurityKey ? "Touch your security key" : "Login 2")
                keyLogin(with, adding: nil) { why in
                    guard d.showing else { return }
                    if let why { return fail(why + " \(target.name) logs in as before.") }
                    end("It works")
                    if let own = target.saved.flatMap({ hosts.file($0.id) }), switchTo {
                        var new = own
                        (new.user, new.identityID, new.auth, new.identity, new.agent) = (h.user, nil, with.auth, k.path, nil)
                        if hosts.save(new) {
                            hosts.became(target, new)
                            if h.auth == .password, own.identityID == nil, forget { Keyring.forget(own.id.uuidString) }
                        }
                    }
                    busy = false
                    visible(go, false)
                    tg_button_child(stop, tg_label("Done"))
                    css(stop, "primary")
                    gtk_widget_grab_focus(stop)
                    done = true
                    fill(more, [note("\(target.name) takes this key now.", .ok)])
                    visible(options, false)
                    budget()
                    MainWindow.shared.refresh()
                }
            }
        }
        var once = false, typed = false
        guard h.auth == .password else { return start2() }
        background({ Keyring.has(h.keychainAccount) }) { has in
            switch has {
            case .yes: start2()
            case .noKeyring:
                begin("Log in with the password")
                fail("This desktop has no keyring to hand ssh the password from. Open a session on \(target.name), and run this there:", codeLine(by_hand))
            case .no:
                askPassword(h) { given, keep in
                    (once, typed) = (!keep, given)
                    if given { start2() } else { begin("Log in with the password"); fail("No password was given. No login was sent.") }
                }
            }
        }
    }

    go = button("Install", nil, .primary) { run() }
    stop = button("Cancel") { d.close() }
    pick = start(choice(all.map { $0.name == $0.address ? $0.name : "\($0.name), \($0.address)" }, at: 0, search: all.count > 8) { n in
        at = n
        steps = []
        tg_clear(more)
        draw(); drawOptions(); budget()
    })
    d.add(para("Logs in once the way you do now, adds the public key to ~/.ssh/authorized_keys, then logs in with only the key to see that it works.", "dim"), field("Server", pick), options, list, more)
    d.foot(left, stop, go)
    enabled(go, false)
    drawOptions()
    budget()
    d.open()
}
