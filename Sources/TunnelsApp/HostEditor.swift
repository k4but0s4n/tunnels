import AppKit
import Darwin
import Security
import SwiftUI
import TunnelsCore

// The host editor ("Hosts with every option" mockup): a panel on the right
// of the Terminal page with the address, how to log in, and the session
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
        let alone = ProcessInfo.processInfo.environment[PasswordLogin.variable] != nil
        guard startedByOurSSH() else { return 1 }
        if alone { return give(prompt, account) }
        guard SSHCommandBuilder.isPasswordPrompt(prompt), let password = TerminalKeychain.read(account) else { return 1 }
        FileHandle.standardOutput.write(Data((password + "\n").utf8))
        return 0
    }

    /// Nobody watches this login (see `PasswordLogin`): what happens goes to
    /// ssh's output, for the supervisor. Without an answer ssh would send an
    /// empty password, a login that fails: it is ended instead.
    private static func give(_ prompt: String, _ account: String) -> Int32 {
        func say(_ s: String) { FileHandle.standardError.write(Data((s + "\n").utf8)) }
        guard PasswordLogin.isPrompt(prompt) else { say(PasswordLogin.another); kill(getppid(), SIGTERM); return 1 }
        say(PasswordLogin.reading)
        let ssh = getppid()
        guard let password = TerminalKeychain.read(account), !password.isEmpty else { if getppid() == ssh { kill(ssh, SIGTERM) }; return 1 }
        // It took so long that ssh is gone.
        guard getppid() == ssh else { return 1 }
        say(PasswordLogin.given)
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

    @Published private(set) var hosts: [SavedHost] = SavedHostStore().load() {
        didSet { if hosts != oldValue { ServerChats.shared.sweep(hosts) } }
    }
    @Published private(set) var identities: [SavedIdentity] = SavedIdentityStore().load()
    @Published private(set) var keys: [SSHKeyFile] = SSHKeys.list()
    /// The host in the editor panel (a copy until saved).
    @Published var draft: SavedHost?
    @Published var draftIsNew = false
    /// The host list entry the settings were opened from, for Connect.
    @Published var draftSource: HostList.Host?
    /// Typed in the editor; goes to the Keychain on save and is then cleared.
    @Published var draftPassword = ""
    @Published var keySetup: SavedHost?
    /// Hosts put away with "Hide", by their id in the host list.
    @Published private(set) var hidden = Set(UserDefaults.standard.stringArray(forKey: "hiddenHosts") ?? [])
    /// Hosts that aren't saved in Tunnels (a tunnel's server, one in
    /// ~/.ssh/config) and were deleted from the Terminal page, by their id
    /// in the host list. The tunnel and the file stay as they are.
    @Published private(set) var deleted = Set(UserDefaults.standard.stringArray(forKey: "deletedHosts") ?? [])
    /// Groups folded shut on the Terminal page, lowercased.
    @Published private(set) var folded = Set(UserDefaults.standard.stringArray(forKey: "foldedHostGroups") ?? [])

    /// The Terminal page's filter, until you quit.
    @Published var filter = HostFilter()
    /// Hosts picked together on the Terminal page, by id: none or several.
    @Published var selection: Set<String> = []

    private init() {
        // A key made in Terminal meanwhile is there when the person comes back.
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { HostsModel.shared.reloadKeys() }
        }
    }

    func setHidden(_ hide: Bool, _ host: HostList.Host) {
        if hide { hidden.insert(host.id) } else { hidden.remove(host.id) }
        UserDefaults.standard.set(hidden.sorted(), forKey: "hiddenHosts")
    }

    func toggleFolded(_ group: String) {
        let g = group.lowercased()
        if !folded.insert(g).inserted { folded.remove(g) }
        UserDefaults.standard.set(folded.sorted(), forKey: "foldedHostGroups")
    }

    func reload() {
        hosts = SavedHostStore().load()
        identities = SavedIdentityStore().load()
        keys = SSHKeys.list()
    }

    func reloadKeys() {
        let now = SSHKeys.list()
        if now != keys { keys = now }
    }

    func host(_ id: UUID) -> SavedHost? { hosts.first { $0.id == id } }

    /// Groups in use, for the Group menu.
    var groups: [String] {
        var seen = Set<String>()
        let all = hosts.compactMap(\.group) + AppModel.shared.tunnels.compactMap(\.group)
        return all.filter { seen.insert($0.lowercased()).inserted }.sorted()
    }

    /// Tags in use, for the Tags menu.
    var tags: [String] {
        var seen = Set<String>()
        return hosts.flatMap(\.tags).filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }.sorted { $0.lowercased() < $1.lowercased() }
    }

    func group(of h: HostList.Host) -> String? { h.saved != nil ? h.saved?.group : Tunnel.cleanGroup(h.server.group) }

    func setGroup(_ group: String?, for list: [HostList.Host]) {
        change(list.filter { self.group(of: $0) != Tunnel.cleanGroup(group) }) { $0.group = Tunnel.cleanGroup(group) }
    }

    func setTag(_ tag: String, _ on: Bool, for list: [HostList.Host]) {
        change(list.filter { $0.has(tag: tag) != on }) { h in
            if on { h.tags.append(tag) } else { h.tags.removeAll { $0.lowercased() == tag.lowercased() } }
        }
    }

    /// Changes hosts without opening their settings. One from a tunnel or
    /// ~/.ssh/config is saved in Tunnels by it, and stays picked and hidden
    /// under its new id. It never connects.
    private func change(_ list: [HostList.Host], _ edit: (inout SavedHost) -> Void) {
        guard !list.isEmpty else { return }
        for h in list {
            // As it is in the file: the list has its identity's login filled in.
            var s = h.saved.flatMap { host($0.id) } ?? h.editable
            edit(&s)
            do { try SavedHostStore().upsert(s) } catch {
                AppModel.shared.showToast("Couldn't save hosts.json: \(error.localizedDescription)")
                break
            }
            if h.saved == nil {
                let id = HostList.Host.savedID(s.id)
                if selection.remove(h.id) != nil { selection.insert(id) }
                if hidden.contains(h.id) { setHidden(false, h); hidden.insert(id); UserDefaults.standard.set(hidden.sorted(), forKey: "hiddenHosts") }
                if MainNav.shared.host == h.id { MainNav.shared.host = id }
                TerminalModel.shared.saved(h, as: s)
            } else {
                TerminalModel.shared.relabel(s)
            }
        }
        reload()
    }

    /// The key a new host starts with.
    var firstKey: String { keys.first { !$0.isSecurityKey }?.path ?? "" }

    func newHost(from quick: QuickHost? = nil) {
        newHost(filled: SavedHost(host: quick?.host ?? "", port: quick?.port ?? 22, user: quick?.user ?? NSUserName(), identity: firstKey))
    }

    /// A new host with what is already known of it, to check and save.
    func newHost(filled h: SavedHost) {
        draftSource = nil
        draft = h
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
        // The copy is a host of its own, not the one from ~/.ssh/config.
        c.configAlias = nil
        if h.identityID == nil { c.auth = h.auth == .password ? .key : h.auth }
        draftSource = nil
        draft = c
        draftIsNew = true
        draftPassword = ""
    }

    func cancel() {
        draft = nil
        draftSource = nil
        draftPassword = ""
    }

    /// The settings panel shows `hostID` and nothing in it was changed: it
    /// can close by itself once that host connects.
    func closeIfUnchanged(for hostID: String) {
        guard let d = draft, draftSource?.id == hostID, draftPassword.isEmpty else { return }
        // A saved host closes only if its settings weren't touched. A host
        // from a tunnel or ~/.ssh/config isn't saved yet: there is nothing
        // of it to keep.
        let unchanged = draftIsNew || host(d.id) == d
        if unchanged { cancel() }
    }

    /// Whether `h`'s password (its own or its identity's) is in the Keychain.
    func hasPassword(_ h: SavedHost) -> Bool { TerminalKeychain.has(h.resolved(identities).keychainAccount) }

    /// Saves the draft; returns a problem in words instead when it can't.
    func saveDraft() -> String? {
        guard var h = draft else { return nil }
        if let p = store(&h, password: draftPassword) { return p }
        let source = draftSource
        draftPassword = ""
        draft = nil
        draftSource = nil
        reload()
        if let source, source.saved == nil {
            if hidden.contains(source.id) { setHidden(false, source) }
            TerminalModel.shared.saved(source, as: h.resolved(identities))
        }
        MainNav.shared.host = HostList.Host.savedID(h.id)
        return nil
    }

    /// Checks a host and writes it to hosts.json, and its password to the
    /// Keychain; returns a problem in words instead when it can't. It never
    /// connects.
    private func store(_ h: inout SavedHost, password: String) -> String? {
        h.host = h.host.trimmingCharacters(in: .whitespaces)
        h.user = h.user.trimmingCharacters(in: .whitespaces)
        h.tags = h.tags.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let r = h.resolved(identities)
        if let p = r.problem { return p }
        if r.auth == .password {
            if !password.isEmpty {
                guard TerminalKeychain.save(password, account: r.keychainAccount) else {
                    return "The password couldn't be saved in your Keychain."
                }
                MonitorModel.shared.passwordSaved(r.keychainAccount)
            } else if !TerminalKeychain.has(r.keychainAccount) {
                return "Type the password. It is kept in your Mac's Keychain, never in a file."
            }
        } else if h.identityID == nil && TerminalKeychain.has(h.id.uuidString) {
            // Switched away from a password: don't keep it around.
            TerminalKeychain.delete(h.id.uuidString)
        }
        do { try SavedHostStore().upsert(h) } catch { return "Couldn't save hosts.json: \(error.localizedDescription)" }
        return nil
    }

    /// A new host from the Servers page.
    func add(_ host: SavedHost, password: String) -> String? {
        var h = host
        if let p = store(&h, password: password) { return p }
        reload()
        return nil
    }

    /// The sheet on the Servers page: a new server, or one to change.
    @Published var serverSheet: AddServerSheet.Start?
    func editInServers(_ h: HostList.Host) { serverSheet = .init(old: h) }

    /// A host that was changed on the Servers page. One from a tunnel or
    /// ~/.ssh/config is saved in Tunnels by it.
    func change(_ source: HostList.Host, to new: SavedHost, password: String) -> String? {
        var h = new
        if let p = store(&h, password: password) { return p }
        // The Terminal page's settings of the same host would be old now.
        if draft?.id == h.id || draftSource?.id == source.id { cancel() }
        reload()
        if source.saved == nil {
            if hidden.contains(source.id) { setHidden(false, source) }
            TerminalModel.shared.saved(source, as: h.resolved(identities))
        }
        LoginTroubles.shared.clear(ServerKey(host: source.server.host, port: source.server.port))
        HealthModel.shared.refreshAll()
        return nil
    }

    /// From the Servers page: all hosts that are this one row there.
    /// `machine`: the Proxmox machine whose SSH login it is.
    func askToDelete(server h: HostList.Host, machine: String? = nil) { askToDelete(TerminalModel.shared.hostList().sameServer(h), machine: machine) }

    /// Asks, then deletes hosts from the Terminal page and from Servers,
    /// wherever they came from. It never connects, and sessions that are open
    /// stay open.
    func askToDelete(_ list: [HostList.Host], machine: String? = nil) {
        guard !list.isEmpty else { return }
        let ids = Set(list.map(\.id)), others = others(list)
        let words = Wording.deleteHosts(list, open: TerminalModel.shared.tabs.filter { ids.contains($0.host.id) && $0.isLive }.count,
                                        inServers: goes(list), monitored: list.contains(where: MonitorModel.shared.has), machine: machine, others: others)
        let alert = NSAlert()
        alert.messageText = words.title
        alert.informativeText = words.body
        alert.addButton(withTitle: others.isEmpty ? "Delete" : Wording.deleteThis).hasDestructiveAction = true
        if !others.isEmpty { alert.addButton(withTitle: Wording.deleteAll(others.count + 1)).hasDestructiveAction = true }
        alert.addButton(withTitle: "Cancel")
        switch alert.runModal() {
        case .alertFirstButtonReturn: delete(list)
        case .alertSecondButtonReturn where !others.isEmpty: delete(list + others)
        default: return
        }
    }

    private func isInServers(_ h: HostList.Host) -> Bool { HealthModel.shared.servers.contains { $0.key == ServerKey(host: h.server.host, port: h.server.port) } }

    /// The Servers page shows one of them, and nothing else keeps it there.
    private func goes(_ list: [HostList.Host]) -> Bool {
        let ids = Set(list.map(\.id)), all = TerminalModel.shared.hostList()
        return list.contains { h in isInServers(h) && all.sameServer(h).allSatisfy { ids.contains($0.id) } }
    }

    /// For the question about one host: the others that go to its server.
    private func others(_ list: [HostList.Host]) -> [HostList.Host] {
        guard list.count == 1, let h = list.first, isInServers(h) else { return [] }
        return TerminalModel.shared.hostList().sameServer(h).filter { $0.id != h.id }
    }

    private func delete(_ list: [HostList.Host]) {
        let before = TerminalModel.shared.allHosts()
        var gone = Set(list.filter { $0.saved == nil }.map(\.id))
        for s in list.compactMap(\.saved) {
            // As it is in the file: the list has its identity's login filled in.
            let own = host(s.id) ?? s
            do { try SavedHostStore().remove(own.id) } catch {
                AppModel.shared.showToast("Couldn't save hosts.json: \(error.localizedDescription)")
                break
            }
            if own.identityID == nil { TerminalKeychain.delete(own.id.uuidString) }
            if draft?.id == own.id { cancel() }
        }
        if let d = draftSource, list.contains(where: { $0.id == d.id }) { cancel() }
        reload()
        // The tunnel's or ~/.ssh/config's entry it stood for goes with it.
        gone.formUnion(TerminalModel.shared.allHosts().uncovered(since: before))
        deleted.formUnion(gone)
        UserDefaults.standard.set(deleted.sorted(), forKey: "deletedHosts")
        hidden.subtract(gone.union(list.map(\.id)))
        UserDefaults.standard.set(hidden.sorted(), forKey: "hiddenHosts")
        selection.subtract(list.map(\.id))
        if let h = MainNav.shared.host, list.contains(where: { $0.id == h }) { MainNav.shared.host = nil }
        MonitorModel.shared.deleted(list)
        // Another host in the list may lead to the same server: that stays.
        let left = Set(TerminalModel.shared.hostList().all.map { ServerKey(host: $0.server.host, port: $0.server.port) })
        let servers = Set(list.map { ServerKey(host: $0.server.host, port: $0.server.port) }).subtracting(left)
        for s in servers { LoginTroubles.shared.clear(s) }
        HealthModel.shared.forget(servers)
        HealthModel.shared.refreshAll()
    }

    /// Uses a key instead of the password from now on (after key setup).
    /// False when it couldn't be written down.
    @discardableResult
    func switchToKey(_ h: SavedHost, key: String, forgetPassword: Bool, auth: SavedHost.Auth = .key) -> Bool {
        var c = host(h.id) ?? h
        let account = c.resolved(identities).keychainAccount
        if c.identityID != nil { c.user = c.resolved(identities).user }
        c.identityID = nil
        c.auth = auth
        c.identity = key
        do { try SavedHostStore().upsert(c) } catch { return false }
        if forgetPassword && account == h.id.uuidString { TerminalKeychain.delete(account) }
        reload()
        return true
    }

    /// Hosts and shared logins with a new key, after it was checked. The
    /// logins come first: a host points at one only when it is right.
    func takeKeys(hosts h: [SavedHost], identities i: [SavedIdentity]) throws {
        defer { reload() }
        if i != identities { try SavedIdentityStore().save(i) }
        if h != hosts { try SavedHostStore().save(h) }
    }

    // MARK: Identities

    func saveIdentity(_ i: SavedIdentity, password: String?) {
        var list = identities
        if let n = list.firstIndex(where: { $0.id == i.id }) { list[n] = i } else { list.append(i) }
        try? SavedIdentityStore().save(list)
        if i.auth == .password, let p = password, !p.isEmpty, TerminalKeychain.save(p, account: i.id.uuidString) { MonitorModel.shared.passwordSaved(i.id.uuidString) }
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
    @FocusState private var inAddress: Bool

    enum Detail: String, Identifiable {
        case jumps, proxy, forwarding, snippet, sessions, environment, look, advanced
        var id: String { rawValue }
    }

    private var resolved: SavedHost { host.resolved(model.identities) }
    private var usesIdentity: Bool { host.identityID != nil && resolved.identityID != nil }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(model.draftSource != nil ? model.draftSource!.name : model.draftIsNew ? "New host" : host.name)
                        .font(.system(size: 15, weight: .bold))
                    if let note = model.draftSource?.editNote {
                        Text(note)
                            .font(.system(size: 11)).foregroundStyle(Look.dim)
                    }
                }
                Spacer()
                Button("Esc") { model.cancel() }
                    .keyboardShortcut(.cancelAction)
                    .buttonStyle(.plain)
                    .foregroundStyle(Look.dim)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 14)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    address
                    general
                    login
                    options
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 14)
            }
            Divider()
            footer
        }
        .frame(minWidth: 420, idealWidth: 440)
        .background(Look.panel, ignoresSafeAreaEdges: [])
        .onAppear { shows() }
        .onChange(of: host.id) { _, _ in shows() }
        .sheet(item: $detail) { d in DetailSheet(detail: d, host: $host) }
    }

    /// A host in the panel. A new one starts with its address, so the cursor
    /// goes there: a moment later, when the field is in the window.
    private func shows() {
        tagsText = host.tags.joined(separator: ", ")
        guard model.draftIsNew else { return }
        DispatchQueue.main.async { inAddress = true }
    }

    // MARK: Sections

    private var address: some View {
        Card {
            Text("Address").fontWeight(.semibold)
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 4) {
                    FieldName("Host name or IP")
                    TextField("db.staging.example.net", text: $host.host)
                        .focused($inAddress)
                        .boxed(focus: inAddress)
                }
                VStack(alignment: .leading, spacing: 4) {
                    FieldName("Port")
                    TextField("22", value: $host.port, format: .number.grouping(.never))
                        .boxed()
                }
                .frame(width: 70)
            }
            HStack(spacing: 6) {
                TextField("Or paste an ssh command: ssh -J bastion deploy@db -p 2222", text: $pasted)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12))
                    .foregroundStyle(Look.dim)
                    .onSubmit(applyPasted)
                if !pasted.isEmpty {
                    Button("Fill in", action: applyPasted).controlSize(.small)
                }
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
        Card {
            Text("General").fontWeight(.semibold)
            InlineField(label: "Label", text: $host.label, placeholder: host.host.isEmpty ? "staging db" : host.host)
            HStack(spacing: 8) {
                InlineField(label: "Group", text: Binding(get: { host.group ?? "" }, set: { host.group = $0.isEmpty ? nil : $0 }),
                            placeholder: "none") {
                    if !model.groups.isEmpty {
                        Menu {
                            ForEach(model.groups, id: \.self) { g in Button(g) { host.group = g } }
                        } label: { Image(systemName: "chevron.down").font(.caption2) }
                        .menuStyle(.borderlessButton)
                        .menuIndicator(.hidden)
                        .fixedSize()
                    }
                }
                InlineField(label: "Tags", text: $tagsText, placeholder: "db, staging")
                    .onChange(of: tagsText) { _, t in host.tags = t.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) } }
            }
        }
    }

    private var identityName: String {
        usesIdentity ? model.identities.first { $0.id == host.identityID }?.name ?? "None" : "None"
    }

    private var login: some View {
        Card {
            Text("Log in as").fontWeight(.semibold)
            FieldName("User")
            HStack(spacing: 8) {
                TextField("user", text: usesIdentity ? .constant(resolved.user) : $host.user)
                    .textFieldStyle(.plain)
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
                    Text("Identity: \(identityName) ▾").foregroundStyle(Look.dim)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
            }
            .box()
            if usesIdentity {
                Text("Uses the \(identityName) identity: \(resolved.user), \(resolved.auth.title.lowercased()). Change it in Keys.")
                    .font(.system(size: 12)).foregroundStyle(Look.dim)
            } else {
                Segments(selection: $host.auth)
                authFields
            }
        }
    }

    @ViewBuilder private var authFields: some View {
        switch host.auth {
        case .key, .securityKey:
            let shown = model.keys.filter { host.auth == .securityKey ? $0.isSecurityKey : !$0.isSecurityKey }
            HStack(spacing: 8) {
                Menu {
                    ForEach(shown) { k in Button("\(k.name) · \(k.shortType)") { host.identity = k.path } }
                    if shown.isEmpty { Text(host.auth == .securityKey ? "No security keys in ~/.ssh" : "No keys in ~/.ssh") }
                    Divider()
                    Button("Choose file…", action: chooseKeyFile)
                    Button("Generate a key in Keys…") { KeyServersModel.shared.tab = .keys; MainNav.shared.go(.keys) }
                } label: {
                    HStack {
                        Text(host.identity.isEmpty ? "Choose a key" : (host.identity as NSString).lastPathComponent)
                            .foregroundStyle(host.identity.isEmpty ? Look.dim : Look.text)
                        Spacer()
                        Text(host.auth == .securityKey ? "touch to use ▾" : "from ~/.ssh ▾").font(.system(size: 12)).foregroundStyle(Look.dim)
                    }
                    .contentShape(Rectangle())
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .box()
        case .password:
            HStack(spacing: 8) {
                SecureField(model.hasPassword(host) ? "••••••••••" : "Password", text: $model.draftPassword)
                    .textFieldStyle(.plain)
                Text(model.hasPassword(host) || !model.draftPassword.isEmpty ? "In your Mac's Keychain" : "Saved in your Mac's Keychain")
                    .font(.system(size: 12))
                    .foregroundStyle(Look.green)
                    .fixedSize()
            }
            .box()
            HStack(alignment: .center, spacing: 10) {
                Text("Passwords can get you banned after a few typos. Switch to a key: one login, then never a password again.")
                    .font(.system(size: 12))
                    .foregroundStyle(Look.bannerText)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Set up a key") {
                    if let saved = model.host(host.id) { model.keySetup = saved }
                    else { problem = "Save the host first, then set up a key." }
                }
                .buttonStyle(.pill(.primary, 28))
                .controlSize(.small)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(Look.banner, in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Look.selectedEdge))
        case .agent:
            let presets = AgentPreset.available()
            HStack(spacing: 8) {
                Menu {
                    ForEach(presets, id: \.socket) { p in
                        Button(p.name) { host.agent = AgentKey(socket: p.socket, publicKey: ""); Task { await loadAgent() } }
                    }
                    if presets.isEmpty { Text("No 1Password, Secretive or yubikey-agent found") }
                } label: {
                    Text(host.agent.map { AgentPreset.name(forSocket: $0.socket) } ?? presets.first?.name ?? "Agent")
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                Divider().frame(height: 16)
                Menu {
                    ForEach(agentKeys, id: \.publicKey) { k in
                        Button(k.label) { host.agent = AgentKey(socket: host.agent?.socket ?? presets.first?.socket ?? "", publicKey: k.publicKey) }
                    }
                    Divider()
                    Button("Ask the agent again") { Task { await loadAgent() } }
                } label: {
                    HStack {
                        Text((host.agent?.publicKey ?? "").isEmpty ? "Choose a key" : host.agent?.label ?? "")
                        Spacer()
                        Text("▾").foregroundStyle(Look.dim)
                    }
                    .contentShape(Rectangle())
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .box()
            .task { await loadAgent() }
            if let e = agentError { Text(e).font(.system(size: 12)).foregroundStyle(Look.amber) }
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
                      set: !host.jumps.isEmpty, first: true) { detail = .jumps }
            OptionRow(label: "Proxy", value: host.proxy?.summary ?? "None", set: host.proxy != nil) { detail = .proxy }
            OptionRow(label: "Agent forwarding", value: host.agentForwarding ? "On · the server can use your keys" : "Off · asks with a warning",
                      set: host.agentForwarding, warn: host.agentForwarding) { detail = .forwarding }
            OptionRow(label: "Startup snippet", value: TerminalModel.shared.snippets.first { $0.id == host.startupSnippet }?.command ?? "None",
                      set: host.startupSnippet != nil) { detail = .snippet }
            OptionRow(label: "Sessions", value: host.reattachMode == .off ? "Plain shell" : "\(host.reattach) \"\(Reattach.sessionName)\"",
                      set: host.reattachMode != .off) { detail = .sessions }
            OptionRow(label: "Environment", value: host.environment.isEmpty ? "None" : host.environment.map(\.name).joined(separator: ", "),
                      set: !host.environment.isEmpty) { detail = .environment }
            OptionRow(label: "Theme and font", value: "\(host.theme ?? "Same as in Settings") · \(host.fontSize.map { "\(Int($0)) pt" } ?? "default size")",
                      set: host.theme != nil || host.font != nil || host.fontSize != nil) { detail = .look }
            OptionRow(label: "Keep alive · Backspace · Charset",
                      value: "\(host.keepAlive) s · \(host.backspace == .delete ? "Default" : "^H") · \(host.charset)",
                      set: false) { detail = .advanced }
            if AIModel.shared.settings.canUseTerminal {
                Toggle(isOn: $host.neverAI) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(Wording.AI.neverHost).font(.system(size: 13))
                        Text(Wording.AI.neverHostText).font(.system(size: 12)).foregroundStyle(Look.dim).fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .toggleStyle(.switch).controlSize(.small).padding(.vertical, 8)
                .overlay(alignment: .top) { Rectangle().fill(Look.line).frame(height: 1) }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 4)
        .background(Look.card, in: RoundedRectangle(cornerRadius: 10))
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let p = problem ?? resolved.problem.flatMap({ host.host.isEmpty ? nil : $0 }) {
                Label(p, systemImage: "exclamationmark.circle").font(.caption).foregroundStyle(Look.red)
            }
            // The hint sits on its own line so the buttons always get their full width.
            Text("Checks the server's identity first").font(.system(size: 12)).foregroundStyle(Look.dim)
            HStack(spacing: 8) {
                Spacer(minLength: 0)
                if let src = model.draftSource, src.saved == nil {
                    Button("Connect") { model.cancel(); TerminalModel.shared.open(src) }
                    Button("Save") { save(connect: false) }
                } else if let src = model.draftSource {
                    Button("Save") { save(connect: false) }
                    Button("Connect") { model.cancel(); TerminalModel.shared.open(src) }
                        .buttonStyle(.pill(.primary, 28))
                        .keyboardShortcut(.defaultAction)
                } else {
                    Button("Save") { save(connect: false) }
                }
                if model.draftSource == nil || model.draftSource?.saved == nil {
                    Button("Save and connect") { save(connect: true) }
                        .buttonStyle(.pill(.primary, 28))
                        .keyboardShortcut(.defaultAction)
                }
            }
            .buttonStyle(.pill(.soft, 28))
            .fixedSize(horizontal: false, vertical: true)
            .lineLimit(1)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
    }

    private func save(connect: Bool) {
        let h = host
        if let p = model.saveDraft() { problem = p; return }
        problem = nil
        if connect, let saved = model.host(h.id) { onConnect(saved) }
    }
}

/// The host editor's and the key page's names for the app's colours.
enum Look {
    static let window = Tint.window
    static let panel = Tint.side
    static let card = Tint.card
    static let field = Tint.window
    static let edge = Tint.edge
    static let line = Tint.line
    static let text = Tint.text
    static let soft = Tint.text
    static let dim = Tint.dim
    static let green = Tint.green
    static let amber = Tint.amber
    static let red = Tint.red
    static let blue = Tint.blue
    static let selected = Tint.selected
    static let selectedEdge = Tint.blue
    static let banner = Tint.blueBack
    static let bannerText = Tint.blueText
}

/// How the app looks (Settings › Appearance): like the Mac, light or dark.
/// The terminal's theme is a setting of its own and never changes this.
enum Appearance: String, CaseIterable, Identifiable {
    case system, light, dark
    var id: String { rawValue }
    var title: String { self == .system ? "Match the Mac" : self == .light ? "Light" : "Dark" }
    /// Before Tunnels 3 the terminal's own menu changed this too, under
    /// another name, so a dark terminal left the whole app dark. That choice
    /// isn't carried over: the app matches the Mac until you choose here.
    static let key = "look"

    static var current: Appearance {
        Appearance(rawValue: UserDefaults.standard.string(forKey: key) ?? "") ?? .system
    }

    /// Every window of Tunnels, the menu included.
    @MainActor func apply() {
        NSApp.appearance = self == .system ? nil : NSAppearance(named: self == .light ? .aqua : .darkAqua)
    }
}

/// A rounded section, as in the mockup.
struct Card<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 8) { content }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .whiteCard(12)
    }
}

