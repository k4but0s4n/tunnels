import Foundation

/// AI agents (Claude Code, Cursor…) reach Tunnels through `tunnels mcp`.
/// They may list tunnels and pause them freely, but starting a tunnel waits
/// for the person to allow it, once or always for that project, and
/// sharing a port to the internet asks every time. Agents never see keys,
/// and every login rule applies as usual. They may also suggest a new tunnel:
/// the person gets the filled-in form, checks it and chooses the key.
public final class AgentGate: @unchecked Sendable {
    public enum Action: Codable, Equatable, Sendable {
        case start(String)
        /// A port on this computer, to the internet through the free relay.
        case share(Int)
        case suggest(Suggestion)

        public var isSuggestion: Bool { if case .suggest = self { return true }; return false }
    }

    /// A tunnel an agent would like. It never says which key.
    public struct Suggestion: Codable, Equatable, Hashable, Sendable {
        public var name: String
        public var host: String
        public var user: String
        public var sshPort: Int
        /// The service: where it is, seen from the server.
        public var target: String
        public var port: Int
        public var localPort: Int
        /// Why, in the agent's words.
        public var reason: String

        public init(name: String, host: String, user: String = "", sshPort: Int = 22, target: String = "localhost", port: Int, localPort: Int? = nil, reason: String = "") {
            self.name = name
            self.host = host
            self.user = user
            self.sshPort = sshPort
            self.target = target
            self.port = port
            self.localPort = localPort ?? port
            self.reason = reason
        }

        /// For the form: paused, and without a key.
        public var tunnel: Tunnel {
            var t = Tunnel(name: name, host: host, port: sshPort, user: user, keyPath: "", forwards: [.local(localPort, to: target, port)])
            t.paused = true
            return t
        }

        /// What is wrong with it, whatever the key will be.
        public func problem(others: [Tunnel]) -> String? {
            let all = [name, host, user, target]
            if all.contains(where: { $0.count > 200 || $0.unicodeScalars.contains { $0.value < 32 || $0.value == 127 } }) { return "That isn't a name Tunnels can show." }
            // The person fills in the key, and the user when it isn't known. No
            // name is looked up before they agree.
            var t = tunnel
            if user.isEmpty { t.user = "user" }
            return TunnelValidator.validate(t, others: others, checkSystem: false).first { !$0.isWarning }?.message
        }
    }

    public struct Request: Codable, Equatable, Sendable, Identifiable {
        public var id: String
        /// "Claude Code", "Cursor"
        public var client: String
        public var action: Action
        /// The folder the agent works in.
        public var directory: String
        public var created: Date

        /// "start “Staging DB”" or "share port 3000 to the internet"
        public var what: String {
            switch action {
            case .start(let n): return "start “\(n)”"
            case .share(let p): return "share port \(p) to the internet"
            case .suggest(let s): return "add the tunnel “\(s.name)” to \(s.host)"
            }
        }

        /// The same thing as a command, shown on the card.
        public var command: String {
            switch action {
            case .start(let n): return "tunnels start \(shellQuote(n)) (via tunnels mcp)"
            case .share(let p): return "tunnels share --relay \(p) --for 1h (via tunnels mcp)"
            case .suggest(let s):
                let who = (s.user.isEmpty ? "" : s.user + "@") + s.host
                return "tunnels add \(shellQuote(s.name)) -- ssh " + (s.sshPort == 22 ? "" : "-p \(s.sshPort) ") + "-L \(s.localPort):\(s.target):\(s.port) \(shellQuote(who))"
            }
        }

        public var canAlwaysAllow: Bool { if case .start = action { return true }; return false }

        public var isSuggestion: Bool { action.isSuggestion }

        public init(id: String = UUID().uuidString, client: String, action: Action, directory: String, created: Date = Date()) {
            self.id = id
            self.client = client
            self.action = action
            self.directory = directory
            self.created = created
        }
    }

    public enum Answer: String, Codable, Sendable { case once, always, deny }

    public enum Status: Equatable, Sendable {
        case waiting
        case allowed
        case denied
        /// Nobody answered in time.
        case expired
    }

