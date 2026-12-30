import Foundation

/// This computer's own lists, for the setup: read whole, and saved whole or
/// not at all. Used from one thread.
public final class SetupLists {
    private let manager: TunnelManager
    private let hosts: SavedHostStore, logins: SavedIdentityStore, snippets: SnippetStore
    private let keys: SetupKeys
    private let settings: () -> SetupSettings

    public struct All: Equatable {
        public var tunnels: [Tunnel] = [], hosts: [SavedHost] = [], logins: [SavedIdentity] = [], snippets: [Snippet] = []
        var settings = SetupSettings()
    }
    /// What a change did, for what isn't in these files: the settings, and
    /// the passwords of what is gone.
    public struct Done: Equatable {
        public var settings: SetupSettings?
        public var goneHosts: [SavedHost] = [], goneLogins: [SavedIdentity] = []
        /// Hosts that keep the login of a shared one that is gone.
        public var heirs: [UUID: [UUID]] = [:]
    }

    private var stamp: [String] = []
    private var files: All?
    private var made: (from: All, items: [SetupItem], kept: [String])?

    public init(manager: TunnelManager, directory: URL = AppPaths.directory, keys: SetupKeys = .inFolder(), settings: @escaping () -> SetupSettings) {
        self.manager = manager
        self.keys = keys
        self.settings = settings
        hosts = SavedHostStore(url: directory.appendingPathComponent("hosts.json"))
        logins = SavedIdentityStore(url: directory.appendingPathComponent("identities.json"))
        snippets = SnippetStore(url: directory.appendingPathComponent("snippets.json"))
    }

    /// Empty when there is no file, and nil when it is there and can't be
    /// read: that must never look like a list that was emptied.
    private static func list<T: Decodable>(_ url: URL, _ type: T.Type) -> [T]? {
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        return (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode([T].self, from: $0) }
    }

    private static func stamp(_ url: URL) -> String {
        guard let a = try? FileManager.default.attributesOfItem(atPath: url.path) else { return "" }
        return "\((a[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0) \(a[.size] ?? 0) \(a[.systemFileNumber] ?? 0)"
    }

    /// Everything as it is now. The files are read again only when they
    /// changed.
    public func all() -> All? {
        guard manager.loadWarning == nil else { return nil }
        let now = [hosts.url, logins.url, snippets.url].map(Self.stamp)
        if files == nil || now != stamp {
            stamp = now
            files = nil
            if let h = Self.list(hosts.url, SavedHost.self), let l = Self.list(logins.url, SavedIdentity.self), let s = Self.list(snippets.url, Snippet.self) {
                files = All(hosts: h, logins: l, snippets: s)
            }
        }
        guard var a = files else { return nil }
        a.tunnels = manager.tunnels
        a.settings = settings()
        return a
    }

    public func read() -> (items: [SetupItem], kept: [String])? {
        guard let a = all() else { return nil }
        if let made, made.from == a { return (made.items, made.kept) }
        var items: [SetupItem] = [], kept: [String] = []
        for t in a.tunnels { if let i = SetupItem(t) { items.append(i) } else { kept.append("tunnel:" + t.id.uuidString) } }
        for h in a.hosts { if let i = SetupItem(h) { items.append(i) } else { kept.append("host:" + h.id.uuidString) } }
        items += a.logins.map { SetupItem($0) }
        for s in a.snippets { if let i = SetupItem(s) { items.append(i) } else { kept.append("snippet:" + s.id.uuidString) } }
        items.append(SetupItem(a.settings))
        made = (a, items, kept)
        return (items, kept)
    }

    /// Changes that the person looks at first (`SetupMerge.look`).
    public func look(_ mine: SetupItem?, _ theirs: SetupItem) -> Bool {
        guard let a = all() else { return true }
        // A shared login's password must not go to a new address unseen.
        func saved(_ i: SetupItem) -> Bool {
            guard case .host(let h) = i.value, let id = h.identityID else { return false }
            return a.logins.contains { $0.id == id && $0.auth == .password }
        }
        guard let mine else { return saved(theirs) }
        var on = false, secret = saved(theirs), typed = false
        switch mine.value {
        case .tunnel(let t): on = a.tunnels.contains { $0.id == t.id && !$0.paused }
        case .host(let h):
            secret = secret || a.hosts.contains {
                $0.id == h.id && ($0.resolved(a.logins).auth == .password || $0.agentForwarding || !$0.environment.isEmpty || $0.startupSnippet != nil)
            }
        case .snippet(let s): typed = a.hosts.contains { $0.startupSnippet == s.id }
        case .login, .settings: break
        }
        return SetupMerge.look(mine, theirs, on: on, secret: secret, typed: typed)
    }

    /// Nil when it couldn't be saved. Then all of it is as it was.
    public func put(_ take: [String: SetupItem?]) -> Done? {
        guard let old = all() else { return nil }
        var new = old, done = Done()
        func each<T>(_ kind: String, _ list: inout [T], _ id: (T) -> UUID, _ make: (SetupItem, T?) -> T?, gone: (T) -> Void = { _ in }) {
            for (key, item) in take.sorted(by: { $0.key < $1.key }) where key.hasPrefix(kind + ":") {
                let n = list.firstIndex { kind + ":" + id($0).uuidString == key }
                guard let item else {
                    if let n { gone(list[n]); list.remove(at: n) }
                    continue
                }
                guard let v = make(item, n.map { list[$0] }), kind + ":" + id(v).uuidString == key else { continue }
                if let n { list[n] = v } else { list.append(v) }
            }
        }
        each("login", &new.logins, \.id, { $0.identity(over: $1, keys) }) { done.goneLogins.append($0) }
        // Hosts that used a shared login that is gone keep it as their own.
        for l in done.goneLogins {
            for n in new.hosts.indices where new.hosts[n].identityID == l.id {
                new.hosts[n] = new.hosts[n].resolved(old.logins)
                new.hosts[n].identityID = nil
                done.heirs[l.id, default: []].append(new.hosts[n].id)
            }
        }
        each("host", &new.hosts, \.id, { $0.host(over: $1, keys) }) { done.goneHosts.append($0) }
        each("snippet", &new.snippets, \.id, { i, _ in if case .snippet(let s) = i.value { return s }; return nil })
        var gone: Set<UUID> = []
        each("tunnel", &new.tunnels, \.id, { i, t in
            var new = i.tunnel(over: t, keys)
            let group = Tunnel.cleanGroup(new?.group)
            new?.group = group
            return new
        }) { gone.insert($0.id) }
        do {
            if new.logins != old.logins { try logins.save(new.logins) }
            if new.hosts != old.hosts { try hosts.save(new.hosts) }
            if new.snippets != old.snippets { try snippets.save(new.snippets) }
            let changed = new.tunnels.filter { t in old.tunnels.first { $0.id == t.id } != t }
            if !changed.isEmpty || !gone.isEmpty { try manager.take(changed, removing: gone) }
        } catch {
            if new.logins != old.logins { try? logins.save(old.logins) }
            if new.hosts != old.hosts { try? hosts.save(old.hosts) }
            if new.snippets != old.snippets { try? snippets.save(old.snippets) }
            files = nil
            return nil
        }
        files = nil
        if case .settings(let s)?? = take["settings"].map({ $0?.value }) { done.settings = s }
        return done
    }

    /// Who uses a port here. Quick, so without the program's name.
    public func portUser(_ p: Int) -> String? {
        if let t = manager.tunnels.first(where: { Wording.localPorts($0).contains(p) }) { return SafeText.line(t.name, limit: 60) }
        return TunnelValidator.isLocalPortFree(p) ? nil : ""
    }
}
