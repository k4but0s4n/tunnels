import Foundation

/// Why an AI gave no answer. The words for each are in `Wording.ai`.
public enum AIProblem: Error, Equatable, Sendable {
    case cancelled
    /// No connection, or no answer in time.
    case unreachable
    /// It was asked, and Tunnels stopped waiting after these minutes.
    case slow(Int)
    /// Linux without the curl command.
    case noCurl
    /// The plan has no usage left, or the person set a limit for Tunnels.
    case limitReached
    /// Signed out, revoked, or a key that is not accepted.
    case signInAgain
    /// ChatGPT's owner did not allow Tunnels to use the plan.
    case planNotShared
    /// This account can't be used in other apps.
    case notEligible
    /// Busy or down for now.
    case busy
    /// It declined to answer.
    case declined
    /// It answered, but not in a way Tunnels can show.
    case unclear
    /// The model isn't there (any more).
    case noModel
    /// Grok Build still had tools it could use, so Tunnels stopped it.
    case toolsLeft
    /// Its program isn't installed, or isn't running.
    case notInstalled
    case keyring(String)
    /// Anything else, with the HTTP status.
    case refused(Int)
}

extension AIProblem {
    /// Nothing came back after `seconds`, of the `limit` it had. A computer
    /// that isn't there is given up long before.
    static func nothing(after seconds: TimeInterval, limit: Int) -> AIProblem { seconds >= Double(limit) - 1 ? .slow(max(1, limit / 60)) : .unreachable }
}

/// An AI the person connected. No secret is in here.
public struct AIAccount: Codable, Equatable, Sendable, Identifiable {
    public enum Kind: String, Codable, Sendable {
        /// The person's ChatGPT plan.
        case chatgpt
        /// The person's Grok plan, through xAI's Grok Build.
        case grok
        /// Apple's model on this Mac.
        case apple
        /// Ollama on this computer.
        case ollama
        /// An API key.
        case key
    }

    /// Who an API key is for.
    public enum Provider: String, Codable, CaseIterable, Sendable {
        case claude, gemini, openai, xai
        /// Another server that speaks OpenAI's chat format.
        case compatible

        public var name: String {
            switch self {
            case .claude: return "Claude"
            case .gemini: return "Gemini"
            case .openai: return "OpenAI"
            case .xai: return "xAI"
            case .compatible: return "Your own server"
            }
        }

        var base: String {
            switch self {
            case .claude: return "https://api.anthropic.com/v1"
            case .gemini: return "https://generativelanguage.googleapis.com/v1beta/openai"
            case .openai: return "https://api.openai.com/v1"
            case .xai: return "https://api.x.ai/v1"
            case .compatible: return ""
            }
        }
    }

    public var id: String
    public var kind: Kind
    public var provider: Provider?
    /// The address of a compatible server.
    public var address: String?
    /// Nil: the first one that is offered.
    public var model: String?
    /// "GPT-6", where the model has a name besides its id.
    public var modelName: String?
    /// Who is signed in.
    public var email: String?

    public init(id: String = UUID().uuidString, kind: Kind, provider: Provider? = nil, address: String? = nil, model: String? = nil, email: String? = nil) {
        self.id = id
        self.kind = kind
        self.provider = provider
        self.address = address
        self.model = model
        self.email = email
    }

    /// "ChatGPT", "Grok", "Claude"
    public var name: String {
        switch kind {
        case .chatgpt: return "ChatGPT"
        case .grok: return "Grok"
        case .apple: return "Apple’s model"
        case .ollama: return "Ollama"
        case .key: return provider == .compatible ? (address.flatMap(URL.init(string:)).flatMap { u in u.host.map { h in u.port.map { "\(h):\($0)" } ?? h } } ?? "Your server") : provider?.name ?? "API key"
        }
    }

    /// The model in words, once it is known.
    public var modelText: String? { modelName ?? model }
    /// Apple has one model, and Grok Build is asked with a fixed one.
    public var canPickModel: Bool { kind != .apple && kind != .grok }

    public func with(_ m: AIEngine.Model) -> AIAccount {
        var a = self
        a.model = m.id
        a.modelName = m.name == m.id ? nil : m.name
        return a
    }

    /// How long to wait for a whole answer, in seconds. A model of the
    /// person's own may be slow, wherever it runs.
    public var limit: Int {
        switch kind {
        case .apple: return 120
        case .ollama: return 600
        case .key where provider == .compatible: return 600
        default: return 180
        }
    }

