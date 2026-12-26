import CTunnelsGTK
import Foundation
import TunnelsCore

/// The Terminal page: a field that finds or connects, every host in its
/// group, and the picked one's details.
final class HostsPage: Pane {
    static weak var current: HostsPage?

    private var picked: String?
    private var several: Set<String> = []
    private var opened = false
    private var showsHidden = false
    private var typed = ""
    private var filter = HostFilter()
    private var field: W!, problem = vbox(0), body = tall(wide(vbox(0))), chips = hbox(6), title = vbox(0)
    private var shownRows: [HostList.Host] = []
    private var keys = Mods(raw: 0), last = (id: "", at: Date.distantPast)

    private var slim: Bool { MainWindow.shared.room == .slim }
    private var hosts: Hosts { Hosts.shared }

    override init() {
        super.init()
        HostsPage.current = self
        field = wide(tg_entry("", "Type a host, user@server or a whole ssh command")!)
        css(field, "field big")
        named(field, "Host to find or connect to")
        on(field, "changed") { [unowned self] in typed = value(field).trimmingCharacters(in: .whitespaces); tg_clear(problem); picked = nil; update(force: true) }
        on(field, "activate") { [unowned self] in go() }
        onKey(field, first: true) { [unowned self] k, m in
            if k == Key.down, let h = shownRows.first { pick(h.id); focusRow(h.id); return true }
            if k == Key.escape, !typed.isEmpty { tg_text_set(field, ""); return true }
            return false
        }
        var filterButton: W!
        filterButton = button("Filter", .filter) { [unowned self] in openFilter(filterButton) }
        fill(root, [title, pad(hbox(8, field, filterButton), 6, 18, 0, 20), pad(chips, 0, 18, 0, 20), pad(problem, 0, 18, 0, 20), body])
    }

    override func focus() { if MainWindow.shared.dialogs.isEmpty { gtk_widget_grab_focus(field) } }
    override func find() -> Bool { focus(); return true }

    override func content() -> String {
        let l = hosts.list()
        let live = Sessions.shared.all.map { "\($0.host.id)\($0.phase)" }
        return "\(l) \(live) \(hosts.recents.entries()) \(WindowSettings.shared.foldedGroups) \(WindowSettings.shared.hiddenHosts) \(WindowSettings.shared.theme) \(SnippetStore().load().count)"
    }

    private func used(_ h: HostList.Host) -> String {
        guard let e = hosts.recents.entries().first(where: { $0.id == h.id }) else { return "Never" }
        return e.at.map { Wording.lastUsed($0, now: Date()) } ?? "Earlier"
    }

