import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// Friendly local names: a forward opens at `grafana.localhost` instead of
/// localhost:8081.
///
/// Browsers send every `*.localhost` name to this computer by themselves.
/// To drop the port too, Tunnels listens on 127.0.0.1 port 80 and passes
/// each connection to the forward named in its Host header. macOS lets any
/// app use port 80 on 127.0.0.1; Linux usually doesn't, and then the name
/// is opened with its port (`grafana.localhost:8081`), which works just the
/// same in a browser.
///
/// Only HTTP: an https forward opens at `https://grafana.localhost:8443`.
public final class LocalNames: @unchecked Sendable {
    public static let shared = LocalNames()

    private let lock = NSLock()
    private var routes: [String: Int] = [:]
    private var fd: Int32 = -1
    private var clients: Set<Int32> = []
    /// The port it listens on, when it does.
    public private(set) var servingPort: Int?

    public init() {}

    public var isServing: Bool { lock.lock(); defer { lock.unlock() }; return servingPort != nil }

    /// name → port on this computer, for the forwards that have a name.
    public static func routes(for tunnels: [Tunnel]) -> [String: Int] {
        var out: [String: Int] = [:]
        for t in tunnels where !t.paused {
            for f in t.forwards where f.kind == .local {
                if let n = f.localName, Forward.isValidLocalName(n), out[n] == nil { out[n] = f.listenPort }
            }
        }
        return out
    }

    /// Takes the current names. Starts listening the first time there is
    /// one (if port 80 can be had), and stops when there are none.
    public func update(_ newRoutes: [String: Int], port: Int = 80) {
        lock.lock()
        routes = newRoutes
        let listening = fd >= 0
        lock.unlock()
        if newRoutes.isEmpty {
            if listening { stop() }
        } else if !listening {
            start(port: port)
        }
    }

    public func port(for name: String) -> Int? {
        lock.lock(); defer { lock.unlock() }
        return routes[name]
    }

    @discardableResult
    func start(port: Int) -> Bool {
        guard let l = DemandRelay.listener(port: port) else { return false }
        var actual = port
        if port == 0 {
            var addr = sockaddr_in()
            var len = socklen_t(MemoryLayout<sockaddr_in>.size)
            _ = withUnsafeMutablePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(l, $0, &len) } }
            actual = Int(UInt16(bigEndian: addr.sin_port))
        }
        lock.lock()
        fd = l
        servingPort = actual
        lock.unlock()
        let t = Thread { [weak self] in self?.acceptLoop(l) }
        t.name = "tunnels.names"
        t.start()
        return true
    }

    public func stop() {
        lock.lock()
        let l = fd
        let open = clients
        fd = -1
        servingPort = nil
        clients = []
        lock.unlock()
        if l >= 0 { _ = shutdown(l, Int32(SHUT_RDWR)); DemandRelay.closeFD(l) }
        for c in open { _ = shutdown(c, Int32(SHUT_RDWR)) }
    }

    /// The address a browser opens for a forward with a name.
    public func url(for f: Forward) -> URL? {
        guard let n = f.localName, Forward.isValidLocalName(n), f.kind == .local else { return nil }
        let path = Forward.cleanPath(f.openPath)
        let scheme = f.webScheme == .https ? "https" : "http"
        lock.lock(); let served = servingPort; lock.unlock()
        if scheme == "http", let p = served {
            return URL(string: "http://\(n).localhost" + (p == 80 ? "" : ":\(p)") + (path.isEmpty ? "/" : path))
        }
        return URL(string: "\(scheme)://\(n).localhost:\(f.listenPort)" + (path.isEmpty ? "/" : path))
    }

    /// "grafana.localhost:8081" → "grafana"; nil for anything that isn't a
    /// single label under .localhost.
    static func name(fromHost host: String) -> String? {
        var h = host.lowercased()
        if let colon = h.lastIndex(of: ":"), !h.contains("]") { h = String(h[..<colon]) }
        if h.hasSuffix(".") { h.removeLast() }
        guard h.hasSuffix(".localhost") else { return nil }
        let n = String(h.dropLast(".localhost".count))
        return Forward.isValidLocalName(n) ? n : nil
    }

    // MARK: Sockets

    private func acceptLoop(_ l: Int32) {
        while true {
            let c = accept(l, nil, nil)
            if c < 0 {
                if errno == EINTR { continue }
                return
            }
            DemandRelay.noSigPipe(c)
            lock.lock()
            if fd != l { lock.unlock(); DemandRelay.closeFD(c); return }
            clients.insert(c)
            lock.unlock()
            let t = Thread { [weak self] in self?.serve(c) }
            t.name = "tunnels.names.conn"
            t.start()
        }
    }

    private func serve(_ client: Int32) {
        var upstream: Int32 = -1
        defer {
            lock.lock(); clients.remove(client); if upstream >= 0 { clients.remove(upstream) }; lock.unlock()
            if upstream >= 0 { DemandRelay.closeFD(upstream) }
            DemandRelay.closeFD(client)
        }
        let reader = SocketReader(client)
        reader.setTimeout(15)
        guard let headBytes = reader.readHead(), let head = HTTPHead.parse(headBytes), head.isRequest else { return }
        guard let name = head.value("Host").flatMap(Self.name(fromHost:)), let port = port(for: name) else {
            Wire.write(client, ShareGate.response("404 Not Found", body: Wording.noLocalName(head.value("Host") ?? "")))
            return
        }
        guard let up = DemandRelay.connectLocal(port: port) ?? ShareGate.connectLoopback6(port: port) else {
            Wire.write(client, ShareGate.response("502 Bad Gateway", body: Wording.localNameDown(name, port: port)))
            return
        }
        upstream = up
        DemandRelay.noSigPipe(up)
        lock.lock(); clients.insert(up); lock.unlock()
        // The request goes on as it came; then both ways, byte for byte
        // (keep-alive, WebSockets, server-sent events).
        reader.setTimeout(0)
        guard Wire.write(up, headBytes + Data("\r\n\r\n".utf8)), Wire.write(up, reader.takeBuffer()) else { return }
        let done = DispatchSemaphore(value: 0)
        Thread {
            DemandRelay.pump(from: up, to: client)
            done.signal()
        }.start()
        DemandRelay.pump(from: client, to: up)
        done.wait()
    }
}
