import Foundation
#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif

/// An OpenVPN server that the person describes, instead of a profile that
/// they were given. It becomes the same kind of profile.
public struct VPNServer: Sendable {
    public enum Problem: Error, Equatable {
        case badServer, noCertificate, notACertificate, notAKey, notATLSKey, lockedKey
        /// The passphrase isn't right, or the file isn't a .p12.
        case lockedFile
        /// Nothing would say who the server is.
        case noAuthority
        /// No program here can open a .p12.
        case noOpenSSL
    }

    /// The person's certificate with its key, and who vouches for the server
    /// when the file says that too.
    public struct Identity: Equatable, Sendable {
        public var certificate: String, key: String, authority: String?
    }

    public enum TLSKey: String, CaseIterable, Sendable { case crypt = "tls-crypt", auth = "tls-auth" }
    /// What signs the packets under a tls-auth key.
    public static let digests = ["SHA1", "SHA256", "SHA512"]

    public var remote: VPNProfile.Remote
    public var asksPassword = true
    public var identity: Identity?
    public var authority: String?
    /// The server's own certificate, when no authority vouches for it.
    public var fingerprint: String?
    public var tlsKey: String?
    public var tlsUse = TLSKey.crypt
    public var digest = "SHA1"
    /// An older server with `comp-lzo no` puts one more byte before each
    /// packet. Without it here too, the connection is up and nothing answers.
    public var oldCompression = false

    public init(remote: VPNProfile.Remote) { self.remote = remote }

    /// "vpn.example.com", "vpn.example.com:1194", "[2001:db8::1]:1194"
    public init(_ text: String, port: Int = 1194, tcp: Bool = false) throws {
        var host = text.trimmingCharacters(in: .whitespaces), p = port
        if host.hasPrefix("["), let end = host.firstIndex(of: "]") {
            let rest = host[host.index(after: end)...]
            if !rest.isEmpty {
                guard rest.first == ":", let n = Int(rest.dropFirst()) else { throw Problem.badServer }
                p = n
            }
            host = String(host[..<end].dropFirst())
        } else if host.filter({ $0 == ":" }).count == 1, let colon = host.firstIndex(of: ":") {
            guard let n = Int(host[host.index(after: colon)...]) else { throw Problem.badServer }
            p = n
            host = String(host[..<colon])
        }
        guard ConnectService.isHost(host), (1...65535).contains(p) else { throw Problem.badServer }
        remote = .init(host: host, port: p, tcp: tcp)
    }

    /// Who the server is has to be asked first: nobody vouches for it yet.
    public var needsLook: Bool { fingerprint == nil && (authority ?? identity?.authority) == nil }

    /// The profile. Without an authority or a fingerprint it is one that no
    /// server fits, which is only good for asking who the server is.
    public func profile() throws -> VPNProfile {
        guard ConnectService.isHost(remote.host), (1...65535).contains(remote.port) else { throw Problem.badServer }
        guard asksPassword || identity != nil else { throw Problem.noCertificate }
        var out = ["client", "dev tun", "remote \(remote.host) \(remote.port) " + (remote.tcp ? "tcp-client" : "udp")]
        if asksPassword { out.append("auth-user-pass") }
        if oldCompression { out.append("comp-lzo no") }
        func block(_ name: String, _ text: String) { out += ["<\(name)>", text, "</\(name)>"] }
        if let f = fingerprint { out.append("peer-fingerprint " + f) }
        else if let ca = authority ?? identity?.authority { block("ca", ca) }
        else { out.append("peer-fingerprint " + Self.nobody) }
        if let i = identity {
            block("cert", i.certificate)
            block("key", i.key)
        }
        if let k = tlsKey {
            if k.contains("tls-crypt-v2 client key") { block("tls-crypt-v2", k) } else {
                if tlsUse == .auth {
                    guard Self.digests.contains(digest) else { throw Problem.notATLSKey }
                    out += ["key-direction 1", "auth " + digest]
                }
                block(tlsUse.rawValue, k)
            }
        }
        return try VPNProfile(out.joined(separator: "\n") + "\n")
    }
    static let nobody = Array(repeating: "00", count: 32).joined(separator: ":")

    /// "3F:9A:…", 32 of them.
    public static func isFingerprint(_ s: String) -> Bool {
        let p = s.split(separator: ":", omittingEmptySubsequences: false)
        return p.count == 32 && p.allSatisfy { $0.count == 2 && $0.utf8.allSatisfy { c in (0x30...0x39).contains(c) || (0x41...0x46).contains(c) || (0x61...0x66).contains(c) } }
    }

    // MARK: The files

    private static func parts(_ d: Data) -> [(kind: String, text: String)] {
        var out: [(String, String)] = [], kind: String?, lines: [String] = []
        for l in String(decoding: d, as: UTF8.self).components(separatedBy: .newlines).map({ $0.trimmingCharacters(in: .whitespaces) }) {
            if l.hasPrefix("-----BEGIN "), l.hasSuffix("-----") {
                kind = String(l.dropFirst(11).dropLast(5))
                lines = []
            }
            guard let k = kind else { continue }
            if !l.isEmpty { lines.append(l) }
            if l == "-----END \(k)-----" {
                out.append((k, lines.joined(separator: "\n")))
                kind = nil
            }
        }
        return out
    }

