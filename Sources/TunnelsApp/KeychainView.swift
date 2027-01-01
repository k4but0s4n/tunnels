import AppKit
import SwiftUI
import TunnelsCore

// The Keys and Known servers pages, and the "Log in to
// a server with a key" flow (Keychain, KeySetup and KnownHosts mockups).
// Private keys never leave ~/.ssh; Tunnels reads only the .pub files and
// asks ssh-keygen and ssh-add for the rest.

struct KeychainPage: View {
    @ObservedObject private var model = HostsModel.shared
    @State private var selected: String?
    @State private var generating = false
    @State private var editingIdentity: SavedIdentity?
    @State private var installKey: SSHKeyFile?

    @ObservedObject private var pages = KeyServersModel.shared

    var body: some View {
        Group {
            switch pages.tab {
            case .servers: KeyServersPage()
            case .web: WebAppsPage()
            case .keys: keys
            }
        }
        .modifier(KeyServerSheets())
    }

    private var keys: some View {
        VStack(spacing: 0) {
            PageBar("Keys", "In ~/.ssh on this Mac") {
                KeyTabs()
                Button("Import…", action: importKey).buttonStyle(.pill(.soft, 32))
                Button("Check-up") { KeyReplaceModel.shared.show() }.buttonStyle(.pill(.soft, 32))
                Button { generating = true } label: { Tag("Generate key", .plus) }.buttonStyle(.pill(.primary, 32))
            }
            columns
        }
        .onAppear { model.reloadKeys(); if selected == nil { selected = model.keys.first?.id } }
        .sheet(isPresented: $generating) { GenerateKeySheet { name in model.reloadKeys(); selected = SSHKeys.directory + "/" + name } }
        .sheet(item: $editingIdentity) { i in IdentitySheet(identity: i) }
        .sheet(item: $installKey) { k in InstallPicker(key: k) }
    }

