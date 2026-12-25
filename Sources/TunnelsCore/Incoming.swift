import Foundation

/// The Mac's side of Tunnels Connect: the receiver, the invitation, and the
/// computers the owner approved. All state lives on one serial queue; the
/// callbacks come on it.
public final class Incoming {
    public struct Snapshot: Equatable, Sendable {
        public var on = false
        public var receiver: Receiver.State = .off
        public var computers: [ConnectFile.PairedComputer] = []
        /// The computers with a live session.
        public var connected: Set<UUID> = []
        /// Each connected computer's ports here, as the receiver last said.
        /// One that is approved and missing wasn't asked for.
        public var services: [UUID: [Int: ReceiverEvent.ServiceState]] = [:]
        /// An invitation is open until then.
        public var invitedUntil: Date?
        /// A computer waits for the owner's answer.
        public var asking: PairingRequest?
        /// Something the person has to know, such as settings that could not
        /// be read or saved.
        public var problem: String?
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

    /// `macName` is what this Mac is called on the other computer.
    public init(program: String, identities: ReceiverIdentityStore, macName: String,
                directory: URL = AppPaths.directory, timing: Receiver.Timing = .init()) {
        store = ConnectStore(url: directory.appendingPathComponent("connect.json"))
        log = ConnectActivityLog(url: directory.appendingPathComponent("connect/activity.json"))
        self.identities = identities
        self.macName = ConnectService.isLabel(macName, max: 64) ? macName : "Mac"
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

    public var snapshot: Snapshot { sync { now } }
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
            try change { $0.incoming.address = address; $0.incoming.port = port; $0.incoming.everyNetwork = everyNetwork }
            if now.on { try start() }
        }
    }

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
        receiver.start(s)
        tell()
    }

    private func stopReceiver() {
        unconfirmed = 0
        dropPairing()
        receiver.stop()
        now.receiver = .off
        now.connected = []
        now.services = [:]
    }

    // MARK: Pairing

    /// Opens an invitation, and closes the one before it. `host` and `port`
    /// are this Mac as the other computer sees it, which only the person can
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
    /// It is saved once the other computer has confirmed.
    public func approve(_ request: UInt64, name: String? = nil, ports: [Int]) throws {
        try sync {
            guard let r = now.asking, r.id == request, approving == nil else { throw Problem.noSuchRequest }
            guard ports.count == r.services.count else { throw Problem.badPorts }
            let name = name ?? r.name
            guard ConnectService.isLabel(name, max: 64) else { throw Problem.badName }
            let c = ConnectFile.PairedComputer(
                id: UUID(), name: name, key: r.key, fingerprint: r.fingerprint, system: r.system, pairedAt: Self.seconds(Date()),
                services: zip(r.services, ports).filter { $0.1 != 0 }.map { .init(service: $0.0, localPort: $0.1) })
            var after = file
            after.incoming.computers.append(c)
            guard after.isValid else { throw Problem.badPorts }
            approving = (request, c)
            receiver.setDevices(devices)
            receiver.answer(request, approve: true, name: macName, ports: ports)
        }
    }

    public func refuse(_ request: UInt64) throws {
        try sync {
            guard now.asking?.id == request, approving == nil else { throw Problem.noSuchRequest }
            receiver.answer(request, approve: false)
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
            now.services[id] = nil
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
            .init(id: $0.id.uuidString, key: $0.key, ports: $0.services.map(\.localPort))
        }
    }

    private func changed(_ s: Receiver.State) {
        guard now.on else { return }
        now.receiver = s
        if case .listening = s {} else {
            // The invitation was in the receiver's memory only.
            now.connected = []
            now.services = [:]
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
            now.asking = r
            note(.pairingAsked, r.name, fingerprint: r.fingerprint)
        case .paired(let id):
            guard let a = approving, a.request == id else { break }
            approving = nil
            now.asking = nil
            do {
                try change { $0.incoming.computers.append(a.computer) }
                note(.approved, a.computer.name, fingerprint: a.computer.fingerprint)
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
        case .connected(let device, _, let from):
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
                now.services[file.incoming.computers[i].id] = nil
            }
            seen(i)
            note(.disconnected, file.incoming.computers[i].name, reason: reason)
        case .service(let device, let session, let port, let state):
            guard let i = index(device), file.incoming.computers[i].services.contains(where: { $0.localPort == port }) else { break }
            // Said even when the session has ended: ssh ends it because of
            // the refusal.
            if case .refused(let reason) = state { note(.portRefused, file.incoming.computers[i].name, reason: reason, port: port) }
            guard receiver.sessions[session] != nil else { break }
            let id = file.incoming.computers[i].id
            now.services[id, default: [:]][port] = state == .closed ? nil : state
        case .refused(let reason, let from, let fingerprint, let device, let port, let skipped):
            let computer = device.flatMap(index).map { file.incoming.computers[$0].name }
            var a = ConnectActivity(date: Date(), kind: device == nil ? .loginRefused : .portRefused, computer: computer,
                                    reason: reason, fingerprint: fingerprint, from: from, port: port)
            a.count += skipped
            log.add(a)
            saveLogSoon()
        case .listening, .devices, .failed:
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
        do { try store.save(f) } catch { throw Problem.notSaved }
    }

    private func note(_ k: ConnectActivity.Kind, _ computer: String? = nil, reason: String? = nil, fingerprint: String? = nil, from: String? = nil, port: Int? = nil) {
        log.add(ConnectActivity(date: Date(), kind: k, computer: computer, reason: reason, fingerprint: fingerprint, from: from, port: port))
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

    private func tell() { onChange?(now) }

    /// The file keeps whole seconds.
    private static func seconds(_ d: Date) -> Date { Date(timeIntervalSince1970: d.timeIntervalSince1970.rounded(.down)) }
}
