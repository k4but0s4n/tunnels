import SwiftUI
import TunnelsCore

/// First run: pick servers from ~/.ssh/config, then make a tunnel for each.
struct OnboardingView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var hosts: [HostRow] = []
    @State private var picked: Set<String> = []

    struct HostRow: Identifiable {
        enum Status { case ready, passphrase, noKey }
        var id: String { alias }
        var alias: String
        var detail: String
        var status: Status
        var jump: Bool
        var keyPath: String?
    }

    var body: some View {
        HStack(spacing: 0) {
            steps
                .frame(width: 240)
                .frame(maxHeight: .infinity, alignment: .top)
                .background(Color.primary.opacity(0.03))
            Divider()
            main
        }
        .frame(width: 940, height: 640)
        .task { await load() }
    }

    private var steps: some View {
        VStack(alignment: .leading, spacing: 18) {
            Image(systemName: "point.3.filled.connected.trianglepath.dotted")
                .font(.system(size: 30))
                .foregroundStyle(Color.accentColor)
                .padding(.bottom, 4)
            step(1, "Bring your servers", active: true)
            step(2, "Make a tunnel", active: false)
            step(3, "Keys and passphrases", active: false)
            Spacer()
            Text("Tunnels reads ~/.ssh/config and never writes to it. It stores the path to your key (or which agent key to use), never the key.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(24)
    }

    private func step(_ n: Int, _ title: String, active: Bool) -> some View {
        HStack(spacing: 10) {
            Text("\(n)")
                .font(.callout.weight(.bold))
                .frame(width: 26, height: 26)
                .background(Circle().fill(active ? Color.accentColor : Color.primary.opacity(0.08)))
                .foregroundStyle(active ? Color.white : Color.secondary)
            Text(title)
                .font(.callout.weight(active ? .semibold : .regular))
                .foregroundStyle(active ? .primary : .secondary)
        }
    }

    private var main: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Welcome to Tunnels").font(.largeTitle.weight(.semibold))
            Text(hosts.isEmpty
                 ? "No servers were found in ~/.ssh/config. You can make a tunnel from scratch."
                 : "We found \(hosts.count) server\(hosts.count == 1 ? "" : "s") in your SSH config. Tick the ones you want to use; you'll pick what to forward next.")
                .font(.title3)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            ScrollView {
                VStack(spacing: 8) {
                    ForEach(hosts) { h in row(h) }
                }
            }

            if let h = hosts.first(where: { picked.contains($0.alias) && $0.status == .passphrase }), let key = h.keyPath {
                VStack(alignment: .leading, spacing: 6) {
                    Text("\(h.alias)'s key has a passphrase. Add it to the Keychain once, then Tunnels can use it without asking:")
                        .font(.callout)
                    CodeLine("ssh-add --apple-use-keychain \(shellQuote(key))")
                }
                .padding(12)
                .card()
            }

            HStack {
                Button("Skip, I'll start from scratch") {
                    model.didOnboard = true
                    model.show(.editor(EditorTarget()))
                    dismiss()
                }
                .buttonStyle(.link)
                Spacer()
                Button("Continue with \(picked.count) server\(picked.count == 1 ? "" : "s")") { proceed() }
                    .prominentButton()
                    .keyboardShortcut(.defaultAction)
                    .disabled(picked.isEmpty)
            }
        }
        .padding(28)
    }

    private func row(_ h: HostRow) -> some View {
        let on = picked.contains(h.alias)
        return Button {
            if h.status == .noKey { return }
            if on { picked.remove(h.alias) } else { picked.insert(h.alias) }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: on ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(on ? Color.accentColor : Color.secondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text(h.alias).font(.body.weight(.semibold))
                    Text(h.detail).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
                Spacer()
                if h.jump { badge("Jump host", "arrow.triangle.branch", .blue) }
                switch h.status {
                case .ready: badge("Ready", "checkmark.circle.fill", .green)
                case .passphrase: badge("Key has a passphrase", "key.fill", .orange)
                case .noKey: badge("Needs a key", "exclamationmark.triangle.fill", .red)
                }
            }
            .padding(12)
            .contentShape(Rectangle())
            .opacity(h.status == .noKey ? 0.6 : 1)
        }
        .buttonStyle(.plain)
        .card(highlighted: on)
        .help(h.status == .noKey ? "No key file is set for this host. Tunnels needs a key; it never uses passwords." : "")
    }

    private func badge(_ text: String, _ symbol: String, _ color: Color) -> some View {
        Label(text, systemImage: symbol)
            .font(.caption.weight(.medium))
            .foregroundStyle(color)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(Capsule().fill(color.opacity(0.12)))
    }

    private func load() async {
        let rows = await Task.detached { () -> [HostRow] in
            let config = SSHConfig.load()
            return config.hostAliases.map { alias in
                let r = config.resolve(alias)
                var parts = ["\(r.user)@\(r.hostName)"]
                if r.port != 22 { parts.append("port \(r.port)") }
                if let j = r.proxyJump { parts.append("through \(j)") }
                let status: HostRow.Status
                if let agent = r.identityAgent {
                    parts.append("key from " + AgentPreset.name(forSocket: agent))
                    status = .ready
                } else if let k = r.identityFile, TunnelValidator.keyProblem(k) == nil {
                    parts.append("key " + (k as NSString).abbreviatingWithTildeInPath)
                    status = KeyInspector.isEncrypted(path: k) ? .passphrase : .ready
                } else {
                    parts.append("No key file set. Tunnels needs a key; it never uses passwords.")
                    status = .noKey
                }
                return HostRow(alias: alias, detail: parts.joined(separator: " · "), status: status,
                               jump: r.proxyJump != nil, keyPath: r.identityFile)
            }
        }.value
        hosts = rows
        // Each pick opens an editor, so only pre-tick a short list.
        picked = rows.count <= 4 ? Set(rows.filter { $0.status != .noKey }.map(\.alias)) : []
    }

    private func proceed() {
        model.didOnboard = true
        for alias in hosts.map(\.alias) where picked.contains(alias) {
            model.show(.editor(EditorTarget(configHost: alias)))
        }
        dismiss()
    }
}
