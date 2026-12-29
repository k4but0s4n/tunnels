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
            let named = (all.filter(\.needsLook) + all.filter { $0.isUp && !$0.needsLook } + all.filter { !$0.isUp }).filter { $0.askName != nil }
            let shown = named.prefix(most).map { "\($0.name) \(words($0.state))" }
            let title = all.contains { $0.engine == .podman } ? all.contains { $0.engine == .docker } ? "Docker and Podman" : "Podman" : "Docker"
            l.append("\(title) containers: " + (all.isEmpty ? "none" : shown.joined(separator: ", ") + (shown.count < all.count ? (shown.isEmpty ? "" : ", and ") + "\(all.count - shown.count) more" : "")))
        }
        return l.joined(separator: "\n")
    }

    private static func words(_ s: ServerHealth.Container.State) -> String { s == .healthy ? "running" : s == .restarting ? "keeps restarting" : s.rawValue }

    /// The same for one container: nothing of its server.
    public static func text(_ c: ServerHealth.Container, _ u: ContainerUse?, readAt: Date? = nil, now: Date = Date()) -> String {
        var l = ["What it is: a \(c.engine.title) container" + (c.askName.map { " named \($0)" } ?? "")]
        l.append("Read: " + (readAt.map { Wording.ago($0, now: now) } ?? "just now"))
        if let i = c.plainImage { l.append("Image: \(i)") }
        l.append("State: \(c.state == .healthy ? "running, and its own health check is fine" : words(c.state))")
        if c.needsLook, let t = Wording.containerTrouble(c, u) { l.append(t.replacingOccurrences(of: " Its log says why.", with: "")) }
        // The numbers are Tunnels' own words. Names of a project stay here.
        for (k, v) in Wording.containerFacts(c, u) where !["Image", "Type", "Project"].contains(k) && !v.hasPrefix("Not read") { l.append("\(k): \(v.replacingOccurrences(of: "\n", with: "; "))") }
        return l.joined(separator: "\n")
    }

    public static func questions(_ c: ServerHealth.Container) -> [String] {
        switch c.state {
        case .restarting: return ["Why does it keep restarting?", "What should I look at first?"]
        case .unhealthy: return ["Why is it unhealthy?", "What should I look at first?"]
        case .stopped: return ["Why did it stop?", "What is it for?"]
        default: return ["How is it doing?", "What is it for?"]
        }
    }

    /// Questions to press, that fit what was read.
    public static func questions(_ h: ServerHealth) -> [String] {
        var q: [String] = []
        if let d = h.disk, d.percent > HealthBook.diskFull { q.append("What can I do about the disk?") }
        if let c = h.containers?.first(where: { $0.state == .restarting && $0.askName != nil }) { q.append("Why does \(c.name) keep restarting?") }
        else if let c = h.containers?.first(where: { $0.state == .unhealthy && $0.askName != nil }) { q.append("Why is \(c.name) unhealthy?") }
        if h.restartNeeded == true { q.append("Is it safe to restart?") }
        return q + ["How is it doing?", "What should I look at first?"].prefix(q.isEmpty ? 2 : 1)
    }
}
