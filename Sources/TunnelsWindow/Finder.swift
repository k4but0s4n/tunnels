import CTunnelsGTK
import Foundation
import TunnelsCore

/// Ctrl Shift K: one box for hosts, tunnels, snippets, commands and settings.
enum Finder {
    struct Item {
        var section: String, glyph: Glyph, title: String, sub = "", act: String
        var isHost = false
        var run: (_ split: Bool) -> Void
    }

    static func open() {
        guard MainWindow.shared.dialogs.isEmpty else { return }
        let d = Dialog("Connect or find", width: 640, height: 500, bare: true)
        let list = pad(vbox(1), 6, 10, 8, 10), foot = pad(hbox(7), 9, 18, 10, 18)
        var items: [Item] = [], rows: [W] = [], at = 0
        let e = wide(tg_entry("", "Connect or find anything")!)
        css(e, "finding")
        named(e, "Connect or find anything")
        let sc = tall(tg_scroll(list, 0)!)
        func run(_ i: Int, split: Bool = false) {
            guard items.indices.contains(i) else { return }
            let x = items[i]
            d.close()
            after(0.05) { x.run(split && x.isHost) }
        }
        func mark(_ i: Int) {
            if rows.indices.contains(at) { css(rows[at], "sel", false) }
            at = i
            guard items.indices.contains(i) else { return tg_clear(foot) }
            css(rows[i], "sel", true)
            tg_scroll_into(sc, rows[i])
            fill(foot, [keycap("Enter"), text(items[i].act.lowercased(), "dim s")] + (items[i].isHost ? [keycap("Ctrl Enter"), text("in a split", "dim s")] : []))
        }
        func look() {
            items = find(value(e).trimmingCharacters(in: .whitespaces))
            rows = []
            var kids: [W] = [], section = ""
            for (i, x) in items.enumerated() {
                if x.section != section { section = x.section; kids.append(pad(text(section, "headcell"), kids.isEmpty ? 2 : 10, 0, 4, 12)) }
                let b = pressable(hbox(12, css("acc", drawn(x.glyph, 18)), wide(middle(vbox(0, text(x.title, "sb"), x.sub.isEmpty ? nil : text(x.sub, "dim s")))), text(x.act, "dim s")), "hit", name: "\(x.title), \(x.sub), \(x.act)") { run(i) }
                gtk_widget_set_focusable(b, 0)
                tg_label_ellipsis_off(gtk_widget_get_last_child(gtk_widget_get_first_child(b)))
                rows.append(b)
                kids.append(b)
            }
            if items.isEmpty { kids = [pad(para("Nothing matches. Type user@server to add one.", "dim"), 14, 12, 14, 12)] }
            fill(list, kids)
            at = 0
            mark(0)
        }
        on(e, "changed") { look() }
        onKey(e, first: true) { k, m in
            if k == Key.down { if at + 1 < items.count { mark(at + 1) }; return true }
            if k == Key.up { if at > 0 { mark(at - 1) }; return true }
            if Key.isEnter(k) { run(at, split: m.ctrl); return true }
            return false
        }
        d.add(pad(hbox(10, drawn(.search, 19), e, text("Esc closes", "dim s")), 10, 18, 8, 18), rule(), sc, rule(), foot)
        look()
        d.open(focus: e)
    }

    private static func find(_ q: String) -> [Item] { hosts(q) + tunnels(q) + snippets(q) + commands(q) + settings(q) }

    private static func hosts(_ q: String) -> [Item] {
        let list = Hosts.shared.list(), recent = Hosts.shared.recents.load()
        let all = list.all.sorted { (recent.firstIndex(of: $0.id) ?? .max) < (recent.firstIndex(of: $1.id) ?? .max) }
        let found = (q.isEmpty ? all : list.find(q)).prefix(q.isEmpty ? 4 : 5)
        var out = found.map { h in Item(section: "Hosts", glyph: .terminal, title: h.name, sub: h.address, act: Sessions.shared.live(on: h.id) == nil ? "Connect" : "Go to its session", isHost: true) { connect(.host(h), split: $0) } }
        if !q.isEmpty, found.isEmpty || q.contains("@") || q.lowercased().hasPrefix("ssh ") {
            let what = ConnectText.resolve(q, in: list)
            switch what {
            case .new(let n): out.append(Item(section: "Hosts", glyph: .plus, title: "New host \(n.user)@\(n.host)" + (n.port == 22 ? "" : ":\(n.port)"), sub: "Checks its identity first", act: "Set up") { _ in connect(what) })
            case .command(let s): out.append(Item(section: "Hosts", glyph: .plus, title: "New host \(s.address)", sub: "From your ssh command", act: "Set up") { _ in connect(what) })
            case .host, .unknown: break
            }
        }
        return out
    }

