import Foundation

// Replacing an old key everywhere, without ever locking anyone out. For each
// server, one after another:
//
// 1. over a connection that is open, or one login with the old key: the new
//    key gets a line like the old one's, with the same restrictions, and a
//    copy of the file is kept;
// 2. one fresh login with only the new key. It has to work before anything
//    else happens;
// 3. Tunnels uses the new key for that server from then on, and only after
//    that is saved, the old key's line is taken out, in that same login.
//
// Whatever stops in between leaves a server with the old key, or with both.
// The scripts here are fixed. Only the two public keys are put in, quoted.
// The private keys are never read.

// MARK: - What a key is

/// What a public key says about itself.
public struct KeyFacts: Equatable, Sendable {
    public var type: String
    /// For RSA, from the key itself.
    public var bits: Int?

    public init(publicKey: String) {
        let k = AgentKey(socket: "", publicKey: publicKey)
        type = k.type
        guard type == "ssh-rsa", let d = Data(base64Encoded: k.blob) else { return }
        var at = d.startIndex
        func part() -> Data? {
            guard d.endIndex - at >= 4 else { return nil }
            let n = d[at..<at + 4].reduce(0) { $0 << 8 | Int($1) }
            guard n >= 0, n <= d.endIndex - at - 4 else { return nil }
            defer { at += 4 + n }
            return d[at + 4..<at + 4 + n]
        }
        guard part() != nil, part() != nil, let n = part()?.drop(while: { $0 == 0 }), let first = n.first else { return }
        bits = n.count * 8 - first.leadingZeroBitCount
    }

    /// "Ed25519" for "ssh-ed25519"
    public static func named(_ type: String) -> String {
        var f = KeyFacts(publicKey: "")
        f.type = type
        return f.name
    }

    /// "Ed25519", "RSA 2048"
    public var name: String {
        switch type {
        case "ssh-ed25519": return "Ed25519"
        case "ssh-rsa": return "RSA" + (bits.map { " \($0)" } ?? "")
        case "ssh-dss": return "DSA"
        case _ where type.contains("mldsa"): return "ML-DSA with Ed25519"
        case _ where type.hasPrefix("sk-"): return "Security key"
        case _ where type.hasPrefix("ecdsa-"): return "ECDSA"
        default: return type
        }
    }

    /// Too short for today, or no longer taken by new servers.
    public var isWeak: Bool { type == "ssh-dss" || (type == "ssh-rsa" && (bits ?? 0) < 3072) }
}

/// One line of the key check-up.
public struct KeyCheck: Equatable, Sendable, Identifiable {
    public enum Kind: Sendable { case weak, open, unused, fine }
    public var path: String
    public var kind: Kind
    public var title: String
    public var text: String
    public var id: String { path }

    /// `servers`: how many it opens. `made`: "March 2025".
    public init(_ k: SSHKeyFile, servers: Int, made: String?) {
        let f = KeyFacts(publicKey: k.publicKey), n = SafeText.line(k.name, limit: 40)
        path = k.path
        if f.isWeak {
            (kind, title) = (.weak, f.type == "ssh-dss" ? "\(n) is a kind servers drop" : "\(n) is short for today")
            text = "\(f.name). New keys are Ed25519."
        } else if !k.encrypted, !k.isSecurityKey {
            (kind, title, text) = (.open, "\(n) has no passphrase", "Anyone who copies the file can use it.")
        } else if servers == 0 {
            (kind, title) = (.unused, "\(n) is used nowhere")
            text = made.map { "Made in \($0)." } ?? "No tunnel or host here uses it."
        } else {
            (kind, title) = (.fine, "\(n) is fine")
            text = (k.isSecurityKey ? "Needs a touch" : "Has a passphrase") + ", on \(Wording.count(servers, "server"))."
        }
    }

    /// What needs something first.
    public static func sorted(_ all: [KeyCheck]) -> [KeyCheck] {
        let order: [Kind] = [.weak, .open, .unused, .fine]
        return all.enumerated().sorted { a, b in
            let x = order.firstIndex(of: a.element.kind)!, y = order.firstIndex(of: b.element.kind)!
            return x == y ? a.offset < b.offset : x < y
        }.map(\.element)
    }
}

// MARK: - Where it is used

