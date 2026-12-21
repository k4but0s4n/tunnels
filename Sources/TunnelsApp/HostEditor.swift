import AppKit
import Darwin
import Security
import SwiftUI
import TunnelsCore

// The host editor ("Hosts with every option" mockup): a panel on the right
// of the Terminal window with the address, how to log in, and the session
// options. Passwords are for terminal hosts only and live in the Mac's
// Keychain; Tunnels never shows one again once saved.

/// Terminal passwords in the login Keychain, one generic password per
/// saved host (or shared identity).
enum TerminalKeychain {
    private static func query(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: SavedHost.keychainService,
         kSecAttrAccount as String: account]
    }

    @discardableResult
    static func save(_ password: String, account: String) -> Bool {
        let data = Data(password.utf8)
        let status = SecItemUpdate(query(account) as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            var q = query(account)
            q[kSecValueData as String] = data
            q[kSecAttrLabel as String] = "Tunnels terminal password"
            return SecItemAdd(q as CFDictionary, nil) == errSecSuccess
        }
        return status == errSecSuccess
    }

    static func has(_ account: String) -> Bool {
        var q = query(account)
        q[kSecReturnAttributes as String] = true
        return SecItemCopyMatching(q as CFDictionary, nil) == errSecSuccess
    }

    static func read(_ account: String) -> String? {
        var q = query(account)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }

    static func delete(_ account: String) {
        SecItemDelete(query(account) as CFDictionary)
    }
}

/// ssh's askpass helper is Tunnels itself, started by ssh with
/// TUNNELS_ASKPASS_ACCOUNT set. It answers only a password prompt, only
/// for ssh started by this same Tunnels, and only with that host's item.
enum Askpass {
    static func run(account: String) -> Int32 {
        let prompt = CommandLine.arguments.dropFirst().joined(separator: " ")
        guard SSHCommandBuilder.isPasswordPrompt(prompt), startedByOurSSH(),
              let password = TerminalKeychain.read(account) else { return 1 }
        FileHandle.standardOutput.write(Data((password + "\n").utf8))
        return 0
    }

    /// The parent is /usr/bin/ssh, and its parent is this same program.
    private static func startedByOurSSH() -> Bool {
        let ssh = getppid()
        guard path(of: ssh) == SSHCommandBuilder.systemSSH, let app = parent(of: ssh),
              let mine = Bundle.main.executablePath else { return false }
        return path(of: app).map { URL(fileURLWithPath: $0).resolvingSymlinksInPath().path }
            == URL(fileURLWithPath: mine).resolvingSymlinksInPath().path
    }

    private static func path(of pid: pid_t) -> String? {
        var buf = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        guard proc_pidpath(pid, &buf, UInt32(buf.count)) > 0 else { return nil }
        return String(cString: buf)
    }

    private static func parent(of pid: pid_t) -> pid_t? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        return pid_t(info.pbi_ppid)
    }
}

/// The saved hosts, identities and keys, and the host being edited.
@MainActor
final class HostsModel: ObservableObject {
    static let shared = HostsModel()

    enum Page: String, CaseIterable, Identifiable {
        case hosts = "Hosts", keychain = "Keychain", snippets = "Snippets", knownHosts = "Known hosts"
        var id: String { rawValue }
    }

    @Published private(set) var hosts: [SavedHost] = SavedHostStore().load()
    @Published private(set) var identities: [SavedIdentity] = SavedIdentityStore().load()
    @Published private(set) var keys: [SSHKeyFile] = SSHKeys.list()
    @Published var page: Page = .hosts
    /// The host in the editor panel (a copy until saved).
    @Published var draft: SavedHost?
    @Published var draftIsNew = false
    /// Typed in the editor; goes to the Keychain on save and is then cleared.
    @Published var draftPassword = ""
    @Published var keySetup: SavedHost?

    private init() {}

    func reload() {
        hosts = SavedHostStore().load()
        identities = SavedIdentityStore().load()
        keys = SSHKeys.list()
    }

    func reloadKeys() { keys = SSHKeys.list() }

    func host(_ id: UUID) -> SavedHost? { hosts.first { $0.id == id } }

