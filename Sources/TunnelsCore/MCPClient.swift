import Foundation

/// Asks a server that speaks the Model Context Protocol, such as the one that
/// Check Point has for its SASE. Only what Tunnels needs of it: to start, to
/// see which tools there are, and to call one.

/// Carries one message there, and its answer back.
public protocol MCPWire: AnyObject {
    /// Nil for a message that gets no answer. `id` is that of the request.
    func send(_ message: Data, id: Int?, timeout: TimeInterval) throws -> Data?
    func end()
}

public final class MCPClient {
    public enum Problem: Error, Equatable {
        /// It could not be started or reached.
        case noStart
        /// It ended, or closed the connection, before it answered.
        case gone
        case slow
        /// What it says is not this protocol, or is too much.
        case strange
        /// The server at a web address answered with this status.
        case status(Int)
        /// The tool itself says that it failed: its own words.
        case tool(String)
    }

    /// The versions whose answers are read the same way here.
    static let protocolVersion = "2025-06-18"
    /// No list of a tenant comes near this.
    public static let mostBytes = 16 << 20

    private let wire: MCPWire
    private var last = 0
    public private(set) var tools: Set<String> = []

    /// Starts it and learns its tools.
    public init(_ wire: MCPWire, version: String, timeout: TimeInterval = 30) throws {
        self.wire = wire
        do {
            _ = try ask("initialize", ["protocolVersion": Self.protocolVersion, "capabilities": [String: Any](), "clientInfo": ["name": "Tunnels", "version": version]], timeout)
            _ = try wire.send(Self.message("notifications/initialized", nil, id: nil), id: nil, timeout: timeout)
            var next: String?
            let end = Date().addingTimeInterval(timeout)
            // A list that never ends is not followed for ever.
            for _ in 0..<20 {
                let r = try ask("tools/list", next.map { ["cursor": $0] } ?? [:], min(timeout, end.timeIntervalSinceNow))
                guard let l = r["tools"] as? [[String: Any]] else { throw Problem.strange }
                tools.formUnion(l.compactMap { $0["name"] as? String })
                next = r["nextCursor"] as? String
                if next == nil { break }
            }
        } catch {
            wire.end()
            throw error
        }
    }

    deinit { wire.end() }

    /// What the tool says, as text.
    public func call(_ tool: String, _ arguments: [String: String] = [:], timeout: TimeInterval = 60) throws -> Data {
        let r = try ask("tools/call", ["name": tool, "arguments": arguments], timeout)
        let text = (r["content"] as? [[String: Any]] ?? []).compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }.joined()
        if r["isError"] as? Bool == true { throw Problem.tool(text) }
        return Data(text.utf8)
    }

    private func ask(_ method: String, _ params: [String: Any], _ timeout: TimeInterval) throws -> [String: Any] {
        guard timeout > 0 else { throw Problem.slow }
        last += 1
        guard let d = try wire.send(Self.message(method, params, id: last), id: last, timeout: timeout) else { throw Problem.strange }
        return try Self.result(d)
    }

    static func message(_ method: String, _ params: [String: Any]?, id: Int?) -> Data {
        var m: [String: Any] = ["jsonrpc": "2.0", "method": method]
        if let params { m["params"] = params }
        if let id { m["id"] = id }
        // No line break in it: that is where a message ends.
        return (try? JSONSerialization.data(withJSONObject: m, options: [.sortedKeys])) ?? Data()
    }

    static func result(_ d: Data) throws -> [String: Any] {
        guard let m = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { throw Problem.strange }
        if let e = m["error"] as? [String: Any] { throw Problem.tool(e["message"] as? String ?? "") }
        guard let r = m["result"] as? [String: Any] else { throw Problem.strange }
        return r
    }

    /// The answer to `id`, and not a request or a note of the server's own.
    public static func isAnswer(_ d: Data, to id: Int) -> Bool {
        guard let m = try? JSONSerialization.jsonObject(with: d) as? [String: Any], m["method"] == nil else { return false }
        return (m["id"] as? NSNumber)?.intValue == id
    }

    /// The answer in what a web address sent: JSON, or a stream of events.
    public static func answer(in body: Data, to id: Int) -> Data? {
        if isAnswer(body, to: id) { return body }
        let text = String(decoding: body, as: UTF8.self).replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        for event in text.components(separatedBy: "\n\n") {
            let lines = event.split(separator: "\n").filter { $0.hasPrefix("data:") }.map { l -> Substring in
                let v = l.dropFirst(5)
                return v.hasPrefix(" ") ? v.dropFirst() : v
            }
            let d = Data(lines.joined(separator: "\n").utf8)
            if isAnswer(d, to: id) { return d }
        }
        return nil
    }
}

/// A server that runs here as a program and is talked to over its input and
/// output. What it writes on stderr is thrown away: Check Point's writes
/// whole answers there.
public final class MCPProgram: MCPWire {
    private var child: PipedChild?
    private let lock = NSCondition()
    private var answers: [Data] = []
    /// The bytes in them.
    private var waiting = 0
    private var over: MCPClient.Problem?

    public init(_ path: String, _ arguments: [String], environment: [String: String]) throws {
        do {
            child = try PipedChild.start(path, arguments: arguments, environment: environment, maxLine: MCPClient.mostBytes, group: true, onLine: { [weak self] d in
                guard let self else { return }
                if let d {
                    self.got {
                        self.answers.append(d)
                        self.waiting += d.count
                        // Nobody asked for so much.
                        if self.waiting > MCPClient.mostBytes { (self.answers, self.waiting, self.over) = ([], 0, .strange) }
                    }
                } else { self.got { self.over = .strange } }
            }, onExit: { [weak self] in
                guard let self else { return }
                self.got { self.over = self.over ?? .gone }
            })
        } catch { throw MCPClient.Problem.noStart }
    }

    private func got(_ change: () -> Void) {
        lock.lock()
        change()
        lock.broadcast()
        lock.unlock()
    }

    public func send(_ message: Data, id: Int?, timeout: TimeInterval) throws -> Data? {
        guard let child, child.send(message + Data([0x0A])) else { throw MCPClient.Problem.gone }
        guard let id else { return nil }
        let until = Date().addingTimeInterval(timeout)
        lock.lock()
        defer { lock.unlock() }
        while true {
            while !answers.isEmpty {
                let d = answers.removeFirst()
                waiting -= d.count
                if MCPClient.isAnswer(d, to: id) { return d }
            }
            if let over { throw over }
            if !lock.wait(until: until) { throw MCPClient.Problem.slow }
        }
    }

    public func end() {
        // It ends by itself when its input closes; one that doesn't is made to,
        // with what it started: npx runs the server as another program.
        guard let c = child else { return }
        child = nil
        c.closeInput()
        DispatchQueue.global().asyncAfter(deadline: .now() + 2) { c.kill() }
    }
}
