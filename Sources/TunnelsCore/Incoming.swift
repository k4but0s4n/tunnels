import Foundation

/// The side of Tunnels Connect that others connect to: the receiver, the invitation, and the
/// computers the owner approved. All state lives on one serial queue; the
/// callbacks come on it.
public final class Incoming: @unchecked Sendable {
    public struct Snapshot: Codable, Equatable, Sendable {
        public var on = false
        /// Where it listens, or would.
        public var address = "127.0.0.1", port = 8443, everyNetwork = false
        public var receiver: Receiver.State = .off
        public var computers: [ConnectFile.PairedComputer] = []
        /// The computers with a live session.
        public var connected: Set<UUID> = []
        /// A second computer tried to use the same key while they were connected.
        public var twice: Set<UUID> = []
        /// How each connected computer and this one agreed on their keys, as
        /// ssh names it.
        public var exchanges: [UUID: String]?
        /// Kept out, because it can't do the post-quantum encryption that the owner requires.
        public var tooWeak: Set<UUID>?
        /// Each connected computer's ports here, as the receiver last said.
        /// One that is approved and missing wasn't asked for.
        public var services: [UUID: [Int: ReceiverEvent.ServiceState]] = [:]
        /// What each connected computer offers, as it says itself.
        public var offers: [UUID: [ConnectService]] = [:]
        /// Offers nobody has answered yet.
        public func waiting(_ c: ConnectFile.PairedComputer) -> [ConnectService] {
            (offers[c.id] ?? []).filter { o in !c.services.contains { $0.service == o } && !(c.refused ?? []).contains(o) }
        }
        /// An invitation is open until then.
        public var invitedUntil: Date?
        /// A computer waits for the owner's answer.
        public var asking: PairingRequest?
        /// Something the person has to know, such as settings that could not
        /// be read or saved.
        public var problem: String?

        public init() {}
    }

    public enum Problem: Error, Equatable {
        case notListening
        case noSuchRequest
        case notFound
        case tooMany
        case badPorts
        case badName
        /// The change could not be written to disk.
        case notSaved
        /// The settings could not be read, so nothing is let in.
        case settings(String)
        case identity
    }

    public var onChange: ((Snapshot) -> Void)?
    /// The setup, over the connection of a computer that is paired. With
    /// `sharesSetup` off, nobody is told that this computer can.
    public var sharesSetup = false
    public var onSetupPart: ((UUID, Data) -> Void)?
    public func sendSetup(_ parts: [Data], to id: UUID) -> Bool {
        sync {
            guard let s = receiver.sessions.first(where: { $0.value.device == id.uuidString })?.key else { return false }
            return receiver.sendSetup(parts, session: s)
        }
    }
    /// Ports that the person's own tunnels use, for choosing free ones.
    public var otherPorts: () -> Set<Int> = { [] }

    #if os(macOS)
    static let kind = "Mac"
    #else
    static let kind = "Linux computer"
    #endif

    private let queue = DispatchQueue(label: "tunnels.incoming")
    private let queueKey = DispatchSpecificKey<Bool>()
    private let store: ConnectStore
    private let identities: ReceiverIdentityStore
    private let receiver: Receiver
    private let macName: String
    private var file = ConnectFile()
    private var now = Snapshot()
    private var log: ConnectActivityLog
    private var logDirty = false
    /// Settings that must not be written over: they could not be read.
    private var locked = false
    /// Approved, but the other side hasn't got the answer yet. It is on the
    /// receiver's list and not in the file.
    private var approving: (request: UInt64, computer: ConnectFile.PairedComputer)?

    /// The invitation asked for last, and how many the receiver has yet to
    /// confirm. Until then, what it says about pairing is about an older one.
    private var inviteEnds: Date?
    private var unconfirmed = 0

