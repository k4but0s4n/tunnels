import Foundation
import TunnelsCore

// `tunnels vpn`: services on a network behind an OpenVPN server, such as a
// firewall's, on ports of 127.0.0.1 here. The computer itself doesn't join
// that network.

private let vpnHelp = """
Reach services on a network through its OpenVPN server:
  tunnels vpn [--json]          Your networks and their services
  tunnels vpn add NAME FILE     Add a network from an OpenVPN profile (.ovpn)
  tunnels vpn add NAME --server HOST[:PORT] [--tcp] [--ca FILE]
              [--p12 FILE | --cert FILE --key FILE] [--no-password]
              [--tls-crypt FILE | --tls-auth FILE [--digest SHA256]] [--comp-lzo]
                                Add one without a profile. Without --ca you compare
                                the server's fingerprint yourself, once. --comp-lzo is
                                for older servers: when it connects and nothing answers
  tunnels vpn service NAME SERVICE=ADDRESS [--port LOCAL]
                                Open one service of that network on 127.0.0.1 here:
                                Grafana=http://10.40.20.42:3000 or DB=10.40.20.7:5432
  tunnels vpn edit-service NAME SERVICE [--name NEW] [--to ADDRESS] [--port LOCAL]
  tunnels vpn remove-service NAME SERVICE
  tunnels vpn connect NAME [--user USER] [--keep-password]
                                Connect. Asks for the password, and keeps it only
                                with --keep-password
  tunnels vpn whole NAME on|off On a Mac: let every program here reach every address there
                                while it is connected
  tunnels vpn route NAME [--split | --full] [--networks NET,NET] [--server-networks on|off]
              [--near on|off] [--dns usual|server|ADDRESS,ADDRESS] [--dns-for DOMAIN,DOMAIN]
              [--by-itself on|off] [--block on|off]
                                What goes there then. --split: only the networks that
                                the server names and those in --networks; the rest goes
                                straight to the internet. --full: everything, and with
                                --near on not what is on your own network. --by-itself:
                                turn the whole network on with the connection.
                                --block off: what belongs in the tunnel may leave
                                outside it, also while it connects again
  tunnels vpn pause NAME        A full tunnel is away and your internet waits for it:
                                let everything out for 5 minutes, to sign in to a Wi-Fi
  tunnels vpn protect NAME      End that pause now
  tunnels vpn here NAME yes|no  Your Wi-Fi has the same addresses as this network: are
                                you there?
  tunnels vpn forget-password NAME
  tunnels vpn disconnect NAME
  tunnels vpn log NAME          What OpenVPN said
  tunnels vpn rename NAME NEW | remove NAME
Only the services you add can be reached, and only from this computer. Nothing
else here uses that network, unless you turn on the whole network.
"""

func vpnCommand(_ args: [String]) -> Never {
    let rest = Array(args.dropFirst())
    switch args.first {
    case nil,
         "list"? where rest.isEmpty: vpnList(json: false)
    case "--json"? where rest.isEmpty, "list"? where rest == ["--json"]: vpnList(json: true)
    case "add"? where rest.count == 2: vpnAdd(rest[0], rest[1])
    case "add"? where rest.count >= 3 && rest[1...].contains("--server"): vpnAddServer(rest)
    case "edit-service"? where rest.count >= 4: vpnEditService(rest)
    case "forget-password"? where rest.count == 1:
        _ = askVPN("forget-password", .init(id: network(rest[0]).id))
        print("The password is no longer kept.")
        exit(0)
    case "whole"? where rest.count == 2 && ["on", "off"].contains(rest[1]):
        let id = network(rest[0]).id
        let a = askVPN("whole", .init(id: id, whole: rest[1] == "on"))
        if let n = a.vpn?.first(where: { $0.id == id }) { print(Wording.vpnWhole(n).text) }
        exit(0)
    case "pause"?, "protect"?:
        guard rest.count == 1 else { fail(vpnHelp, code: 2) }
        let id = network(rest[0]).id
        let a = askVPN("pause", .init(id: id, pause: args[0] == "pause"))
        if let n = a.vpn?.first(where: { $0.id == id }) { show(n) }
        exit(0)
    case "here"? where rest.count == 2 && ["yes", "no"].contains(rest[1]):
        var n = network(rest[0])
        let asked = (n.asks ?? []) + (n.away ?? [])
        if asked.isEmpty { fail("Nothing was asked: your network has other addresses, or \(SafeText.line(n.name)) is not on.") }
        for p in asked { n = askVPN("answer", .init(id: n.id, place: p, here: rest[1] == "yes")).vpn?.first { $0.id == n.id } ?? n }
        show(n)
        exit(0)
    case "route"? where !rest.isEmpty: vpnRoute(rest)
    case "service"? where rest.count == 2 || (rest.count == 4 && rest[2] == "--port"): vpnService(rest)
    case "remove-service"? where rest.count == 2:
        let n = network(rest[0])
        guard let s = n.services.first(where: { $0.service.name.lowercased() == rest[1].lowercased() }) else {
            fail("\(SafeText.line(n.name)) has no service with that name.")
        }
        _ = askVPN("remove-service", .init(id: n.id, serviceID: s.id))
        print("Removed.")
        exit(0)
    case "connect"? where !rest.isEmpty:
        let o = options(Array(rest.dropFirst()), values: ["--user"], flags: ["--keep-password"])
        vpnConnect(rest[0], user: o["--user"], keep: o["--keep-password"] != nil)
    case "disconnect"? where rest.count == 1:
        _ = askVPN("disconnect", .init(id: network(rest[0]).id))
        print("Disconnected.")
        exit(0)
    case "log"? where rest.count == 1:
        for l in askVPN("log", .init(id: network(rest[0]).id)).output ?? [] { print(SafeText.line(l)) }
        exit(0)
    case "rename"? where rest.count == 2:
        _ = askVPN("rename", .init(id: network(rest[0]).id, name: rest[1]))
        exit(0)
    case "remove"? where rest.count == 1:
        let n = network(rest[0])
        _ = askVPN("remove", .init(id: n.id))
        print("Removed \(SafeText.line(n.name)), with its profile and key.")
        exit(0)
    case "help"?, "--help"?, "-h"?:
        print(vpnHelp)
        exit(0)
    default: fail(vpnHelp, code: 2)
    }
}

