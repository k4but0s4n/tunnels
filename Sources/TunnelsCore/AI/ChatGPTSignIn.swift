import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// "Continue with ChatGPT": OpenAI's Sign in with ChatGPT for open-source apps
/// that run on the person's own computer. Tunnels gets a name, an email
/// address and leave to use the plan. It can't read chats.
///
/// https://developers.openai.com/siwc/token-sharing-open-source
public final class ChatGPTSignIn: @unchecked Sendable {
    static let issuer = "https://auth.openai.com"
    static let authorize = issuer + "/api/accounts/authorize"
    static let token = URL(string: issuer + "/api/accounts/oauth/token")!
    static let discovery = URL(string: issuer + "/.well-known/openid-configuration")!
    static let resource = "https://api.openai.com/v1"
    static let planScope = "chatgpt.tokens.use.direct"
    static let scopes = "openid profile email offline_access resource.invoke " + planScope
    /// The name of an app that has no registration for this person yet.
    static let newClient = "dynamic_agent_client"
    /// Where the plan's use is shown, and where Tunnels can be disconnected.
    public static let usage = "https://chatgpt.com/settings/usage"

    /// What is kept in the keychain for one account.
    struct Kept: Codable, Equatable {
        var client: String
        var subject: String
        var access: String?
        var refresh: String?
        var expires: Date?
        var scopes: String
    }

    private let web: AITransport
    private let secrets: AISecrets
    private let now: () -> Date
    /// One renewal at a time: a renewed token ends the one before.
    private let renewing = NSLock()
    /// The same between the window and the `tunnels` command.
    private let lockFile: URL
    /// Names this computer to OpenAI: random, and nothing about the person.
    private let hostFile: URL

    init(web: AITransport, secrets: AISecrets, directory: URL = AppPaths.directory, now: @escaping () -> Date = Date.init) {
        self.web = web
        self.secrets = secrets
        self.now = now
        lockFile = directory.appendingPathComponent("ai.lock")
        hostFile = directory.appendingPathComponent("ai-host")
    }

    // MARK: Signing in

    /// One try to sign in: the page to open, and what must come back.
    struct Attempt {
        var state = RandomText.token(), nonce = RandomText.token(), verifier = RandomText.token()
        let redirect: String
        let client: String

        func page(host: String) -> URL {
            var f = ["response_type": "code", "client_id": client, "redirect_uri": redirect, "scope": ChatGPTSignIn.scopes,
                     "resource": ChatGPTSignIn.resource, "state": state, "nonce": nonce, "ext_agent_host_id": host,
                     "code_challenge": Base64URL.encode(SHA256Hash.hash(Data(verifier.utf8))), "code_challenge_method": "S256"]
            if client == ChatGPTSignIn.newClient { f["agent_name_hint"] = "Tunnels" }
            return URL(string: ChatGPTSignIn.authorize + "?" + AIRequest.query(f))!
        }
    }

    /// Opens OpenAI's page and waits up to five minutes for the answer. The
    /// address it comes back to is on this computer only and closes after it.
    /// `again`: an account that was signed in here before.
    public func signIn(again: AIAccount? = nil, cancel: AICancel? = nil, open: @escaping (URL) -> Void) throws -> AIAccount {
        let before = try again.flatMap { try kept($0.id) }
        let door = try LoopbackDoor()
        defer { door.close() }
        let attempt = Attempt(redirect: "http://127.0.0.1:\(door.port)/auth/callback", client: before?.client ?? Self.newClient)
        cancel?.onCancel { door.close() }
        open(attempt.page(host: try hostID()))
        guard let back = door.wait(path: "/auth/callback", state: attempt.state, seconds: 300) else {
            throw cancel?.isCancelled == true ? AIProblem.cancelled : AIProblem.unreachable
        }
        return try finish(attempt, back, before: before, id: again?.id)
    }