/// An account on a server that the old key opens.
public struct KeyAccount: Equatable, Sendable, Identifiable {
    public var user: String
    public var host: String
    public var port: Int
    /// The way there, without keys.
    var through: [String]
    public var name: String
    /// How to log in there with the old key.
    public var login: Tunnel
    public var saved: SavedHost?

    public var id: String { ([user, host.lowercased(), String(port)] + through).joined(separator: "\n") }

    init(_ t: Tunnel, name: String, saved: SavedHost? = nil) {
        user = t.user
        host = t.host
        port = t.port
        through = t.jumpChain.map(Self.place)
        self.name = name
        login = t
        self.saved = saved
    }

    static func place(_ j: JumpHost) -> String { "\(j.user)@\(j.host.lowercased()):\(j.port)" }

    /// With `key` instead, for the login that checks it.
    public func with(key: String) -> (tunnel: Tunnel, saved: SavedHost?) {
        var t = login, s = saved
        t.keyPath = key
        s?.identity = key
        s?.identityID = nil
        s?.auth = .key
        return (t, s)
    }
}

/// Everything here that names a key, and its change to another one.
public struct KeyUses: Equatable, Sendable {
    public var tunnels: [Tunnel]
    public var hosts: [SavedHost]
    public var identities: [SavedIdentity]
    public var ways: [ServerWays]

    public init(tunnels: [Tunnel], hosts: [SavedHost], identities: [SavedIdentity], ways: [ServerWays] = []) {
        self.tunnels = tunnels
        self.hosts = hosts
        self.identities = identities
        self.ways = ways
    }

    private static func same(_ a: String, _ b: String) -> Bool { !a.isEmpty && SSHKeys.expand(a) == SSHKeys.expand(b) }
    private static func isKey(_ a: SavedHost.Auth) -> Bool { a == .key || a == .securityKey }

    /// The servers `key` opens, each account once: tunnels, saved hosts and
    /// the servers in between.
    public func accounts(of key: String) -> [KeyAccount] {
        var out: [KeyAccount] = [], at: [String: Int] = [:]
        func add(_ a: KeyAccount) {
            if let i = at[a.id] {
                // The saved host has the better name.
                if out[i].saved == nil, a.saved != nil { out[i] = a }
            } else { at[a.id] = out.count; out.append(a) }
        }
        func chain(_ jumps: [JumpHost]) {
            for (i, j) in jumps.enumerated() where Self.same(j.keyPath, key) {
                var t = Tunnel(name: Wording.shortHost(j.host), host: j.host, port: j.port, user: j.user, keyPath: j.keyPath, forwards: [])
                if i > 0 {
                    t.jump = jumps[i - 1]
                    t.viaJumps = i > 1 ? Array(jumps[0..<(i - 1)]) : nil
                }
                add(KeyAccount(t, name: Wording.shortHost(j.host)))
            }
        }
        for t in tunnels where t.shareRelay == nil && t.receiver == nil {
            if t.agent == nil, Self.same(t.keyPath, key) { add(KeyAccount(t, name: Wording.shortHost(t.host))) }
            chain(t.jumpChain)
        }
        for h in hosts.map({ $0.resolved(identities) }) {
            if Self.isKey(h.auth), Self.same(h.identity, key) { add(KeyAccount(h.server, name: h.name, saved: h)) }
            chain(h.jumps)
        }
        for w in ways.flatMap(\.ways) { chain(w.jumps) }
        return out
    }

    /// These with `new` for one account, and everything else as it was. A
    /// host that shares its login keeps sharing it: see `relinked`.
    public func switched(_ a: KeyAccount, from old: String, to new: String) -> KeyUses {
        var out = self
        func jumps(_ list: [JumpHost]) -> [JumpHost] {
            var list = list
            for i in list.indices where Self.same(list[i].keyPath, old) && list[i].user == a.user && list[i].port == a.port
                && list[i].host.lowercased() == a.host.lowercased() && list[0..<i].map(KeyAccount.place) == a.through { list[i].keyPath = new }
            return list
        }
        for i in out.tunnels.indices where out.tunnels[i].shareRelay == nil && out.tunnels[i].receiver == nil {
            let t = out.tunnels[i]
            if t.agent == nil, Self.same(t.keyPath, old), KeyAccount(t, name: "").id == a.id { out.tunnels[i].keyPath = new }
            if t.jump != nil {
                let c = jumps(t.jumpChain)
                out.tunnels[i].jump = c.last
                if t.viaJumps != nil { out.tunnels[i].viaJumps = Array(c.dropLast()) }
            }
        }
        for i in out.hosts.indices {
            let r = out.hosts[i].resolved(identities)
            if Self.isKey(r.auth), Self.same(r.identity, old), KeyAccount(r.server, name: "").id == a.id {
                if out.hosts[i].identityID != nil {
                    // Others on that login still have the old key.
                    out.hosts[i] = r
                    out.hosts[i].identityID = nil
                }
                out.hosts[i].identity = new
                out.hosts[i].auth = .key
            }
            out.hosts[i].jumps = jumps(out.hosts[i].jumps)
        }
        for i in out.ways.indices { for n in out.ways[i].ways.indices { out.ways[i].ways[n].jumps = jumps(out.ways[i].ways[n].jumps) } }
        return out
    }

