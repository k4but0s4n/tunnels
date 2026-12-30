import Foundation

/// How a server is doing: its fullest disk, memory, load, containers, and
/// whether it waits for a restart.
///
/// It is read with one fixed script that only reads, over a connection that
/// is already open (see `RemoteScript`): it doesn't log in itself and puts
/// nothing on the server. Only a server that the person monitors has a
/// connection for it (see `Monitored`). The answer is the server's, so every part of it is checked:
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
    /// Docker's and Podman's, stopped ones too (see `Containers.swift`); nil
    /// when neither answered.
    public var containers: [Container]?
    /// Those that the login may not use, and those that didn't answer.
    public var refused: [Engine]?
    public var silent: [Engine]?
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
    /// and Docker and Podman get a few seconds each. A login that never used
    /// Podman isn't asked for its containers: Podman would make its folders.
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
    soon=; ! command -v timeout >/dev/null 2>&1 || soon="timeout 5"
    boxes() {
      f='{{.ID}}|{{.Names}}|{{.Image}}|{{.Status}}|{{.Ports}}'
      p='|{{json (.Label "com.docker.compose.project")}}'
      case $1 in podman) p='|{{json (index .Labels "com.docker.compose.project")}}' ;; esac
      list=$($soon "$1" ps -a --format "$f$p" 2>/dev/null) ||
        { [ $? != 124 ] && list=$($soon "$1" ps -a --format "$f" 2>/dev/null); } || return 1
      say "engine $1"
      [ -z "$list" ] || { printf '%s\n' "$list" | grep -e '|Up ' -e '|Restarting '; printf '%s\n' "$list" | grep -v -e '|Up ' -e '|Restarting '; } |
        head -n 200 | cut -c 1-700 | sed "s/^/@@tunnels-health box $1 /"
    }
    if command -v docker >/dev/null 2>&1; then
      case "$($soon docker --version 2>/dev/null)" in
        podman*) ;;
        *) boxes docker || if [ -S /var/run/docker.sock ] && [ ! -w /var/run/docker.sock ]; then say "refused docker"; else say "silent docker"; fi ;;
      esac
    fi
    own="$HOME/.local/share/containers"; [ "$(id -u)" != 0 ] || own=/var/lib/containers
    if [ -d "$own" ] && command -v podman >/dev/null 2>&1; then boxes podman || say "silent podman"; fi
    say end
    exit 0

    """#

    /// The answer, or nil when it isn't one: a server with an unusual shell,
    /// or one that ended early.
    public static func parse(_ output: String) -> ServerHealth? {
        var h = ServerHealth()
        var begun = false, ended = false
        var name: String?, version: String?
        var disks: [Disk] = [], boxes: [Container] = []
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
            case "engine": if Engine(rawValue: rest) != nil { h.containers = h.containers ?? [] }
            case "refused": if let e = Engine(rawValue: rest) { h.refused = [e] }
            case "silent": if let e = Engine(rawValue: rest), h.silent?.contains(e) != true { h.silent = (h.silent ?? []) + [e] }
            case "box": if let c = container(rest), h.containers != nil { boxes.append(c) }
            default: break
            }
        }
        guard begun, ended else { return nil }
        // A "docker" that speaks to Podman lists the same ones again.
        let podman = Set(boxes.filter { $0.engine == .podman && !$0.number.isEmpty }.map(\.number))
        var seen = Set<String>()
        for e in Engine.allCases { for c in boxes.filter({ $0.engine == e }).prefix(mostContainers) where (e == .podman || !podman.contains(c.number)) && seen.insert(c.id).inserted { h.containers!.append(c) } }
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

    /// What to type to see what fills a disk. It only reads. A mount's name
    /// comes from the server, so one that isn't plain is left out of it.
    public static func spaceCommand(_ disk: Disk?) -> String {
        "du -xh -d 1 \(disk?.plainMount ?? "/") 2>/dev/null | sort -h | tail -n 15"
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
        /// The containers whose own check fails, and in how many readings in a row.
        var unhealthy: [String: Int]?
        /// The menu says nothing about it until then.
        public var quietUntil: Date?
        /// The last reading that counted, with whether it ran then. Never saved.
        var step: Step?
        struct Step: Codable, Equatable, Sendable { var at: Date, up: Bool? }

        public func tells(_ k: Kind) -> Bool { tells[k] ?? (k != .restart && k != .stopped) }
    }

    public struct Alert: Equatable, Sendable {
        public var server: ServerKey
        public var kind: Kind
        public var detail: String?
        /// A container that runs, and whose own check fails.
        public var unhealthy = false
        public init(server: ServerKey, kind: Kind, detail: String?, unhealthy: Bool = false) { (self.server, self.kind, self.detail, self.unhealthy) = (server, kind, detail, unhealthy) }
    }

    /// A container that needs a look.
    public struct Trouble: Equatable, Sendable {
        public var name: String
        public var unhealthy: Bool
        public init(_ name: String, unhealthy: Bool = false) { (self.name, self.unhealthy) = (name, unhealthy) }
        public var words: String { "\(name) \(unhealthy ? "is unhealthy" : "keeps restarting")" }
    }

    /// Full enough to say so, and empty enough to be able to say it again.
    public static let diskFull = 85, diskFine = 80
    static let week: TimeInterval = 7 * 86_400
    /// While you look at a server it is read more often than each minute. Of
    /// those readings only one a minute counts for its week and for what to
    /// tell; the others change what is shown.
    static let stepEvery: TimeInterval = 59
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

    /// One that the person deleted: its week and what to tell about it too.
    public mutating func forget(_ s: ServerKey) { servers[Self.key(s)] = nil }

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
        let before = e.latest?.up
        e.latest = h
        if h.node != nil, h.up == nil { e.latest?.up = before }
        e.readAt = now
        if let last = e.step?.at, now >= last, now.timeIntervalSince(last) < Self.stepEvery {
            servers[Self.key(s)] = e
            return []
        }
        let was = e.step.map(\.up) ?? before
        e.step = .init(at: now, up: h.up ?? was)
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

        // Once can be a hiccup.
        if let all = h.containers {
            let was = e.unhealthy ?? [:]
            let now = all.filter { $0.state == .unhealthy }.prefix(50).map { ($0.name, min(was[$0.name, default: 0] + 1, 1_000)) }
            e.unhealthy = now.isEmpty ? nil : Dictionary(now, uniquingKeysWith: max)
        }

        var alerts: [Alert] = []
        func look(_ k: Kind, _ isSo: Bool, _ fine: Bool, _ detail: String?) {
            if isSo, e.tells(k), !e.told.contains(k) {
                e.told.insert(k)
                alerts.append(Alert(server: s, kind: k, detail: detail))
            } else if fine { e.told.remove(k) }
        }
        if let d = h.disk { look(.disk, d.percent > Self.diskFull, d.percent <= Self.diskFine, nil) }
        let bad = Self.troubles(e)
        look(.container, !bad.isEmpty, bad.isEmpty, bad.first?.name)
        if let i = alerts.firstIndex(where: { $0.kind == .container }) { alerts[i].unhealthy = bad[0].unhealthy }
        if let up = h.up { look(h.node == true ? .offline : .stopped, !up && was == true, up, nil) }
        if let r = h.restartNeeded { look(.restart, r, !r, nil) }
        servers[Self.key(s)] = e
        return alerts
    }

    private static func troubles(_ e: Entry) -> [Trouble] {
        let loops = e.restartingReads.filter { $0.value >= 2 }.keys.sorted()
        return loops.map { Trouble($0) } + (e.unhealthy ?? [:]).filter { $0.value >= 2 && !loops.contains($0.key) }.keys.sorted().map { Trouble($0, unhealthy: true) }
    }

    /// The containers that keep restarting, then those that are unhealthy.
    /// One that is fine again, or gone, isn't unhealthy any more, also before
    /// the next reading that counts.
    public func troubles(_ s: ServerKey) -> [Trouble] { Self.shown(self[s]) }

    private static func shown(_ e: Entry) -> [Trouble] {
        guard let now = e.latest?.containers else { return troubles(e) }
        return troubles(e).filter { t in !t.unhealthy || now.contains { $0.name == t.name && $0.state == .unhealthy } }
    }

    /// What is wrong with it now, the worst first, whether or not the person
    /// wants to be told.
    public func warnings(_ s: ServerKey) -> [Kind] {
        let e = self[s]
        guard let h = e.latest else { return [] }
        var out: [Kind] = []
        if h.node == true, h.up == false { out.append(.offline) }
        if let d = h.disk, d.percent > Self.diskFull { out.append(.disk) }
        if !Self.shown(e).isEmpty { out.append(.container) }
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

    /// As it is kept on disk: of a container only its name and state.
    var slim: HealthBook {
        var b = self
        b.servers = servers.mapValues { e in
            var e = e
            let kept = e.latest?.containers?.map { ServerHealth.Container(name: $0.name, state: $0.state, engine: $0.engine) }
            e.latest?.containers = kept
            // What the next start compares with is the last one that counted.
            if let up = e.step?.up { e.latest?.up = up }
            e.step = nil
            return e
        }
        return b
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
        try AppPaths.writePrivate(try j.encode(b.slim), to: url)
    }
}

/// How often each server is read: often while you look at it, every minute
/// while you don't.
public struct HealthPace: Equatable, Sendable {
    public static let fast: TimeInterval = 10, shown: TimeInterval = 30, usual: TimeInterval = 60, seldom: TimeInterval = 1_800
    /// So many are read fast at once, the picked one first.
    public static let mostFast = 4

    /// The Servers page is on screen.
    public var onScreen: Bool
    /// Low Power Mode.
    public var saving: Bool
    /// The picked server, and those whose containers are open.
    public private(set) var fast: Set<ServerKey>

    public init(onScreen: Bool = false, saving: Bool = false, picked: ServerKey? = nil, opened: [ServerKey] = []) {
        (self.onScreen, self.saving) = (onScreen, saving)
        var l = [picked].compactMap { $0 }
        for s in opened where !l.contains(s) { l.append(s) }
        fast = onScreen ? Set(l.prefix(Self.mostFast)) : []
    }

    /// Of a server that isn't looked at itself, and of a Proxmox server.
    public var others: TimeInterval { onScreen && !saving ? Self.shown : Self.usual }

    /// From the end of a reading to the next one. One that took long is left
    /// alone for longer, so that a weak server isn't kept busy by it.
    public func wait(_ s: ServerKey, misses: Int = 0, took: TimeInterval = 0) -> TimeInterval {
        let usual = misses >= 3 ? (onScreen ? Self.usual : Self.seldom) : fast.contains(s) ? (saving ? Self.shown : Self.fast) : others
        return Self.slower(usual, took: took)
    }

    public static func slower(_ wait: TimeInterval, took: TimeInterval) -> TimeInterval { took > 3 ? max(wait, took * 5) : wait }
}

/// When each server is read, over the connections that are open: never twice
/// at the same time, and only a few at once.
public struct HealthRounds: Sendable {
    public static let atOnce = 4
    private struct Last: Sendable { var began: Date, ended: Date, misses = 0 }
    private var last: [ServerKey: Last] = [:]
    private var busy: [ServerKey: Date] = [:]
    /// The person pressed Refresh then, and these aren't read since.
    private var asked: [ServerKey: Date] = [:]

    public init() {}

    public var isAsking: Bool { !asked.isEmpty }

    /// Those of `open` to read now. The ones you look at don't wait until
    /// others have answered.
    public mutating func due(_ open: [ServerKey], _ pace: HealthPace = HealthPace(), now: Date) -> [ServerKey] {
        if !asked.isEmpty { let there = Set(open); asked = asked.filter { there.contains($0.key) } }
        var out: [ServerKey] = [], room = Self.atOnce - busy.keys.filter { !pace.fast.contains($0) }.count
        for s in open where busy[s] == nil && isDue(s, pace, now) {
            if !pace.fast.contains(s) {
                guard room > 0 else { continue }
                room -= 1
            }
            busy[s] = now
            out.append(s)
        }
        return out
    }

    private func isDue(_ s: ServerKey, _ pace: HealthPace, _ now: Date) -> Bool {
        guard asked[s] == nil, let l = last[s], now >= l.ended else { return true }
        return now.timeIntervalSince(l.ended) >= pace.wait(s, misses: l.misses, took: l.ended.timeIntervalSince(l.began))
    }

    public mutating func done(_ s: ServerKey, answered: Bool, now: Date) {
        let began = busy.removeValue(forKey: s) ?? now
        // What was on its way when Refresh was pressed may be from before.
        if let a = asked[s], began >= a { asked[s] = nil }
        last[s] = Last(began: min(began, now), ended: now, misses: answered ? 0 : (last[s]?.misses ?? 0) + 1)
    }

    /// Its connection is a new one: ask again as if for the first time.
    public mutating func forget(_ s: ServerKey) { last[s] = nil }

    /// You look at them again: those that didn't answer get another chance.
    public mutating func forgive() { for s in last.keys { last[s]?.misses = 0 } }

    /// All of them now, whatever their pace.
    public mutating func askNow(_ open: [ServerKey], now: Date) {
        forgive()
        for s in open { asked[s] = now }
    }
}

/// Keeps the rows where they are while the pointer is over them: what is new
/// comes after its neighbour, and what is gone goes.
public enum HeldOrder {
    public static func keep<T, ID: Hashable>(_ new: [T], as old: [ID], id: (T) -> ID) -> [T] {
        let by = Dictionary(new.map { (id($0), $0) }, uniquingKeysWith: { a, _ in a })
        var out = old.filter { by[$0] != nil }
        let there = Set(out)
        var before: ID?
        for x in new.map(id) {
            if !there.contains(x) { out.insert(x, at: before.flatMap { out.firstIndex(of: $0) }.map { $0 + 1 } ?? 0) }
            before = x
        }
        return out.compactMap { by[$0] }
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

    /// A notification about a server, in the person's own name for it.
    public static func health(_ a: HealthBook.Alert, name: String, _ h: ServerHealth) -> (title: String, body: String) {
        switch a.kind {
        case .disk:
            let d = h.disk
            return ("\(name): disk almost full", (d.map { "\($0.percent)% full, \(gigabytes($0.freeKB)) left. " } ?? "") + "Tells you once, not every minute.")
        case .container:
            if a.unhealthy { return ("\(name): a container is unhealthy", "\(a.detail ?? "One") fails its own health check. Tells you once, not every minute.") }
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
    public static func healthMenu(_ list: [(name: String, kinds: [HealthBook.Kind], health: ServerHealth, troubles: [HealthBook.Trouble], trend: HealthBook.Trend?)])
        -> (title: String, body: String, first: Int)? {
        func short(_ i: Int, _ k: HealthBook.Kind) -> String {
            let s = list[i]
            return k == .offline ? "\(s.name) is offline" : k == .disk ? "\(s.name)’s disk is \(s.health.disk?.percent ?? 0)% full" : "\((s.troubles.first ?? .init("a container")).words) on \(s.name)"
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
            title = "\(s.name): \((s.troubles.first ?? .init("a container")).words)"
        }
        let rest = all.dropFirst().prefix(2).map { short($0.0, $0.1) }
        if !rest.isEmpty { body.append((body.isEmpty ? "" : "Also: ") + rest.joined(separator: ", ") + (all.count > 3 ? ", and \(all.count - 3) more" : "") + ".") }
        return (title, body.joined(separator: " "), first.0)
    }

    /// "6 servers, 5 read"
    public static func serversLine(_ n: Int, read: Int) -> String {
        n == 0 ? "None yet" : "\(n) server\(n == 1 ? "" : "s")" + (read == 0 ? ", none read now" : ", \(read) read")
    }
    public static let healthNote = "Read every 10 to 30 seconds while this page is on screen, and else every minute, over the connection a tunnel or session already has open, and over one of its own for servers you monitor. Nothing is installed on the server. " + containersNote
}

extension Wording {
    /// "Read 8 s ago", "Read 2 min ago". `spoken` doesn't change each second.
    public static func readAgo(_ at: Date, now: Date, spoken: Bool = false) -> String {
        let s = max(0, now.timeIntervalSince(at).rounded(.down))
        return spoken && s < 60 ? "Read less than a minute ago" : s < 86_400 ? "Read \(duration(s)) ago" : "Read \(agoLong(at, now: now))"
    }
    /// So old that something is in the way.
    public static func isOld(_ at: Date, now: Date) -> Bool { now.timeIntervalSince(at) > 120 }

    /// "2 min ago", "2 days ago", "yesterday": for a line with more room.
    public static func agoLong(_ date: Date, now: Date) -> String {
        let s = now.timeIntervalSince(date)
        if s < 60 { return "just now" }
        if s < 86_400 { return duration(s) + " ago" }
        let d = Int(s / 86_400)
        return d == 1 ? "yesterday" : "\(d) days ago"
    }
}