    private var columns: some View {
        HStack(alignment: .top, spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(model.keys) { k in
                        let on = selected == k.id
                        Button { selected = k.id } label: {
                            HStack(spacing: 10) {
                                Icon(.key, 17).foregroundStyle(Tint.blueText).frame(width: 30, height: 30)
                                    .background(Tint.blueBack, in: Circle())
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(k.name).fontWeight(.semibold).foregroundStyle(Look.text)
                                    Text(k.summary + (k.encrypted && !k.isSecurityKey ? " in Keychain" : ""))
                                        .font(.system(size: 12)).foregroundStyle(Look.dim)
                                }
                                Spacer()
                                Text(uses(model.uses(of: k).count)).font(.system(size: 11.5)).foregroundStyle(Look.dim)
                            }
                            .padding(.horizontal, 14).padding(.vertical, 11)
                            .background(on ? Look.selected : Look.card, in: RoundedRectangle(cornerRadius: 13))
                            .overlay(RoundedRectangle(cornerRadius: 13).strokeBorder(on ? Look.selectedEdge : Look.line))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(on ? .isSelected : [])
                    }
                    if model.keys.isEmpty {
                        Text("No keys in ~/.ssh yet. Generate one: it takes a second.").font(.callout).foregroundStyle(Look.dim)
                    }
                    let foreign = pages.foreign
                    Text("Found on your servers").font(.system(size: 13, weight: .semibold)).padding(.top, 14)
                    if foreign.isEmpty {
                        Text(pages.book.access.isEmpty ? "Nothing was read yet. Check your servers, and the keys of other computers show here." : "No key of another computer was found.")
                            .font(.system(size: 12.5)).foregroundStyle(Look.dim)
                    }
                    ForEach(foreign) { k in
                        let on = selected == k.id
                        Button { selected = k.id } label: {
                            HStack(spacing: 10) {
                                InfoDot(glyph: k.name == nil ? .alert : .laptop, kind: k.name == nil ? .warn : .blue, size: 30)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(k.title).fontWeight(.semibold).foregroundStyle(Look.text).lineLimit(1)
                                    Text(KeyFacts(publicKey: k.key.publicKey).name + ", opens " + Wording.count(k.servers.count, "server")).font(.system(size: 12)).foregroundStyle(Look.dim)
                                }
                                Spacer()
                                WordTag(k.name == nil ? "Do you know it?" : "Yours", k.name == nil ? .warn : .blue)
                            }
                            .padding(.horizontal, 14).padding(.vertical, 11)
                            .background(on ? Look.selected : Look.card, in: RoundedRectangle(cornerRadius: 13))
                            .overlay(RoundedRectangle(cornerRadius: 13).strokeBorder(on ? Look.selectedEdge : Look.line))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(on ? .isSelected : [])
                    }
                    HStack(spacing: 8) {
                        Text("Identities").font(.system(size: 13, weight: .semibold))
                        Text("A user name and how it logs in, shared by hosts").font(.system(size: 12.5)).foregroundStyle(Look.dim).lineLimit(1)
                    }
                    .padding(.top, 14)
                    ForEach(model.identities) { i in
                        Button { editingIdentity = i } label: {
                            HStack(spacing: 10) {
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(i.name).fontWeight(.semibold).foregroundStyle(Look.text)
                                    Text(i.summary).font(.system(size: 12)).foregroundStyle(Look.dim)
                                }
                                Spacer()
                                Text(model.hostsUsing(i) == 1 ? "1 host" : "\(model.hostsUsing(i)) hosts")
                                    .font(.system(size: 11.5)).foregroundStyle(Look.dim)
                            }
                            .padding(.horizontal, 14).padding(.vertical, 11)
                            .background(Look.card, in: RoundedRectangle(cornerRadius: 13))
                            .overlay(RoundedRectangle(cornerRadius: 13).strokeBorder(Look.line))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .contextMenu {
                            Button("Edit…") { editingIdentity = i }
                            Button("Delete", role: .destructive) { model.deleteIdentity(i) }
                        }
                    }
                    if !EncryptionRules.hasKeys {
                        Text("Post-quantum keys need OpenSSH 10.6 on this Mac and on the server. Encryption doesn\u{2019}t wait for that: see Servers.")
                            .font(.system(size: 12.5)).foregroundStyle(Look.dim).fixedSize(horizontal: false, vertical: true).padding(.vertical, 4)
                    }
                    Button("New identity…") { editingIdentity = SavedIdentity(name: "", user: NSUserName()) }
                        .buttonStyle(.pill(.soft, 30))
                }
                .padding(EdgeInsets(top: 8, leading: 24, bottom: 20, trailing: 20))
            }
            .frame(maxWidth: .infinity)
            Group {
                if let k = model.keys.first(where: { $0.id == selected }) {
                    KeyDetail(key: k, install: { installKey = k })
                } else if let k = pages.foreign.first(where: { $0.id == selected }) {
                    ForeignKeyDetail(key: k)
                } else {
                    ContentUnavailableView("Pick a key", systemImage: "key",
                                           description: Text("See its fingerprint, copy its public key, or install it on a server."))
                }
            }
            .frame(width: 380)
            .frame(maxHeight: .infinity)
            .background(Tint.well, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .padding(EdgeInsets(top: 8, leading: 0, bottom: 12, trailing: 12))
        }
    }

    private func uses(_ n: Int) -> String { n == 0 ? "unused" : n == 1 ? "1 use" : "\(n) uses" }

    private func row(_ title: String, _ sub: String, _ trailing: String) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 1) {
                Text(title).fontWeight(.medium)
                Text(sub).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Text(trailing).font(.caption).foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
    }

    /// Copies a key pair into ~/.ssh (both halves, private one 600).
    private func importKey() {
        let p = NSOpenPanel()
        p.message = "Choose a private key to copy into ~/.ssh (its .pub must be next to it)"
        p.showsHiddenFiles = true
        guard p.runModal() == .OK, let u = p.url else { return }
        let src = u.path.hasSuffix(".pub") ? String(u.path.dropLast(4)) : u.path
        let name = (src as NSString).lastPathComponent
        let dest = SSHKeys.directory + "/" + name
        let fm = FileManager.default
        guard fm.fileExists(atPath: src + ".pub") else { showAlert("\(name).pub isn't next to the key. Both halves are needed."); return }
        if src == dest { model.reloadKeys(); selected = dest; return }
        guard SSHKeys.nameProblem(name) == nil else { showAlert("There is already a key called \(name) in ~/.ssh."); return }
        do {
            try fm.createDirectory(atPath: SSHKeys.directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try fm.copyItem(atPath: src, toPath: dest)
            try fm.copyItem(atPath: src + ".pub", toPath: dest + ".pub")
            try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: dest)
        } catch { showAlert("Couldn't copy the key: \(error.localizedDescription)") }
        model.reloadKeys()
        selected = dest
    }
}

