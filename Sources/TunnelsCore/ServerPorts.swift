import Foundation

/// "What's on this server?": one login that lists the TCP ports listening on
/// the server, and Docker containers with published ports, so a forward to
/// one of them is a click instead of a guess.
///
/// It is one ordinary login with the tunnel's own key, inside the login
/// limit, like Test connection. The command is fixed (below) and only reads:
/// `ss`, else `netstat`, else `lsof`, then `docker ps` if Docker answers.
/// macOS has no `ss`, and its `netstat -ltn` succeeds without listing a
/// single listening port, so that one counts only when it names one.
/// Its output goes to stderr with a marker in front, because that is the
/// stream Tunnels reads from ssh.
public enum ServerPorts {
    /// The command run on the server, for a POSIX shell.
    public static let command = "{ \(body) } 1>&2"

    /// The listing itself, each part ending in ";", for other commands to
    /// include (see `Share.checkCommand`).
    static let body: String = {
        let ports = "(ss -Hltnp 2>/dev/null || ss -Hltn 2>/dev/null || netstat -ltnp 2>/dev/null || netstat -ltn 2>/dev/null | grep LISTEN || lsof +c 0 -nP -iTCP -sTCP:LISTEN 2>/dev/null)"
        let docker = "(docker ps --format '{{.Names}}\\t{{.Ports}}\\t{{.Image}}' 2>/dev/null)"
        return "echo '\(marker)begin'; \(ports) | sed 's/^/\(marker)L /'; \(docker) | sed 's/^/\(marker)D /'; echo '\(marker)end';"
    }()

    static let marker = "@@tunnels "

    /// One listening port on the server.
    public struct Port: Codable, Equatable, Sendable {
        public var port: Int
        /// Where it listens: "127.0.0.1", "0.0.0.0", "::"…
        public var addresses: [String]
        /// The program, when the server says (only for the user's own
        /// programs, or with `lsof`).
        public var process: String?
        /// The Docker container that publishes it.
        public var container: String?
        /// That container's image ("acme/api:latest").
        public var image: String?

        public init(port: Int, addresses: [String], process: String? = nil, container: String? = nil, image: String? = nil) {
            self.port = port
            self.addresses = addresses
            self.process = process
            self.container = container
            self.image = image
        }

        /// Reachable only from the server itself: a tunnel is the only way in.
        public var localOnly: Bool { addresses.allSatisfy { $0.hasPrefix("127.") || $0 == "::1" } }

        /// "postgres", "web (Docker)", or nil.
        public var label: String? {
            if let c = container { return "\(c) (Docker)" }
            return process
        }
    }

    public struct Listing: Codable, Equatable, Sendable {
        public var ports: [Port]
        /// Whether `docker ps` answered (Docker present and allowed).
        public var docker: Bool
        /// The command's own section came back (false: the server's shell
        /// is unusual, or the login ended early).
        public var complete: Bool
        public init(ports: [Port], docker: Bool, complete: Bool) {
            self.ports = ports
            self.docker = docker
            self.complete = complete
        }
    }

    /// Reads the marked lines out of ssh's output.
    public static func parse(_ lines: [String]) -> Listing {
        var byPort: [Int: Port] = [:]
        var containers: [(name: String, hostPort: Int, image: String?)] = []
        var docker = false, begun = false, ended = false
        for raw in lines {
            guard let r = raw.range(of: marker) else { continue }
            let body = String(raw[r.upperBound...])
            if body == "begin" { begun = true; continue }
            if body == "end" { ended = true; continue }
            if body.hasPrefix("L ") {
                guard let (addr, port, process) = parseListen(String(body.dropFirst(2))) else { continue }
                var p = byPort[port] ?? Port(port: port, addresses: [])
                if !p.addresses.contains(addr) { p.addresses.append(addr) }
                if p.process == nil { p.process = process }
                byPort[port] = p
            } else if body.hasPrefix("D ") {
                docker = true
                let parts = body.dropFirst(2).split(separator: "\t", maxSplits: 2, omittingEmptySubsequences: false).map(String.init)
                guard let name = parts.first.flatMap(plainName) else { continue }
                let image = parts.count > 2 ? plainName(parts[2]) : nil
                for hp in publishedPorts(parts.count > 1 ? parts[1] : "") { containers.append((name, hp, image)) }
            }
        }
        for c in containers {
            var p = byPort[c.hostPort] ?? Port(port: c.hostPort, addresses: ["0.0.0.0"])
            p.container = c.name
            p.image = c.image
            byPort[c.hostPort] = p
        }
        return Listing(ports: byPort.values.sorted { $0.port < $1.port }, docker: docker, complete: begun && ended)
    }

