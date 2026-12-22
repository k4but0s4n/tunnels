// TEMPORARY, for comparing 3.0 with the mockups. Removed before the pull request.
import AppKit
import SwiftUI
import TunnelsCore

/// With TUNNELS_SHOTS=<folder>: shows made-up data, connects to nothing,
/// saves a picture of each page and quits.
@MainActor
enum DemoShots {
    static let folder = ProcessInfo.processInfo.environment["TUNNELS_SHOTS"]
    static var on: Bool { folder != nil }

    // MARK: A run with a real (local, throwaway) ssh server

    /// With TUNNELS_LIVE="port user keyfile": starts normally, then uses the
    /// app through its own models and says what worked.
    static func live() {
        guard let v = ProcessInfo.processInfo.environment["TUNNELS_LIVE"]?.split(separator: " ").map(String.init), v.count == 3 else { return }
        Task { @MainActor in
            let app = AppModel.shared, nav = MainNav.shared, term = TerminalModel.shared
            func check(_ what: String, _ ok: Bool) { print(ok ? "PASS" : "FAIL", what) }
            func until(_ s: Double, _ done: () -> Bool) async -> Bool {
                for _ in 0..<Int(s * 10) { if done() { return true }; await wait(0.1) }
                return done()
            }
            func main() -> NSWindow? { NSApp.windows.first { $0.identifier?.rawValue.hasPrefix("main") == true && $0.isVisible } }
            check("the window opens with the app", await until(5) { main() != nil })
            check("Dock icon while a window is open", await until(2) { NSApp.activationPolicy() == .regular })
            let t = Tunnel(name: "Live", host: "127.0.0.1", port: Int(v[0])!, user: v[1], keyPath: v[2],
                           forwards: [Forward(kind: .local, listenPort: 18099, targetPort: Int(v[0])!)])
            app.save(t)
            check("tunnel comes up", await until(15) { app.state(t.id).isUp })
            check("up line", app.upLine == "1 of 1 up")
            app.show(.terminal(t.id))
            check("session connects", await until(15) { term.current?.phase == .connected })
            check("on the session page", nav.place == .session)
            guard let tab = term.current else { print("no session"); NSApp.terminate(nil); return }
            check("no new login: \(tab.note ?? "-")", tab.note?.contains("reused") == true)
            @MainActor func text(_ i: Int) -> String { String(decoding: tab.panes[i].getTerminal().getBufferAsData(), as: UTF8.self) }
            await wait(1); tab.panes[0].send(txt: "echo one-$((40+2))\n")
            check("typing works", await until(5) { text(0).contains("one-42") })
            nav.go(.tunnels); await wait(1); nav.go(.keys); await wait(0.5); nav.go(.session); await wait(0.5)
            check("still connected after other pages", tab.phase == .connected && text(0).contains("one-42"))
            term.setSplit(tab, true); await wait(2.5)
            check("split opens", tab.panes.count == 2)
            tab.panes.last?.send(txt: "echo two-$((40+3))\n")
            check("split works", await until(5) { tab.panes.count == 2 && text(1).contains("two-43") })
            if let w = main() { await shot(w, "live-split") }
            term.setSplit(tab, false); await wait(0.5)
            check("closing the split keeps the session", tab.panes.count == 1 && tab.phase == .connected)
            term.moveToOwnWindow(tab); await wait(1)
            if let w = NSApp.windows.first(where: { $0.title == tab.title && $0.isVisible }) { await shot(w, "live-own-window"); w.performClose(nil) } else { check("own window", false) }
            await wait(0.5)
            check("closing its window brings it back", !tab.ownWindow && tab.phase == .connected)
            app.show(.terminalFiles(t.id)); await wait(3)
            check("Files page has files", nav.place == .files && term.filesFor != nil && !(term.files(tab)?.items.isEmpty ?? true))
            if let w = main() { await shot(w, "live-files") }
            // The first run also opens Welcome, and any open window keeps the Dock icon.
            for w in NSApp.windows where w.identifier?.rawValue.hasPrefix("onboarding") == true { w.close() }
            main()?.performClose(nil); await wait(1)
            check("window closed", main() == nil)
            check("no Dock icon now", NSApp.activationPolicy() == .accessory)
            check("tunnel and session still run", app.state(t.id).isUp && tab.phase == .connected)
            _ = NSApp.delegate?.applicationShouldHandleReopen?(NSApp, hasVisibleWindows: false); await wait(1)
            check("opening Tunnels again opens the window", main() != nil)
            PanelOpener.toggle(); await wait(1.2)
            let menu = NSApp.windows.first { $0.isVisible && $0.className.contains("MenuBarExtra") && $0.frame.width > 300 }
            check("the menu opens", menu != nil)
            if let menu { await shot(menu, "live-menu") }
            PanelOpener.toggle(); await wait(0.6)
            Presence.shared.menuIcon = false; await wait(1)
            check("icon off: Dock icon stays", NSApp.activationPolicy() == .regular)
            PanelOpener.toggle(); await wait(0.6)
            check("icon off: shortcut shows the window", main() != nil)
            Presence.shared.menuIcon = true; await wait(1)
            check("icon back", PanelOpener.statusButton() != nil)
            Presence.shared.dock = .never; await wait(0.5)
            check("Dock never", NSApp.activationPolicy() == .accessory && main() != nil)
            Presence.shared.dock = .whileOpen
            app.show(.quickConnect); await wait(0.6); check("⌘K opens", nav.finding); nav.finding = false
            app.pause(t.id); check("pause", await until(3) { app.state(t.id) == .paused })
            app.remove(t.id); check("remove, then undo", app.justRemoved != nil); app.restore(t.id, asItWas: true)
            for tab in term.tabs { term.close(tab) }
            check("closing the last session leaves its page", nav.place != .session)
            print("live run done")
            NSApp.terminate(nil)
        }
    }

