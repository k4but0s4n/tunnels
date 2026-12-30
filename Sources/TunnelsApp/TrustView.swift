import SwiftUI
import TunnelsCore

/// Meeting a server for the first time, or finding that its identity changed.
/// A new server can be trusted here after checking its fingerprint. A changed
/// key is never accepted here: the person removes the old one in Terminal.
struct TrustView: View {
    let target: TrustTarget
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var scanned: [ScannedHostKey]?
    @State private var known: [String] = []
    @State private var scanProblem: String?
    @State private var error: String?

    private var name: String { Route.short(target.host) }
    private var tunnel: Tunnel? { target.tunnelID.flatMap { id in model.tunnels.first { $0.id == id } } }
    /// Behind a jump host, ssh-keyscan cannot reach the server.
    private var behindJump: Bool { tunnel?.jump != nil && tunnel?.host == target.host }
    private var affected: [Tunnel] {
        let key = ServerKey(host: target.host, port: target.port)
        return model.tunnels.filter { $0.servers.contains(key) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if target.kind == .unknown { unknownBody } else { changedBody }
        }
        .padding(24)
        .frame(width: 560)
        .task { await load() }
    }

    // MARK: First meeting

    @ViewBuilder private var unknownBody: some View {
        header(symbol: "person.badge.shield.checkmark", color: .blue,
               title: "First time meeting \(name)",
               subtitle: "Check its identity once, then Tunnels remembers it.")

        if behindJump, let t = tunnel {
            Text(Wording.hostKeyUnknown(t))
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
            HStack {
                Spacer()
                Button("Close") { dismiss() }.prominentButton()
            }
        } else {
            fingerprintCard(title: "Server key fingerprint", keys: scanned.map { Array($0.prefix(1)) }, empty: scanProblem)

            VStack(alignment: .leading, spacing: 6) {
                Text("Compare it with what the server's owner or hosting panel shows. On the server itself, this prints it:")
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
                CodeLine("ssh-keygen -lf /etc/ssh/ssh_host_\((scanned?.first?.shortType ?? "ED25519").lowercased())_key.pub")
                Text("It will be added to ~/.ssh/known_hosts, like ssh does.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if let error {
                Label(error, systemImage: "xmark.octagon.fill").foregroundStyle(Tint.red).font(.callout)
            }

            HStack {
                Text("Reading the key counts as one of the 3 logins allowed every 10 minutes.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Not now") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("It matches: trust \(name)") { trust() }
                    .prominentButton()
                    .disabled(scanned?.first == nil)
            }
        }
    }

    // MARK: Changed key

    @ViewBuilder private var changedBody: some View {
        let stopped = affected.filter { model.state($0.id).isFailed }
        header(symbol: "exclamationmark.shield.fill", color: .red,
               title: "\(name)'s identity has changed",
               subtitle: stoppedLine(stopped))

        HStack(alignment: .top, spacing: 12) {
            fingerprintBox(title: "Known to this Mac", lines: known.isEmpty ? ["(none found)"] : known.map(HostKeys.grouped))
            fingerprintBox(title: "Seen now", lines: scanned.map { $0.isEmpty ? [scanProblem ?? "Could not read it"] : $0.map { "\($0.shortType)  " + HostKeys.grouped($0.fingerprint) } }
                           ?? [scanProblem ?? "Reading…"], warn: true)
        }

        Text("This happens when a server is reinstalled, or when someone is intercepting the connection. Ask whoever runs \(name) before you go on. If the change is expected, remove the old key and test again:")
            .font(.callout)
            .fixedSize(horizontal: false, vertical: true)
        CodeLine(removeCommand)
        Label("Tunnels never accepts a changed key for you.", systemImage: "lock.shield")
            .font(.callout.weight(.medium))

        HStack {
            Spacer()
            Button("Copy command") { model.copy(removeCommand, toast: "Copied the command") }.softButton()
            Button("Keep stopped") { dismiss() }
                .prominentButton()
                .keyboardShortcut(.defaultAction)
        }
    }

    private var removeCommand: String {
        "ssh-keygen -R " + shellQuote(HostKeys.knownHostsName(host: target.host, port: target.port))
    }

    private func stoppedLine(_ stopped: [Tunnel]) -> String {
        guard let first = stopped.first else { return "Tunnels to this server will stop until this is resolved." }
        if stopped.count == 1 { return "“\(first.name)” stopped." }
        let others = stopped.count - 1
        return "“\(first.name)” and \(others) other tunnel\(others == 1 ? "" : "s") stopped."
    }

    // MARK: Pieces

    private func header(symbol: String, color: Color, title: String, subtitle: String) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: symbol)
                .font(.system(size: 26))
                .foregroundStyle(color)
                .frame(width: 48, height: 48)
                .background(Circle().fill(color.opacity(0.12)))
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.title3.weight(.semibold))
                Text(subtitle).font(.callout).foregroundStyle(.secondary)
            }
        }
    }

    private func fingerprintCard(title: String, keys: [ScannedHostKey]?, empty: String?) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            SectionTitle(title + (keys?.first.map { " · \($0.shortType)" } ?? ""))
            if let k = keys?.first {
                Text(HostKeys.grouped(k.fingerprint))
                    .font(.system(.body, design: .monospaced).weight(.medium))
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            } else if let empty {
                Text(empty).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else {
                HStack { ProgressView().controlSize(.small); Text("Asking \(name) for its key…").foregroundStyle(.secondary) }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .card()
    }

    private func fingerprintBox(title: String, lines: [String], warn: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            SectionTitle(title)
            ForEach(lines, id: \.self) { l in
                Text(l)
                    .font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill((warn ? Color.red : Color.primary).opacity(warn ? 0.08 : 0.045)))
    }

    // MARK: Work

    private func load() async {
        let host = target.host, port = target.port
        known = await Task.detached { HostKeys.knownFingerprints(host: host, port: port) }.value
        if target.kind == .unknown && !known.isEmpty {
            scanProblem = "This Mac already knows \(name). Close this and press Reconnect."
            scanned = []
            return
        }
        if behindJump { return }
        if let wait = model.supervisor.reserveConnection(to: [ServerKey(host: host, port: port)]) {
            let read = target.kind == .unknown ? HostKeys.lastRead(host: host, port: port) : []
            if !read.isEmpty { scanned = read; return }
            scanProblem = "Not asking now: \(name) has had \(model.supervisor.loginLimit(for: ServerKey(host: host, port: port))) logins in the last 10 minutes. Try again after \(wait.formatted(date: .omitted, time: .shortened))."
            scanned = []
            return
        }
        let short = name
        let (keys, problem) = await Task.detached { () -> ([ScannedHostKey], String?) in
            let k = HostKeys.scan(host: host, port: port)
            return (k, k.isEmpty ? Wording.noHostKey(short, host: host) : nil)
        }.value
        scanProblem = problem
        scanned = keys
    }

    private func trust() {
        guard let key = scanned?.first else { return }
        do {
            try HostKeys.trust(key, host: target.host, port: target.port)
        } catch {
            self.error = "\(error)"
            return
        }
        for t in affected where model.state(t.id).isFailed { model.reconnect(t.id) }
        TerminalModel.shared.trusted(ServerKey(host: target.host, port: target.port))
        MonitorModel.shared.trusted(ServerKey(host: target.host, port: target.port))
        model.showToast("Trusted \(name)")
        dismiss()
    }
}

/// A command to copy, in a monospaced box.
struct CodeLine: View {
    let text: String
    init(_ text: String) { self.text = text }
    @EnvironmentObject private var model: AppModel

    var body: some View {
        HStack {
            Text(text)
                .font(.system(.callout, design: .monospaced))
                .textSelection(.enabled)
                .lineLimit(2)
            Spacer(minLength: 6)
            Button {
                model.copy(text, toast: "Copied")
            } label: {
                Image(systemName: "doc.on.doc")
            }
            .buttonStyle(.borderless)
            .help("Copy")
            .accessibilityLabel("Copy the command")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.06)))
    }
}