func showAlert(_ text: String) {
    let a = NSAlert()
    a.messageText = text
    a.runModal()
}

private struct KeyDetail: View {
    let key: SSHKeyFile
    let install: () -> Void
    @ObservedObject private var model = HostsModel.shared
    @State private var fingerprint = ""
    @State private var copied = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(key.name).font(.system(size: 18, weight: .bold))
                    Text("\(key.shortType) · from ~/.ssh").foregroundStyle(Look.dim)
                }
                Card {
                    Text("Fingerprint").font(.system(size: 12)).foregroundStyle(Look.dim)
                    Text(fingerprint).font(.system(size: 12, design: .monospaced)).textSelection(.enabled)
                    Text("Public key").font(.system(size: 12)).foregroundStyle(Look.dim).padding(.top, 6)
                    Text(key.publicKey).font(.system(size: 12, design: .monospaced)).foregroundStyle(Look.soft)
                        .lineLimit(3).truncationMode(.middle).textSelection(.enabled)
                    HStack(spacing: 8) {
                        Button(copied ? "Copied" : "Copy public key") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(key.publicKey, forType: .string)
                            copied = true
                        }
                        Button("Install on a server…", action: install).buttonStyle(.pill(.primary, 28))
                    }
                    .buttonStyle(.pill(.soft, 28))
                    .padding(.top, 4)
                }
                Card {
                    Text("Passphrase").fontWeight(.semibold)
                    if key.isSecurityKey {
                        Text("A security key has no passphrase here: ssh asks you to touch it at each login.")
                    } else if key.encrypted {
                        Text("Kept in your Mac's Keychain and given to ssh-agent, so you type it once. The private key stays in ~/.ssh and never leaves this Mac.")
                        Button("Add to Keychain…") { PassphraseTerminal.addToKeychain(key) }
                            .buttonStyle(.pill(.soft, 28))
                            .help("Opens Terminal to run ssh-add --apple-use-keychain: you type the passphrase there, never in Tunnels.")
                    } else {
                        Text("None. The key is protected by your Mac account (the file is readable only by you).")
                        Button("Add a passphrase…") { PassphraseTerminal.addPassphrase(key) }
                            .buttonStyle(.pill(.soft, 28))
                            .help("Opens Terminal to run ssh-keygen -p, then keeps the passphrase in your Keychain.")
                    }
                }
                .foregroundStyle(Look.soft)
                if !key.isSecurityKey, KeyReplaceModel.shared.count(key) > 0 {
                    Card {
                        Text("Replace it").fontWeight(.semibold)
                        Text("Swaps this key for a new one on each server that uses it, and takes the old one off once the new one has logged in.").foregroundStyle(Look.soft)
                        Button("Replace everywhere…") { KeyReplaceModel.shared.show(key) }.buttonStyle(.pill(.soft, 28))
                    }
                }
                Card {
                    Text("Used by").fontWeight(.semibold)
                    let uses = model.uses(of: key)
                    if uses.isEmpty { Text("Nothing yet").foregroundStyle(Look.dim) }
                    ForEach(uses, id: \.name) { u in
                        HStack { Text(u.name); Spacer(); Text(u.kind).foregroundStyle(Look.dim) }
                    }
                }
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 18)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .task(id: key.id) {
            copied = false
            let path = key.path + ".pub"
            let out = await Task.detached { Spawn.run("/usr/bin/ssh-keygen", ["-l", "-f", path])?.stdout ?? "" }.value
            fingerprint = out.split(separator: " ").dropFirst().first.map(String.init) ?? "—"
        }
    }

    private func field<C: View>(_ title: String, @ViewBuilder _ c: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title.uppercased()).font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
            c()
        }
    }
}

/// A passphrase is typed in Terminal, never in Tunnels.
enum PassphraseTerminal {
    static func addToKeychain(_ k: SSHKeyFile) {
        run("ssh-add --apple-use-keychain \(shellQuote(k.path))")
    }

