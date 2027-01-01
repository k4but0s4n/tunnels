import Foundation
#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif

// Web consoles, such as Kibana: whether what a browser sends them is
// encrypted with a post-quantum method, found out with one connection that
// stops before anything is asked.

/// What a web server does when a browser of today connects.
public enum WebEncryption: Codable, Equatable, Sendable {
    /// TLS 1.3 with this key exchange.
    case tls(group: UInt16)
    /// TLS 1.2 or older, which has no post-quantum key exchange.
    case old
    case none

    public var isPostQuantum: Bool { if case .tls(let g) = self { return Self.postQuantum[g] != nil }; return false }

    static let postQuantum: [UInt16: String] = [0x11EC: "ML-KEM-768 with X25519", 0x11EB: "ML-KEM-768 with P-256", 0x11ED: "ML-KEM-1024 with P-384"]
    static let classical: [UInt16: String] = [0x001D: "X25519", 0x0017: "P-256", 0x0018: "P-384", 0x0019: "P-521"]
    public var method: String {
        switch self {
        case .tls(let g): return Self.postQuantum[g] ?? Self.classical[g] ?? "an unknown method"
        case .old: return "TLS 1.2"
        case .none: return ""
        }
    }
}

public enum WebLook {
    public enum Problem: Error, Equatable, Sendable { case unreachable, notWeb }

    /// A browser's first message, with every method offered and none begun:
    /// the server then has to name the one it wants. (RFC 8446, 4.2.8: a
    /// client may send an empty list to ask for that.)
    static func hello(host: String, random: [UInt8], session: [UInt8]) -> Data {
        func u16(_ n: Int) -> [UInt8] { [UInt8(n >> 8 & 255), UInt8(n & 255)] }
        func sized(_ b: [UInt8]) -> [UInt8] { u16(b.count) + b }
        func ext(_ id: Int, _ b: [UInt8]) -> [UInt8] { u16(id) + sized(b) }
        let suites = [0x1301, 0x1302, 0x1303, 0xC02B, 0xC02F, 0xC02C, 0xC030, 0xCCA9, 0xCCA8, 0xC013, 0xC014, 0x009C, 0x009D, 0x002F, 0x0035].flatMap(u16)
        var e: [UInt8] = []
        // An address isn't a server name.
        if host.contains(where: \.isLetter), !host.contains(":") { e += ext(0, sized([0] + sized(Array(host.utf8)))) }
        e += ext(10, sized([0x11EC, 0x11EB, 0x11ED, 0x001D, 0x0017, 0x0018].flatMap(u16)))
        e += ext(11, [1, 0])
        e += ext(13, sized([0x0403, 0x0804, 0x0401, 0x0503, 0x0805, 0x0501, 0x0806, 0x0601, 0x0807, 0x0201].flatMap(u16)))
        e += ext(16, sized([8] + Array("http/1.1".utf8)))
        e += ext(43, [4, 3, 4, 3, 3])
        e += ext(45, [1, 1])
        e += ext(51, [0, 0])
        var body: [UInt8] = [3, 3]
        body += random
        body.append(UInt8(session.count))
        body += session
        body += sized(suites)
        body += [1, 0] as [UInt8]
        body += sized(e)
        let message: [UInt8] = [1, 0] + sized(body)
        return Data([0x16, 3, 1] as [UInt8] + sized(message))
    }

