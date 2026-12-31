import AppKit
import SwiftUI
import TunnelsCore

/// "Add a server over SSH", on the Servers page. The checks, the file and the
/// Keychain are the host editor's. It connects only when its button says that
/// the server is monitored.
struct AddServerSheet: View {
    /// What is known already, of a machine found on the network.
    struct Start: Identifiable {
        var id = UUID()
        var name = "", address = ""
        /// A server to change, instead of a new one.
        var old: HostList.Host?
        /// What Proxmox or ESXi says it can be reached at, and which of them.
        var addresses: [ProxmoxReading.Address] = []
        var from: String?
        var user: String?
        /// A host that is added to restart this machine on it.
        var restarts: String?
    }
    @ObservedObject private var hosts = HostsModel.shared
    @Environment(\.dismiss) private var dismiss
    let start: Start
    /// The server that was added, or that was there already.
    let done: (ServerKey) -> Void
    var full: () -> Void = {}

    @FocusState private var inUser: Bool
    @State private var address = ""
    @State private var user = NSUserName()
    @State private var port = "22"
    @State private var name = ""
    @State private var group = ""
    private enum Login { case key, password, other }
    @State private var login = Login.key
    /// Being changed: as it is in the file, without a shared login filled in.
    @State private var base: SavedHost?
    @State private var hasPassword = false
    @State private var wasMonitored = false
    @State private var shared: SavedIdentity?
    private var byPassword: Bool { login == .password }
    private var identity: SavedIdentity? { base?.identityID.flatMap { id in hosts.identities.first { $0.id == id } } }
    @State private var key = ""
    @State private var password = ""
    /// Read all the time from now on. The text under it and the button are the
    /// person's yes, also for the password.
    @State private var monitor = true
    @State private var problem: String?
    @State private var there: (name: String, key: ServerKey)?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 2) {
                Text(start.old.map { "Edit \($0.name)" } ?? start.restarts.map { "Add \(start.name) to restart \($0)" } ?? "Add a server over SSH").lineLimit(1).font(.system(size: 17, weight: .bold)).accessibilityAddTraits(.isHeader)
                Text(note).font(.system(size: 12.5)).foregroundStyle(Tint.dim).fixedSize(horizontal: false, vertical: true)
            }
            line("Address") { TextField("192.168.1.20, web-1.example.com or user@server", text: $address) }
            if let from = start.from {
                HStack(spacing: 8) {
                    Note(start.addresses.contains { $0.ip == address } ? "From \(from)." : start.addresses.isEmpty ? "\(from) doesn\u{2019}t know its address." : "\(from) knows another one.")
                    if start.addresses.count > 1 || start.addresses.count == 1 && address != start.addresses[0].ip {
                        Menu("Its addresses") { ForEach(start.addresses, id: \.self) { a in Button(a.on.map { "\(a.ip), \($0)" } ?? a.ip) { address = a.ip } } }.fixedSize()
                    }
                }
                .padding(.leading, 92).padding(.top, -8)
            }
            line("User") {
                if let identity { Text(identity.user).font(.system(size: 13)); Spacer(minLength: 0) } else { TextField("The user to log in as", text: $user).focused($inUser) }
                Text("Port").font(.system(size: 13)).foregroundStyle(Tint.dim)
                TextField("22", text: $port).frame(width: 64).accessibilityLabel("Port")
            }
            if let identity {
                line("Log in with") {
                    Text("The shared login \u{201C}\(identity.name)\u{201D}").font(.system(size: 13)).lineLimit(1)
                    Spacer(minLength: 0)
                    Button("Change it…") { shared = identity }.buttonStyle(.pill(.soft, 26)).help("Its user and password or key, for every host that uses it")
                }
            } else {
            line("Log in with") {
                Picker("Log in with", selection: $login) { Text("A key").tag(Login.key); Text("A password").tag(Login.password); if base?.auth == .agent { Text("Your ssh agent").tag(Login.other) } }.pickerStyle(.segmented).labelsHidden().fixedSize()
                Spacer(minLength: 0)
            }
            if byPassword {
                line("Password") { SecureField(hasPassword ? "Saved: type to replace" : "Kept in your Mac\u{2019}s Keychain", text: $password) }
            } else if login == .key {
                line("Key") {
                    Picker("Key", selection: $key) {
                        if key.isEmpty { Text("Choose a key").tag("") }
                        else if !hosts.keys.contains(where: { $0.path == key }) { Text(key).tag(key) }
                        ForEach(hosts.keys) { Text("\($0.name), \($0.shortType)").tag($0.path) }
                    }
                    .labelsHidden()
                }
                if hosts.keys.isEmpty { Note("There is no key in ~/.ssh. Make one under Keys, or pick a file under More options.") }
            }
            }
            if let b = base, !b.jumps.isEmpty || b.proxy != nil { Note(b.proxy != nil ? "It goes through a proxy. That stays, and is under More options." : "It goes by way of \(b.jumps.map(\.host).joined(separator: ", ")). That stays, and is under More options.") }
            line("Name") { TextField("Optional", text: $name) }
            line("Group") {
                TextField("Optional", text: $group)
                if !hosts.groups.isEmpty { Menu("Yours") { ForEach(hosts.groups, id: \.self) { g in Button(g) { group = g } } }.fixedSize() }
            }
            monitoring
            if let there {
                InfoBox {
                    Text("\(there.name) is in your list already.").font(.system(size: 13, weight: .semibold))
                    Button("Show it") { dismiss(); done(there.key) }.buttonStyle(.pill(.primary, 28))
                }
            }
            if let problem { Text(problem).font(.system(size: 12.5, weight: .medium)).foregroundStyle(Tint.red).textSelection(.enabled).fixedSize(horizontal: false, vertical: true) }
            HStack(spacing: 8) {
                LinkButton("More options…", action: more).help("The full settings on the Terminal page: jump hosts, proxy, agent and more")
                Spacer(minLength: 8)
                Button("Cancel") { dismiss() }.buttonStyle(.pill()).keyboardShortcut(.cancelAction)
                Button(start.old != nil ? (newYes ? "Save and monitor" : "Save") : start.restarts != nil ? "Add and go on" : monitors ? "Add and monitor" : "Add", action: start.old == nil ? add : save).buttonStyle(.pill(.primary)).keyboardShortcut(.defaultAction).disabled(address.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .textFieldStyle(.roundedBorder)
        .padding(24)
        .frame(width: 520)
        .onAppear(perform: fill)
        .sheet(item: $shared) { IdentitySheet(identity: $0) }
        .onChange(of: address) { _, _ in (problem, there) = (nil, nil) }
        .onDisappear { password = "" }
    }

    private var note: String {
        if let r = start.restarts { return "Restart opens a terminal on \(start.name), which isn\u{2019}t in your Terminal list yet. The login that reads \(r) can\u{2019}t restart it." }
        guard let old = start.old else { return monitors ? "It is saved in your list, and you see how it is right away." : "It is saved in your list. Tunnels doesn\u{2019}t log in until you open a session." }
        return (old.editNote.map { $0 + " " } ?? "") + "It changes in your Terminal list too. Sessions that are open stay as they are."
    }

    /// As it would be in the list. Nil while there is no address.
    private var listed: HostList.Host? {
        let h = filled.resolved(hosts.identities)
        return h.host.isEmpty ? nil : HostList.make(tunnels: [], config: [], up: [], recents: [], saved: [h]).all.first
    }
    private var whyNot: Monitored.Reason? { listed.flatMap(Monitored.whyNot) }
    private var monitors: Bool { monitor && whyNot == nil }

    /// Saving a change lets Tunnels use the password for another login than
    /// before: the button says so.
    private var newYes: Bool { monitors && listed.map(MonitorModel.shared.book.isNewYes) == true }

    private var monitoring: some View {
        let why = whyNot, password = filled.resolved(hosts.identities).auth == .password
        return HStack(alignment: .top, spacing: 12) {
            Text("Monitor").font(.system(size: 13)).foregroundStyle(Tint.dim).frame(width: 80, alignment: .leading).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Toggle("Show how it is all the time", isOn: Binding(get: { monitor && why == nil }, set: { monitor = $0 })).toggleStyle(.checkbox).font(.system(size: 13)).disabled(why != nil)
                Note(why.map { $0.text + " It is read while a session or tunnel to it is open." } ?? Wording.monitorNote(password: password))
            }
            Spacer(minLength: 0)
        }
    }

    /// After it was saved: its monitoring goes on, starts or ends.
    private func apply(_ on: Bool, _ id: UUID) {
        guard let h = TerminalModel.shared.hostList().all.first(where: { $0.saved?.id == id }) else { return }
        if on { MonitorModel.shared.start(h) } else if start.old != nil, wasMonitored { MonitorModel.shared.stop([h]) }
    }

    private func fill() {
        (name, address, key) = (start.name, start.address, hosts.firstKey)
        if let u = start.user { user = u }
        // It is added for the restart: reading it all the time is another yes.
        if start.restarts != nil { monitor = false }
        if start.from != nil, !start.address.isEmpty { DispatchQueue.main.async { inUser = true } }
        guard let old = start.old else { return }
        var b = old.saved.flatMap { hosts.host($0.id) } ?? old.editable
        if old.needsKey { b.identity = hosts.firstKey }
        (base, name, address, user, port, group) = (b, b.label, b.host, b.user, String(b.port), b.group ?? "")
        login = b.auth == .password ? .password : b.auth == .agent ? .other : .key
        if !b.identity.isEmpty { key = b.identity }
        // One that waits for a yes is not turned on by saving another change.
        let e = MonitorModel.shared.book.entry(old)
        wasMonitored = e != nil && (b.resolved(hosts.identities).auth != .password || e?.usesPassword == true)
        monitor = wasMonitored
        hasPassword = old.saved != nil && b.identityID == nil && hosts.hasPassword(b)
    }

    private func line<C: View>(_ n: String, @ViewBuilder _ c: () -> C) -> some View {
        HStack(spacing: 12) {
            Text(n).font(.system(size: 13)).foregroundStyle(Tint.dim).frame(width: 80, alignment: .leading)
            c().accessibilityLabel(n)
        }
    }

    /// "deploy@web-1:2222" and a whole ssh command say more than the address.
    private var filled: SavedHost {
        let a = address.trimmingCharacters(in: .whitespaces)
        // One that is being changed keeps all that this sheet doesn't show.
        var h = base ?? SavedHost(host: a, user: user)
        (h.label, h.host, h.port, h.group) = (name.trimmingCharacters(in: .whitespaces), a, Int(port) ?? 0, group.isEmpty ? nil : Tunnel.cleanGroup(group))
        if h.identityID == nil { h.user = user }
        if a.contains("@") || a.hasPrefix("ssh ") || a.filter({ $0 == ":" }).count == 1, let p = SavedHost.from(command: a) {
            h.host = p.host
            if p.port != 22 { h.port = p.port }
            if a.contains("@"), !p.user.isEmpty, h.identityID == nil { h.user = p.user }
            if base == nil || !p.jumps.isEmpty { h.jumps = p.jumps }
        }
        guard h.identityID == nil else { return h }
        if byPassword { h.auth = .password } else if login == .key, base == nil || h.identity != key || ![.key, .securityKey].contains(h.auth) {
            h.identity = key
            h.auth = hosts.keys.first { $0.path == key }?.isSecurityKey == true ? .securityKey : .key
        }
        return h
    }

    private func add() {
        (problem, there) = (nil, nil)
        let h = filled, on = monitors, k = ServerKey(host: h.host, port: h.port), health = HealthModel.shared
        health.refresh()
        if let s = health.servers.first(where: { $0.key == k }) { there = (s.name, k); return }
        // Put away with Hide: it comes back instead of being there twice.
        if let old = TerminalModel.shared.hostList().all.first(where: { hosts.hidden.contains($0.id) && !$0.isFromConfig && ServerKey(host: $0.server.host, port: $0.server.port) == k }) {
            hosts.setHidden(false, old)
            health.refresh()
            there = (old.name, k)
            return
        }
        if let p = hosts.add(h, password: password) { problem = p; return }
        apply(on, h.id)
        health.refresh()
        password = ""
        dismiss()
        done(k)
    }

    private func save() {
        guard let old = start.old else { return }
        let h = filled, on = monitor, can = whyNot == nil
        if let p = hosts.change(old, to: h, password: password) { problem = p; return }
        // One that can't be monitored any more stays listed, with why.
        if can || !on { apply(on, h.id) }
        password = ""
        dismiss()
        done(ServerKey(host: h.host.trimmingCharacters(in: .whitespaces), port: h.port))
    }

    private func more() {
        let h = filled, p = password
        if let old = start.old {
            dismiss()
            HostActions.edit(old)
            hosts.draft = h
            hosts.draftPassword = byPassword ? p : ""
            return
        }
        dismiss()
        full()
        AppModel.shared.show(.main(.terminal))
        hosts.newHost(filled: h)
        hosts.draftPassword = byPassword ? p : ""
    }
}