    override func build() {
        let win = MainWindow.shared
        let everything = hosts.list()
        filter = filter.kept(in: everything)
        let hidden = Set(WindowSettings.shared.hiddenHosts)
        let list = everything.hiding(hidden).shown
        let shown = list.filtered(by: filter)
        let away = everything.filtered(by: filter).hiding(hidden).hidden
        // Hidden hosts are still found by typing their name.
        let found = typed.isEmpty ? nil : everything.filtered(by: filter).find(typed)
        let folded = Set(WindowSettings.shared.foldedGroups.map { $0.lowercased() })
        shownRows = found ?? shown.sections.filter { filter.isOn || !folded.contains($0.title.lowercased()) }.flatMap(\.hosts) + (showsHidden ? away : [])
        let many = shownRows.filter { several.contains($0.id) }
        let one = shownRows.first { $0.id == picked } ?? (typed.isEmpty ? hosts.recents.load().lazy.compactMap { id in self.shownRows.first { $0.id == id } }.first : nil) ?? shownRows.first

        let n = list.all.count
        let words = many.count > 1 ? "\(many.count) of \(n) selected" : filter.isOn ? "\(shown.all.count) of \(n) hosts" : n == 0 ? "" : "\(n) host\(n == 1 ? "" : "s")"
        let over = slim && opened && one != nil
        let new = slim ? iconButton(.plus, "New host", .primary) { editHost(nil) } : button("New host", .plus, .primary) { editHost(nil) }
        fill(title, [over ? win.bar(one!.name, back: { [self] in opened = false; update(force: true) }, find: false) : win.bar("Terminal", words, find: false, new)])
        var w = gtk_widget_get_next_sibling(title)
        while let x = w { w = gtk_widget_get_next_sibling(x); if x != body { visible(x, !over) } }
        if over { return fill(body, [keptScroll(pad(details(one!), 4, 16, 16, 16))]) }

        let on = everything.groups.filter { filter.has(group: $0.name) }.map { ($0.name, true) } + everything.tags.filter { filter.has(tag: $0.name) }.map { ($0.name, false) }
        fill(chips, on.map { name, isGroup in
            help(pressable(css("tag on", hbox(5, tg_label(name), drawn(.close, 11))), name: "Stop filtering by \(name)") { [self] in
                if isGroup { filter.toggle(group: name) } else { filter.toggle(tag: name) }
                update(force: true)
            }, "Stop filtering by \(name)")
        } + (on.isEmpty ? [] : [button("Clear", nil, .link, small: true) { [self] in filter = HostFilter(); update(force: true) }]))
        visible(chips, !on.isEmpty)

        if everything.all.isEmpty {
            return fill(body, [blank(.terminal, "acc", "Your hosts show here", "The servers of your tunnels, the ones in ~/.ssh/config, and the ones you add. Type user@server above to add one now.",
                                     button("New host", .plus, .primary) { editHost(nil) })])
        }
        let rows = vbox(16)
        anyTags = shownRows.contains { !$0.tags.isEmpty }
        let isOn = { (h: HostList.Host) in many.count > 1 ? many.contains { $0.id == h.id } : h.id == one?.id }
        if let found {
            tg_append(rows, found.isEmpty ? para(filter.isOn ? "No host in this filter matches." : "No host matches. Press Enter to connect to what you typed.", "dim") : table(found, isOn))
        } else {
            for s in shown.sections {
                let shut = !filter.isOn && folded.contains(s.title.lowercased())
                tg_append(rows, vbox(6, header(s.title, s.hosts.count, shut) { [self] in
                    if shut { WindowSettings.shared.foldedGroups.removeAll { $0.lowercased() == s.title.lowercased() } } else { WindowSettings.shared.foldedGroups.append(s.title) }
                    update(force: true)
                }, shut ? nil : table(s.hosts, isOn)))
            }
            if shown.sections.isEmpty, filter.isOn { tg_append(rows, para("No host has all of this.", "dim")) }
            if !away.isEmpty {
                tg_append(rows, vbox(6, header("Hidden", away.count, !showsHidden) { [self] in showsHidden.toggle(); update(force: true) }, showsHidden ? table(away, isOn) : nil))
            }
        }
        let left = wide(keptScroll(pad(rows, 12, slim ? 14 : 18, 18, slim ? 14 : 20)))
        guard !slim, let one else { return fill(body, [left]) }
        fill(body, [tall(hbox(0, left, pad(size(css("panel", vbox(0, tall(many.count > 1 ? together(many) : details(one)))), 312), 12, 18, 18, 0)))])
    }

    // MARK: The list

    private func header(_ title: String, _ n: Int, _ shut: Bool, _ f: @escaping () -> Void) -> W {
        let b = start(pressable(hbox(7, drawn(shut ? .right : .down, 14), text(title, "b"), text("\(n)", "dim s")), name: "\(title), \(n), \(shut ? "folded" : "shown")", f))
        gtk_widget_set_name(b, "group:" + title)
        return b
    }

    private var showsLogin: Bool { MainWindow.shared.room == .wide }

    private var anyTags = false
    private func cells(_ a: W, _ b: W, _ tags: W?, _ login: W, _ used: W) -> W {
        hbox(12, cell(a, slim ? 0 : 120), slim ? nil : cell(b, 0), slim ? tags : anyTags ? cell(tags ?? hbox(0), 100) : nil, showsLogin ? cell(login, 78) : nil, slim ? nil : cell(used, 62))
    }
    /// A column: `w` pixels, or what is left with 0.
    private func cell(_ x: W, _ w: Int) -> W {
        tg_label_narrow(x)
        let b = middle(hbox(0, wide(x)))
        return w == 0 ? wide(b) : size(b, w)
    }

