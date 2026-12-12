import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

// What the Linux daemon (tunnelsd) needs from the system, without D-Bus or
// extra libraries: is there a network, did the machine just wake up, and does
// the service behind a tunnel answer. Each part is plain enough to test on
// any platform with made-up input.

/// Reads the kernel's routing tables to tell whether the machine has a way
/// out (a default route), like NWPathMonitor on the Mac.
public enum RouteTable {
    /// `/proc/net/route` text: a default route has destination 00000000 and
    /// the "up" flag (0x1).
    public static func hasIPv4Default(_ text: String) -> Bool {
        for line in text.split(separator: "\n").dropFirst() {
            let f = line.split(whereSeparator: { $0 == "\t" || $0 == " " })
            guard f.count >= 4, f[0] != "lo" else { continue }
            if f[1] == "00000000", let flags = Int(f[3], radix: 16), flags & 0x1 != 0 { return true }
        }
        return false
    }

    /// `/proc/net/ipv6_route` text: a default route is ::/0 on a real interface.
    public static func hasIPv6Default(_ text: String) -> Bool {
        for line in text.split(separator: "\n") {
            let f = line.split(separator: " ", omittingEmptySubsequences: true)
            guard f.count >= 10, f[9] != "lo" else { continue }
            if f[0] == "00000000000000000000000000000000" && f[1] == "00" { return true }
        }
        return false
    }

    /// True when either table has a default route. Unknown (no /proc) counts as online.
    public static func isOnline(ipv4Path: String = "/proc/net/route", ipv6Path: String = "/proc/net/ipv6_route") -> Bool {
        let v4 = try? String(contentsOfFile: ipv4Path, encoding: .utf8)
        let v6 = try? String(contentsOfFile: ipv6Path, encoding: .utf8)
        if v4 == nil && v6 == nil { return true }
        return hasIPv4Default(v4 ?? "") || hasIPv6Default(v6 ?? "")
    }
}

/// Notices that the machine slept: CLOCK_BOOTTIME keeps counting during
/// suspend, CLOCK_MONOTONIC does not, so the gap between them grows by the
/// time spent asleep.
public struct WakeDetector {
    /// Seconds of sleep below which nothing is reported.
    public var threshold: Double = 5
    private var lastGap: Double?

    public init(threshold: Double = 5) { self.threshold = threshold }

    /// Feed the two clocks; returns how long the machine slept, when it did.
    public mutating func check(boottime: Double, monotonic: Double) -> Double? {
        let gap = boottime - monotonic
        defer { lastGap = gap }
        guard let last = lastGap else { return nil }
        let slept = gap - last
        return slept >= threshold ? slept : nil
    }

    /// The two clocks, now. Nil where CLOCK_BOOTTIME does not exist (macOS).
    public static func clocks() -> (boottime: Double, monotonic: Double)? {
        #if os(Linux)
        var b = timespec(), m = timespec()
        guard clock_gettime(CLOCK_BOOTTIME, &b) == 0, clock_gettime(CLOCK_MONOTONIC, &m) == 0 else { return nil }
        return (Double(b.tv_sec) + Double(b.tv_nsec) / 1e9, Double(m.tv_sec) + Double(m.tv_nsec) / 1e9)
        #else
        return nil
        #endif
    }
}

