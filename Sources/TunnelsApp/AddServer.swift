import AppKit
import SwiftUI
import TunnelsCore

/// "Add a server over SSH", on the Servers page. The checks, the file and the
/// Keychain are the host editor's. It never connects.
struct AddServerSheet: View {
    /// What is known already, of a machine found on the network.
    struct Start: Identifiable {
        var id = UUID()
        var name = "", address = ""
    }
    @ObservedObject private var hosts = HostsModel.shared
    @Environment(\.dismiss) private var dismiss
    let start: Start
    /// The server that was added, or that was there already.
    let done: (ServerKey) -> Void
    var full: () -> Void = {}

    @State private var address = ""
    @State private var user = NSUserName()
    @State private var port = "22"
    @State private var name = ""
    @State private var group = ""
    @State private var byPassword = false
    @State private var key = ""
    @State private var password = ""
    @State private var problem: String?
    @State private var there: (name: String, key: ServerKey)?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Add a server over SSH").font(.system(size: 17, weight: .bold)).accessibilityAddTraits(.isHeader)
                Text("It is saved in your list. Tunnels doesn\u{2019}t log in until you open a session.").font(.system(size: 12.5)).foregroundStyle(Tint.dim)
            }
            line("Address") { TextField("192.168.1.20, web-1.example.com or user@server", text: $address) }
            line("User") {
                TextField("The user to log in as", text: $user)
                Text("Port").font(.system(size: 13)).foregroundStyle(Tint.dim)
                TextField("22", text: $port).frame(width: 64).accessibilityLabel("Port")
            }
            line("Log in with") {
                Picker("Log in with", selection: $byPassword) { Text("A key").tag(false); Text("A password").tag(true) }.pickerStyle(.segmented).labelsHidden().fixedSize()
                Spacer(minLength: 0)
            }
            if byPassword {
                line("Password") { SecureField("Kept in your Mac\u{2019}s Keychain", text: $password) }
            } else {
                line("Key") {
                    Picker("Key", selection: $key) {
                        if key.isEmpty { Text("Choose a key").tag("") }
                        ForEach(hosts.keys) { Text("\($0.name), \($0.shortType)").tag($0.path) }
                    }
                    .labelsHidden()
                }
                if hosts.keys.isEmpty { Note("There is no key in ~/.ssh. Make one under Keys, or pick a file under More options.") }
            }
            line("Name") { TextField("Optional", text: $name) }
            line("Group") {
                TextField("Optional", text: $group)
                if !hosts.groups.isEmpty { Menu("Yours") { ForEach(hosts.groups, id: \.self) { g in Button(g) { group = g } } }.fixedSize() }
            }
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
                Button("Add", action: add).buttonStyle(.pill(.primary)).keyboardShortcut(.defaultAction).disabled(address.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .textFieldStyle(.roundedBorder)
        .padding(24)
        .frame(width: 520)
        .onAppear { (name, address, key) = (start.name, start.address, hosts.firstKey) }
        .onChange(of: address) { _, _ in (problem, there) = (nil, nil) }
        .onDisappear { password = "" }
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
        var h = SavedHost(label: name.trimmingCharacters(in: .whitespaces), host: a, port: Int(port) ?? 0, user: user, group: group.isEmpty ? nil : group)
        if a.contains("@") || a.hasPrefix("ssh ") || a.filter({ $0 == ":" }).count == 1, let p = SavedHost.from(command: a) {
            h.host = p.host
            if p.port != 22 { h.port = p.port }
            if a.contains("@"), !p.user.isEmpty { h.user = p.user }
            h.jumps = p.jumps
        }
        if byPassword { h.auth = .password } else {
            h.identity = key
            h.auth = hosts.keys.first { $0.path == key }?.isSecurityKey == true ? .securityKey : .key
        }
        return h
    }

    private func add() {
        (problem, there) = (nil, nil)
        let h = filled, k = ServerKey(host: h.host, port: h.port), health = HealthModel.shared
        health.refresh()
        if let s = health.servers.first(where: { $0.key == k }) { there = (s.name, k); return }
        // Put away with Hide: it comes back instead of being there twice.
        if let old = TerminalModel.shared.allHosts().all.first(where: { hosts.hidden.contains($0.id) && !$0.isFromConfig && ServerKey(host: $0.server.host, port: $0.server.port) == k }) {
            hosts.setHidden(false, old)
            health.refresh()
            there = (old.name, k)
            return
        }
        if let p = hosts.add(h, password: password) { problem = p; return }
        health.refresh()
        password = ""
        dismiss()
        done(k)
    }

    private func more() {
        let h = filled, p = password
        dismiss()
        full()
        AppModel.shared.show(.main(.terminal))
        hosts.newHost(filled: h)
        hosts.draftPassword = byPassword ? p : ""
    }
}