    /// At the end: a login shared by hosts that all moved gets the new key,
    /// and they share it again. `before`: what there was at the start.
    public func relinked(_ before: KeyUses, from old: String, to new: String) -> KeyUses {
        var out = self
        for (i, id) in identities.enumerated() where Self.isKey(id.auth) && Self.same(id.identity, old) {
            let mine = before.hosts.filter { $0.identityID == id.id }.map(\.id)
            let all = mine.compactMap { h in hosts.firstIndex { $0.id == h } }
            guard !all.isEmpty, all.allSatisfy({ hosts[$0].identityID == nil && Self.same(hosts[$0].identity, new) && hosts[$0].user == id.user }) else { continue }
            out.identities[i].identity = new
            out.identities[i].auth = .key
            for h in all { out.hosts[h].identityID = id.id }
        }
        return out
    }
}

extension Tunnel {
    /// The key files of `t`, where the two go the same way.
    mutating func takeKeys(of t: Tunnel) {
        keyPath = t.keyPath
        guard jumpChain.map(KeyAccount.place) == t.jumpChain.map(KeyAccount.place) else { return }
        jump = t.jump
        viaJumps = t.viaJumps
    }
}

extension ServerWay {
    var withoutKeys: ServerWay {
        var w = self
        for i in w.jumps.indices { w.jumps[i].keyPath = "" }
        return w
    }
}

// MARK: - On the server

/// The two scripts, and what they answer. Each does nothing to the file
/// before it is told to go on.
public enum KeyScript {
    static let mark = "TUNNELS-KEY"
    public static let go = Data("go\n".utf8)

