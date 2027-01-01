import Foundation

// One command on several servers, one after another. The rules:
//
// - before it runs you see the command, the servers and how many logins it
//   takes; a server whose connection closed meanwhile isn't logged in to
//   without asking;
// - a command that could change something runs on the first server only, and
//   goes on when you say so; Tunnels decides that from the command, and says
//   "Only reads" just for commands it knows;
// - when a server fails, it stops there and asks. Nothing is tried again by
//   itself;
// - what a server answers is only text: shown on one line or as plain lines,
//   never run, never kept in a file.

public enum RunRisk: Equatable, Sendable {
    /// One of the commands Tunnels knows to only look.
    case onlyReads
    case couldChange

    public init(_ command: String) {
        // With sudo even a look is done as root: then the first server first.
        let root = command.split { !$0.isLetter && !$0.isNumber }.contains { ["sudo", "doas", "su"].contains($0) }
        self = Self.isVersion(command) || !root && AICommand(command)?.risk == .looks ? .onlyReads : .couldChange
    }

    private static let tools: Set<String> = ["openssl", "ssh", "nginx", "apache2", "httpd", "node", "npm", "python", "python3", "ruby", "php", "java", "go", "rustc", "cargo", "git", "docker", "podman", "psql", "postgres",
                                             "mysql", "mariadb", "redis-server", "redis-cli", "bash", "zsh", "sudo", "curl", "gcc", "make", "tmux", "zellij", "vim", "perl", "terraform", "kubectl", "helm", "caddy", "haproxy", "systemctl", "rsync"]

    /// "openssl version", "nginx -v": the tool and one word that only prints.
    private static func isVersion(_ c: String) -> Bool {
        let w = c.trimmingCharacters(in: .whitespaces).split(separator: " ").map(String.init)
        guard w.count == 2, tools.contains(w[0]) else { return false }
        if w[1] == "--version" { return true }
        // "-v" and "version" mean something else to some.
        switch w[0] {
        case "openssl", "go", "docker", "podman", "helm", "terraform", "caddy": return w[1] == "version"
        case "ssh", "tmux", "python", "python3", "sudo", "psql", "postgres", "curl": return w[1] == "-V"
        case "nginx", "apache2", "httpd", "node", "npm", "ruby", "php", "haproxy", "redis-server", "redis-cli": return w[1] == "-v"
        default: return false
        }
    }
}

/// What one server answered.
public struct RunAnswer: Equatable, Sendable {
    /// What the command printed, made safe to show. Nil when it never ran, or
    /// nobody can say.
    public var text: String?
    public var code: Int32
    public var took: TimeInterval
    /// Why there is no answer, in words.
    public var problem: String?
    /// There was more than is kept.
    public var cut: Bool

    public init(text: String?, code: Int32 = 0, took: TimeInterval = 0, problem: String? = nil, cut: Bool = false) {
        self.text = text
        self.code = code
        self.took = took
        self.problem = problem
        self.cut = cut
    }

    /// For the table: its first line with something on it.
    public var line: String {
        if let problem { return problem }
        let l = (text ?? "").split(separator: "\n").first { !$0.trimmingCharacters(in: .whitespaces).isEmpty }.map(String.init)
        guard let l else { return code == 0 ? "Done, and printed nothing" : "Ended with code \(code), and printed nothing" }
        return l
    }

    static let mostLines = 500

    /// Plain lines out of what came from the server.
    static func clean(_ data: Data, cut: Bool) -> (text: String, cut: Bool) {
        let s = PortSniffer.stripEscapes(String(decoding: data, as: UTF8.self)).replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\t", with: "    ")
        let all = s.split(separator: "\n", omittingEmptySubsequences: false)
        var out = all.prefix(mostLines).map { SafeText.line(String($0.split(separator: "\r").last ?? ""), limit: 1000) }
        while out.last?.trimmingCharacters(in: .whitespaces).isEmpty == true { out.removeLast() }
        return (out.joined(separator: "\n"), cut || all.count > mostLines)
    }
}

/// A command and its servers, and how far it is. It only decides; the app
/// runs what `next` says.
public struct RunList: Equatable, Sendable {
    public static let most = 50

    public enum State: Equatable, Sendable {
        case waiting, running
        case answered(RunAnswer)
        /// It didn't get an answer, or a changing command failed.
        case failed(RunAnswer)
    }

    public enum Pause: Equatable, Sendable {
        /// It ran on the first server: look, then go on.
        case first
        case failed(Int)
        case stopped
    }

    public let command: String
    public let risk: RunRisk
    public private(set) var states: [State]
    public private(set) var pause: Pause?
    public private(set) var started = false
    private var goneOn = false

