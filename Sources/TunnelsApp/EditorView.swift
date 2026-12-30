import AppKit
import SwiftUI
import TunnelsCore

/// One forward while it is being edited (ports as text so half-typed values
/// are allowed).
struct ForwardDraft: Identifiable, Hashable {
    var id = UUID()
    var kind: ForwardKind = .local
    var listenPort = ""
    var bindAddress = ""
    var targetHost = "localhost"
    var targetPort = ""
    /// Local forwards: how it opens in the browser; nil = guessed from the port.
    var web: WebScheme?
    /// Kept as they were: what listens there and its container (from the
    /// server's port list), and the path the browser opens.
    var service: String?
    var container: String?
    var openPath = ""
    var label: String?
    var localName: String?
    var targetSocket: String?

    init(kind: ForwardKind = .local, listen: Int? = nil, target: Int? = nil) {
        self.kind = kind
        listenPort = listen.map(String.init) ?? ""
        targetPort = target.map(String.init) ?? ""
    }

    init(_ f: Forward) {
        id = f.id
        kind = f.kind
        listenPort = String(f.listenPort)
        bindAddress = f.bindAddress ?? ""
        targetHost = f.targetHost
        targetPort = f.kind == .dynamic ? "" : String(f.targetPort)
        web = f.web
        service = f.service
        container = f.container
        openPath = f.openPath ?? ""
        label = f.label
        localName = f.localName
        targetSocket = f.targetSocket
    }

    var forward: Forward {
        Forward(id: id, kind: kind, listenPort: Int(listenPort.trimmingCharacters(in: .whitespaces)) ?? 0,
                bindAddress: kind == .remote && !bindAddress.trimmingCharacters(in: .whitespaces).isEmpty
                    ? bindAddress.trimmingCharacters(in: .whitespaces) : nil,
                targetHost: kind == .dynamic ? "" : targetHost.trimmingCharacters(in: .whitespaces),
                targetPort: kind == .dynamic ? 0 : Int(targetPort.trimmingCharacters(in: .whitespaces)) ?? 0,
                web: kind == .local ? web : nil,
                service: kind == .local ? service : nil,
                container: kind == .local ? container : nil,
                openPath: kind == .local && !Forward.cleanPath(openPath).isEmpty ? Forward.cleanPath(openPath) : nil,
                label: label,
                localName: kind == .local ? localName : nil,
                targetSocket: kind == .local ? targetSocket : nil)
    }

    /// Ports typed in full: worth describing and drawing.
    var isComplete: Bool { Int(listenPort) != nil && (kind == .dynamic || Int(targetPort) != nil) }

    /// The port this forward opens on this Mac, if any.
    var localPort: Int? { kind == .remote ? nil : Int(listenPort) }
}

/// Starting points in the editor.
enum TunnelTemplate: String, Codable, CaseIterable, Hashable {
    case webApp, database, proxy, devServer

    var title: String {
        switch self {
        case .webApp: return "Web app on my server"
        case .database: return "Database"
        case .proxy: return "Private browsing proxy"
        case .devServer: return "Show my local dev server"
        }
    }

    var subtitle: String {
        switch self {
        case .webApp: return "Forward · then “Open in browser”"
        case .database: return "Forward · Postgres 5432, MySQL 3306"
        case .proxy: return "SOCKS · browse through your server"
        case .devServer: return "Reverse · the server reaches this Mac"
        }
    }

    var symbol: String {
        switch self {
        case .webApp: return "globe"
        case .database: return "cylinder.split.1x2"
        case .proxy: return "lock.shield"
        case .devServer: return "laptopcomputer.and.arrow.down"
        }
    }

    var forward: ForwardDraft {
        switch self {
        case .webApp: return ForwardDraft(kind: .local, listen: 8080, target: 8080)
        case .database: return ForwardDraft(kind: .local, listen: 5433, target: 5432)
        case .proxy: return ForwardDraft(kind: .dynamic, listen: 1080)
        case .devServer: return ForwardDraft(kind: .remote, listen: 8080, target: 3000)
        }
    }

    var defaultName: String {
        switch self {
        case .webApp: return "Web app"
        case .database: return "Database"
        case .proxy: return "Browsing proxy"
        case .devServer: return "Dev server"
        }
    }
}

@MainActor
final class EditorState: ObservableObject {
    @Published var name = ""
    /// Optional group ("Work", "Home lab").
    @Published var group = ""
    /// Accepts "user@server" as typed in an ssh command: the part before
    /// "@" goes to User.
    @Published var host = "" {
        didSet {
            guard let at = host.lastIndex(of: "@") else { return }
            let u = host[..<at].trimmingCharacters(in: .whitespaces)
            let h = String(host[host.index(after: at)...])
            if !u.isEmpty { user = u }
            host = h
        }
    }
    @Published var port = "22"
    /// Empty at first: guessing this Mac's user name gave logins the server
    /// refused.
    @Published var user = ""
    @Published var keyPath = ""
    // A key held by an ssh agent instead of a file.
    @Published var useAgent = false
    @Published var agentSocket = AgentPreset.available().first?.socket ?? ""
    @Published var agentPublicKey = ""
    /// What the chosen agent offers, or why it can't be read.
    @Published var agentKeys: [AgentKey] = []
    @Published var agentError: String?
    @Published var forwards: [ForwardDraft] = [ForwardDraft()]
    @Published var useJump = false
    @Published var jumpHost = ""
    @Published var jumpPort = "22"
    @Published var jumpUser = ""
    @Published var jumpKey = ""
    @Published var sshConfigHost: String?

    // Service check
    @Published var checkOn = false
    @Published var checkKind: HealthCheck.Kind = .web
    @Published var checkPort = ""
    @Published var checkPath = "/"
    @Published var checkHTTPS = true

    // When it connects
    @Published var onDemandOn = false
    @Published var idleMinutes = String(OnDemand.defaultIdleMinutes)
    @Published var ruleOn = false
    @Published var ruleMode: NetworkRule.Mode = .onlyOn
    @Published var networks: [String] = []
    @Published var newNetwork = ""

    @Published var problems: [Problem] = []
    @Published var notes: [String] = []
    @Published var busy = false

