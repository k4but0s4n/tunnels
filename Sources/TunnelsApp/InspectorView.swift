import AppKit
import SwiftUI
import TunnelsCore

/// The webhook inspector: every request that reached a share, its answer,
/// and Replay / Edit & resend / Copy curl. In memory only.
struct InspectorWindow: View {
    let tunnelID: UUID
    @EnvironmentObject private var model: AppModel

    var body: some View {
        if let t = model.tunnels.first(where: { $0.id == tunnelID }) {
            InspectorView(tunnel: t)
        } else {
            Text("This share was removed.").padding(40)
        }
    }
}

struct InspectorView: View {
    let tunnel: Tunnel
    @EnvironmentObject private var model: AppModel
    @State private var filter = ""
    @State private var selected: Int?
    @State private var list: [ShareInspector.Exchange] = []
    @State private var paused = false
    @State private var editing: ShareInspector.Request?
    @State private var sending = false
    @ObservedObject private var ai = AIModel.shared
    /// The explanations that were asked for, by request.
    @State private var asked: [Int: UUID] = [:]
    private let tick = Timer.publish(every: 0.5, on: .main, in: .common).autoconnect()

    private var source: (inspector: ShareInspector, port: Int)? { model.supervisor.inspector(tunnel.id) }
    private var address: String { model.relayURL(tunnel.id) ?? tunnel.publicURL ?? "Not shared right now" }
    private var shown: [ShareInspector.Exchange] { ShareInspector.filter(list, filter) }
    private var current: ShareInspector.Exchange? {
        list.first { $0.id == selected } ?? shown.first
    }

