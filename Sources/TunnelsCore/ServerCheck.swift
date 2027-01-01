import Foundation

// How a server lets people in, and how it encrypts, found out with one
// connection that never logs in: ssh agrees on the encryption, the server
// shows its identity and says which ways to log in it takes, and ssh ends.
// No key and no password is offered.

/// How a connection's keys are agreed on. What is recorded today could be read
/// later if only this part is weak.
public enum KeyExchange: String, Codable, Sendable {
    /// ML-KEM, NIST's standard, together with an elliptic curve.
    case standard
    /// sntrup761: also made to stand up to a quantum computer, but not a
    /// standard of NIST's.
    case other
    case classical

    public init(_ name: String) {
        let n = name.lowercased()
        self = n.contains("mlkem") ? .standard : n.hasPrefix("sntrup") ? .other : .classical
    }
    public var isPostQuantum: Bool { self != .classical }

    /// "ML-KEM-768 with X25519"
    public static func words(_ name: String) -> String {
        let n = name.lowercased()
        if n.hasPrefix("mlkem768x25519") { return "ML-KEM-768 with X25519" }
        if n.hasPrefix("mlkem768nistp256") { return "ML-KEM-768 with P-256" }
        if n.hasPrefix("mlkem1024nistp384") { return "ML-KEM-1024 with P-384" }
        if n.hasPrefix("sntrup761x25519") { return "sntrup761 with X25519" }
        if n.hasPrefix("curve25519") { return "X25519" }
        for p in ["256", "384", "521"] where n.hasPrefix("ecdh-sha2-nistp" + p) { return "ECDH with P-" + p }
        if n.hasPrefix("diffie-hellman") { return "Diffie-Hellman" }
        return SafeText.line(name, limit: 40)
    }
}

/// "OpenSSH_8.4p1 Debian-5+deb11u3", as a server introduces itself.
public struct ServerSoftware: Codable, Equatable, Sendable {
    public var text: String
    public init(_ text: String) { self.text = SafeText.line(text, limit: 80) }

    /// OpenSSH's version: (8, 4). Nil for other software.
    public var openSSH: (major: Int, minor: Int)? {
        guard let r = text.range(of: "OpenSSH_") else { return nil }
        let p = text[r.upperBound...].prefix { $0.isNumber || $0 == "." }.split(separator: ".").compactMap { Int($0) }
        return p.first.map { ($0, p.count > 1 ? p[1] : 0) }
    }
    public func isAtLeast(_ major: Int, _ minor: Int) -> Bool? { openSSH.map { $0 >= (major, minor) } }

    /// "OpenSSH 8.4", or its own words.
    public var name: String {
        if let v = openSSH { return "OpenSSH \(v.major).\(v.minor)" }
        if text.lowercased().hasPrefix("dropbear") { return "Dropbear" + (text.split(separator: "_").dropFirst().first.map { " " + $0 } ?? "") }
        return text.isEmpty ? "Unknown" : text
    }

    public enum System: Equatable, Sendable {
        case debian(Int), ubuntu(String), raspberryPi(Int)
        public var name: String {
            switch self {
            case .debian(let v): return "Debian \(v)"
            case .ubuntu(let v): return "Ubuntu \(v)"
            case .raspberryPi(let v): return "Raspberry Pi OS \(v)"
            }
        }
    }

    /// The system, where its OpenSSH says so. Only Debian, Ubuntu and what is
    /// made from them do, and only a version that came with one release.
    public var system: System? {
        guard let v = openSSH else { return nil }
        if let r = text.range(of: #"[+~]deb(\d+)u"#, options: .regularExpression), let n = Int(text[r].filter(\.isNumber)) {
            return text.contains("Raspbian") ? .raspberryPi(n) : .debian(n)
        }
        if text.contains("Ubuntu") {
            let all = ["7.2": "16.04", "7.6": "18.04", "8.2": "20.04", "8.9": "22.04", "9.6": "24.04", "10.2": "26.04"]
            return all["\(v.major).\(v.minor)"].map(System.ubuntu)
        }
        if text.contains("Debian") || text.contains("Raspbian") {
            let all = ["7.9": 10, "8.4": 11, "9.2": 12, "10.0": 13]
            return all["\(v.major).\(v.minor)"].map { text.contains("Raspbian") ? .raspberryPi($0) : .debian($0) }
        }
        return nil
    }
}

