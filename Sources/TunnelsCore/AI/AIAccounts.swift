import Foundation

/// Why an AI gave no answer. The words for each are in `Wording.ai`.
public enum AIProblem: Error, Equatable, Sendable {
    case cancelled
    /// No connection, or no answer in time.
    case unreachable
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
            case .compatible: return "Compatible server"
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
    public var model: String?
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
        case .key: return provider == .compatible ? (address.flatMap { URL(string: $0)?.host } ?? "Your server") : provider?.name ?? "API key"
        }
    }

    /// The question never leaves this computer.
    public var isLocal: Bool { kind == .apple || kind == .ollama }

    /// A key only travels encrypted, or to this computer.
    public static func problem(address: String) -> String? {
        guard let u = URL(string: address), let host = u.host, !host.isEmpty, u.user == nil, u.password == nil,
              u.scheme == "https" || u.scheme == "http" else { return Wording.AI.badAddress }
        if u.scheme == "http", !Wording.isLoopback(host) { return Wording.AI.plainAddress }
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
    /// The notice about using the ChatGPT plan was shown.
    public var sawPlanNotice = false

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self), d = AISettings()
        func get<T: Decodable>(_ k: CodingKeys, _ other: T) -> T { (try? c.decodeIfPresent(T.self, forKey: k)).flatMap { $0 } ?? other }
        accounts = get(.accounts, d.accounts)
        showFirst = get(.showFirst, d.showFirst)
        replaceNames = get(.replaceNames, d.replaceNames)
        explain = get(.explain, d.explain)
        sawPlanNotice = get(.sawPlanNotice, d.sawPlanNotice)
    }

    public var canExplain: Bool { explain && !accounts.isEmpty }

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
