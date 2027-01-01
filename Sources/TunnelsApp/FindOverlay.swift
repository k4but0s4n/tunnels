import AppKit
import SwiftUI
import TunnelsCore

/// ⌘K: one box for hosts, tunnels, snippets, commands and settings.
struct FindOverlay: View {
    @EnvironmentObject private var app: AppModel
    @ObservedObject private var terminal = TerminalModel.shared
    @State private var query = ""
    @State private var selection = 0
    @FocusState private var typing: Bool

    enum How { case plain, split, files }

    struct Item: Identifiable {
        var id: String
        var section: String
        var glyph: Glyph
        var title: String
        var text = ""
        var act: String
        /// A host: ⌘↵ and ⌥↵ work on it too.
        var isHost = false
        var run: @MainActor (How) -> Void
    }

    var body: some View {
        let items = self.items
        let on = items.indices.contains(selection) ? items[selection] : nil
        ZStack(alignment: .top) {
            Color.black.opacity(0.18).contentShape(Rectangle()).onTapGesture(perform: close).accessibilityHidden(true)
            VStack(spacing: 0) {
                HStack(spacing: 12) {
                    Icon(.search, 20).foregroundStyle(Tint.dim)
                    TextField("", text: $query, prompt: Text("Connect or find anything").foregroundColor(Tint.dim))
                        .textFieldStyle(.plain).font(.system(size: 19)).focused($typing)
                        .accessibilityLabel("Connect or find anything")
                        .onSubmit { run(on, .plain) }
                    Button(action: close) { Key("esc") }.buttonStyle(.plain).keyboardShortcut(.cancelAction).accessibilityLabel("Close")
                }
                .padding(.horizontal, 18).frame(height: 58)
                Rule()
                ScrollViewReader { scroll in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 5) {
                            ForEach(Array(items.enumerated()), id: \.element.id) { i, item in
                                if i == 0 || items[i - 1].section != item.section {
                                    Text(item.section).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(Tint.dim).padding(.horizontal, 10)
                                        .padding(.top, i == 0 ? 0 : 4)
                                }
                                row(item, on: i == selection).id(item.id)
                            }
                            if items.isEmpty {
                                Text("Nothing matches. Type user@server to add one.").font(.system(size: 13)).foregroundStyle(Tint.dim).padding(14)
                            }
                        }
                        .padding(.horizontal, 10).padding(.vertical, 12)
                    }
                    .frame(maxHeight: 420)
                    .fixedSize(horizontal: false, vertical: true)
                    .onChange(of: selection) { _, s in if items.indices.contains(s) { scroll.scrollTo(items[s].id) } }
                }
                Rule()
                HStack(spacing: 7) {
                    Key("↵"); Text(on?.act ?? "Open")
                    if on?.isHost == true {
                        Key("⌘↵"); Text("Open as a split")
                        Key("⌥↵"); Text("Files")
                    }
                    Spacer()
                }
                .font(.system(size: 12)).foregroundStyle(Tint.dim)
                .padding(.horizontal, 18).padding(.vertical, 11)
                .accessibilityHidden(true)
            }
            .frame(width: 640)
            .background(Tint.window, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(Tint.edge))
            .shadow(color: .black.opacity(0.25), radius: 22, y: 18)
            .padding(.top, 84)
            .onKeyPress(.downArrow) { selection = min(selection + 1, max(items.count - 1, 0)); return .handled }
            .onKeyPress(.upArrow) { selection = max(selection - 1, 0); return .handled }
            .background {
                Group {
                    Button("") { run(on, .split) }.keyboardShortcut(.return, modifiers: .command)
                    Button("") { run(on, .files) }.keyboardShortcut(.return, modifiers: .option)
                }
                .opacity(0).accessibilityHidden(true)
            }
        }
        .onAppear { typing = true }
        .onChange(of: query) { selection = 0 }
        .accessibilityAddTraits(.isModal)
    }

    private func row(_ item: Item, on: Bool) -> some View {
        Button { run(item, .plain) } label: {
            HStack(spacing: 11) {
                Icon(item.glyph, 19).foregroundStyle(on ? Tint.blueText : Tint.dim)
                Text(item.title).font(.system(size: 14, weight: .semibold)).layoutPriority(1)
                Text(item.text).font(.system(size: 13)).foregroundStyle(Tint.dim)
                Spacer(minLength: 8)
                Text(item.act).font(.system(size: 12.5, weight: .medium)).foregroundStyle(on ? Tint.blueText : Tint.dim).fixedSize()
                if on { Icon(.enter, 14).foregroundStyle(Tint.blueText) }
            }
            .lineLimit(1)
            .padding(.horizontal, 14).frame(height: 44)
            .background(on ? Tint.selected : .clear, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private func close() { MainNav.shared.finding = false }

    private func run(_ item: Item?, _ how: How) {
        guard let item else { return }
        close()
        item.run(item.isHost ? how : .plain)
    }

    // MARK: What is found

    private var items: [Item] {
        let q = query.trimmingCharacters(in: .whitespaces)
        let hosts = hosts(q), rest = tunnels(q) + snippets(q) + commands(q) + settings(q)
        // A plain word that is a command: Return runs it, not a login to a server of that name.
        return hosts.map(\.id) == ["new"] && !ConnectText.isAddress(q) ? rest + hosts : hosts + rest
    }

    private func hosts(_ q: String) -> [Item] {
        let list = terminal.hostList()
        let recent = terminal.recentIDs()
        let all = list.all.sorted { (recent.firstIndex(of: $0.id) ?? .max) < (recent.firstIndex(of: $1.id) ?? .max) }
        let found = (q.isEmpty ? all : list.find(q)).prefix(q.isEmpty ? 4 : 5)
        var out = found.map { h in
            Item(id: "host" + h.id, section: "Terminal", glyph: .terminal, title: h.name, text: h.detail, act: "Connect", isHost: true) { how in
                HostActions.connect(.host(h), split: how == .split, files: how == .files)
            }
        }
        if !q.isEmpty, found.isEmpty || q.contains("@") || q.lowercased().hasPrefix("ssh ") {
            switch ConnectText.resolve(q, in: list) {
            case .new(let n):
                out.append(Item(id: "new", section: "Terminal", glyph: .plus, title: "New host \(n.user)@\(n.host)" + (n.port == 22 ? "" : ":\(String(n.port))"),
                                text: "Checks its identity first", act: "Set up") { _ in HostActions.connect(.new(n)) })
            case .command(let s):
                out.append(Item(id: "new", section: "Terminal", glyph: .plus, title: "New host \(s.address)", text: "From your ssh command", act: "Set up") { _ in
                    HostActions.connect(.command(s))
                })
            case .host, .unknown: break
            }
        }
        return out
    }

    private func tunnels(_ q: String) -> [Item] {
        guard !q.isEmpty else { return [] }
        return FindText.ranked(app.tunnels, q, name: { $0.name }, also: { [$0.host, $0.group ?? "", $0.forwards.map { String($0.listenPort) }.joined(separator: " ")] })
            .prefix(3).flatMap { t -> [Item] in
                let s = app.state(t.id)
                let f = t.forwards.first { $0.kind == .local }
                let words = Status.of(s, now: app.now).words
                let open = Item(id: "tunnel" + t.id.uuidString, section: "Tunnels", glyph: t.isShare ? .share : .tunnel, title: t.name,
                                text: Wording.place(t) + ", " + words.lowercased(),
                                act: s.isUp && !t.isShare ? f.map { TunnelDetails.openTitle($0, app.openApp($0)) } ?? "Show" : "Show") { _ in
                    if s.isUp, !t.isShare, f != nil { app.openFirst(t) } else { app.reveal(t) }
                }
                let run = Item(id: "run" + t.id.uuidString, section: "Tunnels", glyph: t.paused ? .play : .pause,
                               title: (t.paused ? "Resume " : "Pause ") + t.name, act: "Run") { _ in t.paused ? app.resume(t.id) : app.pause(t.id) }
                let edit = Item(id: "edit" + t.id.uuidString, section: "Tunnels", glyph: .edit, title: "Edit " + t.name, act: "Edit") { _ in
                    app.show(.editor(EditorTarget(id: t.id)))
                }
                return [open, run] + (s.isFailed ? [edit] : [])
            }
    }

    private func snippets(_ q: String) -> [Item] {
        guard !q.isEmpty, let tab = terminal.current, tab.phase == .connected else { return [] }
        return FindText.ranked(terminal.offered(on: tab), q, name: { $0.name }, also: { [$0.command] }).prefix(3).map { s in
            Item(id: "snippet" + s.id.uuidString, section: "Snippets", glyph: .snippets, title: s.name, text: s.command,
                 act: "Run in \(tab.title)") { _ in MainNav.shared.go(.session); terminal.send(s, to: tab) }
        }
    }

    private func commands(_ q: String) -> [Item] {
        let nav = MainNav.shared
        func c(_ g: Glyph, _ title: String, _ key: String = "", _ also: String = "", _ run: @escaping @MainActor () -> Void) -> (Item, String) {
            (Item(id: "do" + title, section: "Do", glyph: g, title: title, text: key, act: "Run") { _ in run() }, also)
        }
        var all = [
            c(.plus, "New tunnel", "⌘N") { app.show(.editor(EditorTarget())) },
            c(.host, "New host", "", "ssh server") { nav.go(.terminal); HostsModel.shared.newHost() },
            c(.share, "Quick share a dev server", "⌃⌥S", "public link") { app.show(.quickShare) },
            c(.share, "Share a port", "", "public link") { app.show(.relayShare) },
        ]
        if !q.isEmpty {
            all += [
                c(.edit, "New tunnel from an ssh command", "", "paste") { app.show(.editor(EditorTarget(pasteCommand: true))) },
                c(.pause, "Pause all tunnels", "", "stop") { app.pauseAll() },
                c(.play, "Resume all tunnels", "", "start") { app.resumeAll() },
                c(.log, "Log and history") { app.show(.log(nav.tunnel)) },
                c(.copy, "Copy diagnostics", "", "bug report") { app.copyDiagnostics() },
                c(.search, "Find machines on your network", "", "discover scan lan local servers") { nav.go(.health); LanModel.shared.open = true },
                c(.host, "Add servers from ~/.ssh/config", "", "import") { app.show(.onboarding) },
                c(.info, "Introduction to Tunnels", "", "tour help welcome getting started onboarding") { app.show(.introduction) },
                c(.share, "Shared links") { nav.go(.shares) },
                c(.laptop, "Connect", "", "incoming pair computer mac linux invitation receiver reverse virtual machine vm") { nav.go(.connect) },
                c(.sase, "SASE", "", "check point harmony tenant region gateway ztna application mcp") { nav.go(.sase) },
                c(.key, "Keys", "", "identities generate") { nav.go(.keys) },
                c(.snippets, "Snippets", "", "commands") { nav.go(.snippets) },
                c(.shield, "Known servers", "", "known_hosts identity fingerprint") { nav.go(.servers) },
            ]
            if let tab = terminal.current, tab.phase == .connected {
                all.append(c(.files, "Files on \(tab.title)", "⌘4", "sftp upload download") { terminal.openFiles(tab) })
            }
        }
        return FindText.ranked(all, q, name: { $0.0.title }, also: { [$0.1] }).prefix(4).map(\.0)
    }

    private func settings(_ q: String) -> [Item] {
        SettingsPage.find(q).prefix(4).map { f in
            Item(id: "set" + f.page.rawValue + f.item, section: "Settings", glyph: .gear, title: f.item, text: f.item == f.page.title ? "" : f.page.title, act: "Go to") { _ in
                MainNav.shared.go(.settings(f.page))
            }
        }
    }
}