/// What one look at a server found.
public struct ServerCheck: Codable, Equatable, Sendable {
    public enum Identity: String, Codable, Sendable {
        /// As in known_hosts; not there yet; another one than there.
        case known, new, changed
    }

    public var at: Date
    public var software: ServerSoftware
    /// What this computer and the server agreed on.
    public var exchange: String
    /// All that the server can do.
    public var offers: [String]
    public var hostKey: String
    public var fingerprint: String
    public var identity: Identity
    /// publickey, password, keyboard-interactive…
    public var logins: [String]

    public var encryption: KeyExchange { KeyExchange(exchange) }
    /// The best that the server can do.
    public var best: KeyExchange {
        let all = offers.map { KeyExchange($0) }
        return all.contains(.standard) ? .standard : all.contains(.other) ? .other : .classical
    }
    /// The server could do better than this computer's ssh can.
    public var heldBackHere: Bool { best == .standard && encryption != .standard }

    /// Anyone who guesses a password gets in. keyboard-interactive nearly
    /// always asks for one too.
    public var takesPasswords: Bool { logins.contains("password") || logins.contains("keyboard-interactive") }
    public var takesKeys: Bool { logins.contains("publickey") }

    public enum Problem: Error, Equatable, Sendable {
        /// No answer there.
        case unreachable
        /// It answered, and ended the connection before it said anything.
        case closed
        /// The two have no way to encrypt in common.
        case tooOld
        case notSSH
    }

    /// ssh's arguments. `-F none`, as for every other connection of Tunnels: a
    /// setting on this computer could hide what the server can do.
    static func arguments(host: String, port: Int, user: String, timeout: Int) -> [String] {
        ["-vv", "-F", "none", "-T", "-N", "-o", "BatchMode=yes", "-o", "PreferredAuthentications=none", "-o", "PubkeyAuthentication=no",
         "-o", "IdentityAgent=none", "-o", "ControlPath=none", "-o", "ProxyCommand=none",
         // Its identity is only looked at. It is compared with known_hosts
         // afterwards, and not written there.
         "-o", "StrictHostKeyChecking=no", "-o", "UserKnownHostsFile=/dev/null", "-o", "GlobalKnownHostsFile=/dev/null", "-o", "UpdateHostKeys=no",
         "-o", "ConnectTimeout=\(timeout)", "-o", "ConnectionAttempts=1", "-p", String(port), "-l", user.isEmpty ? "tunnels" : user, "--", host]
    }

    /// Connects once, and doesn't log in. Counts toward the login limit, so
    /// the caller asks `Supervisor.reserveConnection` first. Waits.
    public static func run(host: String, port: Int, user: String, ssh: String = SSHCommandBuilder.systemSSH, knownHosts: String = HostKeys.knownHostsPath,
                           timeout: Int = 8) -> Result<ServerCheck, Problem> {
        guard !host.isEmpty, !host.hasPrefix("-"), !user.hasPrefix("-"), (1...65535).contains(port),
              let p = Spawn.start(ssh, arguments(host: host, port: port, user: user, timeout: timeout), environment: ["SSH_AUTH_SOCK": nil, "LC_ALL": "C"]) else { return .failure(.unreachable) }
        // One that answers and then says nothing.
        if !p.wait(Double(timeout) * 2) { p.stop() }
        return parse(p.result().stderr).map { found in
            var c = found
            let known = HostKeys.knownFingerprints(host: host, port: port, file: knownHosts)
            c.identity = known.isEmpty ? .new : known.contains(c.fingerprint) ? .known : .changed
            return c
        }
    }