    // Live checks
    enum HostCheck: Equatable { case none, checking, found(String), notFound(String) }
    @Published var hostCheck: HostCheck = .none
    @Published var keyCheck: (ok: Bool, text: String)?
    /// Local ports taken by another program: who holds it, and a free one.
    @Published var portIssues: [UUID: (owner: String?, suggestion: Int?)] = [:]

    /// What AI made of a sentence, until something else fills in the form.
    @Published var described: AIDraft?
    /// The sentence is being typed: Return belongs to it.
    @Published var isDescribing = false

    /// AI filled in this field, and nobody changed it since.
    func isFilled(_ f: AIDraft.Field) -> Bool {
        guard let d = described, d.filled.contains(f) else { return false }
        switch f {
        case .name: return name == d.tunnel.name
        case .server: return host == d.tunnel.host
        case .through: return useJump && jumpHost == d.tunnel.jump?.host
        case .user: return user == d.tunnel.user
        case .key: return useAgent ? agentPublicKey == d.tunnel.agent?.publicKey : keyPath == d.tunnel.keyPath
        }
    }

    /// Fills the form from a sentence. The group stays, and so do a name and
    /// a key that the person chose.
    func fill(fromDescription d: AIDraft) {
        let mine = name.isEmpty || isFilled(.name) ? nil : name
        let key = (useAgent, keyPath, agentSocket, agentPublicKey)
        let keep = !d.filled.contains(.key) && !isFilled(.key)
        var t = d.tunnel
        t.id = id
        t.group = Tunnel.cleanGroup(group)
        load(t)
        isNew = true
        useJump = t.jump != nil
        if t.jump == nil { (jumpHost, jumpPort, jumpUser, jumpKey) = ("", "22", "", "") }
        // A port that is missing is an empty field, not a 0.
        for i in forwards.indices {
            if forwards[i].listenPort == "0" { forwards[i].listenPort = "" }
            if forwards[i].targetPort == "0" { forwards[i].targetPort = "" }
        }
        if let mine { name = mine }
        if keep { (useAgent, keyPath, agentSocket, agentPublicKey) = key }
        notes = []
        problems = []
        described = d
    }

    var id = UUID()
    var paused = false
    var isNew = true

    func load(_ t: Tunnel) {
        id = t.id
        paused = t.paused
        isNew = false
        name = t.name
        group = t.group ?? ""
        host = t.host
        port = String(t.port)
        user = t.user
        keyPath = t.keyPath
        if let k = t.agent {
            useAgent = true
            agentSocket = k.socket
            agentPublicKey = k.publicKey
        } else {
            useAgent = false
        }
        forwards = t.forwards.map(ForwardDraft.init)
        sshConfigHost = t.sshConfigHost
        onDemandOn = t.onDemand != nil
        idleMinutes = String(t.onDemand?.idleMinutes ?? OnDemand.defaultIdleMinutes)
        ruleOn = t.networkRule != nil
        ruleMode = t.networkRule?.mode ?? .onlyOn
        networks = t.networkRule?.networks ?? []
        if let c = t.healthCheck {
            checkOn = true
            checkKind = c.kind
            checkPort = String(c.port)
            checkPath = c.path
            checkHTTPS = c.https
        } else {
            checkOn = false
        }
        if let j = t.jump {
            useJump = true
            jumpHost = j.host
            jumpPort = String(j.port)
            jumpUser = j.user
            jumpKey = j.keyPath
        }
    }

    /// Fills the fields from a `Host` in ~/.ssh/config (read only).
    func fill(fromConfigHost alias: String) {
        let (t, notes) = SSHConfig.load().tunnel(from: alias)
        let keepForwards = forwards.filter { !$0.listenPort.isEmpty }
        let keepName = name
        let keepGroup = group
        var copy = t
        copy.id = id
        copy.paused = paused
        let wasNew = isNew
        load(copy)
        isNew = wasNew
        if !keepName.isEmpty { name = keepName }
        group = keepGroup
        if t.forwards.isEmpty { forwards = keepForwards.isEmpty ? [ForwardDraft()] : keepForwards }
        if t.jump == nil { useJump = false }
        self.notes = notes
        described = nil
    }

    /// Everything but the key, which the person chooses.
    func fill(fromSuggestion g: AgentGate.Suggestion) {
        fill(from: g.tunnel)
    }

    /// A new one like this.
    func fill(from t: Tunnel) {
        load(t)
        id = UUID()
        isNew = true
        paused = false
    }

    func apply(_ template: TunnelTemplate) {
        if forwards.count == 1 && !forwards[0].isComplete || forwards.isEmpty {
            forwards = [template.forward]
        } else {
            forwards.append(template.forward)
        }
        if name.isEmpty { name = template.defaultName }
    }

    /// The first forward's kind, chosen at the top.
    var mainKind: ForwardKind {
        get { forwards.first?.kind ?? .local }
        set {
            if forwards.isEmpty { forwards = [ForwardDraft(kind: newValue)] } else { forwards[0].kind = newValue }
        }
    }

    var tunnel: Tunnel {
        Tunnel(id: id, name: name.trimmingCharacters(in: .whitespaces), host: host.trimmingCharacters(in: .whitespaces),
               port: Int(port.trimmingCharacters(in: .whitespaces)) ?? 0, user: user.trimmingCharacters(in: .whitespaces),
               keyPath: keyPath, forwards: forwards.map(\.forward),
               jump: useJump ? JumpHost(host: jumpHost.trimmingCharacters(in: .whitespaces),
                                        port: Int(jumpPort) ?? 22,
                                        user: jumpUser.trimmingCharacters(in: .whitespaces),
                                        keyPath: jumpKey) : nil,
               sshConfigHost: sshConfigHost, paused: paused, healthCheck: healthCheck,
               agent: useAgent ? AgentKey(socket: agentSocket.trimmingCharacters(in: .whitespaces), publicKey: agentPublicKey) : nil,
               group: group,
               networkRule: ruleOn ? NetworkRule(mode: ruleMode, networks: networks) : nil,
               onDemand: onDemandOn ? OnDemand(idleMinutes: Int(idleMinutes.trimmingCharacters(in: .whitespaces)) ?? OnDemand.defaultIdleMinutes) : nil)
    }

    /// Adds a typed network name once.
    func addNetwork(_ name: String) {
        let n = name.trimmingCharacters(in: .whitespaces)
        guard !n.isEmpty, !networks.contains(n) else { return }
        networks.append(n)
    }

