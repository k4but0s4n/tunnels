import AppKit
import LocalAuthentication
import Security
import SwiftUI
import TunnelsCore

/// The tenants' API keys, in the login Keychain and nowhere else.
enum SASEKeychain {
    private static let service = "Tunnels SASE"
    private static func query(_ id: UUID) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: id.uuidString]
    }
    static func save(_ key: String, for id: UUID) -> Bool {
        let d = Data(key.utf8)
        var status = SecItemUpdate(query(id) as CFDictionary, [kSecValueData as String: d] as CFDictionary)
        if status == errSecItemNotFound {
            var q = query(id)
            q[kSecValueData as String] = d
            q[kSecAttrLabel as String] = service
            q[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            status = SecItemAdd(q as CFDictionary, nil)
        }
        return status == errSecSuccess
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

/// An MCP server at a web address. Nothing is followed to another address,
/// so that the key goes only where the person said.
final class SASEWeb: NSObject, MCPWire, URLSessionDataDelegate, @unchecked Sendable {
    private let url: URL, headers: [String: String]
    private var session: URLSession?
    private let lock = NSCondition()
    // Under `lock`.
    private var mcp: String?
    private var task: URLSessionTask?
    private var status = 0, body = Data(), id: Int?, done: Result<Data?, MCPClient.Problem>?

    init(_ url: URL, _ headers: [String: String]) {
        self.url = url
        self.headers = headers
        super.init()
        let c = URLSessionConfiguration.ephemeral
        c.httpShouldSetCookies = false
        c.urlCache = nil
        session = URLSession(configuration: c, delegate: self, delegateQueue: nil)
    }

    private func request(_ method: String, _ timeout: TimeInterval) -> URLRequest {
        var r = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        r.httpMethod = method
        for (k, v) in headers { r.setValue(v, forHTTPHeaderField: k) }
        if let mcp { r.setValue(mcp, forHTTPHeaderField: "Mcp-Session-Id") }
        return r
    }

    func send(_ message: Data, id: Int?, timeout: TimeInterval) throws -> Data? {
        lock.lock()
        defer { lock.unlock() }
        guard let session else { throw MCPClient.Problem.gone }
        var r = request("POST", timeout)
        r.httpBody = message
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
        (self.id, status, body, done) = (id, 0, Data(), nil)
        let t = session.dataTask(with: r)
        task = t
        t.resume()
        let until = Date().addingTimeInterval(timeout)
        while done == nil { if !lock.wait(until: until) { break } }
        task = nil
        t.cancel()
        guard let done else { throw MCPClient.Problem.slow }
        return try done.get()
    }

    /// With `lock` held.
    private func finish(_ r: Result<Data?, MCPClient.Problem>) {
        if done == nil { done = r }
        lock.broadcast()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    func urlSession(_ session: URLSession, dataTask t: URLSessionDataTask, didReceive response: URLResponse, completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        lock.lock()
        defer { lock.unlock() }
        guard t == task, let r = response as? HTTPURLResponse else { return completionHandler(.cancel) }
        status = r.statusCode
        if let s = r.value(forHTTPHeaderField: "Mcp-Session-Id") { mcp = s }
        guard (200..<300).contains(status) else {
            finish(.failure(.status(status)))
            return completionHandler(.cancel)
        }
        if id == nil { finish(.success(nil)) }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask t: URLSessionDataTask, didReceive data: Data) {
        lock.lock()
        defer { lock.unlock() }
        guard t == task, done == nil, let id else { return }
        body += data
        if body.count > MCPClient.mostBytes { return finish(.failure(.strange)) }
        // A stream may stay open after the answer.
        if body.suffix(2) == Data("\n\n".utf8) || body.suffix(4) == Data("\r\n\r\n".utf8), let a = MCPClient.answer(in: body, to: id) { finish(.success(a)) }
    }

    func urlSession(_ session: URLSession, task t: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock()
        defer { lock.unlock() }
        guard t == task, done == nil else { return }
        if let e = error as? URLError { return finish(.failure(e.code == .timedOut ? .slow : status == 0 ? .noStart : .gone)) }
        guard let id else { return finish(.success(nil)) }
        finish(MCPClient.answer(in: body, to: id).map { .success($0) } ?? .failure(.strange))
    }

    func end() {
        lock.lock()
        defer { lock.unlock() }
        guard let s = session else { return }
        session = nil
        // The server needn't keep this session.
        if mcp != nil { s.dataTask(with: request("DELETE", 10)).resume() }
        s.finishTasksAndInvalidate()
    }
}

/// A question to Check Point's API, and nothing followed to another address.
enum SASEFetch {
    /// Under the lock of `Calls`.
    private final class Call: @unchecked Sendable {
        var status = 0, body = Data(), failed = false
        /// More than any answer is: it was cut off, and can't be read.
        var over = false
        let done = DispatchSemaphore(value: 0)
    }
    private final class Calls: NSObject, URLSessionDataDelegate, @unchecked Sendable {
        private let lock = NSLock()
        private var all: [Int: Call] = [:]
        private func with(_ t: URLSessionTask, _ body: (Call) -> Void) {
            lock.lock()
            defer { lock.unlock() }
            if let c = all[t.taskIdentifier] { body(c) }
        }
        func add(_ c: Call, _ t: URLSessionTask) { lock.lock(); all[t.taskIdentifier] = c; lock.unlock() }
        func remove(_ t: URLSessionTask) { lock.lock(); all[t.taskIdentifier] = nil; lock.unlock() }

        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
        func urlSession(_ session: URLSession, dataTask t: URLSessionDataTask, didReceive response: URLResponse, completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
            with(t) { $0.status = (response as? HTTPURLResponse)?.statusCode ?? 0 }
            completionHandler(.allow)
        }
        func urlSession(_ session: URLSession, dataTask t: URLSessionDataTask, didReceive data: Data) {
            with(t) { c in
                guard !c.over else { return }
                c.body += data
                if c.body.count > MCPClient.mostBytes { c.over = true; t.cancel() }
            }
        }
        func urlSession(_ session: URLSession, task t: URLSessionTask, didCompleteWithError error: Error?) {
            with(t) { c in
                c.failed = error != nil && !c.over
                c.done.signal()
            }
        }
    }
    private static let calls = Calls()
    private static let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.httpShouldSetCookies = false
        c.urlCache = nil
        return URLSession(configuration: c, delegate: calls, delegateQueue: nil)
    }()

    /// Blocks.
    static func send(_ method: String, _ url: URL, _ headers: [String: String], _ body: Data?) throws -> (status: Int, body: Data) {
        var r = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        r.httpMethod = method
        r.httpBody = body
        for (k, v) in headers { r.setValue(v, forHTTPHeaderField: k) }
        let c = Call(), t = session.dataTask(with: r)
        calls.add(c, t)
        t.resume()
        let came = c.done.wait(timeout: .now() + 30) == .success
        calls.remove(t)
        guard came, !c.failed, c.status != 0 else {
            t.cancel()
            throw URLError(.timedOut)
        }
        return (c.status, c.body)
    }
}

/// The SASE tenants: what each said last, and when it is read again.
@MainActor
final class SASEModel: ObservableObject {
    static let shared = SASEModel()

    enum Half: String, CaseIterable { case networks = "Networks", ztna = "ZTNA", policies = "Policies", users = "Users", objects = "Objects", settings = "Settings" }
    enum Policy: String, CaseIterable { case firewall = "Firewall", web = "Internet Access", inspection = "HTTPS inspection", files = "File access" }

    /// Something to fill in or to confirm before a tenant is changed.
    struct Work: Identifiable {
        enum Kind { case form(SASEWhat), delete(SASEDelete), review(SASEDoc), routes(String), putBack(UUID) }
        let id = UUID()
        let tenant: UUID, kind: Kind
    }
    enum Saved {
        case done
        /// Somebody changed the rules meanwhile: what they did, and which of mine have no rule any more.
        case changed(theirs: [SASEEdits.Line], lost: [String], now: JSON)
        case failed(String)
    }

    enum Sheet: Identifiable, Equatable {
        case add
        case edit(UUID), key(UUID), remove(UUID)
        /// Whether it is managed together with others.
        case group(UUID)
        /// A template to fill in, and what it does to each tenant.
        case template(UUID?), send(UUID)
        var id: String {
            switch self {
            case .add: return "add"
            case .edit(let i): return "edit \(i)"
            case .key(let i): return "key \(i)"
            case .remove(let i): return "remove \(i)"
            case .group(let i): return "group \(i)"
            case .template(let i): return "template \(i?.uuidString ?? "")"
            case .send(let i): return "send \(i)"
            }
        }
    }

    struct State {
        var busy = false
        var problem: SASETenant.Problem?
        var failures = 0
        var tried = Date.distantPast
        /// When the applications' details were read.
        var detailed = Date.distantPast
        /// A change in between makes an answer that is on its way worthless.
        var turn = 0
        var needsKey: Bool { problem == .keyRefused || problem == .noKey }
    }

    @Published private(set) var book = SASEBook()
    @Published var states: [UUID: State] = [:]
    @Published var half = Half.networks { didSet { if half != oldValue { find = SASEFind() } } }
    /// What is looked for on this page.
    @Published var find = SASEFind()
    /// Members under their groups, or all of them in one list.
    @Published var byGroup = true
    /// What was folded, on every page. Not a secret, so it is with the other settings of the window.
    @Published private(set) var folds: SASEFolds = UserDefaults.standard.data(forKey: "saseFolds").flatMap { try? JSONDecoder().decode(SASEFolds.self, from: $0) } ?? SASEFolds() {
        didSet { if let d = try? JSONEncoder().encode(folds) { UserDefaults.standard.set(d, forKey: "saseFolds") } }
    }
    /// The tenant that is looked at. Nil for all of them.
    @Published private(set) var scope: UUID?
    /// The network that was chosen under Networks, what was typed there, and what it shows.
    @Published var spot: String?
    @Published var typed = ""
    @Published var onlyTroubled = false
    @Published var showsPlan = false
    /// The tunnels whose details show.
    @Published var opened: Set<String> = []
    /// What Check Point's API adds, by the tenant. Not on disk: it has people in it.
    @Published var more: [UUID: SASEMore] = [:]
    /// Each keeps its sign-in while it lasts.
    private var apis: [UUID: SASEAPI] = [:]
    @Published var sheet: Sheet?
    @Published var policy = Policy.firewall
    @Published var work: Work?
    /// Rules that were changed here and not saved yet. Never on disk.
    @Published var edits: [UUID: [SASEDoc: SASEEdits]] = [:]
    /// Rules for several tenants. Nil when they are there and can't be read.
    @Published var templates = SASETemplates.load()
    /// What was changed from this Mac.
    @Published private(set) var journal = SASEJournal.load()
    /// The tenants that a change is being sent to.
    @Published private(set) var sending: Set<UUID> = []
    private var polled: [UUID: Date] = [:]
    private var polling: Set<UUID> = []
    @Published var problem: String?
    /// The list is there and can't be read: nothing is written over it.
    let unreadable: Bool
    private var saved = Date()

    private init() {
        let b = SASEBook.load()
        unreadable = b == nil
        book = b ?? SASEBook()
        if b != nil { tidy() }
    }

    var tenants: [SASETenant] { book.tenants }
    func tenant(_ id: UUID) -> SASETenant? { book.tenants.first { $0.id == id } }
    func state(_ id: UUID) -> State { states[id] ?? State() }
    func last(_ id: UUID) -> SASEBook.Last? { book.last[id.uuidString] }
    var readings: [SASEReading] { book.tenants.compactMap { last($0.id)?.reading } }
    var needKey: Int { book.tenants.filter { state($0.id).needsKey }.count }

    /// Those that are looked at.
    var shown: [SASETenant] { scope.flatMap(tenant).map { [$0] } ?? tenants }
    func choose(_ id: UUID?) {
        scope = id.flatMap(tenant)?.id
        (spot, typed, find) = (nil, "", SASEFind())
    }

    func isShut(_ key: String, otherwise: Bool = false) -> Bool { folds.isShut(key, page: half.rawValue, otherwise: otherwise) }
    func fold(_ key: String, _ shut: Bool) { folds.set(key, page: half.rawValue, shut: shut) }
    func foldAll(_ shut: Bool) { folds.setAll(page: half.rawValue, shut: shut) }

    /// Every network of every tenant.
    var look: SASELook {
        SASELook(tenants, Dictionary(tenants.compactMap { t in last(t.id).map { (t.id, $0.reading) } }, uniquingKeysWith: { a, _ in a }), old: Set(tenants.map(\.id).filter { state($0).problem != nil }))
    }

    /// How a tenant is told from the others at a glance.
    func tile(_ id: UUID) -> (letters: String, colour: Int, together: Bool) {
        guard let i = tenants.firstIndex(where: { $0.id == id }) else { return ("?", 7, false) }
        return (SASELetters.of(tenants.map(\.name))[i], i, book.organization(of: id) != nil)
    }

    /// How a tenant is, in two or three words.
    func note(_ t: SASETenant, _ look: SASELook) -> (text: String, colour: Color) {
        let s = state(t.id)
        if s.needsKey { return ("Needs a key", Tint.red) }
        if s.problem != nil { return ("Not read", Tint.amber) }
        guard last(t.id) != nil else { return ("Reading…", Tint.dim) }
        guard let worst = SASELook.first(look.spots.filter { $0.tenant.id == t.id }), worst.trouble != nil else { return ("OK", Tint.green) }
        return (Wording.saseSpot(worst), Tint.red)
    }

    /// Beside SASE in the sidebar.
    var hint: String {
        guard !tenants.isEmpty else { return "" }
        let failed = tenants.reduce(0) { $0 + (state($1.id).problem == nil ? last($1.id)?.reading.failed ?? 0 : 0) }
        if failed > 0 { return "\(failed) failed" }
        if needKey > 0 { return "Needs a key" }
        if tenants.contains(where: { state($0.id).problem != nil }) { return "Not read" }
        return readings.count == tenants.count && readings.allSatisfy({ $0.unreported == 0 }) ? "OK" : ""
    }
    var hintIsBad: Bool { hint.hasSuffix(" failed") || hint == "Needs a key" }

    /// Under a tenant's name, and whether that needs a look.
    func line(_ t: SASETenant, _ now: Date) -> (text: String, wrong: Bool) {
        let s = state(t.id)
        if let p = s.problem { return (Wording.sase(p), true) }
        guard let l = last(t.id) else { return ("Reading it for the first time…", false) }
        return ("Checked " + Wording.ago(l.at, now: now), false)
    }

    // MARK: Reading

    func tick(_ now: Date) {
        guard !tenants.isEmpty else { return }
        poll(now)
        var shown: Bool?
        for t in tenants {
            let s = state(t.id), since = abs(now.timeIntervalSince(s.tried))
            guard !s.busy, s.problem != .keyRefused, since >= SASEPace.every(shown: true) else { continue }
            if shown == nil { shown = MainNav.shared.place == .sase && MainNav.isOnScreen }
            if since >= (s.failures > 0 ? SASEPace.wait(failures: s.failures) : SASEPace.every(shown: shown == true)) { read(t, now: now) }
        }
    }

    /// Everything of it again, now.
    func checkNow(_ t: SASETenant) {
        guard !state(t.id).busy else { return }
        states[t.id, default: State()].detailed = .distantPast
        for e in waiting(t.id) { polled[e.id] = .distantPast }
        read(t, now: Date())
    }

    private func read(_ t: SASETenant, now: Date) {
        var s = state(t.id)
        (s.busy, s.tried) = (true, now)
        states[t.id] = s
        let turn = s.turn, old = last(t.id)?.reading, recent = now.timeIntervalSince(s.detailed) < SASEPace.details
        let api = apis[t.id] ?? SASEAPI(t, send: SASEFetch.send)
        apis[t.id] = api
        Self.ask(t, api, key: nil, known: recent ? old : nil, before: more[t.id], all: !recent) { r in
            let m = SASEModel.shared
            guard m.tenant(t.id) == t, m.state(t.id).turn == turn else { return }
            m.took(r, t.id, detailed: !recent)
        }
    }

    typealias Answer = Result<(reading: SASEReading, more: SASEMore), SASETenant.Problem>

    private func took(_ r: Answer, _ id: UUID, detailed: Bool) {
        var s = state(id)
        s.busy = false
        switch r {
        case .success(let (new, also)):
            (s.problem, s.failures) = (nil, 0)
            // A slow one isn't asked for all of it again at once.
            if detailed, also.problem == nil || also.problem == .late { s.detailed = Date() }
            if more[id] != also { more[id] = also }
            settleTemplates(id)
            let before = last(id)?.reading, now = new.after(before, now: Date())
            book.last[id.uuidString] = .init(reading: now, at: Date())
            if now != before || Date().timeIntervalSince(saved) > 600 { save() }
        case .failure(let p):
            s.problem = p
            s.failures += 1
        }
        states[id] = s
    }

    /// Away from the main thread: it starts a program, or waits for the
    /// network. Without a key, the one in the Keychain.
    private static func ask(_ t: SASETenant, _ api: SASEAPI, key: String?, known: SASEReading?, before: SASEMore?, all: Bool, then: @escaping @MainActor (Answer) -> Void) {
        let version = AIModel.version
        DispatchQueue.global(qos: .utility).async {
            let r: Answer
            do {
                let k = key ?? SASEKeychain.read(t.id) ?? ""
                let reading = try t.read(key: k, version: version, known: known) { SASEWeb($0, $1) }
                // Without it, the page still has what the MCP says.
                let more = api.read(k, reading, before: before, all: all)
                r = .success((reading.with(more), more))
            } catch { r = .failure(error as? SASETenant.Problem ?? .strange) }
            DispatchQueue.main.async { MainActor.assumeIsolated { then(r) } }
        }
    }

    // MARK: Changes

    func save() {
        guard !unreadable else { return }
        saved = Date()
        try? book.save()
    }

    /// Writes it down first: nothing changes when that fails.
    private func change(_ body: (inout SASEBook) -> Void) -> Bool {
        guard !unreadable else { problem = Wording.sase(SASETenant.Problem.unreadable); return false }
        var b = book
        body(&b)
        do { try b.save() } catch { problem = "The change could not be saved on this Mac."; return false }
        book = b
        saved = Date()
        return true
    }

    func ask(_ s: Sheet) {
        problem = nil
        sheet = s
    }

    /// Whether it works as typed, before it is kept.
    func check(_ t: SASETenant, key: String?, then: @escaping @MainActor (Answer) -> Void) { Self.ask(t, SASEAPI(t, send: SASEFetch.send), key: key, known: nil, before: nil, all: true, then: then) }

    /// A new one, or a change to one, with what it just said. False when it
    /// could not be kept.
    func keep(_ t: SASETenant, key: String?, _ reading: SASEReading, _ also: SASEMore) -> Bool {
        guard !unreadable else { problem = Wording.sase(SASETenant.Problem.unreadable); return false }
        guard !sending.contains(t.id) else { problem = Self.stillSending; return false }
        let old = tenant(t.id), new = old == nil
        let (t, same) = old.map { t.inPlace(of: $0, newKey: key != nil, reading, before: last(t.id)?.reading) } ?? (t, true)
        // What can't be written down doesn't leave its key with the tenant as it was.
        let keyBefore = key == nil || new ? nil : SASEKeychain.read(t.id)
        if let key, !SASEKeychain.save(key, for: t.id) { problem = "The key could not be saved in the Keychain, so nothing was changed."; return false }
        let now = reading.after(same ? last(t.id)?.reading : nil, now: Date())
        guard change({ b in
            if let i = b.tenants.firstIndex(where: { $0.id == t.id }) { b.tenants[i] = t } else {
                b.tenants.append(t)
                // The second one is asked about before it gets here.
                if b.tenants.count > 1 { b.asked = true }
            }
            b.last[t.id.uuidString] = .init(reading: now, at: Date())
        }) else {
            if let keyBefore { _ = SASEKeychain.save(keyBefore, for: t.id) } else if key != nil { SASEKeychain.delete(t.id) }
            return false
        }
        if !same {
            // What was prepared for the other tenant, and how to put it back, would go to this one.
            edits[t.id] = nil
            leaveTemplates([t.id])
            folds.forget(t.id)
            journal.remove(tenant: t.id)
            try? journal.save()
        }
        apis[t.id] = nil
        more[t.id] = also
        states[t.id] = State(tried: Date(), detailed: Date(), turn: state(t.id).turn + 1)
        // A new one is not hidden behind the one that was looked at.
        if new { choose(nil) }
        tidy()
        return true
    }

    /// What comes back of it is written down for the tenant, which has to be the same one then.
    private static let stillSending = "A change is still being sent to this tenant. Try again in a moment."

    func remove(_ id: UUID) {
        guard !sending.contains(id) else { problem = Self.stillSending; return }
        guard change({ $0.remove(id) }) else { return }
        SASEKeychain.delete(id)
        edits[id] = nil
        leaveTemplates([id])
        folds.forget(id)
        journal.remove(tenant: id)
        try? journal.save()
        states[id] = nil
        more[id] = nil
        apis[id] = nil
        if scope == id { choose(nil) }
        tidy()
        sheet = nil
    }

    /// Packages that no tenant uses, such as one that was chosen and not added.
    func tidy() {
        let used = book.packages
        DispatchQueue.global(qos: .utility).async { MCPPackage.tidy(keeping: used) }
    }

    /// The network of Tunnels that connects to a tunnel, going by its server's address.
    func network(at tunnel: String, of tenant: UUID, in all: [VPNNetworks.Report]) -> VPNNetworks.Report? {
        guard let r = last(tenant)?.reading else { return nil }
        return all.first { r.tunnel(of: $0.server) == tunnel }
    }

    func openPortal(_ t: SASETenant) { if let u = URL(string: t.portal) { NSWorkspace.shared.open(u) } }
}

// MARK: - Changing a tenant

extension SASEModel {
    /// Its owner allowed it for this tenant.
    func mayChange(_ id: UUID) -> Bool { !unreadable && tenant(id)?.canChange == true }

    func allow(_ id: UUID, changes: Bool) { set(id) { $0.changes = changes } }
    /// To stop asking, it asks: else anybody at this Mac could turn it off first.
    func guardDeletes(_ id: UUID, _ on: Bool) {
        if on { return set(id) { $0.guarded = true } }
        confirm(id, "stop asking before something is deleted at Check Point") { ok in if ok { SASEModel.shared.set(id) { $0.guarded = false } } }
    }

    private func set(_ id: UUID, _ body: (inout SASETenant) -> Void) {
        guard change({ b in if let i = b.tenants.firstIndex(where: { $0.id == id }) { body(&b.tenants[i]) } }) else { return }
        if !mayChange(id) { edits[id] = nil }
        drop(id)
    }
    /// An answer for the tenant as it was is dropped, so nothing waits for it.
    private func drop(_ id: UUID) {
        var s = state(id)
        (s.busy, s.turn) = (false, s.turn + 1)
        states[id] = s
    }

    /// Which tenants are managed together. Nothing at Check Point changes.
    private func organize(_ body: (inout SASEBook) -> Void) -> Bool {
        let before = Dictionary(tenants.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        guard change(body) else { return false }
        for t in tenants where before[t.id] != t { drop(t.id) }
        // On its own again, nothing that is done for the others reaches it.
        leaveTemplates(book.alone.map(\.id))
        return true
    }
    func arrange(_ name: String, _ members: Set<UUID>, replacing old: String? = nil) -> Bool { organize { $0.arrange(name, members, replacing: old) } }
    /// Each on its own, as they were.
    func keepApart() { _ = change { $0.asked = true } }
    func leave(_ id: UUID) -> Bool { organize { $0.leave(id) } }
    /// Into an organization that is there, or into a new one with others.
    func join(_ id: UUID, _ p: SASEGroupPick) -> Bool {
        if let o = p.existing { return arrange(o, Set(book.organizations.first { $0.name == o }?.tenants.map(\.id) ?? []).union([id])) }
        guard let n = SASEBook.cleanName(p.name) else { return false }
        return arrange(n, p.with.union([id]))
    }

    /// Away from the main thread, with the tenant's key.
    private func away<T>(_ t: SASETenant, _ body: @escaping (SASEAPI, String) throws -> T, then: @escaping @MainActor (Result<T, SASEFailure>) -> Void) {
        let api = apis[t.id] ?? SASEAPI(t, send: SASEFetch.send)
        apis[t.id] = api
        DispatchQueue.global(qos: .userInitiated).async {
            let r: Result<T, SASEFailure>
            do {
                guard let k = SASEKeychain.read(t.id), !k.isEmpty else { throw SASEFailure.problem(.noKey) }
                r = .success(try body(api, k))
            } catch { r = .failure(error as? SASEFailure ?? .problem(.strange)) }
            DispatchQueue.main.async { MainActor.assumeIsolated { then(r) } }
        }
    }

    /// Reads all of it again, as soon as that can be.
    private func refresh(_ id: UUID) {
        guard let t = tenant(id) else { return }
        var s = state(id)
        (s.detailed, s.tried) = (.distantPast, s.busy ? .distantPast : s.tried)
        states[id] = s
        if !s.busy { checkNow(t) }
    }

    private func write(_ e: SASEJournal.Entry) {
        journal.add(e)
        try? journal.save()
    }

    /// What a form is filled from. Rules are changed as they stand here, saved or not.
    func prepare(_ id: UUID, _ what: SASEWhat, then: @escaping @MainActor (Result<SASEFacts, SASEFailure>) -> Void) {
        guard let t = tenant(id), let r = last(id)?.reading, var m = more[id] else { return then(.failure(.problem(.strange))) }
        for (doc, e) in edits[id] ?? [:] { m.docs[doc] = e.now().doc }
        away(t, { api, k in try api.facts(k, what, r, m) }, then: then)
    }

    func facts(_ id: UUID) -> SASEFacts? {
        guard let r = last(id)?.reading, let m = more[id] else { return nil }
        return SASEFacts(r, m)
    }

    /// Makes a change, or adds a step to a list of rules. `then` gets what
    /// went wrong, or nil.
    func apply(_ id: UUID, _ plan: SASEPlan, then: @escaping @MainActor (String?) -> Void) {
        guard mayChange(id), let t = tenant(id) else { return then("Changes to this tenant are turned off. Allow them under Settings.") }
        switch plan {
        case .op(let doc, let op):
            guard let base = more[id]?.docs[doc], more[id]?.locked.contains(doc) != true else { return then("These rules can only be read here.") }
            var e = edits[id]?[doc] ?? SASEEdits(doc, base)
            e.ops.append(op)
            // Back where it started, there is nothing to save.
            edits[id, default: [:]][doc] = SASEEdits.differences(doc, from: e.base, to: e.now().doc).isEmpty ? nil : e
            then(nil)
        case .calls(let title, let say, let calls, let undo):
            sending.insert(id)
            away(t, { api, k -> (done: Int, wait: SASEWait?, failure: SASEFailure?) in
                var wait: SASEWait?
                for (i, c) in calls.enumerated() {
                    do { wait = try api.run(k, c).wait ?? wait } catch { return (i, wait, error as? SASEFailure ?? .problem(.strange)) }
                }
                return (calls.count, wait, nil)
            }) { r in
                let m = SASEModel.shared
                m.sending.remove(id)
                guard case .success(let x) = r else {
                    if case .failure(let f) = r { then(Wording.saseChange(f)) }
                    return
                }
                if let f = x.failure {
                    if x.done > 0 {
                        m.write(.init(tenant: id, at: Date(), title: title, say: say, state: .failed, why: "Only \(x.done) of \(calls.count) steps were made. " + Wording.saseChange(f)))
                    }
                    if x.done > 0 || f == .problem(.unreachable) { m.refresh(id) }
                    return then(Wording.saseChange(f))
                }
                m.write(.init(tenant: id, at: Date(), title: title, say: say, state: x.wait == nil ? .done : .waiting, wait: x.wait, undo: undo.isEmpty ? nil : .calls(undo)))
                if x.wait == nil { m.refresh(id) }
                then(nil)
            }
        }
    }

    /// Asks how far the changes are that Check Point makes later.
    private func poll(_ now: Date) {
        for e in journal.entries where e.state == .waiting {
            guard let w = e.wait, let t = tenant(e.tenant) else { finish(e.id, .done, nil); continue }
            if now.timeIntervalSince(e.at) > 1800 { finish(e.id, .failed, "Check Point didn\u{2019}t say whether it was done. Look in the portal."); continue }
            guard !polling.contains(e.id), now.timeIntervalSince(polled[e.id] ?? e.at) >= w.pause(after: now.timeIntervalSince(e.at)) else { continue }
            polling.insert(e.id)
            polled[e.id] = now
            let entry = e.id
            away(t, { api, k -> (done: Bool, rules: JSON?) in
                guard try api.check(k, w) == true else { return (false, nil) }
                guard case .doc(let doc, _)? = e.undo else { return (true, nil) }
                return (true, try? api.fresh(k, doc))
            }) { r in
                let m = SASEModel.shared
                m.polling.remove(entry)
                switch r {
                case .success(let x):
                    guard x.done else { return }
                    // What was kept of it is what was sent.
                    if case .doc(let doc, _)? = e.undo, let sent = e.made, let i = m.journal.entries.firstIndex(where: { $0.id == entry }) { m.journal.entries[i].made = SASEPutBack.made(doc, sent: sent, read: x.rules) }
                    m.finish(entry, .done, nil)
                case .failure(let f):
                    if case .later = f { m.finish(entry, .failed, Wording.sase(f)) }
                    if f == .problem(.busy) { m.polled[entry] = Date().addingTimeInterval(60) }
                }
            }
        }
    }

    private func finish(_ entry: UUID, _ state: SASEJournal.State, _ why: String?) {
        guard let i = journal.entries.firstIndex(where: { $0.id == entry }) else { return }
        (journal.entries[i].state, journal.entries[i].why, journal.entries[i].wait) = (state, why, nil)
        if state == .failed { journal.entries[i].undo = nil }
        polled[entry] = nil
        try? journal.save()
        refresh(journal.entries[i].tenant)
    }

    /// What Check Point is still making for a tenant.
    func waiting(_ id: UUID) -> [SASEJournal.Entry] { journal.entries.filter { $0.tenant == id && $0.state == .waiting } }
    func changes(_ id: UUID) -> [SASEJournal.Entry] { journal.entries.filter { $0.tenant == id } }

    // MARK: Lists of rules

    /// A list as it stands here: with what was changed and not saved.
    func document(_ id: UUID, _ doc: SASEDoc) -> JSON? { edits[id]?[doc]?.now().doc ?? more[id]?.docs[doc] }
    func pending(_ id: UUID, _ doc: SASEDoc) -> [SASEEdits.Line] {
        guard let e = edits[id]?[doc] else { return [] }
        return SASEEdits.differences(doc, from: e.base, to: e.now().doc)
    }
    func step(_ id: UUID, _ doc: SASEDoc, _ op: SASEEdits.Op) { apply(id, .op(doc, op)) { p in if let p { SASEModel.shared.problem = p } } }
    func discard(_ id: UUID, _ doc: SASEDoc) { edits[id]?[doc] = nil }

    func title(_ doc: SASEDoc, _ id: UUID) -> String {
        switch doc {
        case .firewall(let n): return "Firewall of \(facts(id)?.net(n)?.name ?? "a network")"
        case .web: return "Internet Access rules"
        case .inspection: return "HTTPS inspection rules"
        case .files: return "File access rules"
        }
    }

    /// Reads the list again first. If somebody changed it meanwhile nothing
    /// is sent, unless `onTop` is that newer list. `made` are changes that
    /// don't stand on the page, such as a template's, `by` whom, and what to
    /// do as soon as they were sent.
    func save(_ id: UUID, _ doc: SASEDoc, onTop: JSON? = nil, made given: (edits: SASEEdits, by: String, sent: @MainActor () -> Void)? = nil, then: @escaping @MainActor (Saved) -> Void) {
        guard mayChange(id), let t = tenant(id), let e = given?.edits ?? edits[id]?[doc] else { return then(.failed("There is nothing to save.")) }
        do { _ = try doc.body(e.now(on: onTop).doc) } catch { return then(.failed((error as? SASEForm.Wrong)?.say ?? "These rules can\u{2019}t be saved.")) }
        let count = SASEEdits.differences(doc, from: e.base, to: e.now().doc).count, title = title(doc, id)
        sending.insert(id)
        away(t, { api, k -> (now: JSON, wait: SASEWait?, made: JSON?, inOrder: Bool?, sent: Bool) in
            let now = try api.fresh(k, doc)
            guard now == e.base || now == onTop else { return (now, nil, nil, true, false) }
            let s = try api.save(k, doc, e.now(on: now).doc)
            return (now, s.wait, s.made, s.inOrder, true)
        }) { r in
            let m = SASEModel.shared
            m.sending.remove(id)
            switch r {
            case .failure(let f):
                if f == .problem(.unreachable) { m.refresh(id) }
                then(.failed(Wording.saseChange(f)))
            case .success(let x):
                guard x.sent else { return then(.changed(theirs: SASEEdits.differences(doc, from: e.base, to: x.now), lost: e.now(on: x.now).lost, now: x.now)) }
                if let given { given.sent() } else { m.edits[id]?[doc] = nil }
                m.write(.init(tenant: id, at: Date(), title: title, say: (count == 1 ? "1 change saved" : "\(count) changes saved") + (given.map { ", from the template " + $0.by } ?? ""), state: x.wait == nil ? .done : .waiting, wait: x.wait, undo: .doc(doc, x.now), made: x.made))
                // The page shows it now, and not when all of the tenant was read again.
                if x.wait == nil, let made = x.made { m.more[id]?.docs[doc] = made }
                if x.wait == nil { m.refresh(id) }
                then(Self.order(x.inOrder).map { .failed($0) } ?? .done)
            }
        }
    }

    /// What to say of the order after rules were saved. Nil when it is right.
    private static func order(_ right: Bool?) -> String? {
        right == true ? nil : right == false ? "It was saved, but Check Point has the rules in another order now. Look at the list before you go on: the order can decide which rule wins."
            : "It was saved, but Tunnels couldn\u{2019}t check the order of the rules. Look at the list before you go on."
    }

    /// What putting a list of rules back does, going by how it is now.
    func look(_ entry: UUID, then: @escaping @MainActor (Result<SASEPutBack, SASEFailure>) -> Void) {
        guard let e = journal.entries.first(where: { $0.id == entry }), case .doc(let doc, let kept)? = e.undo, let t = tenant(e.tenant) else { return then(.failure(.notAllowed)) }
        let old = doc.sorted(kept)
        away(t, { api, k in SASEPutBack(doc, old: old, made: e.made, now: try api.fresh(k, doc)) }, then: then)
    }

    /// Undoes a change that was made from here. A list of rules goes back
    /// only if it is still as the person saw it: `seen`.
    func putBack(_ entry: UUID, seen: JSON?, changed: @escaping @MainActor (SASEPutBack) -> Void, then: @escaping @MainActor (String?) -> Void) {
        guard let e = journal.entries.first(where: { $0.id == entry }), let undo = e.undo, let t = tenant(e.tenant), mayChange(t.id) else { return then("This can\u{2019}t be put back from here.") }
        func used() { if let i = SASEModel.shared.journal.entries.firstIndex(where: { $0.id == entry }) { SASEModel.shared.journal.entries[i].undo = nil } }
        switch undo {
        case .calls(let calls):
            apply(t.id, .calls(title: e.title, say: "Put back as it was", calls, undo: [])) { p in
                if p == nil { used(); try? SASEModel.shared.journal.save() }
                then(p)
            }
        case .doc(let doc, let kept):
            // Versions before 5.5.1 kept it upside down.
            let old = doc.sorted(kept)
            guard (try? doc.body(old)) != nil else { return then("Check Point wants at least one rule here, and there was none.") }
            sending.insert(t.id)
            away(t, { api, k -> (now: JSON, wait: SASEWait?, made: JSON?, inOrder: Bool?, sent: Bool) in
                let now = try api.fresh(k, doc)
                guard now == seen else { return (now, nil, nil, true, false) }
                let s = try api.save(k, doc, old)
                return (now, s.wait, s.made, s.inOrder, true)
            }) { r in
                let m = SASEModel.shared
                m.sending.remove(t.id)
                switch r {
                case .failure(let f):
                    if f == .problem(.unreachable) { m.refresh(t.id) }
                    then(Wording.saseChange(f))
                case .success(let x):
                    guard x.sent else { return changed(SASEPutBack(doc, old: old, made: e.made, now: x.now)) }
                    used()
                    m.edits[t.id]?[doc] = nil
                    m.write(.init(tenant: t.id, at: Date(), title: e.title, say: "Put back as it was", state: x.wait == nil ? .done : .waiting, wait: x.wait, undo: .doc(doc, x.now), made: x.made))
                    if x.wait == nil, let made = x.made { m.more[t.id]?.docs[doc] = made }
                    if x.wait == nil { m.refresh(t.id) }
                    then(Self.order(x.inOrder))
                }
            }
        }
    }

    func routes(_ id: UUID, _ network: String, then: @escaping @MainActor (Result<[SASEAPI.Route], SASEFailure>) -> Void) {
        guard let t = tenant(id) else { return then(.failure(.problem(.strange))) }
        away(t, { api, k in try api.routes(k, network) }, then: then)
    }

    /// Touch ID or the Mac's password, before something goes for good.
    func confirm(_ id: UUID, _ reason: String, then: @escaping @MainActor (Bool) -> Void) {
        guard tenant(id)?.guarded != false else { return then(true) }
        let c = LAContext()
        var e: NSError?
        // A Mac without a password has nothing to ask for. Anything else that is in the way stops it.
        guard c.canEvaluatePolicy(.deviceOwnerAuthentication, error: &e) else { return then(e?.domain == LAError.errorDomain && e?.code == LAError.Code.passcodeNotSet.rawValue) }
        c.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason) { ok, _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { then(ok) } }
        }
    }

    func open(_ id: UUID, _ kind: Work.Kind) {
        problem = nil
        work = Work(tenant: id, kind: kind)
    }
}
