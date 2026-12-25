import CTunnelsGTK
import Foundation
import TunnelsCore

/// ~/.ssh/known_hosts: which servers this computer knows, and which of them
/// send another key now. A changed one is never accepted from here.
final class KnownPage: Pane {
    private var all: [KnownServer] = []
    private var read = false
    private var picked: String?
    private var opened = false
    private var stamp: Date?
    private var slim: Bool { MainWindow.shared.room == .slim }

    /// Where Tunnels goes: the tunnels, the hosts, and what they jump through.
    private var places: [(name: String, server: ServerKey)] {
        let t = Service.shared.tunnels, h = Hosts.shared.saved
        return t.filter { $0.shareRelay == nil }.map { ($0.name, ServerKey(host: $0.host, port: $0.port)) } + h.map { ($0.name, ServerKey(host: $0.host, port: $0.port)) }
            + (t.flatMap(\.jumpChain) + h.flatMap(\.jumps)).map { ("Jump host \($0.host)", ServerKey(host: $0.host, port: $0.port)) }
    }

    /// Servers a tunnel or a session stopped for: another key came.
    private var changed: [Tunnel] {
        let s = Service.shared
        return s.tunnels.filter { t in s.summary(t.id)?.problem == Wording.hostKeyChanged(t) } + Sessions.shared.all.filter { $0.stopped == .hostKeyChanged }.map(\.host.server)
    }
    private func change(of s: KnownServer) -> Tunnel? { let e = s.keys[0]; return e.mark == nil ? changed.first { e.matches(host: $0.host, port: $0.port) } : nil }

    override func content() -> String {
        let now = (try? FileManager.default.attributesOfItem(atPath: HostKeys.knownHostsPath))?[.modificationDate] as? Date
        if now != stamp { stamp = now; load() }
        return "\(read) \(all) \(places) \(changed.map(\.id))"
    }
    override func focus() { load() }

    private func load() {
        let servers = places.map(\.server) + SSHConfig.load().resolvedServers
        background({ KnownServer.group(HostKeys.entries(servers: servers)) }) { [self] l in
            let new = l != all || !read
            (all, read) = (l, true)
            if new, gtk_widget_get_parent(root) != nil { update(force: false) }
        }
    }

    override func build() {
        let win = MainWindow.shared
        let bar = win.bar("Known servers", all.isEmpty ? "" : "\(all.count)")
        guard read else { return fill(root, [bar]) }
        guard let one = all.first(where: { $0.id == picked }) ?? all.first(where: { change(of: $0) != nil }) ?? all.first else {
            return fill(root, [bar, blank(.shield, "acc", "No server is known yet", "The first time you connect to one, Tunnels shows its fingerprint for you to compare. After that it is listed here.")])
        }
        if slim, opened {
            return fill(root, [win.bar(title(one), back: { [self] in opened = false; update(force: true) }, find: false), keptScroll(pad(details(one), 4, 16, 16, 16))])
        }
        let head = css("row", hbox(12, wide(text("Server", "headcell")), slim ? nil : size(text("Key type", "headcell"), 136), slim ? nil : size(text("Fingerprint", "headcell"), 158), size(text("State", "headcell"), 122)))
        let rows = all.map { e -> W in
            let (words, tone) = state(e), best = e.keys[0], types = e.keys.map(\.type).joined(separator: ", ")
            let b = pressable(hbox(12, wide(text(title(e), "sb", middle: true)), slim ? nil : size(text(types), 136), slim ? nil : size(text(best.shortFingerprint, "mono s"), 158), size(text(words, "sb s \(tone)"), 122)),
                              "row", name: "\(title(e)), \(types), \(words)") { [self] in picked = e.id; opened = true; update(force: true) }
            gtk_widget_set_name(b, "known:" + e.id)
            css(b, "sel", e.id == one.id && !slim)
            onPress(b, button: 3) { [self] x, a, c in openMenu(b, [.item("Copy the fingerprint") { copy(best.fingerprint, toast: "Copied the fingerprint") }, .item("Forget this server…", danger: true, enabled: best.canForget) { [self] in forget(e) }], at: (a, c)) }
            return b
        }
        let left = wide(keptScroll(pad(vbox(10, card([head] + rows), para("From ~/.ssh/known_hosts. Tunnels never accepts a changed identity for you.", "dim s")), 6, slim ? 14 : 18, 18, slim ? 14 : 20)))
        guard !slim else { return fill(root, [bar, left]) }
        fill(root, [bar, tall(hbox(0, left, pad(size(css("panel", vbox(0, scroll(details(one)))), 312), 4, 18, 18, 0)))])
    }

