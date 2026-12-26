import Foundation

/// AI agents (Claude Code, Cursor…) reach Tunnels through `tunnels mcp`.
/// They may list tunnels and pause them freely, but starting a tunnel waits
/// for the person to allow it, once or always for that project, and
/// sharing a port to the internet asks every time. Agents never see keys,
/// and every login rule applies as usual.
public final class AgentGate: @unchecked Sendable {
    public enum Action: Codable, Equatable, Sendable {
        case start(String)
        /// A port on this computer, to the internet through the free relay.
        case share(Int)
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
            }
        }

        /// The same thing as a command, shown on the card.
        public var command: String {
            switch action {
            case .start(let n): return "tunnels start \(shellQuote(n)) (via tunnels mcp)"
            case .share(let p): return "tunnels share --relay \(p) --for 1h (via tunnels mcp)"
            }
        }

        public var canAlwaysAllow: Bool { if case .start = action { return true }; return false }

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
        allowances = file.flatMap { try? Data(contentsOf: $0) }.flatMap { try? JSONDecoder().decode(Allowances.self, from: $0) } ?? Allowances()
    }

    public var currentAllowances: Allowances { lock.lock(); defer { lock.unlock() }; return allowances }

    /// What a window shows: the questions, and what no longer asks.
    public struct State: Codable, Equatable, Sendable {
        public var waiting: [Request]
        /// Tunnel names per folder.
        public var allowed: [String: [String]]
        public init(waiting: [Request] = [], allowed: [String: [String]] = [:]) {
            self.waiting = waiting
            self.allowed = allowed
        }
    }

    public var state: State { State(waiting: waiting, allowed: currentAllowances.projects) }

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
            finish(r, allowed: true)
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
        finish(r, allowed: a != .deny)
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

    private func finish(_ r: Request, allowed: Bool) {
        let result: (Status, String?)
        if allowed {
            let out: (ok: Bool, message: String) = perform?(r) ?? (false, "Tunnels can't do that here.")
            result = (out.ok ? .allowed : .denied, out.message)
        } else {
            result = (.denied, "The person said no to \(r.what).")
        }
        lock.lock()
        results[r.id] = result
        lock.unlock()
    }

    /// Call with the lock held.
    private func expireOld() {
        let t = now()
        for (id, r) in pending where t.timeIntervalSince(r.created) > timeout {
            pending[id] = nil
            results[id] = (.expired, "Nobody answered within \(Int(timeout)) seconds, so nothing was started.")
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
