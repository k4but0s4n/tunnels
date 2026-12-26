import CTunnelsGTK
import Foundation
import TunnelsCore

// ssh asks for a terminal host's password by running this program with the
// question. It answers from the desktop's keyring, and only that question.
if let account = ProcessInfo.processInfo.environment[SSHCommandBuilder.askpassAccountVariable] {
    Askpass.answer(account: account, prompt: CommandLine.arguments.dropFirst().first ?? "")
}

let arguments = Array(CommandLine.arguments.dropFirst())
if arguments.contains("--version") { print("Tunnels \(TunnelsVersion.string)"); exit(0) }
if arguments.contains("--help") || arguments.contains("-h") {
    print("""
    tunnels-app            opens the window
    tunnels-app NAME       opens the window on that tunnel
    tunnels-app --settings opens Settings
    tunnels-app --find     opens Connect or find
    tunnels-app --quick-share
    """)
    exit(0)
}

signal(SIGPIPE, SIG_IGN)
gtk_window_set_default_icon_name("io.github.k4but0s4n.Tunnels")
g_set_prgname("io.github.k4but0s4n.Tunnels")
g_set_application_name("Tunnels")

let gtkApp = UnsafeMutableRawPointer(adw_application_new("io.github.k4but0s4n.Tunnels", GApplicationFlags(rawValue: G_APPLICATION_HANDLES_COMMAND_LINE.rawValue | G_APPLICATION_HANDLES_OPEN.rawValue))!)
let theApp = gtkApp.assumingMemoryBound(to: GApplication.self)

/// A second start only shows the window that is there, at what was asked.
let commandLine: @convention(c) (gpointer?, UnsafeMutablePointer<GApplicationCommandLine>?, gpointer?) -> gint = { _, cl, _ in
    var n: gint = 0
    let v = g_application_command_line_get_arguments(cl, &n)
    var words: [String] = []
    for i in 0..<Int(n) { if let s = v?[i] { words.append(String(cString: s)) } }
    g_strfreev(v)
    openApp(words.dropFirst().first)
    return 0
}
g_signal_connect_data(gtkApp, "command-line", unsafeBitCast(commandLine, to: GCallback.self), nil, nil, GConnectFlags(rawValue: 0))

/// A `tunnels://` link reaches a running window over D-Bus, as files would.
let openLinks: @convention(c) (gpointer?, UnsafeMutablePointer<OpaquePointer?>?, gint, UnsafePointer<CChar>?, gpointer?) -> Void = { _, files, n, _, _ in
    guard let files else { return }
    for i in 0..<Int(n) {
        guard let file = files[i], let uri = g_file_get_uri(file) else { continue }
        openApp(String(cString: uri))
        g_free(uri)
    }
}
g_signal_connect_data(gtkApp, "open", unsafeBitCast(openLinks, to: GCallback.self), nil, nil, GConnectFlags(rawValue: 0))

/// The desktop opens it over D-Bus, as `gtk-launch` and a notification do.
let activate: @convention(c) (gpointer?, gpointer?) -> Void = { _, _ in openApp(nil) }
g_signal_connect_data(gtkApp, "activate", unsafeBitCast(activate, to: GCallback.self), nil, nil, GConnectFlags(rawValue: 0))

let showAction: @convention(c) (gpointer?, OpaquePointer?, gpointer?) -> Void = { _, v, _ in openApp(tg_variant_string(v).map { String(cString: $0) }) }
tg_action(theApp, "show", 1, unsafeBitCast(showAction, to: GCallback.self))

func openApp(_ what: String?) {
    let w = MainWindow.shared
    if w.window == nil {
        Style.shared.start()
        Service.shared.start()
        w.build(gtkApp.assumingMemoryBound(to: GtkApplication.self))
    } else { w.present() }
    guard let what, !what.isEmpty else { return }
    if what.lowercased().hasPrefix("tunnels:") { return follow(what) }
    if what == "--settings" { return w.show(.settings(.general)) }
    if what.hasPrefix("session:"), let id = UUID(uuidString: String(what.dropFirst(8))) { return Sessions.shared.reveal(id) }
    // For a shortcut: what the desktop runs when its keys are pressed.
    if what == "--find" || what == "--quick-share" {
        func open(_ tries: Int) {
            // Right after a start, the service's list isn't here yet.
            if !Service.shared.running, tries > 0 { return after(0.3) { open(tries - 1) } }
            guard w.dialogs.isEmpty else { return }
            if what == "--find" { Finder.open() } else { quickShare() }
        }
        return open(6)
    }
    if what == "connect:show" { return w.show(.connect) }
    if what == "connect:asks" {
        w.show(.connect)
        return Receive.shared.answer()
    }
    // The notification's "Unlock key".
    if what.hasPrefix("unlock:") {
        let id = String(what.dropFirst(7))
        func ask(_ tries: Int) {
            let s = Service.shared
            guard let summary = s.list.first(where: { $0.id.uuidString == id }), let t = s.tunnels.first(where: { $0.id == summary.id }) else {
                if tries > 0 { after(0.3) { ask(tries - 1) } }
                return
            }
            showTunnel(t.id)
            // Unlocked since, or stopped for something else: nothing to ask.
            if let path = Wording.lockedKey(of: t, said: summary.problem ?? ""), w.dialogs.isEmpty { unlockThenReconnect(path, t.id) }
        }
        return ask(6)
    }
    if what.hasPrefix("agent:") {
        func ask(_ tries: Int) {
            if Agents.shared.state.waiting.isEmpty, tries > 0 { after(0.3) { ask(tries - 1) } } else { Agents.shared.open(String(what.dropFirst(6))) }
        }
        return ask(6)
    }
    func find(_ tries: Int) {
        let s = Service.shared
        if let t = s.list.first(where: { $0.id.uuidString == what || $0.name.lowercased() == what.lowercased() }) {
            showTunnel(t.id)
        } else if tries > 0 { after(0.3) { find(tries - 1) } } else { w.toast("No tunnel is called “\(what)”.") }
    }
    find(6)
}

exit(g_application_run(theApp, CommandLine.argc, CommandLine.unsafeArgv))
