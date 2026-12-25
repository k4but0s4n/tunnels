import Foundation
import TunnelsCore
#if os(Linux)
import Glibc

// `tunnels connect invite` and the rest of the receiving side, for servers
// without a desktop. The background service does the work.

private func askIncoming(_ command: String, _ change: Incoming.Change? = nil) -> ControlResponse {
    var r = ControlRequest(command: "incoming-" + command)
    r.incoming = change
    guard let a = ask(r) else { requireRunning("this") }
    guard a.ok, a.incoming != nil else { fail(a.message ?? "\(serviceName) is another version. Start it again: systemctl --user restart tunnels") }
    return a
}

private func prompt(_ text: String) -> String {
    print(text, terminator: "")
    fflush(stdout)
    guard let l = readLine() else { exit(1) }
    return l.trimmingCharacters(in: .whitespaces)
}

/// Waits, a moment at a time, until `done` has something.
private func wait<T>(_ seconds: Double, every: Double = 0.25, _ done: () -> T?) -> T? {
    let end = Date().addingTimeInterval(seconds)
    while Date() < end {
        if let v = done() { return v }
        usleep(UInt32(every * 1_000_000))
    }
    return done()
}

private nonisolated(unsafe) var interrupted: sig_atomic_t = 0

/// Where to listen: as it is, or on one network that the person picks.
private func listen() -> Incoming.Snapshot {
    var s = askIncoming("status").incoming!.now
    if let p = s.problem { fail(p) }
    if s.address.hasPrefix("127."), s.computers.isEmpty {
        let networks = LocalNetwork.list()
        print("Where is the other computer?\n")
        for (i, n) in networks.enumerated() { print("  \(i + 1)  On the network of \(n.interface), where this computer is \(n.address)") }
        print("  \(networks.count + 1)  It is a virtual machine on this computer (listens on 127.0.0.1 only)\n")
        guard let n = Int(prompt("Number: ")), (1...networks.count + 1).contains(n) else { fail("Nothing was changed.") }
        if n <= networks.count {
            print("Everyone on that network can then reach port \(s.port) and try to log in. Without a key you approved they are refused.")
            guard prompt("Go on? Type yes: ").lowercased() == "yes" else { fail("Nothing was changed.") }
            s = askIncoming("address", .init(address: networks[n - 1].address, port: s.port)).incoming!.now
            if let f = Firewall.on() {
                print("\n\(f.name) is on here and may block port \(s.port). To let that network in, run this in another terminal:\n\n  \(f.command(from: networks[n - 1].range, port: s.port))\n")
            }
        }
    }
    if !s.on { _ = askIncoming("on") }
    let up = wait(12) { () -> Incoming.Snapshot? in
        s = askIncoming("status").incoming!.now
        switch s.receiver {
        case .listening: return s
        case .failed(let p), .waiting(_, let p): fail(p)
        case .off, .starting: return nil
        }
    }
    guard let up else { fail("The receiver did not start. See: journalctl --user -u tunnels") }
    return up
}

