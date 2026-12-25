import Foundation
#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif

/// Pairs this computer with a Mac, from a pasted invitation. It is one ssh
/// login, to a receiver whose key is already known from the invitation, with
/// a new key made for this pairing only. Nothing is kept unless both sides
/// have confirmed.
public struct Pairing {
    public enum Problem: Error, Equatable {
        /// Something else answers at the address.
        case notTheReceiver
        /// Used, expired, cancelled, or not from this receiver.
        case invitationClosed
        case refusedByOwner
        case unreachable(String)
        /// It ended in the middle.
        case interrupted
        case notUnderstood
        case noKey(String)
        case notSaved
        /// The port here is one that Connect opened, to another computer.
        case leads(port: Int, to: String)
    }

    static let connectUser = "connect"
    static let user = "pair", command = "tunnels-connect-pair"

    let store: ConnectStore
    let directory: URL
    let builder: SSHCommandBuilder

    /// `directory` holds connect.json, and the key in its `connect` folder.
    public init(directory: URL = AppPaths.directory, builder: SSHCommandBuilder = SSHCommandBuilder()) {
        store = ConnectStore(url: directory.appendingPathComponent("connect.json"))
        self.directory = directory.appendingPathComponent("connect", isDirectory: true)
        self.builder = builder
    }

    private struct Message: Encodable {
        let version = ReceiverEvent.version
        let token: String, name: String, system: String, services: [ConnectService]
    }

    private struct Reply: Decodable {
        var status: String
        var reason: String?, name: String?, ports: [Int]?
    }

    #if os(macOS)
    static let system = "macos"
    #else
    static let system = "linux"
    #endif

    /// Lets another thread end a pairing that waits for the Mac's owner.
    public final class Cancel: @unchecked Sendable {
        private let lock = NSLock()
        private var done = false, child: PipedChild?
        public init() {}
        public func cancel() {
            lock.withLock { done = true; child?.kill() }
        }
        public var isCancelled: Bool { lock.withLock { done } }
        /// False when it was cancelled before.
        fileprivate func holds(_ c: PipedChild) -> Bool {
            lock.withLock {
                child = c
                return !done
            }
        }
    }