extension View {
    /// The mockup's field: dark, rounded, with a thin edge.
    func box(focus: Bool = false) -> some View {
        self.padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(Look.field, in: RoundedRectangle(cornerRadius: 7))
            .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(focus ? Look.blue : Look.edge, lineWidth: focus ? 2 : 1))
    }

    func boxed(focus: Bool = false) -> some View {
        self.textFieldStyle(.plain).box(focus: focus)
    }
}

/// A field's name, above the field.
private struct FieldName: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View { Text(text).font(.system(size: 11, weight: .medium)).foregroundStyle(Look.dim) }
}

/// A field with its name above it, as in a form: the name is not part of
/// the field, and what you type starts on the left.
private struct InlineField<Trailing: View>: View {
    let label: String
    @Binding var text: String
    var placeholder = ""
    @ViewBuilder var trailing: Trailing

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            FieldName(label)
            HStack(spacing: 6) {
                TextField(placeholder, text: $text)
                    .textFieldStyle(.plain)
                    .foregroundStyle(Look.text)
                trailing
            }
            .box()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

extension InlineField where Trailing == EmptyView {
    init(label: String, text: Binding<String>, placeholder: String = "") {
        self.label = label
        self._text = text
        self.placeholder = placeholder
        self.trailing = EmptyView()
    }
}

/// Key · Password · Agent · Security key, as one dark bar with the chosen
/// one in blue.
private struct Segments: View {
    @Binding var selection: SavedHost.Auth
    var body: some View {
        HStack(spacing: 0) {
            ForEach(SavedHost.Auth.allCases, id: \.self) { a in
                Button { selection = a } label: {
                    Text(a.title)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(a == selection ? Color.white : Look.dim)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 5)
                        .background(a == selection ? Look.blue : Color.clear, in: RoundedRectangle(cornerRadius: 6))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(a == selection ? .isSelected : [])
            }
        }
        .padding(2)
        .background(Look.field, in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Look.edge))
    }
}