    /// `macName` is what this computer is called on the other one.
    public init(program: String, identities: ReceiverIdentityStore, macName: String,
                directory: URL = AppPaths.directory, timing: Receiver.Timing = .init()) {
        store = ConnectStore(url: directory.appendingPathComponent("connect.json"))
        log = ConnectActivityLog(url: directory.appendingPathComponent("connect/activity.json"))
        self.identities = identities
        self.macName = ConnectService.isLabel(macName, max: 64) ? macName : Self.kind
        receiver = Receiver(path: program, timing: timing)
        queue.setSpecific(key: queueKey, value: true)
        do {
            file = try store.load()
        } catch {
            // A damaged file was set aside, so a new one may take its place.
            if case .broken? = error as? ConnectStore.Problem {} else { locked = true }
            now.problem = Wording.connectSettings(error)
        }
        now.computers = file.incoming.computers
        receiver.onChange = { [weak self] s in self?.queue.async { self?.changed(s) } }
        receiver.onEvent = { [weak self] e in self?.queue.async { self?.got(e) } }
    }

    private func sync<T>(_ body: () throws -> T) rethrows -> T {
        if DispatchQueue.getSpecific(key: queueKey) == true { return try body() }
        return try queue.sync(execute: body)
    }

    public var snapshot: Snapshot {
        sync {
            var s = now
            s.address = file.incoming.address
            s.port = file.incoming.port
            s.everyNetwork = file.incoming.everyNetwork
            return s
        }
    }
    /// The newest last.
    public var activity: [ConnectActivity] { sync { log.items } }

    // MARK: The receiver

    /// Starts the receiver if the person had it on. Nothing listens before.
    public func startIfOn() throws { try sync { if file.incoming.on { try start() } } }

    public func turnOn() throws {
        try sync {
            try change { $0.incoming.on = true }
            note(.turnedOn)
            try start()
        }
    }

    public func turnOff() throws {
        try sync {
            // Off comes first: it must work even when the disk is full.
            stopReceiver()
            now.on = false
            note(.turnedOff)
            tell()
            try change { $0.incoming.on = false }
        }
    }

    /// Where it listens. An address for every network needs `everyNetwork`,
    /// which the app sets after asking a second time.
    public func setAddress(_ address: String, port: Int, everyNetwork: Bool = false) throws {
        try sync {
            var after = file
            after.incoming.address = address
            after.incoming.port = port
            after.incoming.everyNetwork = everyNetwork
            guard after.isValid else { throw Problem.badPorts }
            try change { $0 = after }
            if now.on { try start() } else { tell() }
        }
    }

    /// The computer woke up or has a network again: one that waits to listen tries at once.
    public func retryNow() { receiver.retryNow() }

    /// For when the app quits. The receiver starts again with the app.
    public func shutdown() {
        receiver.stop(wait: true)
        sync {
            // What still arrives is about a receiver that is gone, and no
            // later write may follow this one.
            now.on = false
            logDirty = false
            log.save()
        }
    }

    /// Makes a new identity. No computer paired before trusts it, and none of
    /// them is let in with it either: each has to pair again.
    public func newIdentity() throws {
        try sync {
            let wasOn = now.on
            stopReceiver()
            now.on = false
            defer { tell() }
            // The list goes first. If the rest fails, nobody gets in.
            try change { $0.incoming.computers = [] }
            do { _ = try identities.create() } catch { throw Problem.identity }
            note(.newIdentity)
            if wasOn { try start() }
        }
    }

    private func start() throws {
        if locked { throw Problem.settings(now.problem ?? "") }
        let identity: ReceiverIdentity
        do {
            if let i = try identities.load() { identity = i } else {
                identity = try identities.create()
                note(.newIdentity)
            }
        } catch { throw Problem.identity }
        unconfirmed = 0
        dropPairing()
        now.on = true
        var s = ReceiverSettings(identity: identity, listen: file.incoming.listen, devices: devices)
        s.everyNetwork = file.incoming.everyNetwork
        s.setup = sharesSetup
        // Said at once: what was listening before is gone.
        now.receiver = .starting
        receiver.start(s)
        tell()
    }