    static func unlock(_ path: String) {
        run(Wording.keyUnlockCommand(path))
    }

    /// A new key: ssh-keygen asks for its passphrase, then ssh-add once more
    /// to keep it in the Keychain.
    static func make(_ name: String) {
        try? FileManager.default.createDirectory(atPath: SSHKeys.directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let comment = NSUserName() + "@" + (Host.current().localizedName ?? "mac")
        run(SSHKeys.generateCommand(name: name, comment: comment, securityKey: false, passphrase: true, unlock: false) + " && " + Wording.keyUnlockCommand(SSHKeys.directory + "/" + name))
    }

    static func addPassphrase(_ k: SSHKeyFile) {
        run("ssh-keygen -p -f \(shellQuote(k.path)) && ssh-add --apple-use-keychain \(shellQuote(k.path))")
    }

    private static func run(_ command: String) {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("tunnels-key-\(UUID().uuidString.prefix(8)).command")
        let script = "#!/bin/sh\nclear\n\(command)\necho\necho 'Done. You can close this window.'\nrm -f \"$0\"\n"
        do {
            try script.write(to: url, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
            NSWorkspace.shared.open(url)
        } catch { showAlert("Couldn't open Terminal: \(error.localizedDescription)") }
    }
}

struct GenerateKeySheet: View {
    var done: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var name = "tunnels_ed25519"
    @State private var comment = NSUserName() + "@" + (Host.current().localizedName ?? "mac")
    @State private var securityKey = false
    @State private var postQuantum = false
    @State private var working = false
    @State private var problem: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Generate a key").font(.headline)
            Form {
                TextField("Name", text: $name)
                TextField("Comment", text: $comment)
                Picker("Kind", selection: $securityKey) {
                    Text("ed25519 (recommended)").tag(false)
                    Text("ed25519-sk on a security key").tag(true)
                }
            }
            if EncryptionRules.hasKeys, !securityKey {
                Toggle("Also stands up to a quantum computer", isOn: $postQuantum)
                Text("Made with ML-DSA. Servers need OpenSSH 10.6 or later to take it.").font(.caption).foregroundStyle(.secondary)
            }
            Text(securityKey ? "Plug in your FIDO2 key. ssh-keygen will ask you to touch it."
                             : "Saved in ~/.ssh, readable only by you. Add a passphrase afterwards if you like, in Terminal.")
                .font(.caption).foregroundStyle(.secondary)
            if let p = problem ?? SSHKeys.nameProblem(name) { Text(p).font(.caption).foregroundStyle(Tint.red) }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                Button(working ? "Generating…" : "Generate", action: generate)
                    .keyboardShortcut(.defaultAction)
                    .disabled(working || SSHKeys.nameProblem(name) != nil)
            }
        }
        .padding(18)
        .frame(width: 420)
    }

    private func generate() {
        working = true
        let n = name.trimmingCharacters(in: .whitespaces)
        let args = SSHKeys.generateArguments(name: n, comment: comment, securityKey: securityKey, postQuantum: postQuantum && !securityKey)
        Task {
            try? FileManager.default.createDirectory(atPath: SSHKeys.directory, withIntermediateDirectories: true,
                                                     attributes: [.posixPermissions: 0o700])
            let out = await Task.detached { Spawn.run("/usr/bin/ssh-keygen", args) }.value
            working = false
            if out?.status == 0 { done(n); dismiss() } else { problem = "ssh-keygen couldn't make the key." + (securityKey ? " Is the security key plugged in?" : "") }
        }
    }
}

