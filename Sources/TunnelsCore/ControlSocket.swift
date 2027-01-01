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
    /// For "trust": the fingerprint the person checked.
    public var fingerprint: String?
    /// For "group": the group to move the tunnel to (nil or empty: none).
    public var group: String?
    /// For "forward": the port on the server, and the local port (nil: chosen).
    public var port: Int?
    public var localPort: Int?
    /// For "agent-ask": the agent ("Claude Code") and the folder it works in.
    /// For "agent-forget": the folder to forget (nil: every one).
    public var client: String?
    public var directory: String?
    /// For "agent-answer": once, always or deny.
    public var answer: String?
    /// For "agent-ask": the tunnel an agent would like.
    public var suggestion: AgentGate.Suggestion?
    /// For "explain": only show what would be sent.
    public var show: Bool?
    /// For "terminal": off, tmux or zellij (Reattach).
    public var reattach: String?
    /// For "session": the saved host, when the session is on one. Its server
    /// travels in `tunnel`.
    public var saved: SavedHost?
    /// For "key-login": the public key to add to the server. Nil: only log in.
    public var publicKey: String?
    /// For "replay": the request to send to the share's port again.
    public var request: ShareInspector.Request?
    /// For "incoming-…": what to change.
    public var incoming: Incoming.Change?
    /// For "vpn-…": what to change.
    public var vpn: VPNNetworks.Change?
    public init(command: String, name: String? = nil, tunnel: Tunnel? = nil, fingerprint: String? = nil, group: String? = nil,
                port: Int? = nil, localPort: Int? = nil, client: String? = nil, directory: String? = nil, answer: String? = nil,
                reattach: String? = nil, saved: SavedHost? = nil, publicKey: String? = nil) {
        self.publicKey = publicKey
        self.reattach = reattach
        self.saved = saved
        self.client = client
        self.directory = directory
        self.answer = answer
        self.command = command
        self.name = name
        self.tunnel = tunnel
        self.fingerprint = fingerprint
        self.group = group
        self.port = port
        self.localPort = localPort
    }
}

