import Foundation

/// The requests that reached a share, newest first, in memory only: the
/// webhook inspector. Each one can be sent again to the shared port.
public final class ShareInspector: @unchecked Sendable {
    public struct Exchange: Identifiable, Equatable, Codable, Sendable, ShareRequestLine {
        public var id: Int
        public var time: Date
        public var method: String
        public var path: String
        public var requestHeaders: [Header]
        public var requestBody: Data
        public var requestSize: Int
        /// 0 when the port didn't answer.
        public var status: Int
        public var responseHeaders: [Header]
        public var responseBody: Data
        public var responseSize: Int
        public var duration: TimeInterval
        /// Sent again from the inspector, not by a visitor.
        public var replayed: Bool
        /// Turned away for a missing or wrong password: never reached the port.
        public var refused: Bool

        public init(id: Int = 0, time: Date, method: String, path: String, requestHeaders: [Header], requestBody: Data,
                    requestSize: Int? = nil, status: Int, responseHeaders: [Header] = [], responseBody: Data = Data(),
                    responseSize: Int? = nil, duration: TimeInterval = 0, replayed: Bool = false, refused: Bool = false) {
            self.id = id
            self.time = time
            self.method = method
            self.path = path
            self.requestHeaders = requestHeaders
            self.requestBody = requestBody
            self.requestSize = requestSize ?? requestBody.count
            self.status = status
            self.responseHeaders = responseHeaders
            self.responseBody = responseBody
            self.responseSize = responseSize ?? responseBody.count
            self.duration = duration
            self.replayed = replayed
            self.refused = refused
        }
    }

    public struct Header: Equatable, Codable, Sendable, Hashable {
        public var name: String
        public var value: String
        public init(_ name: String, _ value: String) { self.name = name; self.value = value }

        /// Secrets shown as dots: credentials, cookies and signatures.
        public var masked: String {
            let n = name.lowercased()
            if ["authorization", "proxy-authorization", "cookie", "set-cookie"].contains(n) { return "•••••••" }
            if n.contains("signature") || n.contains("token") || n.contains("secret") || n == "x-api-key" {
                // Keep a little of the start so two requests can be told apart.
                let keep = value.prefix { $0 != "," }.prefix(14)
                return keep.count < value.count ? keep + "…•••••••" : "•••••••"
            }
            return value
        }
    }

    /// How many are kept (the oldest go first).
    public static let capacity = 200
    /// How much of each body is kept.
    public static let bodyLimit = 256 * 1024

    private let lock = NSLock()
    private var items: [Exchange] = []
    private var nextID = 1
    private var _paused = false
    /// Called on any thread after each change.
    public var onChange: (() -> Void)?

    public init() {}

    /// Newest first.
    public var exchanges: [Exchange] { lock.lock(); defer { lock.unlock() }; return items }

    /// While paused, nothing new is recorded; requests still go through.
    public var paused: Bool {
        get { lock.lock(); defer { lock.unlock() }; return _paused }
        set { lock.lock(); _paused = newValue; lock.unlock(); onChange?() }
    }

    @discardableResult
    public func record(_ e: Exchange) -> Int? {
        lock.lock()
        if _paused { lock.unlock(); return nil }
        var e = e
        e.id = nextID
        nextID += 1
        items.insert(e, at: 0)
        if items.count > Self.capacity { items.removeLast(items.count - Self.capacity) }
        lock.unlock()
        onChange?()
        return e.id
    }

    public func clear() {
        lock.lock(); items = []; lock.unlock()
        onChange?()
    }

    /// The case-insensitive filter of the list: method, path or status.
    public static func filter<E: ShareRequestLine>(_ list: [E], _ text: String) -> [E] {
        let q = text.trimmingCharacters(in: .whitespaces).lowercased()
        if q.isEmpty { return list }
        return list.filter { e in
            e.path.lowercased().contains(q) || e.method.lowercased() == q || String(e.status) == q
                || (q.count == 3 && q.hasSuffix("xx") && String(e.status).first == q.first)
        }
    }

