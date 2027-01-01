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

    /// The editor's command on Linux.
    public var command: String { self == .vscode ? "code" : "cursor" }

    /// What that command takes to open `folder` on the host `alias`, each word
    /// on its own, never through a shell; nil when `url` would be.
    public func arguments(alias: String, folder: String) -> [String]? {
        guard let u = url(alias: alias, folder: folder)?.absoluteString else { return nil }
        return ["--folder-uri", "vscode-remote://" + u.dropFirst("\(rawValue)://vscode-remote/".count)]
    }

    /// Where the command is. A window started from the desktop may have a
    /// short `PATH`, so the usual places are looked in too.
    public func installed(path: String, home: String, isExecutable: (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) }) -> String? {
        let usual = ["/usr/local/bin", "/usr/bin", "/snap/bin", home + "/.local/bin", "/var/lib/flatpak/exports/bin"]
        // Only whole paths: "." in PATH would run whatever lies there.
        return (path.split(separator: ":").map(String.init) + usual).filter { $0.hasPrefix("/") }
            .map { $0 + "/" + command }.first(where: isExecutable)
    }

    /// The desktop entry that opens this editor's `vscode:` or `cursor:`
    /// addresses, for one installed with no command on `PATH`, as an AppImage
    /// is. `data` is `XDG_DATA_HOME` and `XDG_DATA_DIRS`; the first wins.
    public func desktopEntry(data: [String],
                             list: (String) -> [String] = { (try? FileManager.default.contentsOfDirectory(atPath: $0)) ?? [] },
                             read: (String) -> String? = { try? String(contentsOfFile: $0, encoding: .utf8) }) -> String? {
        var seen: Set<String> = []
        for folder in data where folder.hasPrefix("/") {
            let apps = folder + "/applications"
            // A file hides one of the same name further down, as on any desktop.
            for name in list(apps).sorted() where name.hasSuffix(".desktop") && seen.insert(name).inserted {
                guard let text = read(apps + "/" + name) else { continue }
                let lines = text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
                if !lines.contains("Hidden=true"), lines.contains(where: { l in
                    l.hasPrefix("MimeType=") && l.dropFirst(9).split(separator: ";").contains("x-scheme-handler/\(rawValue)")
                }) { return apps + "/" + name }
            }
        }
        return nil
    }

    static func isPlain(alias: String) -> Bool {
        guard let first = alias.utf8.first, first != UInt8(ascii: "-"), first != UInt8(ascii: "."), alias.utf8.count <= 255 else { return false }
        return alias.utf8.allSatisfy { b in
            (0x30...0x39).contains(b) || (0x41...0x5A).contains(b) || (0x61...0x7A).contains(b) || b == 0x2D || b == 0x2E || b == 0x5F
        }
    }

    public enum Check: Equatable, Sendable {
        /// `alias` in ~/.ssh/config goes to this host, and it and its jump
        /// hosts are each tried with one key, or with a password only.
        /// `address`: the entry's own, when it isn't the one Tunnels uses.
        case ready(alias: String, address: String?)
        /// It isn't there. The lines to add, when they can be written plainly.
        /// `elsewhere`: the entry of the same name, which goes to another place.
        case missing(alias: String, lines: [String]?, elsewhere: String?)
        /// It is there, but it (or a jump host of it, `alias`) names no key, or
        /// not only that one: the editor could offer every key there is, and
        /// get the person banned. `add` is empty when it names several keys:
        /// then lines have to go, not come.
        case manyKeys(alias: String, add: [String])
        /// A `Match` block there could change where it goes or which keys it
        /// tries, and Tunnels doesn't work those out: it doesn't guess.
        case unclear
    }

    /// Whether the editor would reach the same host. `name` is what the host
    /// is called in the list; `password`: it logs in with one, not with a key.
    ///
    /// An entry often has the host's short name and another address for it. A
    /// name proves nothing, so that one counts only when known_hosts has the
    /// same host key for both addresses: `keys` gives those of an address.
    public static func check(_ server: Tunnel, name: String, password: Bool = false, config: SSHConfig,
                             currentUser: String = NSUserName(),
                             keys: (_ host: String, _ port: Int) -> [String] = { HostKeys.ownFingerprints(host: $0, port: $1) }) -> Check {
        if config.matchCouldChangeLogin { return .unclear }
        let user = server.user.isEmpty ? currentUser : server.user
        let wanted = server.sshConfigHost ?? name
        let aliases = config.hostAliases.filter { isPlain(alias: $0) }
        // The one of the same name first.
        let ordered = aliases.filter { $0.lowercased() == wanted.lowercased() } + aliases.filter { $0.lowercased() != wanted.lowercased() }
        func leads(_ a: String, there: (SSHConfig.Resolved) -> Bool) -> Bool {
            let r = config.resolve(a, currentUser: currentUser), hops = config.hops(for: a, currentUser: currentUser)
            return there(r) && r.user == user
                && hops.count == server.jumpChain.count
                && zip(hops, server.jumpChain).allSatisfy { h, j in
                    h.host.lowercased() == j.host.lowercased() && h.port == j.port && h.user == (j.user.isEmpty ? currentUser : j.user)
                }
        }
        let names = [wanted.lowercased(), server.host.lowercased()]
        let match = ordered.first { leads($0) { $0.hostName.lowercased() == server.host.lowercased() && $0.port == server.port } }
            ?? ordered.first { a in
                names.contains(a.lowercased()) && leads(a) { r in
                    !Set(keys(server.host, server.port)).isDisjoint(with: keys(r.hostName, r.port))
                }
            }
        if let a = match {
            if let add = missingLimit(a, login: login(server, password: password), config: config) { return .manyKeys(alias: a, add: add) }
            for (h, j) in zip(config.hops(for: a, currentUser: currentUser), server.jumpChain) {
                guard let add = missingLimit(h.alias, login: key(j.keyPath), config: config) else { continue }
                let known = config.hostAliases.contains { $0.lowercased() == h.alias.lowercased() }
                return .manyKeys(alias: h.alias, add: known || add.isEmpty ? add : ["Host \(h.alias)"] + add)
            }
            let address = config.resolve(a, currentUser: currentUser).hostName
            return .ready(alias: a, address: address.lowercased() == server.host.lowercased() ? nil : address)
        }
        let taken = Set(aliases.map { $0.lowercased() })
        var alias = String(wanted.map { c in c.isASCII && (c.isLetter || c.isNumber || c == "-" || c == "." || c == "_") ? c : "-" }
            .drop { $0 == "-" || $0 == "." }.prefix(60))
        if alias.isEmpty { alias = "server" }
        if taken.contains(alias.lowercased()) { alias += "-tunnels" }
        return .missing(alias: alias, lines: lines(server, alias: alias, user: user, login: login(server, password: password)),
                        elsewhere: ordered.first { names.contains($0.lowercased()) })
    }

    /// What an entry lacks to be tried with one key only; nil when it is.
    private static func missingLimit(_ alias: String, login: [String]?, config: SSHConfig) -> [String]? {
        if config.value("pubkeyauthentication", for: alias)?.lowercased() == "no" { return nil }
        let keys = config.identityFiles(for: alias)
        if keys.count > 1 { return [] }
        let only = config.value("identitiesonly", for: alias)?.lowercased() == "yes"
        if keys.count == 1 { return only ? nil : ["  IdentitiesOnly yes"] }
        let add = login ?? ["  IdentityFile ~/.ssh/your_key", "  IdentitiesOnly yes"]
        return only ? add.filter { !$0.contains("IdentitiesOnly") } : add
    }

    /// How it logs in, as lines that let ssh try nothing else.
    private static func login(_ s: Tunnel, password: Bool) -> [String]? {
        if password { return ["  PubkeyAuthentication no"] }
        guard let k = s.agent else { return key(s.keyPath) }
        // The agent's key, by the public key file Tunnels gives ssh too.
        guard let socket = line(short(k.socketPath)), let file = key(short(k.identityFile.path)) else { return nil }
        return ["  IdentityAgent \(socket)"] + file
    }

    private static func key(_ path: String) -> [String]? { line(path).map { ["  IdentityFile \($0)", "  IdentitiesOnly yes"] } }

    private static func short(_ path: String) -> String { SSHConfig.collapseHome(path, home: NSHomeDirectory()) }

    /// Each jump host gets an entry of its own: ssh logs in to it with that,
    /// and without one it would try every key there.
    private static func lines(_ s: Tunnel, alias: String, user: String, login: [String]?) -> [String]? {
        guard let host = line(s.host), let u = line(user), let login else { return nil }
        var out = ["Host \(alias)", "  HostName \(host)", "  User \(u)"]
        if s.port != 22 { out.append("  Port \(s.port)") }
        let chain = s.jumpChain
        let names = chain.indices.map { alias + "-jump" + (chain.count > 1 ? "\($0 + 1)" : "") }
        if !names.isEmpty { out.append("  ProxyJump " + names.joined(separator: ",")) }
        out += login
        for (n, j) in zip(names, chain) {
            guard let jh = line(j.host), let ju = line(j.user), let k = key(j.keyPath) else { return nil }
            out += ["", "Host \(n)", "  HostName \(jh)", "  User \(ju)"]
            if j.port != 22 { out.append("  Port \(j.port)") }
            out += k
        }
        return out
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

    /// A `Match` block sets something that decides where ssh goes or how it logs in.
    var matchCouldChangeLogin: Bool {
        let deciding: Set = ["hostname", "user", "port", "proxyjump", "proxycommand", "identityfile", "identitiesonly",
                             "identityagent", "certificatefile", "pkcs11provider", "pubkeyauthentication"]
        return blocks.contains { b in b.patterns.isEmpty && b.options.contains { deciding.contains($0.key) } }
    }

    /// Every key file `alias` names: ssh adds them up over all that matches.
    func identityFiles(for alias: String) -> [String] {
        var out: [String] = []
        for b in blocks where Self.matches(b, alias) {
            for o in b.options where o.key == "identityfile" {
                if let f = o.args.first, f.lowercased() != "none", !out.contains(f) { out.append(f) }
            }
        }
        return out
    }

    struct Hop: Equatable { var alias: String, host: String, port: Int, user: String }

    /// The jump hosts of `alias`, in order, each with its own entry applied.
    /// ssh reaches the first one by that one's own ProxyJump, if it has one.
    func hops(for alias: String, currentUser: String) -> [Hop] {
        var out = ownHops(for: alias, currentUser: currentUser), seen: Set = [alias.lowercased()]
        while let first = out.first?.alias, seen.insert(first.lowercased()).inserted {
            let before = ownHops(for: first, currentUser: currentUser)
            // Under Host *, a jump host names itself: that adds no way there.
            if before.count == 1 && before[0].alias.lowercased() == first.lowercased() { break }
            out = before + out
        }
        return out
    }

    private func ownHops(for alias: String, currentUser: String) -> [Hop] {
        guard let v = value("proxyjump", for: alias), v.lowercased() != "none" else { return [] }
        return v.split(separator: ",").map { part in
            var spec = part.trimmingCharacters(in: .whitespaces)
            if spec.hasPrefix("ssh://") { spec = String(spec.dropFirst(6)) }
            var user: String?, port: Int?
            if let at = spec.lastIndex(of: "@") { user = String(spec[..<at]); spec = String(spec[spec.index(after: at)...]) }
            if spec.hasPrefix("[") || spec.filter({ $0 == ":" }).count == 1, let (h, p) = Self.splitHostPort(spec) { spec = h; port = p }
            let r = resolve(spec, currentUser: currentUser)
            return Hop(alias: spec, host: r.hostName, port: port ?? r.port, user: user ?? r.user)
        }
    }
}

