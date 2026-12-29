import Foundation

/// How a server is doing: its fullest disk, memory, load, containers, and
/// whether it waits for a restart.
///
/// It is read with one fixed script that only reads, over a connection that
/// is already open (see `RemoteScript`): it never logs in and puts nothing on
/// the server. The answer is the server's, so every part of it is checked:
/// a number that makes no sense is left out, a name loses its hidden
/// characters, and nothing in it is ever run.
public struct ServerHealth: Codable, Equatable, Sendable {
    public struct Disk: Codable, Equatable, Sendable {
        /// "/", or where the fullest disk is mounted.
        public var mount: String
        public var totalKB: Int
        public var usedKB: Int
        public var freeKB: Int

        public init(mount: String, totalKB: Int, usedKB: Int, freeKB: Int) {
            self.mount = mount
            self.totalKB = totalKB
            self.usedKB = usedKB
            self.freeKB = freeKB
        }

        /// As `df` counts it: the space kept for root is neither used nor free.
        public var percent: Int { ServerHealth.percent(usedKB, of: usedKB + freeKB, up: true) }

        /// Where it is, when that is a plain path: only then does it become part
        /// of a command, or of a question to an AI.
        var plainMount: String? {
            let fine = mount.unicodeScalars.allSatisfy { CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789/_.-").contains($0) }
            return fine && mount.hasPrefix("/") && !mount.contains("..") && mount.count <= 100 ? mount : nil
        }
    }

    public struct Container: Codable, Equatable, Sendable {
        public enum State: String, Codable, Sendable { case running, restarting, unhealthy }
        public var name: String
        public var state: State
        public init(name: String, state: State) {
            self.name = name
            self.state = state
        }
    }

    /// "Debian 13"
    public var system: String?
    public var uptime: TimeInterval?
    public var disk: Disk?
    public var memoryTotalKB: Int?
    public var memoryUsedKB: Int?
    public var load: Double?
    public var cores: Int?
    /// Nil when the server doesn't say.
    public var restartNeeded: Bool?
    /// Those that run or try to; nil when there is no Docker to ask.
    public var containers: [Container]?
    /// For what Proxmox tells of (see `ProxmoxReading.Item.health`): whether
    /// it runs, and whether it is a node.
    public var up: Bool?
    public var node: Bool?

    public init(system: String? = nil, uptime: TimeInterval? = nil, disk: Disk? = nil, memoryTotalKB: Int? = nil,
                memoryUsedKB: Int? = nil, load: Double? = nil, cores: Int? = nil, restartNeeded: Bool? = nil,
                containers: [Container]? = nil, up: Bool? = nil, node: Bool? = nil) {
        self.system = system
        self.uptime = uptime
        self.disk = disk
        self.memoryTotalKB = memoryTotalKB
        self.memoryUsedKB = memoryUsedKB
        self.load = load
        self.cores = cores
        self.restartNeeded = restartNeeded
        self.containers = containers
        self.up = up
        self.node = node
    }

    public var memoryPercent: Int? {
        guard let t = memoryTotalKB, let u = memoryUsedKB else { return nil }
        return Self.percent(u, of: t, up: false)
    }

    public var restarting: [String] { (containers ?? []).filter { $0.state == .restarting }.map(\.name) }

    static func percent(_ part: Int, of whole: Int, up: Bool) -> Int {
        guard whole > 0 else { return 0 }
        let p = Double(part) / Double(whole) * 100
        return min(100, max(0, Int(up ? p.rounded(.up) : p.rounded())))
    }

    // MARK: Asking

    static let marker = "@@tunnels-health "