    /// Nil without a command or servers.
    public init?(command: String, count: Int, risk: RunRisk? = nil) {
        let c = command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.problem(c) == nil, (1...Self.most).contains(count) else { return nil }
        self.command = c
        self.risk = risk ?? RunRisk(c)
        states = Array(repeating: .waiting, count: count)
    }

    public static func problem(_ command: String) -> String? {
        let c = command.trimmingCharacters(in: .whitespacesAndNewlines)
        if c.isEmpty { return "Type a command first." }
        if c.count > 4000 { return "That command is too long." }
        if c.split(whereSeparator: \.isNewline).contains(where: { SafeText.hasInvisible($0.replacingOccurrences(of: "\t", with: " ")) }) { return "That command has a hidden character in it." }
        return nil
    }

    public var isRunning: Bool { states.contains(.running) }
    public var isDone: Bool { started && !isRunning && !states.contains(.waiting) }

    /// The server to run it on now, which then counts as running. Nil while
    /// one runs, while it waits for the person, or at the end.
    public mutating func next() -> Int? {
        guard pause == nil, !isRunning, let i = states.firstIndex(of: .waiting) else { return nil }
        started = true
        states[i] = .running
        return i
    }

    public mutating func got(_ a: RunAnswer, from i: Int) {
        guard states.indices.contains(i), states[i] == .running else { return }
        // Something that only looks may well say no with its code, as grep does.
        let bad = a.problem != nil || (a.code != 0 && risk == .couldChange)
        states[i] = bad ? .failed(a) : .answered(a)
        guard states.contains(.waiting), pause == nil else { return }
        if bad { pause = .failed(i) } else if risk == .couldChange, !goneOn { pause = .first }
    }

    /// "Go on with the rest"
    public mutating func goOn() {
        guard !isRunning else { return }
        if pause == .first { goneOn = true }
        pause = nil
    }

    public mutating func stop() { if !isDone { pause = .stopped } }

    /// "Try again", for one that failed. Only when the person asks.
    public mutating func again(_ i: Int) -> Bool {
        guard !isRunning, states.indices.contains(i), case .failed = states[i] else { return false }
        states[i] = .running
        return true
    }

    // MARK: Comparing

    public struct Compared: Equatable, Sendable {
        /// The servers with another answer than most.
        public var different: [Int] = []
        public var same: [Int] = []
        public var failed: [Int] = []
        public var usual: String?
    }

    /// Which servers answered something else than most did. Nobody is the
    /// odd one when all of them differ, as with `uptime`.
    public var compared: Compared {
        var c = Compared(), by: [String: [Int]] = [:]
        for (i, s) in states.enumerated() {
            switch s {
            case .answered(let a): by["\(a.code)\n" + (a.text ?? "").split(separator: "\n").map { $0.split(separator: " ").joined(separator: " ") }.joined(separator: "\n"), default: []].append(i)
            case .failed: c.failed.append(i)
            default: break
            }
        }
        let sizes = by.values.map(\.count).sorted(by: >)
        guard let top = sizes.first, top > 1, sizes.count == 1 || sizes[1] < top, let most = by.first(where: { $0.value.count == top }) else {
            // One answer, or no two alike.
            c.same = by.count == 1 ? by.values.flatMap { $0 } : []
            return c
        }
        c.same = most.value
        c.different = by.filter { $0.key != most.key }.values.flatMap { $0 }.sorted()
        if case .answered(let a) = states[most.value[0]] { c.usual = a.line }
        return c
    }

    /// The table's order: the different ones, the others, those without an
    /// answer, and those still to come.
    public var order: [Int] {
        guard isDone || pause != nil else { return Array(states.indices) }
        let c = compared
        return c.different + states.indices.filter { !c.different.contains($0) && !c.failed.contains($0) && states[$0] != .waiting } + c.failed + states.indices.filter { states[$0] == .waiting }
    }
}

/// Runs a command on one server and waits for its end.
public final class ServerRun: @unchecked Sendable {
    /// A connection that is open, or one login that was counted.
    public enum Way: Sendable { case over(arguments: [String]), login(arguments: [String], environment: [String: String]) }

    private let lock = NSLock()
    private var process: Process?
    private var ended: String?
    public init() {}

    static let mostBytes = 262_144

    /// Ends ssh. What runs on the server may go on there.
    public func stop(_ why: String = "Stopped. It may still run on the server.") {
        lock.lock()
        if ended == nil { ended = why }
        let p = process
        lock.unlock()
        if p?.isRunning == true { p?.terminate() }
    }