    private func stopReceiver() {
        unconfirmed = 0
        dropPairing()
        receiver.stop()
        now.receiver = .off
        now.connected = []
        now.exchanges = nil
        now.tooWeak = nil
        now.services = [:]
        now.offers = [:]
    }

    // MARK: Pairing

    /// Opens an invitation, and closes the one before it. `host` and `port`
    /// are this computer as the other one sees it, which only the person can
    /// know: a virtual machine may reach 127.0.0.1 here as 10.0.2.2.
    public func invite(host: String, port: Int? = nil, lasts: TimeInterval = Invitation.lasts) throws -> Invitation {
        try sync {
            guard case .listening(_, let key) = now.receiver else { throw Problem.notListening }
            guard file.incoming.computers.count < ConnectFile.mostComputers else { throw Problem.tooMany }
            let i = try Invitation(host: host, port: port ?? file.incoming.port, hostKey: key)
            dropPairing()
            guard receiver.invite(i.token, lasts: lasts) else { throw Problem.notListening }
            inviteEnds = Date().addingTimeInterval(lasts)
            unconfirmed += 1
            now.invitedUntil = inviteEnds
            note(.invited)
            tell()
            return i
        }
    }

    public func cancelInvitation() {
        sync {
            guard now.invitedUntil != nil || now.asking != nil else { return }
            receiver.cancelInvitation()
            dropPairing()
            inviteEnds = nil
            now.invitedUntil = nil
            tell()
        }
    }

    /// Lets the computer that waits in. `ports` has the local port of each
    /// service it offers, in the same order, 0 for one that isn't allowed.
    /// It is saved once the other computer has confirmed. It takes the whole
    /// request, as it was shown: a number alone could by now belong to
    /// another computer, whose key nobody has compared.
    public func approve(_ r: PairingRequest, name: String? = nil, ports: [Int]) throws {
        try sync {
            guard now.asking == r, approving == nil else { throw Problem.noSuchRequest }
            guard ports.count == r.services.count else { throw Problem.badPorts }
            let name = name ?? r.name
            guard ConnectService.isLabel(name, max: 64) else { throw Problem.badName }
            let c = ConnectFile.PairedComputer(
                id: UUID(), name: name, key: r.key, fingerprint: r.fingerprint, system: r.system, pairedAt: Self.seconds(Date()),
                services: zip(r.services, ports).filter { $0.1 != 0 }.map { .init(service: $0.0, localPort: $0.1) },
                refused: ports.contains(0) ? zip(r.services, ports).filter { $0.1 == 0 }.map(\.0) : nil)
            var after = file
            after.incoming.computers.append(c)
            guard after.isValid, offeredPorts.isDisjoint(with: ports) else { throw Problem.badPorts }
            approving = (r.id, c)
            receiver.setDevices(devices)
            receiver.answer(r.id, approve: true, name: macName, ports: ports)
        }
    }

    /// Read again each time: another program may have changed them.
    var offeredPorts: Set<Int> { (try? store.load())?.offeredPorts ?? [] }

    public func refuse(_ r: PairingRequest) throws {
        try sync {
            guard now.asking == r, approving == nil else { throw Problem.noSuchRequest }
            receiver.answer(r.id, approve: false)
        }
    }

    // MARK: Paired computers

    /// Ends the computer's session at once and never lets its key in again.
    public func revoke(_ id: UUID) throws {
        try sync {
            guard let c = file.incoming.computers.first(where: { $0.id == id }) else { throw Problem.notFound }
            // The receiver first: this holds even when saving fails.
            file.incoming.computers.removeAll { $0.id == id }
            receiver.setDevices(devices)
            now.connected.remove(id)
            now.twice.remove(id)
            now.tooWeak?.remove(id)
            now.exchanges?[id] = nil
            now.services[id] = nil
            now.offers[id] = nil
            now.computers = file.incoming.computers
            note(.revoked, c.name, fingerprint: c.fingerprint)
            defer { tell() }
            do { try save(file) } catch {
                // It would be back after a restart, so the person must know.
                now.problem = Wording.revokeNotSaved(c.name)
                throw Problem.notSaved
            }
        }
    }

