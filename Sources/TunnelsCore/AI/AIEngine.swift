import Foundation

/// What was said so far: the report, the answer, and follow-ups.
public struct AIMessage: Equatable, Sendable {
    public var fromPerson: Bool
    public var text: String
    public init(fromPerson: Bool, text: String) { self.fromPerson = fromPerson; self.text = text }
}

public struct AIQuestion: Sendable {
    /// What Tunnels asks of every AI: the rules and the shape of the answer.
    public var instructions: String
    public var messages: [AIMessage]
    /// The first answer could not be read: a model on this computer that is
    /// asked the same in the same way gives the same answer.
    public var again = false
    /// Which answer it is: an explanation, the parts of a tunnel, or commands
    /// for a session.
    /// `session`: `shell`, or a look at what an earlier command printed.
    public enum Wants: Sendable { case answer, draft, shell, share, session }
    public var wants = Wants.answer
    var schema: [String: Any] {
        switch wants {
        case .answer: return AIAnswer.schema
        case .draft: return AIDescribe.schema
        case .shell: return AITerminal.schema
        case .share: return AIShare.schema
        case .session: return AITerminal.lookSchema
        }
    }
    public init(instructions: String, messages: [AIMessage]) { self.instructions = instructions; self.messages = messages }
}

/// A model that runs inside the app (Apple's), which this part can't reach.
public typealias AIBuiltIn = @Sendable (AIQuestion, AICancel?) throws -> String

/// Asks a connected AI and returns what it wrote. Every call blocks: use it
/// off the main thread. Nothing here is reached before an account exists.
public final class AIEngine: @unchecked Sendable {
    let web: AITransport
    let secrets: AISecrets
    let signIn: ChatGPTSignIn
    /// Apple's model, set by the Mac app where there is one.
    public var builtIn: AIBuiltIn?
    public var grok = GrokBuild()

    public init(web: AITransport = AIWebTransport(), secrets: AISecrets) {
        self.web = web
        self.secrets = secrets
        signIn = ChatGPTSignIn(web: web, secrets: secrets)
    }

    public var chatGPT: ChatGPTSignIn { signIn }

    public func ask(_ q: AIQuestion, _ a: AIAccount, cancel: AICancel? = nil) throws -> String {
        if cancel?.isCancelled == true { throw AIProblem.cancelled }
        switch a.kind {
        case .apple:
            guard let builtIn else { throw AIProblem.notInstalled }
            return try builtIn(q, cancel)
        case .grok:
            return try grok.ask(q, cancel: cancel)
        case .ollama:
            return try stream(.ollama, q, a, [:], cancel)
        case .chatgpt:
            let token = try signIn.accessToken(a.id)
            do {
                return try stream(.responses, q, try withModel(a, token), ["Authorization": "Bearer \(token)"], cancel)
            } catch AIProblem.signInAgain {
                // It may have been ended early: one new token, one more try.
                let fresh = try signIn.accessToken(a.id, renew: true)
                return try stream(.responses, q, try withModel(a, fresh), ["Authorization": "Bearer \(fresh)"], cancel)
            }
        case .key:
            // A server of your own may need no key.
            guard let key = try secrets.load(a.id) ?? (a.provider == .compatible ? "" : nil) else { throw AIProblem.signInAgain }
            return try stream(Self.wire(a), q, a, Self.headers(a, key), cancel)
        }
    }

    /// Keeps an API key for an account.
    public func keep(_ key: String, for a: AIAccount) throws { if !key.isEmpty { try secrets.save(key, a.id) } }

    /// Signs out and takes away what was kept. False: OpenAI wasn't told.
    public func forget(_ a: AIAccount) throws -> Bool {
        switch a.kind {
        case .chatgpt: return try signIn.signOut(a.id)
        case .key: try secrets.forget(a.id)
        case .grok, .apple, .ollama: break
        }
        return true
    }

    static func wire(_ a: AIAccount) -> AIWire { a.provider == .claude ? .messages : a.provider == .openai ? .responses : .chat }

