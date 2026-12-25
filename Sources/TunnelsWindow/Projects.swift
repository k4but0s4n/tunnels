import CTunnelsGTK
import Foundation
import TunnelsCore

/// The projects whose tunnels are in the list, and how their files are now.
final class Projects {
    static let shared = Projects()

    enum File: Equatable { case approved, changed, gone }
    private(set) var files: [String: File] = [:]
    /// Commands from the files as they were approved. They always ask first.
    private(set) var snippets: [Snippet] = []
    private var looking = false

    /// Reads the files again: a pull can change one at any time.
    func look() {
        let dirs = Set(Service.shared.tunnels.compactMap(\.project))
        guard !looking, !dirs.isEmpty || !files.isEmpty else { return }
        looking = true
        background({ () -> ([String: File], [Snippet]) in
            let a = ProjectApprovals.load()
            var out: [String: File] = [:]
            for d in dirs {
                let text = try? ProjectFile.read((d as NSString).appendingPathComponent(ProjectFile.fileName))
                // As it is, letter for letter.
                out[d] = text.map { t in a.approved[d]?.utf8.elementsEqual(t.utf8) == true ? .approved : .changed } ?? .gone
            }
            let old = dirs.sorted().compactMap { d in a.approved[d].flatMap { try? ProjectFile.parse($0, directory: d) } }
            return (out, old.flatMap(\.snippets))
        }) { [self] f, s in
            looking = false
            guard f != files || s != snippets else { return }
            (files, snippets) = (f, s)
            MainWindow.shared.refresh()
        }
    }
}

/// The person picks the project's folder, or one inside it.
func addProject() {
    pickFiles(MainWindow.shared.window, "The project's folder", "Choose", folders: true) { urls in
        guard let u = urls.first else { return }
        // As a shell in the folder names it, so the command and the window agree.
        openProject(u.resolvingSymlinksInPath().path)
    }
}

private struct Reading {
    var file: ProjectFile
    var approvals: ProjectApprovals
    /// The file as it was approved before.
    var old: ProjectFile?
    var tunnels: [Tunnel]
    var command: String
}

func openProject(_ folder: String) {
    let saved = Service.shared.tunnels
    background({ () -> Result<Reading, Error>? in
        guard let path = ProjectFile.find(from: folder) else { return nil }
        return Result {
            let p = try ProjectFile.load(path), a = ProjectApprovals.load()
            return Reading(file: p, approvals: a, old: a.approved[p.directory].flatMap { try? ProjectFile.parse($0, directory: p.directory) },
                           tunnels: p.tunnels(existing: saved) { ProjectFile.defaultKey(for: $0) }, command: ProjectFile.suggestedCommand(in: p.directory))
        }
    }) { r in
        switch r {
        case .success(let r): showProject(r, saved)
        case .failure(let e): cannot("This file can't be used", "\(e)")
        case nil: cannot("No project tunnels here", "There is no \(ProjectFile.fileName) in \(SafeText.line(tilde(folder))) or above it. It lists the tunnels a project needs, so everyone on the team gets the same ones.")
        }
    }
}

private func cannot(_ title: String, _ words: String) {
    let d = Dialog(title, width: 460)
    d.add(para(SafeText.line(words), "dim", selectable: true))
    d.foot(button("What goes in the file", nil, .link) { openLink("https://github.com/\(UpdateCheck.repository)/blob/main/docs/projects.md") }, button("Close", nil, .primary) { d.close() })
    d.open()
}