    /// Finds a key's line. One in a comment, or that vouches for other keys
    /// (cert-authority), isn't it.
    private static let find = #"""
    function at(k,  i,a,b){if($0~/^[ \t]*#/)return 0;i=index($0,k);if(i<2)return 0;a=substr($0,i-1,1);b=substr($0,i+length(k),1);if((a!=" "&&a!="\t")||(b!=""&&b!=" "&&b!="\t"&&b!="\r"))return 0;if(tolower(head(i))~/(^|,)cert-authority([, \t]|$)/)return 0;return i}
    function head(i,  p){p=substr($0,1,i-1);sub(/[^ \t]+[ \t]+$/,"",p);return p}
    """#

    private static func start(old: AgentKey, new: AgentKey) -> String {
        """
        umask 077
        f="$HOME/.ssh/authorized_keys"
        t="$HOME/.ssh/.tunnels-new.$$"
        OLD=\(shellQuote(old.blob)); NEW=\(shellQuote(new.blob)); LINE=\(shellQuote(new.fields.joined(separator: " "))); export OLD NEW LINE
        A=\(shellQuote(find))
        say() { echo "\(mark) $*"; }
        bad() { rm -f "$t"; say bad; exit 0; }
        n() { awk "$A"'{if(at(ENVIRON["'$1'"]))c++}END{print c+0}' "$2"; }
        [ -L "$f" ] && { say elsewhere; exit 0; }
        { [ -f "$f" ] && [ -r "$f" ] && [ -w "$f" ] && [ -w "$HOME/.ssh" ]; } || { say elsewhere; exit 0; }
        o=$(n OLD "$f"); w=$(n NEW "$f"); all=$(awk 'END{print NR}' "$f")

        """
    }

    /// Only over a login that works already: gives the new key a line.
    public static func add(old: String, new: String) -> String? {
        guard let (o, n) = keys(old, new) else { return nil }
        return "sh -c " + shellQuote(start(old: o, new: n) + """
        say has "$o" "$w" "$(ssh -V 2>&1 | head -n 1 | cut -c 1-80)"
        read x || exit 0
        [ "$x" = go ] || exit 0
        cp -p "$f" "$f.tunnels-old" && cp -p "$f" "$t" || bad
        awk "$A"'{print;i=at(ENVIRON["OLD"]);if(i)print head(i) ENVIRON["LINE"]}' "$f" > "$t" || bad
        [ "$(n OLD "$t")" = "$o" ] && [ "$(n NEW "$t")" = "$((w + o))" ] && [ "$(awk 'END{print NR}' "$t")" = "$((all + o))" ] || bad
        cmp -s "$f" "$f.tunnels-old" || bad
        mv -f "$t" "$f" || bad
        say added
        """)
    }

    /// Over the login that proves the new key: takes the old one's line out.
    /// `copy`: the file as it was stays next to it.
    public static func remove(old: String, new: String, copy: Bool = false) -> String? {
        guard let (o, n) = keys(old, new) else { return nil }
        return "sh -c " + shellQuote(start(old: o, new: n) + """
        say has "$o" "$w"
        read x || exit 0
        [ "$x" = go ] || exit 0
        [ "$w" -gt 0 ] || bad
        \(copy ? #"cp -p "$f" "$f.tunnels-old" || bad"# : ":")
        cp -p "$f" "$t" || bad
        awk "$A"'{if(!at(ENVIRON["OLD"]))print}' "$f" > "$t" || bad
        [ "$(n OLD "$t")" = 0 ] && [ "$(n NEW "$t")" = "$w" ] && [ "$(awk 'END{print NR}' "$t")" = "$((all - o))" ] || bad
        mv -f "$t" "$f" || bad
        if [ -f "${f}2" ] && [ "$(n OLD "${f}2")" != 0 ]; then say also; else say removed; fi
        """)
    }

    private static func keys(_ old: String, _ new: String) -> (AgentKey, AgentKey)? {
        let o = AgentKey(socket: "", publicKey: old), n = AgentKey(socket: "", publicKey: new)
        guard o.isWellFormed, n.isWellFormed, o.blob != n.blob, !SafeText.hasInvisible(o.publicKey), !SafeText.hasInvisible(n.publicKey) else { return nil }
        return (o, n)
    }

    public enum Said: Equatable, Sendable {
        /// How often each key is there, and the server's ssh.
        case has(old: Int, new: Int, ssh: String)
        case added, removed
        /// Removed there, and it is in authorized_keys2 as well.
        case also
        /// Its keys aren't in a plain file of the person's own.
        case elsewhere
        case bad
    }

    /// One line of what it said; nil for anything else a server prints.
    static func said(_ line: String) -> Said? {
        let w = line.split(separator: " ", maxSplits: 4).map(String.init)
        guard w.count > 1, w[0] == mark else { return nil }
        switch w[1] {
        case "has":
            guard w.count >= 4, let o = Int(w[2]), let n = Int(w[3]), (0...1000).contains(o), (0...1000).contains(n) else { return nil }
            return .has(old: o, new: n, ssh: w.count > 4 ? w[4] : "")
        case "added": return .added
        case "removed": return .removed
        case "also": return .also
        case "elsewhere": return .elsewhere
        case "bad": return .bad
        default: return nil
        }
    }

    /// OpenSSH takes Ed25519 since 6.5, and keys on a FIDO2 device since 8.2.
    public static func isTooOld(_ ssh: String, for key: KeyFacts) -> Bool {
        guard let r = ssh.range(of: "OpenSSH_") else { return false }
        let p = ssh[r.upperBound...].prefix { $0.isNumber || $0 == "." }.split(separator: ".").compactMap { Int($0) }
        guard let major = p.first else { return false }
        let v = (major, p.count > 1 ? p[1] : 0)
        if key.type.hasPrefix("sk-") { return v < (8, 2) }
        if key.type.contains("mldsa") { return v < (10, 6) }
        return key.type == "ssh-ed25519" && v < (6, 5)
    }
}

/// One of the scripts at work: it says how things are, and waits.
public final class KeyConversation: @unchecked Sendable {
    private let lock = NSCondition()
    private var said: [KeyScript.Said] = []
    private var errors: [String] = []
    private var over = false
    private var child: PipedChild?

    public init() {}

    /// Not on the main thread, like the rest.
    public func start(ssh: String = SSHCommandBuilder.systemSSH, _ arguments: [String], environment: [String: String] = ProcessInfo.processInfo.environment) -> Bool {
        do {
            let c = try PipedChild.start(ssh, arguments: arguments, environment: environment, onLine: { [weak self] d in
                guard let self, let d, let s = KeyScript.said(String(decoding: d, as: UTF8.self)) else { return }
                self.change { if self.said.count < 10 { self.said.append(s) } }
            }, onError: { [weak self] d in
                guard let self, let d else { return }
                self.change { if self.errors.count < 50 { self.errors.append(SafeText.line(String(decoding: d, as: UTF8.self), limit: 300)) } }
            }, onExit: { [weak self] in self?.change { self?.over = true } })
            change { child = c }
            return true
        } catch { return false }
    }

    private func change(_ f: () -> Void) { lock.lock(); f(); lock.broadcast(); lock.unlock() }

    /// The next thing it says, or nil when it ended or took too long.
    public func next(_ limit: TimeInterval) -> KeyScript.Said? {
        let until = Date().addingTimeInterval(limit)
        lock.lock()
        defer { lock.unlock() }
        while said.isEmpty { if over || !lock.wait(until: until) { return said.isEmpty ? nil : said.removeFirst() } }
        return said.removeFirst()
    }

    public func goOn() -> Bool { child?.send(KeyScript.go) == true }

    /// Closing its input ends the script. Nothing is changed without "go".
    public func end() {
        child?.closeInput()
        let until = Date().addingTimeInterval(3)
        lock.lock()
        while !over { if !lock.wait(until: until) { break } }
        let still = !over
        lock.unlock()
        if still { child?.kill() }
    }

    /// Why ssh stopped, from its own words.
    public var reason: ExitReason {
        lock.lock()
        defer { lock.unlock() }
        return FailureClassifier.classify(lines: errors, authenticated: false, exitCode: 255)
    }
}

// MARK: - One after another

public struct KeyRollout: Equatable, Sendable {
    public enum State: Equatable, Sendable {
        case waiting
        /// Giving it the new key.
        case adding
        case checking
        /// In use with the new key. `old`: what became of the old one.
        case replaced(old: Old)
        /// It stays on the old key, and why. Nothing changed there.
        case stays(String)
        /// Something didn't work. The old key still does.
        case failed(String)
    }
    public enum Old: Equatable, Sendable { case removed, alsoElsewhere, unsure }
    public enum Pause: Equatable, Sendable { case first, failed(Int), stopped }

    public private(set) var states: [State]
    public private(set) var pause: Pause?
    private var agreed = false

    public init(count: Int) { states = Array(repeating: .waiting, count: count) }

    public var isRunning: Bool { states.contains { $0 == .adding || $0 == .checking } }
    public var started: Bool { states.contains { $0 != .waiting } }
    public var isDone: Bool { !isRunning && !states.contains(.waiting) }
    public var done: Int { states.filter { if case .replaced = $0 { return true }; return false }.count }

    /// The server to do now. Nil while one is being done, while it waits for
    /// the person, and at the end.
    public mutating func next() -> Int? {
        guard pause == nil, !isRunning, let i = states.firstIndex(of: .waiting) else { return nil }
        states[i] = .adding
        return i
    }

    public mutating func checking(_ i: Int) { if states[i] == .adding { states[i] = .checking } }

    public mutating func finished(_ i: Int, _ s: State) {
        guard states[i] == .adding || states[i] == .checking else { return }
        states[i] = s
        guard states.contains(.waiting), pause == nil else { return }
        switch s {
        case .failed: pause = .failed(i)
        // After the first one that changed: look, then go on.
        case .replaced where !agreed: pause = .first
        default: break
        }
    }

    public mutating func goOn() {
        guard !isRunning else { return }
        // Stopped at the first one, or after it: it was looked at too.
        if pause == .first || done > 0 { agreed = true }
        pause = nil
    }

    /// The one being done is finished first.
    public mutating func stop() { if states.contains(.waiting) { pause = .stopped } }

    /// One that failed, once more, when the person asks.
    public mutating func again(_ i: Int) -> Bool {
        guard !isRunning, case .failed = states[i] else { return false }
        states[i] = .adding
        return true
    }
}

/// Does one server. `plan` gives the two connections, `save` changes what
/// Tunnels uses; both are the app's.
public enum KeyWork {
    public enum Way: Sendable { case go([String], [String: String]), no(String) }

    /// Not on the main thread.
    public static func run(old: String, new: String, ssh: String = SSHCommandBuilder.systemSSH, limit: TimeInterval = 40,
                           first: (_ command: String) -> Way, second: (_ command: String) -> Way,
                           checking: () -> Void, save: () -> Bool) -> KeyRollout.State {
        guard let add = KeyScript.add(old: old, new: new), let remove = KeyScript.remove(old: old, new: new) else { return .failed("One of the two .pub files isn\u{2019}t a public key") }
        let facts = KeyFacts(publicKey: new)
        func talk(_ way: Way) -> (KeyConversation?, String?) {
            switch way {
            case .no(let why): return (nil, why)
            case .go(let args, let env):
                let c = KeyConversation()
                return c.start(ssh: ssh, args, environment: ProcessInfo.processInfo.environment.merging(env) { $1 }) ? (c, nil) : (nil, "ssh didn\u{2019}t start")
            }
        }
        // 1. The new key's line.
        let (a, why) = talk(first(add))
        guard let a else { return .failed(why ?? "") }
        switch a.next(limit) {
        case .has(let o, let n, let version)?:
            if KeyScript.isTooOld(version, for: facts) { a.end(); return .stays("Its ssh is too old for \(facts.name)") }
            if o == 0, n == 0 { a.end(); return .stays("The old key isn\u{2019}t in its authorized_keys") }
            if n == 0 {
                guard a.goOn(), a.next(limit) == .added else { a.end(); return .failed("The new key couldn\u{2019}t be added. Nothing changed") }
            }
        case .elsewhere?: a.end(); return .stays("Its keys are kept in another place")
        case nil:
            a.end()
            return .failed(Wording.keyLogin(a.reason, new: false))
        default: a.end(); return .failed("The new key couldn\u{2019}t be added. Nothing changed")
        }
        a.end()

        // 2. A fresh login with it alone.
        checking()
        let (b, no) = talk(second(remove))
        guard let b else { return .failed(no ?? "") }
        guard let answer = b.next(limit) else {
            b.end()
            return .failed(Wording.keyLogin(b.reason, new: true))
        }
        // 3. From here on Tunnels uses it. Only then the old one goes.
        guard save() else { b.end(); return .failed("The change couldn\u{2019}t be saved here, so the old key stays") }
        guard case .has(let o, _, _) = answer else { b.end(); return .replaced(old: .unsure) }
        if o == 0 { b.end(); return .replaced(old: .removed) }
        guard b.goOn() else { b.end(); return .replaced(old: .unsure) }
        let end = b.next(limit)
        b.end()
        switch end {
        case .removed?: return .replaced(old: .removed)
        case .also?: return .replaced(old: .alsoElsewhere)
        default: return .replaced(old: .unsure)
        }
    }
}

extension Wording {
    static func keyLogin(_ r: ExitReason, new: Bool) -> String {
        switch r {
        case .loginRefused: return new ? "It refused the new key. The old one still works" : "It refused the old key"
        case .unreachable: return "The server didn\u{2019}t answer"
        case .hostKeyChanged: return "Its identity changed. Nothing was sent"
        case .hostKeyUnknown: return "Its identity isn\u{2019}t trusted yet"
        case .closedBeforeLogin: return "The server closed the connection before the login"
        case .noEncryption: return "It has no encryption method that you allow"
        default: return new ? "The new key couldn\u{2019}t be checked. The old one still works" : "It didn\u{2019}t say what is in its authorized_keys"
        }
    }

    /// The table's line for a server: what, more, and the old key there.
    public static func keyStep(_ s: KeyRollout.State, next: Bool, used: Int, limit: Int) -> (title: String, text: String, old: String) {
        switch s {
        case .waiting: return (next ? "Next" : "Waits", "", "Still works")
        case .adding: return ("Adding the new key", "The old one stays for now", "Still works")
        case .checking: return ("Checking the new key", "\(used) of \(limit) logins used", "Still works")
        case .replaced(.removed): return ("Replaced", "New key checked with a fresh login", "Removed")
        case .replaced(.alsoElsewhere): return ("Replaced", "New key checked with a fresh login", "Still in authorized_keys2")
        case .replaced(.unsure): return ("Replaced", "New key checked with a fresh login", "Maybe still there")
        case .stays(let why): return ("Stays on the old key", why, "Kept, only here")
        case .failed(let why): return ("Not replaced", why, "Still works")
        }
    }
}
