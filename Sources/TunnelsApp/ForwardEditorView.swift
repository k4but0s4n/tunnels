import AppKit
import SwiftUI
import TunnelsCore

/// Which forward of which tunnel the forward editor shows.
struct ForwardTarget: Codable, Hashable {
    var tunnelID: UUID
    var forwardID: UUID
    /// A new forward to a Docker container ("Forward a Docker container…"):
    /// not in the tunnel until saved.
    var newContainer: Bool?
}

struct ForwardEditorWindow: View {
    let target: ForwardTarget
    @EnvironmentObject private var model: AppModel

    var body: some View {
        if let t = model.tunnels.first(where: { $0.id == target.tunnelID }),
           let f = t.forwards.first(where: { $0.id == target.forwardID }) {
            ForwardEditorView(tunnel: t, forward: f)
        } else if target.newContainer == true, let new = newContainerForward() {
            ForwardEditorView(tunnel: new.0, forward: new.1, startWith: .container)
        } else {
            Text("This forward was removed.").padding(40)
        }
    }

    /// The tunnel with a new forward on a free port, for picking a container.
    private func newContainerForward() -> (Tunnel, Forward)? {
        guard var t = model.tunnels.first(where: { $0.id == target.tunnelID }) else { return nil }
        let used = Set(model.tunnels.flatMap { $0.forwards.map(\.listenPort) })
        var f = Forward.local((8081...8999).first { !used.contains($0) } ?? 8081, 80)
        f.id = target.forwardID
        t.forwards.append(f)
        return (t, f)
    }
}

