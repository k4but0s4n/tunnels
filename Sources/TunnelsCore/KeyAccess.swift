import Foundation

// Who can get in to a server: the keys in the account's authorized_keys, read
// over a login that works, and one of them taken off every server.

/// A key that a server lets in.
public struct FoundKey: Codable, Equatable, Hashable, Sendable {
    public var type: String
    public var blob: String
    /// Only a note that somebody wrote.
    public var comment: String
    /// It vouches for other keys, so more than one can get in with it.
    public var vouches: Bool
    /// It may only do some things there, or come from some places.
    public var limited: Bool

    public var publicKey: String { "\(type) \(blob)" }
    /// "SHA256:5Wie0…". Asks ssh-keygen: not on the main thread.
    public func fingerprint() -> String { HostKeys.fingerprint(publicKey: publicKey) ?? "" }

    /// A line of authorized_keys. Nil: a comment, or nothing that is a key.
    public init?(line: String) {
        let line = line.trimmingCharacters(in: .whitespaces)
        guard !line.isEmpty, !line.hasPrefix("#") else { return nil }
        // Options come first, and can hold spaces in quotes.
        var words: [(text: String, end: String.Index)] = [], word = "", quoted = false, at = line.startIndex
        while at < line.endIndex, words.count < 3 {
            let c = line[at], next = line.index(after: at)
            if c == "\\", quoted, next < line.endIndex, line[next] == "\"" { word += "\\\""; at = line.index(after: next); continue }
            if c == "\"" { quoted.toggle() }
            if !quoted, c == " " || c == "\t" { if !word.isEmpty { words.append((word, next)); word = "" } } else { word.append(c) }
            at = next
        }
        if !word.isEmpty, words.count < 3 { words.append((word, line.endIndex)) }
        func isType(_ s: String) -> Bool { ["ssh-", "ecdsa-", "sk-"].contains { s.hasPrefix($0) } && !s.contains("\"") && !s.contains("=") && !s.contains(",") }
        guard let i = words.prefix(2).firstIndex(where: { isType($0.text) }), words.count > i + 1,
              AgentKey(socket: "", publicKey: words[i].text + " " + words[i + 1].text).isWellFormed else { return nil }
        type = SafeText.line(words[i].text, limit: 80)
        blob = words[i + 1].text
        comment = SafeText.line(String(line[words[i + 1].end...]).trimmingCharacters(in: .whitespaces), limit: 80)
        let options = i == 1 ? words[0].text.lowercased() : ""
        vouches = options == "cert-authority" || options.hasPrefix("cert-authority,") || options.hasSuffix(",cert-authority") || options.contains(",cert-authority,")
        limited = i == 1 && !vouches
    }
}

/// What a server said about its account's keys.
public struct KeyAccess: Codable, Equatable, Sendable {
    public var at: Date
    public var keys: [FoundKey]
    public init(at: Date = Date(), keys: [FoundKey]) { self.at = at; self.keys = keys }

    public enum Problem: Error, Equatable, Sendable {
        /// Its keys aren't in a file of the person's own.
        case elsewhere
        case login(String)
    }

    static let most = 300