@discardableResult
private func askVPN(_ command: String, _ change: VPNNetworks.Change? = nil, timeout: Int = 5) -> ControlResponse {
    var r = ControlRequest(command: "vpn-" + command)
    r.vpn = change
    guard let a = try? client.send(r, timeout: timeout) else { requireRunning("this") }
    guard a.ok, a.vpn != nil else { fail(a.message ?? "\(serviceName) is another version. Start it again.") }
    return a
}

private func network(_ name: String) -> VPNNetworks.Report {
    let all = askVPN("list").vpn ?? []
    if let n = all.first(where: { $0.name.lowercased() == name.lowercased() }) { return n }
    fail(all.isEmpty ? "No network yet. Add one with: tunnels vpn add NAME FILE.ovpn"
         : "No network has that name. There is: " + all.map { SafeText.line($0.name) }.joined(separator: ", "))
}

private func show(_ n: VPNNetworks.Report) {
    print("\(n.state == "up" ? "●" : "○") \(SafeText.line(n.name))  \(Wording.vpnState(n, now: Date()))  (\(SafeText.line(n.server)))")
    if let p = n.problem { print("  \(p)") }
    if n.state == "up", let x = Wording.vpnExchange(n.exchange) { print("  Key exchange: \(x)") }
    if n.whole { print("  Whole network: \(Wording.vpnWhole(n).text)") }
    if let w = Wording.vpnNote(n) {
        let say = Wording.vpnNote(w, n, now: Date())
        print("  ! \(say.title). \(say.text)")
        switch w {
        case .paused: print("    Now: tunnels vpn protect \"\(SafeText.line(n.name))\"")
        case .waits: print("    tunnels vpn pause \"\(SafeText.line(n.name))\"")
        case .asks: print("    tunnels vpn here \"\(SafeText.line(n.name))\" yes|no")
        case .claims: for c in n.claims ?? [] { print("    \(c.network)  \(Wording.vpnClaim(c)). Blocked") }
        }
    }
    for s in n.services {
        print("  \(SafeText.line(s.service.name))  \(s.here) → \(s.there)  \(Wording.vpnAnswer(s.answer, state: n.state))")
    }
}

private func vpnList(json: Bool) -> Never {
    let all = askVPN("list").vpn ?? []
    if json { printJSON(all); exit(0) }
    if all.isEmpty { print("No network yet. Add one with: tunnels vpn add NAME FILE.ovpn") }
    all.forEach(show)
    exit(0)
}

private func vpnAdd(_ name: String, _ path: String) -> Never {
    let full = (path as NSString).expandingTildeInPath
    guard let f = FileHandle(forReadingAtPath: full), let d = try? f.read(upToCount: 600_000) else { fail("\(SafeText.line(path)) can't be read.") }
    let r = askVPN("add", .init(name: name, profile: String(decoding: d, as: UTF8.self)))
    guard let n = r.vpn?.first(where: { $0.name == name }) else { exit(1) }
    print("Added \(SafeText.line(n.name)): \(SafeText.line(n.server)).")
    print("Tunnels has its own copy now. Delete \(SafeText.line(path)) if you don't need it: it can hold your key.")
    print("Next: tunnels vpn service \"\(SafeText.line(n.name))\" Elasticsearch=192.168.1.20:9200")
    exit(0)
}