/// What a project's file asks for, all of it, before anything is added. Once
/// approved, the same dialog has how to use it.
private func showProject(_ r: Reading, _ saved: [Tunnel]) {
    let p = r.file, name = SafeText.line(p.name), approved = r.approvals.isApproved(p)
    let standing = p.entries.map { p.standing($0, saved: saved, old: r.old) }
    let settled = approved && standing.allSatisfy { $0 == .same }
    let d = Dialog("Tunnels from \(name)", width: 560)
    d.add(vbox(2, text(SafeText.line(tilde(p.directory) + "/" + ProjectFile.fileName), "sb", middle: true),
               para(settled ? "You approved this file, and its tunnels are in your list." : approved ? "You approved this file. Your list is different from it." : r.old == nil && r.approvals.approved[p.directory] == nil ? "It asks for these. Nothing starts until you approve it." : "It changed since you approved it. Nothing here is used until you approve it again.", "dim")))
    if settled { useProject(d, r) }
    let restarts = zip(r.tunnels, standing).compactMap { t, s in s == .changed && !t.paused && saved.first { $0.id == t.id }.map { !p.describes($0) } == true ? t.name : nil }
    if !restarts.isEmpty { d.add(note("\(SafeText.line(Wording.names(restarts))) \(restarts.count == 1 ? "is running, and logs in again" : "are running, and log in again") with the change.", .warn)) }
    let rows = zip(zip(p.entries, r.tunnels), standing).map { x, s -> W in
        let (e, t) = x
        let login = "\(t.user.isEmpty ? "" : t.user + "@")\(t.host)" + (t.port == 22 ? "" : ":\(t.port)") + ", with \(t.keyDescription)"
        let asks = e.key.map { k in t.keyPath == k || tilde(t.keyPath) == k ? nil : "The file names the key \(k), which isn't on this computer" } ?? nil
        return css("row", hbox(12, middle(wide(vbox(2, list: [text(SafeText.line(e.name), "sb")] + Wording.routes(t).map { para(SafeText.line($0), "dim") }
                                                + [para(SafeText.line(login), "dim s"), asks.map { para(SafeText.line($0), "dim s") }]
                                                + (s == .changed ? before(e, t, saved.first { $0.id == t.id }, r.old) : []).map { para(SafeText.line($0), "warn s") }))),
                               s == .same ? tag("In your list") : tag(s == .new ? "New" : "Changed", on: true)))
    }
    d.add(card(rows))
    let gone = p.dropped(from: saved)
    if !gone.isEmpty { d.add(note("No longer in the file: \(SafeText.line(Wording.names(gone.map(\.name)))). \(gone.count == 1 ? "It stays" : "They stay") in your list until you remove \(gone.count == 1 ? "it" : "them").")) }

    let vars = p.variables
    if !vars.isEmpty {
        d.add(card([css("row", vbox(4, list: [text("Variables for your command", "dim s")] + vars.map { para($0.line, "mono s", selectable: true) }))]))
        let odd = vars.filter(\.changesPrograms).compactMap { $0.line.split(separator: "=").first.map(String.init) }
        if !odd.isEmpty, !settled { d.add(note("\(odd.joined(separator: ", ")) \(odd.count == 1 ? "changes" : "change") how programs run. Approve only if you know why the project sets \(odd.count == 1 ? "it" : "them").", .warn)) }
    }
    if !p.snippets.isEmpty {
        d.add(card([css("row", vbox(4, list: [text("Commands for the terminal. Each asks before it runs.", "dim s")] + p.snippets.map { para(SafeText.line("\($0.name): \($0.command)"), "mono s", selectable: true) }))]))
    }

    if settled {
        let close = button("Close", nil, .primary) { d.close() }
        d.foot(nil, close)
        return d.open(focus: close)
    }
    if !approved { d.add(note("If the file changes later, Tunnels asks again.")) }
    var yes: W!
    yes = button(approved ? "Match the file" : r.tunnels.allSatisfy { t in saved.contains { $0.id == t.id } } ? "Approve the change" : "Approve and add", nil, .primary) {
        enabled(yes, false)
        background({ () -> [String] in
            // Exactly the text that was shown, whatever the file is by now.
            var a = ProjectApprovals.load()
            a.approve(p)
            do { try a.save() } catch { return ["Your approval couldn't be saved: \(error.localizedDescription)"] }
            var wrong: [String] = []
            for (t, s) in zip(r.tunnels, standing) where s != .same {
                let had = saved.contains { $0.id == t.id }
                guard let m = try? ControlClient().send(ControlRequest(command: had ? "update" : "add", tunnel: t)) else { return wrong + [Service.notRunning] }
                if !m.ok { wrong.append("\(t.name): \(m.message ?? "it couldn't be saved.")") }
            }
            return wrong
        }) { wrong in
            Projects.shared.look()
            d.close()
            guard wrong.isEmpty else {
                let e = Dialog("Not everything from \(name) was added", width: 460)
                wrong.forEach { e.add(note(SafeText.line($0), .bad)) }
                e.foot(button("Close") { e.close() }, button("Try again", nil, .primary) { e.close(); openProject(p.directory) })
                return e.open()
            }
            let n = standing.filter { $0 == .new }.count
            MainWindow.shared.toast(n > 0 ? "Added \(n) tunnel\(n == 1 ? "" : "s") from \(name), paused" : "The tunnels from \(name) are as the file says")
            MainWindow.shared.show(.tunnels)
            if let t = zip(r.tunnels, standing).first(where: { $0.1 == .new })?.0 { TunnelsPage.current?.pick(t.id, open: false) }
        }
    }
    let no = button("Not now") { d.close() }
    d.foot(nil, no, yes)
    d.open(focus: no)
}

/// What a changed tunnel was until now.
private func before(_ e: ProjectFile.Entry, _ t: Tunnel, _ had: Tunnel?, _ old: ProjectFile?) -> [String] {
    var out: [String] = []
    if let had {
        let was = Wording.routes(had).filter { !Wording.routes(t).contains($0) }
        if !was.isEmpty { out.append("Before: " + was.joined(separator: ", ")) }
        if (had.user, had.host, had.port) != (t.user, t.host, t.port) { out.append("Before: \(had.user)@\(had.host)" + (had.port == 22 ? "" : ":\(had.port)")) }
    }
    if let o = old?.entries.first(where: { $0.name == e.name }) {
        let names = Set(o.env.keys).union(e.env.keys).filter { o.env[$0] != e.env[$0] }.sorted()
        out += names.map { n in o.env[n].map { "Before: \(n)=\($0)" } ?? "\(n) is new" }
    }
    return out
}

/// An approved project: its command, and starting it in the folder.
private func useProject(_ d: Dialog, _ r: Reading) {
    let p = r.file
    let shell = ((ProcessInfo.processInfo.environment["SHELL"] ?? "") as NSString).lastPathComponent
    let known = ShellHook.shells.contains(shell) ? shell : "bash"
    let hook = vbox(8, para("Your shell needs this line in \(ShellHook.file(known)), if it isn't there yet. Tunnels never changes that file.", "dim s"), codeLine(ShellHook.line(known)))
    let on = r.approvals.startsInFolder(p.directory, text: p.text)
    visible(hook, on)
    d.add(vbox(6, text("Start them, run your command, and pause them after", "sb s"), codeLine("tunnels run -- \(r.command)")),
          card([line("Start them when you enter the folder", "In a terminal. They pause 30 seconds after you leave it.", toggle(on, "Start them when you enter the folder") { v in
              var a = ProjectApprovals.load()
              guard a.setStartsInFolder(v, p.directory, text: p.text) else { d.close(); return openProject(p.directory) }
              do { try a.save() } catch { return MainWindow.shared.toast("Couldn't save that: \(error.localizedDescription)") }
              visible(hook, v)
          })]), hook)
}