/// How many logins a server has had lately, out of how many.
public struct LoginBudget: Codable, Equatable, Sendable {
    public var used: Int
    public var limit: Int
    /// When the oldest of them stops counting.
    public var freesAt: Date?
    public init(used: Int, limit: Int, freesAt: Date?) {
        self.used = used
        self.limit = limit
        self.freesAt = freesAt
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
    /// Its ssh, for measuring traffic, and its server's logins. Nil from an
    /// older service.
    public var pid: Int32?
    public var logins: LoginBudget?
    /// When the service behind it answered last.
    public var answered: Date?

    public init(tunnel: Tunnel, state: TunnelState, lastProblem: String?, log: [String], events: [TunnelEvent],
                service: String?, command: String, pid: Int32? = nil, logins: LoginBudget? = nil) {
        self.pid = pid
        self.logins = logins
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
    /// For "list", "status" and "watch": the look of the bar icon
    /// (empty, allUp, reconnecting, failed, allPaused).
    public var overall: String?
    /// For "scan": the server's host keys, for the person to compare.
    public var hostKeys: [HostKeyInfo]?
    /// For "list", "status" and "watch": a newer version of Tunnels, when the
    /// daily check found one (Linux service only).
    public var update: String?
    /// For "removed": the tunnels removed in the last 30 days.
    public var removed: [RemovedSummary]?
    /// For "ports": what listens on the server.
    public var serverPorts: ServerPorts.Listing?
    /// For "share-check": what the server allows for sharing.
    public var shareCheck: Share.Check?
    /// For "agent-ask" (the question's id) and "agent-status"
    /// (waiting, allowed, denied or expired).
    public var agentRequest: String?
    public var agentStatus: String?
    /// For "watch": what AI agents ask (Linux service only).
    public var agents: AgentGate.State?
    /// For "inspect" and "replay": the requests that reached a share.
    public var inspector: ShareInspector.View?
    /// For "terminal": the arguments for /usr/bin/ssh.
    public var arguments: [String]?
    /// For "connect-status": the Macs this computer is paired with.
    public var connect: [ConnectStatus]?
    /// For "incoming-…" (Linux service only): who may connect here, and for
    /// "incoming-invite" the invitation, which is as good as a password.
    public var incoming: Incoming.Report?
    public var invitation: String?
    /// For "vpn-…": the networks as they are now.
    public var vpn: [VPNNetworks.Report]?
    /// For "session": the shared connection it goes over or opens, and
    /// whether it is the one that logs in.
    public var controlPath: String?
    public var login: Bool?
    /// For "session" and "logins".
    public var logins: LoginBudget?

    /// "test": how far it came (`TestOutcome.Stage`), why it ended
    /// (`ExitReason.word`), and what ssh said.
    public var stage: String?
    public var reason: String?
    public var output: [String]?
    /// For "explain".
    public var explained: AIExplain.Reply?

    public init(ok: Bool, message: String? = nil, tunnels: [TunnelSummary]? = nil, details: TunnelDetails? = nil,
                overall: String? = nil, hostKeys: [HostKeyInfo]? = nil, update: String? = nil, removed: [RemovedSummary]? = nil,
                serverPorts: ServerPorts.Listing? = nil, shareCheck: Share.Check? = nil,
                agentRequest: String? = nil, agentStatus: String? = nil, arguments: [String]? = nil,
                controlPath: String? = nil, login: Bool? = nil, logins: LoginBudget? = nil, connect: [ConnectStatus]? = nil) {
        self.connect = connect
        self.controlPath = controlPath
        self.login = login
        self.logins = logins
        self.arguments = arguments
        self.agentRequest = agentRequest
        self.agentStatus = agentStatus
        self.ok = ok
        self.message = message
        self.tunnels = tunnels
        self.details = details
        self.overall = overall
        self.hostKeys = hostKeys
        self.update = update
        self.removed = removed
        self.serverPorts = serverPorts
        self.shareCheck = shareCheck
    }
}

/// One removed tunnel, as "removed" reports it.
public struct RemovedSummary: Codable, Equatable, Sendable {
    public var id: UUID
    public var name: String
    public var description: String
    /// Unix time it was removed.
    public var removedAt: Double
    public init(_ r: RemovedTunnel) {
        id = r.tunnel.id
        name = r.tunnel.name
        description = Wording.describe(r.tunnel)
        removedAt = r.removedAt.timeIntervalSince1970
    }
}

/// One host key a server offered, as "scan" reports it.
public struct HostKeyInfo: Codable, Equatable, Sendable {
    public var type: String
    public var fingerprint: String
    public init(type: String, fingerprint: String) {
        self.type = type
        self.fingerprint = fingerprint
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

    /// Like writeAll, but a closed peer is an error, never SIGPIPE.
    @discardableResult
    static func sendAll(_ fd: Int32, _ data: Data) -> Bool {
        #if os(Linux)
        let flags = Int32(MSG_NOSIGNAL)
        #else
        let flags: Int32 = 0
        #endif
        return data.withUnsafeBytes { raw -> Bool in
            var off = 0
            while off < raw.count {
                let n = send(fd, raw.baseAddress! + off, raw.count - off, flags)
                if n <= 0 { return false }
                off += n
            }
            return true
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
    /// What a "watch" client gets first and after each `broadcast()`. When
    /// nil, "watch" is refused.
    public var snapshot: (() -> ControlResponse)?
    private let watchLock = NSLock()
    /// Each watcher's socket and the last line it was sent.
    private var watchers: [Int32: Data] = [:]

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
        guard r == 0, listen(fd, 16) == 0 else { close(fd); throw StartError.failed("bind \(path): errno \(errno)") }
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
            // No program started from here may keep it.
            _ = fcntl(c, F_SETFD, FD_CLOEXEC)
            // One thread per client, so a slow request (a test login) or a
            // long-lived "watch" never holds up the others.
            let t = Thread { [weak self] in
                guard let self else { close(c); return }
                self.serve(c)
            }
            t.name = "tunnels.control.client"
            t.start()
        }
    }

    private func serve(_ c: Int32) {
        Sock.setTimeout(c, seconds: 5)
        guard let line = Sock.readLine(c), let req = OthersJSON.decode(ControlRequest.self, from: line) else {
            reply(c, ControlResponse(ok: false, message: "Bad request."))
            close(c)
            return
        }
        if req.command == "watch", let snapshot {
            watch(c, first: snapshot())
            return
        }
        reply(c, handler(req))
        close(c)
    }

    private func reply(_ c: Int32, _ r: ControlResponse) {
        if var data = try? JSONEncoder().encode(r) {
            data.append(0x0A)
            Sock.sendAll(c, data)
        }
    }

    /// Keeps the connection: one JSON line now and one per change, until the
    /// client hangs up.
    private func watch(_ c: Int32, first: ControlResponse) {
        guard var data = try? Self.stable(first) else { close(c); return }
        data.append(0x0A)
        // No read timeout from here on: a watcher just sits there.
        var none = timeval(tv_sec: 0, tv_usec: 0)
        setsockopt(c, SOL_SOCKET, SO_RCVTIMEO, &none, socklen_t(MemoryLayout<timeval>.size))
        watchLock.lock()
        let ok = Sock.sendAll(c, data)
        if ok { watchers[c] = data }
        watchLock.unlock()
        guard ok else { close(c); return }
        var buf = [UInt8](repeating: 0, count: 256)
        while running {
            let n = read(c, &buf, buf.count)
            if n > 0 { continue }
            if n < 0 && errno == EINTR { continue }
            break
        }
        watchLock.lock()
        let mine = watchers.removeValue(forKey: c) != nil
        watchLock.unlock()
        if mine { close(c) }
    }

    /// Sorted keys, so the same snapshot is always the same bytes and an
    /// unchanged one can be skipped.
    private static func stable(_ r: ControlResponse) throws -> Data {
        let e = JSONEncoder()
        e.outputFormatting = .sortedKeys
        return try e.encode(r)
    }

    /// Sends the current snapshot to every watcher, when it changed since the
    /// last one. Safe from any thread.
    public func broadcast() {
        guard let snapshot, var data = try? Self.stable(snapshot()) else { return }
        data.append(0x0A)
        watchLock.lock()
        defer { watchLock.unlock() }
        var dead: [Int32] = []
        for (w, last) in watchers where last != data {
            if Sock.sendAll(w, data) { watchers[w] = data } else { dead.append(w) }
        }
        for w in dead { shutdown(w, Int32(SHUT_RDWR)) }
        for w in dead { watchers[w] = nil; close(w) }
    }

    public var watcherCount: Int {
        watchLock.lock(); defer { watchLock.unlock() }
        return watchers.count
    }

    public func stop() {
        guard running else { return }
        running = false
        shutdown(fd, Int32(SHUT_RDWR))
        close(fd)
        unlink(path)
        watchLock.lock()
        for w in watchers.keys { shutdown(w, Int32(SHUT_RDWR)) }
        watchLock.unlock()
    }
}

public struct ControlClient {
    public let path: String
    public init(path: String = AppPaths.socket.path) { self.path = path }

    /// True when the app is running and answering.
    public var isServing: Bool { (try? send(ControlRequest(command: "ping"))) != nil }

    public enum ClientError: Error { case notRunning, badReply }

    /// Calls `onUpdate` with the first snapshot and each change after it,
    /// until the service goes away (then returns) or `onUpdate` returns false.
    public func watch(_ onUpdate: (ControlResponse) -> Bool) throws {
        let fd = socket(AF_UNIX, Sock.stream, 0)
        guard fd >= 0, var addr = Sock.address(path) else { throw ClientError.notRunning }
        defer { close(fd) }
        Sock.setTimeout(fd, seconds: 5)
        guard Sock.withAddr(&addr, { connect(fd, $0, $1) }) == 0 else { throw ClientError.notRunning }
        var data = try JSONEncoder().encode(ControlRequest(command: "watch"))
        data.append(0x0A)
        Sock.writeAll(fd, data)
        var none = timeval(tv_sec: 0, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &none, socklen_t(MemoryLayout<timeval>.size))
        var pending = Data()
        var buf = [UInt8](repeating: 0, count: 16384)
        while true {
            let n = read(fd, &buf, buf.count)
            if n < 0 && errno == EINTR { continue }
            if n <= 0 { return }
            pending.append(contentsOf: buf[0..<n])
            while let nl = pending.firstIndex(of: 0x0A) {
                let line = pending[pending.startIndex..<nl]
                pending = Data(pending[(nl + 1)...])
                guard let resp = OthersJSON.decode(ControlResponse.self, from: line) else { throw ClientError.badReply }
                if !onUpdate(resp) { return }
            }
        }
    }

    /// `timeout`: how long to wait for the answer. A test login or a look at a
    /// server's ports takes longer than the rest.
    public func send(_ req: ControlRequest, timeout: Int = 5) throws -> ControlResponse {
        let fd = socket(AF_UNIX, Sock.stream, 0)
        guard fd >= 0, var addr = Sock.address(path) else { throw ClientError.notRunning }
        defer { close(fd) }
        Sock.setTimeout(fd, seconds: timeout)
        guard Sock.withAddr(&addr, { connect(fd, $0, $1) }) == 0 else { throw ClientError.notRunning }
        var data = try JSONEncoder().encode(req)
        data.append(0x0A)
        Sock.writeAll(fd, data)
        // One request with both its bodies is close to 1 MB.
        guard let line = Sock.readLine(fd, limit: 1 << 22), let resp = OthersJSON.decode(ControlResponse.self, from: line) else {
            throw ClientError.badReply
        }
        return resp
    }
}