    /// Not on the main thread. The command goes to `sh` as its input, so it is
    /// in no list of processes here, and each server reads it the same way.
    public func run(_ command: String, _ way: Way, tunnel: Tunnel, ssh: String = SSHCommandBuilder.systemSSH, limit: TimeInterval) -> RunAnswer {
        let from = Date()
        func answer(_ why: String) -> RunAnswer { RunAnswer(text: nil, code: -1, took: Date().timeIntervalSince(from), problem: why) }
        let arguments: [String], extra: [String: String]
        switch way {
        case .over(let a): (arguments, extra) = (a, [:])
        case .login(let a, let e): (arguments, extra) = (a, e)
        }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("tunnels-run-\(UUID().uuidString)")
        guard FileManager.default.createFile(atPath: file.path, contents: Data(("exec 2>&1\n" + command + "\n").utf8), attributes: [.posixPermissions: 0o600]),
              let stdin = try? FileHandle(forReadingFrom: file) else { return answer("Couldn\u{2019}t start it on this computer.") }
        // Open is enough: nothing of it stays on the disk while it runs.
        try? FileManager.default.removeItem(at: file)
        defer { try? stdin.close() }
        let p = Process(), out = Pipe(), err = Pipe()
        p.executableURL = URL(fileURLWithPath: ssh)
        p.arguments = arguments
        if !extra.isEmpty { p.environment = ProcessInfo.processInfo.environment.merging(extra) { $1 } }
        p.standardInput = stdin
        p.standardOutput = out
        p.standardError = err
        lock.lock()
        if let ended { lock.unlock(); return answer(ended) }
        do { try p.run() } catch { lock.unlock(); return answer(Wording.cannotStartSSH(ssh, error)) }
        process = p
        lock.unlock()
        let late = DispatchWorkItem { [weak self] in self?.stop("No answer after \(Int(limit)) s. It may still run on the server.") }
        DispatchQueue.global().asyncAfter(deadline: .now() + limit, execute: late)

        // ssh's own words, apart from the command's.
        let said = Box(), group = DispatchGroup()
        group.enter()
        DispatchQueue.global().async {
            while case let d = err.fileHandleForReading.availableData, !d.isEmpty { said.add(d, most: 16_384) }
            group.leave()
        }
        var data = Data(), cut = false
        while case let d = out.fileHandleForReading.availableData, !d.isEmpty {
            // Read on, so that the command ends as it would.
            if data.count < Self.mostBytes { data.append(d) } else { cut = true }
        }
        p.waitUntilExit()
        late.cancel()
        _ = group.wait(timeout: .now() + 2)
        lock.lock()
        let why = ended
        process = nil
        lock.unlock()
        let kept = RunAnswer.clean(data.prefix(Self.mostBytes), cut: cut || data.count > Self.mostBytes)
        let took = Date().timeIntervalSince(from)
        if let why { return RunAnswer(text: kept.text.isEmpty ? nil : kept.text, code: -1, took: took, problem: why, cut: kept.cut) }
        if p.terminationReason != .exit || p.terminationStatus == 255 {
            let lines = said.text.split(separator: "\n").map { SafeText.line(String($0), limit: 300) }
            // 255 is ssh's own, but a command may end with it too.
            if p.terminationReason == .exit, lines.isEmpty, !kept.text.isEmpty { return RunAnswer(text: kept.text, code: 255, took: took, cut: kept.cut) }
            let reason = FailureClassifier.classify(lines: lines, authenticated: !kept.text.isEmpty, exitCode: 255)
            return RunAnswer(text: kept.text.isEmpty ? nil : kept.text, code: 255, took: took, problem: Wording.noAnswer(reason, tunnel: tunnel), cut: kept.cut)
        }
        return RunAnswer(text: kept.text, code: p.terminationStatus, took: took, cut: kept.cut)
    }

    private final class Box: @unchecked Sendable {
        private let lock = NSLock()
        private var data = Data()
        func add(_ d: Data, most: Int) { lock.lock(); if data.count < most { data.append(d) }; lock.unlock() }
        var text: String { lock.lock(); defer { lock.unlock() }; return String(decoding: data, as: UTF8.self) }
    }
}

// MARK: - Words

extension Wording {
    /// "No answer: the server timed out"
    static func noAnswer(_ r: ExitReason, tunnel t: Tunnel) -> String {
        switch r {
        case .unreachable(let m):
            let l = m.lowercased()
            return "No answer: " + (l.contains("did not answer") ? "the server timed out" : l.contains("name could not") ? "its name wasn\u{2019}t found" : l.contains("not accepting") ? "nothing listens there" : "the server can\u{2019}t be reached")
        case .loginRefused: return "The server refused the login"
        case .closedBeforeLogin: return "The server closed the connection before the login"
        case .noEncryption: return "It has no encryption method that you allow"
        case .hostKeyUnknown: return "Its identity isn\u{2019}t trusted yet"
        case .hostKeyChanged: return "Its identity changed. Nothing was sent"
        case .dropped: return "The connection closed while it ran"
        case .localPortInUse, .remotePortBusy: return "ssh stopped"
        case .other(let line): return line.isEmpty ? "The connection closed while it ran" : "ssh stopped: \(SafeText.line(line, limit: 160))"
        }
    }

