import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// The password in front of a share. It listens on 127.0.0.1, and the
/// share's reverse forward points at it instead of the shared port. Each
/// new connection must start with an HTTP request carrying the password
/// (HTTP Basic: browsers show their own password box). Then the connection
/// is passed through to the shared port as it is.
///
/// The check is per connection. A browser that keeps a connection open
/// sends the password on every request anyway. The password is never
/// passed on: the Authorization header is taken out first.
///
/// Wrong passwords are counted: after `maxFailures` in `failureWindow`,
/// every new connection gets "429 Too many tries" until the window passes,
/// so a password can't be guessed quickly.
public final class ShareGate: @unchecked Sendable {
    public static let realm = "Tunnels share"
    /// How long a visitor has to send the request's first lines.
    public var headTimeout: TimeInterval = 15
    public var maxFailures = 20
    public var failureWindow: TimeInterval = 60

    private let lock = NSLock()
    private var _password: String
    private var listener: Int32 = -1
    private var stopped = false
    private var clients: Set<Int32> = []
    private var failures: [Date] = []
    private let targetPort: Int
    private let now: () -> Date

    /// The port the gate listens on (127.0.0.1).
    public private(set) var port: Int = 0

    public init(password: String, targetPort: Int, now: @escaping () -> Date = Date.init) {
        _password = password
        self.targetPort = targetPort
        self.now = now
    }

    /// Changing it takes effect for the next connection; open ones stay.
    public var password: String {
        get { lock.lock(); defer { lock.unlock() }; return _password }
        set { lock.lock(); _password = newValue; lock.unlock() }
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

    // MARK: Rules, kept apart from sockets for tests

    public enum Verdict: Equatable {
        /// Pass on these bytes (the head without the password) and go on.
        case pass(Data)
        case askPassword
        case tooManyTries
        case notHTTP
    }

    /// What to do with a connection whose first bytes are `head` (up to and
    /// including the blank line).
    public func judge(head: Data) -> Verdict {
        lock.lock()
        let t = now()
        failures.removeAll { t.timeIntervalSince($0) >= failureWindow }
        let blocked = failures.count >= maxFailures
        let pw = _password
        lock.unlock()
        if blocked { return .tooManyTries }
        // Only the headers are read as text; body bytes that came along
        // are passed on untouched.
        let end = Data("\r\n\r\n".utf8)
        guard let r = head.range(of: end), let parsed = Self.parse(Data(head[head.startIndex..<r.lowerBound])) else { return .notHTTP }
        if let given = parsed.password, Self.same(given, pw) {
            return .pass(parsed.withoutAuthorization + end + Data(head[r.upperBound...]))
        }
        if parsed.password != nil {
            lock.lock(); failures.append(t); lock.unlock()
        }
        return .askPassword
    }

    struct Head {
        var password: String?
        var withoutAuthorization: Data
    }

    /// Reads the request line and headers (without the blank line). nil if
    /// it isn't HTTP.
    static func parse(_ head: Data) -> Head? {
        let text = String(decoding: head, as: UTF8.self)
        var lines = text.components(separatedBy: "\r\n")
        guard let first = lines.first, first.split(separator: " ").count == 3,
              first.hasSuffix("HTTP/1.1") || first.hasSuffix("HTTP/1.0") else { return nil }
        var password: String?
        lines.removeAll { line in
            guard let colon = line.firstIndex(of: ":"),
                  line[..<colon].trimmingCharacters(in: .whitespaces).lowercased() == "authorization" else { return false }
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            let parts = value.split(separator: " ", maxSplits: 1)
            if parts.count == 2, parts[0].lowercased() == "basic",
               let d = Data(base64Encoded: String(parts[1])),
               let creds = String(data: d, encoding: .utf8), let c = creds.firstIndex(of: ":") {
                // Any user name: people only get the password.
                password = String(creds[creds.index(after: c)...])
            }
            return true
        }
        return Head(password: password, withoutAuthorization: Data(lines.joined(separator: "\r\n").utf8))
    }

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
            clients.insert(c)
            lock.unlock()
            let t = Thread { [weak self] in self?.serve(c) }
            t.name = "tunnels.gate.conn"
            t.start()
        }
    }

    private func serve(_ client: Int32) {
        defer {
            lock.lock(); clients.remove(client); lock.unlock()
            DemandRelay.closeFD(client)
        }
        guard let head = readHead(client) else { return }
        switch judge(head: head) {
        case .askPassword: write(client, Self.askPasswordResponse); return
        case .tooManyTries: write(client, Self.tooManyResponse); return
        case .notHTTP: return
        case .pass(let bytes):
            guard let up = DemandRelay.connectLocal(port: targetPort) ?? Self.connectLoopback6(port: targetPort) else {
                write(client, Self.notReachableResponse)
                return
            }
            DemandRelay.noSigPipe(up)
            lock.lock(); clients.insert(up); lock.unlock()
            if !write(up, bytes) { lock.lock(); clients.remove(up); lock.unlock(); DemandRelay.closeFD(up); return }
            let done = DispatchSemaphore(value: 0)
            Thread {
                DemandRelay.pump(from: up, to: client)
                done.signal()
            }.start()
            DemandRelay.pump(from: client, to: up)
            done.wait()
            lock.lock(); clients.remove(up); lock.unlock()
            DemandRelay.closeFD(up)
        }
    }

    /// Reads up to the end of the headers (the blank line) and the bytes of
    /// the body that came with them. nil on a timeout, EOF or 32 KB of headers.
    private func readHead(_ fd: Int32) -> Data? {
        var tv = timeval(tv_sec: Int(headTimeout), tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        defer {
            var zero = timeval(tv_sec: 0, tv_usec: 0)
            setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &zero, socklen_t(MemoryLayout<timeval>.size))
        }
        var data = Data()
        var buf = [UInt8](repeating: 0, count: 4096)
        let end = Data("\r\n\r\n".utf8)
        while data.count < 32 * 1024 {
            let n = read(fd, &buf, buf.count)
            if n < 0 && errno == EINTR { continue }
            if n <= 0 { return nil }
            data.append(contentsOf: buf[0..<n])
            if data.range(of: end) != nil { return data }
        }
        return nil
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

    @discardableResult
    private func write(_ fd: Int32, _ d: Data) -> Bool {
        var off = 0
        let bytes = [UInt8](d)
        while off < bytes.count {
            let w = bytes.withUnsafeBytes { send(fd, $0.baseAddress! + off, bytes.count - off, DemandRelay.sendFlags) }
            if w < 0 && errno == EINTR { continue }
            if w <= 0 { return false }
            off += w
        }
        return true
    }
}

public enum ShareGateError: Error, CustomStringConvertible {
    case cannotListen
    public var description: String { "Couldn't open a port on this computer for the share's password." }
}