    /// How long a question waits for the person.
    public var timeout: TimeInterval = 120
    /// Called (on any thread) when a new question needs the person.
    public var onAsk: ((Request) -> Void)?
    /// Called (on any thread) when a question came or was answered, or an
    /// "always allow" was taken back. One that nobody answers just goes.
    public var onChange: (() -> Void)?
    /// Runs an allowed action; returns a message for the agent.
    public var perform: ((Request) -> (ok: Bool, message: String))?

    private let lock = NSLock()
    private var pending: [String: Request] = [:]
    private var results: [String: (Status, String?)] = [:]
    private var allowances: Allowances
    private let file: URL?
    private var log: Log
    private let logFile: URL?
    private let now: () -> Date

    /// "Always allow in this project": tunnel names per folder.
    public struct Allowances: Codable, Equatable, Sendable {
        public var projects: [String: [String]] = [:]
        public init() {}
        public func allows(_ r: Request) -> Bool {
            guard case .start(let name) = r.action else { return false }
            return projects[r.directory]?.contains(name) ?? false
        }
    }

    public static var defaultFile: URL { AppPaths.directory.appendingPathComponent("agents.json") }

    public init(file: URL? = AgentGate.defaultFile, now: @escaping () -> Date = Date.init) {
        self.file = file
        self.now = now
        logFile = file.map { URL(fileURLWithPath: $0.deletingPathExtension().path + "-lately.json") }
        log = logFile.flatMap { try? Data(contentsOf: $0) }.flatMap { try? JSONDecoder().decode(Log.self, from: $0) } ?? Log()
        allowances = file.flatMap { try? Data(contentsOf: $0) }.flatMap { try? JSONDecoder().decode(Allowances.self, from: $0) } ?? Allowances()
    }

    public var currentAllowances: Allowances { lock.lock(); defer { lock.unlock() }; return allowances }

    /// What a window shows: the questions, and what no longer asks.
    public struct State: Codable, Equatable, Sendable {
        public var waiting: [Request]
        /// Tunnel names per folder.
        public var allowed: [String: [String]]
        /// What agents asked for, and when each was here. Nil from an older
        /// service.
        public var log: Log?
        public init(waiting: [Request] = [], allowed: [String: [String]] = [:], log: Log? = nil) {
            self.waiting = waiting
            self.allowed = allowed
            self.log = log
        }
    }

    public var state: State { State(waiting: waiting, allowed: currentAllowances.projects, log: currentLog) }

    // MARK: Lately

    /// What agents did here. It stays on this computer.
    public struct Log: Codable, Equatable, Sendable {
        public struct Entry: Codable, Equatable, Sendable, Identifiable {
            public enum Outcome: String, Codable, Sendable { case always, once, denied, expired, failed }
            public var id: String
            public var client: String
            public var action: Action
            public var directory: String
            public var outcome: Outcome
            public var date: Date
        }
        public struct Visit: Codable, Equatable, Sendable {
            public var date: Date
            public var directory: String
        }
        /// Newest first.
        public var entries: [Entry] = []
        /// The last time each agent used Tunnels, by its name.
        public var seen: [String: Visit] = [:]
        public init() {}
    }

    static let logLimit = 50

    public var currentLog: Log { lock.lock(); defer { lock.unlock() }; return log }

    /// An agent used one of the tools, also one that doesn't ask.
    public func saw(_ client: String, directory: String) {
        guard !client.isEmpty else { return }
        lock.lock()
        // Once a minute is enough to say "today, in ~/code/acme".
        let old = log.seen[client]
        let fresh = old == nil || old?.directory != directory || now().timeIntervalSince(old!.date) > 60
        if fresh {
            log.seen[client] = Log.Visit(date: now(), directory: directory)
            if log.seen.count > 20, let last = log.seen.min(by: { $0.value.date < $1.value.date }) { log.seen[last.key] = nil }
            saveLog()
        }
        lock.unlock()
        if fresh { onChange?() }
    }

