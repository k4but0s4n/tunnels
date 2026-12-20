import Foundation

/// "Share with a public link via your own server": a reverse forward from a
/// port on the person's own server back to a service on this computer, and
/// the public address people open. No relay, account or service run by the
/// project: the traffic goes through the person's server only.
///
/// Two ways to reach it from the internet:
/// - **Through a web server (HTTPS)**: the forward listens on the server's
///   loopback only, and Caddy (or nginx) on the server answers on a domain
///   with HTTPS and passes requests to it. Nothing else is exposed.
/// - **Directly (HTTP)**: the forward listens on all the server's addresses,
///   which needs `GatewayPorts` in the server's ssh settings. Plain HTTP and
///   reachable by anyone who finds the port, so the app warns.
///
/// A share is its own tunnel, made from an existing one's server and key, so
/// it pauses, resumes and stops on its own. It can stop by itself at a time
/// (`Tunnel.stopsAt`).
public enum Share {
    public enum Mode: String, Codable, CaseIterable, Sendable {
        case proxy, direct
    }

    /// The share tunnel: `base`'s server, user, key and jump host, one
    /// reverse forward from `serverPort` to `localHost:localPort` here.
    public static func make(from base: Tunnel, localPort: Int, localHost: String = "localhost", serverPort: Int,
                            mode: Mode, publicURL: String, stopsAt: Date? = nil, name: String? = nil) -> Tunnel {
        var f = Forward.remote(serverPort, to: localHost, localPort, bind: mode == .direct ? "0.0.0.0" : nil)
        f.publicURL = publicURL.trimmingCharacters(in: .whitespaces)
        var t = Tunnel(name: name ?? "Share :\(localPort)", host: base.host, port: base.port, user: base.user,
                       keyPath: base.keyPath, forwards: [f], jump: base.jump, agent: base.agent, group: base.group,
                       stopsAt: stopsAt)
        t.sshConfigHost = base.sshConfigHost
        return t
    }

    /// The address for a direct share: http://server:port.
    public static func directURL(host: String, serverPort: Int) -> String {
        "http://\(SSHCommandBuilder.bracket(host)):\(serverPort)"
    }

    /// "https://share.example.net" from what a person typed ("share.example.net").
    public static func normalizedURL(_ typed: String) -> String {
        let t = typed.trimmingCharacters(in: .whitespaces)
        if t.isEmpty || t.contains("://") { return t }
        return "https://" + t
    }

    /// The host part of a URL, for the web server's settings.
    public static func domain(of url: String) -> String? {
        URL(string: url)?.host
    }

    /// A free port on the server for the forward: 8000-8999, not in `used`.
    public static func suggestedServerPort(used: Set<Int>) -> Int {
        (8000...8999).first { !used.contains($0) } ?? 8000
    }

    /// What to add on the server for an HTTPS share, for the person to copy.
    /// Caddy gets the certificate by itself.
    public static func caddySnippet(domain: String, serverPort: Int) -> String {
        """
        \(domain) {
            reverse_proxy 127.0.0.1:\(serverPort)
        }
        """
    }

    public static func nginxSnippet(domain: String, serverPort: Int) -> String {
        """
        server {
            server_name \(domain);
            location / {
                proxy_pass http://127.0.0.1:\(serverPort);
                proxy_set_header Host $host;
                proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
                proxy_set_header X-Forwarded-Proto $scheme;
                proxy_http_version 1.1;
                proxy_set_header Upgrade $http_upgrade;
                proxy_set_header Connection "upgrade";
            }
            # Then: sudo certbot --nginx -d \(domain)
        }
        """
    }

    // MARK: Server check

    /// One login that reads the server's ssh settings that matter, which web
    /// servers are installed, and which ports are taken. Read only.
    public static let checkCommand: String = {
        let m = ServerPorts.marker
        let settings = "( sshd -T 2>/dev/null || cat /etc/ssh/sshd_config /etc/ssh/sshd_config.d/*.conf 2>/dev/null ) | grep -iE '^[[:space:]]*(gatewayports|allowtcpforwarding)[[:space:]]' | sed 's/^/\(m)S /'"
        let tools = "for x in caddy nginx apache2 httpd; do command -v $x >/dev/null 2>&1 && echo '\(m)T '$x; done"
        return "{ \(settings); \(tools); \(ServerPorts.body) } 1>&2"
    }()

    public struct Check: Codable, Equatable, Sendable {
        /// From AllowTcpForwarding: false when the server forbids reverse
        /// forwards ("no" or "local"). Nil when it couldn't be read (then
        /// ssh's default, yes, usually holds).
        public var forwardingAllowed: Bool?
        /// GatewayPorts: "no" (the default), "yes" or "clientspecified".
        public var gatewayPorts: String?
        /// Web servers found on the server: caddy, nginx…
        public var webServers: [String]
        public var usedPorts: [Int]
        public var complete: Bool

        /// Whether a direct share can listen on all addresses.
        public var directPossible: Bool? {
            guard let g = gatewayPorts else { return nil }
            return g == "yes" || g == "clientspecified"
        }
    }

    public static func parseCheck(_ lines: [String]) -> Check {
        var forwarding: Bool?
        var gateway: String?
        var web: [String] = []
        for raw in lines {
            guard let r = raw.range(of: ServerPorts.marker) else { continue }
            let body = String(raw[r.upperBound...])
            if body.hasPrefix("S ") {
                let f = body.dropFirst(2).split(whereSeparator: { $0 == " " || $0 == "\t" }).map { $0.lowercased() }
                guard f.count >= 2 else { continue }
                // sshd uses the first value it reads.
                if f[0] == "allowtcpforwarding", forwarding == nil { forwarding = ["yes", "all", "remote"].contains(f[1]) }
                if f[0] == "gatewayports", gateway == nil { gateway = f[1] }
            } else if body.hasPrefix("T ") {
                let name = String(body.dropFirst(2)).trimmingCharacters(in: .whitespaces)
                let shown = name == "apache2" || name == "httpd" ? "apache" : name
                if !web.contains(shown) { web.append(shown) }
            }
        }
        let ports = ServerPorts.parse(lines)
        return Check(forwardingAllowed: forwarding, gatewayPorts: gateway ?? (ports.complete ? "no" : nil), webServers: web,
                     usedPorts: ports.ports.map(\.port), complete: ports.complete)
    }

    /// What stands in the way of a share, in plain words; empty when ready.
    public static func problems(_ c: Check, mode: Mode, serverPort: Int) -> [String] {
        var out: [String] = []
        if c.forwardingAllowed == false {
            out.append("The server doesn't allow reverse forwards (AllowTcpForwarding). Set it to yes in /etc/ssh/sshd_config and reload sshd.")
        }
        if c.usedPorts.contains(serverPort) {
            out.append("Port \(serverPort) is already in use on the server. Pick another.")
        }
        switch mode {
        case .direct:
            if c.directPossible == false {
                out.append("Sharing directly needs GatewayPorts clientspecified in the server's /etc/ssh/sshd_config (then reload sshd). Or share through a web server instead.")
            }
        case .proxy:
            if c.complete && c.webServers.isEmpty {
                out.append("No web server found on the server. Install Caddy (it sets up HTTPS by itself), add the snippet, and point the domain at the server.")
            }
        }
        return out
    }
}
