import AppKit
import SwiftUI
import TunnelsCore

/// Quick share (⌃⌥S): the dev servers running on this Mac, one click to
/// share one, and the link copied with a QR code as soon as it's up.
struct QuickShareView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var servers: [LocalServer] = []
    @State private var selected: Int?
    @State private var through: UUID?  // nil: the free relay
    @State private var sharing: UUID?
    @State private var copied = false
    @State private var error: String?
    @State private var scanning = true
    private let tick = Timer.publish(every: 0.5, on: .main, in: .common).autoconnect()

    private var reusable: [Tunnel] { Share.reusable(model.tunnels) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Share a dev server").fontWeight(.semibold)
                Spacer()
                Text("⌃⌥S").font(.caption.monospaced()).foregroundStyle(.secondary)
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(RoundedRectangle(cornerRadius: 4).stroke(Color.secondary.opacity(0.4)))
                    .accessibilityLabel("Shortcut: Control Option S")
            }
            .padding(.horizontal, 16).padding(.vertical, 12)
            Divider()
            if let id = sharing, let t = model.tunnels.first(where: { $0.id == id }) {
                result(t)
            } else {
                list
                Divider()
                footer
            }
        }
        .frame(width: 400)
        .onAppear {
            if through == nil { through = reusable.first?.id }
            rescan()
        }
        .onReceive(tick) { _ in watch() }
    }

    // MARK: Picking

    @ViewBuilder
    private var list: some View {
        if scanning && servers.isEmpty {
            ProgressView("Looking for dev servers…").frame(maxWidth: .infinity).padding(30)
        } else if servers.isEmpty {
            VStack(spacing: 6) {
                Text("No dev server is running on this Mac.").foregroundStyle(.secondary)
                Button("Look again", action: rescan)
            }
            .frame(maxWidth: .infinity).padding(30)
        } else {
            VStack(spacing: 4) {
                ForEach(servers) { s in
                    let on = s.port == (selected ?? servers.first?.port)
                    HStack(spacing: 10) {
                        // verbatim: a port is never "7,443"
                        Text(verbatim: ":\(s.port)")
                            .font(.system(.body, design: .monospaced).weight(.semibold))
                            .frame(minWidth: 58, alignment: .leading)
                            .fixedSize()
                        VStack(alignment: .leading, spacing: 1) {
                            Text(s.name).fontWeight(.semibold).lineLimit(1)
                            Text(s.detail(now: model.now)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer(minLength: 8)
                        Button("Share") { selected = s.port; share(s.port) }
                            .buttonStyle(.pill(.primary))
                            .controlSize(.small)
                            .keyboardShortcut(on ? .defaultAction : nil)
                    }
                    .padding(.horizontal, 10).padding(.vertical, 8)
                    .background(on ? Color.accentColor.opacity(0.12) : .clear, in: RoundedRectangle(cornerRadius: 9))
                    .contentShape(Rectangle())
                    .onTapGesture { selected = s.port }
                    .accessibilityElement(children: .contain)
                    .accessibilityAddTraits(on ? .isSelected : [])
                }
            }
            .padding(.horizontal, 10).padding(.vertical, 8)
        }
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Through").foregroundStyle(.secondary)
                Spacer()
                // A menu, as in the mockup: your own servers that can share,
                // then the free relay.
                Picker("Through", selection: $through) {
                    ForEach(reusable) { t in
                        Text("\(t.name) · \(Share.domain(of: t.publicURL ?? "") ?? t.host)").tag(Optional(t.id))
                    }
                    if !reusable.isEmpty { Divider() }
                    Text("Free relay · \(ShareRelay.defaultRelay.name)").tag(UUID?.none)
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .fixedSize()
            }
            .font(.callout)
            Text("Link copied and QR code shown as soon as it's up. Stops after 1 hour.")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if through == nil {
                Text("The free relay is \(ShareRelay.defaultRelay.name): traffic passes through their servers.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let error {
                Label(error, systemImage: "xmark.octagon.fill").font(.callout).foregroundStyle(Tint.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
    }

    // MARK: After Share

    private func result(_ t: Tunnel) -> some View {
        let url = model.shareAddress(t)
        let up = model.state(t.id).isUp
        return VStack(spacing: 12) {
            if let url, up {
                if let img = QRCode.image(url, size: 200) {
                    Image(nsImage: img).interpolation(.none).accessibilityLabel("QR code for \(url)")
                }
                Text(url).font(.callout.monospaced()).textSelection(.enabled).lineLimit(1).truncationMode(.middle)
                Label(copied ? "Link copied" : "Ready", systemImage: copied ? "checkmark.circle.fill" : "globe")
                    .foregroundStyle(Tint.green)
                if let pw = t.sharePassword {
                    Text("Password: \(pw)").font(.caption.monospaced())
                }
                Text(t.stopsAt.map { Wording.stopsLine($0, now: model.now) } ?? "")
                    .font(.caption).foregroundStyle(.secondary)
            } else if case .failed(let m) = model.state(t.id) {
                Label(m, systemImage: "xmark.octagon.fill").foregroundStyle(Tint.red)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                ProgressView()
                Text(t.shareRelay != nil ? "Waiting for the address from \(ShareRelay.defaultRelay.name)…" : "Connecting…")
                    .foregroundStyle(.secondary)
            }
            HStack {
                Button("Requests") { model.show(.inspector(t.id)) }
                Button("Stop sharing") { model.pause(t.id); dismiss() }
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(16)
    }

    // MARK: Actions

    private func rescan() {
        scanning = true
        let own = Set(model.tunnels.flatMap { $0.forwards.filter { $0.kind != .remote }.map(\.listenPort) })
        DispatchQueue.global().async {
            let found = LocalServer.filter(LocalServer.scan(), excluding: own)
            DispatchQueue.main.async {
                servers = found
                scanning = false
                if selected == nil || !found.contains(where: { $0.port == selected }) { selected = found.first?.port }
            }
        }
    }

    private func share(_ port: Int) {
        error = nil
        switch model.quickShare(port: port, through: through) {
        case .success(let id): sharing = id; copied = false
        case .failure(let e): error = e.message
        }
    }

    /// Copies the link once, the first time it's up.
    private func watch() {
        guard let id = sharing, !copied, let t = model.tunnels.first(where: { $0.id == id }),
              model.state(id).isUp, let url = model.shareAddress(t) else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(url, forType: .string)
        copied = true
    }
}
