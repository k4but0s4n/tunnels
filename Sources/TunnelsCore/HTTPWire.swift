import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// The parts of HTTP/1.1 the share gate needs to pass requests on one by
/// one: reading a head, knowing where a body ends, and copying it while
/// keeping the start of it for the inspector. No dependencies.
public struct HTTPHead: Equatable, Sendable {
    /// "POST /hook HTTP/1.1" or "HTTP/1.1 200 OK"
    public var startLine: String
    public var headers: [(name: String, value: String)]

    public static func == (a: HTTPHead, b: HTTPHead) -> Bool {
        a.startLine == b.startLine && a.headers.map { "\($0.name):\($0.value)" } == b.headers.map { "\($0.name):\($0.value)" }
    }

    public init(startLine: String, headers: [(name: String, value: String)]) {
        self.startLine = startLine
        self.headers = headers
    }

    /// Parses the bytes before the blank line. nil if it isn't HTTP/1.x.
    public static func parse(_ data: Data) -> HTTPHead? {
        let text = String(decoding: data, as: UTF8.self)
        var lines = text.components(separatedBy: "\r\n")
        guard !lines.isEmpty else { return nil }
        let start = lines.removeFirst()
        let parts = start.split(separator: " ", maxSplits: 2)
        guard parts.count >= 2,
              parts[0].hasPrefix("HTTP/1.") || parts.last!.hasPrefix("HTTP/1.") else { return nil }
        var headers: [(String, String)] = []
        for l in lines where !l.isEmpty {
            guard let c = l.firstIndex(of: ":") else { return nil }
            headers.append((String(l[..<c]).trimmingCharacters(in: .whitespaces),
                            String(l[l.index(after: c)...]).trimmingCharacters(in: .whitespaces)))
        }
        return HTTPHead(startLine: start, headers: headers)
    }

    public var isRequest: Bool { !startLine.hasPrefix("HTTP/") }
    public var method: String { isRequest ? String(startLine.split(separator: " ").first ?? "") : "" }
    public var target: String {
        let p = startLine.split(separator: " ")
        return isRequest && p.count >= 2 ? String(p[1]) : ""
    }
    public var status: Int {
        let p = startLine.split(separator: " ")
        return !isRequest && p.count >= 2 ? Int(p[1]) ?? 0 : 0
    }

    public func value(_ name: String) -> String? {
        headers.first { $0.name.lowercased() == name.lowercased() }?.value
    }

    public func values(_ name: String) -> [String] {
        headers.filter { $0.name.lowercased() == name.lowercased() }.map(\.value)
    }

    public mutating func remove(_ name: String) {
        headers.removeAll { $0.name.lowercased() == name.lowercased() }
    }

    public mutating func set(_ name: String, _ value: String) {
        remove(name)
        headers.append((name, value))
    }

    /// Whether `Connection` lists `token` (any case).
    public func connectionHas(_ token: String) -> Bool {
        (value("connection") ?? "").lowercased().split(separator: ",")
            .contains { $0.trimmingCharacters(in: .whitespaces) == token }
    }

    public var bytes: Data {
        var s = startLine + "\r\n"
        for h in headers { s += "\(h.name): \(h.value)\r\n" }
        return Data((s + "\r\n").utf8)
    }

    /// How the body that follows this head ends.
    public enum Framing: Equatable { case none, length(Int), chunked, untilClose }

    /// Whether two programs could read this request's length differently (two
    /// lengths, a length and chunks, a stray line break): the port behind the
    /// gate could then see a second request that the gate never checked.
    public var hasAmbiguousLength: Bool {
        let lengths = values("content-length"), encodings = values("transfer-encoding")
        if !encodings.isEmpty {
            let codings = encodings.joined(separator: ",").lowercased().split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
            if !lengths.isEmpty || codings.last != "chunked" || codings.filter({ $0 == "chunked" }).count != 1 { return true }
        }
        if Set(lengths).count > 1 { return true }
        if let l = lengths.first, l.isEmpty || !l.utf8.allSatisfy({ (48...57).contains($0) }) || Int(l) == nil { return true }
        let stray: (String) -> Bool = { $0.unicodeScalars.contains { $0 == "\r" || $0 == "\n" || $0 == "\0" } }
        return stray(startLine) || headers.contains { stray($0.name) || stray($0.value) }
    }

    public var requestFraming: Framing? {
        if (value("transfer-encoding") ?? "").lowercased().contains("chunked") { return .chunked }
        if let l = value("content-length") {
            guard let n = Int(l), n >= 0 else { return nil }
            // Framing.none, not Optional.none: an empty body is still HTTP.
            return n == 0 ? Framing.none : .length(n)
        }
        return Framing.none
    }

    /// For a response to `method`.
    public func responseFraming(method: String) -> Framing {
        let s = status
        if method.uppercased() == "HEAD" || (100..<200).contains(s) || s == 204 || s == 304 { return .none }
        if (value("transfer-encoding") ?? "").lowercased().contains("chunked") { return .chunked }
        if let l = value("content-length"), let n = Int(l), n >= 0 { return n == 0 ? .none : .length(n) }
        return .untilClose
    }
}

/// Reads from a socket with a buffer, so bytes after a head stay for the
/// body.
final class SocketReader {
    let fd: Int32
    private(set) var buffer = Data()
    private(set) var eof = false

    init(_ fd: Int32) { self.fd = fd }

