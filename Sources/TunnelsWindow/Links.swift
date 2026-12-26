import CTunnelsGTK
import Foundation
import TunnelsCore

/// What a `tunnels://` link does in the window.
func follow(_ text: String, _ tries: Int = 6) {
    let w = MainWindow.shared, s = Service.shared
    // Right after a start, the service's list isn't here yet.
    if !s.running, tries > 0 { return after(0.3) { follow(text, tries - 1) } }
    guard let link = AppLink(text) else { return w.toast("Tunnels doesn't know that link") }
    let name = link.name
    func tunnel(_ then: (TunnelSummary) -> Void) {
        guard let t = s.list.first(where: { $0.name.lowercased() == name.lowercased() || $0.id.uuidString == name }) else {
            return w.toast("No tunnel is called “\(SafeText.line(name, limit: 60))”.")
        }
        then(t)
    }
    switch link.action {
    case .open: break
    case .terminal: w.show(.terminal)
    case .quickShare: if w.dialogs.isEmpty { quickShare() }
    case .pauseAll, .resumeAll: s.run(link.action.rawValue)
    case .pause, .resume, .reconnect: s.run(link.action.rawValue, name)
    case .toggle:
        // A group is paused when any of it runs, as on the Mac.
        let paused: Bool
        if name.hasPrefix("@"), let g = try? TunnelManager.findGroup(name, in: s.tunnels) {
            paused = s.tunnels.filter { $0.group == g }.allSatisfy(\.paused)
        } else if let t = s.list.first(where: { $0.name.lowercased() == name.lowercased() }) {
            paused = t.paused
        } else {
            paused = false
        }
        s.run(paused ? "resume" : "pause", name)
    case .shell:
        tunnel { t in if let full = s.tunnel(t.id) { Sessions.shared.open(tunnel: full) } }
    case .openForward:
        tunnel { t in
            guard t.state == "up", let url = t.url else { return w.toast("\(t.name) has no web page to open right now") }
            openLink(url)
        }
    case .copyLink:
        tunnel { t in
            guard let full = s.tunnel(t.id), let address = shareAddress(t, full) else { return w.toast("\(t.name) has no public address right now") }
            copy(address, toast: "Copied \(address)")
        }
    }
}