private func vpnRoute(_ a: [String]) -> Never {
    let o = options(Array(a.dropFirst()), values: ["--networks", "--server-networks", "--near", "--dns", "--dns-for", "--by-itself", "--block"], flags: ["--split", "--full"])
    func flag(_ name: String, _ now: inout Bool) {
        guard let v = o[name] else { return }
        guard ["on", "off"].contains(v) else { fail(vpnHelp, code: 2) }
        now = v == "on"
    }
    guard o["--split"] == nil || o["--full"] == nil else { fail(vpnHelp, code: 2) }
    var n = network(a[0]), r = n.routing
    if o["--split"] != nil { r.full = false }
    if o["--full"] != nil { r.full = true }
    flag("--server-networks", &r.sent)
    flag("--near", &r.near)
    flag("--by-itself", &r.byItself)
    flag("--block", &r.block)
    if let v = o["--networks"] { r.networks = v.split(separator: ",").map(String.init) }
    switch o["--dns"] {
    case nil: break
    case "usual"?: r.dns = .usual
    case "server"?: r.dns = .server
    case let v?: r.dns = .custom; r.servers = [v]
    }
    if let v = o["--dns-for"] { r.domains = [v] }
    if !o.isEmpty { n = askVPN("route", .init(id: n.id, routing: r)).vpn?.first { $0.id == n.id } ?? n }
    r = n.routing
    print("\(Wording.vpnKind(r)) for \(SafeText.line(n.name)), while its whole network is on\(r.byItself ? ", which it is when you connect" : "")")
    print("  Outside the tunnel: \(r.block ? "blocked, also while it connects again" : "not blocked")")
    if r.full { print("  Your own network: \(r.near ? "within reach" : "not reached")") } else {
        print("  From the server: \(!r.sent ? "not used" : n.sent.map { $0.isEmpty ? "none" : $0.joined(separator: ", ") } ?? "known after the first connection")")
        print("  Yours: \(r.networks.isEmpty ? "none" : r.networks.joined(separator: ", "))")
    }
    print("  DNS: \(r.dns == .usual ? "this computer's" : r.dns == .server ? "remote server" : r.servers.joined(separator: ", "))\(r.domains.isEmpty ? "" : ", for " + r.domains.joined(separator: ", "))")
    exit(0)
}

/// `--option value` and `--flag`, each once.
private func options(_ a: [String], values: Set<String>, flags: Set<String> = []) -> [String: String] {
    var out: [String: String] = [:], i = 0
    while i < a.count {
        let o = a[i]
        if out[o] == nil, flags.contains(o) { out[o] = ""; i += 1 } else if out[o] == nil, values.contains(o), i + 1 < a.count { out[o] = a[i + 1]; i += 2 } else { fail(vpnHelp, code: 2) }
    }
    return out
}

private func localPort(_ s: String?) -> Int? {
    guard let s else { return nil }
    guard let p = Int(s), (1024...65535).contains(p) else { fail("The port here has to be from 1024 to 65535.", code: 2) }
    return p
}

private func address(_ s: String) -> VPNAddress {
    guard let a = VPNAddress(s) else { fail("An address is written as http://10.40.20.42:3000 or 192.168.1.20:22.", code: 2) }
    return a
}

private func vpnAddServer(_ a: [String]) -> Never {
    let o = options(Array(a.dropFirst()), values: ["--server", "--ca", "--p12", "--cert", "--key", "--tls-crypt", "--tls-auth", "--digest"], flags: ["--tcp", "--no-password", "--comp-lzo"])
    func file(_ option: String) -> Data? {
        guard let path = o[option] else { return nil }
        guard let f = FileHandle(forReadingAtPath: (path as NSString).expandingTildeInPath), let d = try? f.read(upToCount: 600_000) else { fail("\(SafeText.line(path)) can't be read.") }
        return d
    }
    do {
        var s = try VPNServer(o["--server"] ?? "", tcp: o["--tcp"] != nil)
        s.asksPassword = o["--no-password"] == nil
        s.oldCompression = o["--comp-lzo"] != nil
        if let d = file("--p12") { s.identity = try VPNServer.openP12(d, passphrase: Secret(Data(readHidden("Passphrase of the .p12 file: ").utf8))) }
        let own = [file("--cert"), file("--key")].compactMap { $0 }
        if !own.isEmpty { s.identity = try VPNServer.identity(own) }
        s.authority = try file("--ca").map(VPNServer.certificates)
        if let k = try file("--tls-auth").map(VPNServer.tlsKey) { s.tlsKey = k; s.tlsUse = .auth }
        if let k = try file("--tls-crypt").map(VPNServer.tlsKey) { s.tlsKey = k; s.tlsUse = .crypt }
        if let d = o["--digest"] { s.digest = d.uppercased() }
        if s.needsLook {
            guard let f = askVPN("look", .init(profile: try s.profile().text), timeout: 40).output?.first, VPNServer.isFingerprint(f) else { fail("The server didn't show its certificate.") }
            print("This server's certificate has the SHA-256 fingerprint\n  \(f)\nCompare it with the one on your server. Is it the same? [y/N] ", terminator: "")
            fflush(stdout)
            guard ["y", "yes"].contains((readLine() ?? "").trimmingCharacters(in: .whitespaces).lowercased()) else { fail("Nothing was added.") }
            s.fingerprint = f
        }
        let r = askVPN("add", .init(name: a[0], profile: try s.profile().text))
        guard let n = r.vpn?.first(where: { $0.name == a[0] }) else { exit(1) }
        print("Added \(SafeText.line(n.name)): \(SafeText.line(n.server)).")
        print("Next: tunnels vpn service \"\(SafeText.line(n.name))\" Grafana=http://192.168.1.20:3000")
        exit(0)
    } catch { fail(Wording.vpn(error)) }
}

private func vpnEditService(_ a: [String]) -> Never {
    let o = options(Array(a.dropFirst(2)), values: ["--name", "--to", "--port"]), n = network(a[0])
    guard let s = n.services.first(where: { $0.service.name.lowercased() == a[1].lowercased() }) else { fail("\(SafeText.line(n.name)) has no service with that name.") }
    let to = o["--to"].map(address)
    let new = ConnectService(name: o["--name"] ?? s.service.name, host: to?.host ?? s.service.host, port: to?.port ?? s.service.port)
    let r = askVPN("edit-service", .init(id: n.id, service: new, serviceID: s.id, localPort: localPort(o["--port"]), web: to?.web ?? s.web, page: to == nil ? s.page : to?.page))
    if let now = r.vpn?.first(where: { $0.id == n.id })?.services.first(where: { $0.id == s.id }) { print("\(SafeText.line(now.service.name))  \(now.here) → \(now.there)") }
    exit(0)
}

private func vpnService(_ a: [String]) -> Never {
    guard let eq = a[1].firstIndex(of: "="), eq != a[1].startIndex else { fail("A service is written as NAME=ADDRESS, such as Elasticsearch=https://192.168.1.20:9200.", code: 2) }
    let to = address(String(a[1][a[1].index(after: eq)...])), s = ConnectService(name: String(a[1][..<eq]), host: to.host, port: to.port)
    let local = localPort(a.count == 4 ? a[3] : nil)
    let n = network(a[0])
    let r = askVPN("add-service", .init(id: n.id, service: s, localPort: local, web: to.web, page: to.page))
    if let new = r.vpn?.first(where: { $0.id == n.id })?.services.last {
        print("\(SafeText.line(s.name)) is on \(new.here)" + (n.state == "up" ? "." : " while \(SafeText.line(n.name)) is connected: tunnels vpn connect \"\(SafeText.line(n.name))\""))
    }
    exit(0)
}

private func vpnConnect(_ name: String, user: String?, keep: Bool) -> Never {
    let n = network(name)
    var c = VPNNetworks.Change(id: n.id)
    if n.needsLogin || user != nil && n.asksPassword {
        var u = user ?? ""
        if u.isEmpty {
            print("User name\(n.user.map { " [\(SafeText.line($0))]" } ?? ""): ", terminator: "")
            fflush(stdout)
            u = readLine()?.trimmingCharacters(in: .whitespaces) ?? ""
        }
        c.user = u.isEmpty ? n.user : u
        if !n.keepsPassword || n.codePrompt == nil || c.user != n.user {
            c.password = readHidden("Password: ")
            if keep { c.keep = true }
        }
        if let p = n.codePrompt { c.code = readHidden("\(SafeText.line(p)): ") }
    }
    askVPN("connect", c)
    // The service goes on by itself; this only waits to say how it went.
    let limit = Date().addingTimeInterval(60)
    while Date() < limit {
        usleep(200_000)
        guard let now = askVPN("list").vpn?.first(where: { $0.id == n.id }) else { fail("The network was removed.") }
        switch now.state {
        case "connecting": continue
        case "up":
            // A moment for the services to answer.
            if now.services.contains(where: { $0.answer == nil }), Date().timeIntervalSince(now.since ?? .distantPast) < 5 { continue }
            show(now)
            exit(0)
        default:
            show(now)
            exit(1)
        }
    }
    fail("Still connecting. See: tunnels vpn")
}