    /// Changes worth re-checking, for `.task(id:)`.
    var healthCheck: HealthCheck? {
        guard checkOn, let p = Int(checkPort.trimmingCharacters(in: .whitespaces)) else { return nil }
        return HealthCheck(kind: checkKind, port: p, path: checkPath, https: checkHTTPS)
    }

    /// Turns the service check on with sensible values from the first
    /// forward from this Mac.
    func suggestCheck() {
        guard let f = forwards.first(where: { $0.kind == .local && $0.isComplete })?.forward else { return }
        checkPort = String(f.listenPort)
        switch f.webScheme {
        case .https: checkKind = .web; checkHTTPS = true
        case .http: checkKind = .web; checkHTTPS = false
        case .none: checkKind = .port
        }
    }

    /// Fills the form from a pasted ssh command. Keeps the name if one was typed.
    func fill(fromCommand t: Tunnel, notes: [String]) {
        let keepName = name
        var copy = t
        copy.id = id
        copy.paused = paused
        copy.group = Tunnel.cleanGroup(group)
        let wasNew = isNew
        load(copy)
        isNew = wasNew
        sshConfigHost = nil
        if !keepName.isEmpty { name = keepName }
        if forwards.isEmpty { forwards = [ForwardDraft()] }
        useJump = t.jump != nil
        self.notes = notes
        described = nil
    }

    /// Every field a person types in, to clear an error once they change something.
    var formKey: String {
        ([name, host, port, user, jumpUser, jumpPort, jumpKey, checkOn ? "c" : "", checkPort, checkPath,
          useAgent ? "a" : "", agentSocket, agentPublicKey, onDemandOn ? "d" : "", idleMinutes,
          ruleOn ? ruleMode.rawValue : "", networks.joined(separator: ",")] + forwards.map { "\($0.targetHost):\($0.targetPort):\($0.bindAddress)" }).joined(separator: "|") + checkKey
    }

    var checkKey: String {
        ([host, useAgent ? "" : keyPath, useJump ? jumpHost : ""] + forwards.map { "\($0.kind.rawValue):\($0.listenPort)" }).joined(separator: "|")
    }
}