struct IdentitySheet: View {
    @State var identity: SavedIdentity
    @ObservedObject private var model = HostsModel.shared
    @Environment(\.dismiss) private var dismiss
    @State private var password = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(identity.name.isEmpty ? "New identity" : identity.name).font(.headline)
            Form {
                TextField("Name", text: $identity.name)
                TextField("User", text: $identity.user)
                Picker("Log in with", selection: $identity.auth) {
                    ForEach([SavedHost.Auth.key, .password, .securityKey], id: \.self) { Text($0.title).tag($0) }
                }
                if identity.auth == .password {
                    SecureField(TerminalKeychain.has(identity.id.uuidString) ? "Saved: type to replace" : "Password", text: $password)
                } else {
                    Picker("Key", selection: $identity.identity) {
                        if identity.identity.isEmpty { Text("Choose a key").tag("") }
                        ForEach(model.keys) { k in Text(k.name).tag(k.path) }
                    }
                }
            }
            Text("Hosts using it: \(model.hostsUsing(identity)). Passwords stay in your Mac's Keychain.")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                Button("Save") { model.saveIdentity(identity, password: password); dismiss() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(identity.name.isEmpty || identity.user.isEmpty
                              || (identity.auth != .password && identity.identity.isEmpty)
                              || (identity.auth == .password && password.isEmpty && !TerminalKeychain.has(identity.id.uuidString)))
            }
        }
        .padding(18)
        .frame(width: 400)
    }
}

/// "Install on a server…": pick a saved host, then key setup.
private struct InstallPicker: View {
    let key: SSHKeyFile
    @ObservedObject private var model = HostsModel.shared
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Install \(key.name) on…").font(.headline)
            if model.hosts.isEmpty { Text("Save a host first (+ Host in Terminal).").foregroundStyle(.secondary) }
            List(model.hosts) { h in
                Button {
                    dismiss()
                    KeySetupState.preset = key.path
                    model.keySetup = h
                } label: {
                    HStack { Text(h.name); Spacer(); Text(h.resolved(model.identities).address).foregroundStyle(.secondary) }
                }
                .buttonStyle(.plain)
            }
            .frame(minHeight: 160)
            HStack { Spacer(); Button("Cancel") { dismiss() } }
        }
        .padding(16)
        .frame(width: 420)
    }
}

enum KeySetupState { @MainActor static var preset: String? }

/// Log in once with the password (or the current login), add the key to
/// authorized_keys, log in with the key to check it, then stop using the
/// password. Two logins, both counted.
struct KeySetupView: View {
    let host: SavedHost
    @ObservedObject private var model = HostsModel.shared
    @Environment(\.dismiss) private var dismiss
    @State private var key = ""
    @State private var forget = true
    @State private var steps: [Step] = []
    @State private var running = false
    @State private var finished = false

    struct Step: Identifiable {
        enum State { case running, done, failed }
        let id = UUID()
        var text: String
        var note: String
        var state: State
    }

