import Foundation

/// An OpenVPN profile (.ovpn), read into the parts that Tunnels knows and
/// written again from those. Nothing of the file reaches openvpn as it was: a
/// profile can ask openvpn to run programs and to write files, and a person
/// who gets one from someone else can't be expected to read it first.
public struct VPNProfile: Equatable, Sendable {
    public struct Remote: Equatable, Sendable {
        public var host: String
        public var port: Int
        public var tcp: Bool
    }

    public enum Problem: Error, Equatable {
        case notAProfile
        case tooLong
        /// It asks openvpn to run a program.
        case runsPrograms(String)
        /// It names another file, which didn't come along.
        case file(String)
        /// Something Tunnels can't do.
        case unsupported(String)
        /// The private key needs a passphrase of its own.
        case lockedKey
        case noAuthority
        case badLine(Int)
    }

    public private(set) var remotes: [Remote] = []
    /// It signs in with a user name and a password.
    public private(set) var asksPassword = false
    /// It asks for a one-time code beside the password. The text is the
    /// profile's own.
    public private(set) var codePrompt: String?
    private var lines: [[String]] = []
    private var blocks: [(name: String, text: String)] = []

    public static func == (a: VPNProfile, b: VPNProfile) -> Bool { a.text == b.text }

    /// The file a person picks may be this long, and what is left of it this.
    static let mostRead = 512 * 1024, mostKept = 40 * 1024

    /// "fw.example.com:1194, UDP"
    public var server: String {
        guard let r = remotes.first else { return "" }
        return SSHCommandBuilder.bracket(r.host) + ":\(r.port), " + (r.tcp ? "TCP" : "UDP")
    }

    /// The one certificate that the server has to show, if that is how the
    /// profile knows it.
    public var fingerprint: String? {
        let all = lines.filter { $0[0] == "peer-fingerprint" }
        return all.count == 1 && !blocks.contains { ["ca", "pkcs12", "peer-fingerprint"].contains($0.name) } ? all[0][1] : nil
    }

    /// The same, at another address.
    func at(_ r: Remote) -> VPNProfile {
        var p = self
        p.remotes = [r]
        return p
    }

    /// The same, for a server that shows another certificate now.
    func trusting(_ f: String) -> VPNProfile {
        var p = self
        p.lines = lines.map { $0[0] == "peer-fingerprint" ? ["peer-fingerprint", f] : $0 }
        return p
    }

    /// What of a profile a person can change, as it is now.
    public struct Parts: Equatable, Sendable {
        public var remote: Remote
        public var asksPassword: Bool, certificate: Bool, authority: Bool, tlsKey: Bool, oldCompression: Bool
    }
    var parts: Parts {
        let has = Set(blocks.map(\.name))
        return Parts(remote: remotes[0], asksPassword: asksPassword, certificate: has.contains("cert") || has.contains("pkcs12"), authority: has.contains("ca"),
                     tlsKey: !has.isDisjoint(with: Self.tlsKeys), oldCompression: lines.contains { $0[0] == "comp-lzo" })
    }
    private static let tlsKeys: Set<String> = ["tls-auth", "tls-crypt", "tls-crypt-v2"]

    /// Changes to them. Nil leaves a part as it is.
    public struct Edit: Sendable {
        /// With a user name and a password.
        public var asksPassword: Bool?
        /// False signs in without one; a new one goes in `identity`.
        public var certificate: Bool?
        public var identity: VPNServer.Identity?
        public var authority: String?
        /// "" takes it away.
        public var tlsKey: String?
        public var tlsUse = VPNServer.TLSKey.crypt, digest = "SHA1"
        public var oldCompression: Bool?
        public init() {}
    }