    /// Read by `sh` on the server. Fixed text: nothing goes in it. `df` looks
    /// at local disks only, since a network disk that is gone would hang it,
    /// and Docker gets a few seconds.
    public static let script = #"""
    LC_ALL=C; export LC_ALL
    PATH="$PATH:/usr/sbin:/sbin:/usr/local/bin:/opt/homebrew/bin"; export PATH
    say() { printf '@@tunnels-health %s\n' "$*"; }
    say begin
    if [ "$(uname -s)" = Darwin ]; then
      say "name macOS"
      say "version $(sw_vers -productVersion 2>/dev/null)"
      now=$(date +%s); at=$(sysctl -n kern.boottime 2>/dev/null | sed 's/^{ sec = \([0-9]*\).*/\1/')
      [ -z "$at" ] || say "uptime $((now - at))"
      say "load $(sysctl -n vm.loadavg 2>/dev/null | tr -d '{}')"
      say "cores $(sysctl -n hw.ncpu 2>/dev/null)"
      say "memory $(($(sysctl -n hw.memsize 2>/dev/null) / 1024))"
      vm_stat 2>/dev/null | awk '/page size of/ {p=$8} /^Pages active/ {a=$3} /^Pages wired/ {w=$4} /occupied by compressor/ {c=$5} END {if (p) printf "@@tunnels-health used %.0f\n", (a+w+c)*p/1024}'
    else
      say "name $(sed -n 's/^NAME=//p' /etc/os-release 2>/dev/null | head -n 1)"
      say "version $(sed -n 's/^VERSION_ID=//p' /etc/os-release 2>/dev/null | head -n 1)"
      say "uptime $(cut -d ' ' -f 1 /proc/uptime 2>/dev/null)"
      say "load $(cut -d ' ' -f 1 /proc/loadavg 2>/dev/null)"
      say "cores $(getconf _NPROCESSORS_ONLN 2>/dev/null || nproc 2>/dev/null)"
      awk '/^MemTotal:/ {t=$2} /^MemAvailable:/ {a=$2; h=1} END {if (t && h) printf "@@tunnels-health memory %.0f\n@@tunnels-health used %.0f\n", t, t-a}' /proc/meminfo 2>/dev/null
      if [ -e /run/reboot-required ] || [ -e /var/run/reboot-required ]; then say "restart yes"
      elif [ -d "/lib/modules/$(uname -r)" ]; then say "restart no"
      elif [ -n "$(ls -A /lib/modules 2>/dev/null)" ]; then say "restart yes"
      fi
    fi
    { df -Pkl 2>/dev/null || df -Pk / 2>/dev/null; } | head -n 200 | sed 's/^/@@tunnels-health disk /'
    if command -v docker >/dev/null 2>&1; then
      soon=; ! command -v timeout >/dev/null 2>&1 || soon="timeout 5"
      if list=$($soon docker ps --format '{{.Names}}|{{.Status}}' 2>/dev/null); then
        say docker
        printf '%s\n' "$list" | head -n 200 | sed 's/^/@@tunnels-health box /'
      fi
    fi
    say end
    exit 0

