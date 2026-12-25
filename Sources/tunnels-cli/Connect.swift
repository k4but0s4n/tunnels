import Foundation
import TunnelsCore
#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif

// `tunnels connect`: lets a Mac use chosen services on this computer. This
// computer connects out, so no port opens here.

private let connectHelp = """
Usage:
  tunnels connect pair [--name NAME] [--service NAME=[HOST:]PORT]...
                                Pair with a Mac. Offers SSH if you name no service.
  tunnels connect forget [MAC]  Remove a pairing and its key
"""

func connectCommand(_ args: [String]) -> Never {
    #if os(Linux)
    switch args.first {
    case "pair"?: connectPair(Array(args.dropFirst()))
    case "forget"?: connectForget(Array(args.dropFirst()))
    case "help"?, "--help"?, "-h"?:
        print(connectHelp)
        exit(0)
    default:
        fail(connectHelp, code: 2)
    }
    #else
    fail("Pairing with a Mac is for Linux computers. On this Mac, open Tunnels to let other computers connect.")
    #endif
}

#if os(Linux)
private func connectPair(_ args: [String]) -> Never {
    var services: [ConnectService] = [], name = ProcessInfo.processInfo.hostName
    var i = 0
    if args.contains(where: { $0.hasPrefix("tunnels1-") }) {
        fail("Don't put the invitation in the command: it is in your shell's history now. Make a new one on the Mac, run tunnels connect pair, and paste it when asked.", code: 2)
    }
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

    let text = readHidden("Paste the invitation from your Mac (it stays hidden): ")
    guard let invitation = try? Invitation(text: text) else { fail(Wording.notAnInvitation) }
    print("""

    Mac         \(invitation.host) port \(invitation.port)
    Mac's key   \(Pairing.fingerprint(of: invitation.hostKey).map(HostKeys.grouped) ?? "?")
                Taken from the invitation. Anything else is refused.

    The Mac may then use this on this computer, and nothing else:
    """)
    for s in services {
        print("  \(SafeText.line(s.name))  \(s.host):\(s.port)" + (s.isLocal ? "" : "   ← another machine, reached through this one"))
    }
    print("\nGo on? Type yes: ", terminator: "")
    fflush(stdout)
    guard readLine()?.trimmingCharacters(in: .whitespaces).lowercased() == "yes" else { print("Nothing was changed."); exit(1) }

    do {
        let mac = try Pairing().pair(with: invitation, name: name, services: services) { fingerprint in
            print("\nNow approve this computer on your Mac. Compare this key:\n\n  \(HostKeys.grouped(fingerprint))\n")
            fflush(stdout)
        }
        print("✓ Paired with \(SafeText.line(mac.name)).")
        for s in mac.services {
            print("  \(SafeText.line(s.service.name)): " + (s.localPort == 0 ? "not allowed by the Mac" : "localhost:\(s.localPort) on the Mac"))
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

private func connectForget(_ args: [String]) -> Never {
    do {
        let macs = try ConnectStore().load().macs
        if macs.isEmpty { fail("This computer isn't paired with a Mac.") }
        let wanted = args.first?.lowercased()
        let found = macs.filter { wanted == nil || $0.name.lowercased() == wanted }
        guard found.count == 1, let mac = found.first else {
            fail("Say which one: " + macs.map { SafeText.line($0.name) }.joined(separator: ", "))
        }
        print("Remove the pairing with \(SafeText.line(mac.name)) and its key? Type yes: ", terminator: "")
        fflush(stdout)
        guard readLine()?.trimmingCharacters(in: .whitespaces).lowercased() == "yes" else { print("Nothing was changed."); exit(1) }
        try Pairing().forget(mac.id)
        print("Removed. Also revoke this computer on the Mac.")
        exit(0)
    } catch {
        fail(Wording.connectSettings(error))
    }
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
#endif
