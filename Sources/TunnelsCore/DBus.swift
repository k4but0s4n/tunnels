import Foundation
#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif

// A small D-Bus client, enough for the Linux tray icon (StatusNotifierItem
// and its dbusmenu). Written here so the package keeps no dependencies:
// the wire format (little-endian only), EXTERNAL authentication on a Unix
// socket, method calls, replies, errors and signals.
// Spec: https://dbus.freedesktop.org/doc/dbus-specification.html

public indirect enum DBusValue: Equatable, Sendable {
    case byte(UInt8)
    case bool(Bool)
    case int32(Int32)
    case uint32(UInt32)
    case int64(Int64)
    case uint64(UInt64)
    case double(Double)
    case string(String)
    case objectPath(String)
    case signature(String)
    /// The element's signature, so an empty array still has a type.
    case array(String, [DBusValue])
    case structure([DBusValue])
    case dictEntry(DBusValue, DBusValue)
    case variant(DBusValue)

    public var signature: String {
        switch self {
        case .byte: return "y"
        case .bool: return "b"
        case .int32: return "i"
        case .uint32: return "u"
        case .int64: return "x"
        case .uint64: return "t"
        case .double: return "d"
        case .string: return "s"
        case .objectPath: return "o"
        case .signature: return "g"
        case .array(let e, _): return "a" + e
        case .structure(let f): return "(" + f.map(\.signature).joined() + ")"
        case .dictEntry(let k, let v): return "{" + k.signature + v.signature + "}"
        case .variant: return "v"
        }
    }

    /// a{sv} from pairs, the usual property map.
    public static func properties(_ pairs: [(String, DBusValue)]) -> DBusValue {
        .array("{sv}", pairs.map { .dictEntry(.string($0.0), .variant($0.1)) })
    }

    public static func strings(_ list: [String]) -> DBusValue { .array("s", list.map { .string($0) }) }

    public var string: String? {
        switch self {
        case .string(let s), .objectPath(let s), .signature(let s): return s
        case .variant(let v): return v.string
        default: return nil
        }
    }

    public var int: Int? {
        switch self {
        case .byte(let v): return Int(v)
        case .int32(let v): return Int(v)
        case .uint32(let v): return Int(v)
        case .int64(let v): return Int(v)
        case .uint64(let v): return Int(v)
        case .variant(let v): return v.int
        default: return nil
        }
    }

    /// The value of key `k` in an a{sv} (or any dict).
    public subscript(key: String) -> DBusValue? {
        guard case .array(_, let items) = self else { return nil }
        for case .dictEntry(let k, let v) in items where k.string == key {
            if case .variant(let inner) = v { return inner }
            return v
        }
        return nil
    }
}

enum DBusWire {
    static func alignment(_ c: UInt8) -> Int {
        switch c {
        case UInt8(ascii: "y"), UInt8(ascii: "g"), UInt8(ascii: "v"): return 1
        case UInt8(ascii: "x"), UInt8(ascii: "t"), UInt8(ascii: "d"), UInt8(ascii: "("), UInt8(ascii: "{"): return 8
        default: return 4
        }
    }

    /// The index just past the complete type that starts at `i`.
    static func endOfType(_ s: [UInt8], _ i: Int) throws -> Int {
        guard i < s.count else { throw DBusError.badMessage("signature ends early") }
        switch s[i] {
        case UInt8(ascii: "a"): return try endOfType(s, i + 1)
        case UInt8(ascii: "("), UInt8(ascii: "{"):
            let close: UInt8 = s[i] == UInt8(ascii: "(") ? UInt8(ascii: ")") : UInt8(ascii: "}")
            var j = i + 1
            while j < s.count && s[j] != close { j = try endOfType(s, j) }
            guard j < s.count else { throw DBusError.badMessage("unclosed signature") }
            return j + 1
        default: return i + 1
        }
    }

    static func splitTypes(_ sig: String) throws -> [String] {
        let s = Array(sig.utf8)
        var out: [String] = []
        var i = 0
        while i < s.count {
            let e = try endOfType(s, i)
            out.append(String(decoding: s[i..<e], as: UTF8.self))
            i = e
        }
        return out
    }
}