    private func table(_ list: [HostList.Host], _ isOn: (HostList.Host) -> Bool) -> W {
        let head = css("row tight", cells(text("Name", "headcell"), text("Address", "headcell"), slim ? nil : text("Tags", "headcell"), text("Log in", "headcell"), text("Used", "headcell")))
        return card((slim ? [] : [head]) + list.map { row($0, isOn($0)) })
    }

    private func row(_ h: HostList.Host, _ on: Bool) -> W {
        let live = Sessions.shared.live(on: h.id)
        let state = live.map { $0.phase == .connected ? "Open" : "Connecting" }
        let fits = TagFit.count(h.tags, address: "", width: 98)
        var tags: W?
        if !h.tags.isEmpty {
            tags = hbox(5, list: h.tags.prefix(max(1, fits)).map { t in tag(t, on: filter.has(tag: t)) } + (fits < h.tags.count && fits > 0 ? [text("+\(h.tags.count - fits)", "dim xs")] : []))
        }
        let name = slim ? vbox(1, text(h.name, "sb"), text(h.address, "dim s")) : text(h.name, "sb")
        let say = [h.name, h.address, kind(h), state ?? "last used: " + used(h)].joined(separator: ", ")
        let b = pressable(cells(name, text(h.address, "dim s"), tags, text(kind(h), "dim s"), state.map { text($0, live!.phase == .connected ? "ok sb s" : "warn sb s") } ?? text(used(h), "dim s")), "row", name: say) { [self] in click(h) }
        gtk_widget_set_name(b, "host:" + h.id)
        help(b, "\(h.name), \(h.address)\nDouble-click or Enter connects, Ctrl-click picks several")
        css(b, "sel", on && !slim)
        onRelease(b, first: true) { [self] _, _, m in keys = m }
        onKey(b, first: true) { k, m in
            if Key.isEnter(k) { if m.ctrl { Sessions.shared.open(h, split: true) } else { Sessions.shared.reopen(h) }; return true }
            return false
        }
        onPress(b, button: 3) { [self] _, x, y in
            let many = shownRows.filter { several.contains($0.id) }
            if many.count > 1, several.contains(h.id) { return openMenu(b, manyMenu(many), at: (x, y)) }
            openMenu(b, hostMenu(h), at: (x, y))
        }
        return b
    }

    private func focusRow(_ id: String) { if let w = tg_find(root, "host:" + id) { gtk_widget_grab_focus(w) } }

    private func click(_ h: HostList.Host) {
        let m = keys
        keys = Mods(raw: 0)
        if last.id == h.id, -last.at.timeIntervalSinceNow < 0.45, !m.ctrl, !m.shift { return Sessions.shared.reopen(h) }
        last = (h.id, Date())
        if m.ctrl {
            if several.isEmpty, let p = picked ?? shownRows.first?.id { several = [p] }
            if several.remove(h.id) == nil { several.insert(h.id) }
            if several.count < 2 { picked = several.first ?? h.id; several = [] }
        } else if m.shift, let a = shownRows.firstIndex(where: { $0.id == picked }), let b = shownRows.firstIndex(where: { $0.id == h.id }), a != b {
            several = Set(shownRows[min(a, b)...max(a, b)].map(\.id))
        } else { several = []; picked = h.id; opened = true }
        update(force: true)
    }
    func pick(_ id: String) { several = []; picked = id; update(force: true) }

    override func key(_ k: UInt32, _ m: Mods) -> Bool {
        if k == Key.escape, slim, opened { opened = false; update(force: true); return true }
        guard m.none, k == Key.up || k == Key.down, gtk_widget_has_focus(field) == 0, let i = shownRows.firstIndex(where: { $0.id == picked }) else { return false }
        let j = k == Key.down ? i + 1 : i - 1
        guard shownRows.indices.contains(j) else { if j < 0 { focus() }; return true }
        pick(shownRows[j].id)
        focusRow(shownRows[j].id)
        return true
    }

