import Foundation
import TunnelsCore
#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif

/// Runs `body` once, `delay` after the first of a burst of pokes.
final class Coalescer: @unchecked Sendable {
    private let delay: TimeInterval
    private let body: () -> Void
    private let queue = DispatchQueue(label: "tunnelsd.coalesce")
    private var pending = false

    init(delay: TimeInterval, _ body: @escaping () -> Void) {
        self.delay = delay
        self.body = body
    }

    func poke() {
        queue.async { [self] in
            guard !pending else { return }
            pending = true
            queue.asyncAfter(deadline: .now() + delay) { [self] in
                pending = false
                body()
            }
        }
    }
}

/// Is there a way out? True when the kernel has a default route (IPv4 or
/// IPv6) on an interface other than loopback. Told about every route and
/// address change over a netlink socket, so it reacts at once and never
/// polls.
final class NetworkWatcher: @unchecked Sendable {
    private let onChange: (Bool) -> Void
    private let queue = DispatchQueue(label: "tunnelsd.network")
    private var last: Bool
    private var pending = false

    init(onChange: @escaping (Bool) -> Void) {
        self.onChange = onChange
        last = Self.hasDefaultRoute()
    }

    var isOnline: Bool { queue.sync { last } }

    func start() {
        #if os(Linux)
        let fd = socket(AF_NETLINK, Int32(SOCK_RAW.rawValue) | Int32(SOCK_CLOEXEC.rawValue), 0 /* NETLINK_ROUTE */)
        guard fd >= 0 else {
            FileHandle.standardError.write(Data("Cannot watch the network (netlink): errno \(errno). Assuming online.\n".utf8))
            return
        }
        // struct sockaddr_nl { sa_family_t; unsigned short pad; u32 pid; u32 groups; }
        struct SockaddrNL { var family: UInt16; var pad: UInt16; var pid: UInt32; var groups: UInt32 }
        // RTMGRP_LINK | IPV4_IFADDR | IPV4_ROUTE | IPV6_IFADDR | IPV6_ROUTE
        var addr = SockaddrNL(family: UInt16(AF_NETLINK), pad: 0, pid: 0, groups: 0x1 | 0x10 | 0x40 | 0x100 | 0x400)
        let r = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<SockaddrNL>.size)) }
        }
        guard r == 0 else {
            close(fd)
            FileHandle.standardError.write(Data("Cannot watch the network (bind): errno \(errno). Assuming online.\n".utf8))
            return
        }
        let t = Thread { [self] in
            var buf = [UInt8](repeating: 0, count: 65536)
            while true {
                let n = recv(fd, &buf, buf.count, 0)
                if n < 0 && errno == EINTR { continue }
                if n < 0 && errno == ENOBUFS { changed(); continue } // missed some: just look again
                if n <= 0 { break }
                changed()
            }
        }
        t.name = "tunnelsd.netlink"
        t.start()
        #endif
    }

    /// A burst of route messages (Wi-Fi joining sends dozens) is looked at
    /// once, a second after it starts.
    private func changed() {
        queue.async { [self] in
            guard !pending else { return }
            pending = true
            queue.asyncAfter(deadline: .now() + 1) { [self] in
                pending = false
                let now = Self.hasDefaultRoute()
                guard now != last else { return }
                last = now
                onChange(now)
            }
        }
    }

    static func hasDefaultRoute() -> Bool {
        #if os(Linux)
        if let v4 = try? String(contentsOfFile: "/proc/net/route", encoding: .utf8) {
            for line in v4.split(separator: "\n").dropFirst() {
                let f = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
                // Iface Destination Gateway Flags …; RTF_UP = 1
                guard f.count > 3, f[0] != "lo", f[1] == "00000000", let flags = Int(f[3], radix: 16) else { continue }
                if flags & 0x1 != 0 { return true }
            }
        }
        if let v6 = try? String(contentsOfFile: "/proc/net/ipv6_route", encoding: .utf8) {
            for line in v6.split(separator: "\n") {
                let f = line.split(separator: " ", omittingEmptySubsequences: true)
                // dest prefix src srcprefix nexthop metric ref use flags iface
                guard f.count >= 10, f[9] != "lo", f[1] == "00", f[0] == "00000000000000000000000000000000",
                      let flags = Int(f[8], radix: 16) else { continue }
                // RTF_UP, and not a reject route.
                if flags & 0x1 != 0 && flags & 0x200 == 0 { return true }
            }
        }
        return false
        #else
        return true
        #endif
    }
}

/// Notices a resume from suspend: CLOCK_BOOTTIME keeps counting while the
/// machine sleeps, CLOCK_MONOTONIC does not. One cheap clock read every
/// 5 seconds, no process.
final class WakeWatcher: @unchecked Sendable {
    private let onWake: () -> Void
    private var timer: DispatchSourceTimer?
    private var lastBoot = 0.0
    private var lastMono = 0.0