    /// Waits at most `timeout` seconds for each read (0: no limit).
    func setTimeout(_ timeout: TimeInterval) {
        var tv = timeval(tv_sec: Int(timeout), tv_usec: suseconds_t((timeout - timeout.rounded(.down)) * 1_000_000))
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
    }

    @discardableResult
    private func fill() -> Bool {
        var buf = [UInt8](repeating: 0, count: 32 * 1024)
        while true {
            let n = read(fd, &buf, buf.count)
            if n < 0 && errno == EINTR { continue }
            if n <= 0 { eof = true; return false }
            buffer.append(contentsOf: buf[0..<n])
            return true
        }
    }

    /// The bytes up to a blank line, without it. nil on EOF, timeout, or a
    /// head over `limit`. With `within`, the whole head must arrive in that
    /// many seconds.
    func readHead(limit: Int = 32 * 1024, within: TimeInterval? = nil) -> Data? {
        let end = Data("\r\n\r\n".utf8)
        let deadline = within.map { ProcessInfo.processInfo.systemUptime + $0 }
        while true {
            if let r = buffer.range(of: end) {
                let head = Data(buffer[buffer.startIndex..<r.lowerBound])
                buffer = Data(buffer[r.upperBound...])
                return head
            }
            if buffer.count > limit { return nil }
            if let deadline {
                let left = deadline - ProcessInfo.processInfo.systemUptime
                if left <= 0 { return nil }
                setTimeout(max(left, 0.001))
            }
            if !fill() { return nil }
        }
    }

    func readLine() -> Data? {
        let crlf = Data("\r\n".utf8)
        while true {
            if let r = buffer.range(of: crlf) {
                let line = Data(buffer[buffer.startIndex..<r.lowerBound])
                buffer = Data(buffer[r.upperBound...])
                return line
            }
            if buffer.count > 16 * 1024 || !fill() { return nil }
        }
    }

    /// Up to `max` bytes (at least one), or nil at EOF.
    func readSome(max: Int) -> Data? {
        if buffer.isEmpty && !fill() { return nil }
        let n = min(max, buffer.count)
        let out = Data(buffer.prefix(n))
        buffer = Data(buffer.dropFirst(n))
        return out
    }

    /// Takes what is buffered (for a raw pass-through after an upgrade).
    func takeBuffer() -> Data {
        let b = buffer
        buffer = Data()
        return b
    }
}

private func plainWrite(_ fd: Int32, _ p: UnsafeRawPointer, _ n: Int) -> Int {
    #if canImport(Glibc)
    return Glibc.write(fd, p, n)
    #else
    return Darwin.write(fd, p, n)
    #endif
}

enum Wire {
    @discardableResult
    static func write(_ fd: Int32, _ d: Data) -> Bool {
        if d.isEmpty { return true }
        let bytes = [UInt8](d)
        var off = 0
        while off < bytes.count {
            var w = bytes.withUnsafeBytes { send(fd, $0.baseAddress! + off, bytes.count - off, DemandRelay.sendFlags) }
            if w < 0 && errno == ENOTSOCK {
                // A plain file (the inspector's sink).
                w = bytes.withUnsafeBytes { plainWrite(fd, $0.baseAddress! + off, bytes.count - off) }
            }
            if w < 0 && errno == EINTR { continue }
            if w <= 0 { return false }
            off += w
        }
        return true
    }

    /// Copies a body from `r` to `out`, keeping its first `keep` bytes
    /// (chunked bodies are kept decoded). Returns nil if either side broke
    /// off before the end, which for `untilClose` is the end.
    static func copyBody(_ framing: HTTPHead.Framing, from r: SocketReader, to out: Int32, keep: Int) -> (kept: Data, size: Int)? {
        var kept = Data()
        var size = 0
        func note(_ d: Data) {
            size += d.count
            if kept.count < keep { kept.append(d.prefix(keep - kept.count)) }
        }
        switch framing {
        case .none:
            return (kept, 0)
        case .length(let n):
            var left = n
            while left > 0 {
                guard let d = r.readSome(max: min(left, 64 * 1024)) else { return nil }
                guard write(out, d) else { return nil }
                note(d)
                left -= d.count
            }
            return (kept, size)
        case .untilClose:
            while let d = r.readSome(max: 64 * 1024) {
                guard write(out, d) else { return nil }
                note(d)
            }
            return (kept, size)
        case .chunked:
            while true {
                guard let line = r.readLine() else { return nil }
                guard write(out, line + Data("\r\n".utf8)) else { return nil }
                let hex = String(decoding: line, as: UTF8.self).split(separator: ";").first.map(String.init)?
                    .trimmingCharacters(in: .whitespaces) ?? ""
                guard let n = Int(hex, radix: 16), n >= 0 else { return nil }
                if n == 0 {
                    // Trailers, then the blank line.
                    while true {
                        guard let t = r.readLine() else { return nil }
                        guard write(out, t + Data("\r\n".utf8)) else { return nil }
                        if t.isEmpty { return (kept, size) }
                    }
                }
                var left = n
                while left > 0 {
                    guard let d = r.readSome(max: min(left, 64 * 1024)) else { return nil }
                    guard write(out, d) else { return nil }
                    note(d)
                    left -= d.count
                }
                guard let end = r.readLine(), end.isEmpty else { return nil }
                guard write(out, Data("\r\n".utf8)) else { return nil }
            }
        }
    }
}
