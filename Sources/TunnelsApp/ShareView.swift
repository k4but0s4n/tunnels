import AppKit
import CoreImage
import SwiftUI
import TunnelsCore

/// A share's public address on its card: Copy, a QR code, and when it stops.
struct ShareRow: View {
    let url: String
    var password: String? = nil
    let stopsAt: Date?
    let live: Bool
    let now: Date
    /// Opens the webhook inspector.
    var onRequests: (() -> Void)? = nil
    @State private var showQR = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            addressRow
            if let pw = password {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: "lock.fill").foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                    Text("Password").font(.caption).foregroundStyle(.secondary)
                    Text(pw).font(.callout.monospaced()).textSelection(.enabled)
                    Spacer(minLength: 4)
                    Button {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(pw, forType: .string)
                    } label: { Image(systemName: "doc.on.doc") }
                        .buttonStyle(.borderless)
                        .help("Copy the password")
                        .accessibilityLabel("Copy the password")
                }
            }
        }
    }

    private var addressRow: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "globe").foregroundStyle(live ? .green : .secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text(url).font(.callout.monospaced()).lineLimit(1).truncationMode(.middle)
                Text(live ? (stopsAt.map { Wording.stopsLine($0, now: now) } ?? "Shared until you pause it")
                          : "Not shared right now: the tunnel isn't up")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 4)
            Button {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(url, forType: .string)
            } label: { Image(systemName: "doc.on.doc") }
                .buttonStyle(.borderless)
                .help("Copy the address")
                .accessibilityLabel("Copy the address")
            if let onRequests {
                Button(action: onRequests) { Image(systemName: "list.bullet.rectangle") }
                    .buttonStyle(.borderless)
                    .help("Requests to this share (webhook inspector)")
                    .accessibilityLabel("Show requests")
            }
            Button { showQR.toggle() } label: { Image(systemName: "qrcode") }
                .buttonStyle(.borderless)
                .help("Show a QR code, to open it on a phone")
                .accessibilityLabel("Show a QR code")
                .popover(isPresented: $showQR) {
                    VStack(spacing: 8) {
                        if let img = QRCode.image(url, size: 220) {
                            Image(nsImage: img).interpolation(.none)
                        }
                        Text(url).font(.caption.monospaced())
                    }
                    .padding(16)
                }
        }
    }
}

enum QRCode {
    static func image(_ text: String, size: CGFloat) -> NSImage? {
        guard let filter = CIFilter(name: "CIQRCodeGenerator") else { return nil }
        filter.setValue(Data(text.utf8), forKey: "inputMessage")
        filter.setValue("M", forKey: "inputCorrectionLevel")
        guard let out = filter.outputImage else { return nil }
        let scale = size / out.extent.width
        let scaled = out.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let rep = NSCIImageRep(ciImage: scaled)
        let img = NSImage(size: rep.size)
        img.addRepresentation(rep)
        return img
    }
}

struct ShareWindow: View {
    let tunnelID: UUID
    @EnvironmentObject private var model: AppModel

    var body: some View {
        if let t = model.tunnels.first(where: { $0.id == tunnelID }) {
            ShareView(base: t)
        } else {
            Text("This tunnel was removed.").padding(40)
        }
    }
}

/// "Share a port from this Mac": a reverse forward through the tunnel's own
/// server, and the public address people open.
struct ShareView: View {
    let base: Tunnel
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss

    enum Lasts: String, CaseIterable, Identifiable {
        case hour = "1 hour", eight = "8 hours", day = "1 day", never = "Until I pause it"
        var id: String { rawValue }
        var seconds: TimeInterval? {
            switch self {
            case .hour: return 3600
            case .eight: return 8 * 3600
            case .day: return 86400
            case .never: return nil
            }
        }
    }

    @State private var localPort = ""
    @State private var mode: Share.Mode = .proxy
    @State private var domain = ""
    @State private var serverPort = ""
    @State private var lasts: Lasts = .eight
    @State private var usePassword = false
    @State private var password = ShareGate.newPassword()
    @State private var checking = false
    @State private var check: Share.Check?
    @State private var checkMessage: String?
    @State private var error: String?