/// "Edit forward · Cloud": what the forward reaches (a port, a container
/// or a socket on the server), its label, its .localhost name and path,
/// and the jump hosts the tunnel goes through.
struct ForwardEditorView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let tunnel: Tunnel
    let original: Forward

    enum Reach: String, CaseIterable { case port, container, socket }

    @State private var reach: Reach
    @State private var targetHost: String
    @State private var targetPort: String
    @State private var container: String?
    @State private var socket: String
    @State private var label: String
    @State private var localName: String
    @State private var openPath: String
    @State private var hops: [HopDraft]
    @State private var containers: [ServerPorts.Port] = []
    @State private var loading = false
    @State private var lookupNote: String?
    @State private var problems: [TunnelsCore.Problem] = []
    @State private var busy = false

    struct HopDraft: Identifiable, Equatable {
        var id = UUID()
        var host = ""
        var port = "22"
        var user = ""
        var key = ""
        init() {}
        init(_ j: JumpHost) { host = j.host; port = String(j.port); user = j.user; key = j.keyPath }
        var jump: JumpHost { JumpHost(host: host.trimmingCharacters(in: .whitespaces), port: Int(port) ?? 22,
                                      user: user.trimmingCharacters(in: .whitespaces), keyPath: key) }
    }

    init(tunnel: Tunnel, forward f: Forward, startWith: Reach? = nil) {
        self.tunnel = tunnel
        original = f
        _reach = State(initialValue: startWith ?? (f.targetSocket != nil ? .socket : (f.container != nil ? .container : .port)))
        _targetHost = State(initialValue: f.targetHost)
        _targetPort = State(initialValue: f.targetSocket == nil ? String(f.targetPort) : "")
        _container = State(initialValue: f.container)
        _socket = State(initialValue: f.targetSocket ?? "")
        _label = State(initialValue: f.label ?? "")
        _localName = State(initialValue: f.localName ?? "")
        _openPath = State(initialValue: f.openPath ?? "")
        _hops = State(initialValue: tunnel.jumpChain.map(HopDraft.init))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Edit forward · \(tunnel.name)").font(.title3.weight(.semibold))

            if original.kind == .local {
                VStack(alignment: .leading, spacing: 8) {
                    SectionTitle("Reach")
                    Picker("Reach", selection: $reach) {
                        Text("A port").tag(Reach.port)
                        Text("A container").tag(Reach.container)
                        Text("A socket").tag(Reach.socket)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    reachFields
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                SectionTitle("Label")
                TextField("", text: $label, prompt: Text("Grafana"))
                    .textFieldStyle(.roundedBorder)
            }

            if original.kind == .local {
                VStack(alignment: .leading, spacing: 6) {
                    SectionTitle("Open on this Mac at")
                    HStack(spacing: 4) {
                        TextField("", text: $localName, prompt: Text("grafana"))
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 180)
                        Text(".localhost").font(.body.monospaced())
                        Text("instead of localhost:\(original.listenPort)")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                VStack(alignment: .leading, spacing: 6) {
                    SectionTitle("Open at path")
                    TextField("", text: $openPath, prompt: Text("/d/home"))
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 240)
                }
            }

            jumpChain

            ForEach(problems.indices, id: \.self) { i in
                Label(problems[i].message, systemImage: problems[i].isWarning ? "exclamationmark.circle" : "exclamationmark.triangle.fill")
                    .font(.callout)
                    .foregroundStyle(problems[i].isWarning ? Color.secondary : Color.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(busy ? "Checking…" : "Save") { save() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(busy)
            }
        }
        .padding(20)
        .frame(width: 520)
        .onAppear { if reach == .container { loadContainers() } }
        .onChange(of: reach) { _, r in if r == .container && containers.isEmpty { loadContainers() } }
    }

    @ViewBuilder
    private var reachFields: some View {
        switch reach {
        case .port:
            HStack(spacing: 6) {
                Text("On the server").font(.caption).foregroundStyle(.secondary)
                TextField("", text: $targetHost, prompt: Text("localhost"))
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 180)
                Text(":")
                TextField("", text: $targetPort, prompt: Text("port"))
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 70)
                    .monospacedDigit()
            }
        case .container:
            VStack(alignment: .leading, spacing: 0) {
                if loading {
                    HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Asking the server…").foregroundStyle(.secondary) }
                        .padding(10)
                } else if containers.isEmpty {
                    HStack {
                        Text(lookupNote ?? "No containers with a published port.")
                            .font(.callout).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer()
                        Button("Look again") { loadContainers() }.controlSize(.small)
                    }
                    .padding(10)
                }
                ForEach(containers, id: \.port) { c in
                    Button {
                        container = c.container
                        targetPort = String(c.port)
                        targetHost = "localhost"
                    } label: {
                        HStack(spacing: 10) {
                            Text(container == c.container ? "✓" : "")
                                .frame(width: 14)
                                .foregroundStyle(Color.accentColor)
                            Text(c.container ?? "").font(.callout.weight(.medium))
                            Text(c.image ?? "").font(.caption.monospaced()).foregroundStyle(.secondary)
                            Spacer()
                            Text(verbatim: ":\(c.port)").font(.callout.monospacedDigit())
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .background(container == c.container ? Color.accentColor.opacity(0.10) : Color.clear)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(container == c.container ? .isSelected : [])
                }
            }
            .background(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.primary.opacity(0.12)))
            if let c = container {
                Text(Wording.followsContainer(c))
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        case .socket:
            HStack(spacing: 6) {
                Text("Socket on the server").font(.caption).foregroundStyle(.secondary)
                TextField("", text: $socket, prompt: Text("/var/run/docker.sock"))
                    .textFieldStyle(.roundedBorder)
                    .font(.body.monospaced())
            }
        }
    }

    private var jumpChain: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionTitle("Through jump hosts")
            HStack(spacing: 6) {
                chip("This Mac")
                ForEach(hops) { h in
                    Text("→").foregroundStyle(.secondary)
                    chip(h.host.isEmpty ? "new hop" : h.host)
                }
                Text("→").foregroundStyle(.secondary)
                chip(tunnel.name)
                Spacer(minLength: 4)
                Button("+ Add hop") { hops.append(HopDraft()) }
                    .buttonStyle(.link)
            }
            ForEach($hops) { $h in
                HStack(spacing: 6) {
                    TextField("", text: $h.user, prompt: Text("user")).textFieldStyle(.roundedBorder).frame(width: 80)
                    Text("@").foregroundStyle(.secondary)
                    TextField("", text: $h.host, prompt: Text("bastion.example.com")).textFieldStyle(.roundedBorder)
                    TextField("", text: $h.port, prompt: Text("22")).textFieldStyle(.roundedBorder).frame(width: 48)
                    KeyPicker(path: $h.key)
                    Button { hops.removeAll { $0.id == h.id } } label: { Image(systemName: "minus.circle") }
                        .buttonStyle(.borderless)
                        .help("Remove this hop")
                        .accessibilityLabel("Remove the hop \(h.host)")
                }
                .controlSize(.small)
            }
            Text(Wording.jumpChainNote)
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func chip(_ s: String) -> some View {
        Text(s)
            .font(.caption.weight(.medium))
            .lineLimit(1)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(Capsule().fill(Color.primary.opacity(0.07)))
    }

    private func loadContainers() {
        loading = true
        lookupNote = nil
        model.supervisor.serverPorts(tunnel) { outcome, listing in
            DispatchQueue.main.async {
                loading = false
                containers = (listing?.ports ?? []).filter { $0.container != nil }
                if listing == nil { lookupNote = outcome.message }
                else if listing?.docker == false { lookupNote = "Docker didn't answer on \(tunnel.host)." }
            }
        }
    }

    private var edited: Tunnel {
        var t = tunnel
        guard let i = t.forwards.firstIndex(where: { $0.id == original.id }) else { return t }
        var f = t.forwards[i]
        if f.kind == .local {
            switch reach {
            case .port:
                f.targetSocket = nil
                f.container = nil
                f.targetHost = targetHost.trimmingCharacters(in: .whitespaces).isEmpty ? "localhost" : targetHost.trimmingCharacters(in: .whitespaces)
                f.targetPort = Int(targetPort.trimmingCharacters(in: .whitespaces)) ?? f.targetPort
            case .container:
                f.targetSocket = nil
                f.container = container
                f.targetHost = "localhost"
                f.targetPort = Int(targetPort) ?? f.targetPort
            case .socket:
                f.container = nil
                let p = socket.trimmingCharacters(in: .whitespaces)
                f.targetSocket = p.isEmpty ? nil : p
            }
            let name = localName.trimmingCharacters(in: .whitespaces).lowercased()
            f.localName = name.isEmpty ? nil : name
            f.openPath = Forward.cleanPath(openPath).isEmpty ? nil : Forward.cleanPath(openPath)
        }
        let l = label.trimmingCharacters(in: .whitespaces)
        f.label = l.isEmpty ? nil : l
        t.forwards[i] = f
        let chain = hops.map(\.jump)
        t.jump = chain.last
        t.viaJumps = chain.count > 1 ? Array(chain.dropLast()) : nil
        return t
    }

    private func save() {
        let t = edited
        let others = model.tunnels.filter { $0.id != t.id }
        let held = Set(tunnel.paused ? [] : tunnel.forwards.filter { $0.kind != .remote }.map(\.listenPort))
        busy = true
        Task.detached {
            let found = TunnelValidator.validate(t, others: others, portsHeldByThisTunnel: held)
            await MainActor.run {
                busy = false
                problems = found
                if !found.contains(where: { !$0.isWarning }) {
                    model.save(t)
                    model.showToast("Saved \(t.name)")
                    dismiss()
                }
            }
        }
    }
}