    /// One line per request, oldest first, for `tunnels requests`. Anyone
    /// who reaches the share writes the method and path, also without the
    /// password, so they are made safe to print.
    public static func listing(_ list: [Exchange], timeZone: TimeZone = .current) -> String {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        f.timeZone = timeZone
        return list.reversed().map { e in
            let status = e.status == 0 ? "---" : String(e.status)
            let note = e.refused ? "  (no or wrong password)" : e.replayed ? "  (sent again)" : ""
            return "\(f.string(from: e.time))  \(SafeText.line(e.method, limit: 12).padding(toLength: 7, withPad: " ", startingAt: 0)) \(status)  "
                + "\(String(Int((e.duration * 1000).rounded())).leftPadded(5)) ms  \(SafeText.line(e.path, limit: 300))\(note)"
        }.joined(separator: "\n")
    }

    // MARK: For a window that isn't in this process

    /// One line of the list: all but the headers and the bodies.
    public struct Row: Identifiable, Equatable, Codable, Sendable, ShareRequestLine {
        public var id: Int
        public var time: Date
        public var method: String
        public var path: String
        public var status: Int
        public var duration: TimeInterval
        public var replayed: Bool
        public var refused: Bool

        /// Whoever reaches the share writes the method and path, so they are
        /// made safe to show.
        public init(_ e: Exchange) {
            id = e.id
            time = e.time
            method = SafeText.line(e.method, limit: 12)
            path = SafeText.line(e.path, limit: 300)
            status = e.status
            duration = e.duration
            replayed = e.replayed
            refused = e.refused
        }
    }

    /// "inspect" on the control socket: the list, or one request in full.
    public struct View: Equatable, Codable, Sendable {
        public var recording: Bool
        /// The shared port on this computer.
        public var port: Int
        public var rows: [Row]
        public var exchange: Exchange?
    }

    public func view(port: Int, of id: Int? = nil) -> View {
        let list = exchanges
        return View(recording: !paused, port: port, rows: id == nil ? list.map(Row.init) : [], exchange: id.flatMap { i in list.first { $0.id == i } })
    }

