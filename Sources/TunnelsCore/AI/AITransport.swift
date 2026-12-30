import Foundation

/// One request to an AI: to its own server, or to a program on this computer.
/// Nothing goes through a server of Tunnels, because there is none.
public struct AIRequest: Sendable {
    public var url: URL
    public var headers: [String: String]
    /// Nil: a GET.
    public var body: Data?
    /// How long to wait for the whole answer.
    public var timeout: Int

    public init(url: URL, headers: [String: String] = [:], body: Data? = nil, timeout: Int = 180) {
        self.url = url
        self.headers = headers
        self.body = body
        self.timeout = timeout
    }

    static func json(_ url: URL, _ headers: [String: String], _ body: [String: Any], timeout: Int) -> AIRequest {
        AIRequest(url: url, headers: headers.merging(["Content-Type": "application/json"]) { a, _ in a },
                  body: try? JSONSerialization.data(withJSONObject: body, options: [.sortedKeys, .withoutEscapingSlashes]), timeout: timeout)
    }

    static func form(_ url: URL, _ fields: [String: String]) -> AIRequest {
        AIRequest(url: url, headers: ["Content-Type": "application/x-www-form-urlencoded"],
                  body: Data(query(fields).utf8), timeout: 30)
    }

    /// "a=1&b=2", with everything that isn't plain escaped.
    static func query(_ fields: [String: String]) -> String {
        var plain = CharacterSet.alphanumerics.intersection(CharacterSet(charactersIn: "\u{0}"..."\u{7f}"))
        plain.insert(charactersIn: "-._~")
        return fields.sorted { $0.key < $1.key }
            .map { "\($0.key)=\($0.value.addingPercentEncoding(withAllowedCharacters: plain) ?? "")" }.joined(separator: "&")
    }
}

/// Stops a question that is on its way ("Cancel").
public final class AICancel: @unchecked Sendable {
    private let lock = NSLock()
    private var stopped = false
    private var stop: (() -> Void)?
    public init() {}

    public var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return stopped }

    public func cancel() {
        lock.lock()
        stopped = true
        let s = stop
        stop = nil
        lock.unlock()
        s?()
    }

    public func onCancel(_ f: @escaping () -> Void) {
        lock.lock()
        let now = stopped
        if !now { stop = f }
        lock.unlock()
        if now { f() }
    }
}

/// Sends a request and hands over the answer line by line. Blocks: call it off
/// the main thread. Tests put their own in its place.
public protocol AITransport: Sendable {
    /// The HTTP status. Throws `AIProblem.unreachable`, `.slow` or `.cancelled`.
    func send(_ request: AIRequest, cancel: AICancel?, onLine: @escaping (String) -> Void) throws -> Int
}

extension AITransport {
    /// The whole answer at once.
    func fetch(_ request: AIRequest, cancel: AICancel? = nil) throws -> (status: Int, body: Data) {
        let all = Lines()
        let status = try send(request, cancel: cancel) { all.add($0) }
        return (status, Data(all.joined.utf8))
    }
}

/// Lines from another thread.
final class Lines: @unchecked Sendable {
    private let lock = NSLock()
    private var list: [String] = []
    func add(_ s: String) { lock.lock(); list.append(s); lock.unlock() }
    var all: [String] { lock.lock(); defer { lock.unlock() }; return list }
    var joined: String { all.joined(separator: "\n") }
}

/// The usual one: the Mac's own networking, which knows its proxies and
/// certificates, and `curl` on Linux, where Foundation's would add a library
/// to the static programs.
public struct AIWebTransport: AITransport {
    public init() {}