    private var resolved: SavedHost { host.resolved(model.identities) }
    private var left: Int { AppModel.shared.supervisor.loginsLeft(resolved.server) }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Log in to \(host.name) with a key").font(.headline)
            Text("Tunnels logs in once with your \(resolved.auth == .password ? "password" : "current login"), adds your key to the server, then checks the key works. After that, no password is needed or tried.")
                .font(.callout).foregroundStyle(.secondary)
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 8) {
                GridRow {
                    Text("Key").foregroundStyle(.secondary)
                    HStack {
                        Picker("", selection: $key) {
                            Text("A new one (tunnels_\(safeName))").tag("")
                            ForEach(model.keys.filter { !$0.isSecurityKey }) { k in Text(k.name).tag(k.path) }
                        }
                        .labelsHidden()
                        .disabled(running || finished)
                    }
                }
                GridRow { Text("Server").foregroundStyle(.secondary); Text(resolved.address) }
                GridRow {
                    Text("Logins this needs").foregroundStyle(.secondary)
                    // Its own logins count too, once it began.
                    if steps.isEmpty { Text("2 of your \(left) left in 10 min").foregroundStyle(left < 2 ? Tint.red : Tint.text) } else { Text("2") }
                }
            }
            if !steps.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(steps) { s in
                        HStack(spacing: 8) {
                            Group {
                                switch s.state {
                                case .running: ProgressView().controlSize(.small)
                                case .done: Image(systemName: "checkmark.circle.fill").foregroundStyle(Tint.green)
                                case .failed: Image(systemName: "xmark.octagon.fill").foregroundStyle(Tint.red)
                                }
                            }
                            .frame(width: 18)
                            Text(s.text)
                            Spacer()
                            Text(s.note).font(.caption).foregroundStyle(.secondary)
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
                .padding(10)
                .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
            }
            if resolved.auth == .password && host.identityID == nil {
                Toggle("Forget the password for this host afterwards", isOn: $forget).disabled(running || finished)
            }
            HStack {
                Spacer()
                Button(finished ? "Close" : "Not now") { dismiss() }.disabled(running)
                if !finished {
                    Button("Set up the key") { Task { await run() } }
                        .keyboardShortcut(.defaultAction)
                        .disabled(running || left < 2)
                }
            }
        }
        .padding(20)
        .frame(width: 520)
        .onAppear {
            key = KeySetupState.preset ?? model.keys.first { !$0.isSecurityKey }?.path ?? ""
            KeySetupState.preset = nil
        }
    }

    private var safeName: String {
        String(host.name.lowercased().map { $0.isLetter || $0.isNumber ? $0 : "_" }.prefix(24))
    }

    private func step(_ text: String, _ note: String = "") -> Int {
        steps.append(Step(text: text, note: note, state: .running))
        return steps.count - 1
    }

    private func finish(_ i: Int, ok: Bool, note: String? = nil) {
        steps[i].state = ok ? .done : .failed
        if let n = note { steps[i].note = n }
        if !ok { running = false }
    }

    private func run() async {
        running = true
        steps = []
        let h = resolved
        let sup = AppModel.shared.supervisor
        let helper = Bundle.main.executablePath ?? ""

        // 1. The server's identity, from known_hosts (nothing sent).
        var i = step("Checking the server identity")
        let fps = HostKeys.knownFingerprints(host: h.host, port: h.port)
        guard let fp = fps.first else {
            finish(i, ok: false, note: "not checked yet")
            AppModel.shared.show(.trust(TrustTarget(kind: .unknown, host: h.host, port: h.port, tunnelID: nil)))
            return
        }
        finish(i, ok: true, note: String(fp.prefix(14)) + "…")

        // The key: a new one when none was picked.
        var keyPath = key
        if keyPath.isEmpty {
            i = step("Generating tunnels_\(safeName)")
            var name = "tunnels_" + safeName
            var n = 2
            while SSHKeys.nameProblem(name) != nil { name = "tunnels_\(safeName)_\(n)"; n += 1 }
            let args = SSHKeys.generateArguments(name: name, comment: "tunnels@\(h.host)")
            let out = await Task.detached { Spawn.run("/usr/bin/ssh-keygen", args) }.value
            guard out?.status == 0 else { finish(i, ok: false, note: "ssh-keygen failed"); return }
            keyPath = SSHKeys.directory + "/" + name
            model.reloadKeys()
            finish(i, ok: true, note: name)
        }
        guard let pub = (try? String(contentsOfFile: keyPath + ".pub", encoding: .utf8))?
                .split(whereSeparator: \.isNewline).first.map(String.init),
              let install = SSHKeys.installCommand(publicKey: pub) else {
            steps.append(Step(text: "The key's .pub file is missing or unreadable", note: "", state: .failed))
            running = false
            return
        }

        // 2. One login with the current way in, adding the key.
        i = step("Logging in with the \(h.auth == .password ? "password" : "current login")", "login 1")
        let first = sup.singleLogin(for: h.server, command: install, saved: h)
        guard case .login(let args1, _) = first else {
            if case .refused(let why) = first { steps[i].note = why }
            finish(i, ok: false)
            return
        }
        let env1 = SSHCommandBuilder.askpassEnvironment(for: h, helper: helper).mapValues { Optional($0) }
        let r1 = await Task.detached { Spawn.run(SSHCommandBuilder.systemSSH, args1, environment: env1) }.value
        guard r1?.status == 0 else {
            finish(i, ok: false, note: h.auth == .password ? "the password was refused" : "the login was refused")
            return
        }
        finish(i, ok: true)
        steps.append(Step(text: "Added the key to ~/.ssh/authorized_keys", note: "kept the others", state: .done))

        // 3. A fresh login with only the key.
        i = step("Logging in with the key…", "login 2")
        var withKey = h
        withKey.identityID = nil
        withKey.auth = .key
        withKey.identity = keyPath
        let second = sup.singleLogin(for: withKey.server, command: "true", saved: withKey)
        guard case .login(let args2, _) = second else {
            if case .refused(let why) = second { steps[i].note = why }
            finish(i, ok: false)
            return
        }
        let r2 = await Task.detached { Spawn.run(SSHCommandBuilder.systemSSH, args2) }.value
        guard r2?.status == 0 else { finish(i, ok: false, note: "the server didn't take the key"); return }
        finish(i, ok: true, note: "works")

        model.switchToKey(host, key: keyPath, forgetPassword: forget)
        steps.append(Step(text: forget && h.auth == .password ? "Forgot the password · this host uses the key now" : "This host uses the key now",
                          note: "", state: .done))
        running = false
        finished = true
    }
}

