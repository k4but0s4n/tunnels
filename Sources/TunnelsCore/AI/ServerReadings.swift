import Foundation

/// A question names one server while another's readings would go with it.
/// Looked for on this computer only; nothing of it goes to an AI.
public enum OtherServer {
    /// The place in `others` of the first name that is in the question as a
    /// whole word, longest first. `own` is what belongs to the one asked
    /// about: its names, containers and projects, which don't count.
    public static func named(in question: String, own: [String], others: [String]) -> Int? {
        var text = Array(question.lowercased())
        func word(_ n: String) -> [Character]? { let c = Array(n.lowercased().trimmingCharacters(in: .whitespaces)); return c.count >= 3 ? c : nil }
        // "my web" is asked about: its "web" isn't the other one.
        for o in own.compactMap(word).sorted(by: { $0.count > $1.count }) { while let r = find(o, text) { text.replaceSubrange(r, with: [" "]) } }
        let mine = Set(own.compactMap(word))
        return others.enumerated().compactMap { i, n in word(n).map { (i, $0) } }.filter { !mine.contains($0.1) }
            .sorted { ($1.1.count, $0.0) < ($0.1.count, $1.0) }.first { find($0.1, text) != nil }?.0
    }

    private static func find(_ n: [Character], _ t: [Character]) -> Range<Int>? {
        guard !n.isEmpty, t.count >= n.count else { return nil }
        // "web" isn't in "web-1" or "web.log", but is in "web." and "web's".
        func joins(_ i: Int, _ step: Int) -> Bool {
            guard t.indices.contains(i) else { return false }
            if t[i].isLetter || t[i].isNumber || t[i] == "-" || t[i] == "_" { return true }
            return t[i] == "." && t.indices.contains(i + step) && (t[i + step].isLetter || t[i + step].isNumber)
        }
        return (0...(t.count - n.count)).first { i in t[i..<(i + n.count)].elementsEqual(n) && !joins(i - 1, -1) && !joins(i + n.count, 1) }.map { $0..<($0 + n.count) }
    }
}

/// What Tunnels read from a server, as the text that goes with a question from
/// the Servers page. Nothing else goes: no name, address, user or note.
///
/// A server chose the words in it, so each is held to plain letters and a
/// length. What isn't plain is left out, not repaired.
public enum ServerReadings {
    /// More would say little, and cost.
    static let most = 40

    /// `readAt`: nil when it is from now.
    public static func text(_ h: ServerHealth, kind: ProxmoxReading.Item.Kind? = nil, on: ProxmoxServer.Kind = .proxmox, trend: HealthBook.Trend? = nil, readAt: Date? = nil, now: Date = Date()) -> String {
        var l: [String] = []
        switch kind {
        case .node?: l.append("What it is: \(on == .esxi ? "an ESXi host" : "a Proxmox node")")
        case .machine?: l.append("What it is: a virtual machine on \(on.title)")
        case .container?: l.append("What it is: a container on \(on.title)")
        case .storage?: l.append("What it is: a storage on \(on.title)")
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