    #if canImport(Darwin)
    public func send(_ r: AIRequest, cancel: AICancel?, onLine: @escaping (String) -> Void) throws -> Int {
        var q = URLRequest(url: r.url, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: TimeInterval(r.timeout))
        q.httpMethod = r.body == nil ? "GET" : "POST"
        q.httpBody = r.body
        for (k, v) in r.headers { q.setValue(v, forHTTPHeaderField: k) }
        q.setValue("Tunnels/\(TunnelsVersion.string)", forHTTPHeaderField: "User-Agent")
        let reader = Reader(onLine)
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.timeoutIntervalForResource = TimeInterval(r.timeout)
        let session = URLSession(configuration: config, delegate: reader, delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let task = session.dataTask(with: q)
        cancel?.onCancel { task.cancel() }
        let start = ProcessInfo.processInfo.systemUptime
        task.resume()
        reader.done.wait()
        if cancel?.isCancelled == true { throw AIProblem.cancelled }
        guard reader.error == nil, let status = reader.status else { throw AIProblem.nothing(after: ProcessInfo.processInfo.systemUptime - start, limit: r.timeout) }
        return status
    }

    private final class Reader: NSObject, URLSessionDataDelegate, @unchecked Sendable {
        let done = DispatchSemaphore(value: 0)
        var status: Int?
        var error: Error?
        private var rest = Data()
        private let onLine: (String) -> Void
        init(_ f: @escaping (String) -> Void) { onLine = f }

        func urlSession(_ s: URLSession, dataTask: URLSessionDataTask, didReceive r: URLResponse, completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
            status = (r as? HTTPURLResponse)?.statusCode
            completionHandler(.allow)
        }
        func urlSession(_ s: URLSession, dataTask: URLSessionDataTask, didReceive d: Data) {
            rest.append(d)
            while let i = rest.firstIndex(of: 0x0A) {
                onLine(String(decoding: rest[rest.startIndex..<i], as: UTF8.self))
                rest = Data(rest[rest.index(after: i)...])
            }
        }
        /// A key or a token never follows a redirect to another place.
        func urlSession(_ s: URLSession, task: URLSessionTask, willPerformHTTPRedirection r: HTTPURLResponse, newRequest: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
        func urlSession(_ s: URLSession, task: URLSessionTask, didCompleteWithError e: Error?) {
            if !rest.isEmpty { onLine(String(decoding: rest, as: UTF8.self)) }
            error = e
            done.signal()
        }
    }
    #else
    public func send(_ r: AIRequest, cancel: AICancel?, onLine: @escaping (String) -> Void) throws -> Int {
        guard let curl = Spawn.which("curl") else { throw AIProblem.noCurl }
        // The key and the question go in over curl's input: its arguments can
        // be read by every program on this computer.
        let mark = "tunnels-status-\(UUID().uuidString) "
        var lines = ["url = \(Self.quoted(r.url.absoluteString))", "silent", "no-buffer", "max-time = \(r.timeout)", "connect-timeout = 20",
                     "proto = \"=https,http\"", "user-agent = \(Self.quoted("Tunnels/\(TunnelsVersion.string)"))",
                     "write-out = \(Self.quoted("\n" + mark + "%{http_code}\n"))"]
        lines += r.headers.sorted { $0.key < $1.key }.map { "header = \(Self.quoted("\($0.key): \($0.value)"))" }
        if let b = r.body { lines.append("data-binary = \(Self.quoted(String(decoding: b, as: UTF8.self)))") }

        final class Box: @unchecked Sendable { var status: Int? }
        let box = Box(), ended = DispatchSemaphore(value: 0)
        let keep = ["PATH", "HOME", "https_proxy", "HTTPS_PROXY", "http_proxy", "no_proxy", "NO_PROXY", "all_proxy", "ALL_PROXY", "SSL_CERT_FILE", "SSL_CERT_DIR", "CURL_CA_BUNDLE"]
        let env = ProcessInfo.processInfo.environment.filter { keep.contains($0.key) }
        let child = try? PipedChild.start(curl, arguments: ["--disable", "--config", "-"], environment: env, maxLine: 4 << 20, onLine: { d in
            guard let d else { return }
            let s = String(decoding: d, as: UTF8.self)
            if s.hasPrefix(mark) { box.status = Int(s.dropFirst(mark.count)) } else { onLine(s) }
        }, onExit: { ended.signal() })
        guard let child else { throw AIProblem.unreachable }
        let start = ProcessInfo.processInfo.systemUptime
        cancel?.onCancel { child.kill() }
        _ = child.send(Data((lines.joined(separator: "\n") + "\n").utf8))
        child.closeInput()
        ended.wait()
        if cancel?.isCancelled == true { throw AIProblem.cancelled }
        guard let s = box.status, s > 0 else { throw AIProblem.nothing(after: ProcessInfo.processInfo.systemUptime - start, limit: r.timeout) }
        return s
    }

    /// A value in curl's config file.
    static func quoted(_ s: String) -> String {
        var out = "\""
        for c in s.unicodeScalars {
            switch c {
            case "\\": out += "\\\\"
            case "\"": out += "\\\""
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            default: out.unicodeScalars.append(c)
            }
        }
        return out + "\""
    }
    #endif
}