    static func run() {
        Task { @MainActor in
            fill()
            for dark in [false, true] {
                NSApp.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                await pages(dark ? "dark" : "light")
            }
            NSApp.terminate(nil)
        }
    }

    private static func wait(_ s: Double) async { try? await Task.sleep(nanoseconds: UInt64(s * 1e9)) }

    private static func pages(_ look: String) async {
        let model = AppModel.shared, nav = MainNav.shared, term = TerminalModel.shared
        while model.openWindow == nil { await wait(0.2) }
        model.show(.main(.tunnels))
        await wait(1.5)
        guard let w = NSApp.windows.first(where: { $0.identifier?.rawValue.hasPrefix("main") == true }) else { print("no main window"); return }
        w.setContentSize(NSSize(width: 1280, height: 800))
        NSApp.activate(ignoringOtherApps: true); w.makeKeyAndOrderFront(nil)
        await wait(0.6)
        await shot(w, "\(look)-01-tunnels")
        let metrics = model.tunnels.first { $0.name == "Metrics" }!
        nav.tunnel = metrics.id
        fail(metrics.id, true)
        await wait(0.5); await shot(w, "\(look)-02-tunnels-failed")
        await menu("\(look)-31-menu-attention", open: nil)
        fail(metrics.id, false)
        nav.tunnel = model.tunnels.first?.id
        await menu("\(look)-30-menu", open: model.tunnels.first?.id)
        nav.go(.session); await wait(1.2)
        paint(term.tabs[0])
        await wait(0.6); await shot(w, "\(look)-03-terminal")
        nav.go(.terminal); await wait(0.8); await shot(w, "\(look)-04-terminal-start")
        HostsModel.shared.newHost(from: QuickHost(user: "deploy", host: "", port: 22)); await wait(0.8); await shot(w, "\(look)-05-new-host"); HostsModel.shared.cancel()
        for (n, p) in [("06-shares", MainNav.Place.shares), ("07-files", .files), ("08-keys", .keys), ("09-snippets", .snippets), ("10-servers", .servers)] {
            nav.go(p); await wait(0.8); await shot(w, "\(look)-\(n)")
        }
        nav.go(.tunnels); nav.finding = true; await wait(0.8)
        await shot(w, "\(look)-11-find-empty")
        (w.firstResponder as? NSTextView)?.insertText("met", replacementRange: NSRange(location: NSNotFound, length: 0))
        await wait(0.8); await shot(w, "\(look)-12-find-met")
        nav.finding = false
        for (i, p) in SettingsPage.allCases.enumerated() {
            nav.go(.settings(p)); await wait(0.7); await shot(w, "\(look)-\(13 + i)-settings-\(p.rawValue)")
        }
        nav.leaveSettings()
        w.setContentSize(NSSize(width: 1060, height: 620)); nav.go(.session); await wait(1)
        await shot(w, "\(look)-24-terminal-small")
        nav.go(.tunnels); await wait(0.6); await shot(w, "\(look)-25-tunnels-small")
        if look == "light" {
            for (n, d) in [("40-editor", AppModel.Destination.editor(EditorTarget(id: model.tunnels[0].id))), ("41-log", .log(model.tunnels[0].id)),
                           ("42-relay-share", .relayShare), ("43-onboarding", .onboarding)] {
                model.show(d); await wait(1.5)
                if let x = NSApp.windows.first(where: { $0.isVisible && $0.identifier?.rawValue.hasPrefix(d.windowID) == true }) {
                    await shot(x, "\(look)-\(n)"); x.close()
                } else { print("no window for \(n)") }
            }
        }
        print("policy \(NSApp.activationPolicy().rawValue), main menu: \(NSApp.mainMenu?.items.map(\.title) ?? [])")
        for m in NSApp.mainMenu?.items ?? [] { print(m.title, m.submenu?.items.map { $0.title + ($0.keyEquivalent.isEmpty ? "" : " [\($0.keyEquivalent)]") } ?? []) }
    }

