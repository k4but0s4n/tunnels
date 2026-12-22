import AppKit
import SwiftUI
import TunnelsCore

// Shared links, Files and Snippets.

// MARK: - Shared links

struct SharesPage: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject private var nav = MainNav.shared

    var body: some View {
        let list = model.tunnels.filter(\.isShare)
        let live = list.filter { model.state($0.id).isUp }.count
        let picked = list.first { $0.id == nav.share } ?? list.first
        VStack(spacing: 0) {
            PageBar("Shared links", list.isEmpty ? "" : "\(live) live") {
                Button("Quick share") { model.show(.quickShare) }.buttonStyle(.pill(.soft, 32))
                    .help("Pick a dev server on this Mac and get a public link (⌃⌥S from any app)")
                Button { model.show(.relayShare) } label: { Tag("Share a port", .plus) }.buttonStyle(.pill(.primary, 32))
            }
            if list.isEmpty {
                EmptyNote(glyph: .share, title: "Share something running on this Mac",
                          text: "Give a dev server a public address for a few hours, through your own server or a free relay, with a password if you like. Every request can be looked at and sent again.") {
                    Button("Quick share a dev server") { model.show(.quickShare) }.buttonStyle(.pill(.primary, 34))
                    Button("Share a port…") { model.show(.relayShare) }.buttonStyle(.pill(.soft, 34))
                }
            } else {
                HStack(alignment: .top, spacing: 0) {
                    ScrollView {
                        VStack(spacing: 0) {
                            ForEach(list) { t in
                                ShareLine(tunnel: t, selected: t.id == picked?.id)
                                if t.id != list.last?.id { Rule() }
                            }
                        }
                        .whiteCard()
                        .padding(EdgeInsets(top: 8, leading: 24, bottom: 20, trailing: 20))
                    }
                    if let t = picked { ShareDetails(tunnel: t).id(t.id) }
                }
            }
        }
    }
}

private struct ShareLine: View {
    @EnvironmentObject private var model: AppModel
    let tunnel: Tunnel
    let selected: Bool

    var body: some View {
        let state = model.state(tunnel.id)
        let look = Status.of(state, now: model.now)
        HStack(spacing: 12) {
            Button { MainNav.shared.share = tunnel.id } label: {
                HStack(spacing: 12) {
                    Badge(status: look)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(tunnel.name).font(.system(size: 14, weight: .semibold)).foregroundStyle(Tint.text)
                        Text(ShareWords.route(tunnel, model.shareAddress(tunnel))).font(.system(size: 12.5)).foregroundStyle(Tint.dim)
                    }
                    Spacer(minLength: 8)
                    Text(ShareWords.status(tunnel, state, model.now)).font(.system(size: 12.5, weight: .medium)).monospacedDigit()
                        .foregroundStyle(look.color)
                }
                .lineLimit(1)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(selected ? .isSelected : [])
            RunSwitch(tunnel: tunnel)
        }
        .padding(.horizontal, 14).padding(.vertical, 11)
        .background(selected ? Tint.selected : .clear)
        .contextMenu { TunnelActions(tunnel: tunnel) }
    }
}

@MainActor
enum ShareWords {
    /// "localhost:3000 → demo.example.net"
    static func route(_ t: Tunnel, _ address: String?) -> String {
        let port = t.forwards.first { $0.kind == .remote }?.targetPort
        let from = port.map { "localhost:\(String($0))" } ?? "This Mac"
        guard let a = address else { return from + (t.shareRelay != nil ? " → waiting for its address" : "") }
        return from + " → " + a.replacingOccurrences(of: "https://", with: "").replacingOccurrences(of: "http://", with: "")
    }

    static func status(_ t: Tunnel, _ s: TunnelState, _ now: Date) -> String {
        guard s.isUp else { return Status.of(s, now: now).words }
        return t.stopsAt.map { Wording.stopsLine($0, now: now) } ?? "Live until you pause it"
    }
}

private struct ShareDetails: View {
    @EnvironmentObject private var model: AppModel
    let tunnel: Tunnel

