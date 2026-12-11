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

    init(kind: ForwardKind = .local) { self.kind = kind }

    init(_ f: Forward) {
        id = f.id
        kind = f.kind
        listenPort = String(f.listenPort)
        bindAddress = f.bindAddress ?? ""
        targetHost = f.targetHost
        targetPort = f.kind == .dynamic ? "" : String(f.targetPort)
    }

    var forward: Forward {
        Forward(id: id, kind: kind, listenPort: Int(listenPort.trimmingCharacters(in: .whitespaces)) ?? 0,
                bindAddress: kind == .remote && !bindAddress.trimmingCharacters(in: .whitespaces).isEmpty
                    ? bindAddress.trimmingCharacters(in: .whitespaces) : nil,
                targetHost: kind == .dynamic ? "" : targetHost.trimmingCharacters(in: .whitespaces),
                targetPort: kind == .dynamic ? 0 : Int(targetPort.trimmingCharacters(in: .whitespaces)) ?? 0)
    }
}

@MainActor
final class EditorState: ObservableObject {
    @Published var name = ""
    @Published var host = ""
    @Published var port = "22"
    @Published var user = NSUserName()
    @Published var keyPath = ""
    @Published var forwards: [ForwardDraft] = [ForwardDraft()]
    @Published var useJump = false
    @Published var jumpHost = ""
    @Published var jumpPort = "22"
    @Published var jumpUser = ""
    @Published var jumpKey = ""
    @Published var sshConfigHost: String?

    @Published var problems: [Problem] = []
    @Published var notes: [String] = []
    @Published var testResult: (ok: Bool, message: String)?
    @Published var busy = false

    var id = UUID()
    var paused = false
    var isNew = true

    func load(_ t: Tunnel) {
        id = t.id
        paused = t.paused
        isNew = false
        name = t.name
        host = t.host
        port = String(t.port)
        user = t.user
        keyPath = t.keyPath
        forwards = t.forwards.map(ForwardDraft.init)
        sshConfigHost = t.sshConfigHost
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
        var copy = t
        copy.id = id
        copy.paused = paused
        let wasNew = isNew
        load(copy)
        isNew = wasNew
        if t.forwards.isEmpty { forwards = keepForwards.isEmpty ? [ForwardDraft()] : keepForwards }
        if t.jump == nil { useJump = false }
        self.notes = notes
    }

    var tunnel: Tunnel {
        Tunnel(id: id, name: name.trimmingCharacters(in: .whitespaces), host: host.trimmingCharacters(in: .whitespaces),
               port: Int(port.trimmingCharacters(in: .whitespaces)) ?? 0, user: user.trimmingCharacters(in: .whitespaces),
               keyPath: keyPath, forwards: forwards.map(\.forward),
               jump: useJump ? JumpHost(host: jumpHost.trimmingCharacters(in: .whitespaces),
                                        port: Int(jumpPort) ?? 22,
                                        user: jumpUser.trimmingCharacters(in: .whitespaces),
                                        keyPath: jumpKey) : nil,
               sshConfigHost: sshConfigHost, paused: paused)
    }
}

struct EditorView: View {
    let target: EditorTarget
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @StateObject private var s = EditorState()
    @State private var loaded = false