    func with(_ e: Edit) throws -> VPNProfile {
        var p = self
        func drop(_ names: Set<String>) {
            p.blocks.removeAll { names.contains($0.name) }
            p.lines.removeAll { names.contains($0[0]) }
        }
        if e.certificate == false { drop(["cert", "key", "pkcs12", "extra-certs"]) }
        if let i = e.identity {
            // A .p12 in the profile may be all that names the authority.
            if p.blocks.contains(where: { $0.name == "pkcs12" }), !p.parts.authority, e.authority == nil, p.fingerprint == nil {
                guard let a = i.authority else { throw VPNServer.Problem.noAuthority }
                p.blocks.append(("ca", a))
            }
            drop(["cert", "key", "pkcs12", "extra-certs"])
            p.blocks += [("cert", i.certificate), ("key", i.key)]
        }
        if let a = e.authority {
            drop(["ca", "peer-fingerprint", "verify-hash"])
            p.blocks.append(("ca", a))
        }
        if let k = e.tlsKey {
            drop(Self.tlsKeys.union(["key-direction"]))
            if !k.isEmpty {
                let v2 = k.contains("tls-crypt-v2 client key")
                if !v2, e.tlsUse == .auth {
                    guard VPNServer.digests.contains(e.digest) else { throw VPNServer.Problem.notATLSKey }
                    drop(["auth"])
                    p.lines += [["key-direction", "1"], ["auth", e.digest]]
                }
                p.blocks.append((v2 ? "tls-crypt-v2" : e.tlsUse.rawValue, k))
            }
        }
        if let old = e.oldCompression, old != p.parts.oldCompression {
            drop(["comp-lzo", "compress"])
            if old { p.lines.append(["comp-lzo", "no"]) }
        }
        if let asks = e.asksPassword {
            p.asksPassword = asks
            if !asks { p.codePrompt = nil }
        }
        guard p.asksPassword || p.parts.certificate else { throw VPNServer.Problem.noCertificate }
        // Read again, so that it is held to all the same rules.
        return try VPNProfile(p.text)
    }

    // MARK: What is taken over, and what is not

    /// Options that go on as they are, with how many words may follow.
    private static let kept: [String: ClosedRange<Int>] = [
        "remote-random": 0...0, "float": 0...0,
        "cipher": 1...1, "data-ciphers": 1...1, "data-ciphers-fallback": 1...1, "auth": 1...1,
        "tls-cipher": 1...1, "tls-ciphersuites": 1...1, "tls-groups": 1...1,
        "tls-version-min": 1...2, "tls-version-max": 1...1, "tls-cert-profile": 1...1,
        "verify-x509-name": 1...2, "remote-cert-tls": 1...1, "remote-cert-ku": 0...16, "remote-cert-eku": 1...1,
        "key-direction": 1...1, "peer-fingerprint": 1...1,
        "tun-mtu": 1...2, "tun-mtu-extra": 1...1, "tun-mtu-max": 1...1, "link-mtu": 1...1, "fragment": 1...2, "mssfix": 0...2,
        "keepalive": 2...2, "ping": 1...1, "ping-restart": 1...1, "explicit-exit-notify": 0...1,
        "reneg-sec": 1...2, "hand-window": 1...1, "tran-window": 1...1, "reneg-bytes": 1...1, "reneg-pkts": 1...1,
        "remote-random-hostname": 0...0, "compat-mode": 1...1, "verify-hash": 1...2,
        "comp-lzo": 0...1, "compress": 0...1, "allow-compression": 1...1,
    ]
    /// Options that say how openvpn sets up a device, routes and its own log
    /// on a computer. Tunnels does none of that, or decides it itself.
    private static let ignored: Set<String> = [
        "client", "tls-client", "pull", "mode", "dev", "dev-type", "persist-tun", "persist-key", "persist-local-ip", "persist-remote-ip", "nobind", "bind",
        "lport", "local", "multihome", "verb", "mute", "mute-replay-warnings", "user", "group", "nice", "route", "route-ipv6", "route-nopull", "route-noexec",
        "route-delay", "route-metric", "route-method", "route-gateway", "redirect-gateway", "redirect-private", "pull-filter", "allow-pull-fqdn",
        "ignore-unknown-option", "block-outside-dns", "block-ipv6", "register-dns", "ip-win32", "tap-sleep", "win-sys", "windows-driver", "topology",
        "ifconfig-nowarn", "resolv-retry", "connect-retry", "connect-retry-max", "connect-timeout", "server-poll-timeout", "auth-retry", "auth-nocache",
        "sndbuf", "rcvbuf", "txqueuelen", "fast-io", "push-peer-info", "setenv", "setenv-safe", "dns", "dhcp-renew", "dhcp-release", "show-net-up",
        "disable-dco", "mtu-disc", "mtu-test", "log", "log-append", "status", "status-version", "syslog", "suppress-timestamps", "machine-readable-output",
        "writepid", "daemon", "remap-usr1", "replay-window", "opt-verify", "single-session", "tls-timeout", "engine", "providers", "ncp-disable", "script-security", "inactive",
        "session-timeout", "up-delay", "up-restart", "down-pre", "client-cert-not-required", "static-key-mode", "ping-timer-rem", "ping-exit", "management-query-passwords", "tcp-nodelay", "socket-flags",
        "tun-ipv6", "ecdh-curve", "disable-occ", "allow-nonadmin", "allow-recursive-routing", "max-routes", "route-ipv6-gateway", "route-table", "ip-remote-hint",
        "echo", "parameter", "service", "mlock", "shaper", "passtos", "mark", "bind-dev", "preresolve", "tcp-queue-limit", "bcast-buffers", "tls-exit", "prng",
        "hash-size", "dhcp-internal", "dhcp-pre-release", "rdns-internal", "lladdr", "compat-names", "no-name-remapping", "http-proxy-retry", "auth-user-pass-optional",
        "management", "management-hold", "management-log-cache", "management-forget-disconnect", "management-signal", "management-up-down",
    ]
    private static let programs: Set<String> = [
        "up", "down", "route-up", "route-pre-down", "ipchange", "tls-verify", "tls-crypt-v2-verify", "auth-user-pass-verify", "client-connect", "client-crresponse", "client-disconnect",
        "learn-address", "plugin", "iproute", "dns-updown",
    ]
    /// Parts that a profile has inside it, between <name> and </name>.
    private static let inline: Set<String> = [
        "ca", "cert", "key", "extra-certs", "tls-auth", "tls-crypt", "tls-crypt-v2", "crl-verify", "peer-fingerprint", "pkcs12",
    ]

