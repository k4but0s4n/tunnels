import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

public struct Problem: Equatable, Sendable {
    public var message: String
    /// Warnings do not block saving.
    public var isWarning: Bool
    public init(_ message: String, warning: Bool = false) {
        self.message = message
        self.isWarning = warning
    }
}

/// The checks made before saving a tunnel.
public enum TunnelValidator {
    /// An address or user name (the server's or a jump host's) that ssh could
    /// read as an option or as more than one word, or nil.
    static func loginProblem(_ t: Tunnel) -> String? {
        for h in [t.host] + t.jumpChain.map(\.host) {
            let trimmed = h.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("-") || trimmed.contains(where: \.isWhitespace) || SafeText.hasControl(h) {
                return "The address can't contain spaces or start with \u{201C}-\u{201D}."
            }
        }
        for u in [t.user] + t.jumpChain.map(\.user) where u.hasPrefix("-") || SafeText.hasControl(u) {
            return "The user name can't start with \u{201C}-\u{201D}."
        }
        return nil
    }

    /// - Parameters:
    ///   - others: the other saved tunnels (to catch two tunnels on one port).
    ///   - portsHeldByThisTunnel: local ports the tunnel being edited holds
    ///     right now, which are of course "in use".
    ///   - checkSystem: check ports, files and DNS for real (off in some tests).
    public static func validate(_ t: Tunnel, others: [Tunnel] = [], portsHeldByThisTunnel: Set<Int> = [],
                                checkSystem: Bool = true) -> [Problem] {
        var p: [Problem] = []
        if t.name.trimmingCharacters(in: .whitespaces).isEmpty { p.append(Problem("Give the tunnel a name.")) }
        if t.host.trimmingCharacters(in: .whitespaces).isEmpty { p.append(Problem("Enter the server's address.")) }
        if !(1...65535).contains(t.port) { p.append(Problem("The SSH port must be between 1 and 65535 (usually 22).")) }
        if t.user.trimmingCharacters(in: .whitespaces).isEmpty { p.append(Problem("Enter the user name to log in with.")) }
        if let problem = loginProblem(t) { p.append(Problem(problem)) }
        if t.forwards.isEmpty { p.append(Problem("Add at least one forward.")) }
        if let c = t.healthCheck {
            let localPorts = t.forwards.filter { $0.kind == .local }.map(\.listenPort)
            if localPorts.isEmpty {
                p.append(Problem("The service check needs a forward from \(Wording.here) to the server. Add one, or turn the check off."))
            } else if !localPorts.contains(c.port) {
                p.append(Problem("The service check must use one of this tunnel's ports on \(Wording.here) (\(localPorts.map(String.init).joined(separator: ", ")))."))
            }
        }

        var seenLocal = Set<Int>()
        let otherLocal = Set(others.filter { $0.id != t.id }.flatMap { $0.forwards.filter { $0.kind != .remote }.map(\.listenPort) })
        for f in t.forwards {
            if !(1...65535).contains(f.listenPort) { p.append(Problem("Port \(f.listenPort) is not a valid port (1 to 65535).")); continue }
            if f.kind != .dynamic {
                if f.targetHost.trimmingCharacters(in: .whitespaces).isEmpty { p.append(Problem("\(Wording.describe(f)): enter where the traffic goes.")) }
                if !(1...65535).contains(f.targetPort) { p.append(Problem("Target port \(f.targetPort) is not a valid port (1 to 65535).")) }
            }
            if f.kind == .remote {
                if f.needsGatewayPorts { p.append(Problem(Wording.gatewayPortsWarning, warning: true)) }
                continue
            }
            if !seenLocal.insert(f.listenPort).inserted {
                p.append(Problem("Local port \(f.listenPort) is used twice in this tunnel."))
            } else if otherLocal.contains(f.listenPort) {
                p.append(Problem("Local port \(f.listenPort) is already used by another tunnel."))
            } else if checkSystem && !portsHeldByThisTunnel.contains(f.listenPort) && !isLocalPortFree(f.listenPort) {
                let taken = otherLocal.union(t.forwards.filter { $0.kind != .remote }.map(\.listenPort))
                p.append(Problem(Wording.localPortBusy(f.listenPort, owner: PortOwner.lookup(f.listenPort),
                                                       suggestion: PortOwner.nextFreePort(after: f.listenPort, taken: taken))))
            }
        }

        if t.onDemand != nil {
            if t.demandForwards.isEmpty {
                p.append(Problem("On demand needs a forward from \(Wording.here) or a SOCKS proxy. A reverse forward alone has nothing to wait for."))
            } else if t.forwards.contains(where: { $0.kind == .remote }) {
                p.append(Problem("On demand: the reverse forward is open only while something uses the tunnel's other ports.", warning: true))
            }
            if t.healthCheck != nil {
                p.append(Problem("The service check would keep an on-demand tunnel connected all the time. Turn one of them off."))
            }
        }
        for f in t.forwards where f.publicURL != nil {
            let u = f.publicURL!.lowercased()
            if f.kind != .remote {
                p.append(Problem("Only a reverse forward can have a public address."))
            } else if !(u.hasPrefix("https://") || u.hasPrefix("http://")) || URL(string: f.publicURL!)?.host == nil {
                p.append(Problem("Write the public address as https://share.example.net (or http://server:port for a direct share)."))
            } else if f.needsGatewayPorts && u.hasPrefix("http://") {
                p.append(Problem("Shared directly: plain HTTP, and anyone who finds the address can open it. Share through a web server for HTTPS.", warning: true))
            }
        }
        if let pw = t.sharePassword {
            let shared = t.forwards.filter { $0.kind == .remote }
            if shared.count != 1 {
                p.append(Problem("A password works on a share with one reverse forward."))
            } else if !["localhost", "127.0.0.1", "::1"].contains(shared[0].targetHost.lowercased()) {
                p.append(Problem("A password works when the shared port is on \(Wording.here) (localhost)."))
            }
            if pw.isEmpty {
                p.append(Problem("Type a password, or turn the password off."))
            } else if pw.count < 8 {
                p.append(Problem("A password under 8 characters is easy to guess.", warning: true))
            }
        }
        if let id = t.shareRelay {
            if let relay = ShareRelay.named(id) {
                if t.forwards.count != 1 || t.forwards.first?.kind != .remote {
                    p.append(Problem("A share through \(relay.name) has exactly one reverse forward."))
                }
                if t.jump != nil { p.append(Problem("A share through \(relay.name) can't go through a jump host.")) }
            } else {
                p.append(Problem("\(id) is not a relay Tunnels knows. Share through \(ShareRelay.defaultRelay.name) instead."))
            }
        }
        for j in t.jumpChain where j.host.trimmingCharacters(in: .whitespaces).isEmpty {
            p.append(Problem("Enter each jump host's address, or remove the empty hop."))
            break
        }
        for f in t.forwards where f.kind == .local {
            if let s = f.targetSocket, !Forward.isValidSocketPath(s) {
                p.append(Problem("A socket on the server is a full path such as /var/run/docker.sock, without spaces or “:”."))
            }
            if let n = f.localName {
                if !Forward.isValidLocalName(n) {
                    p.append(Problem("“\(n).localhost”: use lowercase letters, digits and hyphens only."))
                } else if others.flatMap({ $0.forwards }).contains(where: { $0.localName == n })
                            || t.forwards.filter({ $0.localName == n }).count > 1 {
                    p.append(Problem("\(n).localhost is already used by another forward."))
                }
            }
        }
        if let rule = t.networkRule, rule.networks.isEmpty {
            p.append(Problem("Add at least one Wi-Fi name to the network rule, or turn the rule off."))
        }

        if let k = t.agent, !k.isWellFormed {
            p.append(Problem("Choose the key to use from \(k.agentName)."))
        }
        if checkSystem {
            if let k = t.agent {
                if !AgentList.isSocket(k.socketPath) {
                    p.append(Problem(AgentList.Failure.noSocket(name: k.agentName, path: k.socket).description))
                }
            } else if let m = keyProblem(t.keyPath) { p.append(Problem(m)) }
            if let first = t.jumpChain.first {
                for j in t.jumpChain {
                    if let m = keyProblem(j.keyPath) { p.append(Problem("Jump host \(j.host): " + m)) }
                }
                // Only the first hop is looked up here; each later one is
                // reached from the hop before it.
                if !first.host.isEmpty && !resolves(first.host) {
                    p.append(Problem("The jump host \(first.host) could not be found. Check the name and your network."))
                }
                // The target is resolved by the jump host, not by this Mac.
            } else if !t.host.isEmpty && !resolves(t.host) {
                p.append(Problem("The server \(t.host) could not be found. Check the name and your network."))
            }
        }
        return p
    }