struct EditorView: View {
    let target: EditorTarget
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @StateObject private var s = EditorState()
    @ObservedObject private var ai = AIModel.shared
    @State private var loaded = false
    @State private var testing: Tunnel?
    @State private var pasting = false
    /// The command is folded away while "Describe it" needs the room.
    @State private var showsCommand = false
    /// Not `s.isNew`: filling in the form clears that for a moment, and the
    /// box would come back without its sentence.
    private var describes: Bool { target.id == nil && ai.settings.canDescribe }
    private let aliases = SSHConfig.load().hostAliases

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .top, spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        header
                        diagramSection
                        connectionSection
                        forwardsSection
                        checkSection
                        whenSection
                        jumpSection
                        messages
                    }
                    .padding(22)
                }
                .frame(width: 580)

                Divider()

                sidebar
                    .frame(minWidth: 280, maxWidth: .infinity, alignment: .topLeading)
                    .background(Tint.side)
            }
            Divider()
            bottomBar
        }
        .frame(height: 720)
        .toggleStyle(SwitchRow())
        .navigationTitle(s.isNew ? "New tunnel" : "Edit \(s.name)")
        .sheet(isPresented: $pasting) {
            PasteCommandSheet { t, notes in
                s.fill(fromCommand: t, notes: notes)
                pasting = false
            } onCancel: { pasting = false }
        }
        .sheet(item: $testing) { t in
            TestConnectionView(tunnel: t, onClose: { testing = nil })
                .environmentObject(model)
        }
        .task(id: s.checkKey) { await runChecks() }
        .onChange(of: s.formKey) { if !s.problems.isEmpty { s.problems = [] } }
        .onAppear {
            guard !loaded else { return }
            loaded = true
            if let id = target.id, let t = model.manager.tunnel(id) { s.load(t) }
            if let alias = target.configHost { s.fill(fromConfigHost: alias) }
            if let tpl = target.template { s.apply(tpl) }
            if let g = target.suggested { s.fill(fromSuggestion: g) }
            if let t = target.filled { s.fill(from: t) }
            if target.pasteCommand == true { pasting = true }
            NSApp.activate(ignoringOtherApps: true)
        }
    }

    // MARK: Sections

    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text(s.isNew ? "New tunnel" : s.name.isEmpty ? "Edit tunnel" : s.name)
                    .font(.title2.weight(.semibold))
                Spacer()
                Button { pasting = true } label: { Tag("Paste ssh command…", .copy) }
                .softButton()
                .help("Fill this form from an ssh command you already use")
            }
            Picker("Kind", selection: Binding(get: { s.mainKind }, set: { s.mainKind = $0 })) {
                Text("Forward").tag(ForwardKind.local)
                Text("Reverse").tag(ForwardKind.remote)
                Text("SOCKS proxy").tag(ForwardKind.dynamic)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(maxWidth: 360, alignment: .leading)
        }
    }

    private var diagramSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let f = s.forwards.first {
                TunnelDiagram(forward: f.forward, server: s.host.isEmpty ? "your server" : Route.short(s.host),
                              jump: s.useJump && !s.jumpHost.isEmpty ? Route.short(s.jumpHost) : nil)
                Text(f.isComplete ? Wording.describe(f.forward) + "." : "Fill in the ports to see where the traffic goes.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(14)
        .card()
    }

    private var connectionSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            if !aliases.isEmpty {
                Field("SSH config") {
                    Picker("", selection: Binding(
                        get: { s.sshConfigHost ?? "" },
                        set: { if !$0.isEmpty { s.fill(fromConfigHost: $0) } })) {
                        Text("Not used").tag("")
                        ForEach(aliases, id: \.self) { Text($0).tag($0) }
                    }
                    .labelsHidden()
                    .frame(maxWidth: 260, alignment: .leading)
                }
            }
            Field("Name") {
                HStack(spacing: 12) {
                    TextField("", text: $s.name, prompt: Text("Cloud web"))
                        .textFieldStyle(.roundedBorder)
                    mark(.name)
                }
            }
            Field("Group") {
                HStack(spacing: 6) {
                    TextField("", text: $s.group, prompt: Text("Optional: Work, Home lab"))
                        .textFieldStyle(.roundedBorder)
                        .help("Tunnels in a group show together and pause and resume together.")
                    let groups = model.groups
                    if !groups.isEmpty {
                        Menu {
                            ForEach(groups, id: \.self) { g in Button(g) { s.group = g } }
                            Divider()
                            Button("No group") { s.group = "" }
                        } label: {
                            Image(systemName: "chevron.down")
                        }
                        .menuStyle(.borderlessButton)
                        .menuIndicator(.hidden)
                        .fixedSize()
                        .accessibilityLabel("Pick a group")
                    }
                }
            }
            Field("Server") {
                HStack(spacing: 6) {
                    TextField("", text: $s.host, prompt: Text("server.example.com"))
                        .textFieldStyle(.roundedBorder)
                    Text("port").foregroundStyle(.secondary)
                    TextField("", text: $s.port)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 60)
                    mark(.server).padding(.leading, 6)
                }
            } check: {
                switch s.hostCheck {
                case .none: EmptyView()
                case .checking: CheckLine(ok: nil, text: "Looking for \(s.host)…")
                case .found(let h): CheckLine(ok: true, text: "Found \(h)")
                case .notFound(let h): CheckLine(ok: false, text: "\(h) can't be found. Check the name and your network.")
                }
            }
            // The rest of the jump host is further down.
            if s.described?.filled.contains(.through) == true, s.useJump {
                Field("Through") {
                    HStack(spacing: 12) {
                        TextField("", text: $s.jumpHost, prompt: Text("bastion.example.net"))
                            .textFieldStyle(.roundedBorder)
                        mark(.through)
                    }
                }
            }
            Field("User") {
                HStack(spacing: 12) {
                    TextField("", text: $s.user, prompt: Text("the name before @ in name@server"))
                        .textFieldStyle(.roundedBorder)
                        .frame(maxWidth: 300, alignment: .leading)
                    if s.described != nil { Spacer(minLength: 0) }
                    mark(.user)
                }
            }
            Field("Key") {
                HStack(spacing: 12) {
                    Picker("", selection: $s.useAgent.animation()) {
                        Text("A key file").tag(false)
                        Text("From an ssh agent").tag(true)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(maxWidth: 300, alignment: .leading)
                    .help("An ssh agent holds keys for you: 1Password, Secretive (Secure Enclave), yubikey-agent…")
                    if s.described != nil { Spacer(minLength: 0) }
                    mark(.key)
                }
            }
            if s.useAgent {
                agentFields
            } else {
                Field("Key file") {
                    KeyPicker(path: $s.keyPath)
                } check: {
                    if let k = s.keyCheck { CheckLine(ok: k.ok, text: k.text) }
                }
            }
        }
        .task(id: s.useAgent ? s.agentSocket : "") { await loadAgentKeys() }
    }

    /// Who fills in a field, once a sentence was read.
    @ViewBuilder
    private func mark(_ f: AIDraft.Field) -> some View {
        if s.described != nil {
            FilledMark(filled: s.isFilled(f), choose: f == .key).frame(width: 74, alignment: .leading)
        }
    }

    @ViewBuilder
    private var agentFields: some View {
        let presets = AgentPreset.available()
        let isPreset = presets.contains { $0.socket == s.agentSocket }
        Field("Agent") {
            HStack(spacing: 6) {
                Picker("", selection: Binding(
                    get: { isPreset ? s.agentSocket : "" },
                    set: { s.agentSocket = $0 })) {
                    ForEach(presets, id: \.socket) { p in Text(p.name).tag(p.socket) }
                    if !presets.isEmpty { Divider() }
                    Text("Another agent (socket path)").tag("")
                }
                .labelsHidden()
                .fixedSize()
                if !isPreset {
                    TextField("", text: $s.agentSocket, prompt: Text("~/path/to/agent.sock"))
                        .textFieldStyle(.roundedBorder)
                        .font(.system(.body, design: .monospaced))
                }
            }
        } check: {
            if presets.isEmpty && s.agentSocket.isEmpty {
                CheckLine(ok: false, text: "No 1Password, Secretive or yubikey-agent socket found. Turn on the ssh agent in that app, or enter its socket path.")
            }
        }
        Field("Agent key") {
            HStack(spacing: 6) {
                Picker("", selection: $s.agentPublicKey) {
                    if s.agentPublicKey.isEmpty { Text("Choose a key").tag("") }
                    ForEach(s.agentKeys, id: \.publicKey) { k in Text(k.label).tag(k.publicKey) }
                    // A saved key the agent doesn't offer right now stays selectable.
                    if !s.agentPublicKey.isEmpty, !s.agentKeys.contains(where: { $0.publicKey == s.agentPublicKey }) {
                        Text(AgentKey(socket: s.agentSocket, publicKey: s.agentPublicKey).label + " (not offered now)")
                            .tag(s.agentPublicKey)
                    }
                }
                .labelsHidden()
                .frame(maxWidth: 300, alignment: .leading)
                Button {
                    Task { await loadAgentKeys() }
                } label: { Image(systemName: "arrow.clockwise") }
                .buttonStyle(.borderless)
                .help("Ask the agent again")
            }
        } check: {
            if let e = s.agentError {
                CheckLine(ok: false, text: e)
            } else if !s.agentPublicKey.isEmpty {
                CheckLine(ok: true, text: "Only this key is offered · the agent may ask you to approve each login")
            }
        }
    }

    private func loadAgentKeys() async {
        let socket = s.agentSocket.trimmingCharacters(in: .whitespaces)
        guard s.useAgent, !socket.isEmpty else { s.agentKeys = []; s.agentError = nil; return }
        let result = await Task.detached { AgentList.keys(socket: socket) }.value
        guard socket == s.agentSocket.trimmingCharacters(in: .whitespaces) else { return }
        switch result {
        case .success(let keys):
            s.agentKeys = keys.map { AgentKey(socket: socket, publicKey: $0.publicKey) }
            s.agentError = nil
            // One key: pick it. A saved key that is offered under a new comment: follow it.
            if s.agentPublicKey.isEmpty, keys.count == 1 { s.agentPublicKey = keys[0].publicKey }
            let saved = AgentKey(socket: socket, publicKey: s.agentPublicKey)
            if let same = keys.first(where: { $0.blob == saved.blob }) { s.agentPublicKey = same.publicKey }
        case .failure(let f):
            s.agentKeys = []
            s.agentError = f.description
        }
    }

    private var forwardsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionTitle("Forwards")
            ForEach($s.forwards) { $f in
                ForwardRow(f: $f, issue: s.portIssues[f.id], canRemove: s.forwards.count > 1) {
                    s.forwards.removeAll { $0.id == f.id }
                }
            }
            Menu {
                Button("This Mac's port to the server (forward)") { s.forwards.append(ForwardDraft(kind: .local)) }
                Button("The server's port to this Mac (reverse)") { s.forwards.append(ForwardDraft(kind: .remote)) }
                Button("SOCKS proxy") { s.forwards.append(ForwardDraft(kind: .dynamic)) }
            } label: {
                Label("Add another forward", systemImage: "plus")
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
        }
    }

    private var checkSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Toggle(isOn: Binding(get: { s.checkOn }, set: { on in
                withAnimation { s.checkOn = on }
                if on && s.checkPort.isEmpty { s.suggestCheck() }
            })) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Check that the service answers")
                    Text("While the tunnel is up, Tunnels knocks on the port on this Mac every minute. It never logs in to the server again.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .disabled(!s.forwards.contains { $0.kind == .local })
            if s.checkOn {
                VStack(alignment: .leading, spacing: 10) {
                    Picker("", selection: $s.checkKind) {
                        Text("A web page answers").tag(HealthCheck.Kind.web)
                        Text("The port answers").tag(HealthCheck.Kind.port)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(maxWidth: 320, alignment: .leading)
                    HStack(spacing: 6) {
                        if s.checkKind == .web {
                            Picker("", selection: $s.checkHTTPS) {
                                Text("https://").tag(true)
                                Text("http://").tag(false)
                            }
                            .labelsHidden()
                            .fixedSize()
                            Text("localhost:").foregroundStyle(.secondary)
                            TextField("", text: $s.checkPort, prompt: Text("port"))
                                .textFieldStyle(.roundedBorder).frame(width: 64).monospacedDigit()
                            TextField("", text: $s.checkPath, prompt: Text("/"))
                                .textFieldStyle(.roundedBorder)
                                .help("The page to ask for, such as / or /health")
                        } else {
                            Text("Port on this Mac").foregroundStyle(.secondary)
                            TextField("", text: $s.checkPort, prompt: Text("port"))
                                .textFieldStyle(.roundedBorder).frame(width: 64).monospacedDigit()
                            Spacer()
                        }
                    }
                    .font(.callout)
                    Text(s.checkKind == .web
                         ? "Fine when any page comes back, even a login page or “not found”. A server error (5xx), no answer in 10 s, or a closed connection means the service is down."
                         : "Fine when the connection opens and stays open. Use this for databases and other services that aren't web pages.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(12)
                .card()
            }
        }
    }

    @State private var wifiNow: String?
    @State private var wifiDenied = false
    @State private var savedWiFi: [String] = []

    private var whenSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionTitle("When it connects")
            Toggle(isOn: $s.onDemandOn.animation()) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Only while something uses it")
                    Text("Tunnels holds the ports on this Mac and logs in when an app first connects. It stops after the minutes below with nothing connected.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .disabled(!s.forwards.contains { $0.kind != .remote })
            if s.onDemandOn {
                HStack(spacing: 6) {
                    Text("Stop after").foregroundStyle(.secondary)
                    TextField("", text: $s.idleMinutes).textFieldStyle(.roundedBorder).frame(width: 50).monospacedDigit()
                    Text("min unused").foregroundStyle(.secondary)
                }
                .font(.callout)
                .padding(.leading, 20)
            }

            Toggle(isOn: Binding(get: { s.ruleOn }, set: { on in
                withAnimation { s.ruleOn = on }
                if on { readWiFiNow() }
            })) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Depends on the Wi-Fi network")
                    Text("Run only on some networks, such as at home, or never on some, such as a café.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if s.ruleOn {
                VStack(alignment: .leading, spacing: 10) {
                    Picker("", selection: $s.ruleMode) {
                        Text("Only on these networks").tag(NetworkRule.Mode.onlyOn)
                        Text("Not on these networks").tag(NetworkRule.Mode.notOn)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(maxWidth: 360, alignment: .leading)
                    ForEach(s.networks, id: \.self) { n in
                        HStack(spacing: 6) {
                            Image(systemName: "wifi").foregroundStyle(.secondary)
                            Text(n)
                            if n == wifiNow { Text("this Mac is on it").font(.caption).foregroundStyle(.secondary) }
                            Spacer()
                            Button { s.networks.removeAll { $0 == n } } label: { Image(systemName: "minus.circle") }
                                .buttonStyle(.borderless)
                                .help("Remove \(n)")
                        }
                    }
                    HStack(spacing: 6) {
                        if let w = wifiNow, !s.networks.contains(w) {
                            Button {
                                s.addNetwork(w)
                            } label: {
                                Label("Add “\(w)”", systemImage: "wifi")
                            }
                            .help("The network this Mac is on now")
                        }
                        let others = savedWiFi.filter { !s.networks.contains($0) && $0 != wifiNow }
                        if !others.isEmpty {
                            Menu("Saved networks") {
                                ForEach(others, id: \.self) { n in Button(n) { s.addNetwork(n) } }
                            }
                            .menuStyle(.borderlessButton)
                            .fixedSize()
                            .help("Networks this Mac has joined before")
                        }
                        Spacer(minLength: 0)
                    }
                    HStack(spacing: 6) {
                        TextField("", text: $s.newNetwork, prompt: Text("Or type a Wi-Fi name"))
                            .textFieldStyle(.roundedBorder)
                            .onSubmit { s.addNetwork(s.newNetwork); s.newNetwork = "" }
                        Button("Add") { s.addNetwork(s.newNetwork); s.newNetwork = "" }
                            .disabled(s.newNetwork.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                    if wifiDenied {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text("Tunnels can't read the Wi-Fi name until you allow it in Location Services. Until then this Mac counts as on no listed network.")
                                .font(.caption)
                                .foregroundStyle(Tint.amber)
                                .fixedSize(horizontal: false, vertical: true)
                            Button("Open Settings") { MacWiFi.shared.openSettings() }
                                .controlSize(.small)
                        }
                    }
                }
                .padding(12)
                .card()
                .onAppear { readWiFiNow() }
                .onReceive(NotificationCenter.default.publisher(for: MacWiFi.permissionChanged)) { _ in readWiFiNow() }
            }
        }
    }

    private func readWiFiNow() {
        let wifi = MacWiFi.shared
        wifi.askIfNeeded()
        wifiNow = wifi.current()
        wifiDenied = wifi.denied
        DispatchQueue.global().async {
            let saved = wifi.savedNetworks()
            DispatchQueue.main.async { savedWiFi = saved }
        }
    }

    private var jumpSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Toggle("Go through a jump host", isOn: $s.useJump.animation())
            if s.useJump {
                VStack(alignment: .leading, spacing: 10) {
                    Field("Jump host") {
                        HStack(spacing: 6) {
                            TextField("", text: $s.jumpHost, prompt: Text("bastion.example.net"))
                                .textFieldStyle(.roundedBorder)
                            Text("port").foregroundStyle(.secondary)
                            TextField("", text: $s.jumpPort).textFieldStyle(.roundedBorder).frame(width: 60)
                        }
                    }
                    Field("Jump user") {
                        TextField("", text: $s.jumpUser).textFieldStyle(.roundedBorder).frame(maxWidth: 220)
                    }
                    Field("Jump key") { KeyPicker(path: $s.jumpKey) }
                }
                .padding(12)
                .card()
            }
        }
    }

    @ViewBuilder
    private var messages: some View {
        if !s.notes.isEmpty || !s.problems.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(s.notes, id: \.self) { Label($0, systemImage: "info.circle").font(.callout) }
                ForEach(s.problems, id: \.message) { p in
                    Label(p.message, systemImage: p.isWarning ? "exclamationmark.triangle.fill" : "xmark.octagon.fill")
                        .font(.callout)
                        .foregroundStyle(p.isWarning ? Tint.amber : Tint.red)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(12)
            .card()
        }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 14) {
            if describes {
                DescribeBox(filled: s.described != nil, isDescribing: $s.isDescribing) { q, a, cancel in
                    await ai.describe(q, a, cancel).map { d in { s.fill(fromDescription: d) } }
                }
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) { if let d = s.described { Understood(understood: d.understood, choose: d.choose, plain: d.plain) } else { templates } }
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                foldedCommand
            } else {
                templates
                Spacer(minLength: 8)
                SectionTitle("The command Tunnels runs")
                command(150)
                Button("Copy command", action: copyCommand)
                    .softButton()
                    .controlSize(.small)
            }
        }
        .padding(describes ? 16 : 18)
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private var foldedCommand: some View {
        VStack(alignment: .leading, spacing: 10) {
            Rule()
            HStack(spacing: 6) {
                Button { withAnimation { showsCommand.toggle() } } label: {
                    HStack(spacing: 6) {
                        Icon(.down, 13).rotationEffect(.degrees(showsCommand ? 0 : -90)).foregroundStyle(Tint.dim)
                        Text("The command Tunnels runs").font(.system(size: 12.5, weight: .semibold))
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityValue(showsCommand ? "Shown" : "Hidden")
                Spacer(minLength: 0)
                Button("Copy", action: copyCommand).softButton().controlSize(.small).accessibilityLabel("Copy command")
            }
            if showsCommand { command(110) }
        }
    }

    private func command(_ height: CGFloat) -> some View {
        ScrollView {
            Text(model.supervisor.builder.commandLine(for: s.tunnel))
                .font(.system(.caption, design: .monospaced))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(height: height)
        .padding(8)
        .card(cornerRadius: 10)
    }

    private func copyCommand() { model.copy(model.supervisor.builder.commandLine(for: s.tunnel)) }

    @ViewBuilder
    private var templates: some View {
        SectionTitle("Start from a template")
        ForEach(TunnelTemplate.allCases, id: \.self) { tpl in
            Button { s.apply(tpl) } label: {
                HStack(spacing: 10) {
                    Image(systemName: tpl.symbol)
                        .frame(width: 22)
                        .foregroundStyle(Tint.blue)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(tpl.title).font(.callout.weight(.medium))
                        Text(tpl.subtitle).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                }
                .padding(8)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .card(cornerRadius: 10)
        }
    }

    private var bottomBar: some View {
        HStack(spacing: 10) {
            Button("Test connection") { test() }
                .softButton()
                .disabled(s.busy)
            Text(loginNote)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(2)
            Spacer()
            if s.busy { ProgressView().controlSize(.small) }
            Button("Cancel") { dismiss() }
                .softButton()
                .keyboardShortcut(.cancelAction)
            Button(s.isNew ? "Save and start" : "Save") { save() }
                .prominentButton()
                .keyboardShortcut(s.isDescribing ? nil : .defaultAction)
                .disabled(s.busy)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
    }

    private var loginNote: String {
        let host = s.host.trimmingCharacters(in: .whitespaces)
        guard !host.isEmpty else { return "A test is one login, and counts toward the 3 allowed per server every 10 minutes." }
        let budget = model.supervisor.loginBudget(for: ServerKey(host: host, port: Int(s.port) ?? 22))
        let used = budget.used > 0 ? " \(budget.used) used so far." : ""
        return "Uses 1 of \(budget.limit) logins allowed to \(Route.short(host)) every 10 minutes.\(used)"
    }

    // MARK: Checks and actions

    private func runChecks() async {
        try? await Task.sleep(nanoseconds: 450_000_000)
        if Task.isCancelled { return }
        let host = s.host.trimmingCharacters(in: .whitespaces)
        let key = s.keyPath
        let tunnelID = s.id
        let drafts = s.forwards
        let others = model.tunnels.filter { $0.id != tunnelID }
        var held = Set<Int>()
        if let old = model.manager.tunnel(tunnelID), !old.paused {
            held = Set(old.forwards.filter { $0.kind != .remote }.map(\.listenPort))
        }
        if host.isEmpty { s.hostCheck = .none } else { s.hostCheck = .checking }

        let result = await Task.detached(priority: .userInitiated) { () -> (EditorState.HostCheck, (Bool, String)?, [UUID: (String?, Int?)]) in
            var hostCheck = EditorState.HostCheck.none
            if !host.isEmpty {
                hostCheck = TunnelValidator.resolves(host) ? .found(host) : .notFound(host)
            }
            var keyCheck: (Bool, String)?
            if !key.isEmpty {
                if let p = TunnelValidator.keyProblem(key) {
                    keyCheck = (false, p)
                } else if KeyInspector.isEncrypted(path: key) {
                    keyCheck = (true, "Has a passphrase · unlock it once with ssh-add --apple-use-keychain")
                } else {
                    keyCheck = (true, "Readable · only this key is offered")
                }
            }
            var issues: [UUID: (String?, Int?)] = [:]
            let usedByOthers = Set(others.flatMap { $0.forwards.compactMap { $0.kind == .remote ? nil : $0.listenPort } })
            let mine = Set(drafts.compactMap(\.localPort))
            for d in drafts {
                guard let p = d.localPort, (1...65535).contains(p), !held.contains(p) else { continue }
                if usedByOthers.contains(p) {
                    issues[d.id] = ("another tunnel", PortCheck.nextFree(after: p, avoiding: usedByOthers.union(mine)))
                } else if !TunnelValidator.isLocalPortFree(p) {
                    issues[d.id] = (PortCheck.owner(of: p), PortCheck.nextFree(after: p, avoiding: usedByOthers.union(mine)))
                }
            }
            return (hostCheck, keyCheck, issues)
        }.value
        if Task.isCancelled { return }
        s.hostCheck = result.0
        s.keyCheck = result.1.map { (ok: $0.0, text: $0.1) }
        s.portIssues = result.2.mapValues { (owner: $0.0, suggestion: $0.1) }
    }

    private func test() {
        let problems = TunnelValidator.validate(s.tunnel, checkSystem: false).filter { !$0.isWarning }
        if !problems.isEmpty { s.problems = problems; return }
        s.problems = []
        testing = s.tunnel
    }

    private func save() {
        var t = s.tunnel
        if let old = model.manager.tunnel(t.id) { t = t.keepingHiddenFields(of: old) }
        if s.isNew { t.paused = false }
        let others = model.tunnels
        // Ports this tunnel already holds while running are not "in use".
        var held = Set<Int>()
        if let old = model.manager.tunnel(t.id), !old.paused {
            held = Set(old.forwards.filter { $0.kind != .remote }.map(\.listenPort))
        }
        s.busy = true
        Task.detached {
            // Resolving the host name can take a moment: off the main thread.
            let problems = TunnelValidator.validate(t, others: others, portsHeldByThisTunnel: held)
            await MainActor.run {
                s.busy = false
                s.problems = problems
                if !problems.contains(where: { !$0.isWarning }) {
                    model.save(t)
                    model.showToast(s.isNew ? "Saved \(t.name). Starting…" : "Saved \(t.name)")
                    dismiss()
                }
            }
        }
    }
}

/// A labelled field with an optional live check under it.
struct Field<Content: View, Check: View>: View {
    let label: String
    let content: Content
    let check: Check

    init(_ label: String, @ViewBuilder content: () -> Content, @ViewBuilder check: () -> Check) {
        self.label = label
        self.content = content()
        self.check = check()
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(label)
                .foregroundStyle(.secondary)
                .frame(width: 100, alignment: .trailing)
            VStack(alignment: .leading, spacing: 4) {
                content
                check
            }
        }
    }
}

extension Field where Check == EmptyView {
    init(_ label: String, @ViewBuilder content: () -> Content) {
        self.init(label, content: content, check: { EmptyView() })
    }
}

/// "✓ Found cloud-01.example.net" under a field.
struct CheckLine: View {
    let ok: Bool?
    let text: String
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            switch ok {
            case .some(true): Image(systemName: "checkmark.circle.fill").foregroundStyle(Tint.green)
            case .some(false): Image(systemName: "xmark.octagon.fill").foregroundStyle(Tint.red)
            case .none: ProgressView().controlSize(.mini)
            }
            Text(text).fixedSize(horizontal: false, vertical: true)
        }
        .font(.caption)
        .foregroundStyle(.secondary)
    }
}

struct ForwardRow: View {
    @Binding var f: ForwardDraft
    let issue: (owner: String?, suggestion: Int?)?
    let canRemove: Bool
    var onRemove: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                switch f.kind {
                case .local:
                    Text("This Mac's port")
                    port($f.listenPort)
                    Text("to")
                    TextField("", text: $f.targetHost, prompt: Text("localhost"))
                        .textFieldStyle(.roundedBorder)
                        .help("As the server sees it: localhost is the server itself.")
                    Text("port")
                    port($f.targetPort)
                case .remote:
                    Text("Server's port")
                    port($f.listenPort)
                    Text("to")
                    TextField("", text: $f.targetHost, prompt: Text("localhost"))
                        .textFieldStyle(.roundedBorder)
                        .help("As this Mac sees it: localhost is this Mac.")
                    Text("port")
                    port($f.targetPort)
                case .dynamic:
                    Text("SOCKS proxy on this Mac's port")
                    port($f.listenPort)
                    Spacer()
                }
                if canRemove {
                    Button(role: .destructive, action: onRemove) { Image(systemName: "minus.circle") }
                        .buttonStyle(.borderless)
                        .help("Remove this forward")
                }
            }
            .font(.callout)

            if f.kind == .local, f.isComplete {
                HStack(spacing: 6) {
                    Text("In the browser").font(.caption).foregroundStyle(.secondary)
                    Picker("", selection: $f.web) {
                        Text("Guess (\(Self.label(Forward.guessWeb(port: Int(f.listenPort) ?? 0, targetPort: Int(f.targetPort) ?? 0))))").tag(WebScheme?.none)
                        Divider()
                        ForEach(WebScheme.allCases, id: \.self) { w in Text(Self.label(w)).tag(WebScheme?.some(w)) }
                    }
                    .labelsHidden()
                    .controlSize(.small)
                    .fixedSize()
                    .help("How “Open” on the tunnel's card opens this port")
                    if (f.web ?? Forward.guessWeb(port: Int(f.listenPort) ?? 0, targetPort: Int(f.targetPort) ?? 0)) != .none {
                        TextField("", text: $f.openPath, prompt: Text("/path"))
                            .textFieldStyle(.roundedBorder)
                            .controlSize(.small)
                            .frame(width: 120)
                            .help("The page Open goes to, such as /d/home")
                    }
                }
            }

            if f.kind == .remote {
                HStack(spacing: 6) {
                    Text("Server listens on").font(.caption).foregroundStyle(.secondary)
                    TextField("", text: $f.bindAddress, prompt: Text("localhost"))
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 160)
                }
                if f.forward.needsGatewayPorts {
                    Label(Wording.gatewayPortsWarning, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(Tint.amber)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            if let issue, let p = Int(f.listenPort) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Tint.amber)
                    Group {
                        if let owner = issue.owner {
                            Text("Port \(p) is already used on this Mac by ") + Text(owner).bold() + Text(". Stop it, or use another port.")
                        } else {
                            Text("Port \(p) is already used on this Mac by another program. Stop it, or use another port.")
                        }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    if let n = issue.suggestion {
                        Button("Use \(String(n))") { f.listenPort = String(n) }
                            .softButton()
                            .controlSize(.small)
                    }
                }
                .font(.caption)
            }
        }
        .padding(12)
        .card()
    }

    static func label(_ w: WebScheme) -> String {
        switch w {
        case .https: return "https://"
        case .http: return "http://"
        case .none: return "Not a website"
        }
    }

    private func port(_ text: Binding<String>) -> some View {
        TextField("", text: text, prompt: Text("port"))
            .textFieldStyle(.roundedBorder)
            .frame(width: 64)
            .monospacedDigit()
    }
}