    private func go() {
        let list = hosts.list()
        let shown = list.filtered(by: filter).find(typed)
        let what = ConnectText.resolve(typed, in: list, shown: shown)
        if what == .unknown {
            guard !typed.isEmpty else { return }
            return fill(problem, [pad(note(filter.isOn && shown.isEmpty && !list.find(typed).isEmpty ? "No host in this filter matches. Clear the filter to look in all of them."
                                           : "That isn't one of your hosts, and it doesn't look like user@server or an ssh command.", .bad), 10, 0, 0, 0)])
        }
        tg_text_set(field, "")
        connect(what)
    }

    private func openFilter(_ w: W) {
        let list = hosts.list().hiding(Set(WindowSettings.shared.hiddenHosts)).shown
        func labels(_ title: String, _ l: [HostList.Label], _ has: (String) -> Bool, _ f: @escaping (String) -> Void) -> [W] {
            [text(title, "headcell")] + l.map { x in hbox(8, wide(checkbox(x.name, has(x.name)) { [self] _ in f(x.name); update(force: true) }), text("\(x.count)", "dim s")) }
        }
        let a = vbox(7, list: labels("Groups", list.groups, filter.has(group:)) { [self] in filter.toggle(group: $0) })
        let b = vbox(7, list: labels("Tags", list.tags, filter.has(tag:)) { [self] in filter.toggle(tag: $0) } + (list.tags.isEmpty ? [para("No tags yet. Right-click a host to add one.", "dim s", chars: 22)] : []))
        let sc = tg_scroll(pad(hbox(22, size(top(a), 150), size(top(b), 150)), 14, 16, 14, 16), 0)!
        tg_scroll_natural(sc, 380)
        let pop = tg_popover(w, sc)!
        css(pop, "menupop")
        tg_popover_below(pop)
        on(pop, "closed") { onMain { gtk_widget_unparent(pop) } }
        tg_popover_open(pop)
    }

    // MARK: Details

    private func kind(_ h: HostList.Host) -> String {
        if h.needsKey { return "No key" }
        if let a = h.saved?.auth { return a.title }
        return h.server.agent != nil ? "Agent" : h.server.keyPath.hasSuffix("_sk") ? "Security key" : "Key"
    }