    private var port: Int? { Int(serverPort.trimmingCharacters(in: .whitespaces)) }
    private var publicURL: String {
        mode == .direct ? Share.directURL(host: base.host, serverPort: port ?? 0) : Share.normalizedURL(domain)
    }
    private var problems: [String] {
        guard let c = check, let p = port else { return [] }
        return Share.problems(c, mode: mode, serverPort: p)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Share a port from this Mac").font(.title3.weight(.semibold))
                Text("People open a public address; it reaches a port on this Mac through \(base.host), your own server. No account and no one else's relay. Anyone with the address can open it while it's shared.")
                    .font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Button("No web server set up? Share through a free relay instead") { model.show(.relayShare); dismiss() }
                    .buttonStyle(.link).font(.callout)
            }

            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 10) {
                GridRow {
                    Text("Port on this Mac").foregroundStyle(.secondary)
                    TextField("", text: $localPort, prompt: Text("3000")).textFieldStyle(.roundedBorder).frame(width: 90)
                }
                GridRow {
                    Text("How").foregroundStyle(.secondary)
                    Picker("", selection: $mode) {
                        Text("Through a web server (HTTPS)").tag(Share.Mode.proxy)
                        Text("Directly (HTTP)").tag(Share.Mode.direct)
                    }
                    .labelsHidden().pickerStyle(.segmented).frame(maxWidth: 380)
                }
                if mode == .proxy {
                    GridRow {
                        Text("Address").foregroundStyle(.secondary)
                        TextField("", text: $domain, prompt: Text("share.example.net")).textFieldStyle(.roundedBorder)
                    }
                }
                GridRow {
                    Text("Port on the server").foregroundStyle(.secondary)
                    TextField("", text: $serverPort, prompt: Text("8000")).textFieldStyle(.roundedBorder).frame(width: 90)
                }
                GridRow {
                    Text("Stop sharing after").foregroundStyle(.secondary)
                    Picker("", selection: $lasts) { ForEach(Lasts.allCases) { Text($0.rawValue).tag($0) } }
                        .labelsHidden().frame(width: 180)
                }
                PasswordRow(on: $usePassword, password: $password)
            }

            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Button(checking ? "Checking…" : "Check the server") { runCheck() }
                        .disabled(checking)
                    Text("One login; it counts toward the limit of 3 in 10 minutes.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if let m = checkMessage { Text(m).font(.callout).fixedSize(horizontal: false, vertical: true) }
                ForEach(problems, id: \.self) { p in
                    Label(p, systemImage: "exclamationmark.triangle.fill")
                        .font(.callout).foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if check != nil && problems.isEmpty {
                    Label(mode == .proxy ? "The server is ready. Add the web server settings below." : "The server is ready.",
                          systemImage: "checkmark.circle.fill")
                        .font(.callout).foregroundStyle(.green)
                }
            }

            if mode == .proxy, let d = Share.domain(of: publicURL), let p = port {
                VStack(alignment: .leading, spacing: 6) {
                    SectionTitle("On \(base.host): Caddy settings")
                    Text("Add this to /etc/caddy/Caddyfile and reload Caddy, then point \(d) at the server in your DNS. Caddy gets the HTTPS certificate by itself.")
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    snippet(Share.caddySnippet(domain: d, serverPort: p))
                    DisclosureGroup("Using nginx instead") { snippet(Share.nginxSnippet(domain: d, serverPort: p)) }
                        .font(.caption)
                }
            }
            if mode == .direct {
                Label("Plain HTTP: anyone who finds \(publicURL) can open it, and nothing is encrypted on the way.",
                      systemImage: "exclamationmark.shield")
                    .font(.callout).foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let error {
                Label(error, systemImage: "xmark.octagon.fill").font(.callout).foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Share") { create() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(Int(localPort) == nil || port == nil || (mode == .proxy && domain.trimmingCharacters(in: .whitespaces).isEmpty))
            }
        }
        .padding(22)
        .frame(width: 600)
        .onAppear {
            if serverPort.isEmpty { serverPort = String(Share.suggestedServerPort(used: [])) }
        }
    }

    private func snippet(_ text: String) -> some View {
        HStack(alignment: .top) {
            Text(text).font(.caption.monospaced()).textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(text, forType: .string)
            } label: { Image(systemName: "doc.on.doc") }
                .buttonStyle(.borderless)
                .help("Copy")
                .accessibilityLabel("Copy the settings")
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.05)))
    }

    private func runCheck() {
        checking = true
        error = nil
        model.supervisor.shareCheck(base) { outcome, c in
            DispatchQueue.main.async {
                checking = false
                if let c {
                    check = c
                    checkMessage = Wording.shareCheckSummary(c, host: base.host)
                        + (outcome.reused ? " " + Wording.overOpenConnection(base) : "")
                    if let p = port, c.usedPorts.contains(p) { serverPort = String(Share.suggestedServerPort(used: Set(c.usedPorts))) }
                } else {
                    checkMessage = outcome.message
                }
            }
        }
    }

    private func create() {
        guard let lp = Int(localPort), let p = port else { return }
        var t = Share.make(from: base, localPort: lp, serverPort: p, mode: mode, publicURL: publicURL,
                           stopsAt: lasts.seconds.map { Date().addingTimeInterval($0) })
        if usePassword { t.sharePassword = password.trimmingCharacters(in: .whitespaces) }
        if let e = model.addShare(t) { error = e } else { dismiss() }
    }
}