/// Chooses a key file. Only its path is stored; the key is never copied.
struct KeyPicker: View {
    @Binding var path: String

    var body: some View {
        HStack {
            Text(path.isEmpty ? "None chosen" : (path as NSString).abbreviatingWithTildeInPath)
                .foregroundStyle(path.isEmpty ? .secondary : .primary)
                .lineLimit(1)
                .truncationMode(.middle)
                .font(.system(.callout, design: .monospaced))
            Button("Choose…") { choose() }.controlSize(.small)
        }
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.title = "Choose the private key file"
        panel.message = "Pick the private key (not the .pub file). Tunnels stores only its location."
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.showsHiddenFiles = true
        panel.directoryURL = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".ssh")
        if panel.runModal() == .OK, let url = panel.url { path = url.path }
    }
}

/// Who holds a local port, and a free one nearby (see `PortOwner` in the core).
enum PortCheck {
    static func owner(of port: Int) -> String? { PortOwner.lookup(port)?.name }

    static func nextFree(after port: Int, avoiding: Set<Int>) -> Int? {
        PortOwner.nextFreePort(after: port, taken: avoiding, range: 50)
    }
}

/// This Mac ⇄ server ⇄ target, drawn for the first forward.
struct TunnelDiagram: View {
    let forward: Forward
    let server: String
    let jump: String?

