import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// The listening half of an on-demand tunnel. It holds the tunnel's ports on
/// 127.0.0.1 itself, tells the supervisor when a connection arrives (so ssh
/// starts), and passes each connection's bytes to ssh's own forward on an
/// inner port that only ssh and this relay use. It also counts open
/// connections and the last use, for the idle stop.
///
/// Plain sockets and one thread per direction: connections through a tunnel
/// are few, and this keeps the core free of dependencies.
public final class DemandRelay: @unchecked Sendable {
    /// One port this relay listens on, and the inner port ssh forwards from.
    public struct Mapping: Equatable, Sendable {
        public var listenPort: Int
        public var innerPort: Int
    }

    /// Called (on any thread) when a connection arrives.
    public var onConnection: (() -> Void)?
    /// How long a new connection waits for ssh to be ready before it is closed.
    public var connectWait: TimeInterval = 30

    private let lock = NSLock()
    private var listeners: [Int32] = []
    private var inner: [Int: Int] = [:]
    private var open = 0
    private var lastUse: Date
    private var stopped = false
    private var clients: Set<Int32> = []
    private let now: () -> Date

    public init(now: @escaping () -> Date = Date.init) {
        self.now = now
        lastUse = now()
    }

    /// Connections open right now.
    public var openConnections: Int { lock.lock(); defer { lock.unlock() }; return open }

    /// When the last connection closed (or the relay started).
    public var lastUsed: Date { lock.lock(); defer { lock.unlock() }; return lastUse }

    /// Points each listening port at a new inner port (before each ssh start).
    public func setInner(_ mappings: [Mapping]) {
        lock.lock()
        inner = Dictionary(uniqueKeysWithValues: mappings.map { ($0.listenPort, $0.innerPort) })
        lock.unlock()
    }

    /// Starts listening on `ports` (127.0.0.1). Throws the first port that is
    /// taken; nothing is left listening then.
    public func listen(on ports: [Int]) throws {
        var opened: [Int32] = []
        for p in ports {
            guard let fd = Self.listener(port: p) else {
                opened.forEach { _ = Self.closeFD($0) }
                throw DemandRelayError.portTaken(p)
            }
            opened.append(fd)
        }
        lock.lock()
        listeners = opened
        stopped = false
        lastUse = now()
        lock.unlock()
        for (fd, port) in zip(opened, ports) {
            let t = Thread { [weak self] in self?.acceptLoop(fd, port: port) }
            t.name = "tunnels.relay.\(port)"
            t.start()
        }
    }

    /// Stops listening and closes every connection.
    public func stop() {
        lock.lock()
        stopped = true
        let fds = listeners
        let open = clients
        listeners = []
        clients = []
        lock.unlock()
        for fd in fds { _ = shutdown(fd, Int32(SHUT_RDWR)); _ = Self.closeFD(fd) }
        for fd in open { _ = shutdown(fd, Int32(SHUT_RDWR)) }
    }

    /// Closes the connections that are open (ssh went away), but keeps
    /// listening.
    public func dropConnections() {
        lock.lock()
        let open = clients
        lock.unlock()
        for fd in open { _ = shutdown(fd, Int32(SHUT_RDWR)) }
    }