    /// Call with the lock held.
    private func note(_ r: Request, _ o: Log.Entry.Outcome) {
        log.entries.insert(Log.Entry(id: r.id, client: r.client, action: r.action, directory: r.directory, outcome: o, date: now()), at: 0)
        log.entries.removeLast(max(0, log.entries.count - Self.logLimit))
        saveLog()
    }

    private func saveLog() {
        guard let logFile, let d = try? JSONEncoder().encode(log) else { return }
        try? AppPaths.writePrivate(d, to: logFile)
    }

    /// Questions waiting for the person, oldest first.
    public var waiting: [Request] {
        lock.lock(); defer { lock.unlock() }
        expireOld()
        return pending.values.sorted { $0.created < $1.created }
    }

    /// An agent asks. Returns the question's id; an action already allowed
    /// runs at once.
    public func ask(client: String, action: Action, directory: String) -> String {
        let r = Request(id: UUID().uuidString, client: client.isEmpty ? "An AI agent" : client, action: action,
                        directory: directory, created: now())
        lock.lock()
        let allowed = allowances.allows(r)
        if !allowed { pending[r.id] = r }
        lock.unlock()
        if allowed {
            finish(r, .always)
            onChange?()
        } else {
            onAsk?(r)
            onChange?()
        }
        return r.id
    }

    /// Where a question stands, and the message for the agent once done.
    public func status(_ id: String) -> (Status, String?) {
        lock.lock(); defer { lock.unlock() }
        expireOld()
        if pending[id] != nil { return (.waiting, nil) }
        return results[id] ?? (.expired, "Tunnels doesn't know that request.")
    }

    /// The person's answer.
    @discardableResult
    public func answer(_ id: String, _ a: Answer) -> Bool {
        lock.lock()
        // The start of an id is enough (`tunnels agents` shows 8 characters).
        let matches = pending.keys.filter { $0 == id || (id.count >= 6 && $0.lowercased().hasPrefix(id.lowercased())) }
        guard matches.count == 1, let r = pending.removeValue(forKey: matches[0]) else { lock.unlock(); return false }
        if a == .always, r.canAlwaysAllow, case .start(let name) = r.action {
            var names = allowances.projects[r.directory] ?? []
            if !names.contains(name) { names.append(name) }
            allowances.projects[r.directory] = names
            save()
        }
        lock.unlock()
        finish(r, a == .deny ? .denied : a == .always && r.canAlwaysAllow ? .always : .once)
        onChange?()
        return true
    }

    /// Takes back every "always allow", or those of one folder.
    public func forgetAllowances(in directory: String? = nil) {
        lock.lock()
        if let directory { allowances.projects[directory] = nil } else { allowances = Allowances() }
        save()
        lock.unlock()
        onChange?()
    }

    private func finish(_ r: Request, _ how: Log.Entry.Outcome) {
        let result: (Status, String?)
        if how != .denied {
            let out: (ok: Bool, message: String) = perform?(r) ?? (false, "Tunnels can't do that here.")
            result = (out.ok ? .allowed : .denied, out.message)
        } else {
            result = (.denied, "The person said no to \(r.what).")
        }
        lock.lock()
        results[r.id] = result
        note(r, how != .denied && result.0 == .denied ? .failed : how)
        lock.unlock()
    }

    /// Call with the lock held.
    private func expireOld() {
        let t = now()
        for (id, r) in pending where t.timeIntervalSince(r.created) > timeout {
            pending[id] = nil
            results[id] = (.expired, "Nobody answered within \(Int(timeout)) seconds, so nothing was \(r.isSuggestion ? "added" : "started").")
            note(r, .expired)
        }
    }

    /// Call with the lock held.
    private func save() {
        guard let file else { return }
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let d = try? enc.encode(allowances) { try? AppPaths.writePrivate(d, to: file) }
    }
}

extension AgentGate.Status {
    public var word: String {
        switch self {
        case .waiting: return "waiting"
        case .allowed: return "allowed"
        case .denied: return "denied"
        case .expired: return "expired"
        }
    }
}
