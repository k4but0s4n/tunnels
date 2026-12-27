import Foundation

/// What an AI is told about one tunnel that has a problem. Exactly this text is
/// shown before it is sent.
public struct AIReport: Sendable {
    /// What Tunnels knows, from the app or from the service.
    public struct Facts: Sendable {
        public var tunnel: Tunnel
        public var state: TunnelState
        public var lastProblem: String?
        public var log: [String]
        /// What is wrong with the service behind it, when it is checked.
        public var service: String?
        /// When the service answered last.
        public var answered: Date?
        public var logins: LoginBudget?
        /// Set when this is about a computer that uses this one, and not
        /// about a tunnel.
        public var computer: Computer?
        /// Set when this is about one request to a shared link.
        public var request: ShareInspector.Exchange?

        /// What matters between two computers under Connect.
        public struct Computer: Equatable, Sendable {
            /// It is being paired; otherwise it was before.
            public var pairing: Bool
            /// Whether its address is on a network that this computer is on
            /// now. Nil for a name or a public address: nobody can tell.
            public var sameNetwork: Bool?
            public init(pairing: Bool, sameNetwork: Bool?) {
                self.pairing = pairing
                self.sameNetwork = sameNetwork
            }
        }

        public init(tunnel: Tunnel, state: TunnelState, lastProblem: String? = nil, log: [String] = [], service: String? = nil, answered: Date? = nil, logins: LoginBudget? = nil) {
            self.tunnel = tunnel
            self.state = state
            self.lastProblem = lastProblem
            self.log = log
            self.service = service
            self.answered = answered
            self.logins = logins
        }

        /// From "get", as the Linux window and the command have it.
        public init(_ d: TunnelDetails) {
            self.init(tunnel: d.tunnel, state: d.state, lastProblem: d.lastProblem, log: d.log,
                      service: d.service.flatMap { ["Service answers", "Checking the service…"].contains($0) ? nil : $0 }, answered: d.answered, logins: d.logins)
        }

        /// A computer that uses this one and can't be reached.
        public init(_ s: ConnectStatus, _ m: ConnectFile.PairedMac, networks: [LocalNetwork] = LocalNetwork.list(), now: Date = Date()) {
            let state: TunnelState
            switch s.state {
            case "up": state = .up(since: s.upSince.map { Date(timeIntervalSince1970: $0) } ?? now)
            case "failed": state = .failed(message: s.problem ?? "")
            case "waiting": state = .waiting(until: now, reason: .retry)
            case "offline": state = .offline
            case "paused": state = .paused
            default: state = .connecting
            }
            let t = Tunnel(id: m.id, name: m.name, host: m.host, port: m.port, user: Pairing.connectUser, keyPath: "", forwards: [])
            self.init(tunnel: t, state: state, lastProblem: s.problem, log: s.log ?? [], logins: s.logins)
            computer = Computer(pairing: false, sameNetwork: LocalNetwork.has(t.host, networks))
        }

        /// A pairing that failed. The invitation is not in here: only where it
        /// led, and what ssh said.
        public init(pairing p: Pairing.Problem, host: String, port: Int, said: [String], networks: [LocalNetwork] = LocalNetwork.list()) {
            let t = Tunnel(name: "", host: host, port: port, user: Pairing.user, keyPath: "", forwards: [])
            self.init(tunnel: t, state: .failed(message: Wording.pairing(p)), lastProblem: Wording.pairing(p), log: said)
            computer = Computer(pairing: true, sameNetwork: LocalNetwork.has(host, networks))
            strange = p == .notTheReceiver
        }
        /// Something else answered where the invitation led.
        var strange = false

        /// The tunnel is up and only what is behind it fails.
        public var isServiceDown: Bool { state.isUp && service != nil }
        /// Why ssh ended, as Tunnels itself reads it. Nil while it is up, or without a log.
        var reason: ExitReason? {
            guard !state.isUp, !log.isEmpty else { return nil }
            let last = log.suffix(8).map { AIReport.split($0).text }
            return FailureClassifier.classify(lines: last, authenticated: last.contains(where: FailureClassifier.isAuthenticatedLine), exitCode: 255)
        }
        /// The identity is new or changed: Tunnels says what to do, not an AI.
        var isIdentity: Bool {
            if strange { return true }
            if computer != nil { switch reason { case .hostKeyChanged?, .hostKeyUnknown?: return true; default: return false } }
            guard case .failed(let m) = state else { return false }
            return m == Wording.hostKeyUnknown(tunnel) || m == Wording.hostKeyChanged(tunnel)
        }
        /// The server says that nothing listens there: ssh itself is fine.
        var isPortClosed: Bool { state.isUp && log.contains { $0.contains("open failed: connect failed: Connection refused") } }