    /// One line of `ss`, `netstat` or `lsof` → (address, port, program).
    static func parseListen(_ line: String) -> (String, Int, String?)? {
        let f = line.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
        guard !f.isEmpty else { return nil }
        // The local address is the first field shaped like address:port.
        var found: (String, Int)?
        var index = 0
        for (i, x) in f.enumerated() {
            if let a = splitAddress(x) { found = a; index = i; break }
        }
        guard let (addr, port) = found else { return nil }
        var process: String?
        if let u = line.range(of: "users:((\"") {
            // ss: users:(("postgres",pid=812,fd=5))
            process = String(line[u.upperBound...].prefix { $0 != "\"" })
        } else if f.last == "(LISTEN)" {
            // lsof: postgres 812 me 5u IPv4 … TCP 127.0.0.1:5432 (LISTEN)
            // It writes a space in a name as \x20.
            process = f.first?.replacingOccurrences(of: "\\x20", with: " ")
        } else if f.count > index + 2, f[f.count - 2] == "LISTEN", let slash = f.last?.firstIndex(of: "/") {
            // netstat -p: … LISTEN 812/postgres
            process = String(f.last![f.last!.index(after: slash)...])
        }
        if process == "-" { process = nil }
        return (addr, port, process.flatMap(plainName))
    }

    /// A program's or container's name as the server gave it, safe to show.
    /// Anyone with an account on the server can choose a program's name, and
    /// `tunnels ports` prints it in a terminal: without this, control
    /// characters in it would reach that terminal, and invisible or
    /// right-to-left ones could make it read as another name.
    static func plainName(_ s: String) -> String? {
        let kept = s.unicodeScalars.filter {
            switch $0.properties.generalCategory {
            case .control, .format, .lineSeparator, .paragraphSeparator, .surrogate, .privateUse, .unassigned: return false
            default: return true
            }
        }
        let name = String(String(String.UnicodeScalarView(kept)).trimmingCharacters(in: .whitespaces).prefix(100))
        return name.isEmpty ? nil : name
    }

    /// "127.0.0.1:5432", "[::1]:5432", "*:80", "0.0.0.0:80", ":::22".
    static func splitAddress(_ s: String) -> (String, Int)? {
        guard let colon = s.lastIndex(of: ":"), colon != s.startIndex else { return nil }
        guard let port = Int(s[s.index(after: colon)...]), (1...65535).contains(port) else { return nil }
        var host = String(s[..<colon])
        if host.hasPrefix("[") && host.hasSuffix("]") { host = String(host.dropFirst().dropLast()) }
        if host.hasSuffix("%lo") || host.contains("%") { host = String(host.prefix { $0 != "%" }) }
        if host == "*" { host = "0.0.0.0" }
        if host == "::" || host == "" { host = "::" }
        // A field like "0.0.0.0:*" (the peer column) has no number and is skipped above.
        guard host.contains(".") || host.contains(":") else { return nil }
        return (host, port)
    }

    /// "0.0.0.0:8080->80/tcp, :::8080->80/tcp, 5432/tcp" → [8080].
    static func publishedPorts(_ s: String) -> [Int] {
        var out: [Int] = []
        for item in s.split(separator: ",") {
            let x = item.trimmingCharacters(in: .whitespaces)
            guard let arrow = x.range(of: "->") else { continue }
            let left = String(x[..<arrow.lowerBound])
            guard let colon = left.lastIndex(of: ":"), let p = Int(left[left.index(after: colon)...]) else { continue }
            if !out.contains(p) { out.append(p) }
        }
        return out
    }

    /// A local port for a forward to `remote`: the same number when free on
    /// this computer and not used by another tunnel, else the next free one.
    /// Ports below 1024 need root here, so they move up by 8000 (80 → 8080).
    public static func suggestedLocalPort(for remote: Int, taken: Set<Int>,
                                          isFree: (Int) -> Bool = TunnelValidator.isLocalPortFree) -> Int {
        let start = remote < 1024 ? remote + 8000 : remote
        if !taken.contains(start) && isFree(start) { return start }
        return PortOwner.nextFreePort(after: start, taken: taken, range: 1000, isFree: isFree) ?? start
    }

    /// The tunnel's forward that already reaches `remote` on the server, if any.
    public static func existingForward(in t: Tunnel, to remote: Int) -> Forward? {
        t.forwards.first { f in
            f.kind == .local && f.targetPort == remote && ["localhost", "127.0.0.1", "::1"].contains(f.targetHost.lowercased())
        }
    }

    /// `t` with a forward from `local` on this computer to `remote` on the server.
    public static func adding(_ remote: Int, local: Int, to t: Tunnel) -> Tunnel {
        var copy = t
        copy.forwards.append(.local(local, to: "localhost", remote))
        return copy
    }
}