    static func headers(_ a: AIAccount, _ key: String) -> [String: String] {
        a.provider == .claude ? ["x-api-key": key, "anthropic-version": "2026-10-21"] : key.isEmpty ? [:] : ["Authorization": "Bearer \(key)"]
    }

    /// The models of the person's plan change, so the first one offered now is
    /// used unless one was chosen.
    private func withModel(_ a: AIAccount, _ token: String) throws -> AIAccount {
        guard a.model == nil else { return a }
        guard let first = try chatGPTModels(token).first else { throw AIProblem.noModel }
        return a.with(first)
    }

    /// The account with the model that will answer, so that it can be shown.
    public func ready(_ a: AIAccount) throws -> AIAccount {
        var b = a
        if a.kind == .grok { b.model = grok.model }
        guard a.kind == .chatgpt, a.model == nil else { return b }
        guard let first = try offered(a).first else { throw AIProblem.noModel }
        return a.with(first)
    }

    /// What a connected AI offers to choose from, the usual one first. Sends
    /// nothing but the sign-in or the key.
    public func offered(_ a: AIAccount) throws -> [Model] {
        switch a.kind {
        case .apple, .grok: return []
        case .ollama: return try models(a)
        case .key: return try models(a, key: secrets.load(a.id) ?? "")
        case .chatgpt:
            do { return try chatGPTModels(signIn.accessToken(a.id)) } catch AIProblem.signInAgain { return try chatGPTModels(signIn.accessToken(a.id, renew: true)) }
        }
    }

    /// The menu of models, and which one is in use. One that isn't offered
    /// any more stays in it while it is chosen.
    public static func choices(_ a: AIAccount, _ list: [Model]) -> (all: [Model], at: Int) {
        guard let id = a.model else { return (list, 0) }
        if let i = list.firstIndex(where: { $0.id == id }) { return (list, i) }
        return ([Model(id: id, name: a.modelText ?? id)] + list, 0)
    }

    private func stream(_ wire: AIWire, _ q: AIQuestion, _ a: AIAccount, _ headers: [String: String], _ cancel: AICancel?) throws -> String {
        guard let base = a.base else { throw AIProblem.unreachable }
        guard let model = a.model, !model.isEmpty else { throw AIProblem.noModel }
        let reader = Locked(AIStream(wire))
        let raw = Lines()
        let status: Int
        do {
            status = try web.send(.json(base.appendingPathComponent(wire.path), headers, wire.body(q, model: model), timeout: a.limit), cancel: cancel) { line in
                raw.add(line)
                reader.with { $0.take(line) }
            }
        } catch AIProblem.unreachable where a.kind == .ollama {
            throw AIProblem.notInstalled
        }
        guard status == 200 else { throw Self.problem(status, raw.joined) }
        return try reader.with { try $0.result() }
    }

    // MARK: Models

    public struct Model: Equatable, Sendable, Identifiable {
        public var id: String
        public var name: String
        public init(id: String, name: String) { self.id = id; self.name = name }
    }

    private func chatGPTModels(_ token: String) throws -> [Model] {
        let (status, body) = try web.fetch(AIRequest(url: URL(string: "https://api.openai.com/v1/models")!, headers: ["Authorization": "Bearer \(token)"], timeout: 30))
        guard status == 200 else { throw Self.problem(status, String(decoding: body, as: UTF8.self)) }
        let o = try? JSONSerialization.jsonObject(with: body) as? [String: Any]
        return (o?["models"] as? [[String: Any]] ?? []).compactMap { m in
            guard m["visibility"] as? String == "list", let id = m["slug"] as? String else { return nil }
            return Model(id: id, name: m["display_name"] as? String ?? id)
        }
    }