    private func details(_ h: HostList.Host) -> W {
        let s = h.server, saved = h.saved, live = Sessions.shared.live(on: h.id)
        let u = used(h)
        let words = live != nil ? (live!.phase == .connected ? "A session is open" : "Connecting…") : u == "Never" ? "Not opened yet" : "Last opened " + (u == "Today" || u == "Yesterday" ? u.lowercased() : u)
        let out = vbox(13)
        tg_append(out, vbox(2, help(text(h.name, "b l"), h.name), text(words, "dim s")))
        tg_append(out, hbox(6, wide(button(live == nil ? "Connect" : "Go to its session", .terminal, .primary) { Sessions.shared.reopen(h) }), button("Edit") { editHost(h) }))
        tg_append(out, hbox(6, wide(button("Open as a split", .split) { Sessions.shared.open(h, split: true) }), menuButton(.dots, "More for \(h.name)", .soft) { hostMenu(h) }))
        tg_append(out, rule())
        let inner = vbox(6)
        tg_append(inner, fact("Address", s.host + (s.port == 22 ? "" : ":\(s.port)")))
        tg_append(inner, fact("User", s.user))
        let k = kind(h), key = (s.keyPath as NSString).lastPathComponent
        tg_append(inner, fact("Log in", k == "No key" ? "No key chosen yet" : k == "Password" ? "Password" : k == "Agent" ? s.keyDescription : "\(k), \(key)"))
        if !s.jumpChain.isEmpty { tg_append(inner, fact("Through", s.jumpChain.map(\.host).joined(separator: " → "))) }
        if let p = saved?.proxy { tg_append(inner, fact("Proxy", p.summary)) }
        tg_append(inner, fact("Group", hosts.group(of: h) ?? "None"))
        if !h.tags.isEmpty { tg_append(inner, fact("Tags", h.tags.joined(separator: ", "))) }
        if let o = h.origin { tg_append(inner, fact("From", o)) }
        for a in h.also { tg_append(inner, fact("Also", a)) }
        tg_append(inner, pad(rule(), 7, 0, 7, 0))
        let snip = saved?.startupSnippet.flatMap { id in SnippetStore().load().first { $0.id == id } }
        tg_append(inner, fact("On connect", snip.map { "Snippet: " + $0.name } ?? "Just the shell"))
        let r = hosts.reattach(h)
        tg_append(inner, fact("Session", r == .off ? "New each time" : "Keep with \(r.rawValue)"))
        let t = Service.shared.tunnels.filter { !$0.isShare && $0.host == s.host && $0.port == s.port }
        tg_append(inner, fact("Tunnels", t.isEmpty ? "None" : t.map { x in x.name + (x.forwards.first.map { ", :\($0.listenPort)" } ?? "") }.joined(separator: "; ")))
        let theme = Sessions.theme(saved)
        let look = pressable(hbox(8, themeDots(theme, 26, 17), wide(text(saved?.theme ?? "As in Settings", "s sb")), drawn(.down, 13)), "tb small", name: "Theme for \(h.name): \(saved?.theme ?? "as in Settings")") { pickTheme(for: h) }
        tg_append(inner, hbox(8, size(text("Theme", "dim s"), 92), look))
        if slim { tg_append(out, inner) } else { tg_append(out, tall(tg_scroll(inner, 0))) }
        return out
    }

    private func together(_ l: [HostList.Host]) -> W {
        let groups = Set(l.map { hosts.group(of: $0) ?? HostList.noGroup })
        let shared = l[0].tags.filter { t in l.allSatisfy { $0.has(tag: t) } }
        return vbox(13, vbox(2, text("\(l.count) hosts", "b l"), para(l.map(\.name).joined(separator: ", "), "dim s")),
                    button("Connect to all \(l.count)", .terminal, .primary) { l.forEach { Sessions.shared.open($0) } }, rule(),
                    hbox(8, size(text("Group", "dim s"), 60), wide(text(groups.count == 1 ? groups.first! : "Different ones", "s")), menuButton(.edit, "Change the group", .soft) { groupItems(l) }),
                    hbox(8, size(text("Tags", "dim s"), 60), wide(para(shared.isEmpty ? "None in common" : shared.joined(separator: ", "), "s")), menuButton(.edit, "Change the tags", .soft) { tagItems(l) }),
                    rule(), para("What you change here goes to all \(l.count). Hosts from ~/.ssh/config are saved in Tunnels; that file stays as it is.", "dim s"))
    }
}

/// What was typed in a field that connects.
func connect(_ what: ConnectText, split: Bool = false) {
    func new(_ s: SavedHost) {
        let known = !HostKeys.knownFingerprints(host: s.host, port: s.port).isEmpty
        let edit = { editHost(nil, filled: s) }
        // First its identity, like any new server, then how to log in.
        if known || !s.jumps.isEmpty { edit() } else { showTrust(s.server) { after(0.25, edit) } }
    }
    switch what {
    case .host(let h): if split { Sessions.shared.open(h, split: true) } else { Sessions.shared.reopen(h) }
    case .new(let q): new(SavedHost(host: q.host, port: q.port, user: q.user, identity: Hosts.shared.firstKey))
    case .command(let s): new(s)
    case .unknown: break
    }
}

// MARK: What a host can do