    /// Trades the code for tokens, and trusts nothing it hasn't checked.
    func finish(_ a: Attempt, _ back: [String: String], before: Kept?, id: String?) throws -> AIAccount {
        guard back["state"] == a.state else { throw AIProblem.signInAgain }
        if back["error"] != nil { throw AIProblem.planNotShared }
        let client: String
        if a.client == Self.newClient {
            guard let c = back["client_id"], c != Self.newClient, !c.isEmpty, c.count < 200 else { throw AIProblem.signInAgain }
            client = c
        } else {
            guard back["client_id"] == nil || back["client_id"] == a.client else { throw AIProblem.signInAgain }
            client = a.client
        }
        guard let code = back["code"], !code.isEmpty else { throw AIProblem.signInAgain }
        let (status, body) = try web.fetch(.form(Self.token, ["grant_type": "authorization_code", "client_id": client, "code": code, "code_verifier": a.verifier,
                                                             "redirect_uri": a.redirect, "resource": Self.resource]))
        guard status == 200, let t = Reply(body), let identity = t.id, let access = t.access else { throw Self.problem(status, body) }
        let who = try check(identity, client: client, nonce: a.nonce)
        if let before, before.subject != who.subject { throw AIProblem.signInAgain }
        let granted = t.scope ?? back["scope"] ?? ""
        guard granted.split(separator: " ").contains(Substring(Self.planScope)) else { throw AIProblem.planNotShared }
        let account = AIAccount(id: id ?? UUID().uuidString, kind: .chatgpt, email: who.email)
        try save(Kept(client: client, subject: who.subject, access: access, refresh: t.refresh, expires: now().addingTimeInterval(t.seconds), scopes: granted), account.id)
        return account
    }

