import AppKit
import CryptoKit
import Network
import Security
import SwiftUI
import TunnelsCore

/// The secrets of Proxmox tokens and the passwords of ESXi users, in the login Keychain and nowhere else.
enum ProxmoxKeychain {
    private static func query(_ id: UUID) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: ProxmoxServer.keychainService, kSecAttrAccount as String: id.uuidString]
    }
    static func save(_ secret: String, for id: UUID) -> Bool {
        SecItemDelete(query(id) as CFDictionary)
        var q = query(id)
        q[kSecValueData as String] = Data(secret.utf8)
        q[kSecAttrLabel as String] = ProxmoxServer.keychainService
        q[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        return SecItemAdd(q as CFDictionary, nil) == errSecSuccess
    }
    static func read(_ id: UUID) -> String? {
        var q = query(id)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }
    static func delete(_ id: UUID) { SecItemDelete(query(id) as CFDictionary) }
}

/// One request over TLS. The certificate is looked at before anything is
/// sent, and nothing is followed to another address.
enum ProxmoxWire {
    struct Certificate: Equatable, Sendable { var sha256: String, trusted: Bool }

    /// Looks at the certificate only: no token is sent.
    static func look(_ s: ProxmoxServer) async -> Result<Certificate, Proxmox.Problem> {
        let seen = Box<Certificate>()
        let r = await run(s, send: nil) { c in seen.value = c; return false }
        if let c = seen.value { return .success(c) }
        if case .failure(let p) = r, p != .certificate { return .failure(p) }
        return .failure(.strange)
    }

    static func ask(_ s: ProxmoxServer, _ a: Proxmox.Ask, secret: String) async -> Result<Data, Proxmox.Problem> {
        guard let request = Proxmox.request(s, a, secret: secret) else { return .failure(.refused) }
        switch await run(s, send: request, allow: { c in s.pin.map { $0 == c.sha256 } ?? c.trusted }) {
        case .failure(let p): return .failure(p)
        case .success(let raw):
            guard let r = Proxmox.answer(raw) else { return .failure(.strange) }
            return Proxmox.check(status: r.status).map { .failure($0) } ?? .success(r.body)
        }
    }

    static func ask(_ s: ProxmoxServer, _ a: ESXi.Ask, session: String? = nil) async -> (answer: ESXi.Answer, session: String?) {
        guard let request = ESXi.request(s, a, session: session) else { return (.no(.refused), nil) }
        switch await run(s, send: request, allow: { c in s.pin.map { $0 == c.sha256 } ?? c.trusted }) {
        case .failure(let p): return (.no(p), nil)
        case .success(let raw):
            guard let r = ESXi.reply(raw) else { return (.no(.strange), nil) }
            return (ESXi.check(status: r.status, r.body), r.session)
        }
    }

    final class Box<T: Sendable>: @unchecked Sendable {
        private let lock = NSLock()
        private var v: T?
        var value: T? { get { lock.lock(); defer { lock.unlock() }; return v } set { lock.lock(); v = newValue; lock.unlock() } }
    }