    private func title(_ s: KnownServer) -> String { let e = s.keys[0]; return e.isHashed ? "Name hidden by ssh" : e.host.replacingOccurrences(of: ",", with: ", ") }
    private func state(_ e: KnownServer) -> (String, String) {
        switch e.keys[0].mark {
        case .authority: return ("Vouches for others", "dim")
        case .revoked: return ("Never trusted", "bad")
        case nil: return change(of: e) == nil ? ("Known", "ok") : ("Identity changed", "bad")
        }
    }

    private func details(_ s: KnownServer) -> W {
        let t = change(of: s), e = s.keys[0], lines = s.keys.map { "\($0.line)" }.joined(separator: ", ")
        var seen = Set<String>()
        let uses = places.filter { e.matches(host: $0.server.host, port: $0.server.port) }.map(\.name).filter { seen.insert($0).inserted }
        let why = e.mark == .authority ? "A certificate authority: servers with a certificate from it are known too."
            : e.mark == .revoked ? "Marked as revoked: ssh refuses any server that sends this key."
            : e.isHashed ? "ssh keeps this name scrambled, and none of your tunnels or hosts goes there. Connect to it once more to see which one it is." : nil
        return vbox(13, hbox(10, badge(t == nil && e.mark != .revoked ? .shield : .alert, t == nil && e.mark != .revoked ? "acc" : "bad", 32), wide(para(title(s), "b l", selectable: true))),
                    t == nil ? nil : note("The server sends a different key than the one this computer knows. It may have been reinstalled, or someone may be in between.", .bad),
                    t.map { t in button("Compare fingerprints", .shield, .primary) { showTrust(t) } },
                    why.map { note($0) },
                    vbox(10, list: s.keys.map { k in
                        vbox(4, hbox(8, wide(text("Fingerprint, \(k.type)", "dim s")), iconButton(.copy, "Copy the \(k.type) fingerprint", .flat, small: true) { copy(k.fingerprint, toast: "Copied the fingerprint") }),
                             para(HostKeys.grouped(k.fingerprint), "mono s", selectable: true))
                    }),
                    fact("Used by", uses.isEmpty ? "None of your tunnels or hosts" : uses.joined(separator: ", ")),
                    slim ? nil : vspacer(),
                    e.canForget ? button("Forget this server…", nil, .danger) { [self] in forget(s) }
                        : para("To take it out, edit line \(lines) of ~/.ssh/known_hosts.", "dim s"))
    }

    private func forget(_ s: KnownServer) {
        let changed = change(of: s) != nil, e = s.keys[0]
        confirm("Forget \(title(s))?", (changed ? "Do this only once whoever runs the server confirms that its identity changed. " : "")
                + "All its keys leave ~/.ssh/known_hosts, for ssh too. ssh keeps a copy in known_hosts.old. The next connection asks you to check its identity again.", "Forget") { [self] in
            background({ () -> Bool in HostKeys.forget(e) && !HostKeys.entries().contains { $0.host == e.host && $0.mark == nil } }) { [self] ok in
                MainWindow.shared.toast(ok ? "Forgot \(title(s))" : "It couldn't be taken out. Edit line \(e.line) of ~/.ssh/known_hosts.")
                load()
            }
        }
    }
}

private extension SSHConfig {
    var resolvedServers: [ServerKey] { hostAliases.map { let r = resolve($0); return ServerKey(host: r.hostName, port: r.port) } }
}