/// Runs a program and waits, with posix_spawn and waitpid (Foundation's
/// Process can hang on Linux while ssh children are running).
public enum Spawn {
    /// Returns the exit status and stdout, or nil when it could not start.
    public static func run(_ path: String, _ args: [String], environment: [String: String]? = nil) -> (status: Int32, output: String)? {
        let out = FileManager.default.temporaryDirectory.appendingPathComponent("tunnels-spawn-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: out) }
        guard FileManager.default.createFile(atPath: out.path, contents: nil) else { return nil }
        #if os(Linux)
        var actions = posix_spawn_file_actions_t()
        #else
        var actions: posix_spawn_file_actions_t?
        #endif
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_addopen(&actions, 1, out.path, O_WRONLY | O_TRUNC, 0o600)
        posix_spawn_file_actions_addopen(&actions, 2, "/dev/null", O_WRONLY, 0)
        let env = (environment ?? ProcessInfo.processInfo.environment).map { "\($0.key)=\($0.value)" }
        let all = [path] + args
        var cargs = all.map { strdup($0) } + [nil]
        var cenv = env.map { strdup($0) } + [nil]
        defer { cargs.forEach { free($0) }; cenv.forEach { free($0) } }
        var pid: pid_t = 0
        guard posix_spawnp(&pid, path, &actions, nil, &cargs, &cenv) == 0 else { return nil }
        var status: Int32 = 0
        while waitpid(pid, &status, 0) == -1 {
            if errno != EINTR { return nil }
        }
        let code = (status >> 8) & 0xff
        return (code, (try? String(contentsOf: out, encoding: .utf8)) ?? "")
    }

    /// Starts a program and does not wait (notifications, opening a browser).
    public static func detach(_ path: String, _ args: [String]) {
        var pid: pid_t = 0
        let all = [path] + args
        var cargs = all.map { strdup($0) } + [nil]
        defer { cargs.forEach { free($0) } }
        #if os(Linux)
        var actions = posix_spawn_file_actions_t()
        #else
        var actions: posix_spawn_file_actions_t?
        #endif
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_addopen(&actions, 1, "/dev/null", O_WRONLY, 0)
        posix_spawn_file_actions_addopen(&actions, 2, "/dev/null", O_WRONLY, 0)
        if posix_spawnp(&pid, path, &actions, nil, &cargs, environ) == 0 {
            // Reap it in the background so it never lingers as a zombie.
            DispatchQueue.global().async { var s: Int32 = 0; _ = waitpid(pid, &s, 0) }
        }
    }
}

/// The service check without Apple's frameworks: a TCP knock for ports, and
/// curl for web pages (on every Arch install; accepts self-signed localhost
/// certificates with -k). Messages match the Mac app's.
public enum ServiceProbe {
    public static let timeout = 10

    /// Nil when the service answers, else what went wrong in plain words.
    public static func run(_ c: HealthCheck) -> String? {
        switch c.kind {
        case .port: return port(c.port)
        case .web: return web(c)
        }
    }

    /// ssh accepts the connection on this computer even when nothing listens
    /// on the server, then closes it at once: "opens and stays open for a
    /// moment" is the real test.
    public static func port(_ p: Int, host: String = "127.0.0.1") -> String? {
        let fd = socket(AF_INET, Sock.stream, 0)
        guard fd >= 0 else { return "Could not test port \(p)." }
        defer { close(fd) }
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = in_port_t(UInt16(clamping: p).bigEndian)
        addr.sin_addr.s_addr = inet_addr(host)
        Sock.setTimeout(fd, seconds: timeout)
        let r = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        guard r == 0 else { return "Port \(p) on this computer doesn't accept connections." }
        // Wait up to 1.5 s: an immediate close means the service is not there.
        var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
        let n = poll(&pfd, 1, 1500)
        if n > 0 {
            var byte: UInt8 = 0
            let got = recv(fd, &byte, 1, Int32(MSG_PEEK))
            if got == 0 { return "The tunnel is up, but nothing answers on the server's side of port \(p). Is the service running?" }
        }
        return nil
    }

    public static func web(_ c: HealthCheck) -> String? {
        guard let url = c.url?.absoluteString else { return "The address to check is not valid." }
        guard let r = Spawn.run("curl", ["-k", "-sS", "-o", "/dev/null", "-w", "%{http_code}", "--max-time", String(timeout),
                                         "-A", "Tunnels service check", url]) else {
            return "curl is needed for the web check. Install it, or check the port instead."
        }
        return webResult(url: url, https: c.https, curlStatus: r.status, httpCode: Int(r.output.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0)
    }

    /// curl's exit status and the HTTP code, in plain words. Split out for tests.
    public static func webResult(url: String, https: Bool, curlStatus: Int32, httpCode: Int) -> String? {
        switch curlStatus {
        case 0:
            return httpCode >= 500 ? "\(url) answered with a server error (\(httpCode))." : nil
        case 7: return "Port on this computer doesn't accept connections (\(url))."
        case 28: return "\(url) didn't answer within \(timeout) s."
        case 35, 60: return "\(url) doesn't speak https. Change the check to http."
        case 52, 56:
            let hint = https ? "" : " If it only speaks https, change the check to https."
            return "Nothing answers at \(url): the connection closed at once. Is the service running on the server?\(hint)"
        default: return "\(url): the check failed (curl \(curlStatus))."
        }
    }
}