/// "Share through a free relay": for people without a server. One reverse
/// forward to the relay, with Tunnels' own relay key; the relay picks the
/// public address and the card shows it once it arrives.
struct RelayShareView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var localPort = ""
    @State private var lasts: ShareView.Lasts = .hour
    @State private var usePassword = false
    @State private var password = ShareGate.newPassword()
    @State private var error: String?
    private let relay = ShareRelay.defaultRelay

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Share a port through a free relay").font(.title3.weight(.semibold))
                Text("No server needed. People open an HTTPS address that \(relay.name) gives out, and it reaches a port on this Mac. Anyone with the address can open it while it's shared.")
                    .font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 10) {
                GridRow {
                    Text("Port on this Mac").foregroundStyle(.secondary)
                    TextField("", text: $localPort, prompt: Text("3000")).textFieldStyle(.roundedBorder).frame(width: 90)
                }
                GridRow {
                    Text("Relay").foregroundStyle(.secondary)
                    Link(relay.name, destination: URL(string: relay.website)!)
                }
                GridRow {
                    Text("Stop sharing after").foregroundStyle(.secondary)
                    Picker("", selection: $lasts) { ForEach(ShareView.Lasts.allCases) { Text($0.rawValue).tag($0) } }
                        .labelsHidden().frame(width: 180)
                }
                PasswordRow(on: $usePassword, password: $password)
            }

            Label("Traffic to the address passes through \(relay.name)'s servers, which Tunnels doesn't run. \(relay.note) For something private, share through your own server instead.",
                  systemImage: "exclamationmark.shield")
                .font(.callout).foregroundStyle(.orange)
                .fixedSize(horizontal: false, vertical: true)
            Text("Tunnels makes a key just for relays, so \(relay.name) never sees a key that opens your servers. The first time, you'll check the relay's identity, as for any new server.")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if let error {
                Label(error, systemImage: "xmark.octagon.fill").font(.callout).foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Share") { create() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(Int(localPort.trimmingCharacters(in: .whitespaces)) == nil)
            }
        }
        .padding(22)
        .frame(width: 520)
    }

    private func create() {
        guard let lp = Int(localPort.trimmingCharacters(in: .whitespaces)) else { return }
        let key: String
        do { key = try ShareRelay.ensureKey() } catch { self.error = "\(error)"; return }
        var name = "Share :\(lp)"
        var n = 2
        while model.tunnels.contains(where: { $0.name.lowercased() == name.lowercased() }) { name = "Share :\(lp) (\(n))"; n += 1 }
        var t = Share.make(relay: relay, localPort: lp, keyPath: key,
                           stopsAt: lasts.seconds.map { Date().addingTimeInterval($0) }, name: name)
        if usePassword { t.sharePassword = password.trimmingCharacters(in: .whitespaces) }
        if let e = model.addShare(t) { error = e; return }
        if HostKeys.knownFingerprints(host: relay.host, port: relay.port).isEmpty {
            model.show(.trust(TrustTarget(kind: .unknown, host: relay.host, port: relay.port, tunnelID: t.id)))
        }
        dismiss()
    }
}

/// "Ask for a password", with a made-up one people can change.
struct PasswordRow: View {
    @Binding var on: Bool
    @Binding var password: String

    var body: some View {
        GridRow {
            Text("Password").foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Toggle("Ask for a password", isOn: $on)
                    if on {
                        TextField("", text: $password).textFieldStyle(.roundedBorder)
                            .font(.body.monospaced()).frame(width: 170)
                            .accessibilityLabel("The share's password")
                        Button { password = ShareGate.newPassword() } label: { Image(systemName: "arrow.clockwise") }
                            .buttonStyle(.borderless)
                            .help("Make a new password")
                            .accessibilityLabel("Make a new password")
                    }
                }
                if on {
                    Text("The browser asks for it before anything opens; any user name works. Webhook senders need it in the address.")
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}
