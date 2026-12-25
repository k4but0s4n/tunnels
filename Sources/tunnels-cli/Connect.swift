import Foundation
import TunnelsCore
#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif

// `tunnels connect`: one computer uses chosen services of another. The one
// that is used connects out, so no port opens on it. The other one invites it.

#if os(Linux)
private let letInHelp = """
  tunnels connect invite        Make an invitation, then approve who uses it
  tunnels connect allow | deny NAME SERVICE
                                Use one of its services, or stop
  tunnels connect revoke NAME   End its connection and never let its key in again
  tunnels connect receive on | off
                                Let approved computers connect, or nobody
"""
#else
private let letInHelp = "  Invite and approve them in Tunnels, under Connect."
#endif

private let connectHelp = """
Let another computer use this one:
  tunnels connect pair [--name NAME] [--service NAME=[HOST:]PORT]...
                                Paste an invitation. Offers SSH if you name no service.
  tunnels connect status [--json]
                                The connection, and what the other computer may use
  tunnels connect services [--add NAME=[HOST:]PORT] [--remove NAME]
                                Show or change what the other computer may use
  tunnels connect stop | start  Close the connection until you start it again
  tunnels connect logs          What ssh said
  tunnels connect forget        Remove a pairing and its key
  With more than one computer, add --computer NAME.

Use another computer from here:
  tunnels connect devices [--json]
                                The computers that connect here, and their services
\(letInHelp)
"""

func connectCommand(_ args: [String]) -> Never {
    if args.contains(where: { $0.hasPrefix("tunnels1-") }) {
        fail("Don't put the invitation in the command: it is in your shell's history now. Make a new one, run tunnels connect pair, and paste it when asked.", code: 2)
    }
    var rest = Array(args.dropFirst()), mac: String?
    // It was called --mac when only a Mac could be meant.
    if let i = rest.firstIndex(where: { $0 == "--computer" || $0 == "--mac" }) {
        guard i + 1 < rest.count else { fail(connectHelp, code: 2) }
        mac = rest[i + 1]
        rest.removeSubrange(i...i + 1)
    }
    switch args.first {
    case "pair"?: connectPair(rest)
    case "status"? where rest.isEmpty || rest == ["--json"]: connectStatus(mac, json: !rest.isEmpty)
    case "services"?: connectServices(rest, mac)
    case "start"? where rest.isEmpty, "stop"? where rest.isEmpty: connectSwitch(args[0], mac)
    case "logs"? where rest.isEmpty: connectLogs(mac)
    case "forget"? where rest.isEmpty: connectForget(mac)
    case "devices"? where rest.isEmpty || rest == ["--json"]: connectDevices(json: !rest.isEmpty)
    #if os(Linux)
    case "invite"? where rest.isEmpty: connectInvite()
    case "receive"? where rest == ["on"] || rest == ["off"]: connectReceive(rest[0])
    case "revoke"? where rest.count == 1: connectRevoke(rest[0])
    case "allow"? where rest.count == 2, "deny"? where rest.count == 2: connectAllow(rest[0], rest[1], args[0] == "allow")
    #else
    // Letting one in takes the window: the key is compared there.
    case "invite"?, "receive"?, "revoke"?, "allow"?, "deny"?:
        fail("On a Mac this is done in Tunnels, under Connect.", code: 2)
    #endif
    case "help"?, "--help"?, "-h"?:
        print(connectHelp)
        exit(0)
    default:
        fail(connectHelp, code: 2)
    }
}

private func connectDevices(json: Bool) -> Never {
    guard let r = ask(ControlRequest(command: "connect-devices")) else { requireRunning("this") }
    guard r.ok, let all = r.connect else { fail(r.message ?? "Update Tunnels, then try again.") }
    if json { printJSON(all); exit(0) }
    if all.isEmpty { print("No computer is paired.") }
    for c in all {
        print("\(c.state == "up" ? "●" : "○") \(SafeText.line(c.name))  \(c.status)")
        for s in c.services {
            print("  \(SafeText.line(s.service.name))  " + (s.macPort == 0 ? "off" : "127.0.0.1:\(s.macPort) → \(s.service.host):\(s.service.port) there")
                  + (s.answers == false ? "  (nothing answers there)" : ""))
        }
    }
    exit(0)
}

private func thisComputersName() -> String {
    #if os(macOS)
    let n = Host.current().localizedName ?? "Mac"
    #else
    let n = ProcessInfo.processInfo.hostName
    #endif
    return ConnectService.isLabel(n, max: 64) ? n : "Computer"
}