    /// What an API key or Ollama can use, the likely choice first. This also
    /// shows whether the key works.
    public func models(_ a: AIAccount, key: String = "") throws -> [Model] {
        guard let base = a.base else { throw AIProblem.unreachable }
        if a.kind == .ollama {
            let r: (status: Int, body: Data)
            do { r = try web.fetch(AIRequest(url: base.appendingPathComponent("api/tags"), timeout: 5)) } catch AIProblem.unreachable { throw AIProblem.notInstalled }
            guard r.status == 200 else { throw Self.problem(r.status, "") }
            let o = try? JSONSerialization.jsonObject(with: r.body) as? [String: Any]
            return (o?["models"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String }.filter { !$0.contains("embed") }.map { Model(id: $0, name: $0) }
        }
        let (status, body) = try web.fetch(AIRequest(url: base.appendingPathComponent("models"), headers: Self.headers(a, key), timeout: 30))
        guard status == 200 else { throw Self.problem(status, String(decoding: body, as: UTF8.self)) }
        let o = try? JSONSerialization.jsonObject(with: body) as? [String: Any]
        let list = (o?["data"] as? [[String: Any]] ?? []).compactMap { m -> (Model, Double)? in
            guard var id = m["id"] as? String else { return nil }
            if id.hasPrefix("models/") { id = String(id.dropFirst(7)) }
            return (Model(id: id, name: m["display_name"] as? String ?? id), m["created"] as? Double ?? 0)
        }
        return Self.likely(list, a.provider)
    }

    /// Leaves out what can't answer a question, and puts the usual choice first.
    static func likely(_ list: [(Model, Double)], _ p: AIAccount.Provider?) -> [Model] {
        let other = ["embed", "image", "tts", "audio", "live", "whisper", "dall-e", "moderation", "realtime", "transcribe", "sora", "veo", "imagen", "aqa", "video", "search", "babbage", "davinci", "instruct"]
        let family = ["claude": "claude-opus", "gemini": "gemini", "openai": "gpt", "xai": "grok"][p?.rawValue ?? ""]
        // On a server of your own, "instruct" is the kind that answers questions.
        let usable = list.filter { m in !other.contains { !(p == .compatible && $0 == "instruct") && m.0.id.lowercased().contains($0) } }
        // Newest first where the provider says when; else in its own order.
        let sorted = usable.enumerated().sorted { a, b in
            let fa = family.map { a.element.0.id.hasPrefix($0) } ?? false, fb = family.map { b.element.0.id.hasPrefix($0) } ?? false
            if fa != fb { return fa }
            if a.element.1 != b.element.1 { return a.element.1 > b.element.1 }
            return a.offset < b.offset
        }
        return sorted.map(\.element.0)
    }

    // MARK: What went wrong

    static func problem(_ status: Int, _ body: String) -> AIProblem {
        let o = body.data(using: .utf8).flatMap { try? JSONSerialization.jsonObject(with: $0) }
        // Gemini puts the error in a list.
        let d = o as? [String: Any] ?? (o as? [[String: Any]])?.first
        let e = d?["error"] as? [String: Any]
        let code = [e?["code"] as? String, e?["type"] as? String].compactMap { $0 }.first { !$0.isEmpty }
        if let code, let p = named(code) { return p }
        switch status {
        case 401: return .signInAgain
        case 402, 429: return .limitReached
        case 403: return .notEligible
        case 404: return .noModel
        case 500...: return .busy
        default: return .refused(status)
        }
    }

    /// The names errors have, in a reply or in the middle of an answer.
    static func named(_ code: String) -> AIProblem? {
        switch code {
        case "subscription_sharing_usage_limit_exceeded", "insufficient_quota", "rate_limit_exceeded", "rate_limit_error", "billing_error": return .limitReached
        case "subscription_sharing_user_not_eligible": return .notEligible
        case "subscription_sharing_usage_unavailable", "subscription_sharing_user_unavailable", "overloaded_error", "server_error", "api_error": return .busy
        case "chatpass_v2_scope_not_authorized", "chatpass_v2_invalid_authorization_context": return .planNotShared
        case "invalid_api_key", "authentication_error", "subscription_sharing_invalid_user": return .signInAgain
        case "model_not_found": return .noModel
        default: return nil
        }
    }
}

final class Locked<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: T
    init(_ v: T) { value = v }
    func with<R>(_ f: (inout T) throws -> R) rethrows -> R { lock.lock(); defer { lock.unlock() }; return try f(&value) }
}