    private var talk: AIModel.Talk? { current.flatMap { asked[$0.id] }.flatMap { ai.talks[$0] } }

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            Divider()
            HStack(spacing: 0) {
                requestList.frame(width: talk == nil ? 420 : 300)
                Divider()
                if let e = current {
                    detail(e)
                } else {
                    VStack(spacing: 8) {
                        Image(systemName: "tray").font(.largeTitle).foregroundStyle(.secondary)
                        Text(source == nil ? "The share isn't running. Requests show here while it is."
                                           : "No requests yet. Open \(address) or point a webhook at it.")
                            .foregroundStyle(.secondary).multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity).padding(30)
                }
                if let e = current, let k = talk {
                    Divider()
                    ExplainPanel(tunnel: k.explain.report.facts.tunnel, talk: k) { asIs in if asIs { send(.init(e)) } else { editing = .init(e) } }
                        .id(asked[e.id])
                }
            }
        }
        .frame(minWidth: 1000, minHeight: 600)
        .onAppear(perform: reload)
        .onReceive(tick) { _ in reload() }
        .onDisappear(perform: forget)
        .sheet(item: ai.sheet { d in asked.values.contains(d.tunnel.id) }) { SendSheet(draft: $0) }
        .sheet(item: $editing) { req in
            ResendSheet(request: req) { r in editing = nil; send(r) } cancel: { editing = nil }
        }
    }

    private func explain(_ e: ShareInspector.Exchange) {
        let id = UUID()
        asked[e.id] = id
        // It stays the one that is shown when others come in.
        selected = e.id
        ai.explain(e, share: tunnel, as: id)
    }

    private func forget() {
        for id in asked.values { ai.close(id) }
        asked = [:]
    }

    private func reload() {
        guard let s = source else { return }
        list = s.inspector.exchanges
        paused = s.inspector.paused
    }

    private var toolbar: some View {
        HStack(spacing: 8) {
            Text("Requests · \(tunnel.name)").fontWeight(.semibold)
            Text(address).font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            Spacer()
            TextField("Filter requests", text: $filter).textFieldStyle(.roundedBorder).frame(width: 220)
            Button(paused ? "Resume" : "Pause") {
                source?.inspector.paused.toggle()
                reload()
            }
            .disabled(source == nil)
            .help(paused ? "Record requests again" : "Stop recording; requests still go through")
            Button("Clear") { source?.inspector.clear(); selected = nil; forget(); reload() }
                .disabled(source == nil || list.isEmpty)
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
    }

    private var requestList: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text("Time").frame(width: 56, alignment: .leading)
                Text("Method").frame(width: 64, alignment: .leading)
                Text("Path").frame(maxWidth: .infinity, alignment: .leading)
                Text("Status").frame(width: 56, alignment: .trailing)
            }
            .font(.caption).foregroundStyle(.secondary)
            .padding(.horizontal, 14).padding(.vertical, 8)
            Divider()
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(shown) { e in
                        row(e)
                            .background(e.id == current?.id ? Tint.blueBack : .clear)
                            .contentShape(Rectangle())
                            .onTapGesture { selected = e.id }
                        Divider().opacity(0.5)
                    }
                }
            }
            Divider()
            Text("Last \(ShareInspector.capacity) requests, kept in memory only. Authorization and cookies are masked.")
                .font(.caption).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 14).padding(.vertical, 10)
        }
    }

    private func row(_ e: ShareInspector.Exchange) -> some View {
        HStack(spacing: 8) {
            Text(Self.clock.string(from: e.time)).foregroundStyle(.secondary).frame(width: 56, alignment: .leading)
            Text(e.method).fontWeight(.semibold).frame(width: 64, alignment: .leading)
            HStack(spacing: 4) {
                if e.replayed {
                    Image(systemName: "arrow.clockwise").foregroundStyle(.secondary).help("Sent again from here")
                        .accessibilityLabel("Sent again")
                }
                Text(e.path).font(.caption.monospaced()).lineLimit(1).truncationMode(.middle)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            StatusText(status: e.status).frame(width: 56, alignment: .trailing)
        }
        .font(.callout)
        .padding(.horizontal, 14).padding(.vertical, 9)
        .accessibilityElement(children: .combine)
    }

    private func detail(_ e: ShareInspector.Exchange) -> some View {
        let explained = talk != nil, explains = !explained && ai.settings.canExplainRequests && AIReport.hasProblem(e.status, refused: e.refused)
        // Beside an explanation there is less room: one under the other.
        let sides = explained ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0)) : AnyLayout(HStackLayout(alignment: .top, spacing: 0))
        return VStack(spacing: 0) {
            Group {
                if explained { under(e, explains: false) } else {
                    // In a small window the buttons go under the title.
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 8) { title(e); buttons(e, explains) }
                        under(e, explains: explains)
                    }
                }
            }
            .padding(.horizontal, 16).padding(.vertical, 10)
            Divider()
            sides {
                side(title: "REQUEST", headers: e.requestHeaders, body: e.requestBody, size: e.requestSize, tint: nil)
                Divider()
                side(title: e.refused ? "NOT PASSED ON: NO OR WRONG PASSWORD" : "RESPONSE FROM LOCALHOST:\(port)",
                     headers: e.responseHeaders, body: e.responseBody, size: e.responseSize,
                     tint: e.status >= 500 || e.status == 0 ? Color.red.opacity(0.08) : nil)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    @ViewBuilder private func title(_ e: ShareInspector.Exchange) -> some View {
        Text("\(e.method) \(e.path)").fontWeight(.semibold).lineLimit(1).truncationMode(.middle)
            .frame(minWidth: 90, idealWidth: 90, maxWidth: .infinity, alignment: .leading)
        StatusText(status: e.status, long: true)
        Text("\(Int((e.duration * 1000).rounded())) ms").foregroundStyle(.secondary).fixedSize()
    }

    private func under(_ e: ShareInspector.Exchange, explains: Bool) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) { title(e) }
            HStack(spacing: 8) { buttons(e, explains); Spacer(minLength: 0) }.controlSize(talk == nil ? .regular : .small)
        }
    }

    @ViewBuilder private func buttons(_ e: ShareInspector.Exchange, _ explains: Bool) -> some View {
        if explains {
            Button { explain(e) } label: { Tag(Wording.AI.explain, .spark) }.buttonStyle(.pill(.primary)).fixedSize()
        }
        actions(e, first: talk == nil && !explains)
    }

    /// `first`: nothing else is more likely to be pressed.
    @ViewBuilder private func actions(_ e: ShareInspector.Exchange, first: Bool) -> some View {
        Button("Replay") { send(.init(e)) }
            .buttonStyle(.pill(first ? .primary : .soft, talk == nil ? 30 : 26))
            .disabled(source == nil || sending).fixedSize()
        Button("Edit & resend") { editing = .init(e) }.disabled(source == nil || sending).fixedSize()
        Button("Copy curl") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(ShareInspector.Request(e).curl(port: port), forType: .string)
        }
        .fixedSize()
    }

    private var port: Int { source?.port ?? tunnel.forwards.first { $0.kind == .remote }?.targetPort ?? 0 }

    private func side(title: String, headers: [ShareInspector.Header], body: Data, size: Int, tint: Color?) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary).kerning(0.5)
                Text(headers.map { "\($0.name.lowercased()): \($0.masked)" }.joined(separator: "\n"))
                    .font(.caption.monospaced()).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if size > 0 {
                    Text(Self.pretty(body) + (size > body.count ? "\n… \(size - body.count) more bytes not kept" : ""))
                        .font(.caption.monospaced()).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(10)
                        .background(RoundedRectangle(cornerRadius: 8).fill(tint ?? Color.primary.opacity(0.05)))
                }
            }
            .padding(.horizontal, 16).padding(.vertical, 14)
        }
        .frame(maxWidth: .infinity)
    }

    private func send(_ r: ShareInspector.Request) {
        guard let s = source else { return }
        sending = true
        s.inspector.send(r, toPort: s.port) { e in
            DispatchQueue.main.async {
                sending = false
                reload()
                if let e { selected = e.id }
            }
        }
    }

    static let clock: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f
    }()

    /// JSON indented, other text as it is, binary as a note.
    static func pretty(_ d: Data) -> String {
        if let obj = try? JSONSerialization.jsonObject(with: d),
           let out = try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys]) {
            return String(decoding: out, as: UTF8.self)
        }
        if let s = String(data: d, encoding: .utf8) { return s }
        return "(\(d.count) bytes of binary data)"
    }
}

