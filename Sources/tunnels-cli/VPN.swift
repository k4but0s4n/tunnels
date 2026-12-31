import Foundation
import TunnelsCore

// `tunnels vpn`: services on a network behind an OpenVPN server, such as a
// firewall's, on ports of 127.0.0.1 here. The computer itself doesn't join
// that network.

private let vpnHelp = """
Reach services on a network through its firewall's OpenVPN server:
  tunnels vpn [--json]          Your networks and their services
  tunnels vpn add NAME FILE     Add a network from an OpenVPN profile (.ovpn)
  tunnels vpn service NAME SERVICE=HOST:PORT [--port LOCAL]
                                Open one service of that network on 127.0.0.1 here
  tunnels vpn remove-service NAME SERVICE
  tunnels vpn connect NAME [--user USER]
                                Connect. Asks for the password, which is not kept.
  tunnels vpn disconnect NAME
  tunnels vpn log NAME          What OpenVPN said
  tunnels vpn rename NAME NEW | remove NAME
Only the services you add can be reached, and only from this computer. Nothing
else here uses that network.
"""

func vpnCommand(_ args: [String]) -> Never {
    let rest = Array(args.dropFirst())
    switch args.first {
    case nil,
         "list"? where rest.isEmpty: vpnList(json: false)
    case "--json"? where rest.isEmpty, "list"? where rest == ["--json"]: vpnList(json: true)
    case "add"? where rest.count == 2: vpnAdd(rest[0], rest[1])
    case "service"? where rest.count == 2 || (rest.count == 4 && rest[2] == "--port"): vpnService(rest)
    case "remove-service"? where rest.count == 2:
        let n = network(rest[0])
        guard let s = n.services.first(where: { $0.service.name.lowercased() == rest[1].lowercased() }) else {
            fail("\(SafeText.line(n.name)) has no service with that name.")
        }
        _ = askVPN("remove-service", .init(id: n.id, serviceID: s.id))
        print("Removed.")
        exit(0)
    case "connect"? where rest.count == 1 || (rest.count == 3 && rest[1] == "--user"): vpnConnect(rest[0], user: rest.count == 3 ? rest[2] : nil)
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
private func askVPN(_ command: String, _ change: VPNNetworks.Change? = nil) -> ControlResponse {
    var r = ControlRequest(command: "vpn-" + command)
    r.vpn = change
    guard let a = ask(r) else { requireRunning("this") }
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
    for s in n.services {
        print("  \(SafeText.line(s.service.name))  127.0.0.1:\(s.localPort) → \(s.service.host):\(s.service.port)  \(Wording.vpnAnswer(s.answer, state: n.state))")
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

private func vpnService(_ a: [String]) -> Never {
    guard let s = parseService(a[1]) else { fail("A service is written as NAME=HOST:PORT, such as Elasticsearch=192.168.1.20:9200.", code: 2) }
    var local: Int?
    if a.count == 4 {
        guard let p = Int(a[3]), (1024...65535).contains(p) else { fail("The port here has to be from 1024 to 65535.", code: 2) }
        local = p
    }
    let n = network(a[0])
    let r = askVPN("add-service", .init(id: n.id, service: s, localPort: local))
    if let new = r.vpn?.first(where: { $0.id == n.id })?.services.last {
        print("\(SafeText.line(s.name)) is on 127.0.0.1:\(new.localPort)" + (n.state == "up" ? "." : " while \(SafeText.line(n.name)) is connected: tunnels vpn connect \"\(SafeText.line(n.name))\""))
    }
    exit(0)
}

private func vpnConnect(_ name: String, user: String?) -> Never {
    let n = network(name)
    var c = VPNNetworks.Change(id: n.id)
    if n.asksPassword {
        var u = user ?? ""
        if u.isEmpty {
            print("User name\(n.user.map { " [\(SafeText.line($0))]" } ?? ""): ", terminator: "")
            fflush(stdout)
            u = readLine()?.trimmingCharacters(in: .whitespaces) ?? ""
        }
        c.user = u.isEmpty ? n.user : u
        c.password = readHidden("Password: ")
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
