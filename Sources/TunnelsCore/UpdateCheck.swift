import Foundation

/// "Is there a newer Tunnels?", shared by the Mac app and the Linux service.
///
/// It asks GitHub where `releases/latest` points (one HEAD request that
/// follows the redirect to `…/releases/tag/vX.Y.Z`), so it needs no API token
/// and no JSON, and never counts against the API's rate limit. Pre-releases
/// are never "latest", so test builds don't reach anyone. Nothing about you or
/// your tunnels is sent: it is the same request a browser makes for the
/// releases page.
///
/// On a Mac it reads `appcast.xml` in that release instead, as the app's own
/// updates do: a release only for Linux has a newer number, and there the
/// appcast still names the newest version for the Mac.
public enum UpdateCheck {
    public static let repository = "k4but0s4n/tunnels"
    /// The public half of the key that signs the Linux downloads (one
    /// "ssh-ed25519 AAAA…" line, the same as `release_key` in linux/get.sh).
    /// `tunnels update` installs nothing without a good signature: see
    /// docs/releasing.md.
    public static let releaseKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIKX6ni8NarWsTa+K2lQ4MWhKPNC69hpF7GmdxQvXhw1k"
    public static let releaseSigner = "release@tunnels"
    public static let releaseNamespace = "tunnels-release"
    public static var latestURL: URL { URL(string: "https://github.com/\(repository)/releases/latest")! }
    static var appcastURL: URL { latestURL.appendingPathComponent("download/appcast.xml") }
    /// How often the services check, at most.
    public static let interval: TimeInterval = 24 * 3600

    public static func releasePage(_ version: String) -> String {
        "https://github.com/\(repository)/releases/tag/v\(version)"
    }

    /// "https://github.com/…/releases/tag/v1.2.0" → "1.2.0".
    public static func version(fromReleaseURL url: String) -> String? {
        guard let r = url.range(of: "/releases/tag/") else { return nil }
        var tag = String(url[r.upperBound...])
        if let q = tag.firstIndex(where: { $0 == "?" || $0 == "#" || $0 == "/" }) { tag = String(tag[..<q]) }
        if tag.hasPrefix("v") { tag.removeFirst() }
        return SemanticVersion(tag) == nil ? nil : tag
    }

    /// The version an appcast offers: "…<sparkle:shortVersionString>1.2.0</…" → "1.2.0".
    public static func version(fromAppcast xml: String) -> String? {
        guard let open = xml.range(of: "<sparkle:shortVersionString>"),
              let close = xml.range(of: "</sparkle:shortVersionString>", range: open.upperBound..<xml.endIndex)
        else { return nil }
        let v = xml[open.upperBound..<close.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
        return SemanticVersion(v) == nil ? nil : v
    }

    /// True when `candidate` is a later version than `current`.
    public static func isNewer(_ candidate: String, than current: String) -> Bool {
        guard let a = SemanticVersion(candidate), let b = SemanticVersion(current) else { return false }
        return a > b
    }

    /// The latest version for this system, or nil when GitHub can't be reached.
    /// Blocks for up to `timeout` seconds; call it off the main thread.
    public static func fetchLatest(timeout: Int = 15) -> String? {
        #if os(Linux)
        // curl, through Spawn: Foundation's networking would add libcurl as
        // a dependency of the static binaries, and Process can hang in tunnelsd.
        guard let curl = Spawn.which("curl"),
              let out = Spawn.run(curl, ["-fsSLI", "-o", "/dev/null", "-w", "%{url_effective}",
                                         "--max-time", String(timeout), latestURL.absoluteString]),
              out.status == 0 else { return nil }
        return version(fromReleaseURL: out.stdout.trimmingCharacters(in: .whitespacesAndNewlines))
        #else
        let request = URLRequest(url: appcastURL, cachePolicy: .reloadIgnoringLocalCacheData,
                                 timeoutInterval: TimeInterval(timeout))
        final class Box: @unchecked Sendable { var xml: String? }
        let box = Box()
        let done = DispatchSemaphore(value: 0)
        URLSession.shared.dataTask(with: request) { data, response, _ in
            if (response as? HTTPURLResponse)?.statusCode == 200 { box.xml = data.map { String(decoding: $0, as: UTF8.self) } }
            done.signal()
        }.resume()
        guard done.wait(timeout: .now() + .seconds(timeout + 1)) == .success else { return nil }
        return box.xml.flatMap(version(fromAppcast:))
        #endif
    }
}

/// X.Y.Z with an optional "-beta.1"; a pre-release sorts before its release.
public struct SemanticVersion: Comparable, Sendable {
    public var major: Int, minor: Int, patch: Int
    public var prerelease: [String]

    public init?(_ s: String) {
        let main = s.split(separator: "-", maxSplits: 1)
        let parts = main.first.map { $0.split(separator: ".").map { Int($0) } } ?? []
        guard parts.count == 3, let a = parts[0], let b = parts[1], let c = parts[2] else { return nil }
        major = a; minor = b; patch = c
        prerelease = main.count > 1 ? main[1].split(separator: ".").map(String.init) : []
    }

    public static func < (l: SemanticVersion, r: SemanticVersion) -> Bool {
        if (l.major, l.minor, l.patch) != (r.major, r.minor, r.patch) {
            return (l.major, l.minor, l.patch) < (r.major, r.minor, r.patch)
        }
        if l.prerelease.isEmpty || r.prerelease.isEmpty { return !l.prerelease.isEmpty && r.prerelease.isEmpty }
        for (a, b) in zip(l.prerelease, r.prerelease) where a != b {
            if let x = Int(a), let y = Int(b) { return x < y }
            return a < b
        }
        return l.prerelease.count < r.prerelease.count
    }
}

/// What the last check found, in `update.json` beside the tunnel list, so a
/// check runs at most once a day and each new version is announced once.
public struct UpdateState: Codable, Equatable, Sendable {
    public var checkedAt: Date?
    /// The latest release when last checked.
    public var latest: String?
    /// The newest version a notification was sent for.
    public var notified: String?

    public init(checkedAt: Date? = nil, latest: String? = nil, notified: String? = nil) {
        self.checkedAt = checkedAt
        self.latest = latest
        self.notified = notified
    }

    public static var file: URL { AppPaths.directory.appendingPathComponent("update.json") }

    public static func load(from url: URL = file) -> UpdateState {
        guard let d = try? Data(contentsOf: url) else { return UpdateState() }
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        return (try? dec.decode(UpdateState.self, from: d)) ?? UpdateState()
    }

    public func save(to url: URL = file) {
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let d = try? enc.encode(self) { try? AppPaths.writePrivate(d, to: url) }
    }

    public func due(now: Date = Date()) -> Bool {
        guard let c = checkedAt else { return true }
        return now.timeIntervalSince(c) >= UpdateCheck.interval || c > now
    }

    /// The newer version to offer, if the last check found one.
    public func available(current: String = TunnelsVersion.string) -> String? {
        guard let l = latest, UpdateCheck.isNewer(l, than: current) else { return nil }
        return l
    }

    /// Records a check (`found` nil when it failed). Returns the version to
    /// notify about, once per version.
    public mutating func record(latest found: String?, now: Date = Date(),
                                current: String = TunnelsVersion.string) -> String? {
        // A failed check (offline, GitHub down) isn't counted, so the next
        // hourly look tries again instead of waiting a day.
        guard let found else { return nil }
        checkedAt = now
        latest = found
        guard UpdateCheck.isNewer(found, than: current), notified != found else { return nil }
        notified = found
        return found
    }
}