        /// Something is wrong that can be explained.
        public var hasProblem: Bool {
            if computer != nil { return !state.isUp && state != .paused && lastProblem != nil }
            switch state {
            case .failed: return true
            case .waiting(_, let r): return r != .retry || lastProblem != nil
            case .up: return service != nil
            default: return lastProblem != nil && !state.isUp && state != .paused
            }
        }
    }

    public let facts: Facts
    /// As it is sent; the person may change it.
    public var text: String
    public let mask: AIMask

    /// The last lines matter; the ones before only fill up a small model.
    static let logLines = 40

    public init(_ f: Facts, tunnels: [Tunnel], replaceNames: Bool = true, environment e: Diagnostics.Environment, now: Date = Date(), home: String = NSHomeDirectory()) {
        facts = f
        let t = f.tunnel
        var mask = AIMask(tunnels.contains { $0.id == t.id } ? tunnels : [t] + tunnels, first: t.id, on: replaceNames, home: home)
        var out = [Wording.AI.need(f), "", "Tunnels \(e.appVersion) · \(Self.system(e.macOS)) · \(Self.shortSSH(e.ssh))"]
        if f.computer == nil { out.append("Tunnel: \(t.name)") } else if !t.name.isEmpty { out.append("Computer: \(t.name)") }
        var state = Wording.AI.state(f.state, now: now)
        // When, is not known here.
        if f.computer != nil, case .waiting = f.state { state = "waiting, and tries again by itself" }
        if f.isServiceDown { state += ", service check failing" }
        out.append("State: " + state)
        if let p = Wording.AI.problem(of: f) { out.append("Problem: " + p) }
        if let c = f.computer {
            out += Wording.AI.computer(c, t)
        } else {
            out.append("Server: \(t.user.isEmpty ? "" : t.user + "@")\(t.host), port \(t.port)")
            out.append(t.agent.map { "Key: in \($0.agentName)" } ?? "Key: a file" + (TunnelValidator.keyProblem(t.keyPath) == nil ? "" : ", missing or unreadable"))
            for j in t.jumpChain { out.append("Through: \(j.user.isEmpty ? "" : j.user + "@")\(j.host), port \(j.port)") }
            for w in t.forwards { out.append("Forward: " + Wording.AI.forward(w)) }
        }
        if let c = t.healthCheck, f.state.isUp {
            if let a = f.answered { out.append("Service check: last answered " + Wording.AI.time(a)) } else if let s = f.service { out.append("Service check: \(c.kind.rawValue), " + s) }
        }
        if let l = f.logins { out.append("Logins to \(f.computer == nil ? "the server" : "it") in the last 10 minutes: \(l.used) of \(l.limit)") }
        let log = Self.short(f.log)
        out.append("")
        out.append(contentsOf: log.isEmpty ? ["No output from ssh yet."] : log)
        text = mask.hide(out.map { SafeText.line($0, limit: 400) }.joined(separator: "\n"))
        self.mask = mask
    }

    /// For a text that is made elsewhere, with nothing of a tunnel in it.
    init(_ f: Facts, text: String) {
        facts = f
        self.text = text
        mask = AIMask([], on: false)
    }

    /// "Version 27.2 (Build 26B123)", as a Mac says it → "macOS 27.2"
    static func system(_ v: String) -> String {
        guard v.hasPrefix("Version ") else { return v }
        return "macOS " + v.dropFirst(8).prefix { $0 != " " }
    }

    /// "OpenSSH_9.6p1 Ubuntu-3ubuntu13, OpenSSL 3.0.13" → "OpenSSH 9.6"
    static func shortSSH(_ v: String) -> String {
        guard let r = v.range(of: #"OpenSSH_[0-9.]+"#, options: .regularExpression) else { return "ssh" }
        return v[r].replacingOccurrences(of: "_", with: " ")
    }

    /// The end of the log, with the same line again and again said once.
    static func short(_ log: [String]) -> [String] {
        var out: [String] = [], i = 0
        while i < log.count {
            let text = split(log[i]).text
            var n = 1
            while i + n < log.count, split(log[i + n]).text == text { n += 1 }
            out += log[i..<(i + min(n, 2))].map { l in let p = split(l); return p.time.isEmpty ? p.text : p.time + "  " + p.text }
            if n > 2 { out.append("         … \(n - 2) more like this") }
            i += n
        }
        return out.suffix(logLines)
    }

    /// "09:58:04 channel 2: …" → its time and its words.
    static func split(_ line: String) -> (time: String, text: String) {
        guard let r = line.range(of: #"^\d{1,2}:\d\d:\d\d +"#, options: .regularExpression) else { return ("", line) }
        return (line[r].trimmingCharacters(in: .whitespaces), String(line[r.upperBound...]))
    }
}