    var body: some View {
        Form {
            Section {
                let aliases = SSHConfig.load().hostAliases
                if !aliases.isEmpty {
                    Picker("From ~/.ssh/config", selection: Binding(
                        get: { s.sshConfigHost ?? "" },
                        set: { if !$0.isEmpty { s.fill(fromConfigHost: $0) } })) {
                        Text("Not used").tag("")
                        ForEach(aliases, id: \.self) { Text($0).tag($0) }
                    }
                }
                TextField("Name", text: $s.name, prompt: Text("Cloud web"))
                TextField("Server", text: $s.host, prompt: Text("server.example.com"))
                TextField("SSH port", text: $s.port)
                TextField("User", text: $s.user)
                KeyPicker(title: "Key file", path: $s.keyPath)
            }

            Section("Forwards") {
                ForEach($s.forwards) { $f in
                    ForwardRow(f: $f) {
                        s.forwards.removeAll { $0.id == f.id }
                    }
                }
                Menu("Add a forward") {
                    Button("Local port to the server") { s.forwards.append(ForwardDraft(kind: .local)) }
                    Button("Server port back to this Mac") { s.forwards.append(ForwardDraft(kind: .remote)) }
                    Button("SOCKS proxy") { s.forwards.append(ForwardDraft(kind: .dynamic)) }
                }
                .fixedSize()
            }

            Section {
                Toggle("Go through a jump host", isOn: $s.useJump)
                if s.useJump {
                    TextField("Jump host", text: $s.jumpHost)
                    TextField("Jump port", text: $s.jumpPort)
                    TextField("Jump user", text: $s.jumpUser)
                    KeyPicker(title: "Jump key file", path: $s.jumpKey)
                }
            }

            if !s.notes.isEmpty || !s.problems.isEmpty || s.testResult != nil {
                Section {
                    ForEach(s.notes, id: \.self) { Label($0, systemImage: "info.circle") }
                    ForEach(s.problems, id: \.message) { p in
                        Label(p.message, systemImage: p.isWarning ? "exclamationmark.triangle" : "xmark.octagon")
                            .foregroundStyle(p.isWarning ? Color.orange : Color.red)
                    }
                    if let r = s.testResult {
                        Label(r.message, systemImage: r.ok ? "checkmark.circle" : "xmark.octagon")
                            .foregroundStyle(r.ok ? Color.green : Color.red)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 560)
        .frame(minHeight: 480)
        .toolbar {
            ToolbarItemGroup(placement: .confirmationAction) {
                if s.busy { ProgressView().controlSize(.small) }
                Button("Test connection") { test() }
                    .disabled(s.busy)
                    .help("Logs in once (ssh -o BatchMode=yes … true). Counts toward the 3-logins-in-10-minutes limit.")
                Button("Save") { save() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(s.busy)
            }
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel") { dismiss() }
            }
        }
        .navigationTitle(s.isNew ? "New tunnel" : "Edit \(s.name)")
        .onAppear {
            guard !loaded else { return }
            loaded = true
            if let id = target.id, let t = model.manager.tunnel(id) { s.load(t) }
            NSApp.activate(ignoringOtherApps: true)
        }
    }

    private func test() {
        s.testResult = nil
        let problems = TunnelValidator.validate(s.tunnel, checkSystem: false).filter { !$0.isWarning }
        if !problems.isEmpty { s.problems = problems; return }
        s.busy = true
        model.supervisor.testConnection(s.tunnel) { ok, msg in
            Task { @MainActor in
                s.busy = false
                s.testResult = (ok, msg)
            }
        }
    }

    private func save() {
        let t = s.tunnel
        let others = model.tunnels
        // Ports this tunnel already holds while running are not "in use".
        var held = Set<Int>()
        if let old = model.manager.tunnel(t.id), model.state(t.id).isUp {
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
                    dismiss()
                }
            }
        }
    }
}

struct ForwardRow: View {
    @Binding var f: ForwardDraft
    var onRemove: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Picker("", selection: $f.kind) {
                    Text("Local port to the server").tag(ForwardKind.local)
                    Text("Server port back to this Mac").tag(ForwardKind.remote)
                    Text("SOCKS proxy").tag(ForwardKind.dynamic)
                }
                .labelsHidden()
                .fixedSize()
                Spacer()
                Button(role: .destructive, action: onRemove) { Image(systemName: "minus.circle") }
                    .buttonStyle(.borderless)
                    .help("Remove this forward")
            }
            switch f.kind {
            case .local:
                HStack {
                    TextField("Local port", text: $f.listenPort).frame(width: 90)
                    Text("to")
                    TextField("Host, seen from the server", text: $f.targetHost)
                    TextField("Port", text: $f.targetPort).frame(width: 70)
                }
            case .remote:
                HStack {
                    TextField("Server port", text: $f.listenPort).frame(width: 90)
                    Text("to")
                    TextField("Host, seen from this Mac", text: $f.targetHost)
                    TextField("Port", text: $f.targetPort).frame(width: 70)
                }
                TextField("Server listens on", text: $f.bindAddress, prompt: Text("localhost"))
                if f.forward.needsGatewayPorts {
                    Text(Wording.gatewayPortsWarning)
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
            case .dynamic:
                TextField("Local port", text: $f.listenPort).frame(width: 90)
            }
            if Int(f.listenPort) != nil && (f.kind == .dynamic || Int(f.targetPort) != nil) {
                Text(Wording.describe(f.forward))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
    }
}

/// Chooses a key file. Only its path is stored; the key is never copied.
struct KeyPicker: View {
    let title: String
    @Binding var path: String

    var body: some View {
        LabeledContent(title) {
            HStack {
                Text(path.isEmpty ? "None chosen" : (path as NSString).abbreviatingWithTildeInPath)
                    .foregroundStyle(path.isEmpty ? .secondary : .primary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Button("Choose…") { choose() }
            }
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
