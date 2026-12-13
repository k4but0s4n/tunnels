import Foundation

/// The program that holds a local TCP port, so "port in use" can say who
/// and what to do. Read from /proc on Linux and with `lsof` on the Mac; both
/// see only this user's programs unless run as root, which is fine: another
/// user's program is reported as "another program".
public struct PortOwner: Equatable, Sendable {
    public var pid: Int32
    /// The program's short name, such as "node" or "postgres".
    public var name: String

    public init(pid: Int32, name: String) {
        self.pid = pid
        self.name = name
    }

    /// Looks up who listens on `port`. Replaceable in tests.
    nonisolated(unsafe) public static var lookup: (Int) -> PortOwner? = { systemLookup($0) }

    /// The first free local port after `port`, skipping `taken` (other
    /// tunnels' ports). Nil when none is free within `range` ports.
    public static func nextFreePort(after port: Int, taken: Set<Int> = [], range: Int = 100,
                                    isFree: (Int) -> Bool = TunnelValidator.isLocalPortFree) -> Int? {
        var p = port + 1
        while p <= min(65535, port + range) {
            if !taken.contains(p) && isFree(p) { return p }
            p += 1
        }
        return nil
    }

    static func systemLookup(_ port: Int) -> PortOwner? {
        #if os(Linux)
        return linuxLookup(port)
        #else
        return lsofLookup(port)
        #endif
    }

    // MARK: Linux

    /// The socket inodes listening on `port`, from /proc/net/tcp and tcp6.
    static func listeningInodes(port: Int, tables: [String]) -> Set<String> {
        var inodes = Set<String>()
        let hexPort = String(format: "%04X", port)
        for table in tables {
            for line in table.split(separator: "\n").dropFirst() {
                let f = line.split(separator: " ", omittingEmptySubsequences: true)
                // sl local_address rem_address st tx:rx tr:when retrnsmt uid timeout inode
                guard f.count > 9, f[3] == "0A" else { continue }
                guard let colon = f[1].lastIndex(of: ":"), f[1][f[1].index(after: colon)...].uppercased() == hexPort else { continue }
                if f[9] != "0" { inodes.insert(String(f[9])) }
            }
        }
        return inodes
    }

    #if os(Linux)
    static func linuxLookup(_ port: Int) -> PortOwner? {
        let tables = ["/proc/net/tcp", "/proc/net/tcp6"].compactMap { try? String(contentsOfFile: $0, encoding: .utf8) }
        let inodes = listeningInodes(port: port, tables: tables)
        guard !inodes.isEmpty else { return nil }
        let wanted = Set(inodes.map { "socket:[\($0)]" })
        let fm = FileManager.default
        guard let pids = try? fm.contentsOfDirectory(atPath: "/proc") else { return nil }
        for pid in pids where Int32(pid) != nil {
            guard let fds = try? fm.contentsOfDirectory(atPath: "/proc/\(pid)/fd") else { continue }
            for fd in fds {
                guard let target = try? fm.destinationOfSymbolicLink(atPath: "/proc/\(pid)/fd/\(fd)") else { continue }
                if wanted.contains(target) {
                    let comm = (try? String(contentsOfFile: "/proc/\(pid)/comm", encoding: .utf8))?
                        .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    return PortOwner(pid: Int32(pid)!, name: comm.isEmpty ? "pid \(pid)" : comm)
                }
            }
        }
        return nil
    }
    #endif

    // MARK: macOS

    /// Reads `lsof -F pc` output: "p1234\ncnode\n".
    static func parseLsof(_ out: String) -> PortOwner? {
        var pid: Int32?
        for line in out.split(separator: "\n") {
            if line.hasPrefix("p") { pid = Int32(line.dropFirst()) }
            if line.hasPrefix("c"), let p = pid {
                return PortOwner(pid: p, name: String(line.dropFirst()))
            }
        }
        return nil
    }

    static func lsofLookup(_ port: Int) -> PortOwner? {
        guard let lsof = Spawn.which("/usr/sbin/lsof") ?? Spawn.which("lsof"),
              let out = Spawn.run(lsof, ["-nP", "-iTCP:\(port)", "-sTCP:LISTEN", "-Fpc"]) else { return nil }
        return parseLsof(out.stdout)
    }
}