    /// `onWaiting` gets this computer's new fingerprint when it is the
    /// owner's turn. Blocks until it is over: at most about ten minutes.
    public func pair(with i: Invitation, name: String, services: [ConnectService], cancel: Cancel? = nil,
                     onWaiting: @escaping (_ fingerprint: String) -> Void) throws -> ConnectFile.PairedMac {
        guard ConnectService.isLabel(name, max: 64), services.count <= ConnectService.most, services.allSatisfy(\.isValid),
              Set(services).count == services.count else {
            throw Problem.notUnderstood
        }
        let file = try store.load()
        try Self.check(services, file)
        clean(file)
        let id = UUID()
        var kept = false
        defer { if !kept { removeFiles(id) } }
        let fingerprint = try makeKey(id)
        var t = Tunnel(id: id, name: name, host: i.host, port: i.port, user: Self.user, keyPath: keyPath(id), forwards: [])
        t.receiver = try ReceiverPin.write(id: id, hostKey: i.hostKey, in: directory)

        let talk = Talk()
        let child = try PipedChild.start(builder.sshPath, arguments: builder.arguments(for: t, mode: .run(Self.command)),
                                         environment: SystemLauncher.childEnvironment(),
                                         onLine: { talk.put(.line($0)) }, onError: { talk.said($0) }, onExit: { talk.put(.end) })
        defer { child.kill() }
        if let cancel, !cancel.holds(child) { throw Problem.interrupted }
        // Only a receiver that proved its key gets to read this: ssh sends
        // nothing before that.
        let m = try JSONEncoder().encode(Message(token: i.token.bytes.base64EncodedString(), name: name, system: Self.system, services: services))
        guard child.send(m + [0x0A]) else { throw Problem.interrupted }

        var approved: ConnectFile.PairedMac?
        while true {
            guard case .line(let line) = talk.next() else { throw problem(talk.errors, t) }
            guard let line, let r = try? JSONDecoder().decode(Reply.self, from: line) else { throw Problem.notUnderstood }
            switch (r.status, approved) {
            case ("waiting", nil):
                onWaiting(fingerprint)
            case ("refused", nil):
                throw r.reason == "owner" ? Problem.refusedByOwner : r.reason == "invitation" ? .invitationClosed : .notUnderstood
            case ("approved", nil):
                guard let macName = r.name, ConnectService.isLabel(macName, max: 64), let ports = r.ports, ports.count == services.count else {
                    throw Problem.notUnderstood
                }
                let mac = ConnectFile.PairedMac(
                    id: id, name: macName, host: i.host, port: i.port, hostKey: i.hostKey,
                    pairedAt: Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded(.down)),
                    services: zip(services, ports).map { .init(service: $0, localPort: $1) })
                approved = mac
                // Written before the Mac hears that it is, and taken back
                // below if the Mac does not confirm. The new pairing takes
                // the place of an older one with the same Mac.
                var old: [ConnectFile.PairedMac] = [], valid = true
                do {
                    try store.change { f in
                        old = f.macs.filter { $0.hostKey == mac.hostKey }
                        f.macs.removeAll { $0.hostKey == mac.hostKey }
                        f.macs.append(mac)
                        valid = f.isValid
                    }
                } catch { throw valid ? Problem.notSaved : Problem.notUnderstood }
                kept = true
                guard child.send(Data("saved\n".utf8)), case .line(let last?) = talk.next(),
                      (try? JSONDecoder().decode(Reply.self, from: last))?.status == "done" else {
                    kept = false
                    _ = try? store.change { f in
                        f.macs.removeAll { $0.id == id }
                        f.macs += old
                    }
                    throw Problem.interrupted
                }
                old.forEach { removeFiles($0.id) }
                return mac
            default:
                throw Problem.notUnderstood
            }
        }
    }

    /// What this computer offers to a paired Mac from now on. A service that
    /// stays keeps its port there; a new one waits for the Mac's owner.
    public func offer(_ services: [ConnectService], to id: UUID) throws {
        guard services.count <= ConnectService.most, services.allSatisfy(\.isValid), Set(services).count == services.count,
              Set(services.map { $0.name.lowercased() }).count == services.count else { throw Problem.notUnderstood }
        // One that was offered before may be left as it is, to turn others off.
        let file = try store.load(), had = file.macs.first { $0.id == id }?.services.map(\.service) ?? []
        try Self.check(services.filter { !had.contains($0) }, file)
        try store.change { f in
            guard let i = f.macs.firstIndex(where: { $0.id == id }) else { return }
            f.macs[i].services = services.map { s in f.macs[i].services.first { $0.service == s } ?? .init(service: s, localPort: 0) }
            let left = (f.macs[i].off ?? []).filter { o in !services.contains { $0.name.lowercased() == o.name.lowercased() } }
            f.macs[i].off = left.isEmpty ? nil : left
        }
    }

    private static func check(_ services: [ConnectService], _ f: ConnectFile) throws {
        for s in services { if let name = ConnectFile.leads(s, f.incoming.computers) { throw Problem.leads(port: s.port, to: name) } }
    }

    /// Offers one service or takes it back, and keeps it in the list. The Mac
    /// can't reach one that is off: this computer no longer carries it.
    public func setOffered(_ s: ConnectService, _ on: Bool, to id: UUID) throws {
        let f = try store.load()
        guard let m = f.macs.first(where: { $0.id == id }) else { return }
        let offered = m.services.map(\.service)
        if on {
            guard !offered.contains(s) else { return }
            return try offer(offered + [s], to: id)
        }
        guard offered.contains(s) else { return }
        try store.change { f in
            guard let i = f.macs.firstIndex(where: { $0.id == id }) else { return }
            f.macs[i].services.removeAll { $0.service == s }
            f.macs[i].off = Array(((f.macs[i].off ?? []).filter { $0.name.lowercased() != s.name.lowercased() } + [s]).suffix(ConnectService.most))
        }
    }

    /// Takes a service that is off out of the list.
    public func dropOff(_ s: ConnectService, to id: UUID) throws {
        try store.change { f in
            guard let i = f.macs.firstIndex(where: { $0.id == id }) else { return }
            f.macs[i].off?.removeAll { $0 == s }
            if f.macs[i].off?.isEmpty == true { f.macs[i].off = nil }
        }
    }

    /// Removes a pairing and its key from this computer. The Mac still lists
    /// this computer until its owner revokes it, but the key is gone.
    public func forget(_ id: UUID) throws {
        _ = try store.load() // its own error, if it can't be read
        do { try store.change { $0.macs.removeAll { $0.id == id } } } catch { throw Problem.notSaved }
        removeFiles(id)
    }

    /// The connection to a paired Mac. It asks for exactly the ports its
    /// owner allowed, and names where each one ends: ssh carries nothing
    /// anywhere else, whatever the Mac asks for.
    public func tunnel(to m: ConnectFile.PairedMac) throws -> Tunnel {
        var t = Tunnel(id: m.id, name: m.name, host: m.host, port: m.port, user: Self.connectUser, keyPath: keyPath(m.id),
                       forwards: m.services.filter { $0.localPort != 0 }.map {
                           Forward(kind: .remote, listenPort: $0.localPort, bindAddress: "127.0.0.1",
                                   targetHost: $0.service.host, targetPort: $0.service.port)
                       })
        t.receiver = try ReceiverPin.write(id: m.id, hostKey: m.hostKey, in: directory)
        t.receiverCommand = ConnectorMessage.command(offering: m.services.map(\.service))
        t.paused = m.stopped == true
        return t
    }

    /// The fingerprint of this computer's key for one Mac.
    public func ownFingerprint(_ id: UUID) -> String? { Self.fingerprint(ofFile: keyPath(id) + ".pub") }

    // MARK: Files

    func keyPath(_ id: UUID) -> String { directory.appendingPathComponent(id.uuidString.lowercased() + ".key").path }

    private func removeFiles(_ id: UUID) {
        for end in [".key", ".key.pub", ".known_hosts"] {
            try? FileManager.default.removeItem(at: directory.appendingPathComponent(id.uuidString.lowercased() + end))
        }
    }

    /// Removes keys that belong to no pairing, such as from one that was
    /// killed halfway.
    private func clean(_ file: ConnectFile) {
        let keep = Set(file.macs.map(\.id))
        for n in (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? [] {
            if n.hasSuffix(".key"), let id = UUID(uuidString: String(n.dropLast(4))), !keep.contains(id) { removeFiles(id) }
        }
    }

    /// A key that opens nothing but this pairing. It has no passphrase: it
    /// has to work before anyone unlocks a keyring. Returns its fingerprint.
    private func makeKey(_ id: UUID) throws -> String {
        try AppPaths.makePrivateFolder(directory)
        chmod(directory.path, 0o700)
        let path = keyPath(id)
        guard Spawn.run("/usr/bin/ssh-keygen", ["-q", "-t", "ed25519", "-N", "", "-C", "Tunnels Connect", "-f", path])?.status == 0,
              let f = Self.fingerprint(ofFile: path + ".pub") else { throw Problem.noKey(path) }
        return f
    }

    static func fingerprint(ofFile path: String) -> String? {
        guard let r = Spawn.run("/usr/bin/ssh-keygen", ["-l", "-E", "sha256", "-f", path]), r.status == 0 else { return nil }
        return r.stdout.split(separator: " ").first { $0.hasPrefix("SHA256:") }.map(String.init)
    }

    /// The fingerprint of a public key given as one line.
    public static func fingerprint(of key: String) -> String? {
        guard ReceiverPin.isEd25519PublicKey(key) else { return nil }
        let f = FileManager.default.temporaryDirectory.appendingPathComponent("tunnels-key-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: f) }
        guard (try? Data((key + "\n").utf8).write(to: f, options: .withoutOverwriting)) != nil else { return nil }
        return fingerprint(ofFile: f.path)
    }

    // MARK: What ssh said

    private func problem(_ lines: [String], _ t: Tunnel) -> Problem {
        let reason = FailureClassifier.classify(lines: lines, authenticated: lines.contains(where: FailureClassifier.isAuthenticatedLine), exitCode: 255)
        switch reason {
        case .hostKeyChanged, .hostKeyUnknown: return .notTheReceiver
        // The login "pair" exists only while an invitation is open.
        case .loginRefused: return .invitationClosed
        case .unreachable(let m): return .unreachable(m)
        case .closedBeforeLogin: return .unreachable(Wording.problem(reason, tunnel: t))
        default: return .interrupted
        }
    }

    /// Hands lines from the child's threads to the one that waits.
    private final class Talk {
        enum Item { case line(Data?), end }
        private let lock = NSLock(), ready = DispatchSemaphore(value: 0)
        private var items: [Item] = [], stderr: [String] = []

        func put(_ i: Item) {
            lock.withLock { items.append(i) }
            ready.signal()
        }
        func next() -> Item {
            ready.wait()
            return lock.withLock { items.removeFirst() }
        }
        func said(_ d: Data?) {
            guard let d else { return }
            lock.withLock { if stderr.count < 200 { stderr.append(String(decoding: d, as: UTF8.self)) } }
        }
        var errors: [String] { lock.withLock { stderr } }
    }
}