    private static func menu(_ name: String, open: UUID?) async {
        let v = NSHostingView(rootView: PanelView(opened: open).environmentObject(AppModel.shared))
        let w = NSWindow(contentRect: NSRect(x: 100, y: 200, width: 384, height: 600), styleMask: [.borderless], backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false
        w.contentView = v
        w.orderFront(nil)
        await wait(1)
        await shot(w, name)
        w.orderOut(nil)
    }

    private static func shot(_ w: NSWindow, _ name: String) async {
        // The app may take pictures of its own windows without a permission.
        typealias Take = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
        if let folder, let f = dlsym(dlopen(nil, RTLD_NOW), "CGWindowListCreateImage") {
            let take = unsafeBitCast(f, to: Take.self)
            // Only that window (8), without its shadow (1), at full size (8).
            if let img = take(.null, 8, UInt32(w.windowNumber), 1 | 8)?.takeRetainedValue(), img.width > 100 {
                try? NSBitmapImageRep(cgImage: img).representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: folder + "/\(name).png"))
                print("saved (window)", name, img.width, img.height)
                return
            }
        }
        guard let folder, let v = w.contentView?.superview ?? w.contentView else { return }
        v.layoutSubtreeIfNeeded()
        guard let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return }
        v.cacheDisplay(in: v.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: folder + "/\(name).png"))
        print("saved", name, rep.pixelsWide, rep.pixelsHigh)
    }

    private static func fail(_ id: UUID, _ on: Bool) {
        AppModel.shared.demo(state: on ? .failed(message: Wording.refusedStop)
                             : .waiting(until: Date().addingTimeInterval(400), reason: .retry), for: id)
    }

    // MARK: Made-up data

    private static func fill() {
        // Never the servers really running on this Mac.
        LocalServer.scan = { [LocalServer(port: 3000, pid: 4242, program: "node")] }
        let now = Date(), h = 3600.0
        let key = NSHomeDirectory() + "/.ssh/id_ed25519"
        func t(_ name: String, _ host: String, _ user: String, _ local: Int, _ remote: Int, _ group: String, service: String? = nil, jump: Bool = false) -> Tunnel {
            Tunnel(name: name, host: host, user: user, keyPath: key,
                   forwards: [Forward(kind: .local, listenPort: local, targetPort: remote, web: service == nil ? .http : nil, service: service)],
                   jump: jump ? JumpHost(host: "bastion.example.com", user: "ops", keyPath: key) : nil, group: group)
        }
        let pg = t("Postgres staging", "db-staging.example.com", "deploy", 5432, 5432, "Work", service: "postgres", jump: true)
        let web = t("Web preview", "web-1.example.com", "deploy", 3000, 3000, "Work")
        let met = t("Metrics", "metrics-1.example.com", "ops", 9090, 9090, "Work")
        let red = t("Redis", "cache-1.example.com", "deploy", 6379, 6379, "Work", service: "redis")
        let ha = t("Home Assistant", "homelab.lan", "sam", 8123, 8123, "Home lab")
        let med = t("Media server", "homelab.lan", "sam", 8096, 8096, "Home lab")
        let share = Tunnel(name: "Share :3000", host: "web-1.example.com", user: "deploy", keyPath: key,
                           forwards: [Forward(kind: .remote, listenPort: 8080, targetPort: 3000, publicURL: "https://demo.example.com")],
                           stopsAt: now.addingTimeInterval(50 * 60))
        let up: [(Tunnel, Double)] = [(pg, 15), (web, 2), (red, 15), (ha, 144), (med, 144), (share, 0.2)]
        var info: [UUID: RuntimeInfo] = [:]
        for (x, hours) in up { info[x.id] = RuntimeInfo(state: .up(since: now.addingTimeInterval(-hours * h)), lastProblem: nil, log: [], events: [], pid: nil) }
        info[met.id] = RuntimeInfo(state: .waiting(until: now.addingTimeInterval(400), reason: .retry), lastProblem: nil, log: [], events: [], pid: nil)
        AppModel.shared.demo([pg, web, met, red, ha, med, share], info)
        MainNav.shared.tunnel = pg.id
        if !AppModel.shared.isCollapsed("menu Home lab") { AppModel.shared.toggleCollapsed("menu Home lab") }
        let hist = AppModel.shared.history
        hist.record(pg.id, .up(since: now), at: now.addingTimeInterval(-24 * h))
        hist.record(pg.id, .connecting, at: now.addingTimeInterval(-17 * h))
        hist.record(pg.id, .up(since: now), at: now.addingTimeInterval(-15.5 * h))

        let model = TerminalModel.shared
        model.snippets = [Snippet(name: "Disk space", command: "df -h /"), Snippet(name: "Restart app", command: "sudo systemctl restart app", asksFirst: true)]
        let hosts = model.hostList().all
        for (n, days) in [("Postgres staging", 3.0), ("Metrics", 1.0), ("Home Assistant", 0.2), ("Web preview", 0.0)] {
            if let x = hosts.first(where: { $0.name == n }) { TerminalRecents().add(x.id, at: now.addingTimeInterval(-days * 24 * h)) }
        }
        func tab(_ name: String, _ says: [String], split: Bool = false) {
            guard let x = hosts.first(where: { $0.name == name }) else { print("no host", name, hosts.map(\.name)); return }
            let tab = TerminalTab(host: x)
            let v = TunnelsTerminalView(frame: NSRect(x: 0, y: 0, width: 990, height: 600))
            model.style(v)
            tab.panes = [v]
            tab.phase = .connected
            tab.note = "reused Web preview's connection"
            for s in says { tab.says.title(s) }
            model.tabs.append(tab)
        }
        tab("Web preview", ["deploy@web-1: ~/app", "npm run dev"])
        tab("Home Assistant", ["sam@homelab: ~"])
        tab("Postgres staging", ["deploy@db-staging: ~", "psql"])
        model.tabs.first?.offers = [3000]
        model.selected = model.tabs.first?.id
        AppModel.shared.demo(AppModel.shared.tunnels, info)
    }

    private static func paint(_ tab: TerminalTab) {
        let e = "\u{1b}["
        func p(_ d: String, _ c: String) -> String { "\(e)1;32mdeploy@web-1 \(e)1;34m\(d) \(e)0;90m$ \(e)0m\(c)\r\n" }
        tab.panes[0].feed(text: "\(e)2J\(e)H" + p("~/app", "git pull") + "\(e)90mAlready up to date.\(e)0m\r\n" + p("~/app", "npm run dev")
            + "\r\n  \(e)1;32mready\(e)0m in 412 ms\r\n  \(e)90mLocal\(e)0m   \(e)34mhttp://localhost:3000\(e)0m\r\n  \(e)90mNetwork use --host to expose\(e)0m\r\n\r\n"
            + "  \(e)90m10:42:31\(e)0m GET /api/orders \(e)1;32m200\(e)0m \(e)90m18 ms\(e)0m\r\n  \(e)90m10:42:33\(e)0m GET /api/orders/8841 \(e)1;33m404\(e)0m \(e)90m6 ms\(e)0m\r\n")
    }
}