public enum DBusError: Error, Equatable, CustomStringConvertible {
    case noBus
    case connect(String)
    case auth(String)
    case badMessage(String)
    case timeout
    case closed
    case remote(name: String, message: String)

    public var description: String {
        switch self {
        case .noBus: return "No D-Bus session bus (DBUS_SESSION_BUS_ADDRESS is not set)."
        case .connect(let s): return "Could not reach the D-Bus session bus: \(s)"
        case .auth(let s): return "The D-Bus session bus refused the login: \(s)"
        case .badMessage(let s): return "A D-Bus message could not be read: \(s)"
        case .timeout: return "The D-Bus call got no answer."
        case .closed: return "The D-Bus connection closed."
        case .remote(let n, let m): return "\(n): \(m)"
        }
    }
}

struct DBusWriter {
    var bytes: [UInt8] = []

    mutating func pad(_ n: Int) { while bytes.count % n != 0 { bytes.append(0) } }

    mutating func u32(_ v: UInt32) { pad(4); withUnsafeBytes(of: v.littleEndian) { bytes.append(contentsOf: $0) } }

    mutating func write(_ v: DBusValue) {
        switch v {
        case .byte(let b): bytes.append(b)
        case .bool(let b): u32(b ? 1 : 0)
        case .int32(let x): u32(UInt32(bitPattern: x))
        case .uint32(let x): u32(x)
        case .int64(let x): pad(8); withUnsafeBytes(of: x.littleEndian) { bytes.append(contentsOf: $0) }
        case .uint64(let x): pad(8); withUnsafeBytes(of: x.littleEndian) { bytes.append(contentsOf: $0) }
        case .double(let d): pad(8); withUnsafeBytes(of: d.bitPattern.littleEndian) { bytes.append(contentsOf: $0) }
        case .string(let s), .objectPath(let s):
            let u = Array(s.utf8)
            u32(UInt32(u.count)); bytes.append(contentsOf: u); bytes.append(0)
        case .signature(let s):
            let u = Array(s.utf8)
            bytes.append(UInt8(u.count)); bytes.append(contentsOf: u); bytes.append(0)
        case .array(let elem, let items):
            u32(0)
            let lengthAt = bytes.count - 4
            pad(DBusWire.alignment(elem.utf8.first ?? 0))
            let start = bytes.count
            for i in items { write(i) }
            let len = UInt32(bytes.count - start).littleEndian
            withUnsafeBytes(of: len) { for (k, b) in $0.enumerated() { bytes[lengthAt + k] = b } }
        case .structure(let fields):
            pad(8); for f in fields { write(f) }
        case .dictEntry(let k, let val):
            pad(8); write(k); write(val)
        case .variant(let inner):
            write(.signature(inner.signature)); write(inner)
        }
    }
}

struct DBusReader {
    let bytes: [UInt8]
    var pos: Int

    init(_ bytes: [UInt8], at pos: Int = 0) { self.bytes = bytes; self.pos = pos }

    mutating func align(_ n: Int) throws {
        let p = (pos + n - 1) / n * n
        guard p <= bytes.count else { throw DBusError.badMessage("ends early") }
        pos = p
    }

    mutating func take(_ n: Int) throws -> ArraySlice<UInt8> {
        guard n >= 0, pos + n <= bytes.count else { throw DBusError.badMessage("ends early") }
        defer { pos += n }
        return bytes[pos..<pos + n]
    }

    mutating func u32() throws -> UInt32 {
        try align(4)
        let s = try take(4)
        return s.reversed().reduce(0) { $0 << 8 | UInt32($1) }
    }

    mutating func u64() throws -> UInt64 {
        try align(8)
        let s = try take(8)
        return s.reversed().reduce(0) { $0 << 8 | UInt64($1) }
    }

    mutating func read(_ sig: String) throws -> [DBusValue] {
        try DBusWire.splitTypes(sig).map { try readOne(Array($0.utf8)) }
    }