    private final class Run: @unchecked Sendable {
        // Everything on `queue`.
        let queue = DispatchQueue(label: "tunnels.proxmox")
        var cont: CheckedContinuation<Result<Data, Proxmox.Problem>, Never>?
        var conn: NWConnection?
        var got = Data(), refused = false
        func finish(_ r: Result<Data, Proxmox.Problem>) {
            guard let c = cont else { return }
            cont = nil
            conn?.stateUpdateHandler = nil
            conn?.cancel()
            conn = nil
            c.resume(returning: r)
        }
        func receive() {
            conn?.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [self] d, _, done, error in
                if let d { got += d }
                if got.count > Proxmox.mostBytes + 65_536 { return finish(.failure(.strange)) }
                if Proxmox.isWhole(got) { return finish(.success(got)) }
                if done || error != nil { return finish(got.isEmpty ? .failure(.unreachable("it closed the connection.")) : .success(got)) }
                receive()
            }
        }
    }

    private static func run(_ s: ProxmoxServer, send: Data?, allow: @escaping @Sendable (Certificate) -> Bool) async -> Result<Data, Proxmox.Problem> {
        guard let port = NWEndpoint.Port(rawValue: UInt16(clamping: s.port)), s.port > 0 else { return .failure(.strange) }
        let r = Run()
        let tls = NWProtocolTLS.Options()
        sec_protocol_options_set_min_tls_protocol_version(tls.securityProtocolOptions, .TLSv12)
        let host = s.host
        sec_protocol_options_set_verify_block(tls.securityProtocolOptions, { _, trust, done in
            let t = sec_trust_copy_ref(trust).takeRetainedValue()
            guard let leaf = (SecTrustCopyCertificateChain(t) as? [SecCertificate])?.first else { r.refused = true; return done(false) }
            SecTrustSetPolicies(t, SecPolicyCreateSSL(true, host as CFString))
            let c = Certificate(sha256: SHA256.hash(data: SecCertificateCopyData(leaf) as Data).map { String(format: "%02x", $0) }.joined(), trusted: SecTrustEvaluateWithError(t, nil))
            let ok = allow(c)
            if !ok { r.refused = true }
            done(ok)
        }, r.queue)
        let conn = NWConnection(host: NWEndpoint.Host(s.host), port: port, using: NWParameters(tls: tls))
        return await withCheckedContinuation { cont in
            r.queue.async {
                r.cont = cont
                r.conn = conn
                conn.stateUpdateHandler = { state in
                    switch state {
                    case .ready:
                        guard let send else { return r.finish(.success(Data())) }
                        conn.send(content: send, completion: .contentProcessed { e in if e != nil { r.finish(.failure(.unreachable("the connection broke."))) } })
                        r.receive()
                    case .failed(let e), .waiting(let e): r.finish(.failure(r.refused ? .certificate : why(e)))
                    default: break
                    }
                }
                conn.start(queue: r.queue)
                r.queue.asyncAfter(deadline: .now() + 15) { r.finish(.failure(.unreachable("no answer within 15 s."))) }
            }
        }
    }

    private static func why(_ e: NWError) -> Proxmox.Problem {
        switch e {
        case .posix(let c): return .unreachable(c == .ECONNREFUSED ? "nothing listens on that port." : c == .EHOSTUNREACH || c == .ENETUNREACH || c == .ENETDOWN ? "there is no way to it from this network." : "the connection failed.")
        case .dns: return .unreachable("its name isn\u{2019}t known.")
        case .tls: return .strange
        default: return .unreachable("the connection failed.")
        }
    }
}

/// The logins to ESXi hosts, in memory only. One is used for all readings, as
/// the host counts its sessions and writes each login in its log.
private actor ESXiLogins {
    static let shared = ESXiLogins()
    private struct Login { var server: ProxmoxServer, about: ESXi.About, session: String, counters: ESXi.Counters }
    private var all: [UUID: Login] = [:]

    func end(_ id: UUID) async { if let l = all.removeValue(forKey: id) { _ = await ProxmoxWire.ask(l.server, .logout(l.about), session: l.session) } }

    private func login(_ s: ProxmoxServer, _ password: String) async -> Result<Login, Proxmox.Problem> {
        // Its version first: the password isn't sent to one that isn't read.
        let about: ESXi.About
        switch await ProxmoxWire.ask(s, .about).answer {
        case .no(let p): return .failure(p)
        case .loggedOut: return .failure(.strange)
        case .ok(let d):
            switch ESXi.about(d) {
            case .failure(let p): return .failure(p)
            case .success(let a): if let p = a.problem { return .failure(p) }; about = a
            }
        }
        let r = await ProxmoxWire.ask(s, .login(about, user: s.token, password: password))
        switch r.answer {
        case .no(let p): return .failure(p)
        case .loggedOut: return .failure(.refused)
        case .ok:
            guard let session = r.session else { return .failure(.strange) }
            var l = Login(server: s, about: about, session: session, counters: .init())
            if case .ok(let d) = await ProxmoxWire.ask(s, .counters(about), session: session).answer { l.counters = ESXi.counters(d) }
            return .success(l)
        }
    }

    /// What the user may do is asked each time: a role can grow later.
    func read(_ s: ProxmoxServer, _ password: String) async -> Result<ProxmoxReading, Proxmox.Problem> {
        if let l = all[s.id], !l.server.isSameTarget(as: s) { await end(s.id) }
        for again in [false, true] {
            let l: Login
            if let known = all[s.id] { l = known } else {
                switch await login(s, password) {
                case .failure(let p): return .failure(p)
                case .success(let new): l = new; all[s.id] = new
                }
            }
            switch await ProxmoxWire.ask(s, .everything(l.about), session: l.session).answer {
            case .loggedOut:
                all[s.id] = nil
                if again { return .failure(.refused) }
            case .no(let p): return .failure(p)
            case .ok(let d):
                if let p = await more(s, l, d) { await end(s.id); return .failure(p) }
                var load: Double?
                if let n = l.counters.load, let h = ESXi.hostID(d), case .ok(let x) = await ProxmoxWire.ask(s, .load(l.about, host: h, counter: n), session: l.session).answer { load = ESXi.load(x) }
                return ESXi.reading(d, name: s.name, about: l.about, load: load).map { .success($0) } ?? .failure(.strange)
            }
        }
        return .failure(.strange)
    }

    /// Over the login that is there: this never logs in.
    func traffic(_ s: ProxmoxServer, _ i: ProxmoxReading.Item) async -> ProxmoxReading.Traffic? {
        guard let l = all[s.id], l.server.isSameTarget(as: s), let ask = ESXi.Ask.traffic(of: i, l.about, l.counters),
              case .ok(let d) = await ProxmoxWire.ask(s, ask, session: l.session).answer else { return nil }
        return ESXi.traffic(d, l.counters)
    }

    /// Nil when the user can read, and nothing else.
    private func more(_ s: ProxmoxServer, _ l: Login, _ d: Data) async -> Proxmox.Problem? {
        switch ESXi.roles(d) {
        case .onlyRead: return nil
        case .no(let p): return p
        case .unknown(let ids):
            guard case .ok(let r) = await ProxmoxWire.ask(s, .roles(l.about), session: l.session).answer else { return .tooMuch([]) }
            return ESXi.roles(r, ids)
        }
    }
}