    private struct Reply {
        var access: String?, refresh: String?, id: String?, scope: String?, seconds: Double
        init?(_ d: Data) {
            guard let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return nil }
            access = o["access_token"] as? String
            refresh = o["refresh_token"] as? String
            id = o["id_token"] as? String
            scope = o["scope"] as? String
            seconds = o["expires_in"] as? Double ?? 3600
        }
    }

    /// Checks who signed in: OpenAI's signature, for this app, this try, now.
    func check(_ identity: String, client: String, nonce: String) throws -> (subject: String, email: String?) {
        let parts = identity.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 3, let head = Self.object(parts[0]), let claims = Self.object(parts[1]), let signature = Base64URL.decode(parts[2]),
              head["alg"] as? String == "RS256" else { throw AIProblem.signInAgain }
        let d = try web.fetch(AIRequest(url: Self.discovery, timeout: 30))
        guard d.status == 200, let about = try? JSONSerialization.jsonObject(with: d.body) as? [String: Any], about["issuer"] as? String == Self.issuer,
              let keysAt = (about["jwks_uri"] as? String).flatMap(URL.init(string:)), keysAt.scheme == "https" else { throw AIProblem.busy }
        let k = try web.fetch(AIRequest(url: keysAt, timeout: 30))
        guard k.status == 200, let set = try? JSONSerialization.jsonObject(with: k.body) as? [String: Any], let keys = set["keys"] as? [[String: Any]] else { throw AIProblem.busy }
        let signed = Data((parts[0] + "." + parts[1]).utf8)
        let genuine = keys.contains { key in
            guard key["kty"] as? String == "RSA", head["kid"] == nil || key["kid"] as? String == head["kid"] as? String,
                  let n = (key["n"] as? String).flatMap(Base64URL.decode), let e = (key["e"] as? String).flatMap(Base64URL.decode) else { return false }
            return RS256.verify(signed, signature: signature, modulus: n, exponent: e)
        }
        let audience = claims["aud"] as? [String] ?? (claims["aud"] as? String).map { [$0] } ?? []
        // A clock that is a little off is no reason to refuse.
        guard genuine, claims["iss"] as? String == Self.issuer, audience.contains(client), claims["nonce"] as? String == nonce,
              let end = claims["exp"] as? Double, end > now().timeIntervalSince1970 - 120,
              let subject = claims["sub"] as? String, !subject.isEmpty else { throw AIProblem.signInAgain }
        return (subject, claims["email"] as? String)
    }

    private static func object(_ part: String) -> [String: Any]? {
        Base64URL.decode(part).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
    }

    // MARK: Using it

    /// A token that is good for the next minutes, renewed when it isn't.
    func accessToken(_ id: String, renew: Bool = false) throws -> String {
        guard let k = try kept(id) else { throw AIProblem.signInAgain }
        if !renew, let t = fresh(k) { return t }
        renewing.lock()
        defer { renewing.unlock() }
        return try withFileLock {
            // Somebody else may have renewed it meanwhile.
            guard let now2 = try kept(id) else { throw AIProblem.signInAgain }
            if let t = fresh(now2), !renew || now2.access != k.access { return t }
            guard let refresh = now2.refresh else { throw AIProblem.signInAgain }
            let (status, body) = try web.fetch(.form(Self.token, ["grant_type": "refresh_token", "client_id": now2.client, "refresh_token": refresh, "resource": Self.resource]))
            guard status == 200, let r = Reply(body), let access = r.access else {
                let p = Self.problem(status, body)
                if p == .signInAgain {
                    // Over for good. Which app this is for the account stays.
                    try save(Kept(client: now2.client, subject: now2.subject, scopes: ""), id)
                }
                throw p
            }
            var next = now2
            next.access = access
            next.refresh = r.refresh ?? refresh
            next.expires = now().addingTimeInterval(r.seconds)
            next.scopes = r.scope ?? now2.scopes
            try save(next, id)
            guard next.scopes.split(separator: " ").contains(Substring(Self.planScope)) else { throw AIProblem.planNotShared }
            return access
        }
    }

    private func fresh(_ k: Kept) -> String? {
        guard let t = k.access, let e = k.expires, e.timeIntervalSince(now()) > 120 else { return nil }
        return t
    }

    /// Ends the sign-in at OpenAI, then forgets it here. False: OpenAI could
    /// not be told, and the person can still do it in ChatGPT's settings.
    @discardableResult
    public func signOut(_ id: String) throws -> Bool {
        var told = true
        if let k = try kept(id), let refresh = k.refresh {
            told = false
            if let d = try? web.fetch(AIRequest(url: Self.discovery, timeout: 15)), d.status == 200,
               let about = try? JSONSerialization.jsonObject(with: d.body) as? [String: Any],
               let end = (about["revocation_endpoint"] as? String).flatMap(URL.init(string:)), end.scheme == "https" {
                for _ in 0..<2 where !told {
                    told = (try? web.fetch(.form(end, ["token": refresh, "token_type_hint": "refresh_token", "client_id": k.client])).status) == 200
                }
            }
        }
        try secrets.forget(id)
        return told
    }

    static func problem(_ status: Int, _ body: Data) -> AIProblem {
        let o = try? JSONSerialization.jsonObject(with: body) as? [String: Any]
        let code = o?["error"] as? String ?? (o?["error"] as? [String: Any])?["code"] as? String ?? ""
        let over = ["invalid_grant", "invalid_refresh_token", "token_expired", "refresh_token_expired", "refresh_token_invalidated", "refresh_token_reused"]
        if over.contains(code) { return .signInAgain }
        return status >= 500 || status == 429 ? .busy : .refused(status)
    }

    // MARK: What is kept

    func kept(_ id: String) throws -> Kept? {
        try secrets.load(id).flatMap { try? JSONDecoder().decode(Kept.self, from: Data($0.utf8)) }
    }

    func save(_ k: Kept, _ id: String) throws {
        try secrets.save(String(decoding: JSONEncoder().encode(k), as: UTF8.self), id)
    }

    func hostID() throws -> String {
        if let s = try? String(contentsOf: hostFile, encoding: .utf8), s.hasPrefix("urn:uuid:"), s.count == 45 { return s }
        let new = "urn:uuid:" + UUID().uuidString.lowercased()
        try AppPaths.writePrivate(Data(new.utf8), to: hostFile)
        return new
    }

    private func withFileLock<T>(_ f: () throws -> T) throws -> T {
        try? AppPaths.makePrivateFolder(lockFile.deletingLastPathComponent())
        let fd = Foundation.open(lockFile.path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard fd >= 0 else { return try f() }
        defer { Foundation.close(fd) }
        _ = flock(fd, LOCK_EX)
        return try f()
    }
}