    var body: some View {
        let state = model.state(tunnel.id)
        let look = Status.of(state, now: model.now)
        let address = model.shareAddress(tunnel)
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 8) {
                Badge(status: look, size: 40)
                VStack(alignment: .leading, spacing: 1) {
                    Text(tunnel.name).font(.system(size: 16, weight: .bold)).lineLimit(1)
                    Text(ShareWords.status(tunnel, state, model.now)).font(.system(size: 13, weight: .medium)).foregroundStyle(look.color).lineLimit(1)
                }
                Spacer(minLength: 0)
                IconMenu(glyph: .more, label: "More actions", size: 28) { TunnelActions(tunnel: tunnel) }
            }
            if tunnel.paused {
                Button { model.resume(tunnel.id) } label: { Tag("Share again", .play) }.buttonStyle(.pill(.primary, 34, wide: true))
            } else {
                Button { if let a = address { model.copy(a, toast: "Copied \(a)") } } label: { Tag("Copy link", .copy) }
                    .buttonStyle(.pill(.primary, 34, wide: true)).disabled(address == nil)
            }
            HStack(spacing: 6) {
                Button { if let u = address.flatMap(URL.init(string:)) { NSWorkspace.shared.open(u) } } label: { Tag("Open", .open) }
                    .disabled(address == nil || !state.isUp)
                Button { model.show(.inspector(tunnel.id)) } label: { Tag("Requests", .log) }
                    .help("See each request, send it again or copy it as curl")
            }
            .buttonStyle(.pill(.soft, 32, wide: true, padding: 6))
            Rule()
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if case .failed(let m) = state { FailureBox(tunnel: tunnel, message: m) }
                    if let a = address, state.isUp, let img = QRCode.image(a, size: 150) {
                        Image(nsImage: img).interpolation(.none).padding(10)
                            .background(Color.white, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .frame(maxWidth: .infinity)
                            .accessibilityLabel("QR code for \(a)")
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        Fact("Link", address ?? "Waiting for it")
                        if let pw = tunnel.sharePassword {
                            HStack(spacing: 0) {
                                Fact("Password", pw)
                                Button { model.copy(pw, toast: "Copied the password") } label: { Icon(.copy, 15) }
                                    .buttonStyle(.round(.ghost, 26)).help("Copy the password").accessibilityLabel("Copy the password")
                            }
                        } else {
                            Fact("Password", "None")
                        }
                        Fact("From", tunnel.forwards.first { $0.kind == .remote }.map { "localhost:\(String($0.targetPort))" } ?? "This Mac")
                        Fact("Through", ShareRelay.named(tunnel.shareRelay)?.name ?? tunnel.host)
                        Fact("Requests", tunnel.shareInspect == false ? "Not recorded" : "\(model.supervisor.inspector(tunnel.id)?.inspector.exchanges.count ?? 0) recorded")
                    }
                    Rule()
                    DayBar(id: tunnel.id)
                }
            }
            .scrollIndicators(.never)
            HStack(spacing: 6) {
                Button { model.show(.editor(EditorTarget(id: tunnel.id))) } label: { Tag("Edit", .edit) }
                Button { model.show(.log(tunnel.id)) } label: { Tag("Log", .log) }
                Spacer(minLength: 0)
                if !tunnel.paused { Button { model.pause(tunnel.id) } label: { Tag("Stop", .pause) } }
            }
            .buttonStyle(.pill())
        }
        .detailsPanel()
    }
}

// MARK: - Files

/// The files of a server with an open session. Everything goes over that
/// session's connection, so looking around never logs in again.
struct FilesPage: View {
    @ObservedObject private var model = TerminalModel.shared

    private var tab: TerminalTab? {
        model.tabs.first { $0.id == model.filesFor } ?? model.tabs.first { $0.phase == .connected && $0.controlPath != nil }
    }

    var body: some View {
        if let t = tab { FilesOf(tab: t).id(t.id) } else {
            VStack(spacing: 0) {
                PageBar("Files")
                EmptyNote(glyph: .files, title: "Files on your servers",
                          text: "Browse, download and upload files, or edit one in your own editor: each save goes back to the server.") {
                    ServerPicker(title: "Pick a server")
                }
            }
        }
    }
}

/// Hosts to show the files of, the open ones first.
private struct ServerPicker: View {
    let title: String
    var body: some View {
        let model = TerminalModel.shared
        PickMenu(title) {
            let all = model.hostList().all
            let open = all.filter { model.live(on: $0.id) != nil }
            if !open.isEmpty { Section("Open") { ForEach(open) { h in Button(h.name) { model.showFiles(h) } } } }
            Section(open.isEmpty ? "Hosts" : "Connect to") {
                ForEach(all.filter { h in !open.contains { $0.id == h.id } }) { h in Button(h.name) { model.showFiles(h) } }
            }
        }
    }
}

private struct FilesOf: View {
    @ObservedObject var tab: TerminalTab

    var body: some View {
        if tab.phase == .connected, let m = TerminalModel.shared.files(tab) {
            FilesView(model: m) { ServerPicker(title: tab.title) }
        } else {
            VStack(spacing: 0) {
                PageBar("Files", tab.title) { ServerPicker(title: tab.title) }
                switch tab.phase {
                case .connecting:
                    EmptyNote(glyph: .files, title: "Connecting to \(tab.title)…", text: "Its files show here as soon as the login is done.") {
                        ProgressView().controlSize(.small)
                    }
                case .connected:
                    EmptyNote(glyph: .files, title: "No files over this session",
                              text: "Files need a session whose connection can be shared, and this one's can't.") { EmptyView() }
                case .refused(let why):
                    EmptyNote(glyph: .clock, title: "Not connected", text: why) {
                        Button("Try again") { TerminalModel.shared.reconnect(tab, byHand: true) }.buttonStyle(.pill(.primary, 32))
                    }
                case .ended:
                    EmptyNote(glyph: .files, title: "The session on \(tab.title) ended", text: "Reconnect to see its files.") {
                        Button("Reconnect") { TerminalModel.shared.reconnect(tab, byHand: true) }.buttonStyle(.pill(.primary, 32))
                    }
                }
            }
        }
    }
}

