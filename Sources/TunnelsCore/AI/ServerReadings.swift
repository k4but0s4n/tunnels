import Foundation

/// What Tunnels read from a server, as the text that goes with a question from
/// the Servers page. Nothing else goes: no name, address, user or note.
///
/// A server chose the words in it, so each is held to plain letters and a
/// length. What isn't plain is left out, not repaired.
public enum ServerReadings {
    /// More would say little, and cost.
    static let most = 40

    /// `readAt`: nil when it is from now.
    public static func text(_ h: ServerHealth, kind: ProxmoxReading.Item.Kind? = nil, trend: HealthBook.Trend? = nil, readAt: Date? = nil, now: Date = Date()) -> String {
        var l: [String] = []
        switch kind {
        case .node?: l.append("What it is: a Proxmox node")
        case .machine?: l.append("What it is: a virtual machine on Proxmox")
        case .container?: l.append("What it is: a container on Proxmox")
        case .storage?: l.append("What it is: a storage on Proxmox")
        case nil: l.append("What it is: a server")
        }
        l.append("Read: " + (readAt.map { Wording.ago($0, now: now) } ?? "just now"))
        if let s = AITerminal.kind(h.system) { l.append("System: \(s)") }
        if let u = Wording.upFor(h) { l.append(u) }
        if let d = h.disk {
            let place = d.plainMount ?? "that isn't the main one", grew = Wording.diskTrend(trend).replacingOccurrences(of: "\u{a0}", with: " ")
            l.append("Disk \(place): \(d.percent)% full, \(Wording.gigabytes(d.freeKB)) of \(Wording.gigabytes(d.totalKB)) left." + (grew.isEmpty ? "" : " " + grew))
        }
        if let m = Wording.memoryLine(h), let p = h.memoryPercent {
            // Proxmox sees a machine from outside.
            l.append("Memory: \(m) in use, \(p)%" + (h.node == nil ? "" : ". This may count the file cache"))
        }
        if let v = Wording.loadLine(h) { l.append("Load: \(v)") } else if let c = h.cores { l.append("Cores: \(c)") }
        if let r = h.restartNeeded { l.append("Restart needed for updates: \(r ? "yes" : "no")") }
        if let all = h.containers {
            // Those with a problem first, in case there are too many.
            let named = (all.filter { $0.state != .running } + all.filter { $0.state == .running }).filter { ServerHealth.logCommand($0.name) != nil }
            let shown = named.prefix(most).map { "\($0.name) \($0.state == .running ? "running" : $0.state == .restarting ? "keeps restarting" : "unhealthy")" }
            l.append("Docker containers: " + (all.isEmpty ? "none" : shown.joined(separator: ", ") + (shown.count < all.count ? (shown.isEmpty ? "" : ", and ") + "\(all.count - shown.count) more" : "")))
        }
        return l.joined(separator: "\n")
    }

    /// Questions to press, that fit what was read.
    public static func questions(_ h: ServerHealth) -> [String] {
        var q: [String] = []
        if let d = h.disk, d.percent > HealthBook.diskFull { q.append("What can I do about the disk?") }
        if let c = h.restarting.first(where: { ServerHealth.logCommand($0) != nil }) { q.append("Why does \(c) keep restarting?") }
        if h.restartNeeded == true { q.append("Is it safe to restart?") }
        return q + ["How is it doing?", "What should I look at first?"].prefix(q.isEmpty ? 2 : 1)
    }
}