    /// A body to read: JSON indented, other text as it is without its control
    /// characters, and binary as a note. Cut at `limit` characters.
    public static func readable(_ body: Data, size: Int, limit: Int = 20_000) -> String {
        var s: String
        if let o = try? JSONSerialization.jsonObject(with: body),
           let d = try? JSONSerialization.data(withJSONObject: o, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]) {
            s = String(decoding: d, as: UTF8.self)
        } else if let t = String(data: body, encoding: .utf8) {
            s = t.replacingOccurrences(of: "\r\n", with: "\n")
        } else {
            return "(\(size) bytes of binary data)"
        }
        let long = s.count > limit
        if long { s = String(s.prefix(limit)) }
        s = s.split(separator: "\n", omittingEmptySubsequences: false)
            .map { $0.split(separator: "\t", omittingEmptySubsequences: false).map { SafeText.line(String($0)) }.joined(separator: "\t") }
            .joined(separator: "\n")
        return s + (long || size > body.count ? "\n… \(size) bytes in all" : "")
    }

    /// Headers as a person types them, one per line.
    public static func headers(from text: String) -> [Header] {
        text.split(whereSeparator: \.isNewline).compactMap { line in
            guard let c = line.firstIndex(of: ":") else { return nil }
            let name = line[..<c].trimmingCharacters(in: .whitespaces)
            return name.isEmpty ? nil : Header(name, line[line.index(after: c)...].trimmingCharacters(in: .whitespaces))
        }
    }

    /// The status in words, so it is never told by its colour alone.
    public static func statusWords(_ s: Int) -> String {
        switch s {
        case 0: return "No answer"
        case 401: return "401 Password needed"
        case 429: return "429 Too many tries"
        case 200..<300: return "\(s) OK"
        case 300..<400: return "\(s) Redirect"
        case 400..<500: return "\(s) Client error"
        default: return "\(s) Server error"
        }
    }

    // MARK: Sending again

    /// A request as the inspector sends it again (Replay, Edit & resend).
    public struct Request: Equatable, Codable, Sendable {
        public var method: String
        public var path: String
        public var headers: [Header]
        public var body: Data
        public init(method: String, path: String, headers: [Header], body: Data) {
            self.method = method; self.path = path; self.headers = headers; self.body = body
        }
        public init(_ e: Exchange) { self.init(method: e.method, path: e.path, headers: e.requestHeaders, body: e.requestBody) }

        /// The head and body to send: one request, then the connection closes.
        public func wire(port: Int) -> Data {
            var head = HTTPHead(startLine: "\(method.uppercased()) \(path.isEmpty ? "/" : path) HTTP/1.1",
                                headers: headers.map { ($0.name, $0.value) })
            for h in ["content-length", "transfer-encoding", "connection", "expect", "keep-alive"] { head.remove(h) }
            if head.value("host") == nil { head.headers.insert(("Host", "localhost:\(port)"), at: 0) }
            if !body.isEmpty || ["POST", "PUT", "PATCH"].contains(method.uppercased()) {
                head.set("Content-Length", String(body.count))
            }
            head.set("Connection", "close")
            return head.bytes + body
        }

        /// What makes it no single request, in words: it would reach the port
        /// as something else than what is shown.
        public var problem: String? {
            func bad(_ s: String) -> Bool { s.unicodeScalars.contains { $0.value < 0x20 && $0 != "\t" || $0.value == 0x7F } }
            if method.isEmpty || !method.allSatisfy({ $0.isASCII && $0.isLetter }) { return "The method is a word such as GET or POST." }
            if bad(path) || path.contains(" ") { return "The path can't have spaces or line breaks. Write a space as %20." }
            if headers.contains(where: { bad($0.name) || bad($0.value) || $0.name.contains(" ") }) { return "Write each header as Name: value." }
            return nil
        }

        /// The same request as a curl command to the shared port.
        public func curl(port: Int) -> String {
            var parts = ["curl", "-i"]
            if method.uppercased() != "GET" { parts += ["-X", method.uppercased()] }
            parts.append(shellQuote("http://localhost:\(port)\(path.hasPrefix("/") ? path : "/" + path)"))
            for h in headers where !["host", "content-length", "connection", "transfer-encoding", "accept-encoding"].contains(h.name.lowercased()) {
                parts += ["-H", shellQuote("\(h.name): \(h.value)")]
            }
            if !body.isEmpty {
                parts += ["--data-binary", shellQuote(String(decoding: body, as: UTF8.self))]
            }
            return parts.joined(separator: " ")
        }
    }

    /// Sends `request` straight to the shared port on this computer and
    /// records the answer (marked as sent again). Runs on a background
    /// thread; `done` gets the new entry, or nil if the port didn't answer.
    public func send(_ request: Request, toPort port: Int, done: (@Sendable (Exchange?) -> Void)? = nil) {
        Thread { [weak self] in
            let start = Date()
            var result = Exchange(time: start, method: request.method.uppercased(), path: request.path,
                                  requestHeaders: request.headers, requestBody: request.body, status: 0, replayed: true)
            defer {
                result.duration = Date().timeIntervalSince(start)
                if let id = self?.record(result) { result.id = id }
                done?(result.status == 0 ? nil : result)
            }
            guard let fd = DemandRelay.connectLocal(port: port) ?? ShareGate.connectLoopback6(port: port) else { return }
            DemandRelay.noSigPipe(fd)
            defer { DemandRelay.closeFD(fd) }
            let r = SocketReader(fd)
            r.setTimeout(30)
            guard Wire.write(fd, request.wire(port: port)),
                  let headData = r.readHead(), let head = HTTPHead.parse(headData) else { return }
            let sink = Sink()
            let body = Wire.copyBody(head.responseFraming(method: request.method), from: r, to: sink.fd, keep: Self.bodyLimit)
            result.status = head.status
            result.responseHeaders = head.headers.map { Header($0.name, $0.value) }
            result.responseBody = body?.kept ?? Data()
            result.responseSize = body?.size ?? 0
        }.start()
    }

    /// Somewhere to copy a body to when only its start is kept.
    private final class Sink {
        let fd: Int32
        init() { fd = open("/dev/null", O_WRONLY) }
        deinit { DemandRelay.closeFD(fd) }
    }
}

/// What the inspector's filter looks at.
public protocol ShareRequestLine {
    var method: String { get }
    var path: String { get }
    var status: Int { get }
}

extension String {
    func leftPadded(_ n: Int) -> String { count >= n ? self : String(repeating: " ", count: n - count) + self }
}