extension Wording {
    public static func editorAsk(_ e: RemoteEditor, folder: String, host: String) -> String {
        "Open \(SafeText.line(folder, limit: 80)) on \(SafeText.line(host, limit: 60)) in \(e.title)?"
    }
    public static func editorTrust(_ e: RemoteEditor, host: String) -> (title: String, body: String) {
        ("\(SafeText.line(host, limit: 60)) could run commands on \(here)",
         "\(e.title) gives a server that much trust while a window on it is open. Do this only on servers you trust like your own computer.")
    }
    public static func editorLogins(_ e: RemoteEditor, alias: String, address: String?, postQuantum: Bool = false) -> (title: String, body: String) {
        ("\(e.title) logs in by itself", "It uses the entry \(alias) in your ~/.ssh/config\(address.map { ", which goes to \(SafeText.line($0, limit: 80)) and has the same host key" } ?? ""). Tunnels can’t count or limit those logins.\(postQuantum ? " You require post-quantum encryption for this server, and \(e.title) only follows that when the entry has the line KexAlgorithms \(EncryptionRules.usual)." : "")")
    }
    /// Why it can't be opened yet, and what to do. `lines`: there are some to copy.
    public static func editorMissing(_ e: RemoteEditor, host: String, elsewhere: String?, lines: Bool, password: Bool) -> (title: String, body: String) {
        let name = SafeText.line(host, limit: 60)
        let todo = lines ? "Add these lines, then open it again."
            : "Add an entry for it with one IdentityFile and IdentitiesOnly yes, then open it again."
        let asks = password ? " \(e.title) will ask you for the password." : ""
        if let elsewhere {
            return ("\(elsewhere) in your ~/.ssh/config may go to another server",
                    "Its address, user or jump host isn’t the one Tunnels uses for \(name), and nothing shows it’s the same server. \(todo)\(asks) Tunnels never changes that file.")
        }
        return ("\(name) isn’t in your ~/.ssh/config",
                "\(e.title) finds servers only there. Without an entry it could try every key you have, and the server could ban you. \(todo)\(asks) Tunnels never changes that file.")
    }
    public static func editorUnclear(_ e: RemoteEditor) -> String {
        "Your ~/.ssh/config has Match rules for logins, so Tunnels can’t tell what \(e.title) would do"
    }
    /// `lines` false: its entry names several keys.
    public static func editorManyKeys(_ e: RemoteEditor, alias: String, lines: Bool = true) -> (title: String, body: String) {
        lines ? ("\(alias) could try every key you have",
                 "Its entry in your ~/.ssh/config doesn’t keep \(e.title) to one key, and the server could ban you. Add this under Host \(alias), then open it again. Tunnels never changes that file.")
            : ("\(alias) tries more than one key",
               "Your ~/.ssh/config names several keys for it, and the server could ban you after a few refused ones. Leave one IdentityFile for Host \(alias), then open it again. Tunnels never changes that file.")
    }
}
