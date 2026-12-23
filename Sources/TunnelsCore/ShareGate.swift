import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// What stands between a share's public side and the shared port. It
/// listens on 127.0.0.1, and the share's reverse forward points at it
/// instead of the port. It passes HTTP on one request at a time, so it can:
///
/// - ask for the share's password (HTTP Basic: browsers show their own
///   password box) on every request, before anything reaches the port, and
///   take the password out of the request;
/// - record each request and its answer for the webhook inspector
///   (`inspector`).
///
/// A WebSocket (or other upgrade) is checked on its first request and then
/// passed through as it is. Traffic that isn't HTTP is passed through as it
/// is when there is no password, and closed when there is one.
///
/// Wrong passwords are counted: after `maxFailures` in `failureWindow`,
/// every new request gets "429 Too many tries" until the window passes,
/// so a password can't be guessed quickly. Someone who already got in from
/// the same address still does, so a stranger's guesses don't lock them out.
public final class ShareGate: @unchecked Sendable {
    public static let realm = "Tunnels share"
    /// How long a visitor has to send the request's first lines.
    public var headTimeout: TimeInterval = 15
    public var maxFailures = 20
    public var failureWindow: TimeInterval = 60
    /// Connections open at once; more are told to come back.
    public var maxConnections = 200

    private let lock = NSLock()
    private var _password: String?
    private var listener: Int32 = -1
    private var stopped = false
    private var clients: Set<Int32> = []
    private var failures: [Date] = []
    private var connections = 0
    /// Visitors (`visitor(_:)`) who gave the right password.
    private var known: Set<String> = []
    private static let maxKnown = 500
    private let targetPort: Int
    private let now: () -> Date

    /// The port the gate listens on (127.0.0.1).
    public private(set) var port: Int = 0
    /// The shared port the gate passes requests to.
    public var shared: Int { targetPort }

    /// Every request that came through, for the webhook inspector.
    public let inspector = ShareInspector()
    /// How long a kept-alive connection may sit idle between requests.
    public var idleTimeout: TimeInterval = 120

    public init(password: String?, targetPort: Int, now: @escaping () -> Date = Date.init) {
        _password = password
        self.targetPort = targetPort
        self.now = now
    }

    /// Changing it takes effect for the next request. nil: no password.
    public var password: String? {
        get { lock.lock(); defer { lock.unlock() }; return _password }
        set { lock.lock(); if _password != newValue { known = [] }; _password = newValue; lock.unlock() }
    }