    mutating func readOne(_ t: [UInt8]) throws -> DBusValue {
        guard let c = t.first else { throw DBusError.badMessage("empty type") }
        switch c {
        case UInt8(ascii: "y"): return .byte(try take(1).first!)
        case UInt8(ascii: "b"): return .bool(try u32() != 0)
        case UInt8(ascii: "i"): return .int32(Int32(bitPattern: try u32()))
        case UInt8(ascii: "u"): return .uint32(try u32())
        case UInt8(ascii: "x"): return .int64(Int64(bitPattern: try u64()))
        case UInt8(ascii: "t"): return .uint64(try u64())
        case UInt8(ascii: "d"): return .double(Double(bitPattern: try u64()))
        case UInt8(ascii: "s"), UInt8(ascii: "o"):
            let n = Int(try u32())
            let s = String(decoding: try take(n), as: UTF8.self)
            _ = try take(1)
            return c == UInt8(ascii: "s") ? .string(s) : .objectPath(s)
        case UInt8(ascii: "g"):
            return .signature(try readSignature())
        case UInt8(ascii: "a"):
            let elem = Array(t.dropFirst())
            let n = Int(try u32())
            try align(DBusWire.alignment(elem.first ?? 0))
            let end = pos + n
            guard end <= bytes.count else { throw DBusError.badMessage("array past the end") }
            var items: [DBusValue] = []
            while pos < end { items.append(try readOne(elem)) }
            return .array(String(decoding: elem, as: UTF8.self), items)
        case UInt8(ascii: "("), UInt8(ascii: "{"):
            try align(8)
            var fields: [DBusValue] = []
            var i = 1
            while i < t.count - 1 {
                let e = try DBusWire.endOfType(t, i)
                fields.append(try readOne(Array(t[i..<e])))
                i = e
            }
            if c == UInt8(ascii: "{") {
                guard fields.count == 2 else { throw DBusError.badMessage("dict entry needs 2 fields") }
                return .dictEntry(fields[0], fields[1])
            }
            return .structure(fields)
        case UInt8(ascii: "v"):
            let s = Array(try readSignature().utf8)
            guard !s.isEmpty, try DBusWire.endOfType(s, 0) == s.count else { throw DBusError.badMessage("variant signature") }
            return .variant(try readOne(s))
        default:
            throw DBusError.badMessage("type \(Character(UnicodeScalar(c)))")
        }
    }

    mutating func readSignature() throws -> String {
        let n = Int(try take(1).first!)
        let s = String(decoding: try take(n), as: UTF8.self)
        _ = try take(1)
        return s
    }
}

public struct DBusMessage: Equatable, Sendable {
    public enum Kind: UInt8, Sendable { case call = 1, reply = 2, error = 3, signal = 4 }

    public var kind: Kind
    public var noReplyExpected = false
    public var serial: UInt32 = 0
    public var path: String?
    public var interface: String?
    public var member: String?
    public var errorName: String?
    public var replySerial: UInt32?
    public var destination: String?
    public var sender: String?
    public var body: [DBusValue] = []

    public init(kind: Kind, path: String? = nil, interface: String? = nil, member: String? = nil,
                destination: String? = nil, body: [DBusValue] = []) {
        self.kind = kind
        self.path = path
        self.interface = interface
        self.member = member
        self.destination = destination
        self.body = body
    }

    public static func call(_ destination: String?, _ path: String, _ interface: String, _ member: String,
                            _ body: [DBusValue] = []) -> DBusMessage {
        DBusMessage(kind: .call, path: path, interface: interface, member: member, destination: destination, body: body)
    }

    public static func signal(_ path: String, _ interface: String, _ member: String, _ body: [DBusValue] = []) -> DBusMessage {
        DBusMessage(kind: .signal, path: path, interface: interface, member: member, body: body)
    }

    public func reply(_ body: [DBusValue] = []) -> DBusMessage {
        var m = DBusMessage(kind: .reply, destination: sender, body: body)
        m.replySerial = serial
        return m
    }