/// The Proxmox servers and ESXi hosts under Servers, how they are now, and what
/// `tunnels mcp` may pass on of them.
@MainActor
final class ProxmoxModel: ObservableObject {
    static let shared = ProxmoxModel()

    struct State: Equatable {
        var reading: ProxmoxReading?
        var readAt: Date?
        var problem: Proxmox.Problem?
        var failures = 0
        var next = Date.distantPast
        var busy = false
        var extras = ProxmoxExtras()
        var asking = false
        /// When the last reading began, and how long it took.
        var began = Date.distantPast
        var took: TimeInterval = 0

        func isDue(_ every: TimeInterval, _ now: Date) -> Bool {
            // The waits after a failure are its own.
            guard failures == 0, let at = readAt, now >= at else { return now >= next }
            return now.timeIntervalSince(at) >= HealthPace.slower(every, took: took)
        }
    }

    /// Refresh was pressed then, and these aren't read since.
    private var asked: [UUID: Date] = [:]
    var isAsking: Bool { !asked.isEmpty }

    /// One that failed keeps its own wait: it has "Try again".
    func askAll(_ now: Date) { for s in servers where states[s.id]?.problem == nil { asked[s.id] = now } }

    @Published private(set) var servers: [ProxmoxServer] = []
    @Published private(set) var states: [UUID: State] = [:]
    /// The one whose details show, instead of a server's: a row of it, or
    /// its connection when there is no `row`.
    @Published var picked: UUID?
    @Published var row: String?
    /// The warnings and the last week of all of them, as for other servers.
    @Published private(set) var book = HealthStore(url: ProxmoxModel.bookURL).load()
    private static var bookURL: URL { AppPaths.directory.appendingPathComponent("proxmox-health.json") }
    private var savedBook = Date()
    /// Its rows that are also read over SSH, by their key: they show that
    /// server's own numbers, and the server isn't listed again.
    @Published private(set) var inside: [ServerKey: ServerKey] = [:]
    /// Its rows that a server's name leads to, which was never read: it shows
    /// there and not by itself, but its numbers aren't taken for the row's.
    @Published private(set) var waiting: [ServerKey: ServerKey] = [:]
    /// Which servers were at a row, by the Proxmox server, as "address:port":
    /// at the next start they aren't listed by themselves before it answers.
    private var remembered = (UserDefaults.standard.dictionary(forKey: "proxmoxPlaces") as? [String: [String]]) ?? [:]
    private var lookedInside = Date.distantPast
    @Published var adding: Draft?
    /// `proxmox.json` is there and can't be read: nothing is written over it.
    @Published private(set) var broken = false

    struct Draft: Identifiable {
        var id = UUID()
        /// Being changed, rather than new.
        var old: ProxmoxServer?
        /// The Terminal host the form is filled in from.
        var from: HostList.Host?
        /// A machine found on the network.
        var found: (name: String, address: String)?
        var kind = ProxmoxServer.Kind.proxmox
    }