/// The address on this computer that the browser comes back to. It answers one
/// path, and only the try that was started here.
final class LoopbackDoor: @unchecked Sendable {
    let port: Int
    private let lock = NSLock()
    private var fd: Int32

    init() throws {
        let s = socket(AF_INET, Sock.stream, 0)
        guard s >= 0 else { throw AIProblem.unreachable }
        _ = fcntl(s, F_SETFD, FD_CLOEXEC)
        var a = sockaddr_in()
        a.sin_family = sa_family_t(AF_INET)
        a.sin_addr.s_addr = UInt32(0x7f00_0001).bigEndian
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        let ok = withUnsafeMutablePointer(to: &a) { p in
            p.withMemoryRebound(to: sockaddr.self, capacity: 1) { at in bind(s, at, len) == 0 && listen(s, 8) == 0 && getsockname(s, at, &len) == 0 }
        }
        guard ok else { Foundation.close(s); throw AIProblem.unreachable }
        fd = s
        port = Int(UInt16(bigEndian: a.sin_port))
    }

    deinit { close() }

    func close() {
        lock.lock(); defer { lock.unlock() }
        guard fd >= 0 else { return }
        shutdown(fd, Int32(SHUT_RDWR))
        Foundation.close(fd)
        fd = -1
    }

    private var open: Int32 { lock.lock(); defer { lock.unlock() }; return fd }

    /// What came back, or nil when nothing did in time. Another page that
    /// guesses the address gets a 404 and ends nothing.
    func wait(path: String, state: String, seconds: Double) -> [String: String]? {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            let f = open
            guard f >= 0 else { return nil }
            var p = pollfd(fd: f, events: Int16(POLLIN), revents: 0)
            guard poll(&p, 1, 500) > 0 else { continue }
            let c = accept(f, nil, nil)
            guard c >= 0 else { if open < 0 { return nil }; continue }
            defer { Foundation.close(c) }
            _ = fcntl(c, F_SETFD, FD_CLOEXEC)
            Sock.setTimeout(c, seconds: 5)
            guard let line = Sock.readLine(c, limit: 16384), let q = Self.query(String(decoding: line, as: UTF8.self), path), q["state"] == state else {
                Sock.sendAll(c, Self.page("404 Not Found", Wording.AI.nothingHere))
                continue
            }
            Sock.sendAll(c, Self.page("200 OK", q["error"] == nil ? Wording.AI.backToTunnels : Wording.AI.notShared))
            return q
        }
        return nil
    }

    /// "GET /auth/callback?code=…&state=… HTTP/1.1"
    static func query(_ request: String, _ path: String) -> [String: String]? {
        let words = request.split(whereSeparator: { $0 == " " || $0.isNewline })
        guard words.count >= 2, words[0] == "GET", words[1].hasPrefix(path + "?") else { return nil }
        var out: [String: String] = [:]
        for pair in words[1].dropFirst(path.count + 1).split(separator: "&") {
            let kv = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard kv.count == 2 else { continue }
            out[String(kv[0])] = kv[1].replacingOccurrences(of: "+", with: " ").removingPercentEncoding
        }
        return out
    }

    private static func page(_ status: String, _ words: String) -> Data {
        let html = "<!doctype html><meta charset=utf-8><meta name=viewport content=\"width=device-width\"><title>Tunnels</title><body style=\"font: 17px/1.5 system-ui, sans-serif; max-width: 30em; margin: 20vh auto; padding: 0 1em\"><p>\(words)</p>"
        return Data("HTTP/1.1 \(status)\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(html.utf8.count)\r\nCache-Control: no-store\r\nReferrer-Policy: no-referrer\r\nConnection: close\r\n\r\n\(html)".utf8)
    }
}