    public static func keyProblem(_ path: String) -> String? {
        if path.isEmpty { return "Choose the key file to log in with." }
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDir), !isDir.boolValue else {
            return "The key file \(path) does not exist. Pick it again."
        }
        guard FileManager.default.isReadableFile(atPath: path) else {
            return "The key file \(path) cannot be read. Check its permissions (chmod 600)."
        }
        if path.hasSuffix(".pub") {
            return "\((path as NSString).lastPathComponent) is the public half of the key. Pick the private key file (the same name without .pub)."
        }
        return nil
    }

    /// True if nothing listens on the port on this Mac's loopback.
    public static func isLocalPortFree(_ port: Int) -> Bool { isPortFree(port, on: "127.0.0.1") }

    static func isPortFree(_ port: Int, on address: String) -> Bool {
        #if os(Linux)
        let fd = socket(AF_INET, Int32(SOCK_STREAM.rawValue), 0)
        #else
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        #endif
        guard fd >= 0 else { return true }
        defer { close(fd) }
        var yes: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = in_port_t(UInt16(port).bigEndian)
        addr.sin_addr.s_addr = inet_addr(address)
        let r = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        return r == 0
    }

    /// True if the name resolves (may take a moment: call off the main thread).
    public static func resolves(_ host: String) -> Bool {
        var hints = addrinfo()
        #if os(Linux)
        hints.ai_socktype = Int32(SOCK_STREAM.rawValue)
        #else
        hints.ai_socktype = SOCK_STREAM
        #endif
        var res: UnsafeMutablePointer<addrinfo>?
        let h = host.hasPrefix("[") && host.hasSuffix("]") ? String(host.dropFirst().dropLast()) : host
        let r = getaddrinfo(h, nil, &hints, &res)
        if res != nil { freeaddrinfo(res) }
        return r == 0
    }

    /// True if this network's DNS blocks the name: a filter such as Pi-hole
    /// answers 0.0.0.0 for it, and a connection then ends at this computer.
    /// May take a moment.
    public static func isBlockedByDNS(_ host: String) -> Bool {
        var hints = addrinfo()
        #if os(Linux)
        hints.ai_socktype = Int32(SOCK_STREAM.rawValue)
        #else
        hints.ai_socktype = SOCK_STREAM
        #endif
        var res: UnsafeMutablePointer<addrinfo>?
        // An address that was typed is nobody's answer.
        guard host.contains(where: \.isLetter), !host.contains(":"), getaddrinfo(host, nil, &hints, &res) == 0 else { return false }
        defer { freeaddrinfo(res) }
        var found: [String] = [], next = res
        while let a = next {
            var name = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            if getnameinfo(a.pointee.ai_addr, a.pointee.ai_addrlen, &name, socklen_t(name.count), nil, 0, NI_NUMERICHOST) == 0 { found.append(String(cString: name)) }
            next = a.pointee.ai_next
        }
        return leadNowhere(found)
    }
    static func leadNowhere(_ addresses: [String]) -> Bool { !addresses.isEmpty && addresses.allSatisfy { ["0.0.0.0", "::", "::ffff:0.0.0.0"].contains($0) } }
}