    /// What the answer says so far. Nil: more of it is needed.
    static func answer(_ d: [UInt8]) -> Result<WebEncryption, Problem>? {
        guard let first = d.first else { return nil }
        // A web server without TLS says so in its own words.
        if first == UInt8(ascii: "H") {
            guard d.count >= 5 else { return nil }
            return d.starts(with: Array("HTTP/".utf8)) ? .success(WebEncryption.none) : .failure(.notWeb)
        }
        guard first == 0x16 || first == 0x15 else { return .failure(.notWeb) }
        guard d.count >= 5 else { return nil }
        guard d[1] == 3 else { return .failure(.notWeb) }
        // An alert: it speaks TLS, and nothing that is offered here suits it.
        if first == 0x15 { return .success(.old) }
        // The first message can come in several records.
        var m: [UInt8] = [], at = 0
        while at + 5 <= d.count, d[at] == 0x16 {
            let n = Int(d[at + 3]) << 8 | Int(d[at + 4])
            guard n > 0, n <= 16640 else { return .failure(.notWeb) }
            m += d[(at + 5)..<min(d.count, at + 5 + n)]
            at += 5 + n
        }
        guard m.count >= 4 else { return nil }
        guard m[0] == 2 else { return .failure(.notWeb) }
        let size = Int(m[1]) << 16 | Int(m[2]) << 8 | Int(m[3])
        guard size < 20_000 else { return .failure(.notWeb) }
        guard m.count >= 4 + size else { return nil }
        let h = Array(m[4..<(4 + size)])
        guard h.count >= 38 + 0, 35 + Int(h[34]) + 3 <= h.count else { return h.count >= 38 ? .failure(.notWeb) : .success(.old) }
        var p = 35 + Int(h[34]) + 3
        guard p + 2 <= h.count else { return .success(.old) }
        p += 2
        var new = false, group: UInt16?
        while p + 4 <= h.count {
            let id = Int(h[p]) << 8 | Int(h[p + 1]), n = Int(h[p + 2]) << 8 | Int(h[p + 3])
            guard p + 4 + n <= h.count else { return .failure(.notWeb) }
            if id == 43, n == 2 { new = h[p + 4] == 3 && h[p + 5] == 4 }
            if id == 51, n >= 2 { group = UInt16(h[p + 4]) << 8 | UInt16(h[p + 5]) }
            p += 4 + n
        }
        guard new else { return .success(.old) }
        return group.map { .success(.tls(group: $0)) } ?? .failure(.notWeb)
    }

    /// One connection. Waits, so not on the main thread.
    public static func run(host: String, port: Int, timeout: TimeInterval = 6) -> Result<WebEncryption, Problem> {
        guard !host.isEmpty, (1...65535).contains(port) else { return .failure(.unreachable) }
        var hints = addrinfo(), list: UnsafeMutablePointer<addrinfo>?
        hints.ai_family = AF_UNSPEC
        #if canImport(Glibc)
        hints.ai_socktype = Int32(SOCK_STREAM.rawValue)
        #else
        hints.ai_socktype = SOCK_STREAM
        #endif
        guard getaddrinfo(host, String(port), &hints, &list) == 0 else { return .failure(.unreachable) }
        defer { freeaddrinfo(list) }
        let until = Date().addingTimeInterval(timeout)
        var next = list, tries = 0
        while let a = next, tries < 4, Date() < until {
            defer { next = a.pointee.ai_next; tries += 1 }
            let fd = socket(a.pointee.ai_family, a.pointee.ai_socktype, a.pointee.ai_protocol)
            guard fd >= 0 else { continue }
            defer { close(fd) }
            _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
            _ = fcntl(fd, F_SETFL, O_NONBLOCK)
            #if canImport(Darwin)
            var on: Int32 = 1
            setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
            let flags: Int32 = 0
            #else
            let flags = Int32(MSG_NOSIGNAL)
            #endif
            func wait(_ what: Int32) -> Bool {
                var p = pollfd(fd: fd, events: Int16(what), revents: 0)
                let left = until.timeIntervalSinceNow
                return left > 0 && poll(&p, 1, Int32(left * 1000)) > 0
            }
            if connect(fd, a.pointee.ai_addr, a.pointee.ai_addrlen) != 0 {
                guard errno == EINPROGRESS, wait(Int32(POLLOUT)) else { continue }
                var e: Int32 = 0, n = socklen_t(MemoryLayout<Int32>.size)
                guard getsockopt(fd, SOL_SOCKET, SO_ERROR, &e, &n) == 0, e == 0 else { continue }
            }
            var g = SystemRandomNumberGenerator()
            func bytes() -> [UInt8] { (0..<32).map { _ in UInt8.random(in: 0...255, using: &g) } }
            let hi = [UInt8](hello(host: host, random: bytes(), session: bytes()))
            guard send(fd, hi, hi.count, flags) == hi.count else { return .failure(.notWeb) }
            var got: [UInt8] = []
            while got.count < 65_536 {
                guard wait(Int32(POLLIN)) else { return .failure(.notWeb) }
                var b = [UInt8](repeating: 0, count: 4096)
                let n = recv(fd, &b, b.count, 0)
                if n <= 0 { if n < 0, errno == EAGAIN || errno == EINTR { continue }; return .failure(.notWeb) }
                got += b.prefix(n)
                if let a = answer(got) { return a }
            }
            return .failure(.notWeb)
        }
        return .failure(.unreachable)
    }
}

/// A web console that is opened without a tunnel.
public struct WebApp: Codable, Equatable, Sendable, Identifiable {
    public var name: String
    public var host: String
    public var port: Int
    public var id: String { "\(host.lowercased()):\(port)" }
    public init(name: String, host: String, port: Int) { (self.name, self.host, self.port) = (name, host, port) }