// MARK: - Snippets

struct SnippetsPage: View {
    @ObservedObject private var model = TerminalModel.shared
    @EnvironmentObject private var app: AppModel
    @State private var editing: Snippet?
    @State private var isNew = false

    /// Run goes to the session picked in the sidebar.
    private var target: TerminalTab? { model.current.flatMap { $0.phase == .connected ? $0 : nil } }

    var body: some View {
        let projects = model.projectSnippets
        VStack(spacing: 0) {
            PageBar("Snippets", target.map { "Run in \($0.title)" } ?? "Open a session to run one") {
                Button { isNew = true; editing = Snippet(name: "", command: "") } label: { Tag("New snippet", .plus) }
                    .buttonStyle(.pill(.primary, 32))
            }
            if model.snippets.isEmpty && projects.isEmpty {
                EmptyNote(glyph: .snippets, title: "Commands you type often",
                          text: "Save one and run it in any session with a click. A host can also run one each time you connect.") {
                    Button("New snippet") { isNew = true; editing = Snippet(name: "", command: "") }.buttonStyle(.pill(.primary, 34))
                }
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 22) {
                        if !model.snippets.isEmpty { list("Yours", model.snippets, own: true) }
                        if !projects.isEmpty { list("From .tunnels.toml", projects, own: false) }
                    }
                    .padding(EdgeInsets(top: 8, leading: 24, bottom: 20, trailing: 24))
                }
            }
        }
        .sheet(item: $editing) { s in
            SnippetSheet(snippet: s, isNew: isNew) { done in
                if let i = model.snippets.firstIndex(where: { $0.id == done.id }) { model.snippets[i] = done } else { model.snippets.append(done) }
                model.saveSnippets()
            }
        }
    }

    private func list(_ title: String, _ items: [Snippet], own: Bool) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.system(size: 13, weight: .semibold)).padding(.horizontal, 4)
            VStack(spacing: 0) {
                ForEach(items) { s in
                    HStack(spacing: 12) {
                        Icon(.snippets, 16).foregroundStyle(Tint.blueText).frame(width: 30, height: 30).background(Tint.blueBack, in: Circle())
                        VStack(alignment: .leading, spacing: 2) {
                            Text(s.name).font(.system(size: 14, weight: .semibold))
                            Text(s.command).font(.system(size: 12, design: .monospaced)).foregroundStyle(Tint.dim)
                        }
                        .lineLimit(1)
                        Spacer(minLength: 8)
                        if let p = s.project { Text(p).font(.system(size: 12)).foregroundStyle(Tint.dim) }
                        if s.asksFirst { Text("Asks first").font(.system(size: 12)).foregroundStyle(Tint.dim) }
                        if own {
                            Button { isNew = false; editing = s } label: { Icon(.edit, 15) }.buttonStyle(.round(.ghost, 28)).accessibilityLabel("Edit \(s.name)").help("Edit")
                            Button { remove(s) } label: { Icon(.trash, 15) }.buttonStyle(.round(.ghost, 28)).accessibilityLabel("Delete \(s.name)").help("Delete")
                        }
                        Button("Run") {
                            guard let t = target else { return }
                            MainNav.shared.go(.session)
                            model.send(s, to: t)
                        }
                        .buttonStyle(.pill(.soft, 28)).disabled(target == nil)
                    }
                    .padding(.horizontal, 14).padding(.vertical, 11)
                    if s.id != items.last?.id { Rule() }
                }
            }
            .whiteCard()
        }
    }

    private func remove(_ s: Snippet) {
        model.snippets.removeAll { $0.id == s.id }
        model.saveSnippets()
    }
}

private struct SnippetSheet: View {
    @State var snippet: Snippet
    let isNew: Bool
    let save: (Snippet) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(isNew ? "New snippet" : "Edit snippet").font(.system(size: 16, weight: .bold))
            TextField("Name", text: $snippet.name).textFieldStyle(.roundedBorder)
            TextField("Command", text: $snippet.command, axis: .vertical).textFieldStyle(.roundedBorder).font(.system(size: 13, design: .monospaced)).lineLimit(1...5)
            Toggle("Ask before running it", isOn: $snippet.asksFirst)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.buttonStyle(.pill()).keyboardShortcut(.cancelAction)
                Button("Save") {
                    var s = snippet
                    // A new command that changes the server asks, as before.
                    if isNew, Snippet.looksRisky(s.command) { s.asksFirst = true }
                    save(s)
                    dismiss()
                }
                .buttonStyle(.pill(.primary)).keyboardShortcut(.defaultAction)
                .disabled(snippet.name.trimmingCharacters(in: .whitespaces).isEmpty || snippet.command.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 440)
    }
}