    private static func tunnels(_ q: String) -> [Item] {
        guard !q.isEmpty else { return [] }
        let s = Service.shared
        return FindText.ranked(s.tunnels, q, name: { $0.name }, also: { [$0.host, $0.group ?? "", $0.forwards.map { "\($0.listenPort)" }.joined(separator: " ")] }).prefix(3).flatMap { t -> [Item] in
            guard let sum = s.summary(t.id) else { return [] }
            return [Item(section: "Tunnels", glyph: .tunnel, title: t.name, sub: Wording.plainRoute(t), act: t.isShare ? ShareLook(sum).words : StateLook(sum).words) { _ in showTunnel(t.id) },
                    Item(section: "Tunnels", glyph: t.paused ? .play : .pause, title: (t.paused ? "Resume " : "Pause ") + t.name, act: "Run") { _ in s.run(t.paused ? "resume" : "pause", t.id.uuidString) }]
        }
    }

    private static func snippets(_ q: String) -> [Item] {
        guard !q.isEmpty, let to = Sessions.shared.lastUsed else { return [] }
        return FindText.ranked(Snippet.offered(own: SnippetStore().load(), projects: Projects.shared.snippets, host: to.host.server.host), q, name: { $0.name }, also: { [$0.command] }).prefix(3).map { n in
            Item(section: "Snippets", glyph: .code, title: n.name, sub: n.command, act: n.asksFirst ? "Asks first" : "Run on \(to.host.name)") { _ in MainWindow.shared.show(.session(to.id)); Sessions.shared.send(n, to: to) }
        }
    }

    private static func commands(_ q: String) -> [Item] {
        let w = MainWindow.shared, s = Service.shared
        var all: [(Glyph, String, String, () -> Void)] = [(.plus, "New tunnel", "", { editTunnel() }), (.terminal, "New host", "ssh server", { w.show(.terminal); editHost(nil) })]
        if !q.isEmpty {
            all += [(.edit, "New tunnel from an ssh command", "paste", { pasteCommand() }), (.globe, "Share a port", "public link webhook", { sharePort() }), (.globe, "Quick share", "dev server link", { quickShare() }), (.globe, "Shared links", "requests webhook inspector", { w.show(.shared) }), (.folder, "Tunnels from a project", ".tunnels.toml", { addProject() }), (.pause, "Pause all tunnels", "stop", { s.all("pause") }), (.play, "Resume all tunnels", "start", { s.all("resume") }),
                    (.menu, "Log and history", "", { showLog() }), (.server, "Add servers from ~/.ssh/config", "import", { showWelcome() }), (.code, "Snippets", "commands", { w.show(.snippets) }),
                    (.key, "Keys", "ssh identities agent passphrase", { w.show(.keys) }), (.plus, "Generate a key", "ssh-keygen new", { generateKey() }), (.shield, "Known servers", "known_hosts identity fingerprint", { w.show(.known) }),
                    (.laptop, "Connect", "pair incoming mac linux computer", { w.show(.connect) }), (.plus, "Pair a computer", "connect invitation mac linux", { w.show(.connect); pairComputer() }),
                    (.download, "Import tunnels", "", { importTunnels() }), (.up, "Export tunnels", "", { exportTunnels() }), (.keyboard, "Keyboard shortcuts", "keys", { showShortcuts() })]
        }
        return FindText.ranked(all, q, name: { $0.1 }, also: { [$0.2] }).prefix(4).map { g, title, _, f in Item(section: "Commands and settings", glyph: g, title: title, act: "Run") { _ in f() } }
    }

    private static func settings(_ q: String) -> [Item] {
        guard !q.isEmpty else { return [] }
        return SettingsTab.allCases.flatMap { p -> [Item] in
            let hits = p.items.filter { FindText.matches(q, [$0]) }
            return (hits.isEmpty && FindText.matches(q, [p.title]) ? [p.title] : hits).map { x in Item(section: "Commands and settings", glyph: .gear, title: x, sub: "Settings, \(p.title)", act: "Go to") { _ in MainWindow.shared.show(.settings(p)) } }
        }.prefix(4).map { $0 }
    }
}