func connectInvite() -> Never {
    guard isatty(0) == 1, isatty(1) == 1 else { fail("Run this in a terminal: you have to compare a key and approve it.", code: 2) }
    let s = listen()
    var host = s.address
    if host.hasPrefix("127.") || s.everyNetwork {
        let usual = s.everyNetwork ? LocalNetwork.list().first?.address ?? "" : "10.0.2.2"
        let said = prompt("This computer's address, as the other one sees it [\(usual)]: ")
        host = said.isEmpty ? usual : said
    }
    let old = Set(s.computers.map(\.id))
    guard let text = askIncoming("invite", .init(address: host, port: s.port)).invitation else { fail("No invitation could be made.") }
    print("""

    \(text)

    It works once, for 10 minutes. Treat it like a password. On the other computer
    open Tunnels, then Connect, and paste it, or run there: tunnels connect pair

    Waiting for the other computer… (Ctrl-C cancels the invitation)
    """)
    signal(SIGINT) { _ in interrupted = 1 }
    let r = wait(630, every: 0.5) { () -> (PairingRequest, [Int])? in
        if interrupted != 0 { _ = askIncoming("cancel"); fail("\nCancelled.", code: 130) }
        let a = askIncoming("status").incoming!
        if let r = a.now.asking { return (r, a.suggested ?? []) }
        if a.now.invitedUntil == nil { fail("The invitation has ended, and nobody was let in. Make a new one.") }
        return nil
    }
    signal(SIGINT, SIG_DFL)
    guard let (r, ports) = r else { fail("Nobody used the invitation. Make a new one.") }

    let name = SafeText.line(r.name)
    print("\n\(name) wants to connect. Its key:\n\n  \(HostKeys.grouped(r.fingerprint))\n\nYou can then use from it:")
    for (s, p) in zip(r.services, ports) { print("  \(SafeText.line(s.name))  127.0.0.1:\(p) → \(s.host):\(s.port) there" + (s.isLocal ? "" : "   ← another machine, through \(name)")) }
    if r.services.isEmpty { print("  nothing yet") }
    print("It gets no shell, files or commands here.\n")
    // A plain yes is given without looking. This needs the other screen.
    let end = String(r.fingerprint.filter { $0.isLetter || $0.isNumber || $0 == "+" || $0 == "/" }.suffix(4))
    for left in [2, 1, 0] {
        let said = prompt("Type the last 4 characters of the key that \(name) shows, or no: ").filter { !$0.isWhitespace }
        if said.lowercased() == "no" { break }
        if said == end {
            _ = askIncoming("approve", .init(request: r.id, ports: ports))
            let done = wait(20) { () -> Bool? in
                let n = askIncoming("status").incoming!.now
                if n.computers.contains(where: { !old.contains($0.id) }) { return true }
                return n.asking == nil ? false : nil
            }
            guard done == true else { fail("\(name) did not confirm, so nothing was kept. Make a new invitation.") }
            print("✓ \(name) can connect now. See it with: tunnels connect devices")
            exit(0)
        }
        print(left == 0 ? "That is not this key." : "That is not this key. Look again: capital letters count.")
    }
    _ = askIncoming("refuse", .init(request: r.id))
    fail("Refused. Nothing was kept.")
}

func connectReceive(_ word: String) -> Never {
    let s = askIncoming(word).incoming!.now
    print(word == "off" ? "Off. Nobody can connect here." : "On. Approved computers can connect to \(SSHCommandBuilder.bracket(s.address)):\(s.port).")
    exit(0)
}

private func device(_ name: String) -> (ConnectFile.PairedComputer, Incoming.Snapshot) {
    let s = askIncoming("status").incoming!.now
    let found = s.computers.filter { $0.name.lowercased() == name.lowercased() || $0.id.uuidString == name.uppercased() }
    if found.count == 1 { return (found[0], s) }
    fail(found.isEmpty ? "No paired computer is called \(SafeText.line(name)). See: tunnels connect devices"
        : "More than one is called \(SafeText.line(name)). Use its id: " + found.map(\.id.uuidString).joined(separator: ", "))
}

func connectRevoke(_ name: String) -> Never {
    let (c, _) = device(name)
    guard prompt("End the connection of \(SafeText.line(c.name)) and never let its key in again? Type yes: ").lowercased() == "yes" else { fail("Nothing was changed.") }
    _ = askIncoming("revoke", .init(id: c.id))
    print("Revoked \(SafeText.line(c.name)).")
    exit(0)
}

func connectAllow(_ name: String, _ service: String, _ on: Bool) -> Never {
    let (c, s) = device(name)
    guard let v = s.list(c).first(where: { $0.service.name.lowercased() == service.lowercased() }) else { fail("\(SafeText.line(c.name)) offers no \(SafeText.line(service)).") }
    guard on != (v.localPort != nil) else { print(on ? "It is on already, at 127.0.0.1:\(v.localPort!)." : "It is off already."); exit(0) }
    let after = askIncoming("allow", .init(id: c.id, service: v.service, ports: on ? nil : [0])).incoming!.now
    let port = after.computers.first { $0.id == c.id }?.services.first { $0.service == v.service }?.localPort
    print(port.map { "\(SafeText.line(v.service.name)) is at 127.0.0.1:\($0)." } ?? "Off.")
    exit(0)
}
#endif
