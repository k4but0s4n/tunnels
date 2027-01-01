#if os(macOS)
import CryptoKit
import Darwin
import Foundation
import Security

/// tunnels-device on a Mac: the small program that makes a network device for
/// a whole network. Only an administrator may do that, so it is installed
/// once, with their approval: a copy that only root can change, which launchd
/// starts for each request on a socket that only this user can open. It also
/// leads all traffic there, sets the DNS and blocks what would leave outside
/// the tunnel, when the person wants that, and takes it all back at the end.
public struct VPNDevice {
    /// Goes up when Tunnels needs a newer one: it is then asked for again.
    static let version = 3

    public let bundleID: String
    /// The one in the app.
    let source: String
    let uid: uid_t
    let root: String
    /// Who signed Tunnels itself. Nil in a build that nobody signed.
    let team: String?

    public init(bundleID: String, source: String) { self.init(bundleID: bundleID, source: source, uid: getuid(), root: "", team: Self.ownTeam) }
    init(bundleID: String, source: String, uid: uid_t, root: String, team: String? = nil) {
        self.team = team
        self.bundleID = bundleID
        self.source = source
        self.uid = uid
        self.root = root
    }

    private static var ownTeam: String? {
        var code: SecCode?, file: SecStaticCode?, info: CFDictionary?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code, SecCodeCopyStaticCode(code, [], &file) == errSecSuccess, let file,
              SecCodeCopySigningInformation(file, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess else { return nil }
        return (info as? [String: Any])?[kSecCodeInfoTeamIdentifier as String] as? String
    }

    var label: String { "\(bundleID).device.\(uid)" }
    var program: String { "\(root)/Library/PrivilegedHelperTools/\(bundleID).device" }
    var plist: String { "\(root)/Library/LaunchDaemons/\(label).plist" }
    public var socket: String { "/var/run/\(label).sock" }

    var job: Data {
        let d: [String: Any] = [
            "Label": label,
            "ProgramArguments": [program, String(uid)],
            // launchd gives the program each connection as its input.
            "inetdCompatibility": ["Wait": false],
            "Sockets": ["Listeners": ["SockFamily": "Unix", "SockPathName": socket, "SockPathOwner": Int(uid), "SockPathMode": 0o600]],
            "AssociatedBundleIdentifiers": [bundleID],
            "TunnelsDeviceVersion": Self.version,
        ]
        return (try? PropertyListSerialization.data(fromPropertyList: d, format: .xml, options: 0)) ?? Data()
    }

    /// Installed by an administrator, for this user, and not an older one.
    public var isInstalled: Bool {
        func safe(_ path: String) -> Bool {
            var s = stat()
            return lstat(path, &s) == 0 && s.st_mode & S_IFMT == S_IFREG && s.st_mode & 0o022 == 0 && (s.st_uid == 0 || !root.isEmpty)
        }
        guard safe(program), safe(plist), let d = FileManager.default.contents(atPath: plist),
              let a = try? PropertyListSerialization.propertyList(from: d, format: nil) as? NSDictionary,
              let b = try? PropertyListSerialization.propertyList(from: job, format: nil) as? NSDictionary else { return false }
        return a == b
    }

    /// An older one is there, which has to be replaced.
    public var isOld: Bool { !isInstalled && FileManager.default.fileExists(atPath: plist) }

    private static func quoted(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }

    /// What root runs to install it. The copy is made first and then compared
    /// with what Tunnels read, so that it can't be swapped in between. It has
    /// to be signed by who signed Tunnels: another program of this user could
    /// have changed the one in the app before.
    public func installScript() throws -> String {
        guard Receiver.isOurs(source), let bytes = FileManager.default.contents(atPath: source) else { throw VPNNetworks.Problem.needsDevice }
        let sum = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        let q = Self.quoted
        let dir = "\(root)/Library/PrivilegedHelperTools"
        let signed = team.map { t in
            ["codesign --verify --strict -R \(q("=anchor apple generic and identifier \"\(bundleID).device\" and certificate leaf[subject.OU] = \"\(t)\"")) \"$T\""]
        } ?? []
        return ([
            "set -e", "export PATH=/usr/bin:/bin:/usr/sbin:/sbin", "umask 022",
            "mkdir -p \(q(dir))",
            "T=$(mktemp \(q(dir + "/.tunnels.XXXXXX")))", "trap 'rm -f \"$T\"' EXIT",
            "cat \(q(source)) > \"$T\"",
            "test \"$(shasum -a 256 < \"$T\" | cut -c1-64)\" = \(sum)",
        ] + signed + [
            "chmod 755 \"$T\"", "mv -f \"$T\" \(q(program))",
            "rm -f \(q(plist))",
            "printf %s \(job.base64EncodedString()) | base64 -d > \(q(plist))",
            "chmod 644 \(q(plist))",
            "launchctl bootout system/\(q(label)) 2>/dev/null || true",
            "launchctl bootstrap system \(q(plist))",
        ]).joined(separator: "\n")
    }

    /// Takes it away again. The program stays while another user has a job.
    public var removeScript: String {
        let q = Self.quoted
        return [
            "export PATH=/usr/bin:/bin:/usr/sbin:/sbin",
            "launchctl bootout system/\(q(label)) 2>/dev/null",
            "rm -f \(q(plist)) \(q(socket))",
            "ls \(q("\(root)/Library/LaunchDaemons/\(bundleID).device."))*.plist >/dev/null 2>&1 || rm -f \(q(program))",
            "true",
        ].joined(separator: "\n")
    }
}
#endif