    private init() {
        if let l = ProxmoxStore().load() { servers = l } else { broken = true }
        publish()
    }

    /// Every second, from the app's clock.
    func tick(_ now: Date) {
        for s in servers {
            let st = states[s.id] ?? State()
            if !st.busy, asked[s.id] != nil || st.isDue(HealthModel.shared.pace.others, now), st.problem?.stops != true { read(s) }
        }
        if !asked.isEmpty { asked = asked.filter { a in servers.contains { $0.id == a.key } } }
        if now.timeIntervalSince(savedBook) > 600 { saveBook() }
        if abs(now.timeIntervalSince(lookedInside)) >= 5 { look(now) }
    }

    // MARK: How they are

    /// Right after a server or a reading is new, and every few seconds.
    func look(_ now: Date = Date()) {
        lookedInside = now
        let health = HealthModel.shared
        let all = health.servers.map { (host: $0.host, health: health.book[$0.key].latest) }
        let p = ProxmoxReading.places(servers.compactMap { s in states[s.id]?.reading.map { (id: s.id, reading: $0) } }, all)
        if p.same != inside { inside = p.same }
        if p.waiting != waiting { waiting = p.waiting }
        let twice = ProxmoxReading.toldElsewhere(servers.compactMap { s in states[s.id]?.reading.map { (s.id, $0) } }) { self.book[$0].tells(.disk) }
        if twice != toldElsewhere { toldElsewhere = twice }
        var kept: [String: [String]] = [:]
        for s in servers {
            let id = s.id.uuidString
            guard states[s.id]?.reading != nil else { kept[id] = remembered[id]; continue }
            let l = p.same.merging(p.waiting) { a, _ in a }.filter { Proxmox.belongs($0.key.host, to: [s.id]) }.values.map(Self.place).sorted()
            if !l.isEmpty { kept[id] = l }
        }
        if kept != remembered { remembered = kept; UserDefaults.standard.set(kept, forKey: "proxmoxPlaces") }
    }

    private static func place(_ k: ServerKey) -> String { "\(k.host):\(k.port)" }

    /// Servers that aren't listed by themselves: they are at a row, or were
    /// before and the first answer isn't here yet.
    func isPlaced() -> (ServerKey) -> Bool {
        let there = Set(inside.values).union(waiting.values)
        let soon = Set(servers.filter { states[$0.id]?.reading == nil && states[$0.id]?.problem == nil }.flatMap { remembered[$0.id.uuidString] ?? [] })
        return { there.contains($0) || soon.contains(Self.place($0)) }
    }

    /// The server at a row, read or not.
    func placed(_ k: ServerKey) -> HealthModel.Server? { (inside[k] ?? waiting[k]).flatMap { own in HealthModel.shared.servers.first { $0.key == own } } }

    /// Both are the same row, or the server at it.
    func isRow(_ row: ServerKey, _ k: ServerKey) -> Bool { row == k || inside[row] == k || waiting[row] == k }

    /// The server that a row is, when it is read over SSH now.
    func server(_ k: ServerKey, now: Date) -> (server: HealthModel.Server, health: ServerHealth)? {
        let health = HealthModel.shared
        guard let own = inside[k], let s = health.servers.first(where: { $0.key == own }), let h = health.fresh(s, now: now) else { return nil }
        return (s, h)
    }

    /// The same disk is told of at another row (see there).
    @Published private(set) var toldElsewhere: Set<ServerKey> = []

    /// Its warnings, without those that are told over SSH already.
    func kinds(_ l: [HealthBook.Kind], _ k: ServerKey, _ now: Date) -> [HealthBook.Kind] { server(k, now: now) == nil && !toldElsewhere.contains(k) ? l : l.filter { $0 != .disk } }

    /// Those that need a look, for the menu.
    func menuWarnings(now: Date) -> [(item: ProxmoxReading.Item, key: ServerKey, kinds: [HealthBook.Kind])] {
        servers.flatMap { s in fresh(s, now: now).map { i in let k = i.key(s.id); return (i, k, kinds(book.menuWarnings(k, now: now), k, now)) } }.filter { !$0.2.isEmpty }
    }