    /// From what `ssh -vv` says.
    static func parse(_ text: String, at: Date = Date()) -> Result<ServerCheck, Problem> {
        var software: String?, exchange: String?, key: [Substring] = [], logins: [String]?, offers: [String] = []
        var connected = false, theirs = false, none = false
        for raw in text.split(whereSeparator: \.isNewline) {
            guard let l = ["debug1: ", "debug2: "].first(where: { raw.hasPrefix($0) }).map({ raw.dropFirst($0.count) }) else {
                // The server decides what is in its messages; only ssh's own are looked at.
                if raw.hasPrefix("Unable to negotiate with ") { none = true }
                continue
            }
            func after(_ s: String) -> Substring? { l.hasPrefix(s) ? l.dropFirst(s.count) : nil }
            if l.hasPrefix("Connection established") { connected = true }
            if let r = l.range(of: "remote software version "), l.hasPrefix("Remote protocol version"), software == nil { software = String(l[r.upperBound...]) }
            if l.hasPrefix("local client KEXINIT") { theirs = false }
            if l.hasPrefix("peer server KEXINIT") { theirs = true }
            if theirs, offers.isEmpty, let k = after("KEX algorithms: ") {
                offers = k.split(separator: ",").prefix(64).map { SafeText.line(String($0), limit: 60) }.filter { !$0.hasPrefix("ext-info") && !$0.hasPrefix("kex-strict") }
            }
            if let k = after("kex: algorithm: "), exchange == nil { exchange = SafeText.line(String(k), limit: 60) }
            if let k = after("Server host key: "), key.isEmpty { key = k.split(separator: " ") }
            if let a = after("Authentications that can continue: "), logins == nil {
                logins = a.split(separator: ",").prefix(16).map { SafeText.line(String($0), limit: 40) }
            }
        }
        guard let software else { return .failure(connected ? (text.contains("banner") && !text.contains("closed by remote") ? .notSSH : .closed) : .unreachable) }
        guard let exchange, key.count >= 2 else { return .failure(none ? .tooOld : .closed) }
        return .success(ServerCheck(at: at, software: ServerSoftware(software), exchange: exchange, offers: offers, hostKey: SafeText.line(String(key[0]), limit: 60),
                                    fingerprint: SafeText.line(String(key[1]), limit: 60), identity: .new, logins: logins ?? []))
    }
}

// MARK: - What to do about old encryption

/// A way to better encryption, the best first.
public enum ServerRemedy: Equatable, Sendable {
    /// Nothing is wrong with the server: this computer's own ssh is older.
    case updateHere
    /// A newer release of its system. `through`: the one in between, which
    /// can't be left out.
    case upgradeSystem(from: String, to: String, through: String?, ssh: String)
    /// Its system isn't known, or has nothing newer yet.
    case updateSSH
    /// The server can do it, and its settings leave it out.
    case setting
    /// Through a server that can, and that Tunnels reaches already.
    case through(String)
    case vpn

    /// `newer`: servers that could be gone through.
    public static func ways(_ c: ServerCheck, newer: [String] = []) -> [ServerRemedy] {
        guard c.encryption != .standard else { return [] }
        if c.heldBackHere { return [.updateHere] }
        var all: [ServerRemedy] = []
        if c.software.isAtLeast(9, 9) == true {
            all.append(.setting)
        } else {
            switch c.software.system {
            case .debian(let v)? where v < 13:
                all.append(.upgradeSystem(from: "Debian \(v)", to: "Debian 13", through: v == 12 ? nil : v == 11 ? "Debian 12" : "Debian \(v + 1) and each one after it", ssh: "OpenSSH 10.0"))
            case .raspberryPi(let v)? where v < 13:
                // Its makers advise a new card instead of an upgrade in place.
                all.append(.upgradeSystem(from: "Raspberry Pi OS \(v)", to: "Raspberry Pi OS 13", through: nil, ssh: "OpenSSH 10.0"))
            case .ubuntu(let v)? where v != "26.04":
                all.append(.upgradeSystem(from: "Ubuntu \(v)", to: "Ubuntu 26.04", through: v == "24.04" ? nil : v == "22.04" ? "Ubuntu 24.04" : "each LTS release in between", ssh: "OpenSSH 10.2"))
            default: all.append(.updateSSH)
            }
        }
        return all + newer.prefix(3).map(ServerRemedy.through) + [.vpn]
    }
}