    /// Allows a service, or gives an allowed one another port here. With 0 it
    /// is no longer allowed, and what goes through it ends at once. The other
    /// computer hears of it over its connection.
    public func allow(_ service: ConnectService, of id: UUID, at port: Int) throws {
        try sync {
            guard let c = file.incoming.computers.first(where: { $0.id == id }) else { throw Problem.notFound }
            guard c.services.contains(where: { $0.service == service }) || now.offers[id]?.contains(service) == true else { throw Problem.notFound }
            var after = file
            let i = after.incoming.computers.firstIndex { $0.id == id }!
            var list = after.incoming.computers[i].services, no = after.incoming.computers[i].refused ?? []
            no.removeAll { $0 == service }
            if port == 0 {
                list.removeAll { $0.service == service }
                no.append(service)
                // Only as many as one offer can have: the oldest go.
                no.removeFirst(max(0, no.count - ConnectService.most))
            } else if let s = list.firstIndex(where: { $0.service == service }) {
                list[s].localPort = port
            } else {
                list.append(.init(service: service, localPort: port))
            }
            after.incoming.computers[i].services = list
            after.incoming.computers[i].refused = no.isEmpty ? nil : no
            guard after.isValid, !offeredPorts.contains(port) else { throw Problem.badPorts }
            if port == 0 {
                // Taking away comes first, as with revoking.
                file = after
                now.computers = after.incoming.computers
                receiver.setDevices(devices)
            }
            defer { tell() }
            do { try save(after) } catch {
                if port == 0 { now.problem = Wording.revokeNotSaved("\(service.name) on \(c.name)") }
                throw error
            }
            file = after
            now.computers = after.incoming.computers
            if port != 0 { receiver.setDevices(devices) }
            note(port == 0 ? .serviceRefused : .serviceAllowed, c.name, service: service.name, port: port == 0 ? nil : port)
        }
    }

    /// Lets a computer in only with post-quantum encryption. A connection that
    /// has less ends at once.
    public func requirePostQuantum(_ id: UUID, _ on: Bool) throws {
        try sync {
            guard file.incoming.computers.contains(where: { $0.id == id }) else { throw Problem.notFound }
            try change { f in
                for i in f.incoming.computers.indices where f.incoming.computers[i].id == id { f.incoming.computers[i].postQuantum = on ? true : nil }
            }
            if !on { now.tooWeak?.remove(id) }
            receiver.setDevices(devices)
            tell()
        }
    }

    public func rename(_ id: UUID, to name: String) throws {
        try sync {
            guard ConnectService.isLabel(name, max: 64) else { throw Problem.badName }
            guard file.incoming.computers.contains(where: { $0.id == id }) else { throw Problem.notFound }
            try change { f in
                for i in f.incoming.computers.indices where f.incoming.computers[i].id == id { f.incoming.computers[i].name = name }
            }
            tell()
        }
    }

    // MARK: On the queue

    private var devices: [ReceiverSettings.Device] {
        (file.incoming.computers + (approving.map { [$0.computer] } ?? [])).map {
            .init(id: $0.id.uuidString, key: $0.key, services: $0.services.map(ReceiverSettings.ApprovedService.init), postQuantum: $0.postQuantum)
        }
    }

    private func changed(_ s: Receiver.State) {
        guard now.on else { return }
        now.receiver = s
        if case .listening = s {} else {
            // The invitation was in the receiver's memory only.
            now.connected = []
            now.exchanges = nil
            now.services = [:]
            now.offers = [:]
            unconfirmed = 0
            dropPairing()
        }
        switch s {
        case .waiting(_, let p), .failed(let p): note(.receiverProblem, reason: p)
        default: break
        }
        tell()
    }