    public func error(_ name: String, _ text: String) -> DBusMessage {
        var m = DBusMessage(kind: .error, destination: sender, body: [.string(text)])
        m.errorName = name
        m.replySerial = serial
        return m
    }

    public var signature: String { body.map(\.signature).joined() }

    public func encoded(serial: UInt32) -> [UInt8] {
        var bodyW = DBusWriter()
        for v in body { bodyW.write(v) }
        var fields: [DBusValue] = []
        func field(_ code: UInt8, _ v: DBusValue?) { if let v { fields.append(.structure([.byte(code), .variant(v)])) } }
        field(1, path.map(DBusValue.objectPath))
        field(2, interface.map(DBusValue.string))
        field(3, member.map(DBusValue.string))
        field(4, errorName.map(DBusValue.string))
        field(5, replySerial.map(DBusValue.uint32))
        field(6, destination.map(DBusValue.string))
        field(7, sender.map(DBusValue.string))
        if !body.isEmpty { field(8, .signature(signature)) }
        var w = DBusWriter()
        w.bytes = [UInt8(ascii: "l"), kind.rawValue, noReplyExpected ? 1 : 0, 1]
        w.u32(UInt32(bodyW.bytes.count))
        w.u32(serial)
        w.write(.array("(yv)", fields))
        w.pad(8)
        return w.bytes + bodyW.bytes
    }

    /// A whole message from the front of `buffer`, and how many bytes it
    /// took; nil when more bytes are needed.
    public static func decode(_ buffer: [UInt8]) throws -> (DBusMessage, Int)? {
        guard buffer.count >= 16 else { return nil }
        guard buffer[0] == UInt8(ascii: "l") else { throw DBusError.badMessage("big-endian messages are not supported") }
        var r = DBusReader(buffer, at: 4)
        let bodyLength = Int(try r.u32())
        let serial = try r.u32()
        let fieldsLength = Int(try r.u32())
        let headerEnd = (16 + fieldsLength + 7) / 8 * 8
        let total = headerEnd + bodyLength
        guard bodyLength < 1 << 27, fieldsLength < 1 << 26 else { throw DBusError.badMessage("too long") }
        guard buffer.count >= total else { return nil }
        let bytes = Array(buffer[0..<total])
        var h = DBusReader(bytes, at: 12)
        guard case .array(_, let fields) = try h.readOne(Array("a(yv)".utf8)) else { throw DBusError.badMessage("header") }
        guard let kind = Kind(rawValue: bytes[1]) else { throw DBusError.badMessage("message type \(bytes[1])") }
        var m = DBusMessage(kind: kind)
        m.noReplyExpected = bytes[2] & 1 != 0
        m.serial = serial
        var sig = ""
        for case .structure(let f) in fields {
            guard f.count == 2, case .byte(let code) = f[0], case .variant(let v) = f[1] else { continue }
            switch code {
            case 1: m.path = v.string
            case 2: m.interface = v.string
            case 3: m.member = v.string
            case 4: m.errorName = v.string
            case 5: m.replySerial = v.int.map { UInt32($0) }
            case 6: m.destination = v.string
            case 7: m.sender = v.string
            case 8: sig = v.string ?? ""
            default: break
            }
        }
        var b = DBusReader(Array(bytes[headerEnd...]))
        m.body = try b.read(sig)
        return (m, total)
    }
}

/// One connection to the session bus. Calls wait for their reply; method
/// calls from others go to `onCall`, on the connection's reading thread
/// (answer quickly, and never make a blocking D-Bus call from there).
public final class DBusConnection: @unchecked Sendable {
    public private(set) var uniqueName = ""
    /// Answers a method call: return the reply (or an error reply), or nil
    /// for "no such method".
    public var onCall: ((DBusMessage) -> DBusMessage?)?
    public var onSignal: ((DBusMessage) -> Void)?
    public var onClose: (() -> Void)?

    private let fd: Int32
    private let lock = NSLock()
    private var serial: UInt32 = 0
    private var waiting: [UInt32: (DispatchSemaphore, DBusMessage?)] = [:]
    private var closed = false