    /// Groups in use, for the Group menu.
    var groups: [String] {
        var seen = Set<String>()
        let all = hosts.compactMap(\.group) + AppModel.shared.tunnels.compactMap(\.group)
        return all.filter { seen.insert($0.lowercased()).inserted }.sorted()
    }

    func newHost(from quick: QuickHost? = nil) {
        let key = keys.first(where: { !$0.isSecurityKey })?.path ?? ""
        draft = SavedHost(host: quick?.host ?? "", port: quick?.port ?? 22, user: quick?.user ?? NSUserName(), identity: key)
        draftIsNew = true
        draftPassword = ""
    }

    func edit(_ h: SavedHost) {
        draft = h
        draftIsNew = false
        draftPassword = ""
    }

    func duplicate(_ h: SavedHost) {
        var c = h
        c.id = UUID()
        c.label = h.name + " copy"
        if h.identityID == nil { c.auth = h.auth == .password ? .key : h.auth }
        draft = c
        draftIsNew = true
        draftPassword = ""
    }

    func cancel() {
        draft = nil
        draftPassword = ""
    }

    /// Whether `h`'s password (its own or its identity's) is in the Keychain.
    func hasPassword(_ h: SavedHost) -> Bool { TerminalKeychain.has(h.resolved(identities).keychainAccount) }

    /// Saves the draft; returns a problem in words instead when it can't.
    func saveDraft() -> String? {
        guard var h = draft else { return nil }
        h.host = h.host.trimmingCharacters(in: .whitespaces)
        h.user = h.user.trimmingCharacters(in: .whitespaces)
        h.tags = h.tags.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let r = h.resolved(identities)
        if let p = r.problem { return p }
        if r.auth == .password {
            if !draftPassword.isEmpty {
                guard TerminalKeychain.save(draftPassword, account: r.keychainAccount) else {
                    return "The password couldn't be saved in your Keychain."
                }
            } else if !TerminalKeychain.has(r.keychainAccount) {
                return "Type the password. It is kept in your Mac's Keychain, never in a file."
            }
        } else if h.identityID == nil && TerminalKeychain.has(h.id.uuidString) {
            // Switched away from a password: don't keep it around.
            TerminalKeychain.delete(h.id.uuidString)
        }
        do { try SavedHostStore().upsert(h) } catch { return "Couldn't save hosts.json: \(error.localizedDescription)" }
        draftPassword = ""
        draft = nil
        reload()
        return nil
    }

    func delete(_ h: SavedHost) {
        try? SavedHostStore().remove(h.id)
        if h.identityID == nil { TerminalKeychain.delete(h.id.uuidString) }
        if draft?.id == h.id { draft = nil }
        reload()
    }

    /// Uses a key instead of the password from now on (after key setup).
    func switchToKey(_ h: SavedHost, key: String, forgetPassword: Bool) {
        var c = host(h.id) ?? h
        let account = c.resolved(identities).keychainAccount
        if c.identityID != nil { c.user = c.resolved(identities).user }
        c.identityID = nil
        c.auth = .key
        c.identity = key
        try? SavedHostStore().upsert(c)
        if forgetPassword && account == h.id.uuidString { TerminalKeychain.delete(account) }
        reload()
    }

    // MARK: Identities

    func saveIdentity(_ i: SavedIdentity, password: String?) {
        var list = identities
        if let n = list.firstIndex(where: { $0.id == i.id }) { list[n] = i } else { list.append(i) }
        try? SavedIdentityStore().save(list)
        if i.auth == .password, let p = password, !p.isEmpty { TerminalKeychain.save(p, account: i.id.uuidString) }
        if i.auth != .password { TerminalKeychain.delete(i.id.uuidString) }
        reload()
    }

    func deleteIdentity(_ i: SavedIdentity) {
        // Hosts using it keep its login as their own.
        for var h in hosts where h.identityID == i.id {
            h = h.resolved(identities)
            h.identityID = nil
            if h.auth == .password, let p = TerminalKeychain.read(i.id.uuidString) { TerminalKeychain.save(p, account: h.id.uuidString) }
            try? SavedHostStore().upsert(h)
        }
        try? SavedIdentityStore().save(identities.filter { $0.id != i.id })
        TerminalKeychain.delete(i.id.uuidString)
        reload()
    }