    /// A free port on 127.0.0.1 for ssh's inner forward.
    public static func freeInnerPort() -> Int? {
        guard let fd = listener(port: 0) else { return nil }
        defer { _ = closeFD(fd) }
        var addr = sockaddr_in()
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        let r = withUnsafeMutablePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &len) }
        }
        guard r == 0 else { return nil }
        return Int(UInt16(bigEndian: addr.sin_port))
    }

    // MARK: Sockets

    private func acceptLoop(_ fd: Int32, port: Int) {
        while true {
            let client = accept(fd, nil, nil)
            if client < 0 {
                if errno == EINTR { continue }
                return // closed by stop()
            }
            Self.noSigPipe(client)
            lock.lock()
            if stopped { lock.unlock(); _ = Self.closeFD(client); return }
            open += 1
            clients.insert(client)
            lock.unlock()
            onConnection?()
            let t = Thread { [weak self] in self?.serve(client, port: port) }
            t.name = "tunnels.relay.conn"
            t.start()
        }
    }

    private func serve(_ client: Int32, port: Int) {
        defer { finished(client) }
        let deadline = Date().addingTimeInterval(connectWait)
        var upstream: Int32 = -1
        while Date() < deadline {
            lock.lock(); let target = inner[port]; let isStopped = stopped; lock.unlock()
            if isStopped { return }
            if let target, let fd = Self.connectLocal(port: target) { upstream = fd; break }
            usleep(200_000)
        }
        guard upstream >= 0 else { return }
        Self.noSigPipe(upstream)
        lock.lock(); clients.insert(upstream); lock.unlock()
        let done = DispatchSemaphore(value: 0)
        let back = Thread {
            Self.pump(from: upstream, to: client)
            done.signal()
        }
        back.start()
        Self.pump(from: client, to: upstream)
        done.wait()
        lock.lock(); clients.remove(upstream); lock.unlock()
        _ = Self.closeFD(upstream)
    }

    private func finished(_ client: Int32) {
        lock.lock()
        clients.remove(client)
        open = max(0, open - 1)
        lastUse = now()
        lock.unlock()
        _ = Self.closeFD(client)
    }

    /// Copies until EOF or an error, then half-closes the other side.
    static func pump(from a: Int32, to b: Int32) {
        var buf = [UInt8](repeating: 0, count: 32 * 1024)
        outer: while true {
            let n = read(a, &buf, buf.count)
            if n < 0 && errno == EINTR { continue }
            if n <= 0 { break }
            var off = 0
            while off < n {
                let w = buf.withUnsafeBytes { send(b, $0.baseAddress! + off, n - off, sendFlags) }
                if w < 0 && errno == EINTR { continue }
                if w <= 0 { break outer }
                off += w
            }
        }
        _ = shutdown(b, Int32(SHUT_WR))
        _ = shutdown(a, Int32(SHUT_RD))
    }

    /// A closed peer is an error, never SIGPIPE.
    static var sendFlags: Int32 {
        #if os(Linux)
        return Int32(MSG_NOSIGNAL)
        #else
        return 0
        #endif
    }

    static func listener(port: Int) -> Int32? {
        let fd = socket(AF_INET, Sock.stream, 0)
        guard fd >= 0 else { return nil }
        var yes: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = in_port_t(UInt16(port).bigEndian)
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        let ok = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        } == 0 && Glibc_or_Darwin.listen(fd, 64) == 0
        if !ok { _ = closeFD(fd); return nil }
        return fd
    }

    static func connectLocal(port: Int) -> Int32? {
        let fd = socket(AF_INET, Sock.stream, 0)
        guard fd >= 0 else { return nil }
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = in_port_t(UInt16(port).bigEndian)
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        let r = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        if r != 0 { _ = closeFD(fd); return nil }
        return fd
    }

    static func noSigPipe(_ fd: Int32) {
        #if canImport(Darwin)
        var yes: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &yes, socklen_t(MemoryLayout<Int32>.size))
        #endif
    }

    @discardableResult
    static func closeFD(_ fd: Int32) -> Int32 {
        #if canImport(Glibc)
        return Glibc.close(fd)
        #else
        return Darwin.close(fd)
        #endif
    }
}

enum Glibc_or_Darwin {
    static func listen(_ fd: Int32, _ backlog: Int32) -> Int32 {
        #if canImport(Glibc)
        return Glibc.listen(fd, backlog)
        #else
        return Darwin.listen(fd, backlog)
        #endif
    }
}

public enum DemandRelayError: Error, Equatable {
    case portTaken(Int)
}