func hostMenu(_ h: HostList.Host) -> [MenuItem] {
    let own = Hosts.shared.file(h.saved?.id), hidden = WindowSettings.shared.hiddenHosts.contains(h.id)
    var m: [MenuItem] = [.item("Connect", hint: "Enter") { Sessions.shared.open(h) }, .item("Open as a split", hint: "Ctrl Enter") { Sessions.shared.open(h, split: true) }, .line, .item("Edit…") { editHost(h) }]
    if let own { m.append(.item("Duplicate") { duplicateHost(own) }) }
    m += [.sub("Group", groupItems([h])), .sub("Tags", tagItems([h])), .item("Theme…") { pickTheme(for: h) }]
    if let s = Sessions.shared.live(on: h.id), s.phase == .connected, s.controlPath != nil {
        m.append(s.term?.heard == true ? .item("Remove the command marks") { removeMarks(s) } : .item("Mark commands on \(h.name)…") { askMarks(s) })
    }
    m += editorItems(h)
    m += [.line, .item(hidden ? "Show in the list again" : "Hide from this list") { Hosts.shared.setHidden(!hidden, [h]) }]
    if let own { m.append(.item("Delete…", danger: true) { deleteHost(own) }) }
    return m
}

private func manyMenu(_ l: [HostList.Host]) -> [MenuItem] {
    let hidden = l.allSatisfy { WindowSettings.shared.hiddenHosts.contains($0.id) }
    return [.item("Connect to \(l.count) hosts") { l.forEach { Sessions.shared.open($0) } }, .line, .sub("Group", groupItems(l)), .sub("Tags", tagItems(l)), .line,
            .item(hidden ? "Show in the list again" : "Hide from this list") { Hosts.shared.setHidden(!hidden, l) }]
}

private func groupItems(_ l: [HostList.Host]) -> [MenuItem] {
    let hosts = Hosts.shared, now = Set(l.map { hosts.group(of: $0)?.lowercased() ?? "" })
    return hosts.groups.map { g in .check(g, now == [g.lowercased()]) { hosts.setGroup(g, l) } } + [.check(HostList.noGroup, now == [""]) { hosts.setGroup(nil, l) }, .line,
        .item("New group…") { askLine("Name the new group", "Group", yes: "Add") { hosts.setGroup($0, l) } }]
}

private func tagItems(_ l: [HostList.Host]) -> [MenuItem] {
    let hosts = Hosts.shared
    return hosts.tags.map { t in
        let all = l.allSatisfy { $0.has(tag: t) }
        return .check(t, all) { hosts.setTags([t], !all, l) }
    } + (hosts.tags.isEmpty ? [] : [.line]) + [.item("New tag…") { askLine("Name the new tag", "Tag", yes: "Add") { hosts.setTags(splitTags($0), true, l) } }]
}

/// "db, staging" is two tags.
func splitTags(_ s: String) -> [String] { s.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty } }

private func deleteHost(_ h: SavedHost) {
    confirm("Delete \(h.name)?", "Its settings\(h.auth == .password && h.identityID == nil ? " and its saved password" : "") go. A tunnel to it, and your ~/.ssh/config, stay as they are.", "Delete") { Hosts.shared.delete(h) }
}