    var body: some View {
        HStack(spacing: 0) {
            switch forward.kind {
            case .local:
                node("laptopcomputer", "This Mac", portText(forward.listenPort))
                pipe
                node("server.rack", server, jump.map { "via \($0)" })
                link
                node(Route.isLoopback(forward.targetHost) ? "app.connected.to.app.below.fill" : "network",
                     Route.isLoopback(forward.targetHost) ? "On the server" : Route.short(forward.targetHost),
                     portText(forward.targetPort))
            case .remote:
                node("server.rack", server, portText(forward.listenPort))
                pipe
                node("laptopcomputer", "This Mac", jump.map { "via \($0)" })
                link
                node(Route.isLoopback(forward.targetHost) ? "app.connected.to.app.below.fill" : "network",
                     Route.isLoopback(forward.targetHost) ? "On this Mac" : Route.short(forward.targetHost),
                     portText(forward.targetPort))
            case .dynamic:
                node("laptopcomputer", "This Mac", forward.listenPort > 0 ? "SOCKS :\(forward.listenPort)" : "SOCKS")
                pipe
                node("server.rack", server, jump.map { "via \($0)" })
                link
                node("globe", "The internet", "from the server")
            }
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Wording.describe(forward))
    }

    private func portText(_ p: Int) -> String? { p > 0 ? "port \(p)" : nil }