    /// The session bus from DBUS_SESSION_BUS_ADDRESS (or $XDG_RUNTIME_DIR/bus).
    public static func session() throws -> DBusConnection {
        let env = ProcessInfo.processInfo.environment
        if let a = env["DBUS_SESSION_BUS_ADDRESS"], !a.isEmpty { return try DBusConnection(address: a) }
        if let r = env["XDG_RUNTIME_DIR"], FileManager.default.fileExists(atPath: r + "/bus") {
            return try DBusConnection(address: "unix:path=" + r + "/bus")
        }
        throw DBusError.noBus
    }

    /// `unix:path=/run/user/1000/bus` or `unix:abstract=/tmp/dbus-x`; the
    /// first unix address of a `;` list is used.
    public init(address: String) throws {
        var path: String?
        var abstract = false
        for one in address.split(separator: ";") where one.hasPrefix("unix:") {
            for kv in one.dropFirst(5).split(separator: ",") {
                let p = kv.split(separator: "=", maxSplits: 1).map(String.init)
                guard p.count == 2 else { continue }
                if p[0] == "path" { path = Self.unescape(p[1]) }
                if p[0] == "abstract" { path = Self.unescape(p[1]); abstract = true }
            }
            if path != nil { break }
        }
        guard let path else { throw DBusError.connect("no unix address in \(address)") }
        fd = socket(AF_UNIX, Sock.stream, 0)
        guard fd >= 0 else { throw DBusError.connect(String(cString: strerror(errno))) }
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        let cap = MemoryLayout.size(ofValue: addr.sun_path)
        let offset = abstract ? 1 : 0
        guard bytes.count + offset < cap else { close(fd); throw DBusError.connect("address too long") }
        withUnsafeMutableBytes(of: &addr.sun_path) { raw in
            raw[0] = 0
            for (i, b) in bytes.enumerated() { raw[i + offset] = b }
            if !abstract { raw[bytes.count] = 0 }
        }
        let len = socklen_t(MemoryLayout<sockaddr_un>.offset(of: \sockaddr_un.sun_path)! + bytes.count + offset + (abstract ? 0 : 1))
        let rc = withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, len) } }
        guard rc == 0 else { let e = String(cString: strerror(errno)); close(fd); throw DBusError.connect(e) }
        do {
            try authenticate()
        } catch {
            close(fd)
            throw error
        }
        let t = Thread { [weak self] in self?.readLoop() }
        t.name = "dbus"
        t.start()
        let hello = try call(.call("org.freedesktop.DBus", "/org/freedesktop/DBus", "org.freedesktop.DBus", "Hello"))
        uniqueName = hello.body.first?.string ?? ""
    }

    deinit { shutdown(); close(fd) }

    public func shutdown() {
        lock.lock()
        let wasOpen = !closed
        closed = true
        let pending = waiting
        waiting = [:]
        lock.unlock()
        guard wasOpen else { return }
        Glibc_shutdown(fd)
        for (_, w) in pending { w.0.signal() }
    }

    private static func unescape(_ s: String) -> String {
        s.removingPercentEncoding ?? s
    }

    private func authenticate() throws {
        let uid = String(getuid())
        let hex = uid.utf8.map { String(format: "%02x", $0) }.joined()
        try writeRaw([0] + Array("AUTH EXTERNAL \(hex)\r\n".utf8))
        let line = try readAuthLine()
        guard line.hasPrefix("OK ") else { throw DBusError.auth(line) }
        try writeRaw(Array("BEGIN\r\n".utf8))
    }

    private func readAuthLine() throws -> String {
        var out: [UInt8] = []
        var b: UInt8 = 0
        while out.count < 512 {
            let n = read(fd, &b, 1)
            guard n == 1 else { throw DBusError.auth("no answer") }
            if b == 0x0A { break }
            if b != 0x0D { out.append(b) }
        }
        return String(decoding: out, as: UTF8.self)
    }

    private func writeRaw(_ bytes: [UInt8]) throws {
        var off = 0
        while off < bytes.count {
            let n = bytes[off...].withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
            if n < 0 && errno == EINTR { continue }
            guard n > 0 else { throw DBusError.closed }
            off += n
        }
    }

    /// Sends without waiting; returns the serial.
    @discardableResult
    public func send(_ m: DBusMessage) throws -> UInt32 {
        lock.lock(); defer { lock.unlock() }
        guard !closed else { throw DBusError.closed }
        serial &+= 1
        if serial == 0 { serial = 1 }
        try writeRaw(m.encoded(serial: serial))
        return serial
    }

    /// Sends a call and waits for its reply. An error reply throws.
    public func call(_ m: DBusMessage, timeout: TimeInterval = 5) throws -> DBusMessage {
        let sem = DispatchSemaphore(value: 0)
        lock.lock()
        guard !closed else { lock.unlock(); throw DBusError.closed }
        serial &+= 1
        if serial == 0 { serial = 1 }
        let s = serial
        waiting[s] = (sem, nil)
        do { try writeRaw(m.encoded(serial: s)) } catch { waiting[s] = nil; lock.unlock(); throw error }
        lock.unlock()
        let timedOut = sem.wait(timeout: .now() + timeout) == .timedOut
        lock.lock()
        let got = waiting.removeValue(forKey: s)?.1
        let isClosed = closed
        lock.unlock()
        guard let r = got else { throw timedOut ? DBusError.timeout : (isClosed ? DBusError.closed : DBusError.timeout) }
        if r.kind == .error {
            throw DBusError.remote(name: r.errorName ?? "error", message: r.body.first?.string ?? "")
        }
        return r
    }

    private func readLoop() {
        var buffer: [UInt8] = []
        var chunk = [UInt8](repeating: 0, count: 65536)
        while true {
            let n = read(fd, &chunk, chunk.count)
            if n < 0 && errno == EINTR { continue }
            if n <= 0 { break }
            buffer.append(contentsOf: chunk[0..<n])
            do {
                while let (m, used) = try DBusMessage.decode(buffer) {
                    buffer.removeFirst(used)
                    handle(m)
                }
            } catch {
                break
            }
        }
        shutdown()
        onClose?()
    }

    private func handle(_ m: DBusMessage) {
        switch m.kind {
        case .reply, .error:
            guard let rs = m.replySerial else { return }
            lock.lock()
            if let w = waiting[rs] { waiting[rs] = (w.0, m); w.0.signal() }
            lock.unlock()
        case .signal:
            onSignal?(m)
        case .call:
            var answer: DBusMessage
            if m.interface == "org.freedesktop.DBus.Peer" && m.member == "Ping" {
                answer = m.reply()
            } else if let r = onCall?(m) {
                answer = r
            } else {
                answer = m.error("org.freedesktop.DBus.Error.UnknownMethod",
                                 "No method \(m.interface ?? "").\(m.member ?? "") on \(m.path ?? "")")
            }
            guard !m.noReplyExpected else { return }
            answer.destination = m.sender
            _ = try? send(answer)
        }
    }

    // MARK: Bus helpers

    /// Asks for a well-known name; true when this connection got it.
    public func requestName(_ name: String) throws -> Bool {
        let r = try call(.call("org.freedesktop.DBus", "/org/freedesktop/DBus", "org.freedesktop.DBus", "RequestName",
                               [.string(name), .uint32(4)]))  // 4: don't queue
        return r.body.first?.int == 1
    }

    public func addMatch(_ rule: String) throws {
        _ = try call(.call("org.freedesktop.DBus", "/org/freedesktop/DBus", "org.freedesktop.DBus", "AddMatch", [.string(rule)]))
    }

    public func nameHasOwner(_ name: String) -> Bool {
        let r = try? call(.call("org.freedesktop.DBus", "/org/freedesktop/DBus", "org.freedesktop.DBus", "NameHasOwner", [.string(name)]))
        if case .bool(let b)? = r?.body.first { return b }
        return false
    }
}

private func Glibc_shutdown(_ fd: Int32) {
    #if os(Linux)
    _ = Glibc.shutdown(fd, Int32(SHUT_RDWR))
    #else
    _ = Darwin.shutdown(fd, SHUT_RDWR)
    #endif
}