private func connectPair(_ args: [String]) -> Never {
    var services: [ConnectService] = [], name = thisComputersName()
    var i = 0
    while i < args.count {
        guard i + 1 < args.count else { fail(connectHelp, code: 2) }
        switch args[i] {
        case "--name": name = args[i + 1]
        case "--service":
            guard let s = parseService(args[i + 1]) else { fail("A service looks like Web=3000 or Database=127.0.0.1:5432.") }
            services.append(s)
        default: fail(connectHelp, code: 2)
        }
        i += 2
    }
    if services.isEmpty { services = [.ssh] }
    guard services.count <= ConnectService.most else { fail("Name \(ConnectService.most) services at most.") }
    guard ConnectService.isLabel(name, max: 64) else { fail("Give this computer a short name with --name, such as --name laptop.") }

    let text = readHidden("Paste the invitation (it stays hidden): ")
    guard let invitation = try? Invitation(text: text) else { fail(Wording.notAnInvitation) }
    print("""

    Address     \(invitation.host) port \(invitation.port)
    Its key     \(Pairing.fingerprint(of: invitation.hostKey).map(HostKeys.grouped) ?? "?")
                Taken from the invitation. Anything else is refused.

    It may then use this on this computer, and nothing else:
    """)
    for s in services {
        print("  \(SafeText.line(s.name))  \(s.host):\(s.port)" + (s.isLocal ? "" : "   ← another machine, reached through this one"))
    }
    print("\nGo on? Type yes: ", terminator: "")
    fflush(stdout)
    guard readLine()?.trimmingCharacters(in: .whitespaces).lowercased() == "yes" else { print("Nothing was changed."); exit(1) }

    do {
        let mac = try Pairing().pair(with: invitation, name: name, services: services) { fingerprint in
            print("\nNow approve this computer on the other one. Compare this key:\n\n  \(HostKeys.grouped(fingerprint))\n")
            fflush(stdout)
        }
        print("✓ Paired with \(SafeText.line(mac.name)).")
        for s in mac.services {
            print("  \(SafeText.line(s.service.name)): " + (s.localPort == 0 ? "not allowed there" : "127.0.0.1:\(s.localPort) on \(SafeText.line(mac.name))"))
        }
        if ask(ControlRequest(command: "connect-reload"))?.ok == true {
            print("Tunnels keeps the connection in the background. See it with: tunnels connect status")
        } else {
            print("The connection is made by \(serviceName), which is not running. \(startHint)")
        }
        exit(0)
    } catch let p as Pairing.Problem {
        fail(Wording.pairing(p))
    } catch let p as ConnectStore.Problem {
        fail(Wording.connectSettings(p))
    } catch {
        fail("Pairing did not work: \(error.localizedDescription)")
    }
}

private func parseService(_ s: String) -> ConnectService? {
    guard let eq = s.firstIndex(of: "=") else { return nil }
    let place = s[s.index(after: eq)...]
    var host = "127.0.0.1", port = String(place)
    if let colon = place.lastIndex(of: ":") {
        host = String(place[..<colon]).trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        port = String(place[place.index(after: colon)...])
    }
    guard let p = Int(port) else { return nil }
    let v = ConnectService(name: String(s[..<eq]), host: host, port: p)
    return v.isValid ? v : nil
}

/// The computer that is meant: the only one, or the one with this name.
private func pairedMac(_ name: String?) -> ConnectFile.PairedMac {
    do {
        let macs = try ConnectStore().load().macs
        if macs.isEmpty { fail("This computer isn't paired with another. Pair it with: tunnels connect pair") }
        let found = macs.filter { name == nil || $0.name.lowercased() == name!.lowercased() }
        if found.count == 1 { return found[0] }
        fail("Say which computer with --computer: " + macs.map { SafeText.line($0.name) }.joined(separator: ", "))
    } catch { fail(Wording.connectSettings(error)) }
}

/// Asks tunnelsd, which holds the connections.
private func askConnect(_ command: String, _ mac: String?) -> [ConnectStatus] {
    let id = mac.map { pairedMac($0).id.uuidString }
    guard let r = ask(ControlRequest(command: command, name: id)) else { requireRunning("this") }
    guard r.ok, let l = r.connect else { fail(r.message ?? "\(serviceName) is another version. Start it again.") }
    return l.filter { id == nil || $0.id.uuidString == id }
}

private func connectStatus(_ mac: String?, json: Bool) -> Never {
    let all = askConnect("connect-status", mac)
    if json { printJSON(all); exit(0) }
    if all.isEmpty { print("Not paired with another computer. Pair with: tunnels connect pair") }
    for (n, m) in all.enumerated() {
        if n > 0 { print("") }
        let mark = m.state == "up" ? "●" : m.state == "failed" ? "▲" : "○"
        print("\(mark) \(SafeText.line(m.name))  \(m.address)  \(m.state == "failed" ? "Stopped" : m.state == "paused" ? "Off" : m.status)")
        if let p = m.problem, m.state != "up" { print("  \(p)") }
        for s in m.services {
            let place = s.macPort == 0 ? "waiting for approval there" : "127.0.0.1:\(s.macPort) on \(SafeText.line(m.name))"
            print("  \(SafeText.line(s.service.name))  \(s.service.host):\(s.service.port) → \(place)" + (s.answers == false ? "  (nothing answers here)" : ""))
        }
        for s in m.off ?? [] { print("  \(SafeText.line(s.name))  \(s.host):\(s.port)  off") }
    }
    exit(all.contains { $0.state == "failed" } ? 1 : 0)
}