private struct OptionRow: View {
    let label: String
    let value: String
    var set: Bool
    var warn = false
    var first = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Text(label).foregroundStyle(Look.text)
                Spacer(minLength: 8)
                if warn { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Look.amber).accessibilityLabel("Warning") }
                Text(value).font(.system(size: 12)).foregroundStyle(set ? Look.text : Look.dim).lineLimit(1).truncationMode(.middle)
                Text("›").foregroundStyle(Look.dim)
            }
            .padding(.vertical, 8)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .overlay(alignment: .top) { if !first { Rectangle().fill(Look.line).frame(height: 1) } }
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
                Text("Choosing a proxy removes the jump hosts.").font(.caption).foregroundStyle(Tint.amber)
            }
        case .forwarding:
            Text("Agent forwarding").font(.headline)
            Toggle("Forward my ssh agent to this server", isOn: $host.agentForwarding)
            Label("While you're connected, anyone with root on this server can use your keys to log in elsewhere as you. Turn it on only for servers you trust, and prefer a jump host when you can.",
                  systemImage: "exclamationmark.triangle")
                .font(.caption).foregroundStyle(Tint.amber)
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
                Text("Same as in Settings").tag(String?.none)
                ForEach(TerminalTheme.all, id: \.name) { t in Text(t.name).tag(String?.some(t.name)) }
            }
            Picker("Font", selection: $host.font) {
                Text("Same as in Settings").tag(String?.none)
                ForEach(terminal.monospacedFonts, id: \.self) { f in Text(f).tag(String?.some(f)) }
            }
            Stepper(value: Binding(get: { host.fontSize ?? terminal.fontSize }, set: { host.fontSize = $0 }),
                    in: TerminalFont.sizes, step: 1) {
                Text("Size: \(Int(host.fontSize ?? terminal.fontSize)) pt" + (host.fontSize == nil ? " (from Settings)" : ""))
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