extension Hosts {
    private func unique(_ l: [String]) -> [String] {
        var seen = Set<String>()
        return l.filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }.sorted { $0.lowercased() < $1.lowercased() }
    }
    var groups: [String] { unique(saved.compactMap(\.group) + Service.shared.tunnels.compactMap(\.group)) }
    var tags: [String] { unique(saved.flatMap(\.tags)) }
    /// The key a new host starts with.
    var firstKey: String { SSHKeys.list().first { !$0.isSecurityKey }?.path ?? "" }
    func group(of h: HostList.Host) -> String? { h.saved != nil ? h.saved?.group : Tunnel.cleanGroup(h.server.group) }

    func setGroup(_ g: String?, _ l: [HostList.Host]) { change(l.filter { group(of: $0) != Tunnel.cleanGroup(g) }) { $0.group = Tunnel.cleanGroup(g) } }
    func setTags(_ t: [String], _ on: Bool, _ l: [HostList.Host]) {
        change(l) { h in for x in t { h.tags.removeAll { $0.lowercased() == x.lowercased() }; if on { h.tags.append(x) } } }
    }
    func setHidden(_ hide: Bool, _ l: [HostList.Host]) {
        let ids = Set(l.map(\.id))
        WindowSettings.shared.hiddenHosts.removeAll { ids.contains($0) }
        if hide { WindowSettings.shared.hiddenHosts += ids.sorted() }
        MainWindow.shared.refresh()
    }

    /// Changes hosts without opening their settings. One from a tunnel or
    /// ~/.ssh/config is saved in Tunnels by it. It never connects.
    private func change(_ l: [HostList.Host], _ f: (inout SavedHost) -> Void) {
        for h in l {
            var s = h.saved.flatMap { file($0.id) } ?? h.editable
            f(&s)
            guard save(s) else { break }
            became(h, s)
        }
        MainWindow.shared.refresh()
    }

    /// `h` is saved as `s` now: what remembers it by its id follows.
    func became(_ h: HostList.Host, _ s: SavedHost) {
        let r = s.resolved(identities)
        guard h.saved == nil else {
            return Sessions.shared.adopt(h.id) { x in if let n = x.adopting(r) { x = n } }
        }
        let id = HostList.Host.savedID(s.id)
        if let i = WindowSettings.shared.hiddenHosts.firstIndex(of: h.id) { WindowSettings.shared.hiddenHosts[i] = id }
        recents.rename(h.id, to: id)
        if HostsPage.current?.root != nil { HostsPage.current?.pick(id) }
        Sessions.shared.adopt(h.id) { x in if let n = x.adopting(r) { x = n } }
    }

    func delete(_ h: SavedHost) {
        do { try SavedHostStore().remove(h.id) } catch { return MainWindow.shared.toast("Couldn't delete it: \(error)") }
        if h.identityID == nil, h.auth == .password { background({ Keyring.forget(h.id.uuidString) }) {} }
        reload()
        MainWindow.shared.refresh()
    }

    func saveIdentity(_ i: SavedIdentity) -> Bool {
        do { try SavedIdentityStore().save(identities.filter { $0.id != i.id } + [i]) } catch { MainWindow.shared.toast("Couldn't save it: \(error)"); return false }
        reload()
        return true
    }

    /// Hosts using it keep its login as their own.
    func deleteIdentity(_ i: SavedIdentity) {
        let old = Keyring.load(i.id.uuidString)
        for h in saved where h.identityID == i.id {
            var r = h.resolved(identities)
            r.identityID = nil
            if r.auth == .password, let old { _ = Keyring.save(r.id.uuidString, "Tunnels: \(r.address)", old) }
            save(r)
        }
        try? SavedIdentityStore().save(identities.filter { $0.id != i.id })
        Keyring.forget(i.id.uuidString)
        reload()
    }
}

// MARK: Themes

/// Three of its colours on its background.
func themeDots(_ t: TerminalTheme, _ w: Int, _ h: Int) -> W {
    middle(canvas(w, h) { cr, w, h, _ in
        tg_round_rect(cr, 0, 0, w, h, 4)
        ink(cr, t.background)
        cairo_fill(cr)
        for (i, c) in [1, 2, 4].enumerated() {
            ink(cr, t.ansi[c])
            cairo_arc(cr, w / 2 + Double(i - 1) * 6.5, h / 2, 2.4, 0, 2 * .pi)
            cairo_fill(cr)
        }
    })
}