    /// The certificates in a file, as text or in the binary form (.cer).
    public static func certificates(_ d: Data) throws -> String {
        let c = parts(d).filter { $0.kind == "CERTIFICATE" }.map(\.text)
        if !c.isEmpty { return c.joined(separator: "\n") }
        guard d.starts(with: [0x30, 0x82]), d.count < 16_384 else { throw Problem.notACertificate }
        return "-----BEGIN CERTIFICATE-----\n" + d.base64EncodedString(options: [.lineLength64Characters, .endLineWithLineFeed]) + "\n-----END CERTIFICATE-----"
    }

    /// A certificate and its key, from the files that hold them.
    public static func identity(_ files: [Data]) throws -> Identity {
        let all = files.flatMap(parts)
        guard let key = all.first(where: { $0.kind.hasSuffix("PRIVATE KEY") }) else { throw Problem.notAKey }
        guard !key.kind.contains("ENCRYPTED"), !key.text.contains("ENCRYPTED") else { throw Problem.lockedKey }
        let c = all.filter { $0.kind == "CERTIFICATE" }.map(\.text)
        guard !c.isEmpty else { throw Problem.noCertificate }
        return Identity(certificate: c.joined(separator: "\n"), key: key.text, authority: nil)
    }

    public static func tlsKey(_ d: Data) throws -> String {
        guard let k = parts(d).first(where: { $0.kind == "OpenVPN Static key V1" || $0.kind == "OpenVPN tls-crypt-v2 client key" }) else { throw Problem.notATLSKey }
        return k.text
    }

    /// Whether a file has to be opened as a .p12, with its passphrase.
    public static func isP12(_ d: Data) -> Bool { d.first == 0x30 && parts(d).isEmpty }

    /// Opens a .p12 with this computer's openssl. The file goes in and the
    /// key comes out over pipes, so neither is written down; the passphrase is
    /// in that program's environment, which only this user can read.
    public static func openP12(_ d: Data, passphrase: Secret) throws -> Identity {
        guard let openssl = ["/usr/bin/openssl", "/usr/local/bin/openssl", "/bin/openssl"].first(where: FileManager.default.isExecutableFile) else { throw Problem.noOpenSSL }
        func run(_ more: [String]) -> Data? {
            let p = Process(), into = Pipe(), out = Pipe()
            p.executableURL = URL(fileURLWithPath: openssl)
            p.arguments = ["pkcs12", "-nodes", "-passin", "env:P12"] + more
            p.environment = ["PATH": "/usr/bin:/bin", "P12": String(decoding: passphrase.bytes, as: UTF8.self)]
            p.standardInput = into
            p.standardOutput = out
            p.standardError = FileHandle.nullDevice
            guard (try? p.run()) != nil else { return nil }
            DispatchQueue.global().async {
                // It may end before it has read everything.
                #if os(Linux)
                _ = signal(SIGPIPE, SIG_IGN)
                #else
                _ = fcntl(into.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
                #endif
                try? into.fileHandleForWriting.write(contentsOf: d)
                try? into.fileHandleForWriting.close()
            }
            let all = out.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            return p.terminationStatus == 0 ? all : nil
        }
        // Older files use ciphers that OpenSSL 3 has only with -legacy.
        for old in [[], ["-legacy"]] {
            guard let own = run(["-clcerts"] + old) else { continue }
            var i = try identity([own])
            i.authority = run(["-cacerts", "-nokeys"] + old).flatMap { try? certificates($0) }
            return i
        }
        throw Problem.lockedFile
    }
}

/// Where a service is, as a person writes it: "http://10.40.20.42:3000" for a
/// web page, "http://10.40.1.24:8080/admin/" when it isn't the first page
/// there, "192.168.1.20:22" for anything else.
public struct VPNAddress: Equatable, Sendable {
    public var host: String
    public var port: Int
    public var web: WebScheme
    /// "/admin/", and nil for the first page.
    public var page: String?

    /// Nil when it isn't an address with a port.
    public init?(_ text: String) {
        var s = Substring(text.trimmingCharacters(in: .whitespaces))
        web = .none
        for w in [WebScheme.http, .https] where s.lowercased().hasPrefix(w.rawValue + "://") {
            web = w
            s = s.dropFirst(w.rawValue.count + 3)
            let host = s.prefix { !"/?#".contains($0) }
            guard let page = Self.page(s[host.endIndex...]) else { return nil }
            self.page = page.isEmpty ? nil : page
            s = host
        }
        var p: Int? = web == .http ? 80 : web == .https ? 443 : nil
        if let colon = s.lastIndex(of: ":") {
            let digits = s[s.index(after: colon)...]
            guard !digits.isEmpty, digits.utf8.allSatisfy({ (0x30...0x39).contains($0) }) else { return nil }
            p = Int(digits)
            s = s[..<colon]
        }
        guard let p, (1...65535).contains(p), !s.contains(":"), ConnectService.isHost(String(s)) else { return nil }
        host = String(s)
        port = p
    }

    /// What follows the port, as a browser takes it. Empty for the first page,
    /// nil when it is too long.
    static func page(_ s: Substring) -> String? {
        guard !s.isEmpty, s != "/" else { return "" }
        let plain = CharacterSet(charactersIn: Unicode.Scalar(0x21)..."~").subtracting(CharacterSet(charactersIn: "\"<>\\^`{|}"))
        guard let p = ((s.hasPrefix("/") ? "" : "/") + s).addingPercentEncoding(withAllowedCharacters: plain), p.utf8.count <= 2048 else { return nil }
        return p
    }

    /// The way it is written, for there and for here.
    public static func text(_ host: String, _ port: Int, _ web: WebScheme?, page: String? = nil) -> String {
        guard let web, web != .none else { return "\(host):\(port)" }
        return "\(web.rawValue)://\(host):\(port)\(page ?? "")"
    }
}
