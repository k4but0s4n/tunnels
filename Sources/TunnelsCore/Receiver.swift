import Foundation

/// Keeps the Tunnels Connect receiver running while it is turned on, and
/// starts it again, with growing waits, when it stops. All state lives on
/// one serial queue.
public final class Receiver {
    public enum State: Codable, Equatable, Sendable {
        case off
        case starting
        case listening(address: String, hostKey: String)
        /// Not listening now. Tries again at `until`.
        case waiting(until: Date, problem: String)
        /// Tunnels won't try again with these settings.
        case failed(problem: String)
    }

    public struct Session: Equatable, Sendable {
        public let device: String
        public let from: String
    }

    public struct Timing: Sendable {
        public var waits = Backoff(steps: [1, 5, 15, 30, 60])
        /// Listening at least this long starts the waits over.
        public var stableAfter: TimeInterval = 60
        /// The receiver has this long to say that it listens.
        public var startWithin: TimeInterval = 10
        /// This long to confirm a new list of computers.
        public var confirmWithin: TimeInterval = 2
        /// And this long to end when asked.
        public var stopWithin: TimeInterval = 2
        public init() {}
    }

    /// Called on the receiver's queue.
    public var onChange: ((State) -> Void)?
    public var onEvent: ((ReceiverEvent) -> Void)?

    private let path: String
    private let timing: Timing
    private let queue = DispatchQueue(label: "tunnels.receiver")
    private let queueKey = DispatchSpecificKey<Bool>()
    private var settings: ReceiverSettings?
    private var process: PipedChild?
    private var gen = 0
    private var retries = 0
    private var listeningSince: Date?
    /// Lists sent that the receiver has not confirmed.
    private var unconfirmed = 0
    private var lists = 0
    private var current: State = .off
    private var open: [UInt64: Session] = [:]
    /// Parts of the setup that wait. One at a time is in the pipe, which
    /// must have room for a new list of computers at any moment.
    private var parts: [(session: UInt64, part: Data)] = []
    private var partSent = false
    private static let mostParts = 1000
    /// Ended runs that may not be gone yet.
    private var ending: [PipedChild] = []

    public init(path: String, timing: Timing = Timing()) {
        self.path = path
        self.timing = timing
        queue.setSpecific(key: queueKey, value: true)
    }

    private func sync<T>(_ body: () -> T) -> T {
        if DispatchQueue.getSpecific(key: queueKey) == true { return body() }
        return queue.sync(execute: body)
    }

    deinit { process?.closeInput() }

    /// Where the app bundle keeps the program. It is a bundle of its own
    /// because macOS sandboxes a program only when it has an identifier.
    public static func bundledPath(in app: Bundle = .main) -> String {
        app.bundleURL.appendingPathComponent("Contents/Helpers/TunnelsReceiver.app/Contents/MacOS/tunnels-receiver").path
    }

    /// Where the Linux downloads and packages put it: next to tunnelsd, or in
    /// a folder of its own, since nobody starts it by hand.
    public static func installedPath(program: String = ProcessInfo.processInfo.arguments[0]) -> String {
        let own = (try? FileManager.default.destinationOfSymbolicLink(atPath: "/proc/self/exe")) ?? program
        let bin = URL(fileURLWithPath: own).deletingLastPathComponent()
        let all = [bin.appendingPathComponent("tunnels-receiver").path, bin.appendingPathComponent("../lib/tunnels/tunnels-receiver").standardizedFileURL.path]
        return all.first(where: isOurs) ?? all[1]
    }

    /// It gets this computer's identity, so neither the program nor its
    /// folder may belong to another user, or be open to all.
    static func isOurs(_ path: String) -> Bool {
        func safe(_ p: String) -> Bool {
            var st = stat()
            return stat(p, &st) == 0 && (st.st_uid == 0 || st.st_uid == geteuid()) && st.st_mode & 0o002 == 0
        }
        return FileManager.default.isExecutableFile(atPath: path) && safe(path) && safe((path as NSString).deletingLastPathComponent)
    }

    public var state: State { sync { current } }
    public var sessions: [UInt64: Session] { sync { open } }
    public var pid: Int32? { sync { process?.pid } }

    /// Turns the receiver on, or starts it over with other settings.
    public func start(_ s: ReceiverSettings) {
        sync {
            settings = s
            retries = 0
            launch()
        }
    }

    /// The computer woke up or has a network again.
    func retryNow() {
        sync {
            guard case .waiting = current else { return }
            retries = 0
            launch()
        }
    }

    /// The new list of approved computers. The session of a computer that is
    /// no longer on it ends at once.
    public func setDevices(_ devices: [ReceiverSettings.Device]) {
        sync {
            guard settings != nil else { return }
            settings!.devices = devices
            // Starting later uses the new list. A run that did not take it
            // may still hold a revoked key, so it must not go on.
            guard let p = process else { return }
            guard p.send(settings!.devicesLine) else { return p.kill() }
            unconfirmed += 1
            lists += 1
            let sent = lists, g = gen
            queue.asyncAfter(deadline: .now() + timing.confirmWithin) { [weak self] in
                // They are confirmed in order: this one is still waiting
                // when more are than were sent after it.
                guard let self, g == self.gen, self.unconfirmed > self.lists - sent else { return }
                p.kill()
            }
        }
    }

    /// Opens an invitation. The receiver keeps only the token's hash. False
    /// when it isn't listening.
    func invite(_ token: Secret, lasts: TimeInterval) -> Bool {
        sync {
            guard case .listening = current, let p = process else { return false }
            return p.send(ReceiverSettings.inviteLine(token, seconds: Int(lasts)))
        }
    }

