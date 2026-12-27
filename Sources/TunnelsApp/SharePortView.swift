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
    @ObservedObject private var ai = AIModel.shared
    /// What AI made of a sentence.
    @State private var described: AIShareDraft?
    @State private var isDescribing = false

    private let relay = ShareRelay.defaultRelay
    private var servers: [Tunnel] { Share.reusable(model.tunnels) }
    private var port: Int? { Int(localPort.trimmingCharacters(in: .whitespaces)) }

    var body: some View {
        Group {
            if ai.settings.canDescribe {
                VStack(spacing: 0) {
                    HStack(spacing: 0) {
                        ScrollView { form.padding(EdgeInsets(top: 20, leading: 22, bottom: 20, trailing: 22)) }.frame(width: 560)
                        describe
                    }
                    Rule()
                    buttons.padding(EdgeInsets(top: 12, leading: 18, bottom: 12, trailing: 18))
                }
                .frame(width: 896, height: 640)
            } else {
                VStack(alignment: .leading, spacing: 16) { form; buttons }.padding(22).frame(width: 560)
            }
        }
        .onAppear {
            server = server ?? servers.first?.id
            if !servers.isEmpty { through = .server }
            findPort()
        }
        .onReceive(Timer.publish(every: 0.5, on: .main, in: .common).autoconnect()) { _ in copyOnce() }
    }

    private var form: some View {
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
                        mark(.port)
                    }
                }
                GridRow {
                    Text("Through").foregroundStyle(.secondary)
                    HStack(spacing: 10) {
                        Picker("Through", selection: $through) {
                            Text("Your server").tag(Through.server)
                            Text("Free relay").tag(Through.relay)
                        }
                        .labelsHidden().pickerStyle(.segmented).frame(maxWidth: 340, alignment: .leading)
                        .disabled(shared != nil)
                        mark(.through)
                    }
                }
                GridRow {
                    Text(through == .relay ? "Relay" : "Server").foregroundStyle(.secondary)
                    if through == .relay {
                        Picker("Relay", selection: .constant(relay.id)) {
                            Text("\(relay.name) (no account)").tag(relay.id)
                        }
                        .labelsHidden().frame(maxWidth: 340, alignment: .leading)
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
                        .labelsHidden().frame(maxWidth: 340, alignment: .leading)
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
                Label(error, systemImage: "xmark.octagon.fill").font(.callout).foregroundStyle(Tint.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var buttons: some View {
        HStack {
            Spacer()
            if let id = shared {
                Button("Close") { dismiss() }.buttonStyle(.pill()).keyboardShortcut(.cancelAction)
                Button("Stop sharing") { model.pause(id); shared = nil; copied = false }
                    .buttonStyle(.pill(.danger))
            } else {
                Button("Cancel") { dismiss() }.buttonStyle(.pill()).keyboardShortcut(.cancelAction)
                Button("Share") { share() }
                    .buttonStyle(.pill(.primary))
                    // Return in the sentence asks. It never shares.
                    .keyboardShortcut(isDescribing ? nil : .defaultAction)
                    .disabled(port == nil || (through == .server && server == nil))
            }
        }
    }

    // MARK: Describe it

    private var describe: some View {
        VStack(alignment: .leading, spacing: 13) {
            DescribeBox(hint: Wording.AI.shareHint, words: Wording.AI.shareText, after: Wording.AI.shareDone, filled: described != nil, isDescribing: $isDescribing) { q, a, cancel in
                await ai.describeShare(q, a, servers: names.map(\.name), times: ShareView.Lasts.allCases.compactMap(\.seconds), cancel).map { d in { fill(d) } }
            }
            .disabled(shared != nil)
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    if let d = described {
                        Understood(understood: d.understood, choose: d.choose, plain: port.map { Wording.AI.plainShare(port: $0, password: usePassword, stops: lasts.seconds) })
                    } else {
                        Text(Wording.AI.suchAs).font(.system(size: 13.5, weight: .bold)).accessibilityAddTraits(.isHeader)
                        ForEach(Wording.AI.shareExamples(servers.first.map { Wording.shortHost($0.host) }), id: \.self) { x in
                            Text(x).font(.system(size: 12.5)).fixedSize(horizontal: false, vertical: true)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 12).padding(.vertical, 9)
                                .whiteCard()
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(EdgeInsets(top: 18, leading: 16, bottom: 14, trailing: 16))
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Tint.side)
        .overlay(alignment: .leading) { Rectangle().fill(Tint.line).frame(width: 1) }
    }

    /// One's own servers, by every name they have here.
    private var names: [(name: String, id: UUID)] {
        servers.flatMap { t in
            ([t.name, t.host, Wording.shortHost(t.host)] + [t.publicURL.flatMap { Share.domain(of: $0) }].compactMap { $0 }).map { ($0, t.id) }
        }
    }

    private func fill(_ d: AIShareDraft) {
        if let p = d.port { localPort = String(p) }
        if let r = d.relay { through = r ? .relay : .server }
        if let s = names.first(where: { $0.name == d.server }) { server = s.id }
        if d.password { usePassword = true }
        if let l = time(d) { lasts = l }
        described = d
    }

    private func time(_ d: AIShareDraft) -> ShareView.Lasts? {
        switch d.stops {
        case .after(let t)?: return ShareView.Lasts.allCases.first { $0.seconds == t }
        case .never?: return .never
        case nil: return nil
        }
    }

    /// AI filled in this field, and nobody changed it since.
    private func isFilled(_ f: AIShareDraft.Field) -> Bool {
        guard let d = described, d.filled.contains(f) else { return false }
        switch f {
        case .port: return port == d.port
        case .through: return d.relay == (through == .relay) && (d.server == nil || names.first { $0.name == d.server }?.id == server)
        case .password: return usePassword
        case .stops: return time(d) == lasts
        }
    }

    @ViewBuilder private func mark(_ f: AIShareDraft.Field) -> some View {
        if let d = described, shared == nil, ai.settings.canDescribe {
            if f == .port || f == .through { Spacer(minLength: 0) }
            FilledMark(filled: isFilled(f), choose: f == .through && !d.filled.contains(f))
        }
    }

    private var options: some View {
        VStack(spacing: 0) {
            OptionToggle(title: "Inspect requests", detail: "See, replay and copy each webhook", isOn: $inspect)
            Divider()
            OptionToggle(title: "Password", detail: usePassword ? "The browser asks for it first; any user name works" : "Ask for one before anything opens",
                         isOn: $usePassword) { mark(.password) }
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
                mark(.stops)
                Picker("Stop sharing after", selection: $lasts) { ForEach(ShareView.Lasts.allCases) { Text($0.rawValue).tag($0) } }
                    .labelsHidden().fixedSize()
            }
            .padding(.horizontal, 14).padding(.vertical, 10)
        }
        .disabled(shared != nil)
        .whiteCard()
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
                        .foregroundStyle(Tint.green).fontWeight(.semibold)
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
                    Label(m, systemImage: "xmark.octagon.fill").foregroundStyle(Tint.red)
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
        .background(Tint.blueBack, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Tint.blue.opacity(0.25)))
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
private struct OptionToggle<Mark: View>: View {
    let title: String
    let detail: String?
    @Binding var isOn: Bool
    @ViewBuilder var mark: Mark

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).fontWeight(.medium)
                if let detail { Text(detail).font(.caption).foregroundStyle(.secondary) }
            }
            Spacer()
            mark
            Toggle(title, isOn: $isOn).toggleStyle(Switch())
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
    }
}

extension OptionToggle where Mark == EmptyView {
    init(title: String, detail: String?, isOn: Binding<Bool>) { self.init(title: title, detail: detail, isOn: isOn) { EmptyView() } }
}