    private func keep(_ r: ProxmoxReading, of s: ProxmoxServer, at: Date? = nil) {
        var alerts: [(HealthBook.Alert, ProxmoxReading.Item)] = []
        var b = book
        let now = at ?? states[s.id]?.readAt ?? Date()
        for i in r.items { alerts += b.take(i.health, from: i.key(s.id), now: now).map { ($0, i) } }
        book = b
        for (a, i) in alerts where !kinds([a.kind], i.key(s.id), now).isEmpty { Notifier.shared.post(a, name: i.name, i.health) }
        if !alerts.isEmpty { saveBook() }
    }

    func saveBook() {
        savedBook = Date()
        guard !broken else { return }
        book.keep(now: savedBook) { Proxmox.belongs($0, to: servers.map(\.id)) }
        if !servers.isEmpty || FileManager.default.fileExists(atPath: Self.bookURL.path) { try? HealthStore(url: Self.bookURL).save(book) }
    }

    /// What was read a moment ago.
    func fresh(_ s: ProxmoxServer, now: Date) -> [ProxmoxReading.Item] {
        guard let st = states[s.id], let at = st.readAt, now.timeIntervalSince(at) < 300 else { return [] }
        return st.reading?.items ?? []
    }

    func warnings(now: Date) -> Int { servers.map { s in fresh(s, now: now).map { let k = $0.key(s.id); return kinds(book.warnings(k), k, now).count }.reduce(0, +) }.reduce(0, +) }

    /// The row the details are about; nil for the connection.
    func item(_ s: ProxmoxServer) -> ProxmoxReading.Item? { picked == s.id ? row.flatMap { r in states[s.id]?.reading?.items.first { $0.id == r } } : nil }

    /// The first row that needs a look, else the first.
    var firstRow: (server: ProxmoxServer, item: ProxmoxReading.Item)? {
        let all = servers.flatMap { s in (states[s.id]?.reading?.items ?? []).map { (server: s, item: $0) } }
        return all.first { !book.warnings($0.item.key($0.server.id)).isEmpty } ?? all.first
    }

    func pick(_ s: ProxmoxServer, _ i: ProxmoxReading.Item?) { (picked, row, HealthModel.shared.box) = (s.id, i?.id, nil) }

    /// From the menu or a notification. False when it is none of these.
    func pick(_ k: ServerKey) -> Bool {
        for s in servers { if let i = states[s.id]?.reading?.items.first(where: { isRow($0.key(s.id), k) }) { pick(s, i); return true } }
        return false
    }

    func quiet(_ k: ServerKey, until: Date) { book.quiet(k, until: until) }

    func tells(_ k: HealthBook.Kind, _ key: ServerKey) -> Binding<Bool> {
        Binding(get: { self.book[key].tells(k) }, set: { self.book.setTells($0, k, for: key); self.saveBook() })
    }

    func read(_ s: ProxmoxServer) {
        (states[s.id, default: State()].busy, states[s.id, default: State()].began) = (true, Date())
        Task { [weak self] in
            let r = await Self.read(s)
            self?.got(r, from: s)
        }
    }

    /// What the token may do is asked each time: a role can grow later.
    private static func read(_ s: ProxmoxServer, secret given: String? = nil) async -> Result<ProxmoxReading, Proxmox.Problem> {
        let secret: String?
        if let given { secret = given } else { secret = await Task.detached { ProxmoxKeychain.read(s.id) }.value }
        guard let secret else { return .failure(.refused) }
        if s.kind == .esxi {
            // A password that was just typed is tried, not the login from before.
            if given != nil { await ESXiLogins.shared.end(s.id) }
            let r = await ESXiLogins.shared.read(s, secret)
            if given != nil, r.isFailure { await ESXiLogins.shared.end(s.id) }
            return r
        }
        switch await ProxmoxWire.ask(s, .rights, secret: secret) {
        case .failure(let p): return .failure(p)
        case .success(let d): if let p = Proxmox.rights(d) { return .failure(p) }
        }
        switch await ProxmoxWire.ask(s, .resources, secret: secret) {
        case .failure(let p): return .failure(p)
        case .success(let d): return Proxmox.resources(d).map { .success($0) } ?? .failure(.strange)
        }
    }