    func hostsUsing(_ i: SavedIdentity) -> Int { hosts.filter { $0.identityID == i.id }.count }

    func uses(of key: SSHKeyFile) -> [SSHKeys.Use] {
        SSHKeys.uses(of: key.path, tunnels: AppModel.shared.tunnels, hosts: hosts, identities: identities)
    }
}

// MARK: - The editor panel

struct HostEditorPanel: View {
    @ObservedObject var model = HostsModel.shared
    @Binding var host: SavedHost
    var onConnect: (SavedHost) -> Void

    @State private var pasted = ""
    @State private var problem: String?
    @State private var agentKeys: [AgentKey] = []
    @State private var agentError: String?
    @State private var detail: Detail?
    @State private var tagsText = ""

    enum Detail: String, Identifiable {
        case jumps, proxy, forwarding, snippet, sessions, environment, look, advanced
        var id: String { rawValue }
    }

    private var resolved: SavedHost { host.resolved(model.identities) }
    private var usesIdentity: Bool { host.identityID != nil && resolved.identityID != nil }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(model.draftIsNew ? "New host" : "Edit \(host.name)").font(.headline)
                Spacer()
                Button("Esc") { model.cancel() }
                    .keyboardShortcut(.cancelAction)
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)
            }
            .padding(14)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    address
                    general
                    login
                    options
                }
                .padding(14)
            }
            Divider()
            footer
        }
        .frame(minWidth: 380, idealWidth: 420)
        .onAppear { tagsText = host.tags.joined(separator: ", ") }
        .onChange(of: host.id) { _, _ in tagsText = host.tags.joined(separator: ", ") }
        .sheet(item: $detail) { d in DetailSheet(detail: d, host: $host) }
    }

    // MARK: Sections

    private var address: some View {
        VStack(alignment: .leading, spacing: 6) {
            SectionLabel("Address")
            HStack(spacing: 6) {
                TextField("db.example.net or 10.0.0.5", text: $host.host)
                    .textFieldStyle(.roundedBorder)
                TextField("22", value: $host.port, format: .number.grouping(.never))
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 64)
            }
            HStack(spacing: 6) {
                TextField("Or paste an ssh command: ssh -J bastion deploy@db -p 2222", text: $pasted)
                    .textFieldStyle(.roundedBorder)
                    .font(.caption)
                    .onSubmit(applyPasted)
                if !pasted.isEmpty { Button("Fill in", action: applyPasted) }
            }
        }
    }

    private func applyPasted() {
        guard let p = SavedHost.from(command: pasted) else { problem = "That doesn't look like an ssh command."; return }
        host.host = p.host
        host.port = p.port
        if !p.user.isEmpty { host.user = p.user }
        if !p.jumps.isEmpty { host.jumps = p.jumps; host.proxy = nil }
        if !p.identity.isEmpty { host.identity = p.identity; host.auth = p.auth }
        if let a = p.agent { host.agent = a; host.auth = .agent }
        if host.label.isEmpty { host.label = p.host.split(separator: ".").first.map(String.init) ?? "" }
        pasted = ""
        problem = nil
    }

    private var general: some View {
        VStack(alignment: .leading, spacing: 6) {
            SectionLabel("General")
            TextField("Label", text: $host.label).textFieldStyle(.roundedBorder)
            HStack(spacing: 6) {
                TextField("Group", text: Binding(get: { host.group ?? "" }, set: { host.group = $0.isEmpty ? nil : $0 }))
                    .textFieldStyle(.roundedBorder)
                    .overlay(alignment: .trailing) {
                        if !model.groups.isEmpty {
                            Menu {
                                ForEach(model.groups, id: \.self) { g in Button(g) { host.group = g } }
                            } label: { Image(systemName: "chevron.down") }
                            .menuStyle(.borderlessButton)
                            .menuIndicator(.hidden)
                            .frame(width: 22)
                            .padding(.trailing, 4)
                        }
                    }
                TextField("Tags, comma separated", text: $tagsText)
                    .textFieldStyle(.roundedBorder)
                    .onChange(of: tagsText) { _, t in host.tags = t.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) } }
            }
        }
    }

    private var login: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionLabel("Log in as")
            HStack(spacing: 6) {
                TextField("user", text: usesIdentity ? .constant(resolved.user) : $host.user)
                    .textFieldStyle(.roundedBorder)
                    .disabled(usesIdentity)
                Menu {
                    Button("None: set it here") { host.identityID = nil }
                    if !model.identities.isEmpty { Divider() }
                    ForEach(model.identities) { i in
                        Button("\(i.name) · \(i.summary)") { host.identityID = i.id }
                    }
                    Divider()
                    Button("Save this login as an identity…") { saveAsIdentity() }
                        .disabled(usesIdentity || host.user.isEmpty)
                } label: {
                    Text("Identity: " + (usesIdentity ? model.identities.first { $0.id == host.identityID }?.name ?? "None" : "None"))
                }
                .fixedSize()
            }
            if usesIdentity {
                Text("Uses the \(model.identities.first { $0.id == host.identityID }?.name ?? "") identity: \(resolved.user), \(resolved.auth.title.lowercased()). Change it in Keychain.")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                Picker("", selection: $host.auth) {
                    ForEach(SavedHost.Auth.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                authFields
            }
        }
    }

    @ViewBuilder private var authFields: some View {
        switch host.auth {
        case .key, .securityKey:
            let shown = model.keys.filter { host.auth == .securityKey ? $0.isSecurityKey : !$0.isSecurityKey }
            HStack(spacing: 6) {
                Picker("Key", selection: $host.identity) {
                    if host.identity.isEmpty { Text("Choose a key").tag("") }
                    ForEach(shown) { k in Text("\(k.name) · \(k.shortType)").tag(k.path) }
                    if !host.identity.isEmpty, !shown.contains(where: { $0.path == host.identity }) {
                        Text((host.identity as NSString).lastPathComponent).tag(host.identity)
                    }
                }
                Button("Choose file…", action: chooseKeyFile)
            }
            if host.auth == .securityKey {
                Note("ssh asks you to touch the key at each login.", icon: "hand.tap")
            }
        case .password:
            HStack(spacing: 6) {
                SecureField(model.hasPassword(host) ? "••••••••••  (saved, type to replace)" : "Password", text: $model.draftPassword)
                    .textFieldStyle(.roundedBorder)
                Label("In your Mac's Keychain", systemImage: "key.fill")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize()
            }
            VStack(alignment: .leading, spacing: 6) {
                Text("Passwords can get you banned after a few typos. Switch to a key: one login, then never a password again. Each password login gets one try and counts toward 3 logins in 10 minutes.")
                    .font(.caption)
                Button("Set up a key") {
                    if let saved = model.host(host.id) { model.keySetup = saved }
                    else { problem = "Save the host first, then set up a key." }
                }
                .controlSize(.small)
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
        case .agent:
            let presets = AgentPreset.available()
            Picker("Agent", selection: Binding(get: { host.agent?.socket ?? presets.first?.socket ?? "" },
                                                set: { s in host.agent = AgentKey(socket: s, publicKey: host.agent?.publicKey ?? ""); Task { await loadAgent() } })) {
                ForEach(presets, id: \.socket) { p in Text(p.name).tag(p.socket) }
                if let s = host.agent?.socket, !presets.contains(where: { $0.socket == s }) { Text(s).tag(s) }
            }
            HStack(spacing: 6) {
                Picker("Key", selection: Binding(get: { host.agent?.publicKey ?? "" },
                                                 set: { k in host.agent = AgentKey(socket: host.agent?.socket ?? presets.first?.socket ?? "", publicKey: k) })) {
                    if (host.agent?.publicKey ?? "").isEmpty { Text("Choose a key").tag("") }
                    ForEach(agentKeys, id: \.publicKey) { k in Text(k.label).tag(k.publicKey) }
                }
                Button { Task { await loadAgent() } } label: { Image(systemName: "arrow.clockwise") }
                    .buttonStyle(.borderless)
            }
            .task { await loadAgent() }
            if let e = agentError { Note(e, icon: "exclamationmark.triangle") }
        }
    }

    private func loadAgent() async {
        let socket = host.agent?.socket ?? AgentPreset.available().first?.socket ?? ""
        guard !socket.isEmpty else { agentError = "No 1Password, Secretive or yubikey-agent socket found."; return }
        let r = await Task.detached { AgentList.keys(socket: socket) }.value
        switch r {
        case .success(let k):
            agentKeys = k.map { AgentKey(socket: socket, publicKey: $0.publicKey) }
            agentError = nil
            if (host.agent?.publicKey ?? "").isEmpty, k.count == 1 { host.agent = AgentKey(socket: socket, publicKey: k[0].publicKey) }
        case .failure(let f):
            agentKeys = []
            agentError = f.description
        }
    }

    private func chooseKeyFile() {
        let p = NSOpenPanel()
        p.directoryURL = URL(fileURLWithPath: SSHKeys.directory)
        p.showsHiddenFiles = true
        p.message = "Choose the private key (not the .pub file)"
        if p.runModal() == .OK, let u = p.url {
            host.identity = u.path.hasSuffix(".pub") ? String(u.path.dropLast(4)) : u.path
        }
    }

    private func saveAsIdentity() {
        let alert = NSAlert()
        alert.messageText = "Name this identity"
        alert.informativeText = "Hosts that use it share \(host.user)'s login. Change it once and they all follow."
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 240, height: 24))
        field.placeholderString = "Work"
        alert.accessoryView = field
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let name = field.stringValue.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return }
        let i = SavedIdentity(name: name, user: host.user, auth: host.auth, identity: host.identity, agent: host.agent)
        // A saved password moves to the identity.
        let pw = model.draftPassword.isEmpty ? TerminalKeychain.read(host.id.uuidString) : model.draftPassword
        model.saveIdentity(i, password: host.auth == .password ? pw : nil)
        host.identityID = i.id
        model.draftPassword = ""
    }

    private var options: some View {
        VStack(alignment: .leading, spacing: 0) {
            OptionRow(label: "Jump hosts", value: host.jumps.isEmpty ? "None" : host.jumps.map(\.host).joined(separator: " → "),
                      set: !host.jumps.isEmpty) { detail = .jumps }
            OptionRow(label: "Proxy", value: host.proxy?.summary ?? "None", set: host.proxy != nil) { detail = .proxy }
            OptionRow(label: "Agent forwarding", value: host.agentForwarding ? "On · the server can use your keys while you're in" : "Off",
                      set: host.agentForwarding, warn: host.agentForwarding) { detail = .forwarding }
            OptionRow(label: "Startup snippet", value: TerminalModel.shared.snippets.first { $0.id == host.startupSnippet }?.command ?? "None",
                      set: host.startupSnippet != nil) { detail = .snippet }
            OptionRow(label: "Sessions", value: host.reattachMode == .off ? "Plain shell" : "\(host.reattach) \"\(Reattach.sessionName)\"",
                      set: host.reattachMode != .off) { detail = .sessions }
            OptionRow(label: "Environment", value: host.environment.isEmpty ? "None" : host.environment.map(\.name).joined(separator: ", "),
                      set: !host.environment.isEmpty) { detail = .environment }
            OptionRow(label: "Theme and font", value: "\(host.theme ?? "Same as Terminal") · \(host.fontSize.map { "\(Int($0)) pt" } ?? "default size")",
                      set: host.theme != nil || host.font != nil || host.fontSize != nil) { detail = .look }
            OptionRow(label: "Keep alive · Backspace · Charset",
                      value: "\(host.keepAlive) s · \(host.backspace == .delete ? "Default" : "^H") · \(host.charset)",
                      set: false) { detail = .advanced }
        }
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let p = problem ?? resolved.problem.flatMap({ host.host.isEmpty ? nil : $0 }) {
                Label(p, systemImage: "exclamationmark.circle").font(.caption).foregroundStyle(.red)
            }
            HStack {
                Label("Checks the server's identity first", systemImage: "checkmark.shield")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Save") { save(connect: false) }
                Button("Save and connect") { save(connect: true) }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(14)
    }

    private func save(connect: Bool) {
        let h = host
        if let p = model.saveDraft() { problem = p; return }
        problem = nil
        if connect, let saved = model.host(h.id) { onConnect(saved) }
    }
}