private func connectSwitch(_ word: String, _ mac: String?) -> Never {
    for m in askConnect("connect-" + word, mac) { print("\(SafeText.line(m.name)): \(word == "stop" ? "stopped" : "started").") }
    exit(0)
}

private func connectLogs(_ mac: String?) -> Never {
    for m in askConnect("connect-log", mac) {
        print("\(SafeText.line(m.name)):")
        for l in m.log ?? [] { print("  " + SafeText.line(l)) }
    }
    exit(0)
}

private func connectServices(_ args: [String], _ mac: String?) -> Never {
    let m = pairedMac(mac)
    var list = m.services.map(\.service)
    var i = 0
    while i < args.count {
        guard i + 1 < args.count else { fail(connectHelp, code: 2) }
        let v = args[i + 1]
        switch args[i] {
        case "--add":
            guard let s = parseService(v) else { fail("A service looks like Web=3000 or Database=127.0.0.1:5432.") }
            if list.contains(where: { $0.name.lowercased() == s.name.lowercased() }) { fail("There is a service called \(SafeText.line(s.name)) already.") }
            if !s.isLocal {
                print("\(s.host) is another machine. The other computer will reach it through this one. Type yes: ", terminator: "")
                fflush(stdout)
                guard readLine()?.trimmingCharacters(in: .whitespaces).lowercased() == "yes" else { print("Nothing was changed."); exit(1) }
            }
            list.append(s) // one that was off is on again
        case "--remove":
            let off = (pairedMac(m.name).off ?? []).filter { $0.name.lowercased() == v.lowercased() }
            guard !off.isEmpty || list.contains(where: { $0.name.lowercased() == v.lowercased() }) else { fail("There is no service called \(SafeText.line(v)).") }
            list.removeAll { $0.name.lowercased() == v.lowercased() }
            for s in off { do { try Pairing().dropOff(s, to: m.id) } catch { fail(Wording.connectSettings(error)) } }
        default: fail(connectHelp, code: 2)
        }
        i += 2
    }
    if !args.isEmpty {
        guard list.count <= ConnectService.most else { fail("\(ConnectService.most) services at most.") }
        do { try Pairing().offer(list, to: m.id) } catch { fail(Wording.connectSettings(error)) }
        if ask(ControlRequest(command: "connect-reload")) == nil { print("\(serviceName) is not running. This applies when it starts.") }
    }
    let now = pairedMac(m.name)
    for s in now.services {
        print("\(SafeText.line(s.service.name))  \(s.service.host):\(s.service.port)  " + (s.localPort == 0 ? "waiting for approval there" : "127.0.0.1:\(s.localPort) on \(SafeText.line(m.name))"))
    }
    for s in now.off ?? [] { print("\(SafeText.line(s.name))  \(s.host):\(s.port)  off") }
    exit(0)
}

private func connectForget(_ mac: String?) -> Never {
    let m = pairedMac(mac)
    print("Remove the pairing with \(SafeText.line(m.name)) and its key? Type yes: ", terminator: "")
    fflush(stdout)
    guard readLine()?.trimmingCharacters(in: .whitespaces).lowercased() == "yes" else { print("Nothing was changed."); exit(1) }
    do { try Pairing().forget(m.id) } catch { fail(Wording.connectSettings(error)) }
    _ = ask(ControlRequest(command: "connect-reload"))
    print("Removed. Also revoke this computer on \(SafeText.line(m.name)).")
    exit(0)
}

/// The terminal as it was, for the signal handler.
private var terminalBefore = termios()

/// Reads a line without showing it. The terminal is put back even when the
/// person presses Ctrl-C.
private func readHidden(_ prompt: String) -> String {
    guard isatty(0) == 1 else { return readLine() ?? "" }
    guard tcgetattr(0, &terminalBefore) == 0 else { fail("This terminal can't hide what you paste.") }
    var quiet = terminalBefore
    quiet.c_lflag &= ~tcflag_t(ECHO)
    signal(SIGTSTP, SIG_IGN)
    for s in [SIGINT, SIGTERM, SIGHUP] {
        signal(s) { _ in
            tcsetattr(0, TCSANOW, &terminalBefore)
            _exit(130)
        }
    }
    print(prompt, terminator: "")
    fflush(stdout)
    guard tcsetattr(0, TCSAFLUSH, &quiet) == 0 else { fail("This terminal can't hide what you paste.") }
    let line = readLine() ?? ""
    tcsetattr(0, TCSAFLUSH, &terminalBefore)
    for s in [SIGINT, SIGTERM, SIGHUP, SIGTSTP] { signal(s, SIG_DFL) }
    print("")
    return line
}