    private func got(_ r: Result<ProxmoxReading, Proxmox.Problem>, from s: ProxmoxServer) {
        // Removed or changed meanwhile.
        guard isStill(s) else { return }
        var st = states[s.id] ?? State(), lost: [ProxmoxReading.Item] = []
        st.busy = false
        st.took = max(0, Date().timeIntervalSince(st.began))
        if let a = asked[s.id], st.began >= a || r.isFailure { asked[s.id] = nil }
        switch r {
        case .success(let d):
            (st.reading, st.readAt, st.problem, st.failures) = (st.extras.added(to: d), Date(), nil, 0)
        case .failure(let p):
            st.problem = p
            st.failures += 1
            // Another machine may answer there now.
            if p.stops { st.reading = nil }
            // Nobody else says that an ESXi host is off. Not after one hiccup.
            else if s.kind == .esxi, case .unreachable = p, st.failures == 3, let r = st.reading {
                st.reading = r.lost
                lost = r.lost.all(.node)
            }
        }
        st.next = Date().addingTimeInterval(Proxmox.wait(failures: st.failures))
        states[s.id] = st
        look()
        publish()
        if !lost.isEmpty { keep(ProxmoxReading(items: lost), of: s, at: Date()) }
        if st.problem == nil { more(s) }
    }

    private func isStill(_ s: ProxmoxServer) -> Bool { servers.contains { $0.isSameTarget(as: s) } }

    /// The nodes' load and what the guest agents say, a few at a time, right
    /// after a reading that worked. Then the book takes it all as one.
    private func more(_ s: ProxmoxServer) {
        guard var st = states[s.id], let r = st.reading, !st.asking else { return }
        // An ESXi host says it all at once.
        let due = s.kind == .esxi ? [] : st.extras.due(r, now: Date())
        guard !due.isEmpty else { states[s.id] = st; return keep(r, of: s) }
        st.asking = true
        states[s.id] = st
        Task { [weak self] in
            let secret = await Task.detached { ProxmoxKeychain.read(s.id) }.value
            await withTaskGroup(of: (String, Proxmox.Ask, Data?).self) { g in
                var left = due.makeIterator()
                func start() {
                    guard let secret, let n = left.next() else { return }
                    g.addTask { (n.id, n.ask, try? await ProxmoxWire.ask(s, n.ask, secret: secret).get()) }
                }
                for _ in 0..<ProxmoxExtras.atOnce { start() }
                while let (id, ask, d) = await g.next() {
                    guard let self, self.isStill(s) else { g.cancelAll(); return }
                    self.states[s.id]?.extras.got(d, ask, id: id, now: Date())
                    start()
                }
            }
            guard let self else { return }
            self.states[s.id]?.asking = false
            guard self.isStill(s), let st = self.states[s.id], let r = st.reading else { return }
            let full = st.extras.added(to: r)
            self.states[s.id]?.reading = full
            self.look()
            self.keep(full, of: s)
            self.publish()
        }
    }

    /// The last hour's traffic of the row that shows, by its key. Nil in it:
    /// asked, and there is none.
    @Published private(set) var traffic: [ServerKey: ProxmoxReading.Traffic?] = [:]

    /// Once a minute for as long as its details show. Nothing else needs it.
    func followTraffic(_ s: ProxmoxServer, _ i: ProxmoxReading.Item) async {
        let k = i.key(s.id)
        while !Task.isCancelled {
            let t = await Self.traffic(s, i)
            guard !Task.isCancelled, isStill(s) else { return }
            // One that failed leaves what is there, and is tried again soon.
            if t != nil || traffic[k] == nil { traffic[k] = .some(t) }
            try? await Task.sleep(for: .seconds(t == nil ? 20 : 60))
        }
        traffic[k] = nil
    }

    private static func traffic(_ s: ProxmoxServer, _ i: ProxmoxReading.Item) async -> ProxmoxReading.Traffic? {
        if s.kind == .esxi { return await ESXiLogins.shared.traffic(s, i) }
        guard let ask = Proxmox.Ask.traffic(of: i), let secret = await Task.detached(operation: { ProxmoxKeychain.read(s.id) }).value,
              case .success(let d) = await ProxmoxWire.ask(s, ask, secret: secret) else { return nil }
        return Proxmox.traffic(d)
    }

    // MARK: Changing the list