    private func got(_ e: ReceiverEvent) {
        guard now.on else { return }
        switch e {
        case .invited:
            unconfirmed -= 1
            if unconfirmed == 0 { now.invitedUntil = inviteEnds }
        case .invitationClosed(let reason):
            if unconfirmed == 0, reason != "used" { now.invitedUntil = nil }
            if reason != "replaced" { note(.invitationClosed, reason: reason) }
        case .pairing(let r):
            // One that was cancelled while this was on its way: the receiver
            // refuses it by itself.
            guard unconfirmed == 0, now.invitedUntil != nil else { break }
            now.invitedUntil = nil
            // The person compares the fingerprint, and the key is what gets
            // in. A receiver that was taken over could name another one.
            guard Pairing.fingerprint(of: r.key) == r.fingerprint else {
                receiver.answer(r.id, approve: false)
                now.problem = Wording.wrongFingerprint
                break
            }
            now.asking = r
            note(.pairingAsked, r.name, fingerprint: r.fingerprint)
        case .paired(let id):
            guard let a = approving, a.request == id else { break }
            approving = nil
            now.asking = nil
            do {
                try change { $0.incoming.computers.append(a.computer) }
                note(.approved, a.computer.name, fingerprint: a.computer.fingerprint)
                // Its key works from the moment you approved it, so it may
                // have logged in before it was on the list here.
                if receiver.sessions.values.contains(where: { $0.device == a.computer.id.uuidString }) { now.connected.insert(a.computer.id) }
            } catch {
                // It would not be on the list after a restart. Better not now
                // either.
                receiver.setDevices(devices)
                now.problem = Wording.pairingNotSaved(a.computer.name)
            }
        case .pairingEnded(let id, let reason):
            guard let r = now.asking, r.id == id else { break }
            dropPairing()
            note(reason == "refused" ? .refused : .pairingEnded, r.name, reason: reason, fingerprint: r.fingerprint)
        case .connected(let device, _, let from, let exchange):
            // Just approved, it may not be on the list here yet.
            if let id = UUID(uuidString: device) {
                now.exchanges = (now.exchanges ?? [:]).filter { $0.key != id }.merging(exchange.map { [id: $0] } ?? [:]) { $1 }
                now.tooWeak?.remove(id)
            }
            guard let i = index(device) else { break }
            now.connected.insert(file.incoming.computers[i].id)
            now.services[file.incoming.computers[i].id] = [:]
            seen(i)
            note(.connected, file.incoming.computers[i].name, from: from)
        case .disconnected(let device, _, let reason):
            guard let i = index(device) else { break }
            // A new session may have replaced this one already.
            if !receiver.sessions.values.contains(where: { $0.device == device }) {
                now.connected.remove(file.incoming.computers[i].id)
                now.exchanges?[file.incoming.computers[i].id] = nil
                now.services[file.incoming.computers[i].id] = nil
                now.offers[file.incoming.computers[i].id] = nil
            }
            if reason == "encryption" { now.tooWeak = (now.tooWeak ?? []).union([file.incoming.computers[i].id]) }
            seen(i)
            note(.disconnected, file.incoming.computers[i].name, reason: reason)
        case .offer(let device, let session, let services):
            guard let i = index(device), receiver.sessions[session] != nil else { break }
            now.offers[file.incoming.computers[i].id] = services
        case .service(let device, let session, let port, let state):
            guard let i = index(device), file.incoming.computers[i].services.contains(where: { $0.localPort == port }) else { break }
            // Said even when the session has ended: ssh ends it because of
            // the refusal.
            if case .refused(let reason) = state { note(.portRefused, file.incoming.computers[i].name, reason: reason, port: port) }
            guard receiver.sessions[session] != nil else { break }
            let id = file.incoming.computers[i].id
            now.services[id, default: [:]][port] = state == .closed ? nil : state
        case .refused(let reason, let from, let fingerprint, let device, let port, let skipped):
            let one = device.flatMap(index).map { file.incoming.computers[$0] }, computer = one?.name
            if reason == "already-connected", let one { now.twice.insert(one.id) }
            if reason == "encryption", let one, one.postQuantum == true { now.tooWeak = (now.tooWeak ?? []).union([one.id]) }
            var a = ConnectActivity(date: Date(), kind: port == nil ? .loginRefused : .portRefused, computer: computer,
                                    reason: reason, fingerprint: fingerprint, from: from, port: port)
            a.count += skipped
            log.add(a)
            saveLogSoon()
        case .setup(let device, let session, let part):
            guard let i = index(device), receiver.sessions[session] != nil else { return }
            onSetupPart?(file.incoming.computers[i].id, part)
            return
        case .listening, .devices, .failed, .setupNext:
            break
        }
        tell()
    }

