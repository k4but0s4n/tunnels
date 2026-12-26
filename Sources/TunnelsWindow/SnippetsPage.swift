import CTunnelsGTK
import Foundation
import TunnelsCore

/// Commands you type often.
final class SnippetsPage: Pane {
    private var picked: UUID?
    private var opened = false
    private var slim: Bool { MainWindow.shared.room == .slim }

    /// Run goes to the session used last.
    private var target: Session? { Sessions.shared.lastUsed }

    override func content() -> String { "\(SnippetStore().load()) \(target?.id.uuidString ?? "") \(Hosts.shared.saved.map(\.startupSnippet)) \(Projects.shared.snippets)" }

    override func build() {
        let win = MainWindow.shared, list = SnippetStore().load(), theirs = Projects.shared.snippets
        let new = slim ? iconButton(.plus, "New snippet", .primary) { editSnippet(nil) } : button("New snippet", .plus, .primary) { editSnippet(nil) }
        let bar = win.bar("Snippets", list.isEmpty ? "" : "\(list.count)", find: false, new)
        // From projects you approved: to run, not to change here.
        let more = theirs.isEmpty ? nil : vbox(6, heading("From your projects"), card(theirs.map { s in
            let run = button("Run…") { [self] in go(s) }
            enabled(run, target.map { s.applies(to: $0.host.server.host) } ?? false)
            return line(SafeText.line(s.name), SafeText.line(s.command), tag(SafeText.line(s.project ?? "")), named(run, "Run \(SafeText.line(s.name))"))
        }))
        guard let one = list.first(where: { $0.id == picked }) ?? list.first else {
            if let more { return fill(root, [bar, keptScroll(pad(vbox(12, more, target == nil ? text("Open a session to run one.", "dim s") : nil), 6, slim ? 14 : 18, 18, slim ? 14 : 20))]) }
            return fill(root, [bar, blank(.code, "acc", "Commands you type often", "Save one and run it in any session with a click. A host can also run one each time you connect.",
                                          button("New snippet", .plus, .primary) { editSnippet(nil) })])
        }
        if slim, opened {
            return fill(root, [win.bar(one.name, back: { [self] in opened = false; update(force: true) }, find: false), keptScroll(pad(details(one), 4, 16, 16, 16))])
        }
        let rows = card(list.map { s in
            let b = wide(pressable(hbox(10, wide(vbox(1, text(s.name, "sb"), text(s.command, "dim s mono"))), s.asksFirst ? tag("Asks first") : nil), "row", name: "\(s.name), \(s.command)") { [self] in picked = s.id; opened = true; update(force: true) })
            gtk_widget_set_name(b, "snippet:" + s.id.uuidString)
            let run = pad(button("Run") { [self] in go(s) }, 0, 14, 0, 0)
            enabled(run, target != nil)
            let r = hbox(0, b, run), on = s.id == one.id && !slim
            css(r, "sel", on); css(b, "sel", on)
            onPress(r, button: 3) { x, a, c in openMenu(r, [.item("Edit…") { editSnippet(s) }, .item("Delete…", danger: true) { deleteSnippet(s) }], at: (a, c)) }
            return r
        })
        let left = wide(keptScroll(pad(vbox(12, rows, more, target == nil ? text("Open a session to run one.", "dim s") : nil), 6, slim ? 14 : 18, 18, slim ? 14 : 20)))
        guard !slim else { return fill(root, [bar, left]) }
        fill(root, [bar, tall(hbox(0, left, pad(size(css("panel", vbox(0, tall(details(one)))), 312), 4, 18, 18, 0)))])
    }

    private func go(_ s: Snippet) {
        guard let t = target else { return }
        MainWindow.shared.show(.session(t.id))
        Sessions.shared.send(s, to: t)
    }

    private func details(_ s: Snippet) -> W {
        let runs = Hosts.shared.saved.filter { $0.startupSnippet == s.id }.map(\.name)
        let run = target.map { t in button("Run on \(t.host.name)" + (s.asksFirst ? "…" : ""), .terminal, .primary) { [self] in go(s) } }
        return vbox(13, text(s.name, "b l"), text("Command", "dim s"), codeLine(s.command), fact("Offered on", s.host ?? "Every host"), runs.isEmpty ? nil : fact("Runs on connect", runs.joined(separator: ", ")),
                    s.asksFirst ? note("Tunnels shows it and asks before it runs.", .warn) : nil, run, slim ? nil : vspacer(),
                    hbox(6, wide(button("Edit", .edit) { editSnippet(s) }), wide(button("Delete", nil, .danger) { deleteSnippet(s) })))
    }
}

private func change(_ f: (inout [Snippet]) -> Void) {
    var l = SnippetStore().load()
    f(&l)
    do { try SnippetStore().save(l) } catch { MainWindow.shared.toast("Couldn't save the snippets: \(error)") }
    MainWindow.shared.refresh()
}

func deleteSnippet(_ s: Snippet) { confirm("Delete “\(s.name)”?", "The command is gone from the list. Nothing changes on a server.", "Delete") { change { $0.removeAll { $0.id == s.id } } } }

func editSnippet(_ old: Snippet?) {
    var s = old ?? Snippet(name: "", command: "")
    let d = Dialog(old == nil ? "New snippet" : "Edit snippet", width: 540)
    var ask: W!, touched = old != nil
    let ok = button("Save", nil, .primary) {
        // A new command that changes the server asks first.
        d.close()
        change { l in if let i = l.firstIndex(where: { $0.id == s.id }) { l[i] = s } else { l.append(s) } }
    }
    let judge = { enabled(ok, !s.name.trimmingCharacters(in: .whitespaces).isEmpty && !s.command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) }
    let name = entry(s.name, hint: "Restart web") { s.name = $0; judge() }
    ask = toggle(s.asksFirst, "Ask before running it") { s.asksFirst = $0; touched = touched || $0 != Snippet.looksRisky(s.command) }
    let area = textArea(s.command, height: 92) {
        s.command = $0
        judge()
        if !touched { tg_switch_set(ask, Snippet.looksRisky($0) ? 1 : 0) }
    }
    named(area.view, "Command")
    let hosts = Array(Set(Hosts.shared.list().all.map(\.server.host))).sorted()
    d.add(field("Name", name), vbox(6, text("Command", "dim"), area.box),
          field("Offer it on", start(choice(["Every host"] + hosts, at: (hosts.firstIndex(of: s.host ?? "") ?? -1) + 1, search: hosts.count > 8) { s.host = $0 == 0 ? nil : hosts[$0 - 1] })),
          card([line("Ask before running it", "For commands that change or stop something", ask)]))
    d.foot(nil, button("Cancel") { d.close() }, ok)
    judge()
    d.open(focus: name)
}
