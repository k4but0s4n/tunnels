import AppKit
import SwiftUI
import TunnelsCore
@MainActor enum Shots {
    static let on = ProcessInfo.processInfo.environment["SHOTS"]
    static func start() {
        guard let dir = on else { return }
        Task { @MainActor in
            @MainActor func wait(_ s: Double) async { try? await Task.sleep(nanoseconds: UInt64(s * 1e9)) }
            let m = SASEModel.shared
            @MainActor func shoot(_ name: String) async {
                await wait(1.2)
                for (i, w) in NSApp.windows.enumerated() where w.isVisible && w.frame.width > 200 && w.frame.height > 150 {
                    guard let v = w.contentView?.superview ?? w.contentView, let r = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { continue }
                    v.cacheDisplay(in: v.bounds, to: r)
                    try? r.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "\(dir)/\(name)-\(i).png"))
                }
            }
            @MainActor func load(_ n: Int) { m.demo(SASEDemo.book(n)) }
            // A window of its own: nothing else of Tunnels is started.
            let win = NSWindow(contentRect: NSRect(x: 40, y: 40, width: 1060, height: 800), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
            win.title = "Tunnels pictures"
            let host = NSHostingView(rootView: SASEPage().environmentObject(AppModel.shared).background(Tint.window))
            host.sizingOptions = []
            win.contentView = host
            win.setContentSize(NSSize(width: 1060, height: 800))
            win.orderBack(nil)
            for _ in 0..<10 {
                for w in NSApp.windows where w !== win && w.isVisible { w.orderOut(nil) }
                await wait(0.2)
            }
            load(1); await shoot("01-one")
            var two = SASEDemo.book(5); for i in two.tenants.indices { two.tenants[i].organization = nil }
            m.demo(two); await shoot("02-asks")
            load(5); await shoot("02-networks")
            let t = m.look.spots[0].network.tunnels[0].id
            m.opened = [t]; await shoot("03-open"); m.opened = []
            m.spot = m.look.spots[1].id; await shoot("04-overlap")
            m.typed = "10.61.4.7"; await shoot("05-find"); m.typed = ""
            m.showsPlan = true; await shoot("06-plan"); m.showsPlan = false
            m.choose(m.tenants[4].id); await shoot("07-readonly")
            m.half = .settings; await shoot("08-settings"); m.half = .networks; m.choose(nil)
            m.sheet = .group(m.tenants[3].id); await shoot("09-group"); m.sheet = nil; await wait(1)
            m.sheet = .group(m.tenants[0].id); await shoot("10-group-change"); m.sheet = nil; await wait(1)
            NotificationCenter.default.post(name: .init("shot-pick"), object: nil); await shoot("11-picker")
            NotificationCenter.default.post(name: .init("shot-pick"), object: nil); await wait(1)
            m.onlyTroubled = true; await shoot("12-problems"); m.onlyTroubled = false
            NSApp.appearance = NSAppearance(named: .darkAqua)
            await shoot("13-dark"); m.showsPlan = true; await shoot("14-dark-plan"); m.showsPlan = false
            NSApp.appearance = NSAppearance(named: .aqua)
            win.setContentSize(NSSize(width: 840, height: 620))
            m.opened = [t]; await shoot("15-small"); m.opened = []
            load(1)
            for (k, a) in ["belongs", "manage", "last"].enumerated() {
                TenantSheet.shot = a
                m.sheet = .add; await shoot("2\(k)-ask-\(a)"); m.sheet = nil; await wait(1)
            }
            exit(0)
        }
    }
}
