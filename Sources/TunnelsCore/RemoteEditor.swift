import Foundation

/// Opening a server's folder in VS Code or Cursor. The editor connects by
/// itself, with `~/.ssh/config`: Tunnels' one key, login limit and host key
/// checks don't cover it, and while its window is open the server can run
/// commands on this computer. So it is asked first, and offered only for a
/// host that the file sends to the same place with one key.
public enum RemoteEditor: String, CaseIterable, Codable, Sendable {
    case vscode, cursor

    public var title: String { self == .vscode ? "VS Code" : "Cursor" }
    public var bundleID: String { self == .vscode ? "com.microsoft.VSCode" : "com.todesktop.230313mzl4w4u92" }

    /// The address that opens `folder` on the host `alias`, or nil when either
    /// is not plain enough to hand to another app. It is opened as an address,
    /// never through a shell.
    public func url(alias: String, folder: String) -> URL? {
        guard Self.isPlain(alias: alias), folder.hasPrefix("/"), folder.utf8.count <= 4_096,
              !SafeText.hasInvisible(folder),
              !folder.split(separator: "/").contains(where: { $0 == ".." || $0 == "." }) else { return nil }
        let ok = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789/-_.~")
        guard let path = folder.addingPercentEncoding(withAllowedCharacters: ok) else { return nil }
        return URL(string: "\(rawValue)://vscode-remote/ssh-remote+\(alias)\(path)")
    }

    static func isPlain(alias: String) -> Bool {
        guard let first = alias.utf8.first, first != UInt8(ascii: "-"), first != UInt8(ascii: "."), alias.utf8.count <= 255 else { return false }
        return alias.utf8.allSatisfy { b in
            (0x30...0x39).contains(b) || (0x41...0x5A).contains(b) || (0x61...0x7A).contains(b) || b == 0x2D || b == 0x2E || b == 0x5F
        }
    }

    public enum Check: Equatable, Sendable {
        /// `alias` in ~/.ssh/config goes to this host, with one key.
        case ready(alias: String)
        /// It isn't there. The lines to add, when they can be written plainly.
        case missing(alias: String, lines: [String]?)
        /// It is there, but names no key, or not only that one: the editor
        /// could offer every key there is, and get the person banned.
        case manyKeys(alias: String, add: [String])
    }

    /// Whether the editor would reach the same host. `name` is what the host
    /// is called in the list.
    public static func check(_ server: Tunnel, name: String, config: SSHConfig, currentUser: String = NSUserName()) -> Check {
        let user = server.user.isEmpty ? currentUser : server.user
        let wanted = server.sshConfigHost ?? name
        let aliases = config.hostAliases.filter { isPlain(alias: $0) }
        // The one of the same name first.
        let ordered = aliases.filter { $0.lowercased() == wanted.lowercased() } + aliases.filter { $0.lowercased() != wanted.lowercased() }
        let match = ordered.first { a in
            let r = config.resolve(a, currentUser: currentUser)
            return r.hostName.lowercased() == server.host.lowercased() && r.port == server.port && r.user == user
                && (r.proxyJump != nil) == (server.jump != nil)
        }
        if let a = match {
            let key = config.resolve(a, currentUser: currentUser).identityFile
            let only = config.value("identitiesonly", for: a)?.lowercased() == "yes"
            if key != nil && only { return .ready(alias: a) }
            var add: [String] = []
            if key == nil { add.append("  IdentityFile \(line(server.keyPath) ?? "~/.ssh/your_key")") }
            if !only { add.append("  IdentitiesOnly yes") }
            return .manyKeys(alias: a, add: add)
        }
        let taken = Set(aliases.map { $0.lowercased() })
        var alias = String(wanted.map { c in c.isASCII && (c.isLetter || c.isNumber || c == "-" || c == "." || c == "_") ? c : "-" }
            .drop { $0 == "-" || $0 == "." }.prefix(60))
        if alias.isEmpty { alias = "server" }
        if taken.contains(alias.lowercased()) { alias += "-tunnels" }
        return .missing(alias: alias, lines: lines(server, alias: alias, user: user))
    }

    private static func lines(_ s: Tunnel, alias: String, user: String) -> [String]? {
        guard let host = line(s.host), let u = line(user), let key = line(s.keyPath), s.jumpChain.count <= 1 else { return nil }
        var out = ["Host \(alias)", "  HostName \(host)", "  User \(u)"]
        if s.port != 22 { out.append("  Port \(s.port)") }
        if let j = s.jump {
            guard let jh = line(j.host), let ju = line(j.user) else { return nil }
            out.append("  ProxyJump \(ju)@\(jh)" + (j.port == 22 ? "" : ":\(j.port)"))
        }
        return out + ["  IdentityFile \(key)", "  IdentitiesOnly yes"]
    }

    /// A value for ~/.ssh/config, quoted when it has a space; nil when it
    /// can't stand on one line there.
    private static func line(_ v: String) -> String? {
        guard !v.isEmpty, !v.hasPrefix("-"), !v.contains("\""), !v.contains("\\"), !SafeText.hasInvisible(v) else { return nil }
        return v.contains(" ") || v.contains("#") ? "\"\(v)\"" : v
    }
}

extension SSHConfig {
    /// The first value of an option for `alias`, as ssh would take it.
    func value(_ key: String, for alias: String) -> String? {
        for b in blocks where Self.matches(b, alias) {
            if let o = b.options.first(where: { $0.key == key }) { return o.args.first }
        }
        return nil
    }
}

extension Wording {
    public static func editorAsk(_ e: RemoteEditor, folder: String, host: String) -> String {
        "Open \(SafeText.line(folder, limit: 80)) on \(SafeText.line(host, limit: 60)) in \(e.title)?"
    }
    public static func editorTrust(_ e: RemoteEditor, host: String) -> (title: String, body: String) {
        ("\(SafeText.line(host, limit: 60)) could run commands on this Mac",
         "\(e.title) gives a server that much trust while a window on it is open. Do this only on servers you trust like your own computer.")
    }
    public static func editorLogins(_ e: RemoteEditor, alias: String) -> (title: String, body: String) {
        ("\(e.title) logs in by itself", "It uses the entry \(alias) in your ~/.ssh/config. Tunnels can’t count or limit those logins.")
    }
    public static func editorMissing(_ e: RemoteEditor, host: String) -> (title: String, body: String) {
        ("\(SafeText.line(host, limit: 60)) isn’t in your ~/.ssh/config",
         "\(e.title) finds servers only there. Without an entry it could try every key you have, and the server could ban you. Add these lines, then open it again. Tunnels never changes that file.")
    }
    public static func editorManyKeys(_ e: RemoteEditor, alias: String) -> (title: String, body: String) {
        ("\(alias) could try every key you have",
         "Its entry in your ~/.ssh/config doesn’t keep \(e.title) to one key, and the server could ban you. Add this under Host \(alias), then open it again. Tunnels never changes that file.")
    }
}
