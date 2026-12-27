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
            guard case .failed(let m) = state else { return false }
            return m == Wording.hostKeyUnknown(tunnel) || m == Wording.hostKeyChanged(tunnel)
        }
        /// The server says that nothing listens there: ssh itself is fine.
        var isPortClosed: Bool { state.isUp && log.contains { $0.contains("open failed: connect failed: Connection refused") } }

        /// Something is wrong that can be explained.
        public var hasProblem: Bool {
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
        var out = [Wording.AI.need(f), "", "Tunnels \(e.appVersion) · \(Self.system(e.macOS)) · \(Self.shortSSH(e.ssh))", "Tunnel: \(t.name)"]
        var state = Wording.AI.state(f.state, now: now)
        if f.isServiceDown { state += ", service check failing" }
        out.append("State: " + state)
        if let p = Wording.AI.problem(of: f) { out.append("Problem: " + p) }
        out.append("Server: \(t.user.isEmpty ? "" : t.user + "@")\(t.host), port \(t.port)")
        out.append(t.agent.map { "Key: in \($0.agentName)" } ?? "Key: a file" + (TunnelValidator.keyProblem(t.keyPath) == nil ? "" : ", missing or unreadable"))
        for j in t.jumpChain { out.append("Through: \(j.user.isEmpty ? "" : j.user + "@")\(j.host), port \(j.port)") }
        for w in t.forwards { out.append("Forward: " + Wording.AI.forward(w)) }
        if let c = t.healthCheck, f.state.isUp {
            if let a = f.answered { out.append("Service check: last answered " + Wording.AI.time(a)) } else if let s = f.service { out.append("Service check: \(c.kind.rawValue), " + s) }
        }
        if let l = f.logins { out.append("Logins to the server in the last 10 minutes: \(l.used) of \(l.limit)") }
        let log = Self.short(f.log)
        out.append("")
        out.append(contentsOf: log.isEmpty ? ["No output from ssh yet."] : log)
        text = mask.hide(out.map { SafeText.line($0, limit: 400) }.joined(separator: "\n"))
        self.mask = mask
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