/// Looks at a private key file without decrypting it.
public enum KeyInspector {
    /// True when the key file is protected by a passphrase.
    public static func isEncrypted(path: String) -> Bool {
        guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { return false }
        if text.contains("ENCRYPTED") { return true } // PEM / PKCS#8
        guard text.contains("BEGIN OPENSSH PRIVATE KEY") else { return false }
        let body = text.components(separatedBy: .newlines)
            .filter { !$0.hasPrefix("-----") }
            .joined()
        guard let data = Data(base64Encoded: body) else { return false }
        // "openssh-key-v1\0" then a length-prefixed cipher name.
        let magic = Array("openssh-key-v1".utf8) + [0]
        let bytes = [UInt8](data)
        guard bytes.count > magic.count + 4, Array(bytes[0..<magic.count]) == magic else { return false }
        let i = magic.count
        let len = Int(bytes[i]) << 24 | Int(bytes[i + 1]) << 16 | Int(bytes[i + 2]) << 8 | Int(bytes[i + 3])
        guard bytes.count >= i + 4 + len else { return false }
        let cipher = String(decoding: bytes[(i + 4)..<(i + 4 + len)], as: UTF8.self)
        return cipher != "none"
    }
}

/// Checks made just before each start, so a launch that is bound to fail
/// never costs a login attempt at the server.
public protocol Preflight: Sendable {
    /// Returns a plain-words problem, or nil when ssh may start.
    func check(_ t: Tunnel) -> String?
}