    init(onWake: @escaping () -> Void) { self.onWake = onWake }

    static func seconds(_ clock: clockid_t) -> Double {
        var ts = timespec()
        clock_gettime(clock, &ts)
        return Double(ts.tv_sec) + Double(ts.tv_nsec) / 1e9
    }

    #if os(Linux)
    static let boottime = clockid_t(7) // CLOCK_BOOTTIME
    #else
    static let boottime = CLOCK_MONOTONIC_RAW
    #endif

    func start() {
        lastBoot = Self.seconds(Self.boottime)
        lastMono = Self.seconds(CLOCK_MONOTONIC)
        let t = DispatchSource.makeTimerSource(queue: DispatchQueue(label: "tunnelsd.wake"))
        t.schedule(deadline: .now() + 5, repeating: 5, leeway: .seconds(1))
        t.setEventHandler { [self] in
            let b = Self.seconds(Self.boottime), m = Self.seconds(CLOCK_MONOTONIC)
            let slept = (b - lastBoot) - (m - lastMono)
            lastBoot = b
            lastMono = m
            if slept > 3 { onWake() }
        }
        t.resume()
        timer = t
    }
}

/// Finds the pairing request that nobody was told about yet.
final class LastAsked: @unchecked Sendable {
    private let lock = NSLock()
    private var last: PairingRequest?
    func new(_ r: PairingRequest?) -> PairingRequest? {
        lock.withLock {
            defer { last = r }
            return r == last ? nil : r
        }
    }
}

final class Offered: @unchecked Sendable {
    private let lock = NSLock()
    private var news = OfferNews()
    func new(_ s: Incoming.Snapshot) -> [OfferNews.Item] { lock.withLock { news.new(s) } }
}

/// Desktop notifications. On Omarchy they go through
/// omarchy-notification-send, with Reconnect and Show log buttons; anywhere
/// else through notify-send.
final class Notifier: @unchecked Sendable {
    /// The `tunnels` command next to this program, for the buttons.
    let cli: String = {
        let me = URL(fileURLWithPath: Spawn.selfPath)
        let sibling = me.deletingLastPathComponent().appendingPathComponent("tunnels").path
        return access(sibling, X_OK) == 0 ? sibling : (Spawn.which("tunnels") ?? "tunnels")
    }()

    func send(_ n: Notice, tunnel: Tunnel? = nil) {
        // The window and `tunnels` have the new address; a notification can't
        // take the place of the last one here.
        if n.kind == .moved { return }
        let title = Self.text(n.title)
        // A locked key gets a button that asks for its passphrase, in place
        // of a command nobody can copy out of a notification.
        let locked = LinuxWindow.program != nil ? tunnel.flatMap { Wording.lockedKey(of: $0, said: n.body) } : nil
        let body = Self.text(locked.map { "Its key \(($0 as NSString).lastPathComponent) is locked. Unlock it to start the tunnel." } ?? n.body)
        let failed = title.hasSuffix(" stopped")
        // Settings → Notifications in the panel.
        let prefs = Preferences.load()
        if title.hasSuffix(" is back up") ? !prefs.notifyBack : !prefs.notifyStops { return }
        DispatchQueue.global().async { [cli] in
            if let omarchy = Spawn.which("omarchy-notification-send") {
                var args = ["--app-name", "Tunnels", "-u", failed ? "critical" : "normal", "-i", "network-transmit-receive", title, body]
                if let name = tunnel?.name {
                    let show = LinuxWindow.program == nil ? ["ui", "--select", "--with", name] : ["app", name]
                    args += locked != nil
                        ? ["--action", "Unlock key", cli, "app", "unlock:" + (tunnel?.id.uuidString ?? ""), "--action", "Show log", cli] + show
                        : failed
                        ? ["--action", "Reconnect", cli, "reconnect", "--action", "Show log", cli] + show
                        : ["--action", "Show", cli] + show
                }
                if Spawn.run(omarchy, args)?.status == 0 { return }
            }
            if let ns = Spawn.which("notify-send") {
                let words = ["-a", "Tunnels", "-u", failed ? "critical" : "normal"]
                // With the window installed a click opens that tunnel. The
                // shell waits for it, so this service doesn't have to.
                if let t = tunnel, LinuxWindow.program != nil,
                   Spawn.run("/bin/sh", ["-c", Self.waits, "sh", cli, t.id.uuidString, ns] + words
                       + ["-i", LinuxWindow.id, "-A", "default=Show", "-A", locked != nil ? "unlock=Unlock key" : failed ? "again=Reconnect" : "show=Show", title, body])?.status == 0 { return }
                _ = Spawn.run(ns, words + ["-i", "network-transmit-receive", title, body])
            }
        }
    }