private struct SectionLabel: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text.uppercased()).font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
    }
}

private struct Note: View {
    let text: String
    let icon: String
    init(_ text: String, icon: String) { self.text = text; self.icon = icon }
    var body: some View { Label(text, systemImage: icon).font(.caption).foregroundStyle(.secondary) }
}

private struct OptionRow: View {
    let label: String
    let value: String
    var set: Bool
    var warn = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack {
                Text(label)
                Spacer()
                if warn { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange).accessibilityLabel("Warning") }
                Text(value).foregroundStyle(set ? .primary : .secondary).lineLimit(1).truncationMode(.middle)
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .overlay(alignment: .bottom) { Divider().padding(.leading, 10) }
    }
}

/// One option's sheet.
private struct DetailSheet: View {
    let detail: HostEditorPanel.Detail
    @Binding var host: SavedHost
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var terminal = TerminalModel.shared
    @ObservedObject private var hosts = HostsModel.shared

    @State private var proxyKind = 0
    @State private var proxyHost = ""
    @State private var proxyPort = 1080
    @State private var proxyCommand = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            content
            HStack { Spacer(); Button("Done") { commit(); dismiss() }.keyboardShortcut(.defaultAction) }
        }
        .padding(18)
        .frame(width: 460)
        .onAppear(perform: load)
    }

    @ViewBuilder private var content: some View {
        switch detail {
        case .jumps:
            Text("Jump hosts").font(.headline)
            Text("From this Mac on, in order. Each one is a login of its own, with its own key, and counts toward its own limit.")
                .font(.caption).foregroundStyle(.secondary)
            ForEach(host.jumps.indices, id: \.self) { i in
                HStack(spacing: 6) {
                    TextField("user", text: $host.jumps[i].user).frame(width: 80)
                    Text("@")
                    TextField("bastion.example.net", text: $host.jumps[i].host)
                    TextField("22", value: $host.jumps[i].port, format: .number.grouping(.never)).frame(width: 50)
                    Picker("", selection: $host.jumps[i].keyPath) {
                        if host.jumps[i].keyPath.isEmpty { Text("Key").tag("") }
                        ForEach(hosts.keys.filter { !$0.isSecurityKey }) { k in Text(k.name).tag(k.path) }
                    }
                    .labelsHidden().frame(width: 120)
                    Button { host.jumps.remove(at: i) } label: { Image(systemName: "minus.circle") }.buttonStyle(.borderless)
                }
                .textFieldStyle(.roundedBorder)
            }
            Button("Add a jump host") {
                host.jumps.append(JumpHost(host: "", user: host.user, keyPath: hosts.keys.first?.path ?? ""))
                host.proxy = nil
            }
        case .proxy:
            Text("Proxy").font(.headline)
            Picker("", selection: $proxyKind) {
                Text("None").tag(0); Text("SOCKS5").tag(1); Text("HTTP").tag(2); Text("Command").tag(3)
            }
            .pickerStyle(.segmented).labelsHidden()
            if proxyKind == 1 || proxyKind == 2 {
                HStack {
                    TextField("127.0.0.1", text: $proxyHost)
                    TextField("1080", value: $proxyPort, format: .number.grouping(.never)).frame(width: 70)
                }
                .textFieldStyle(.roundedBorder)
            } else if proxyKind == 3 {
                TextField("cloudflared access ssh --hostname %h", text: $proxyCommand).textFieldStyle(.roundedBorder)
                Text("%h is the server and %p its port.").font(.caption).foregroundStyle(.secondary)
            }
            if !host.jumps.isEmpty && proxyKind != 0 {
                Text("Choosing a proxy removes the jump hosts.").font(.caption).foregroundStyle(.orange)
            }
        case .forwarding:
            Text("Agent forwarding").font(.headline)
            Toggle("Forward my ssh agent to this server", isOn: $host.agentForwarding)
            Label("While you're connected, anyone with root on this server can use your keys to log in elsewhere as you. Turn it on only for servers you trust, and prefer a jump host when you can.",
                  systemImage: "exclamationmark.triangle")
                .font(.caption).foregroundStyle(.orange)
        case .snippet:
            Text("Startup snippet").font(.headline)
            Text("Typed once the shell is up. A snippet that asks first still asks.").font(.caption).foregroundStyle(.secondary)
            Picker("Snippet", selection: $host.startupSnippet) {
                Text("None").tag(UUID?.none)
                ForEach(terminal.snippets) { s in Text("\(s.name) · \(s.command)").tag(UUID?.some(s.id)) }
            }
        case .sessions:
            Text("Sessions").font(.headline)
            Picker("", selection: $host.reattach) {
                ForEach(Reattach.allCases, id: \.self) { Text($0.title).tag($0.rawValue) }
            }
            .pickerStyle(.radioGroup).labelsHidden()
            Text("With tmux or zellij, each tab joins the session \"\(Reattach.sessionName)\" on the server, so a closed tab or lost Wi-Fi loses nothing.")
                .font(.caption).foregroundStyle(.secondary)
        case .environment:
            Text("Environment").font(.headline)
            Text("Sent with ssh's SetEnv. The server only takes names its sshd allows (AcceptEnv), often LANG and LC_*.")
                .font(.caption).foregroundStyle(.secondary)
            ForEach(host.environment.indices, id: \.self) { i in
                HStack {
                    TextField("NAME", text: $host.environment[i].name).frame(width: 140)
                    TextField("value", text: $host.environment[i].value)
                    Button { host.environment.remove(at: i) } label: { Image(systemName: "minus.circle") }.buttonStyle(.borderless)
                }
                .textFieldStyle(.roundedBorder)
            }
            Button("Add a variable") { host.environment.append(.init(name: "", value: "")) }
        case .look:
            Text("Theme and font").font(.headline)
            Picker("Theme", selection: $host.theme) {
                Text("Same as Terminal").tag(String?.none)
                ForEach(TerminalTheme.all, id: \.name) { t in Text(t.name).tag(String?.some(t.name)) }
            }
            Picker("Font", selection: $host.font) {
                Text("Same as Terminal").tag(String?.none)
                ForEach(terminal.monospacedFonts, id: \.self) { f in Text(f).tag(String?.some(f)) }
            }
            Stepper(value: Binding(get: { host.fontSize ?? terminal.fontSize }, set: { host.fontSize = $0 }),
                    in: TerminalFont.sizes, step: 1) {
                Text("Size: \(Int(host.fontSize ?? terminal.fontSize)) pt" + (host.fontSize == nil ? " (Terminal's)" : ""))
            }
            Text("Tip: a red theme for production servers makes them hard to mistake.").font(.caption).foregroundStyle(.secondary)
        case .advanced:
            Text("Keep alive · Backspace · Charset").font(.headline)
            Stepper(value: $host.keepAlive, in: 5...600, step: 5) { Text("Keep alive every \(host.keepAlive) s") }
            Picker("Backspace sends", selection: $host.backspace) {
                ForEach(SavedHost.Backspace.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            Picker("Charset", selection: $host.charset) {
                ForEach(["UTF-8", "ISO-8859-1", "ISO-8859-15"], id: \.self) { Text($0).tag($0) }
            }
            Text("Charset sets LANG and LC_CTYPE for the session.").font(.caption).foregroundStyle(.secondary)
        }
    }

    private func load() {
        switch host.proxy {
        case .socks5(let h, let p)?: proxyKind = 1; proxyHost = h; proxyPort = p
        case .http(let h, let p)?: proxyKind = 2; proxyHost = h; proxyPort = p
        case .command(let c)?: proxyKind = 3; proxyCommand = c
        case nil: proxyKind = 0
        }
    }

    private func commit() {
        guard detail == .proxy else {
            host.environment.removeAll { $0.name.trimmingCharacters(in: .whitespaces).isEmpty }
            host.jumps.removeAll { $0.host.trimmingCharacters(in: .whitespaces).isEmpty }
            return
        }
        switch proxyKind {
        case 1: host.proxy = .socks5(host: proxyHost.isEmpty ? "127.0.0.1" : proxyHost, port: proxyPort)
        case 2: host.proxy = .http(host: proxyHost.isEmpty ? "127.0.0.1" : proxyHost, port: proxyPort)
        case 3: host.proxy = .command(proxyCommand)
        default: host.proxy = nil
        }
        if host.proxy != nil { host.jumps = [] }
    }
}