    /// The question never leaves this computer.
    public var isLocal: Bool { kind == .apple || kind == .ollama }

    /// What was typed as a whole address: "192.168.1.50:1234" is enough for
    /// a server on your own network, which seldom has encryption.
    public static func address(_ typed: String) -> String {
        var s = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return s }
        if !s.contains("://") {
            let host = URL(string: "http://" + s)?.host ?? ""
            s = (isNearby(host) ? "http://" : "https://") + s
        }
        while s.hasSuffix("/") { s.removeLast() }
        // Every server of this kind answers under /v1, unless it says otherwise.
        if let u = URL(string: s), u.host != nil, u.path.isEmpty { s += "/v1" }
        return s
    }

    /// This computer, or one on a private network: 10.x, 172.16-31.x,
    /// 192.168.x, 169.254.x, 100.64-127.x (Tailscale), or a name.local.
    static func isNearby(_ host: String) -> Bool {
        let h = host.lowercased()
        if Wording.isLoopback(h) || (h.hasSuffix(".local") && h.count > 6) { return true }
        let parts = h.split(separator: ".", omittingEmptySubsequences: false)
        let n = parts.compactMap { p in p.count <= 3 && p.allSatisfy { ("0"..."9").contains($0) } ? Int(p) : nil }
        guard parts.count == 4, n.count == 4, n.allSatisfy({ $0 < 256 }) else { return false }
        return n[0] == 10 || n[0] == 127 || (n[0] == 172 && (16...31).contains(n[1])) || (n[0] == 192 && n[1] == 168)
            || (n[0] == 169 && n[1] == 254) || (n[0] == 100 && (64...127).contains(n[1]))
    }

    /// Others on the same network could read what is sent.
    public var isReadable: Bool {
        guard provider == .compatible, let u = base, u.scheme == "http", let h = u.host else { return false }
        return !Wording.isLoopback(h)
    }

    /// Without encryption only to this computer or your own network.
    public static func problem(address: String) -> String? {
        guard let u = URL(string: address), let host = u.host, !host.isEmpty, u.user == nil, u.password == nil,
              u.scheme == "https" || u.scheme == "http" else { return Wording.AI.badAddress }
        if u.scheme == "http", !isNearby(host) { return Wording.AI.plainAddress }
        return nil
    }

    var base: URL? {
        if kind == .ollama { return URL(string: address ?? "http://127.0.0.1:11434") }
        if provider == .compatible {
            guard let address, Self.problem(address: address) == nil else { return nil }
            return URL(string: address.hasSuffix("/") ? String(address.dropLast()) : address)
        }
        return URL(string: provider?.base ?? "https://api.openai.com/v1")
    }
}

/// The AI settings, in `ai.json`. Everything is off until an AI is connected.
public struct AISettings: Codable, Equatable, Sendable {
    /// The first one answers, unless another is chosen for a question.
    public var accounts: [AIAccount] = []
    /// Show the whole question before it is sent.
    public var showFirst = true
    public var replaceNames = true
    public var explain = true
    /// "Describe it" in New tunnel.
    public var describe = true
    /// "Ask" and "Explain these lines…" in a session.
    public var terminal = true
    /// "Explain this" for a request to a shared link.
    public var requests = true
    /// The notice about using the ChatGPT plan was shown.
    public var sawPlanNotice = false
    /// The AIs that got a yes for what Tunnels reads from servers, before one
    /// yes was for both. Never for a session's text. It is only read now.
    public private(set) var serverReaders: [Reader] = []
    /// The same, when a yes was for a session's last lines and not for what
    /// was run there before. It counts for servers. It is only read now.
    public private(set) var readers: [Reader] = []
    /// The AIs that may see what Ask sends in both places, once the person
    /// said yes to that: the readings of servers, and the commands of terminal
    /// sessions with what they printed. Set only in the window.
    public private(set) var wholeReaders: [Reader] = []

    /// A yes counts for this AI at this address, and for no other.
    public struct Reader: Codable, Equatable, Sendable {
        var id: String, kind: AIAccount.Kind, provider: AIAccount.Provider?, address: String?, email: String?
        init(_ a: AIAccount) { (id, kind, provider, address, email) = (a.id, a.kind, a.provider, a.address, a.email) }
    }

    public init() {}