    /// A computer used the invitation and waits for approval.
    func ask(_ r: PairingRequest) {
        question("\(SafeText.line(r.name)) wants to connect", "Compare the key on both screens, then approve it.", "connect:asks")
    }

    /// A paired computer asks to have a service used here.
    func offered(_ news: OfferNews.Item) {
        let w = Wording.offered(news)
        question(w.title, w.body, "connect:show", answer: "Show")
    }

    /// An AI agent waits for an answer. Pressing it opens the window on the
    /// question; the notification itself can't say yes.
    func ask(_ r: AgentGate.Request, tunnel: Tunnel?) {
        let title = Wording.agentTitle(r), window = LinuxWindow.program != nil
        question(title, Wording.agentQuestion(r) + " " + Wording.agentDetail(r, tunnel: tunnel) + (window ? "" : " To answer: tunnels agents"), "agent:" + r.id)
    }

    /// `what` tells the window which question to open.
    private func question(_ title: String, _ body: String, _ what: String, answer: String = "Answer") {
        let window = LinuxWindow.program != nil, title = Self.text(title), body = Self.text(body)
        DispatchQueue.global().async { [cli] in
            if let omarchy = Spawn.which("omarchy-notification-send"),
               Spawn.run(omarchy, ["--app-name", "Tunnels", "-u", "critical", "-i", "network-transmit-receive", title, body]
                   + (window ? ["--action", answer, cli, "app", what] : []))?.status == 0 { return }
            guard let ns = Spawn.which("notify-send") else { return }
            // As long as the question waits.
            let words = ["-a", "Tunnels", "-u", "critical", "-t", "120000"]
            if window, Spawn.run("/bin/sh", ["-c", Self.waits, "sh", cli, what, ns] + words
                + ["-i", LinuxWindow.id, "-A", "default=\(answer)", "-A", "show=\(answer)", title, body])?.status == 0 { return }
            _ = Spawn.run(ns, words + ["-i", "network-transmit-receive", title, body])
        }
    }

    /// A name from another computer must not be read as an option.
    static func text(_ s: String) -> String { s.hasPrefix("-") ? " " + s : s }

    /// $1 is `tunnels`, $2 the tunnel, the rest the notification.
    static let waits = """
    "$3" --help 2>/dev/null | grep -q -- --action || exit 1
    (cli=$1; id=$2; shift 2
     case $("$@") in
     again) "$cli" reconnect "$id" ;;
     unlock) "$cli" app "unlock:$id" ;;
     default | show) "$cli" app "$id" ;;
     esac) >/dev/null 2>&1 </dev/null &
    """

    /// "Tunnels 1.2.0 is available", once per version (UpdateState decides).
    func sendUpdate(_ version: String) {
        let title = "Tunnels \(version) is available"
        let body = "You have \(TunnelsVersion.string). Run tunnels update, or press Update."
        DispatchQueue.global().async { [cli] in
            if let omarchy = Spawn.which("omarchy-notification-send"),
               Spawn.run(omarchy, ["--app-name", "Tunnels", "-i", "system-software-update", title, body,
                                   "--action", "Update", cli, "update",
                                   "--action", "What's new", "xdg-open", UpdateCheck.releasePage(version)])?.status == 0 {
                return
            }
            if let ns = Spawn.which("notify-send") {
                _ = Spawn.run(ns, ["-a", "Tunnels", "-i", "system-software-update", title, body])
            }
        }
    }
}


/// Keeps the computer from going to sleep by itself while a port is shared,
/// if the person asked for it: systemd's inhibitor for being idle, which
/// hypridle, KDE and logind go by. Closing the lid or choosing Suspend still
/// works.
final class Awake {
    private var child: Process?
    private var hold: Pipe?
    private var next = Date.distantPast

    func keep(_ on: Bool) {
        if let c = child, !c.isRunning {
            // No logind here, or it said no: not every three seconds again.
            (child, hold, next) = (nil, nil, Date().addingTimeInterval(300))
        }
        guard on != (child != nil), !on || Date() >= next else { return }
        guard on else {
            // `cat` ends with its input, and the inhibitor with it; also when
            // tunnelsd itself is killed.
            try? hold?.fileHandleForWriting.close()
            child?.terminate()
            (child, hold, next) = (nil, nil, .distantPast)
            return
        }
        guard let path = Spawn.which("systemd-inhibit") else { return }
        let p = Process(), input = Pipe()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = ["--what=idle", "--mode=block", "--who=Tunnels", "--why=Sharing a port", "cat"]
        p.standardInput = input
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return }
        (child, hold) = (p, input)
    }
}
