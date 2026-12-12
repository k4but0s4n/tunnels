import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// The `tunnels` command talks to the running app over a Unix socket in the
/// app's folder (readable by this user only). One JSON line each way.
public struct ControlRequest: Codable, Equatable, Sendable {
    public var command: String
    public var name: String?
    /// For "add" and "update": the whole tunnel.
    public var tunnel: Tunnel?
    public init(command: String, name: String? = nil, tunnel: Tunnel? = nil) {
        self.command = command
        self.name = name
        self.tunnel = tunnel
    }
}

/// Everything about one tunnel, for "get" (the TUI's detail view).
public struct TunnelDetails: Codable, Equatable, Sendable {
    public var tunnel: Tunnel
    public var state: TunnelState
    public var lastProblem: String?
    public var log: [String]
    public var events: [TunnelEvent]
    public var service: String?
    public var command: String

    public init(tunnel: Tunnel, state: TunnelState, lastProblem: String?, log: [String], events: [TunnelEvent],
                service: String?, command: String) {
        self.tunnel = tunnel
        self.state = state
        self.lastProblem = lastProblem
        self.log = log
        self.events = events
        self.service = service
        self.command = command
    }
}

public struct ControlResponse: Codable, Equatable, Sendable {
    public var ok: Bool
    public var message: String?
    public var tunnels: [TunnelSummary]?
    public var details: TunnelDetails?

    public init(ok: Bool, message: String? = nil, tunnels: [TunnelSummary]? = nil, details: TunnelDetails? = nil) {
        self.ok = ok
        self.message = message
        self.tunnels = tunnels
        self.details = details
    }
}

enum Sock {
    static var stream: Int32 {
        #if os(Linux)
        return Int32(SOCK_STREAM.rawValue)
        #else
        return SOCK_STREAM
        #endif
    }

    static func address(_ path: String) -> sockaddr_un? {
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        let cap = MemoryLayout.size(ofValue: addr.sun_path)
        guard bytes.count < cap else { return nil }
        withUnsafeMutableBytes(of: &addr.sun_path) { raw in
            for (i, b) in bytes.enumerated() { raw[i] = b }
            raw[bytes.count] = 0
        }
        return addr
    }

    static func withAddr<T>(_ addr: inout sockaddr_un, _ body: (UnsafePointer<sockaddr>, socklen_t) -> T) -> T {
        withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { body($0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
    }

    static func readLine(_ fd: Int32, limit: Int = 1 << 20) -> Data? {
        var data = Data()
        var buf = [UInt8](repeating: 0, count: 4096)
        while data.count < limit {
            let n = read(fd, &buf, buf.count)
            if n <= 0 { break }
            data.append(contentsOf: buf[0..<n])
            if buf[0..<n].contains(0x0A) { break }
        }
        return data.isEmpty ? nil : data
    }

    static func writeAll(_ fd: Int32, _ data: Data) {
        data.withUnsafeBytes { raw in
            var off = 0
            while off < raw.count {
                let n = write(fd, raw.baseAddress! + off, raw.count - off)
                if n <= 0 { return }
                off += n
            }
        }
    }

    static func setTimeout(_ fd: Int32, seconds: Int) {
        var tv = timeval(tv_sec: seconds, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
    }
}

public final class ControlServer {
    public let path: String
    private var fd: Int32 = -1
    private var running = false
    private let handler: (ControlRequest) -> ControlResponse

    public init(path: String = AppPaths.socket.path, handler: @escaping (ControlRequest) -> ControlResponse) {
        self.path = path
        self.handler = handler
    }

    public enum StartError: Error { case alreadyRunning, failed(String) }

    public func start() throws {
        if ControlClient(path: path).isServing { throw StartError.alreadyRunning }
        try? FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent,
                                                 withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        unlink(path)
        fd = socket(AF_UNIX, Sock.stream, 0)
        guard fd >= 0, var addr = Sock.address(path) else { throw StartError.failed("socket") }
        let oldMask = umask(0o077)
        let r = Sock.withAddr(&addr) { bind(fd, $0, $1) }
        umask(oldMask)
        guard r == 0, listen(fd, 8) == 0 else { close(fd); throw StartError.failed("bind \(path): errno \(errno)") }
        chmod(path, 0o600)
        running = true
        let t = Thread { [weak self] in self?.acceptLoop() }
        t.name = "tunnels.control"
        t.start()
    }

    private func acceptLoop() {
        let listenFD = fd
        while running {
            let c = accept(listenFD, nil, nil)
            if c < 0 {
                if !running { break }
                if errno == EINTR { continue }
                break
            }
            Sock.setTimeout(c, seconds: 5)
            var response = ControlResponse(ok: false, message: "Bad request.", tunnels: nil)
            if let line = Sock.readLine(c), let req = try? JSONDecoder().decode(ControlRequest.self, from: line) {
                response = handler(req)
            }
            if var data = try? JSONEncoder().encode(response) {
                data.append(0x0A)
                Sock.writeAll(c, data)
            }
            close(c)
        }
    }

    public func stop() {
        guard running else { return }
        running = false
        shutdown(fd, Int32(SHUT_RDWR))
        close(fd)
        unlink(path)
    }
}

public struct ControlClient {
    public let path: String
    public init(path: String = AppPaths.socket.path) { self.path = path }

    /// True when the app is running and answering.
    public var isServing: Bool { (try? send(ControlRequest(command: "ping"))) != nil }

    public enum ClientError: Error { case notRunning, badReply }

    public func send(_ req: ControlRequest) throws -> ControlResponse {
        let fd = socket(AF_UNIX, Sock.stream, 0)
        guard fd >= 0, var addr = Sock.address(path) else { throw ClientError.notRunning }
        defer { close(fd) }
        Sock.setTimeout(fd, seconds: 5)
        guard Sock.withAddr(&addr, { connect(fd, $0, $1) }) == 0 else { throw ClientError.notRunning }
        var data = try JSONEncoder().encode(req)
        data.append(0x0A)
        Sock.writeAll(fd, data)
        guard let line = Sock.readLine(fd), let resp = try? JSONDecoder().decode(ControlResponse.self, from: line) else {
            throw ClientError.badReply
        }
        return resp
    }
}