struct KnownHostsPage: View {
    @EnvironmentObject private var app: AppModel
    @State private var entries: [KnownHostEntry] = []
    @State private var selection: KnownHostEntry.ID?

    /// Servers a tunnel stopped for because their identity changed.
    private var changed: [Tunnel] { app.tunnels.filter { app.hostKeyProblem($0.id) == .changed } }

    private func isChanged(_ e: KnownHostEntry) -> Tunnel? { changed.first { e.matches(host: $0.host, port: $0.port) } }

    var body: some View {
        VStack(spacing: 0) {
            PageBar("Known servers", "From ~/.ssh/known_hosts, the file ssh uses") {
                Button { reload() } label: { Icon(.retry, 16) }.buttonStyle(.round(.ghost, 32)).help("Read the file again").accessibilityLabel("Read the file again")
            }
            list.padding(EdgeInsets(top: 8, leading: 24, bottom: 20, trailing: 24))
        }
        .task { reload() }
    }

    private var list: some View {
        VStack(alignment: .leading, spacing: 12) {
            Table(entries, selection: $selection) {
                TableColumn("Server") { e in Text(e.host).lineLimit(1) }
                TableColumn("Type") { e in Text(e.type) }.width(80)
                TableColumn("Fingerprint") { e in Text(e.shortFingerprint).font(.caption.monospaced()).help(e.fingerprint) }
                TableColumn("State") { e in
                    if isChanged(e) != nil {
                        Label("Changed", systemImage: "exclamationmark.triangle.fill").foregroundStyle(Tint.red)
                    } else {
                        Label("Trusted", systemImage: "checkmark").foregroundStyle(Tint.green)
                    }
                }
                .width(110)
            }
            .contextMenu(forSelectionType: KnownHostEntry.ID.self) { ids in
                if let id = ids.first, let e = entries.first(where: { $0.id == id }) {
                    Button("Copy fingerprint") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(e.fingerprint, forType: .string)
                    }
                    if e.host != "hashed" {
                        Button("Forget this server…", role: .destructive) { forget(e) }
                    }
                }
            }
            .alternatingRowBackgrounds(.disabled)
            .scrollContentBackground(.hidden)
            .whiteCard()
            ForEach(changed, id: \.id) { t in
                HStack(alignment: .top, spacing: 10) {
                    Icon(.warning, 17).foregroundStyle(Tint.red)
                    Text("\(t.name)'s identity changed. Nothing connects to it until you compare the new fingerprint with its admin.")
                    Spacer()
                    Button("Compare…") { app.show(.trust(TrustTarget(kind: .changed, host: t.host, port: t.port, tunnelID: t.id))) }
                        .buttonStyle(.pill(.danger, 28))
                }
                .padding(12)
                .background(Tint.redBack, in: RoundedRectangle(cornerRadius: 12))
            }
        }
    }

    private func reload() {
        Task { entries = await Task.detached { HostKeys.entries() }.value }
    }

    private func forget(_ e: KnownHostEntry) {
        let a = NSAlert()
        a.messageText = "Forget \(e.host)?"
        a.informativeText = "Its key is removed from known_hosts (ssh keeps a copy in known_hosts.old). The next connection asks you to check its identity again."
        a.addButton(withTitle: "Forget")
        a.addButton(withTitle: "Cancel")
        guard a.runModal() == .alertFirstButtonReturn else { return }
        for name in e.host.split(separator: ",") {
            var host = String(name), port = 22
            if host.hasPrefix("["), let close = host.firstIndex(of: "]") {
                let rest = host[host.index(after: close)...]
                if rest.hasPrefix(":") { port = Int(rest.dropFirst()) ?? 22 }
                host = String(host[host.index(after: host.startIndex)..<close])
            }
            HostKeys.forget(host: host, port: port)
        }
        reload()
    }
}