    // MARK: Reading

    public init(_ file: String) throws {
        guard file.utf8.count <= Self.mostRead else { throw Problem.tooLong }
        var all = file.replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n", omittingEmptySubsequences: false).map(String.init)[...]
        if let first = all.first, first.hasPrefix("\u{FEFF}") { all[all.startIndex] = String(first.dropFirst()) }
        var found: [Remote] = [], tcp = false, port = 1194, files: [String] = [], known = false
        // The ways to the server come first or last; `proto` and `port` count
        // for those that don't say it themselves.
        var ways: [(host: String, port: Int?, tcp: Bool?)] = []

        func protocolOf(_ s: String, _ option: String) throws -> Bool {
            switch s.lowercased() {
            case "udp", "udp4", "udp6": return false
            case "tcp", "tcp4", "tcp6", "tcp-client", "tcp4-client", "tcp6-client": return true
            default: throw Problem.unsupported(option + " " + s)
            }
        }
        func portOf(_ s: String, _ line: Int) throws -> Int {
            guard let p = Int(s), (1...65535).contains(p) else { throw Problem.badLine(line) }
            return p
        }
        func way(_ w: [String], _ line: Int) throws -> (host: String, port: Int?, tcp: Bool?) {
            guard (2...4).contains(w.count), ConnectService.isHost(w[1]) else { throw Problem.badLine(line) }
            return (w[1], try w.count > 2 ? portOf(w[2], line) : nil, try w.count > 3 ? protocolOf(w[3], "remote") : nil)
        }

        var i = all.startIndex
        while i < all.endIndex {
            let number = i + 1, raw = all[i].trimmingCharacters(in: .whitespaces)
            i += 1
            if raw.hasPrefix("<"), raw.hasSuffix(">"), !raw.hasPrefix("</") {
                let name = String(raw.dropFirst().dropLast()), end = "</" + name + ">"
                guard let stop = all[i...].firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == end }) else { throw Problem.badLine(number) }
                let body = Array(all[i..<stop])
                i = stop + 1
                if name == "connection" {
                    var one: (host: String, port: Int?, tcp: Bool?)?, p: Int?, t: Bool?
                    for (n, l) in body.enumerated() {
                        let w = try Self.words(l, number + 1 + n)
                        switch w.first {
                        case nil: continue
                        case "remote"?: one = try way(w, number + 1 + n)
                        case "proto"? where w.count == 2: t = try protocolOf(w[1], "proto")
                        case "port"? where w.count == 2, "rport"? where w.count == 2: p = try portOf(w[1], number + 1 + n)
                        case let o? where Self.ignored.contains(o) || Self.kept[o] != nil: continue
                        case let o?: throw Problem.unsupported(SafeText.line(o, limit: 40))
                        }
                    }
                    guard let one else { throw Problem.badLine(number) }
                    ways.append((one.host, one.port ?? p, one.tcp ?? t))
                    continue
                }
                if name == "auth-user-pass" { asksPassword = true; continue }
                guard Self.inline.contains(name) else { throw Problem.unsupported(SafeText.line("<\(name)>", limit: 40)) }
                guard !blocks.contains(where: { $0.name == name }) else { throw Problem.badLine(number) }
                // What stands around the certificate is for people to read.
                blocks.append((name, try Self.material(body, name)))
                continue
            }
            let w = try Self.words(raw, number)
            guard let option = w.first else { continue }
            switch option {
            case "remote": ways.append(try way(w, number))
            case "proto", "proto-force":
                guard w.count == 2 else { throw Problem.badLine(number) }
                tcp = try protocolOf(w[1], option)
            case "port", "rport":
                guard w.count == 2 else { throw Problem.badLine(number) }
                port = try portOf(w[1], number)
            case "auth-user-pass": asksPassword = true
            case "static-challenge":
                guard w.count >= 2 else { throw Problem.badLine(number) }
                codePrompt = SafeText.line(w[1], limit: 80)
            case "ncp-ciphers" where w.count == 2: lines.append(["data-ciphers", w[1]])
            case "ns-cert-type": lines.append(["remote-cert-tls", "server"])
            case "dev" where w.count > 1 && w[1].hasPrefix("tap"), "dev-type" where w.count > 1 && w[1] == "tap": throw Problem.unsupported("dev tap")
            case "comp-lzo" where w.count == 1 || w[1] != "no", "compress" where w.count > 1 && !["stub", "stub-v2", "migrate"].contains(w[1]):
                // The openvpn that Tunnels brings can't: compressing what is
                // then encrypted gives parts of it away.
                throw Problem.unsupported(option + (w.count > 1 ? " " + SafeText.line(w[1], limit: 20) : ""))
            case "dhcp-option":
                // Names are asked there, so the profile's own servers count.
                if w.count == 3, w[1] == "DNS", ConnectService.isIP(w[2]) { lines.append(w) }
            case let o where Self.programs.contains(o): throw Problem.runsPrograms(o)
            case let o where Self.inline.contains(o) && !(o == "peer-fingerprint" && w.count == 2 && w[1] != "[inline]"):
                files.append(o)
                // tls-auth ta.key 1
                if o == "tls-auth", w.count == 3 { lines.append(["key-direction", w[2]]) }
            case let o where Self.kept[o] != nil:
                guard Self.kept[o]!.contains(w.count - 1) else { throw Problem.badLine(number) }
                lines.append(w)
            case let o where Self.ignored.contains(o): break
            default: throw Problem.unsupported(SafeText.line(option, limit: 40))
            }
            known = true
        }
        for w in ways { found.append(Remote(host: w.host, port: w.port ?? port, tcp: w.tcp ?? tcp)) }
        guard known, !found.isEmpty else { throw Problem.notAProfile }
        for f in files where !blocks.contains(where: { $0.name == f }) { throw Problem.file(f) }
        let has = Set(blocks.map(\.name)), says = Set(lines.map { $0[0] })
        guard !has.isDisjoint(with: ["ca", "pkcs12", "peer-fingerprint"]) || says.contains("peer-fingerprint") else { throw Problem.noAuthority }
        guard asksPassword || has.contains("pkcs12") || (has.contains("cert") && has.contains("key")) else { throw Problem.file("key") }
        // Another client's certificate, from the same authority, must not be
        // able to stand in for the firewall.
        if says.isDisjoint(with: ["remote-cert-tls", "remote-cert-eku", "verify-x509-name", "peer-fingerprint"]), !has.contains("peer-fingerprint") {
            lines.append(["remote-cert-tls", "server"])
        }
        remotes = Array(found.prefix(16))
        guard text.utf8.count <= Self.mostKept else { throw Problem.tooLong }
    }

    /// The certificates and keys between two tags, without comments.
    private static func material(_ body: [String], _ name: String) throws -> String {
        let clean = body.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty && !$0.hasPrefix("#") }
        if clean.contains(where: { $0.contains("ENCRYPTED") }), name == "key" { throw Problem.lockedKey }
        guard clean.contains(where: { $0.hasPrefix("-----BEGIN") }) else {
            // Bare base64 or fingerprints.
            guard ["pkcs12", "peer-fingerprint"].contains(name), !clean.isEmpty,
                  clean.allSatisfy({ $0.utf8.allSatisfy { c in (0x30...0x3A).contains(c) || (0x41...0x5A).contains(c) || (0x61...0x7A).contains(c) || [0x2B, 0x2F, 0x3D].contains(c) } })
            else { throw Problem.unsupported("<\(name)>") }
            return clean.joined(separator: "\n")
        }
        var out: [String] = [], inside = false
        for l in clean {
            if l.hasPrefix("-----BEGIN") { inside = true }
            if inside {
                guard l.utf8.allSatisfy({ (0x20...0x7E).contains($0) }), !l.contains("<"), !l.contains(">") else { throw Problem.unsupported("<\(name)>") }
                out.append(l)
            }
            if l.hasPrefix("-----END") { inside = false }
        }
        return out.joined(separator: "\n")
    }

    /// A line's words, by openvpn's own rules: quotes, backslashes, and
    /// comments that start with # or ;.
    static func words(_ line: String, _ number: Int) throws -> [String] {
        enum Place { case between, word, double, single }
        var out: [String] = [], now = "", place = Place.between, escaped = false
        for c in line.unicodeScalars {
            guard c == "\t" || !(c.value < 0x20 || c.value == 0x7F) else { throw Problem.badLine(number) }
            if escaped { now.unicodeScalars.append(c); escaped = false; if place == .between { place = .word }; continue }
            if c == "\\", place != .single { escaped = true; continue }
            switch place {
            case .between:
                if c == " " || c == "\t" { continue }
                if c == "#" || c == ";" { return out }
                if c == "\"" { place = .double } else if c == "'" { place = .single } else { place = .word; now.unicodeScalars.append(c) }
            case .word:
                if c == " " || c == "\t" { out.append(now); now = ""; place = .between } else { now.unicodeScalars.append(c) }
            case .double, .single:
                if c == (place == .double ? "\"" : "'") { out.append(now); now = ""; place = .between } else { now.unicodeScalars.append(c) }
            }
        }
        guard !escaped, place == .between || place == .word else { throw Problem.badLine(number) }
        if place == .word { out.append(now) }
        guard out.count <= 32, out.first.map({ !$0.isEmpty && $0.utf8.allSatisfy { (0x30...0x39).contains($0) || (0x61...0x7A).contains($0) || (0x41...0x5A).contains($0) || $0 == 0x2D || $0 == 0x5F } }) ?? true
        else { throw Problem.badLine(number) }
        return out
    }

    // MARK: Writing

    private static func quoted(_ s: String) -> String {
        "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    /// The profile as Tunnels keeps it. It reads back as itself.
    public var text: String {
        var out = ["client", "dev tun"]
        out += remotes.map { "remote \($0.host) \($0.port) " + ($0.tcp ? "tcp-client" : "udp") }
        if asksPassword { out.append("auth-user-pass") }
        if let c = codePrompt { out.append("static-challenge \(Self.quoted(c)) 0") }
        out += lines.map { ([$0[0]] + $0.dropFirst().map(Self.quoted)).joined(separator: " ") }
        for b in blocks { out += ["<\(b.name)>", b.text, "</\(b.name)>"] }
        return out.joined(separator: "\n") + "\n"
    }

    public struct Login: Equatable, Sendable {
        public var user: String
        public var password: Secret
        /// The one-time code, when the profile asks for one by itself.
        public var code: Secret?
        public init(user: String, password: Secret, code: Secret? = nil) {
            self.user = user
            self.password = password
            self.code = code
        }
        /// Each is one line of what openvpn reads.
        var isValid: Bool {
            func one(_ d: Data) -> Bool { !d.isEmpty && d.count <= 512 && !d.contains { $0 < 0x20 || $0 == 0x7F } && String(data: d, encoding: .utf8) != nil }
            return one(Data(user.utf8)) && one(password.bytes) && code.map { one($0.bytes) } != false
                && !(user + "\n" + String(decoding: password.bytes, as: UTF8.self)).contains("</auth-user-pass>")
        }
    }

    /// What openvpn gets on its input: the profile with the login in it.
    func forOpenVPN(_ login: Login?) -> Secret? {
        guard asksPassword else { return Secret(Data(text.utf8)) }
        guard let login, login.isValid else { return nil }
        var out = Data(text.replacingOccurrences(of: "\nauth-user-pass\n", with: "\n").utf8)
        if let c = codePrompt {
            guard let code = login.code else { return nil }
            // As openvpn itself sends it when it asks at a terminal.
            out = Data(String(decoding: out, as: UTF8.self).replacingOccurrences(of: "\nstatic-challenge \(Self.quoted(c)) 0\n", with: "\n").utf8)
            out += Data("<auth-user-pass>\n\(login.user)\nSCRV1:\(login.password.bytes.base64EncodedString()):\(code.bytes.base64EncodedString())\n</auth-user-pass>\n".utf8)
        } else {
            out += Data("<auth-user-pass>\n\(login.user)\n".utf8) + login.password.bytes + Data("\n</auth-user-pass>\n".utf8)
        }
        return Secret(out)
    }
}