    /// Starts listening on a free port.
    public func start() throws {
        guard let fd = DemandRelay.listener(port: 0) else { throw ShareGateError.cannotListen }
        var addr = sockaddr_in()
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        let r = withUnsafeMutablePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &len) }
        }
        guard r == 0 else { DemandRelay.closeFD(fd); throw ShareGateError.cannotListen }
        lock.lock()
        listener = fd
        port = Int(UInt16(bigEndian: addr.sin_port))
        stopped = false
        lock.unlock()
        let t = Thread { [weak self] in self?.acceptLoop(fd) }
        t.name = "tunnels.gate"
        t.start()
    }

    public func stop() {
        lock.lock()
        stopped = true
        let fd = listener
        let open = clients
        listener = -1
        clients = []
        lock.unlock()
        if fd >= 0 { _ = shutdown(fd, Int32(SHUT_RDWR)); DemandRelay.closeFD(fd) }
        for c in open { _ = shutdown(c, Int32(SHUT_RDWR)) }
    }

    // MARK: Rules

    /// Compares without stopping at the first difference.
    static func same(_ a: String, _ b: String) -> Bool {
        let x = Array(a.utf8), y = Array(b.utf8)
        var diff = UInt8(x.count == y.count ? 0 : 1)
        for i in 0..<max(x.count, y.count) {
            diff |= (i < x.count ? x[i] : 0) ^ (i < y.count ? y[i] : 0)
        }
        return diff == 0
    }

    static func response(_ status: String, headers: [String] = [], body: String) -> Data {
        let b = Data(body.utf8)
        var head = "HTTP/1.1 \(status)\r\n"
        for h in headers { head += h + "\r\n" }
        head += "Content-Type: text/plain; charset=utf-8\r\nContent-Length: \(b.count)\r\nConnection: close\r\n\r\n"
        return Data(head.utf8) + b
    }
    static let askPasswordResponse = response("401 Unauthorized",
        headers: ["WWW-Authenticate: Basic realm=\"\(realm)\", charset=\"UTF-8\""],
        body: "This share needs a password.\n")
    static let tooManyResponse = response("429 Too Many Requests", headers: ["Retry-After: 60"],
        body: "Too many wrong passwords. Try again in a minute.\n")
    static let busyResponse = response("503 Service Unavailable", headers: ["Retry-After: 10"],
        body: "Too many people are using this share right now. Try again in a moment.\n")
    static let badRequestResponse = response("400 Bad Request",
        body: "The request says in two different ways how long it is.\n")
    static let notReachableResponse = response("502 Bad Gateway",
        body: "The shared port isn't answering on the computer that shares it.\n")

    /// A password that is easy to read out: three groups of four, with no
    /// letters that look alike (about 62 bits).
    public static func newPassword() -> String {
        let chars = Array("abcdefghjkmnpqrstuvwxyz23456789")
        var g = SystemRandomNumberGenerator()
        return (0..<3).map { _ in String((0..<4).map { _ in chars[Int(g.next(upperBound: UInt(chars.count)))] }) }
            .joined(separator: "-")
    }

    // MARK: Sockets

    private func acceptLoop(_ fd: Int32) {
        while true {
            let c = accept(fd, nil, nil)
            if c < 0 {
                if errno == EINTR { continue }
                return
            }
            DemandRelay.noSigPipe(c)
            lock.lock()
            if stopped { lock.unlock(); DemandRelay.closeFD(c); return }
            if connections >= maxConnections {
                lock.unlock()
                Wire.write(c, Self.busyResponse)
                DemandRelay.closeFD(c)
                continue
            }
            connections += 1
            clients.insert(c)
            lock.unlock()
            let t = Thread { [weak self] in self?.serve(c) }
            t.name = "tunnels.gate.conn"
            t.start()
        }
    }

    private func serve(_ client: Int32) {
        var upstream: Int32 = -1
        defer {
            lock.lock(); connections -= 1; clients.remove(client); if upstream >= 0 { clients.remove(upstream) }; lock.unlock()
            if upstream >= 0 { DemandRelay.closeFD(upstream) }
            DemandRelay.closeFD(client)
        }
        let fromClient = SocketReader(client)
        var upReader: SocketReader?
        var first = true
        while true {
            // In all, not per read: a visitor who sends a byte at a time
            // doesn't hold the connection open.
            let timeout = first ? headTimeout : idleTimeout
            guard let headData = fromClient.readHead(within: timeout) else { return }
            fromClient.setTimeout(timeout)
            if let h = HTTPHead.parse(headData), h.isRequest, h.hasAmbiguousLength {
                Wire.write(client, Self.badRequestResponse)
                return
            }
            guard var head = HTTPHead.parse(headData), head.isRequest, let framing = head.requestFraming else {
                // Not HTTP: as it is, unless a password is asked.
                if first, password == nil, let up = connectTarget() {
                    upstream = up
                    lock.lock(); clients.insert(up); lock.unlock()
                    guard Wire.write(up, headData + Data("\r\n\r\n".utf8) + fromClient.takeBuffer()) else { return }
                    passThrough(client, up)
                }
                return
            }
            first = false
            let started = now()
            let given = Self.password(in: head)
            head.remove("authorization")
            switch check(given, visitor: Self.visitor(head)) {
            case .tooMany:
                Wire.write(client, Self.tooManyResponse)
                record(head, framing: .none, reader: nil, status: 429, started: started, refused: true)
                return
            case .ask:
                Wire.write(client, Self.askPasswordResponse)
                record(head, framing: .none, reader: nil, status: 401, started: started, refused: true)
                return
            case .ok:
                break
            }
            if head.value("expect")?.lowercased() == "100-continue" {
                // Answered here; the port gets the whole request at once.
                head.remove("expect")
                guard Wire.write(client, Data("HTTP/1.1 100 Continue\r\n\r\n".utf8)) else { return }
            }
            if upstream < 0 {
                guard let up = connectTarget() else {
                    Wire.write(client, Self.notReachableResponse)
                    record(head, framing: framing, reader: fromClient, status: 502, started: started, refused: false)
                    return
                }
                upstream = up
                lock.lock(); clients.insert(up); lock.unlock()
                upReader = SocketReader(up)
            }
            guard let up = upReader else { return }
            let upgrade = head.value("upgrade") != nil && head.connectionHas("upgrade")
            guard Wire.write(upstream, head.bytes),
                  let sent = Wire.copyBody(framing, from: fromClient, to: upstream, keep: ShareInspector.bodyLimit) else { return }
            // The answer; informational ones (but 101) are passed on first.
            var answer: HTTPHead
            repeat {
                guard let d = up.readHead(), let h = HTTPHead.parse(d), !h.isRequest else {
                    Wire.write(client, Self.notReachableResponse)
                    inspector.record(.init(time: started, method: head.method, path: head.target,
                                           requestHeaders: Self.headers(head), requestBody: sent.kept, requestSize: sent.size,
                                           status: 0, duration: now().timeIntervalSince(started)))
                    return
                }
                answer = h
                if (100..<200).contains(h.status) && h.status != 101 {
                    guard Wire.write(client, h.bytes) else { return }
                }
            } while (100..<200).contains(answer.status) && answer.status != 101
            guard Wire.write(client, answer.bytes) else { return }
            let back = Wire.copyBody(answer.responseFraming(method: head.method), from: up, to: client, keep: ShareInspector.bodyLimit)
            inspector.record(.init(time: started, method: head.method, path: head.target,
                                   requestHeaders: Self.headers(head), requestBody: sent.kept, requestSize: sent.size,
                                   status: answer.status, responseHeaders: Self.headers(answer),
                                   responseBody: back?.kept ?? Data(), responseSize: back?.size ?? 0,
                                   duration: now().timeIntervalSince(started)))
            if answer.status == 101 && upgrade {
                guard Wire.write(client, up.takeBuffer()), Wire.write(upstream, fromClient.takeBuffer()) else { return }
                passThrough(client, upstream)
                return
            }
            guard back != nil,
                  answer.responseFraming(method: head.method) != .untilClose,
                  !head.connectionHas("close"), !answer.connectionHas("close"),
                  !head.startLine.hasSuffix("HTTP/1.0") else { return }
        }
    }

    enum Check: Equatable { case ok, ask, tooMany }

    /// Whether a request with this password (nil: none) may go through.
    /// A wrong one counts toward the limit; a missing one doesn't.
    /// Once there are too many, only a visitor who got in before may go on,
    /// and a wrong password from them ends that too.
    func check(_ given: String?, visitor: String? = nil) -> Check {
        lock.lock()
        defer { lock.unlock() }
        guard let pw = _password else { return .ok }
        let t = now()
        failures.removeAll { t.timeIntervalSince($0) >= failureWindow }
        if failures.count >= maxFailures {
            guard let given, let visitor, known.contains(visitor) else { return .tooMany }
            if Self.same(given, pw) { return .ok }
            known.remove(visitor)
            return .tooMany
        }
        guard let given else { return .ask }
        if Self.same(given, pw) {
            if let visitor {
                if known.count >= Self.maxKnown { known = [] }
                known.insert(visitor)
            }
            return .ok
        }
        failures.append(t)
        return .ask
    }

    /// Who is asking, as the web server or relay in front says: the address
    /// and the browser. Nil when nothing in front says (a direct share).
    static func visitor(_ head: HTTPHead) -> String? {
        let from = head.values("x-forwarded-for")
        guard !from.isEmpty else { return nil }
        return from.joined(separator: ",") + "\n" + (head.value("user-agent") ?? "")
    }

    static func password(in head: HTTPHead) -> String? {
        guard let v = head.value("authorization") else { return nil }
        let parts = v.split(separator: " ", maxSplits: 1)
        guard parts.count == 2, parts[0].lowercased() == "basic",
              let d = Data(base64Encoded: String(parts[1])),
              let creds = String(data: d, encoding: .utf8), let c = creds.firstIndex(of: ":") else { return nil }
        // Any user name: people only get the password.
        return String(creds[creds.index(after: c)...])
    }

    static func headers(_ h: HTTPHead) -> [ShareInspector.Header] { h.headers.map { .init($0.name, $0.value) } }

    /// A refused or failed request: what came in, nothing from the port.
    private func record(_ head: HTTPHead, framing: HTTPHead.Framing, reader: SocketReader?, status: Int, started: Date, refused: Bool) {
        inspector.record(.init(time: started, method: head.method, path: head.target, requestHeaders: Self.headers(head),
                               requestBody: Data(), status: status, duration: now().timeIntervalSince(started), refused: refused))
    }

    private func connectTarget() -> Int32? {
        guard let fd = DemandRelay.connectLocal(port: targetPort) ?? Self.connectLoopback6(port: targetPort) else { return nil }
        DemandRelay.noSigPipe(fd)
        return fd
    }

    private func passThrough(_ a: Int32, _ b: Int32) {
        let done = DispatchSemaphore(value: 0)
        Thread {
            DemandRelay.pump(from: b, to: a)
            done.signal()
        }.start()
        DemandRelay.pump(from: a, to: b)
        done.wait()
    }

    /// Dev servers that listen on "localhost" sometimes take only ::1.
    static func connectLoopback6(port: Int) -> Int32? {
        let fd = socket(AF_INET6, Sock.stream, 0)
        guard fd >= 0 else { return nil }
        var addr = sockaddr_in6()
        addr.sin6_family = sa_family_t(AF_INET6)
        addr.sin6_port = in_port_t(UInt16(port).bigEndian)
        addr.sin6_addr = in6addr_loopback
        let r = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in6>.size)) }
        }
        if r != 0 { DemandRelay.closeFD(fd); return nil }
        return fd
    }
}

public enum ShareGateError: Error, CustomStringConvertible {
    case cannotListen
    public var description: String { "Couldn't open a port on this computer for the share's password." }
}