    /// Checks everything before it is kept. Nil when it worked.
    func add(_ s: ProxmoxServer, secret: String) async -> String? {
        guard !broken else { return "proxmox.json in Tunnels\u{2019} folder can\u{2019}t be read. Nothing was changed." }
        if let p = s.problem { return p }
        guard s.takes(secret: secret) else { return s.kind == .esxi ? "Type the password of the ESXi user." : "The secret looks like 12345678-1234-1234-1234-123456789abc. Proxmox shows it once, when you make the token." }
        switch await Self.read(s, secret: secret) {
        case .failure(let p): return Wording.proxmox(p, s.kind)
        case .success(let d):
            guard ProxmoxKeychain.save(secret, for: s.id) else { return "The \(s.kind == .esxi ? "password" : "token") couldn\u{2019}t be saved in your Keychain." }
            var list = servers
            if let i = list.firstIndex(where: { $0.id == s.id }) { list[i] = s } else { list.append(s) }
            guard save(list) else { return "Couldn\u{2019}t save proxmox.json." }
            states[s.id] = State(reading: d, readAt: Date(), next: Date().addingTimeInterval(Proxmox.every))
            // A Mac that leaves the network can't reach it either: only for
            // those who ask to hear about it.
            if s.kind == .esxi, let h = d.all(.node).first, book[h.key(s.id)].tells[.offline] == nil { book.setTells(false, .offline, for: h.key(s.id)) }
            pick(s, nil)
            look()
            publish()
            more(s)
            return nil
        }
    }

    /// Only its name and who may read it: the address, the token and its
    /// secret stay as they are, and nothing is asked.
    func rename(_ s: ProxmoxServer) -> String? {
        if let p = s.problem { return p }
        guard let i = servers.firstIndex(where: { $0.isSameTarget(as: s) }) else { return "Type the \(s.kind == .esxi ? "password" : "secret") again: this isn\u{2019}t the same server and login any more." }
        var l = servers
        (l[i].name, l[i].agents) = (s.name, s.agents)
        guard save(l) else { return "Couldn\u{2019}t save proxmox.json." }
        publish()
        // An ESXi host's row goes by this name.
        if s.kind == .esxi, states[s.id]?.busy != true, states[s.id]?.problem?.stops != true { read(l[i]) }
        return nil
    }

    func setAgents(_ s: ProxmoxServer, _ on: Bool) {
        _ = save(servers.map { var x = $0; if x.id == s.id { x.agents = on }; return x })
        publish()
    }

    func askToRemove(_ s: ProxmoxServer) {
        let alert = NSAlert()
        alert.messageText = "Remove \(s.name)?"
        alert.informativeText = s.kind == .esxi ? "Its password is deleted from your Keychain. Nothing changes on the ESXi host: delete the user there too, if you don\u{2019}t need it any more." : "Its token is deleted from your Keychain. Nothing changes in Proxmox: delete the token there too, if you don\u{2019}t need it any more."
        alert.addButton(withTitle: "Remove").hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn, save(servers.filter { $0.id != s.id }) else { return }
        ProxmoxKeychain.delete(s.id)
        if s.kind == .esxi { Task { await ESXiLogins.shared.end(s.id) } }
        states[s.id] = nil
        ServerChats.shared.drop { $0.host.hasPrefix(Proxmox.keyStart(s.id)) }
        if picked == s.id { (picked, row) = (nil, nil) }
        look()
        saveBook()
        publish()
    }

    private func save(_ l: [ProxmoxServer]) -> Bool {
        guard !broken else { return false }
        do { try ProxmoxStore().save(l) } catch { AppModel.shared.showToast("Couldn\u{2019}t save proxmox.json"); return false }
        servers = l
        return true
    }

    // MARK: For `tunnels mcp`

    /// The last reading, ready for the control socket's own thread. An agent
    /// that asks often gets the same again, and Proxmox hears nothing of it.
    nonisolated private static let shown = ProxmoxWire.Box<[(server: ProxmoxServer, reading: ProxmoxReading?, readAt: Date?, problem: String?)]>()

    private func publish() {
        Self.shown.value = servers.filter(\.agents).map { s in (s, states[s.id]?.reading, states[s.id]?.readAt, states[s.id]?.problem.map { Wording.proxmox($0, s.kind) }) }
    }

    nonisolated static func command() -> ControlResponse {
        let l = shown.value ?? []
        guard !l.isEmpty else { return ControlResponse(ok: false, message: "No Proxmox or ESXi server is shared with agents. The person can add one under Servers in Tunnels, and turn on \u{201C}Agents may read it\u{201D}.") }
        return ControlResponse(ok: true, message: Wording.proxmoxText(l, now: Date()))
    }
}

private extension Result {
    var isFailure: Bool { if case .failure = self { return true }; return false }
}