/// A status code with its meaning in words beside the color, so it never
/// relies on color alone.
struct StatusText: View {
    let status: Int
    var long = false

    var body: some View {
        Text(long ? label : (status == 0 ? "—" : String(status)))
            .fontWeight(.semibold)
            .foregroundStyle(color)
            .fixedSize()
            .accessibilityLabel(label)
    }

    private var label: String {
        switch status {
        case 0: return "No answer"
        case 200..<300: return "\(status) OK"
        case 300..<400: return "\(status) Redirect"
        case 401: return "401 Password needed"
        case 429: return "429 Too many tries"
        case 400..<500: return "\(status) Client error"
        default: return "\(status) Server error"
        }
    }

    private var color: Color {
        switch status {
        case 200..<400: return Tint.green
        case 400..<500: return Tint.amber
        default: return Tint.red
        }
    }
}

extension ShareInspector.Request: Identifiable {
    public var id: String { method + path + String(body.count) }
}

/// Edit & resend: change the method, path, headers or body, then send it to
/// the shared port.
struct ResendSheet: View {
    @State private var method: String
    @State private var path: String
    @State private var headers: String
    @State private var bodyText: String
    let send: (ShareInspector.Request) -> Void
    let cancel: () -> Void

    init(request: ShareInspector.Request, send: @escaping (ShareInspector.Request) -> Void, cancel: @escaping () -> Void) {
        _method = State(initialValue: request.method)
        _path = State(initialValue: request.path)
        _headers = State(initialValue: request.headers.map { "\($0.name): \($0.value)" }.joined(separator: "\n"))
        _bodyText = State(initialValue: String(decoding: request.body, as: UTF8.self))
        self.send = send
        self.cancel = cancel
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Edit & resend").font(.title3.weight(.semibold))
            HStack {
                Picker("", selection: $method) {
                    ForEach(["GET", "POST", "PUT", "PATCH", "DELETE", "HEAD", "OPTIONS"], id: \.self) { Text($0).tag($0) }
                }
                .labelsHidden().frame(width: 110)
                TextField("Path", text: $path).textFieldStyle(.roundedBorder).font(.body.monospaced())
            }
            Text("Headers, one per line").font(.caption).foregroundStyle(.secondary)
            TextEditor(text: $headers).font(.caption.monospaced()).frame(height: 110)
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.3)))
            Text("Body").font(.caption).foregroundStyle(.secondary)
            TextEditor(text: $bodyText).font(.caption.monospaced()).frame(minHeight: 160)
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.3)))
            Text("Sent straight to the port on this Mac, not through the public address.")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Cancel", action: cancel).keyboardShortcut(.cancelAction)
                Button("Send") {
                    let hs = headers.split(whereSeparator: \.isNewline).compactMap { line -> ShareInspector.Header? in
                        guard let c = line.firstIndex(of: ":") else { return nil }
                        return .init(String(line[..<c]).trimmingCharacters(in: .whitespaces),
                                     String(line[line.index(after: c)...]).trimmingCharacters(in: .whitespaces))
                    }
                    send(.init(method: method, path: path.hasPrefix("/") ? path : "/" + path, headers: hs, body: Data(bodyText.utf8)))
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 620)
    }
}