public struct StandardPreflight: Preflight {
    public init() {}
    public func check(_ t: Tunnel) -> String? {
        if let k = t.agent {
            if !k.isWellFormed { return "Choose the key to use from \(k.agentName) in the editor." }
            if let m = k.writeIdentityFile() { return m }
            if let m = AgentList.check(k) { return m }
        } else if let m = keyCheck(t.keyPath) { return m }
        for j in t.jumpChain { if let m = keyCheck(j.keyPath) { return "Jump host \(j.host): " + m } }
        return nil
    }

    func keyCheck(_ path: String) -> String? {
        if TunnelValidator.keyProblem(path) != nil { return Wording.keyMissing(path) }
        // A key with a passphrase that no agent holds would make ssh offer it
        // and fail: that costs a login at the server. Caught here, for free.
        if KeyInspector.isEncrypted(path: path) && !AgentCheck.keyIsUnlocked(path) {
            return Wording.keyNeedsAgent(path)
        }
        return nil
    }
}

/// Is a passphrase key usable without a prompt? macOS: in the agent, or
/// loadable from the Keychain. Linux: in the agent at $SSH_AUTH_SOCK (on
/// Omarchy, gcr-ssh-agent). Runs only local commands; nothing goes to the
/// server.
enum AgentCheck {
    static func keyIsUnlocked(_ path: String) -> Bool {
        guard let fp = fingerprint(path) else { return true } // can't tell: let ssh try
        if agentFingerprints().contains(fp) { return true }
        #if os(macOS)
        // Load keys whose passphrase is saved in the Keychain. Never prompts.
        _ = run("/usr/bin/ssh-add", ["--apple-load-keychain", "-q"])
        return agentFingerprints().contains(fp)
        #else
        return false
        #endif
    }

    static func fingerprint(_ path: String) -> String? {
        let pub = FileManager.default.fileExists(atPath: path + ".pub") ? path + ".pub" : path
        guard let out = run("/usr/bin/ssh-keygen", ["-l", "-E", "sha256", "-f", pub]) else { return nil }
        return out.split(separator: " ").dropFirst().first.map(String.init)
    }

    static func agentFingerprints() -> Set<String> {
        #if os(Linux)
        // No agent at all: nothing is unlocked.
        LocalAgent.useRunningAgent()
        guard let sock = ProcessInfo.processInfo.environment["SSH_AUTH_SOCK"], !sock.isEmpty,
              AgentList.isSocket(sock) else { return [] }
        #endif
        guard let out = run("/usr/bin/ssh-add", ["-l", "-E", "sha256"]) else { return [] }
        return Set(out.split(separator: "\n").compactMap { $0.split(separator: " ").dropFirst().first.map(String.init) })
    }

    /// stdout when the command exits 0. Never prompts: no askpass, no display.
    static func run(_ path: String, _ args: [String]) -> String? {
        guard let r = Spawn.run(path, args, environment: [
            "SSH_ASKPASS": nil, "SSH_ASKPASS_REQUIRE": "never", "DISPLAY": nil, "WAYLAND_DISPLAY": nil,
        ]) else { return nil }
        return r.status == 0 ? r.stdout : nil
    }
}