    /// "https://kibana.example.com:5601/app", "192.0.2.30:5601". Nil: not an address.
    public init?(address: String, name: String = "") {
        let t = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, !t.contains(where: \.isWhitespace) else { return nil }
        let full = t.contains("://") ? t : "https://" + t
        guard let u = URLComponents(string: full), let s = u.scheme?.lowercased(), s == "https" || s == "http", var h = u.host, !h.isEmpty, u.user == nil else { return nil }
        if h.hasPrefix("["), h.hasSuffix("]") { h = String(h.dropFirst().dropLast()) }
        let p = u.port ?? (s == "http" ? 80 : 443)
        guard (1...65535).contains(p), !h.hasPrefix("-") else { return nil }
        let n = SafeText.line(name.trimmingCharacters(in: .whitespaces), limit: 60)
        self.init(name: n.isEmpty ? Self.guess(p) ?? h : n, host: h, port: p)
    }

    /// From its usual port.
    public static func guess(_ port: Int) -> String? {
        [5601: "Kibana", 9200: "Elasticsearch", 3000: "Grafana", 8006: "Proxmox", 9443: "Portainer", 8123: "Home Assistant", 9090: "Prometheus"][port]
    }
}

public struct WebCheck: Codable, Equatable, Sendable {
    public var at: Date
    public var found: WebEncryption
    public init(at: Date = Date(), found: WebEncryption) { (self.at, self.found) = (at, found) }
}

/// A line of the Web apps page.
public struct WebRow: Equatable, Sendable, Identifiable {
    public enum Way: Equatable, Sendable {
        case direct(WebApp)
        /// The tunnel, and how its server encrypts, when that was checked.
        case tunnel(UUID, KeyExchange?)
    }
    public var id: String
    public var name: String
    public var place: String
    public var way: Way

    /// Those that open through a tunnel, then the others. One that a tunnel
    /// leads to isn't listed twice.
    public static func all(tunnels: [Tunnel], apps: [WebApp], _ book: ServerCheckBook) -> [WebRow] {
        var out: [WebRow] = [], led = Set<String>()
        for t in tunnels where t.shareRelay == nil && t.receiver == nil {
            let first = t.jumpChain.first.map { ServerCheckBook.id(user: $0.user, host: $0.host, port: $0.port) } ?? ServerCheckBook.id(user: t.user, host: t.host, port: t.port)
            for f in t.forwards where f.localURL != nil && f.targetSocket == nil {
                let near = ["localhost", "127.0.0.1", "::1"].contains(f.targetHost.lowercased()), host = near ? t.host : f.targetHost
                led.insert("\(host.lowercased()):\(f.targetPort)")
                out.append(WebRow(id: f.id.uuidString, name: f.label ?? WebApp.guess(f.targetPort) ?? t.name, place: "\(Wording.shortHost(host)), port \(f.targetPort)", way: .tunnel(t.id, book.checks[first]?.encryption)))
            }
        }
        for a in apps where !led.contains(a.id) { out.append(WebRow(id: a.id, name: a.name, place: "\(a.host), port \(a.port)", way: .direct(a))) }
        // What needs a look comes first.
        return out.enumerated().sorted { ($0.element.isFine(book) ? 1 : 0, $0.offset) < ($1.element.isFine(book) ? 1 : 0, $1.offset) }.map(\.element)
    }

    public func isFine(_ book: ServerCheckBook) -> Bool {
        switch way {
        case .direct(let a): return book.web[a.id]?.found.isPostQuantum == true
        case .tunnel(_, let e): return e?.isPostQuantum == true
        }
    }
}

extension Wording {
    /// "Classical", "HTTPS with X25519", and whether it needs a look.
    public static func webEncryption(_ r: WebRow, _ book: ServerCheckBook) -> (title: String, text: String, wrong: Bool) {
        switch r.way {
        case .tunnel(_, let e):
            switch e {
            case .standard?, .other?: return ("Post-quantum", "Through a tunnel", false)
            case .classical?: return ("Classical", "Through a tunnel with old encryption", true)
            case nil: return ("Through a tunnel", "Its server wasn\u{2019}t checked yet", false)
            }
        case .direct(let a):
            guard let c = book.web[a.id] else { return ("Not checked", "", false) }
            switch c.found {
            case .none: return ("Not encrypted", "HTTP", true)
            case .old: return ("Classical", "HTTPS with TLS 1.2", true)
            case .tls: return (c.found.isPostQuantum ? "Post-quantum" : "Classical", "HTTPS with \(c.found.method)", !c.found.isPostQuantum)
            }
        }
    }
}