    """#

    /// The answer, or nil when it isn't one: a server with an unusual shell,
    /// or one that ended early.
    public static func parse(_ output: String) -> ServerHealth? {
        var h = ServerHealth()
        var begun = false, ended = false
        var name: String?, version: String?
        var disks: [Disk] = []
        for raw in output.split(whereSeparator: \.isNewline) where raw.hasPrefix(marker) {
            let line = raw.dropFirst(marker.count)
            let word = line.prefix { $0 != " " }
            let rest = String(line.dropFirst(word.count).drop { $0 == " " })
            if word == "begin" { begun = true; continue }
            guard begun, !ended else { continue }
            switch word {
            case "end": ended = true
            case "name": name = plain(rest, 40)
            case "version": version = plain(rest, 20)
            case "uptime": h.uptime = number(rest, 0...3_000_000_000)
            case "load": h.load = number(rest, 0...100_000)
            case "cores": h.cores = whole(rest, 1...100_000)
            case "memory": h.memoryTotalKB = whole(rest, 1...most)
            case "used": h.memoryUsedKB = whole(rest, 0...most)
            case "restart": h.restartNeeded = rest == "yes" ? true : rest == "no" ? false : nil
            case "disk": if let d = disk(rest) { disks.append(d) }
            case "docker": h.containers = h.containers ?? []
            case "box": if let c = container(rest), h.containers != nil, h.containers!.count < 200 { h.containers!.append(c) }
            default: break
            }
        }
        guard begun, ended else { return nil }
        h.system = [name, version].compactMap { $0 }.joined(separator: " ")
        if h.system?.isEmpty == true { h.system = nil }
        if let t = h.memoryTotalKB, let u = h.memoryUsedKB, u > t { h.memoryUsedKB = nil }
        h.disk = disks.max { ($0.percent, $1.mount == "/" ? 1 : 0) < ($1.percent, $0.mount == "/" ? 1 : 0) }
        return h
    }

    /// 1 EB in KB: more than that is no disk and no memory.
    private static let most = 1_000_000_000_000_000

    private static func whole(_ s: String, _ range: ClosedRange<Int>) -> Int? {
        guard let first = s.split(separator: " ").first, let n = Int(first), range.contains(n) else { return nil }
        return n
    }

    private static func number(_ s: String, _ range: ClosedRange<Double>) -> Double? {
        guard let first = s.split(separator: " ").first, first.allSatisfy({ $0.isASCII && ($0.isNumber || $0 == ".") }),
              let n = Double(first), n.isFinite, range.contains(n) else { return nil }
        return n
    }

    private static func plain(_ s: String, _ limit: Int) -> String? {
        let t = s.trimmingCharacters(in: CharacterSet(charactersIn: "\"' "))
        return ServerPorts.plainName(t).map { String($0.prefix(limit)) }
    }

    /// One line of `df -Pk`. Only disks that can fill up count: not a snap's
    /// or a CD's own image, which is always full, nor the parts of a Mac's
    /// disk that belong to the system.
    static func disk(_ line: String) -> Disk? {
        let f = line.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
        // A name with a space in it moves the numbers: find the "91%".
        guard let c = f.lastIndex(where: { $0.hasSuffix("%") && Int($0.dropLast()) != nil }), c >= 4, c + 1 < f.count,
              let total = Int(f[c - 3]), let used = Int(f[c - 2]), let free = Int(f[c - 1]),
              (1...most).contains(total), (0...total).contains(used), (0...total).contains(free), used + free > 0 else { return nil }
        let source = f[0]
        guard let mount = ServerPorts.plainName(f[(c + 1)...].joined(separator: " ")), mount.hasPrefix("/") else { return nil }
        if mount != "/" {
            guard source.hasPrefix("/dev/"), !source.hasPrefix("/dev/loop"), !source.hasPrefix("/dev/sr"), total >= 1_000_000 else { return nil }
            for own in ["/boot", "/etc/", "/snap", "/System/Volumes/", "/private/var/", "/Library/Developer/"]
            where mount.hasPrefix(own) && mount != "/System/Volumes/Data" { return nil }
        }
        return Disk(mount: mount == "/System/Volumes/Data" ? "/" : mount, totalKB: total, usedKB: used, freeKB: free)
    }

    /// "grafana|Restarting (1) 5 seconds ago"
    static func container(_ line: String) -> Container? {
        guard let bar = line.firstIndex(of: "|"), let name = ServerPorts.plainName(String(line[..<bar])) else { return nil }
        let status = line[line.index(after: bar)...].lowercased()
        return Container(name: String(name.prefix(60)), state: status.hasPrefix("restarting") ? .restarting : status.contains("(unhealthy)") ? .unhealthy : .running)
    }

    /// What to type to see what fills a disk. It only reads. A mount's name
    /// comes from the server, so one that isn't plain is left out of it.
    public static func spaceCommand(_ disk: Disk?) -> String {
        "du -xh -d 1 \(disk?.plainMount ?? "/") 2>/dev/null | sort -h | tail -n 15"
    }

    /// What to type to see how a server is. It only reads, and lists programs
    /// by name, without their arguments: those can have passwords in them. The
    /// disk is the one that the question is about.
    public static func lookCommand(_ h: ServerHealth) -> String {
        let mount = h.disk?.plainMount ?? "/"
        // On a Mac, / is only the system's own part. -c: names, not paths.
        return h.system?.hasPrefix("macOS") == true ? "uptime; df -h \(mount == "/" ? "/System/Volumes/Data" : mount); ps -Aco pid,%cpu,%mem,comm -r | head -n 12"
            : "uptime; free -h; df -h \(mount); ps -eo pid,%cpu,%mem,comm --sort=-%mem | head -n 12"
    }

    /// What to type to see why a container keeps restarting. Nil when its name
    /// isn't one that Docker gives.
    public static func logCommand(_ container: String) -> String? {
        let letters = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789"
        guard let first = container.first, letters.contains(first), container.count <= 60,
              container.allSatisfy({ (letters + "_.-").contains($0) }) else { return nil }
        return "docker logs --tail 100 \(container)"
    }
}

/// What Tunnels remembers of each server's health: the last reading, a week
/// of its disk, what to tell about, and what was told already.
public struct HealthBook: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, CaseIterable, Sendable, CodingKeyRepresentable { case disk, container, restart, offline, stopped }

    /// A disk's use at one time.
    public struct Sample: Codable, Equatable, Sendable {
        public var at: Date
        public var mount: String
        public var percent: Int
        public var usedKB: Int
        public var freeKB: Int
    }

    public struct Entry: Codable, Equatable, Sendable {
        public var latest: ServerHealth?
        public var readAt: Date?
        /// About one an hour, for a week, oldest first.
        public var samples: [Sample] = []
        /// What to tell about; what isn't here is as `usual` says.
        public var tells: [Kind: Bool] = [:]
        /// Told, and still so.
        public var told: Set<Kind> = []
        /// The containers seen restarting, and when last.
        var restarting: [String: Date] = [:]
        var restartingReads: [String: Int] = [:]
        /// The menu says nothing about it until then.
        public var quietUntil: Date?

        public func tells(_ k: Kind) -> Bool { tells[k] ?? (k != .restart && k != .stopped) }
    }

    public struct Alert: Equatable, Sendable {
        public var server: ServerKey
        public var kind: Kind
        public var detail: String?
    }

    /// Full enough to say so, and empty enough to be able to say it again.
    public static let diskFull = 85, diskFine = 80
    static let week: TimeInterval = 7 * 86_400
    static let most = 500

    private var servers: [String: Entry] = [:]

    public init() {}

    private static func key(_ s: ServerKey) -> String { "\(s.host):\(s.port)" }
    public subscript(_ s: ServerKey) -> Entry { servers[Self.key(s)] ?? Entry() }

    public mutating func setTells(_ on: Bool, _ k: Kind, for s: ServerKey) {
        servers[Self.key(s), default: Entry()].tells[k] = on
        if !on { servers[Self.key(s)]?.told.remove(k) }
    }

    public mutating func quiet(_ s: ServerKey, until: Date?) { servers[Self.key(s), default: Entry()].quietUntil = until }

    /// Servers that are gone from the list are forgotten.
    public mutating func keep(only list: [ServerKey]) {
        let kept = Set(list.map(Self.key))
        servers = servers.filter { kept.contains($0.key) }
    }

    /// Those that `belongs` says no to, and those not read for a week.
    public mutating func keep(now: Date, _ belongs: (String) -> Bool) {
        servers = servers.filter { belongs($0.key) && $0.value.readAt.map { now.timeIntervalSince($0) < Self.week } ?? true }
    }

    /// A new reading. Returns what the person hears about now: each thing
    /// once, until it has been fine again.
    public mutating func take(_ h: ServerHealth, from s: ServerKey, now: Date) -> [Alert] {
        guard servers[Self.key(s)] != nil || servers.count < Self.most else { return [] }
        var e = self[s]
        let was = e.latest?.up
        e.latest = h
        if h.node != nil, h.up == nil { e.latest?.up = was }
        e.readAt = now
        // Proxmox may not know the use of a machine's disk: its memory's week
        // instead, but not when only the last answers are missing.
        let had = e.samples.last.map { $0.mount != "memory" && now.timeIntervalSince($0.at) < 86_400 } ?? false
        let memory = h.node == nil || had ? nil : h.memoryTotalKB.flatMap { t in h.memoryUsedKB.map { ServerHealth.Disk(mount: "memory", totalKB: t, usedKB: $0, freeKB: t - $0) } }
        if let d = h.disk ?? memory {
            // Another disk is the fullest one now: another story.
            if let last = e.samples.last, last.mount != d.mount || last.at > now { e.samples = [] }
            if e.samples.last.map({ now.timeIntervalSince($0.at) >= 3_300 }) ?? true {
                e.samples.append(Sample(at: now, mount: d.mount, percent: d.percent, usedKB: d.usedKB, freeKB: d.freeKB))
            }
            e.samples.removeAll { now.timeIntervalSince($0.at) > Self.week + 3_600 }
        }
        // A container that restarts now and then between two readings: seen
        // twice within ten minutes it "keeps restarting".
        for n in h.restarting.prefix(50) {
            e.restarting[n] = now
            e.restartingReads[n, default: 0] += 1
        }
        for (n, at) in e.restarting where now.timeIntervalSince(at) > 600 {
            e.restarting[n] = nil
            e.restartingReads[n] = nil
        }

        var alerts: [Alert] = []
        func look(_ k: Kind, _ isSo: Bool, _ fine: Bool, _ detail: String?) {
            if isSo, e.tells(k), !e.told.contains(k) {
                e.told.insert(k)
                alerts.append(Alert(server: s, kind: k, detail: detail))
            } else if fine { e.told.remove(k) }
        }
        if let d = h.disk { look(.disk, d.percent > Self.diskFull, d.percent <= Self.diskFine, nil) }
        let loops = Self.keepsRestarting(e)
        look(.container, !loops.isEmpty, loops.isEmpty, loops.first)
        if let up = h.up { look(h.node == true ? .offline : .stopped, !up && was == true, up, nil) }
        if let r = h.restartNeeded { look(.restart, r, !r, nil) }
        servers[Self.key(s)] = e
        return alerts
    }

    private static func keepsRestarting(_ e: Entry) -> [String] { e.restartingReads.filter { $0.value >= 2 }.keys.sorted() }

    /// The containers that keep restarting.
    public func loops(_ s: ServerKey) -> [String] { Self.keepsRestarting(self[s]) }

    /// What is wrong with it now, the worst first, whether or not the person
    /// wants to be told.
    public func warnings(_ s: ServerKey) -> [Kind] {
        let e = self[s]
        guard let h = e.latest else { return [] }
        var out: [Kind] = []
        if h.node == true, h.up == false { out.append(.offline) }
        if let d = h.disk, d.percent > Self.diskFull { out.append(.disk) }
        if !Self.keepsRestarting(e).isEmpty { out.append(.container) }
        return out
    }

    /// In the menu: what the person wants to be told about, unless they said
    /// "tomorrow".
    public func menuWarnings(_ s: ServerKey, now: Date) -> [Kind] {
        let e = self[s]
        if let q = e.quietUntil, q > now { return [] }
        return warnings(s).filter(e.tells)
    }

    // MARK: The disk's week

    public struct Trend: Equatable, Sendable {
        /// The change in KB since the first sample, and how long ago that was.
        public var grewKB: Int
        public var over: TimeInterval
        /// Days until it is full if it goes on like this; nil when it isn't
        /// growing, or that is too far away to say.
        public var fullInDays: Int?
    }

    /// How the disk changed. Nil with less than a day of samples: too short
    /// to say anything.
    public func trend(_ s: ServerKey) -> Trend? {
        let e = self[s], l = e.samples
        guard let a = l.first, var b = l.last else { return nil }
        // A sample is kept about once an hour; the last reading is newer.
        if let d = e.latest?.disk, d.mount == b.mount, let at = e.readAt, at > b.at { b = Sample(at: at, mount: d.mount, percent: d.percent, usedKB: d.usedKB, freeKB: d.freeKB) }
        guard b.at.timeIntervalSince(a.at) >= 86_400 else { return nil }
        let grew = b.usedKB - a.usedKB, over = b.at.timeIntervalSince(a.at)
        var days: Int?
        if grew > 0, b.freeKB >= 0 {
            let d = Double(b.freeKB) / (Double(grew) / (over / 86_400))
            // Small changes are noise: only a real rate says "full in".
            if d.isFinite, d <= 60, Double(grew) >= Double(a.usedKB + a.freeKB) * 0.01 { days = max(1, Int(d.rounded())) }
        }
        return Trend(grewKB: grew, over: over, fullInDays: days)
    }

    /// The week is its memory's, for a machine whose disk isn't known.
    public func weekIsMemory(_ s: ServerKey) -> Bool { self[s].samples.last?.mount == "memory" }

    /// The highest use of each of the last seven days, oldest first; nil for
    /// a day without a reading.
    public func week(_ s: ServerKey, now: Date) -> [Int?] {
        (0..<7).map { i in
            let from = now.addingTimeInterval(Double(i - 7) * 86_400), to = from.addingTimeInterval(86_400)
            return self[s].samples.filter { $0.at > from && $0.at <= to }.map(\.percent).max()
        }
    }
}

/// `server-health.json`, beside the tunnel list. A file that can't be read is
/// started again: it holds nothing that can't be read from the servers.
public struct HealthStore: Sendable {
    public let url: URL
    public init(url: URL = AppPaths.directory.appendingPathComponent("server-health.json")) { self.url = url }

    public func load() -> HealthBook {
        guard let d = try? Data(contentsOf: url), d.count < 20_000_000 else { return HealthBook() }
        let j = JSONDecoder()
        j.dateDecodingStrategy = .secondsSince1970
        return (try? j.decode(HealthBook.self, from: d)) ?? HealthBook()
    }

    public func save(_ b: HealthBook) throws {
        let j = JSONEncoder()
        j.dateEncodingStrategy = .secondsSince1970
        j.outputFormatting = .sortedKeys
        try AppPaths.writePrivate(try j.encode(b), to: url)
    }
}

/// When each server is read: every minute while something is open to it, a
/// few at a time, and seldom when it doesn't answer the question.
public struct HealthRounds: Sendable {
    public static let every: TimeInterval = 60, seldom: TimeInterval = 1_800
    public static let atOnce = 4
    private var last: [ServerKey: Date] = [:]
    private var misses: [ServerKey: Int] = [:]
    private var busy: Set<ServerKey> = []

    public init() {}

    /// Those of `open` to read now.
    public mutating func due(_ open: [ServerKey], now: Date) -> [ServerKey] {
        var out: [ServerKey] = []
        for s in open where busy.count < Self.atOnce && !busy.contains(s) {
            let wait = misses[s, default: 0] >= 3 ? Self.seldom : Self.every
            // A second early rather than a tick late.
            if let l = last[s], now >= l, now.timeIntervalSince(l) < wait - 1 { continue }
            busy.insert(s)
            last[s] = now
            out.append(s)
        }
        return out
    }

    public mutating func done(_ s: ServerKey, answered: Bool) {
        busy.remove(s)
        misses[s] = answered ? 0 : misses[s, default: 0] + 1
    }

    /// Its connection is a new one: ask again as if for the first time.
    public mutating func forget(_ s: ServerKey) {
        misses[s] = nil
        last[s] = nil
    }
}

extension Wording {
    /// "7 GB", "1.8 GB", "640 MB".
    public static func gigabytes(_ kb: Int) -> String {
        let gb = Double(kb) / 1_048_576
        if gb >= 1_000 { return trimmed(gb / 1_024) + " TB" }
        if gb >= 1 { return trimmed(gb) + " GB" }
        return "\(max(0, kb / 1_024)) MB"
    }

    private static func trimmed(_ v: Double) -> String {
        if v >= 10 { return String(Int(v.rounded())) }
        let s = String(format: "%.1f", v)
        return s.hasSuffix(".0") ? String(s.dropLast(2)) : s
    }

    /// "Up 41 days"
    public static func upFor(_ h: ServerHealth) -> String? { h.uptime.map { "Up \(duration($0))" } }

    /// "5 of 8 GB"
    public static func memoryLine(_ h: ServerHealth) -> String? {
        guard let t = h.memoryTotalKB, let u = h.memoryUsedKB else { return nil }
        var a = gigabytes(u)
        let b = gigabytes(t)
        // "12 of 12 GB" would say that it is full.
        if a == b, a.hasSuffix(" GB"), t - u >= 52_429 { a = String(format: "%.1f GB", (Double(u) / 104_857.6).rounded(.down) / 10) }
        return (a.suffix(3) == b.suffix(3) ? String(a.dropLast(3)) : a) + " of " + b
    }

    /// "0.8, on 4 cores"
    public static func loadLine(_ h: ServerHealth) -> String? {
        guard let l = h.load else { return nil }
        return String(format: "%.1f", l) + (h.cores.map { ", on \($0) core\($0 == 1 ? "" : "s")" } ?? "")
    }

    /// "Debian 13, up 41 days"
    public static func systemLine(_ h: ServerHealth) -> String? {
        let parts = [h.system?.replacingOccurrences(of: " GNU/Linux", with: ""), h.uptime.map { "up \(duration($0))" }].compactMap { $0 }
        guard !parts.isEmpty else { return nil }
        let s = parts.joined(separator: ", ")
        return h.system == nil ? s.prefix(1).uppercased() + s.dropFirst() : s
    }

    /// "It grew by 6 GB in a week. At this rate it is full in about 8 days."
    public static func diskTrend(_ t: HealthBook.Trend?) -> String {
        guard let t, t.grewKB >= 102_400 else { return "" }
        let days = Int((t.over / 86_400).rounded())
        let s = "It grew by \(gigabytes(t.grewKB)) in \(days >= 7 ? "a week" : days == 1 ? "a day" : "\(days) days")."
        return s + (t.fullInDays.map { " At this rate it is full in about \($0)\u{a0}day\($0 == 1 ? "" : "s")." } ?? "")
    }

    /// The column in the table: "2 running", "grafana restarting", "None".
    public static func containersLine(_ h: ServerHealth, loops: [String]) -> String {
        if let n = loops.first { return loops.count == 1 ? "\(n) restarting" : "\(loops.count) restarting" }
        let n = (h.containers ?? []).count
        return n == 0 ? "None" : "\(n) running"
    }

    /// A notification about a server, in the person's own name for it.
    public static func health(_ a: HealthBook.Alert, name: String, _ h: ServerHealth) -> (title: String, body: String) {
        switch a.kind {
        case .disk:
            let d = h.disk
            return ("\(name): disk almost full", (d.map { "\($0.percent)% full, \(gigabytes($0.freeKB)) left. " } ?? "") + "Tells you once, not every minute.")
        case .container:
            return ("\(name): a container keeps restarting", "\(a.detail ?? "One") starts and stops again. Tells you once, not every minute.")
        case .restart:
            return ("\(name) needs a restart", "Its updates wait for one. Tunnels to it come back by themselves after.")
        case .offline: return ("\(name) is offline", "Proxmox says this node doesn\u{2019}t answer. Tells you once, not every minute.")
        case .stopped: return ("\(name) stopped", "Proxmox says it doesn\u{2019}t run any more. Tells you once, not every minute.")
        }
    }

    /// The menu's box about the servers that need a look: the first one's
    /// disk in full, the others in a line. `first` is the one the title is
    /// about. Nil when all is well.
    public static func healthMenu(_ list: [(name: String, kinds: [HealthBook.Kind], health: ServerHealth, loops: [String], trend: HealthBook.Trend?)])
        -> (title: String, body: String, first: Int)? {
        func short(_ i: Int, _ k: HealthBook.Kind) -> String {
            let s = list[i]
            return k == .offline ? "\(s.name) is offline" : k == .disk ? "\(s.name)’s disk is \(s.health.disk?.percent ?? 0)% full" : "\(s.loops.first ?? "a container") keeps restarting on \(s.name)"
        }
        var all: [(Int, HealthBook.Kind)] = []
        for (i, s) in list.enumerated() { for k in s.kinds { all.append((i, k)) } }
        func rank(_ k: HealthBook.Kind) -> Int { k == .offline ? 0 : k == .disk ? 1 : 2 }
        all.sort { (rank($0.1), $0.0) < (rank($1.1), $1.0) }
        guard let first = all.first else { return nil }
        let s = list[first.0]
        var body: [String] = []
        let title: String
        if first.1 == .offline {
            title = "\(s.name) is offline"
        } else if first.1 == .disk {
            title = "\(s.name): disk \(s.health.disk?.percent ?? 0)% full"
            if let d = s.trend?.fullInDays { body.append("Full in about \(d) day\(d == 1 ? "" : "s") at this rate.") }
            else if let d = s.health.disk { body.append("\(gigabytes(d.freeKB)) left.") }
        } else {
            title = "\(s.name): \(s.loops.first ?? "a container") keeps restarting"
        }
        let rest = all.dropFirst().prefix(2).map { short($0.0, $0.1) }
        if !rest.isEmpty { body.append((body.isEmpty ? "" : "Also: ") + rest.joined(separator: ", ") + (all.count > 3 ? ", and \(all.count - 3) more" : "") + ".") }
        return (title, body.joined(separator: " "), first.0)
    }

    /// "6 servers, 5 read just now"
    public static func serversLine(_ n: Int, read: Int) -> String {
        n == 0 ? "None yet" : "\(n) server\(n == 1 ? "" : "s")" + (read == 0 ? ", none read now" : ", \(read) read just now")
    }
    public static let healthNote = "Read every minute over the connection a tunnel or session already has open. No login is made for it, and nothing is installed on the server."
}

extension Wording {
    /// "2 min ago", "2 days ago", "yesterday": for a line with more room.
    public static func agoLong(_ date: Date, now: Date) -> String {
        let s = now.timeIntervalSince(date)
        if s < 60 { return "just now" }
        if s < 86_400 { return duration(s) + " ago" }
        let d = Int(s / 86_400)
        return d == 1 ? "yesterday" : "\(d) days ago"
    }
}
