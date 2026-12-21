import AppKit
import SwiftUI
import TunnelsCore

/// "Share a port from this Mac" (Share window mockup): a port, through your
/// own server or the free relay, inspect requests, a password, keep awake,
/// when it stops, and once it's up the QR code, the link and the inspector.
struct SharePortView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss

    enum Through: Hashable { case server, relay }

    @State private var localPort = ""
    @State private var found: LocalServer?
    @State private var through: Through = .relay
    @State private var server: UUID?
    @State private var inspect = true
    @State private var usePassword = false
    @State private var password = ShareGate.newPassword()
    @State private var lasts: ShareView.Lasts = .hour
    @State private var shared: UUID?
    @State private var copied = false
    @State private var error: String?

    private let relay = ShareRelay.defaultRelay
    private var servers: [Tunnel] { Share.reusable(model.tunnels) }
    private var port: Int? { Int(localPort.trimmingCharacters(in: .whitespaces)) }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 12) {
                GridRow {
                    Text("Port on this Mac").foregroundStyle(.secondary)
                    HStack(spacing: 10) {
                        TextField("", text: $localPort, prompt: Text(verbatim: "3000"))
                            .textFieldStyle(.roundedBorder).frame(width: 90)
                            .disabled(shared != nil)
                        if let f = found, f.port == port {
                            Text("\(f.name) (\(f.program)), found running").foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                }
                GridRow {
                    Text("Through").foregroundStyle(.secondary)
                    Picker("Through", selection: $through) {
                        Text("Your server").tag(Through.server)
                        Text("Free relay").tag(Through.relay)
                    }
                    .labelsHidden().pickerStyle(.segmented).frame(maxWidth: 340)
                    .disabled(shared != nil)
                }
                GridRow {
                    Text(through == .relay ? "Relay" : "Server").foregroundStyle(.secondary)
                    if through == .relay {
                        Picker("Relay", selection: .constant(relay.id)) {
                            Text("\(relay.name) (no account)").tag(relay.id)
                        }
                        .labelsHidden().frame(maxWidth: 340)
                    } else if servers.isEmpty {
                        HStack {
                            Text("No server is set up for sharing yet.").foregroundStyle(.secondary)
                            Button("Set up…") {
                                if let t = model.tunnels.first { model.show(.share(t.id)) }
                            }
                            .disabled(model.tunnels.isEmpty)
                        }
                    } else {
                        Picker("Server", selection: $server) {
                            ForEach(servers) { t in
                                Text("\(t.name) · \(Share.domain(of: t.publicURL ?? "") ?? t.host)").tag(Optional(t.id))
                            }
                        }
                        .labelsHidden().frame(maxWidth: 340)
                        .disabled(shared != nil)
                    }
                }
            }

            if through == .relay {
                (Text("Traffic passes through \(relay.name).").bold()
                 + Text(" Free links change each time you share. Tunnels uses its own relay key, never your server keys."))
                    .font(.callout)
                    .foregroundStyle(Color(nsColor: .init(name: nil) { a in
                        a.bestMatch(from: [.darkAqua]) == .darkAqua ? NSColor(red: 0.98, green: 0.86, blue: 0.55, alpha: 1)
                                                                     : NSColor(red: 0.45, green: 0.32, blue: 0.0, alpha: 1)
                    }))
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.yellow.opacity(0.14), in: RoundedRectangle(cornerRadius: 10))
                    .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.yellow.opacity(0.45)))
                    .fixedSize(horizontal: false, vertical: true)
            }

            options

            if let id = shared, let t = model.tunnels.first(where: { $0.id == id }) {
                result(t)
            }

            if let error {
                Label(error, systemImage: "xmark.octagon.fill").font(.callout).foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack {
                Spacer()
                if let id = shared {
                    Button("Close") { dismiss() }.keyboardShortcut(.cancelAction)
                    Button("Stop sharing") { model.pause(id); shared = nil; copied = false }
                        .buttonStyle(.borderedProminent).tint(.red)
                } else {
                    Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                    Button("Share") { share() }
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(.defaultAction)
                        .disabled(port == nil || (through == .server && server == nil))
                }
            }
        }
        .padding(22)
        .frame(width: 560)
        .onAppear {
            server = server ?? servers.first?.id
            if !servers.isEmpty { through = .server }
            findPort()
        }
        .onReceive(Timer.publish(every: 0.5, on: .main, in: .common).autoconnect()) { _ in copyOnce() }
    }

    private var options: some View {
        VStack(spacing: 0) {
            OptionToggle(title: "Inspect requests", detail: "See, replay and copy each webhook", isOn: $inspect)
            Divider()
            OptionToggle(title: "Password", detail: usePassword ? "The browser asks for it first; any user name works" : "Ask for one before anything opens",
                         isOn: $usePassword)
            if usePassword {
                HStack {
                    TextField("", text: $password).textFieldStyle(.roundedBorder).font(.body.monospaced())
                        .accessibilityLabel("The share's password")
                    Button { password = ShareGate.newPassword() } label: { Image(systemName: "arrow.clockwise") }
                        .buttonStyle(.borderless).help("Make a new password").accessibilityLabel("Make a new password")
                }
                .padding(.horizontal, 14).padding(.bottom, 10)
            }
            Divider()
            OptionToggle(title: "Keep this Mac awake while shared", detail: nil, isOn: $model.keepAwakeWhileSharing)
            Divider()
            HStack {
                Text("Stop sharing after").fontWeight(.medium)
                Spacer()
                Picker("Stop sharing after", selection: $lasts) { ForEach(ShareView.Lasts.allCases) { Text($0.rawValue).tag($0) } }
                    .labelsHidden().fixedSize()
            }
            .padding(.horizontal, 14).padding(.vertical, 10)
        }
        .disabled(shared != nil)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.primary.opacity(0.1)))
    }

    private func result(_ t: Tunnel) -> some View {
        let url = model.shareAddress(t)
        let up = model.state(t.id).isUp
        return HStack(alignment: .center, spacing: 16) {
            if let url, up, let img = QRCode.image(url, size: 100) {
                Image(nsImage: img).interpolation(.none)
                    .padding(6).background(Color.white, in: RoundedRectangle(cornerRadius: 6))
                    .accessibilityLabel("QR code for \(url)")
            }
            VStack(alignment: .leading, spacing: 8) {
                if let url, up {
                    Label(stopsText(t), systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.green).fontWeight(.semibold)
                    Text(url).font(.body.monospaced()).textSelection(.enabled).lineLimit(1).truncationMode(.middle)
                    HStack {
                        Button(copied ? "Copied" : "Copy link") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(url, forType: .string)
                            copied = true
                        }
                        Button("Open inspector") { model.show(.inspector(t.id)) }
                    }
                } else if case .failed(let m) = model.state(t.id) {
                    Label(m, systemImage: "xmark.octagon.fill").foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text(t.shareRelay != nil ? "Waiting for the address from \(relay.name)…" : "Connecting…")
                            .foregroundStyle(.secondary)
                    }
                }
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.accentColor.opacity(0.07), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.accentColor.opacity(0.25)))
    }

    private func stopsText(_ t: Tunnel) -> String {
        guard let at = t.stopsAt else { return "Shared" }
        return "Shared · stops at " + at.formatted(date: .omitted, time: .shortened)
    }

    // MARK: Actions

    private func findPort() {
        let own = Set(model.tunnels.flatMap { $0.forwards.filter { $0.kind != .remote }.map(\.listenPort) })
        DispatchQueue.global().async {
            let first = LocalServer.filter(LocalServer.scan(), excluding: own).first
            DispatchQueue.main.async {
                found = first
                if localPort.isEmpty, let p = first?.port { localPort = String(p) }
            }
        }
    }

    private func share() {
        guard let p = port else { return }
        error = nil
        if usePassword && password.trimmingCharacters(in: .whitespaces).count < 8 {
            error = "Use a password of at least 8 characters."
            return
        }
        let via: UUID? = through == .server ? server : nil
        switch model.quickShare(port: p, through: via) {
        case .failure(let e):
            error = e.message
        case .success(let id):
            model.adjustShare(id, stopsAt: lasts.seconds.map { Date().addingTimeInterval($0) },
                              password: usePassword ? password.trimmingCharacters(in: .whitespaces) : nil,
                              inspect: inspect)
            shared = id
            copied = false
        }
    }

    /// Copies the link once, the first time it's up.
    private func copyOnce() {
        guard let id = shared, !copied, let t = model.tunnels.first(where: { $0.id == id }),
              model.state(id).isUp, let url = model.shareAddress(t) else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(url, forType: .string)
        copied = true
    }
}

/// One row of the options card: a title, a line under it, a switch.
private struct OptionToggle: View {
    let title: String
    let detail: String?
    @Binding var isOn: Bool

    var body: some View {
        Toggle(isOn: $isOn) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).fontWeight(.medium)
                if let detail { Text(detail).font(.caption).foregroundStyle(.secondary) }
            }
        }
        .toggleStyle(.switch)
        .padding(.horizontal, 14).padding(.vertical, 10)
    }
}
