import Foundation
import TunnelsCore

/// `tunnels tray`: the menu in the GNOME, KDE, Xfce or Cinnamon top bar.
/// It shows what `tunnels list` shows and sends the same requests; it
/// holds no tunnels itself (tunnelsd does), so quitting it stops nothing.
func runTray(_ args: [String]) -> Never {
    #if os(macOS)
    fail("On a Mac, Tunnels has its own menu bar icon.")
    #else
    let bus: DBusConnection
    do { bus = try DBusConnection.session() } catch { fail("\(error)") }
    let work = DispatchQueue(label: "tray")
    let tray = TrayIcon(bus: bus) { action in work.async { trayAction(action) } }
    tray.update(TrayMenu.make(ask(ControlRequest(command: "list"))?.tunnels, window: LinuxWindow.program != nil))
    do {
        try tray.start()
    } catch {
        fail("""
        No tray to show the icon in. KDE, Xfce and Cinnamon have one; on GNOME, \
        install the "AppIndicator and KStatusNotifierItem Support" extension \
        (Ubuntu has it already). (\(error))
        """)
    }
    bus.onClose = { exit(0) }
    signal(SIGTERM) { _ in exit(0) }
    signal(SIGINT) { _ in exit(0) }
    if !args.contains("--quiet") { print("Tunnels is in the tray. Ctrl-C or Quit in its menu closes it; your tunnels keep running.") }
    while true {
        tray.update(TrayMenu.make(ask(ControlRequest(command: "list"))?.tunnels, window: LinuxWindow.program != nil))
        Thread.sleep(forTimeInterval: 2)
    }
    #endif
}

private func trayAction(_ a: TrayMenu.Action) {
    switch a {
    case .pause(let id): _ = ask(ControlRequest(command: "pause", name: id.uuidString))
    case .resume(let id): _ = ask(ControlRequest(command: "resume", name: id.uuidString))
    case .reconnect(let id): _ = ask(ControlRequest(command: "reconnect", name: id.uuidString))
    case .pauseAll: _ = ask(ControlRequest(command: "pause-all"))
    case .resumeAll: _ = ask(ControlRequest(command: "resume-all"))
    case .openURL(let u):
        if let opener = Spawn.which("xdg-open") { detach(opener, [u]) }
    case .shell(let id): inTerminal(selfPath() + " ssh " + id.uuidString + " || { printf 'Press Enter to close.'; read _; }")
    case .openUI(let id):
        #if os(Linux)
        if LinuxWindow.open(id?.uuidString) { return }
        #endif
        inTerminal(selfPath() + " ui" + (id.map { " --select " + $0.uuidString } ?? ""))
    case .share:
        let me = selfPath()
        inTerminal("""
        printf 'Share which port on this computer? '; read p; \
        [ -n "$p" ] && \(me) share --relay "$p"; \
        printf 'Press Enter to close.'; read _
        """)
    case .startService:
        if let s = Spawn.which("systemctl") { _ = Spawn.run(s, ["--user", "start", "tunnels"]) }
    case .quit: exit(0)
    }
}

private func selfPath() -> String {
    let p = CommandLine.arguments[0]
    if p.contains("/") { return shellQuote(URL(fileURLWithPath: p).standardizedFileURL.path) }
    return Spawn.which(p).map(shellQuote) ?? "tunnels"
}

private func shellQuote(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }

/// Runs a shell command in the person's terminal: $TERMINAL, the desktop's
/// own, or the first common one found.
private func inTerminal(_ command: String) {
    let env = ProcessInfo.processInfo.environment
    var tries: [(String, [String])] = []
    if let t = env["TERMINAL"], !t.isEmpty { tries.append((t, ["-e"])) }
    tries += [("x-terminal-emulator", ["-e"]), ("gnome-terminal", ["--"]), ("kgx", ["--"]), ("ptyxis", ["--"]),
              ("konsole", ["-e"]), ("xfce4-terminal", ["-x"]), ("alacritty", ["-e"]), ("kitty", []),
              ("foot", []), ("wezterm", ["start", "--"]), ("xterm", ["-e"])]
    for (name, prefix) in tries {
        guard let path = Spawn.which(name) else { continue }
        detach(path, prefix + ["sh", "-c", command])
        return
    }
}

/// Starts a program without waiting for it (it outlives the tray).
private func detach(_ path: String, _ args: [String]) {
    let line = ([path] + args).map(shellQuote).joined(separator: " ")
    _ = Spawn.run("/bin/sh", ["-c", "setsid " + line + " >/dev/null 2>&1 < /dev/null &"])
}