    /// Forgets the invitation and a computer that waits. One that was being
    /// approved comes off the receiver's list again.
    private func dropPairing() {
        if unconfirmed == 0 { now.invitedUntil = nil }
        now.asking = nil
        guard approving != nil else { return }
        approving = nil
        receiver.setDevices(devices)
    }

    private func index(_ device: String) -> Int? { file.incoming.computers.firstIndex { $0.id.uuidString == device } }

    private func seen(_ i: Int) {
        file.incoming.computers[i].lastSeen = Self.seconds(Date())
        now.computers = file.incoming.computers
        try? save(file) // only a date
    }

    /// Changes the settings and saves them, or changes nothing.
    private func change(_ body: (inout ConnectFile) -> Void) throws {
        var f = file
        body(&f)
        try save(f)
        file = f
        now.computers = f.incoming.computers
    }

    private func save(_ f: ConnectFile) throws {
        if locked { throw Problem.settings(now.problem ?? "") }
        // Only this side's part: the connections out may have changed since.
        do {
            try store.change { saved in
                // A port may have been offered since this was asked for.
                let new = f.incoming.localPorts.subtracting(saved.incoming.localPorts)
                guard new.isDisjoint(with: saved.offeredPorts) else { throw Problem.badPorts }
                saved.incoming = f.incoming
            }
        } catch let p as Problem { throw p } catch { throw Problem.notSaved }
    }

    private func note(_ k: ConnectActivity.Kind, _ computer: String? = nil, reason: String? = nil, fingerprint: String? = nil, from: String? = nil,
                      service: String? = nil, port: Int? = nil) {
        log.add(ConnectActivity(date: Date(), kind: k, computer: computer, reason: reason, fingerprint: fingerprint, from: from, port: port,
                                service: service))
        saveLogSoon()
    }

    /// At most once a second: a stranger who keeps knocking must not keep the
    /// disk busy.
    private func saveLogSoon() {
        guard !logDirty else { return }
        logDirty = true
        queue.asyncAfter(deadline: .now() + 1) { [weak self] in
            guard let self, self.logDirty else { return }
            self.logDirty = false
            self.log.save()
        }
    }

    private func tell() { onChange?(snapshot) }

    /// The file keeps whole seconds.
    private static func seconds(_ d: Date) -> Date { Date(timeIntervalSince1970: d.timeIntervalSince1970.rounded(.down)) }
}

/// The services that another computer asks to have used here and that nobody
/// was told about yet. A computer that reconnects offers them again, and that
/// is not news.
public struct OfferNews: Sendable {
    public struct Item: Equatable, Sendable {
        public var computer: String
        public var services: [ConnectService]
    }
    private var told: [UUID: Set<ConnectService>] = [:]
    public init() {}

    public mutating func new(_ s: Incoming.Snapshot) -> [Item] {
        var items: [Item] = []
        for c in s.computers {
            let waiting = s.waiting(c)
            var known = told[c.id] ?? []
            // Answered since: asking for it again is news.
            known = known.filter { k in !c.services.contains { $0.service == k } && !(c.refused ?? []).contains(k) }
            let news = waiting.filter { !known.contains($0) }
            told[c.id] = known.union(waiting)
            if !news.isEmpty { items.append(Item(computer: c.name, services: news)) }
        }
        told = told.filter { id, _ in s.computers.contains { $0.id == id } }
        return items
    }
}