/// A theme as a small terminal, with its name under it.
func themeTile(_ name: String, _ halves: [TerminalTheme], on: Bool, _ f: @escaping () -> Void) -> W {
    let shot = canvas(-1, 62) { cr, w, h, _ in
        let p = Style.shared.palette, part = w / Double(halves.count)
        tg_round_rect(cr, 1.5, 1.5, w - 3, h - 3, 9)
        cairo_clip(cr)
        for (i, t) in halves.enumerated() {
            let x = Double(i) * part
            ink(cr, t.background)
            cairo_rectangle(cr, x, 0, part, h)
            cairo_fill(cr)
            cairo_save(cr)
            cairo_rectangle(cr, x, 0, part, h)
            cairo_clip(cr)
            cairo_select_font_face(cr, "monospace", CAIRO_FONT_SLANT_NORMAL, CAIRO_FONT_WEIGHT_NORMAL)
            cairo_set_font_size(cr, 12)
            cairo_move_to(cr, x + 12, 25)
            for (s, c) in [("deploy@web-1", t.ansi[2]), (" ~", t.ansi[4]), (" $ ls", t.foreground)] { ink(cr, c); cairo_show_text(cr, s) }
            for k in 1..<7 {
                ink(cr, t.ansi[k])
                cairo_new_sub_path(cr)
                cairo_arc(cr, x + 17 + Double(k - 1) * 15, 43, 5, 0, 2 * .pi)
                cairo_fill(cr)
            }
            cairo_restore(cr)
        }
        cairo_reset_clip(cr)
        tg_round_rect(cr, 1.5, 1.5, w - 3, h - 3, 9)
        ink(cr, on ? p.acc : p.line)
        cairo_set_line_width(cr, on ? 3 : 1.5)
        cairo_stroke(cr)
    }
    let b = wide(pressable(vbox(5, shot, hbox(5, on ? css("acc", drawn(.check, 13, weight: 2.6)) : nil, text(name, on ? "sb s" : "s"))), "tile", name: name + (on ? ", chosen" : ""), f))
    tg_label_narrow(b)
    return b
}

/// All of them, for one host or, without one, for Settings. It stays open so
/// that several can be tried: open sessions change at once.
func pickTheme(for host0: HostList.Host?) {
    var host = host0
    let d = Dialog(host.map { "Theme for \($0.name)" } ?? "Terminal theme", width: 640, height: 600)
    let grid = vbox(14), count = text("", "dim s")
    var query = "", kind = 2
    func now() -> String? { host == nil ? WindowSettings.shared.theme : host?.saved?.theme }
    func set(_ t: String?) {
        if let h = host {
            Hosts.shared.setTheme(t, for: h)
            host = h.themed(t).flatMap { n in Hosts.shared.list().all.first { $0.id == n.id } } ?? h
        } else {
            WindowSettings.shared.theme = t ?? TerminalTheme.sameAsApp
            Sessions.shared.restyle()
        }
        MainWindow.shared.refresh()
        draw()
    }
    func draw() {
        let list = TerminalTheme.all.filter { t in (kind == 2 || t.isDark == (kind == 0)) && (query.isEmpty || t.name.lowercased().contains(query.lowercased())) }
        var tiles: [W] = []
        if query.isEmpty, kind == 2 {
            if host == nil { tiles.append(themeTile(TerminalTheme.sameAsApp, [.appLight, .appDark], on: now() == TerminalTheme.sameAsApp) { set(nil) }) } else {
                let s = TerminalTheme.all.first { $0.name == WindowSettings.shared.theme }
                tiles.append(themeTile("As in Settings", s.map { [$0] } ?? [.appLight, .appDark], on: now() == nil) { set(nil) })
            }
        }
        tiles += list.map { t in themeTile(t.name, [t], on: now() == t.name) { set(t.name) } }
        fill(grid, stride(from: 0, to: tiles.count, by: 3).map { i in
            let r = hbox(12, list: Array(tiles[i..<min(i + 3, tiles.count)]) + (0..<max(0, i + 3 - tiles.count)).map { _ in wide(hbox(0)) })
            gtk_box_set_homogeneous(tg_box(r), 1)
            return r
        })
        setText(count, "\(list.count) of \(TerminalTheme.all.count) shown. " + (host?.themeNote ?? "It changes the terminal only, never the app. A host can have its own."))
    }
    d.add(hbox(10, entry("", hint: "Find a theme") { query = $0.trimmingCharacters(in: .whitespaces); draw() }, segments(["Dark", "Light", "All"], at: 2) { kind = $0; draw() }), grid)
    d.foot(count, button("Done", nil, .primary) { d.close() })
    draw()
    d.open()
}