    /// Parts of the setup, for one session.
    func sendSetup(_ parts: [Data], session: UInt64) -> Bool {
        sync {
            // What waits for it is about an older setup.
            self.parts.removeAll { $0.session == session }
            guard open[session] != nil, self.parts.count + parts.count <= Self.mostParts else { return false }
            self.parts += parts.map { (session, $0) }
            nextPart()
            return true
        }
    }

    private func nextPart() {
        while !partSent, !parts.isEmpty {
            let n = parts.removeFirst()
            guard open[n.session] != nil else { continue }
            guard let p = process, p.send(ReceiverSettings.setupLine(n.part, session: n.session)) else { return retry("ended") }
            partSent = true
        }
    }

    /// Closes the invitation and refuses a computer that waits.
    func cancelInvitation() { sync { _ = process?.send(ReceiverSettings.uninviteLine) } }

    /// The owner's answer. An approved key has to be on the list already.
    /// `ports` has the local port of each service it offers, 0 for none.
    func answer(_ request: UInt64, approve: Bool, name: String = "", ports: [Int] = []) {
        sync { _ = process?.send(ReceiverSettings.answerLine(request, approve: approve, name: name, ports: ports)) }
    }

    /// Turns the receiver off. With `wait`, returns when the program is gone
    /// (for when the app quits).
    public func stop(wait: Bool = false) {
        let gone: [PipedChild] = sync {
            settings = nil
            end()
            set(.off)
            return ending
        }
        guard wait else { return }
        let limit = Date().addingTimeInterval(timing.stopWithin + 1)
        while gone.contains(where: \.isRunning) && Date() < limit { usleep(10_000) }
    }

    // MARK: On the queue

    private func launch() {
        end()
        guard let s = settings else { return }
        let g = gen
        if ending.contains(where: \.isRunning) {
            // The last run may still hold the port. It is killed if it
            // doesn't let go.
            set(.starting)
            queue.asyncAfter(deadline: .now() + 0.02) { [weak self] in
                guard let self, g == self.gen else { return }
                self.launch()
            }
            return
        }
        guard FileManager.default.isExecutableFile(atPath: path) else {
            return fail("missing")
        }
        set(.starting)
        do {
            let p = try PipedChild.start(path, onLine: { [weak self] line in
                self?.queue.async { self?.got(line, g) }
            }, onExit: { [weak self] in
                self?.queue.async { self?.ended(g) }
            })
            process = p
            if !p.send(s.startLine) { p.kill() }
        } catch {
            return retry("ended")
        }
        queue.asyncAfter(deadline: .now() + timing.startWithin) { [weak self] in
            guard let self, g == self.gen, self.current == .starting else { return }
            self.retry("ended")
        }
    }

    /// Ends the current run, if any, and ignores what it still says. `now`:
    /// it misbehaves, so it is not asked first.
    private func end(now: Bool = false) {
        gen += 1
        listeningSince = nil
        unconfirmed = 0
        open = [:]
        parts = []
        partSent = false
        ending.removeAll { !$0.isRunning }
        guard let p = process else { return }
        process = nil
        ending.append(p)
        if now { return p.kill() }
        _ = p.send(ReceiverSettings.stopLine)
        p.closeInput()
        DispatchQueue.global().asyncAfter(deadline: .now() + timing.stopWithin) { p.kill() }
    }

    private func got(_ line: Data?, _ g: Int) {
        guard g == gen, let s = settings else { return }
        guard let line, let e = ReceiverEvent.parse(line) else { return fail("bad-message") }
        switch e {
        case .listening(let address, let key):
            guard current == .starting else { return fail("bad-message") }
            if let wanted = s.identity.publicKey, wanted != key { return fail("wrong-identity") }
            listeningSince = Date()
            set(.listening(address: address, hostKey: key))
        case .connected(let device, let session, let from, _):
            // Not on the list: it was sent just before the receiver read a
            // new one, and the session is ending.
            guard s.devices.contains(where: { $0.id == device }) else { return }
            guard open.count < 64 else { return fail("bad-message") }
            open[session] = Session(device: device, from: from)
        case .disconnected(_, let session, _):
            open[session] = nil
        case .setupNext:
            guard partSent else { return fail("bad-message") }
            partSent = false
            nextPart()
            return
        case .failed(let reason):
            onEvent?(e)
            // Wrong settings stay wrong. Everything else may pass.
            return reason.hasPrefix("bad-") ? fail(reason) : retry(reason)
        case .devices:
            guard unconfirmed > 0 else { return fail("bad-message") }
            unconfirmed -= 1
        case .refused, .service, .offer, .invited, .invitationClosed, .pairing, .paired, .pairingEnded, .setup:
            break
        }
        onEvent?(e)
    }

    private func ended(_ g: Int) {
        guard g == gen else { return }
        retry("ended")
    }

    private func retry(_ reason: String) {
        if let up = listeningSince, Date().timeIntervalSince(up) >= timing.stableAfter { retries = 0 }
        end()
        let wait = timing.waits.delay(forRetry: retries)
        retries += 1
        let g = gen
        set(.waiting(until: Date().addingTimeInterval(wait), problem: problem(reason)))
        queue.asyncAfter(deadline: .now() + wait) { [weak self] in
            guard let self, g == self.gen else { return }
            self.launch()
        }
    }

    private func fail(_ reason: String) {
        end(now: true)
        set(.failed(problem: problem(reason)))
    }

    private func problem(_ reason: String) -> String {
        Wording.receiverProblem(reason, address: settings?.listen ?? "")
    }

    private func set(_ s: State) {
        guard s != current else { return }
        current = s
        onChange?(s)
    }
}