    /// It is one of the connected AIs, as it was when the person said yes.
    /// A host that no AI may read stays shut whatever this says.
    public func readsServers(_ a: AIAccount) -> Bool {
        accounts.contains { $0.id == a.id && Reader($0) == Reader(a) } && (wholeReaders + readers + serverReaders).contains(Reader(a))
    }
    /// Whether that yes is for terminal sessions too.
    public func readsSessions(_ a: AIAccount) -> Bool { readsServers(a) && wholeReaders.contains(Reader(a)) }
    /// The answer for both. Off: both ask again.
    public mutating func setReads(_ a: AIAccount, _ on: Bool) {
        serverReaders.removeAll { $0.id == a.id }
        readers.removeAll { $0.id == a.id }
        wholeReaders.removeAll { $0.id == a.id }
        if on, accounts.contains(where: { Reader($0) == Reader(a) }) { wholeReaders.append(Reader(a)) }
    }
    /// A yes for an AI that is gone, or changed since, goes too.
    public mutating func dropOldReaders() {
        let now = accounts.map(Reader.init)
        serverReaders.removeAll { !now.contains($0) }
        readers.removeAll { !now.contains($0) }
        wholeReaders.removeAll { !now.contains($0) }
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self), d = AISettings()
        func get<T: Decodable>(_ k: CodingKeys, _ other: T) -> T { (try? c.decodeIfPresent(T.self, forKey: k)).flatMap { $0 } ?? other }
        accounts = get(.accounts, d.accounts)
        showFirst = get(.showFirst, d.showFirst)
        replaceNames = get(.replaceNames, d.replaceNames)
        explain = get(.explain, d.explain)
        describe = get(.describe, d.describe)
        terminal = get(.terminal, d.terminal)
        requests = get(.requests, d.requests)
        sawPlanNotice = get(.sawPlanNotice, d.sawPlanNotice)
        serverReaders = get(.serverReaders, d.serverReaders)
        readers = get(.readers, d.readers)
        wholeReaders = get(.wholeReaders, d.wholeReaders)
        dropOldReaders()
    }

    public var canExplain: Bool { explain && !accounts.isEmpty }
    public var canDescribe: Bool { describe && !accounts.isEmpty }
    public var canExplainRequests: Bool { requests && !accounts.isEmpty }
    public var canUseTerminal: Bool { terminal && !accounts.isEmpty }

    /// Whether a question is shown before it goes to `a`: not when it stays
    /// on this computer and there is no other AI to choose.
    public func showsFirst(_ a: AIAccount) -> Bool { showFirst && (!a.isLocal || accounts.count > 1) }

    /// Whether `a` gets a session's recent lines with a question. Nil: the
    /// person is asked first, whatever the settings are and also for an AI on
    /// this computer. `said`: what they answered in that session, by AI, which
    /// wins over a yes for all of them.
    /// `never`: the host is one that no AI may read.
    public func reads(_ a: AIAccount, _ said: [String: Bool], never: Bool = false) -> Bool? { never ? false : said[a.id] ?? (readsSessions(a) ? true : nil) }

    /// The other AIs that can be asked the same question.
    public func others(than a: AIAccount) -> [AIAccount] { accounts.filter { $0.id != a.id } }

    /// Whether a question that `old` was asked is shown before `new` gets it.
    /// One that stayed on this computer may never have been shown.
    public func showsAgain(_ old: AIAccount, _ new: AIAccount) -> Bool { showFirst && old.isLocal && !new.isLocal }

    public static var defaultFile: URL { AppPaths.directory.appendingPathComponent("ai.json") }

    public static func load(_ file: URL = AISettings.defaultFile) -> AISettings {
        guard let d = try? Data(contentsOf: file) else { return AISettings() }
        return (try? JSONDecoder().decode(AISettings.self, from: d)) ?? AISettings()
    }

    public func save(_ file: URL = AISettings.defaultFile) throws {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        try AppPaths.writePrivate(e.encode(self), to: file)
    }
}

/// Where keys and sign-ins are kept: the Mac's Keychain, or the desktop's
/// keyring on Linux. Never a file.
public protocol AISecrets: Sendable {
    func load(_ account: String) throws -> String?
    func save(_ secret: String, _ account: String) throws
    func forget(_ account: String) throws
}

/// For tests, and for a key that is only being tried.
public final class AISecretsInMemory: AISecrets, @unchecked Sendable {
    private let lock = NSLock()
    private var all: [String: String]
    public init(_ all: [String: String] = [:]) { self.all = all }
    public func load(_ a: String) -> String? { lock.lock(); defer { lock.unlock() }; return all[a] }
    public func save(_ s: String, _ a: String) { lock.lock(); all[a] = s; lock.unlock() }
    public func forget(_ a: String) { lock.lock(); all[a] = nil; lock.unlock() }
}