    /// Only reads. The end is marked, so that a part isn't taken for all.
    public static let command = "sh -c " + shellQuote(#"""
    f="$HOME/.ssh/authorized_keys"
    [ -f "$f" ] && [ -r "$f" ] || { [ -e "$f" ] && echo "TUNNELS-KEY elsewhere" && exit 0; }
    for x in "$f" "${f}2"; do [ -f "$x" ] && [ -r "$x" ] && head -c 200000 "$x" | awk 'NR<=300 && length($0)<20000{print "TUNNELS-KEY line " $0}'; done
    echo "TUNNELS-KEY end"
    """#)

    static func parse(_ text: String) -> Result<KeyAccess, Problem>? {
        var keys: [FoundKey] = [], ended = false
        for l in text.split(whereSeparator: \.isNewline) {
            if l == "TUNNELS-KEY elsewhere" { return .failure(.elsewhere) }
            if l == "TUNNELS-KEY end" { ended = true; break }
            guard l.hasPrefix("TUNNELS-KEY line "), keys.count < most, let k = FoundKey(line: String(l.dropFirst(17))), !keys.contains(where: { $0.blob == k.blob }) else { continue }
            keys.append(k)
        }
        return ended ? .success(KeyAccess(keys: keys)) : nil
    }

    /// Not on the main thread.
    public static func read(_ way: KeyWork.Way, ssh: String = SSHCommandBuilder.systemSSH, limit: TimeInterval = 30) -> Result<KeyAccess, Problem> {
        switch way {
        case .no(let why): return .failure(.login(why))
        case .go(let args, let env):
            guard let p = Spawn.start(ssh, args, environment: env.mapValues { Optional($0) }) else { return .failure(.login("ssh didn\u{2019}t start")) }
            if !p.wait(limit) { p.stop() }
            let r = p.result()
            if let found = parse(r.stdout) { return found }
            guard r.status == 255 else { return .failure(.elsewhere) }
            return .failure(.login(Wording.keyLogin(FailureClassifier.classify(lines: r.stderr.split(separator: "\n").suffix(50).map { SafeText.line(String($0), limit: 300) }, authenticated: false, exitCode: 255), new: false)))
        }
    }
}

/// One key, and the servers of the list that it opens.
public struct ForeignKey: Equatable, Sendable, Identifiable {
    public var key: FoundKey
    public var servers: [KeyServer]
    /// As the person called it.
    public var name: String?
    public var id: String { key.blob }
    public var title: String { name ?? (key.comment.isEmpty ? "A key without a name" : key.comment) }

    /// Every key on the servers that isn't on this computer. Unknown ones come first.
    public static func all(_ servers: [KeyServer], _ book: ServerCheckBook, here: Set<String>) -> [ForeignKey] {
        var out: [ForeignKey] = []
        for s in servers {
            for k in book.access[s.id]?.keys ?? [] where !here.contains(k.blob) {
                if let i = out.firstIndex(where: { $0.key.blob == k.blob }) {
                    out[i].servers.append(s)
                    if out[i].key.comment.isEmpty { out[i].key.comment = k.comment }
                } else { out.append(ForeignKey(key: k, servers: [s], name: book.names[k.blob])) }
            }
        }
        return out.enumerated().sorted { (($0.element.name == nil ? 0 : 1), -$0.element.servers.count, $0.offset) < (($1.element.name == nil ? 0 : 1), -$1.element.servers.count, $1.offset) }.map(\.element)
    }
}

/// Takes a key off a server, over a fresh login with the person's own.
public enum KeyTakeOff {
    public enum End: Equatable, Sendable { case removed, alsoElsewhere, wasGone, stays(String) }

    /// `mine`: the public key that the login uses. Not on the main thread.
    public static func run(gone: String, mine: String, ssh: String = SSHCommandBuilder.systemSSH, limit: TimeInterval = 40, login: (_ command: String) -> KeyWork.Way) -> End {
        guard let command = KeyScript.remove(old: gone, new: mine, copy: true) else { return .stays("That is the key you log in with") }
        switch login(command) {
        case .no(let why): return .stays(why)
        case .go(let args, let env):
            let c = KeyConversation()
            guard c.start(ssh: ssh, args, environment: ProcessInfo.processInfo.environment.merging(env) { $1 }) else { return .stays("ssh didn\u{2019}t start") }
            defer { c.end() }
            switch c.next(limit) {
            case .has(let there, let own, _)?:
                // Another way in could be why the login worked.
                guard own > 0 else { return .stays("Your own key isn\u{2019}t in its list, so nothing was changed") }
                guard there > 0 else { return .wasGone }
                guard c.goOn() else { return .stays("The connection ended before the change") }
                switch c.next(limit) {
                case .removed?: return .removed
                case .also?: return .alsoElsewhere
                case .bad?: return .stays("Its list of keys couldn\u{2019}t be changed")
                default: return .stays("It didn\u{2019}t say whether the key is gone. Read it again")
                }
            case .elsewhere?: return .stays("Its keys are kept in another place")
            case nil: return .stays(c.reason == .loginRefused ? "It didn\u{2019}t accept your key" : Wording.keyLogin(c.reason, new: false))
            default: return .stays("Its list of keys couldn\u{2019}t be changed")
            }
        }
    }
}