    private func node(_ symbol: String, _ title: String, _ subtitle: String?) -> some View {
        VStack(spacing: 4) {
            Image(systemName: symbol)
                .font(.system(size: 22, weight: .regular))
                .frame(width: 46, height: 46)
                .background(Circle().fill(Tint.blueBack))
                .foregroundStyle(Tint.blue)
            Text(title).font(.caption.weight(.semibold)).lineLimit(1)
            Text(subtitle ?? " ").font(.caption2).foregroundStyle(.secondary).lineLimit(1)
        }
        .frame(width: 112)
    }

    private var pipe: some View {
        VStack(spacing: 3) {
            Capsule()
                .fill(LinearGradient(colors: [Tint.blue.opacity(0.7), .teal.opacity(0.7)], startPoint: .leading, endPoint: .trailing))
                .frame(height: 6)
            Label("encrypted SSH", systemImage: "lock.fill")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.bottom, 24)
    }

    private var link: some View {
        Rectangle()
            .fill(Color.secondary.opacity(0.4))
            .frame(height: 1)
            .frame(maxWidth: 40)
            .padding(.bottom, 24)
    }
}

/// Fills the editor from an ssh command someone already uses.
struct PasteCommandSheet: View {
    var onFill: (Tunnel, [String]) -> Void
    var onCancel: () -> Void
    @State private var text = ""
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Paste your ssh command").font(.title3.weight(.semibold))
            Text("Tunnels reads the server, user, port, key and the -L, -R and -D forwards. It leaves out everything else and adds its own safe options.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            TextEditor(text: $text)
                .font(.system(.body, design: .monospaced))
                .frame(height: 96)
                .padding(4)
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.3)))
                .onChange(of: text) { error = nil }
            Text(verbatim: "For example: ssh -N -L 9443:localhost:9443 -i ~/.ssh/id_ed25519 me@server.example.com")
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
            if let error {
                Label(error, systemImage: "xmark.octagon.fill")
                    .font(.callout)
                    .foregroundStyle(Tint.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                Button("Cancel", action: onCancel).keyboardShortcut(.cancelAction)
                Button("Fill in") { fill() }
                    .prominentButton()
                    .keyboardShortcut(.defaultAction)
                    .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 560)
        .onAppear {
            // Start with the clipboard when it holds an ssh command.
            if let c = NSPasteboard.general.string(forType: .string),
               case .success = SSHCommandParser.parse(c) {
                text = c.trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
    }

    private func fill() {
        switch SSHCommandParser.parse(text) {
        case .success(let r): onFill(r.tunnel, r.notes)
        case .failure(let e): error = e.description
        }
    }
}