    /// "0.4 s", "15 s", "2 min"
    public static func runTook(_ t: TimeInterval) -> String { t < 9.95 ? String(format: "%.1f s", max(t, 0)) : t < 120 ? "\(Int(t.rounded())) s" : "\(Int(t / 60)) min" }

    /// "Here: 1 new login, because five of the six were already connected."
    public static func runCost(servers: Int, logins: Int, done: Bool = false) -> String {
        let open = servers - logins
        if logins == 0 { return "Here: no new login, because \(servers == 1 ? "the server is" : servers == 2 ? "both are" : "all \(spelled(servers)) are") already connected." }
        let n = "Here: \(count(logins, "new login"))"
        if open == 0 { return n + ", because \(servers == 1 ? "it isn\u{2019}t" : "none of them is") connected now." }
        return n + ", because \(spelled(open)) of the \(spelled(servers)) \(open == 1 ? (done ? "was" : "is") : (done ? "were" : "are")) already connected."
    }

    /// The top of the details: how the answers compare.
    public static func runTitle(_ l: RunList) -> (title: String, text: String) {
        let c = l.compared
        var rest: [String] = []
        let answered = l.states.filter { if case .answered = $0 { return true }; return false }.count
        if !c.different.isEmpty { rest.append("\(c.same.count) the same") }
        if !c.failed.isEmpty { rest.append("\(c.failed.count) \(l.risk == .couldChange ? "failed" : "did not answer")") }
        let waiting = l.states.filter { $0 == .waiting }.count
        if waiting > 0, l.pause != nil { rest.append("\(waiting) not run yet") }
        let title: String
        if !c.different.isEmpty { title = c.different.count == 1 ? "1 is different" : "\(c.different.count) are different" }
        else if answered == 0 { title = c.failed.isEmpty ? "Running" : "No answer" }
        else if answered == 1 { title = "1 answer" }
        else if c.same.count == answered { title = answered == 2 ? "Both the same" : "All \(answered) the same" }
        else { title = "\(answered) answers" }
        return (title, rest.joined(separator: ", "))
    }

    /// "legacy-erp has OpenSSL 1.1.1n. The other four have 3.0.13.", with the
    /// server's name apart, to make it bold.
    public static func runDifference(_ l: RunList, names: [String]) -> (name: String, text: String)? {
        let c = l.compared
        guard let i = c.different.first, let usual = c.usual, case .answered(let a) = l.states[i] else { return nil }
        let who = c.different.count == 1 ? names[i] : c.different.prefix(3).map { names[$0] }.joined(separator: ", ") + (c.different.count > 3 ? " and \(c.different.count - 3) more" : "")
        let others = c.same.count == 1 ? "The other one" : "The other \(spelled(c.same.count))"
        func version(_ s: String) -> (String, String)? {
            let w = s.split(separator: " ").map(String.init)
            guard w.count > 1, w[0].count <= 24, w[0].allSatisfy({ $0.isLetter }), w[1].count <= 24, w[1].first?.isNumber == true, w[1].contains(".") else { return nil }
            return (w[0], w[1].trimmingCharacters(in: CharacterSet(charactersIn: ",;")))
        }
        if c.different.count == 1 {
            if let x = version(a.line), let y = version(usual), x.0 == y.0, x.1 != y.1 { return (who, " has \(x.0) \(x.1). \(others) have \(y.1).") }
            return (who, " answered \u{201C}\(SafeText.line(a.line, limit: 80))\u{201D}. \(others) answered \u{201C}\(SafeText.line(usual, limit: 80))\u{201D}.")
        }
        return (who, " answered something else than the other \(spelled(c.same.count)).")
    }

    /// Everything, to paste somewhere.
    public static func runText(_ l: RunList, names: [String]) -> String {
        var out = ["$ " + l.command, ""]
        for (i, s) in l.states.enumerated() {
            switch s {
            case .answered(let a), .failed(let a):
                out.append("\(names[i]) (\(runTook(a.took))\(a.code > 0 ? ", code \(a.code)" : ""))")
                if let p = a.problem { out.append("  " + p) }
                if let t = a.text, !t.isEmpty { out += t.split(separator: "\n", omittingEmptySubsequences: false).map { "  " + $0 } }
                if a.cut { out.append("  (there was more)") }
            case .waiting: out.append("\(names[i]): not run")
            case .running: out.append("\(names[i]): running")
            }
            out.append("")
        }
        return out.joined(separator: "\n")
    }
}
