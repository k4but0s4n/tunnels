import CTunnelsGTK
import Foundation
import TunnelsCore

// MARK: Open in VS Code or Cursor

/// What to run to open `folder`: the editor's command, or, without one, its
/// entry in the desktop's menu.
private func start(_ e: RemoteEditor, alias: String, folder: String) -> (program: String, arguments: [String])? {
    if let c = command(e) { return e.arguments(alias: alias, folder: folder).map { (c, $0) } }
    guard let entry = entry(e), let url = e.url(alias: alias, folder: folder), let gio = ["/usr/bin/gio", "/usr/local/bin/gio"].first(where: FileManager.default.isExecutableFile) else { return nil }
    return (gio, ["launch", entry, url.absoluteString])
}
private func command(_ e: RemoteEditor) -> String? {
    e.installed(path: ProcessInfo.processInfo.environment["PATH"] ?? "", home: NSHomeDirectory())
}
private func entry(_ e: RemoteEditor) -> String? {
    let env = ProcessInfo.processInfo.environment, home = NSHomeDirectory()
    let own = env["XDG_DATA_HOME"].flatMap { $0.isEmpty ? nil : $0 } ?? home + "/.local/share"
    let shared = env["XDG_DATA_DIRS"].flatMap { $0.isEmpty ? nil : $0 } ?? "/usr/local/share:/usr/share"
    return e.desktopEntry(data: [own] + shared.split(separator: ":").map(String.init) + [home + "/.local/share/flatpak/exports/share", "/var/lib/flatpak/exports/share"])
}
private var editors: [RemoteEditor] { RemoteEditor.allCases.filter { command($0) != nil || entry($0) != nil } }

/// "Open in VS Code…", for the editors on this computer. `folder` is on the
/// server; nil: where the host's session is.
func editorItems(_ h: HostList.Host, folder: String? = nil, enabled: Bool = true) -> [MenuItem] {
    editors.map { e in
        .item("Open in \(e.title)…", enabled: enabled) {
            if let folder { openFolder(h, folder, in: e) } else { openSessionFolder(h, in: e) }
        }
    }
}

/// The folder a session on the host is in, or its home folder, found over a
/// connection that is open already. It never logs in for this.
private func openSessionFolder(_ h: HostList.Host, in e: RemoteEditor) {
    let open = Sessions.shared.all.filter { $0.host.id == h.id && $0.phase == .connected && $0.remoteFiles != nil }
    guard let s = open.first(where: { $0.id == Sessions.shared.current?.id }) ?? open.first, let files = s.remoteFiles else {
        return MainWindow.shared.toast("Open a session on \(h.name) first, so Tunnels knows its folders")
    }
    let said = s.says.folder ?? "~"
    if said.hasPrefix("/") { return openFolder(h, said, in: e) }
    background({ try? files.home().get() }) { home in
        guard let home, home.hasPrefix("/") else { return MainWindow.shared.toast("Couldn't find the folder on \(h.name)") }
        // What the shell shows may be shortened: then, the home folder.
        let whole = said.hasPrefix("~/") && !said.contains("…") && !said.contains("...")
        openFolder(h, whole ? RemoteFiles.join(home, String(said.dropFirst(2))) : home, shown: whole ? said : "~", in: e)
    }
}

private func check(_ h: HostList.Host) -> RemoteEditor.Check {
    RemoteEditor.check(h.server, name: h.name, password: h.saved?.auth == .password, config: SSHConfig.load())
}

/// "Don't ask again" is for this host at this address: one that was edited
/// to go somewhere else asks again.
private func trusted(_ h: HostList.Host, _ e: RemoteEditor) -> String {
    let hops = h.server.jumpChain.map { "\($0.user)@\($0.host):\($0.port)" }.joined(separator: ",")
    return "\(e.rawValue) \(h.id) \(h.server.user)@\(h.server.host):\(h.server.port) \(hops)"
}

private func openFolder(_ h: HostList.Host, _ folder: String, shown: String? = nil, in e: RemoteEditor) {
    let password = h.saved?.auth == .password
    switch check(h) {
    case .ready(let alias, let address):
        guard e.arguments(alias: alias, folder: folder) != nil else {
            return MainWindow.shared.toast("\(e.title) can't be given that folder's name")
        }
        if WindowSettings.shared.editorTrusted.contains(trusted(h, e)) { launch(e, h, folder) }
        else { ask(e, h, folder, shown: shown ?? folder, alias: alias, address: address) }
    case .unclear:
        MainWindow.shared.toast(Wording.editorUnclear(e))
    case .missing(_, let lines, let elsewhere):
        let w = Wording.editorMissing(e, host: h.name, elsewhere: elsewhere, lines: lines != nil, password: password)
        showLines(w.title, w.body, lines ?? [])
    case .manyKeys(let alias, let add):
        let w = Wording.editorManyKeys(e, alias: alias, lines: !add.isEmpty)
        showLines(w.title, w.body, add)
    }
}

private func ask(_ e: RemoteEditor, _ h: HostList.Host, _ folder: String, shown: String, alias: String, address: String?) {
    let d = Dialog(Wording.editorAsk(e, folder: shown, host: h.name), width: 480)
    let trust = Wording.editorTrust(e, host: h.name), logins = Wording.editorLogins(e, alias: alias, address: address, postQuantum: EncryptionRules.load().requires(h.server))
    func point(_ g: Glyph, _ title: String, _ body: String) -> W {
        hbox(12, badge(g, "acc"), wide(vbox(2, para(title, "sb"), para(body, "dim s"))))
    }
    var remember = false
    let name = SafeText.line(h.name, limit: 60)
    d.add(point(.shield, trust.title, trust.body), point(.key, logins.title, logins.body),
          hbox(10, wide(text("Don't ask again for \(name)")), toggle(false, "Don't ask again for \(name)") { remember = $0 }))
    // No key opens it: a stray Return must not.
    let go = button("Open in \(e.title)", nil, .primary) {
        d.close()
        let key = trusted(h, e)
        if remember, !WindowSettings.shared.editorTrusted.contains(key) { WindowSettings.shared.editorTrusted.append(key) }
        launch(e, h, folder)
    }
    let other = editors.first { $0 != e }.map { o in
        button("Use \(o.title) instead", nil, .flat) { d.close(); openFolder(h, folder, shown: shown, in: o) }
    }
    d.foot(other, button("Cancel") { d.close() }, go)
    d.open()
}

/// Why it can't be opened yet, and the lines to add, to copy.
private func showLines(_ title: String, _ body: String, _ lines: [String]) {
    let d = Dialog(title, width: 520)
    d.add(para(body, "dim"))
    let all = lines.joined(separator: "\n")
    if !lines.isEmpty { d.add(css("card row", para(all, "mono s", selectable: true))) }
    d.foot(button("Close") { d.close() }, lines.isEmpty ? nil : button("Copy the lines", .copy, .primary) { d.close(); copy(all, toast: "Copied") })
    d.open()
}

/// Asks the file again: it may have changed while the question was open.
private func launch(_ e: RemoteEditor, _ h: HostList.Host, _ folder: String) {
    guard case .ready(let alias, _) = check(h), let run = start(e, alias: alias, folder: folder) else {
        return MainWindow.shared.toast("Couldn't open it in \(e.title)")
    }
    let p = Process()
    p.executableURL = URL(fileURLWithPath: run.program)
    p.arguments = run.arguments
    p.standardInput = FileHandle.nullDevice
    p.standardOutput = FileHandle.nullDevice
    p.standardError = FileHandle.nullDevice
    do { try p.run() } catch { MainWindow.shared.toast("Couldn't start \(e.title)") }
}
