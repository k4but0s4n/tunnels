import Foundation

// A VMware ESXi host's machines and datastores, read from its own API at
// /sdk. It shows beside Proxmox and as the same rows. What keeps it safe:
//
// - it only ever sends the requests in `ESXi.Ask`: log in, read, log out.
//   There is no way here to start, stop or change anything;
// - ESXi has no tokens, so it takes a user and a password. That user must not
//   be able to change anything: the host is asked for the user's role on all
//   that is read, each time, and any that is more than read isn't used;
// - the version is looked at before the password is sent, and the password
//   goes only to a host whose certificate is the one that was seen when it was
//   added, or that the system trusts;
// - after "wrong password" it isn't tried again by itself: ESXi locks a user
//   after a few wrong ones.

public enum ESXi {
    public static let port = 443
    /// 8.0 U3j. The offline bundle of the same update can show the second
    /// one (Broadcom KB 448722).
    static let leastBuild = 25_429_389, bundleBuild = 25_410_958
    public static let least = "8.0 U3j (build 25429389)"

    /// A user of the host, or of its domain: "tunnels", "me@lab.local", "LAB\me".
    static func isUser(_ u: String) -> Bool {
        (1...100).contains(u.utf8.count) && u.unicodeScalars.allSatisfy { $0.isASCII && ($0.properties.isAlphabetic || ("0"..."9").contains($0) || "._-@\\".unicodeScalars.contains($0)) }
    }
    public static func isPassword(_ p: String) -> Bool { (1...256).contains(p.utf8.count) && p.unicodeScalars.allSatisfy { $0.value >= 0x20 && $0.value != 0x7F } }

    /// What it says about itself before anyone logs in.
    public struct About: Equatable, Sendable {
        public var version: String, build: Int
        var root: String, properties: String, sessions: String, counters: String, roles: String

        /// Nil when it is new enough.
        public var problem: Proxmox.Problem? {
            let v = version.split(separator: ".").map { Int($0) ?? 0 } + [0, 0, 0]
            let now = (v[0], v[1], v[2])
            if now > (8, 0, 3) || now == (8, 0, 3) && (build >= ESXi.leastBuild || build == ESXi.bundleBuild) { return nil }
            return .old("ESXi \(ESXi.release(version)) (build \(build))")
        }
        public var system: String {
            [ESXi.leastBuild, ESXi.bundleBuild].contains(build) && version == "8.0.3" ? "ESXi 8.0 U3j, build \(build)" : "ESXi \(ESXi.release(version)), build \(build)"
        }
    }

    /// "8.0.3" is "8.0 U3" to everybody.
    static func release(_ v: String) -> String {
        let p = v.split(separator: ".")
        return p.count == 3 ? p[0] + "." + p[1] + (p[2] == "0" ? "" : " U" + p[2]) : v
    }

    /// All that is ever asked.
    public enum Ask: Sendable {
        case about
        case login(About, user: String, password: String)
        case logout(About)
        case everything(About)
        /// The numbers of the host's counters, and one of them now.
        case counters(About), load(About, host: String, counter: Int)
        /// The last hour of the host or a machine: what came in, and went out.
        case traffic(About, type: String, id: String, received: Int, sent: Int)
        /// What the host's own roles may do.
        case roles(About)

        var body: String {
            func this(_ type: String, _ id: String) -> String { "<_this type=\"\(type)\">\(id)</_this>" }
            /// Properties of the one object with this id.
            func one(_ a: About, _ type: String, _ id: String, _ path: String) -> String {
                "<RetrieveProperties xmlns=\"urn:vim25\">\(this("PropertyCollector", a.properties))<specSet><propSet><type>\(type)</type><pathSet>\(path)</pathSet></propSet><objectSet><obj type=\"\(type)\">\(id)</obj></objectSet></specSet></RetrieveProperties>"
            }
            switch self {
            case .about: return "<RetrieveServiceContent xmlns=\"urn:vim25\">\(this("ServiceInstance", "ServiceInstance"))</RetrieveServiceContent>"
            case .login(let a, let user, let password): return "<Login xmlns=\"urn:vim25\">\(this("SessionManager", a.sessions))<userName>\(ESXi.escaped(user))</userName><password>\(ESXi.escaped(password))</password></Login>"
            case .logout(let a): return "<Logout xmlns=\"urn:vim25\">\(this("SessionManager", a.sessions))</Logout>"
            case .counters(let a): return one(a, "PerformanceManager", a.counters, "perfCounter")
            case .roles(let a): return one(a, "AuthorizationManager", a.roles, "roleList")
            case .load(let a, let host, let n):
                return "<QueryPerf xmlns=\"urn:vim25\">\(this("PerformanceManager", a.counters))<querySpec><entity type=\"HostSystem\">\(host)</entity><maxSample>1</maxSample><metricId><counterId>\(n)</counterId><instance></instance></metricId><intervalId>20</intervalId><format>normal</format></querySpec></QueryPerf>"
            case .traffic(let a, let type, let id, let received, let sent):
                let ids = [received, sent].map { "<metricId><counterId>\($0)</counterId><instance></instance></metricId>" }.joined()
                return "<QueryPerf xmlns=\"urn:vim25\">\(this("PerformanceManager", a.counters))<querySpec><entity type=\"\(type)\">\(id)</entity><maxSample>180</maxSample>\(ids)<intervalId>20</intervalId><format>normal</format></querySpec></QueryPerf>"
            case .everything(let a):
                let sets = ESXi.properties.map { "<propSet><type>\($0.type)</type>" + $0.paths.map { "<pathSet>\($0)</pathSet>" }.joined() + "</propSet>" }.joined()
                let ways = [("Folder", "childEntity"), ("Datacenter", "vmFolder"), ("Datacenter", "hostFolder"), ("Datacenter", "datastore"),
                            ("ComputeResource", "host"), ("ComputeResource", "resourcePool"), ("ResourcePool", "resourcePool")]
                let names = ways.map { "<selectSet><name>\($0.0)-\($0.1)</name></selectSet>" }.joined()
                let select = ways.map { "<selectSet xsi:type=\"TraversalSpec\"><name>\($0.0)-\($0.1)</name><type>\($0.0)</type><path>\($0.1)</path><skip>false</skip>\(names)</selectSet>" }.joined()
                return "<RetrieveProperties xmlns=\"urn:vim25\">\(this("PropertyCollector", a.properties))<specSet>\(sets)<objectSet><obj type=\"Folder\">\(a.root)</obj><skip>false</skip>\(select)</objectSet></specSet></RetrieveProperties>"
            }
        }

        /// The first question is one that an old host understands too.
        var version: String { if case .about = self { return "6.0" }; return "8.0.3.0" }
    }

    /// A machine's notes and settings aren't asked for.
    static let properties: [(type: String, paths: [String])] = [
        ("Folder", ["effectiveRole"]), ("Datacenter", ["effectiveRole"]), ("ComputeResource", ["effectiveRole"]), ("ResourcePool", ["effectiveRole"]),
        ("HostSystem", ["effectiveRole", "runtime.connectionState", "summary.hardware.numCpuCores", "summary.hardware.cpuMhz", "summary.hardware.memorySize", "summary.quickStats", "config.network.vnic"]),
        ("VirtualMachine", ["effectiveRole", "name", "runtime.powerState", "runtime.maxCpuUsage", "summary.quickStats", "summary.config.template", "summary.config.numCpu",
                            "summary.config.memorySizeMB", "summary.config.guestFullName", "summary.storage", "guest.guestFullName", "guest.disk", "guest.net", "guest.toolsRunningStatus"]),
        ("Datastore", ["effectiveRole", "summary.name", "summary.url", "summary.type", "summary.accessible", "summary.capacity", "summary.freeSpace"]),
    ]

    static func escaped(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
    }

    /// The host's word, which goes into later requests.
    private static func isPlain(_ s: String, _ most: Int = 100) -> Bool {
        (1...most).contains(s.utf8.count) && s.utf8.allSatisfy { (0x30...0x39).contains($0) || (0x41...0x5A).contains($0) || (0x61...0x7A).contains($0) || $0 == 0x2D || $0 == 0x5F }
    }

    /// The whole request. Nil when anything in it isn't plain.
    public static func request(_ s: ProxmoxServer, _ a: Ask, session: String?) -> Data? {
        guard s.kind == .esxi, s.problem == nil, session.map({ isPlain($0) }) ?? true else { return nil }
        if case .login(_, let user, let password) = a, !isUser(user) || !isPassword(password) { return nil }
        if case .traffic(_, let type, let id, _, _) = a, !["HostSystem", "VirtualMachine"].contains(type) || !isPlain(id) { return nil }
        let body = "<?xml version=\"1.0\" encoding=\"UTF-8\"?><soapenv:Envelope xmlns:soapenv=\"http://schemas.xmlsoap.org/soap/envelope/\" xmlns:xsi=\"http://www.w3.org/2001/XMLSchema-instance\"><soapenv:Body>\(a.body)</soapenv:Body></soapenv:Envelope>"
        let host = s.host.contains(":") ? "[\(s.host)]" : s.host
        return Data(("POST /sdk HTTP/1.1\r\nHost: \(host):\(s.port)\r\n" + (session.map { "Cookie: vmware_soap_session=\"\($0)\"\r\n" } ?? "")
            + "SOAPAction: \"urn:vim25/\(a.version)\"\r\nContent-Type: text/xml; charset=utf-8\r\nContent-Length: \(body.utf8.count)\r\nUser-Agent: Tunnels\r\nConnection: close\r\n\r\n" + body).utf8)
    }

    public static func reply(_ raw: Data) -> (status: Int, body: Data, session: String?)? { Proxmox.reply(raw).map { ($0.status, $0.body, session($0.head)) } }

    /// The session in its cookie, which isn't kept in any file.
    static func session(_ h: HTTPHead) -> String? {
        for c in h.headers where c.name.lowercased() == "set-cookie" {
            let first = c.value.split(separator: ";").first.map(String.init) ?? ""
            guard first.hasPrefix("vmware_soap_session=") else { continue }
            let v = first.dropFirst("vmware_soap_session=".count).trimmingCharacters(in: CharacterSet(charactersIn: "\" "))
            return isPlain(v) ? v : nil
        }
        return nil
    }
}

extension ProxmoxServer.Kind {
    public var title: String { self == .esxi ? "ESXi" : "Proxmox" }
    /// What one machine that runs the others is called there.
    public var host: String { self == .esxi ? "host" : "node" }
    public var port: Int { self == .esxi ? ESXi.port : 8006 }
}

#if canImport(Darwin)
extension ESXi {
    // MARK: What it answers

    /// An element of an answer.
    final class Part {
        let name: String, type: String?
        var text = "", parts: [Part] = []
        init(_ name: String, _ type: String?) { (self.name, self.type) = (name, type) }
        subscript(_ n: String) -> Part? { parts.first { $0.name == n } }
        func all(_ n: String) -> [Part] { parts.filter { $0.name == n } }
        /// What a machine or a disk is called: only text, on one line.
        func word(_ most: Int = 60) -> String { SafeText.line(text, limit: most) }
        var number: Double? { Double(text.trimmingCharacters(in: .whitespacesAndNewlines)) }
        func whole(_ most: Double) -> Int? { number.flatMap { Proxmox.whole($0, most) } }
    }

    private final class Reader: NSObject, XMLParserDelegate {
        let top = Part("", nil)
        lazy var open = [top]
        var count = 0
        func parser(_ p: XMLParser, didStartElement n: String, namespaceURI: String?, qualifiedName: String?, attributes a: [String: String] = [:]) {
            count += 1
            guard open.count < 60, count <= 400_000 else { return p.abortParsing() }
            let e = Part(n.split(separator: ":").last.map(String.init) ?? n, a["type"] ?? a["xsi:type"])
            open[open.count - 1].parts.append(e)
            open.append(e)
        }
        func parser(_ p: XMLParser, didEndElement n: String, namespaceURI: String?, qualifiedName: String?) { if open.count > 1 { open.removeLast() } }
        func parser(_ p: XMLParser, foundCharacters s: String) { open[open.count - 1].text += s }
    }

    /// Only UTF-8, and read as that whatever it says of itself: in another
    /// encoding the look for "<!" would find nothing.
    private static func utf8(_ d: Data) -> Data? {
        guard !d.contains(0), let t = String(data: d, encoding: .utf8) else { return nil }
        let l = t.drop { $0.isWhitespace || $0 == "\u{FEFF}" }
        guard l.hasPrefix("<?xml") else { return Data(l.utf8) }
        return l.range(of: "?>").map { Data(l[$0.upperBound...].utf8) }
    }

    /// The part inside the envelope. Nil unless it is one whole answer.
    static func body(_ d: Data) -> Part? {
        // An answer never defines anything of its own.
        guard d.count <= Proxmox.mostBytes, d.range(of: Data("<!".utf8)) == nil, let plain = utf8(d) else { return nil }
        let p = XMLParser(data: plain), r = Reader()
        p.delegate = r
        p.shouldResolveExternalEntities = false
        return p.parse() ? r.top["Envelope"]?["Body"]?.parts.first : nil
    }

    public enum Answer {
        case ok(Data)
        /// The session is over, or was never there.
        case loggedOut
        case no(Proxmox.Problem)
    }

    public static func check(status: Int, _ d: Data) -> Answer {
        if status == 200 { return .ok(d) }
        guard status == 500, let f = body(d), f.name == "Fault" else { return .no(status == 401 || status == 403 ? .refused : .strange) }
        let why = f["detail"]?.parts.first.map { $0.type.map { $0.split(separator: ":").last.map(String.init) ?? $0 } ?? $0.name } ?? ""
        switch why.hasSuffix("Fault") ? String(why.dropLast(5)) : why {
        case "NotAuthenticated": return .loggedOut
        case "InvalidLogin", "InvalidLocale", "NoClientCertificate", "PasswordExpired": return .no(.refused)
        case "NoPermission": return .no(.nothing)
        default: return .no(.strange)
        }
    }

    public static func about(_ d: Data) -> Result<About, Proxmox.Problem> {
        guard let r = body(d)?["returnval"], let a = r["about"], let version = a["version"]?.word(20), let build = a["build"]?.whole(1e12) else { return .failure(.strange) }
        if a["apiType"]?.text == "VirtualCenter" { return .failure(.center) }
        guard a["apiType"]?.text == "HostAgent", version.allSatisfy({ $0.isASCII && ($0.isNumber || $0 == ".") }) else { return .failure(.strange) }
        func id(_ n: String) -> String? { r[n].map(\.text).flatMap { isPlain($0) ? $0 : nil } }
        guard let root = id("rootFolder"), let properties = id("propertyCollector"), let sessions = id("sessionManager"), let counters = id("perfManager"), let roles = id("authorizationManager") else { return .failure(.strange) }
        return .success(About(version: version, build: build, root: root, properties: properties, sessions: sessions, counters: counters, roles: roles))
    }

    private struct Object { var type: String, id: String, values: [String: Part] }

    private static func objects(_ d: Data) -> [Object]? {
        guard let b = body(d), b.name == "RetrievePropertiesResponse" else { return nil }
        return b.all("returnval").prefix(Proxmox.mostItems * 2).compactMap { o in
            guard let obj = o["obj"], let type = obj.type, isPlain(obj.text) else { return nil }
            return Object(type: type, id: obj.text, values: Dictionary(o.all("propSet").compactMap { p in p["name"].flatMap { n in p["val"].map { (n.text, $0) } } }, uniquingKeysWith: { a, _ in a }))
        }
    }

    /// The roles that every ESXi has and that only read: no access, anonymous,
    /// view, read-only. Administrator is -1.
    private static let reading: Set<Int> = [-5, -4, -3, -2]

    /// What the login is on all that was read. Each has to say so.
    public enum Roles: Equatable, Sendable { case onlyRead, unknown([Int]), no(Proxmox.Problem) }
    public static func roles(_ d: Data) -> Roles {
        guard let l = objects(d) else { return .no(.strange) }
        guard l.contains(where: { $0.type == "HostSystem" }) else { return .no(.nothing) }
        var all = Set<Int>()
        for o in l {
            guard let r = o.values["effectiveRole"]?.all("int").map({ Int($0.text) }), !r.isEmpty, !r.contains(nil) else { return .no(.tooMuch([])) }
            all.formUnion(r.compactMap { $0 })
        }
        let more = all.subtracting(reading)
        // The other ones of its own are never only for reading.
        if more.contains(where: { $0 < 0 }) { return .no(.tooMuch(more.contains(-1) ? ["Administrator"] : [])) }
        return more.isEmpty ? .onlyRead : .unknown(more.sorted())
    }

    /// Roles that someone made: nil when they, too, only read.
    public static func roles(_ d: Data, _ ids: [Int]) -> Proxmox.Problem? {
        guard let l = objects(d)?.first?.values["roleList"]?.all("AuthorizationRole") else { return .strange }
        for i in ids {
            guard let r = l.first(where: { $0["roleId"]?.text == String(i) }) else { return .tooMuch([]) }
            let more = r.all("privilege").map(\.text).filter { !["System.Anonymous", "System.View", "System.Read"].contains($0) }
            if !more.isEmpty { return .tooMuch(more.prefix(5).map { SafeText.line($0, limit: 40) }) }
        }
        return nil
    }

    /// The number of the counter that is the host's load. It is in hundredths
    /// of a percent of one core, over the last minute.
    /// The traffic is in kilobytes a second.
    public static func counters(_ d: Data) -> Counters {
        let l = objects(d)?.first?.values["perfCounter"]?.all("PerfCounterInfo") ?? []
        func number(_ group: String, _ name: String, _ rollup: String? = nil) -> Int? {
            l.first { $0["groupInfo"]?["key"]?.text == group && $0["nameInfo"]?["key"]?.text == name && (rollup == nil || $0["rollupType"]?.text == rollup) }?["key"]?.whole(1e9)
        }
        return Counters(load: number("rescpu", "actav1"), received: number("net", "received", "average"), sent: number("net", "transmitted", "average"))
    }
    public static func load(_ d: Data) -> Double? {
        body(d)?["returnval"]?["value"]?.all("value").last?.number.flatMap { $0.isFinite && (0...1e9).contains($0) ? $0 / 10_000 : nil }
    }

    /// The host's own id, which its load is asked with.
    public static func hostID(_ d: Data) -> String? { objects(d)?.first { $0.type == "HostSystem" }?.id }

    /// The same rows as Proxmox has. The host goes by the name the person gave
    /// it, as many are "localhost" to themselves.
    public static func reading(_ d: Data, name: String, about: About, load: Double?) -> ProxmoxReading? {
        guard let l = objects(d), let h = l.first(where: { $0.type == "HostSystem" }) else { return nil }
        let mb = 1_048_576, big = 1e18
        func item(_ kind: ProxmoxReading.Item.Kind, _ id: String, _ name: String, _ status: String) -> ProxmoxReading.Item {
            var i = ProxmoxReading.Item(kind: kind, id: id, name: name, node: "", status: status)
            i.on = .esxi
            return i
        }
        var stores: [ProxmoxReading.Item] = [], own: [ServerHealth.Disk] = []
        for o in l where o.type == "Datastore" {
            func v(_ n: String) -> Part? { o.values["summary." + n] }
            let n = v("name")?.word() ?? "", there = v("accessible")?.text == "true", type = v("type")?.word(20) ?? "", shared = type.uppercased().hasPrefix("NFS")
            // The same on each host that has it: "ds:///vmfs/volumes/<this>/".
            let place = v("url")?.text.split(separator: "/").last.map(String.init).flatMap { isPlain($0) ? $0 : nil }
            var i = item(.storage, "storage/" + (place ?? o.id), n.isEmpty ? o.id : n, there ? "available" : "unavailable")
            (i.node, i.format) = (shared ? "" : name, type.isEmpty ? nil : type)
            if there, let of = v("capacity")?.whole(big), let free = v("freeSpace")?.whole(big), of >= 1024, free <= of {
                (i.disk, i.diskOf) = (of - free, of)
                if !shared { own.append(.init(mount: i.name, totalKB: of / 1024, usedKB: (of - free) / 1024, freeKB: free / 1024)) }
            }
            stores.append(i)
        }
        let quick = h.values["summary.quickStats"], cores = h.values["summary.hardware.numCpuCores"]?.whole(100_000)
        var host = item(.node, "node/" + h.id, name, h.values["runtime.connectionState"]?.text == "connected" ? "online" : "unknown")
        host.node = name
        host.cores = cores
        if let mhz = h.values["summary.hardware.cpuMhz"]?.number, let use = quick?["overallCpuUsage"]?.number, let cores { host.cpu = share(use, mhz * Double(cores)) }
        host.memoryOf = h.values["summary.hardware.memorySize"]?.whole(big)
        host.memory = quick?["overallMemoryUsage"]?.whole(1e12).map { min($0 * mb, host.memoryOf ?? .max) }
        host.uptime = quick?["uptime"]?.number.flatMap { (0...3e9).contains($0) && $0 > 0 ? $0 : nil }
        host.fullest = own.max { $0.percent < $1.percent }
        (host.load, host.system) = (load, about.system)
        host.addresses = hostAddresses(h.values["config.network.vnic"])
        var out = [host] + stores
        for o in l where o.type == "VirtualMachine" && o.values["summary.config.template"]?.text != "true" {
            let quick = o.values["summary.quickStats"], n = o.values["name"]?.word() ?? "", state = o.values["runtime.powerState"]?.text ?? ""
            var i = item(.machine, "vm/" + o.id, n.isEmpty ? o.id : n, ["poweredOn": "running", "poweredOff": "stopped", "suspended": "suspended"][state] ?? "unknown")
            i.node = name
            i.cores = o.values["summary.config.numCpu"]?.whole(100_000)
            i.memoryOf = o.values["summary.config.memorySizeMB"]?.whole(1e12).map { $0 * mb }
            // With its swap file, so a little more than its disks.
            if let s = o.values["summary.storage"], let used = s["committed"]?.whole(big) { i.diskOf = used + (s["uncommitted"]?.whole(big) ?? 0) }
            i.tools = o.values["guest.toolsRunningStatus"].map { $0.text != "guestToolsNotRunning" }
            if i.isUp {
                i.addresses = addresses(o.values["guest.net"])
                if let use = quick?["overallCpuUsage"]?.number, let of = o.values["runtime.maxCpuUsage"]?.number { i.cpu = share(use, of) }
                i.memory = quick?["hostMemoryUsage"]?.whole(1e12).map { min($0 * mb, i.memoryOf ?? .max) }
                i.uptime = quick?["uptimeSeconds"]?.number.flatMap { (0...3e9).contains($0) && $0 > 0 ? $0 : nil }
                i.fullest = Proxmox.fullest(o.values["guest.disk"]?.all("GuestDiskInfo").prefix(200).map { p in
                    let of = p["capacity"]?.number, free = p["freeSpace"]?.number
                    return (p["diskPath"]?.text, p["filesystemType"]?.text, of.flatMap { a in free.map { a - $0 } }, of)
                } ?? [])
            }
            let system = [o.values["guest.guestFullName"], o.values["summary.config.guestFullName"]].compactMap { $0?.word(60) }.first { !$0.isEmpty }
            i.system = system?.replacingOccurrences(of: " (64-bit)", with: "")
            out.append(i)
        }
        return ProxmoxReading(items: Proxmox.sorted(Array(out.prefix(Proxmox.mostItems))))
    }

    private static func share(_ a: Double, _ b: Double) -> Int? { b > 0 ? Proxmox.whole((min(1, a / b) * 100).rounded(), 100) : nil }
}
#endif

extension ProxmoxReading {
    /// What is known when a host doesn't answer any more: it is offline, and
    /// its machines are as they may be.
    public var lost: ProxmoxReading {
        var r = self
        for n in r.items.indices {
            r.items[n].status = r.items[n].kind == .node ? "offline" : "unknown"
            (r.items[n].load, r.items[n].fullest) = (nil, nil)
        }
        return r
    }

    /// The rows whose disk is told of at another row: an ESXi host's disk is
    /// one of its datastores, and two hosts can have the same one. `tells`:
    /// the person wants to hear about the disk there.
    public static func toldElsewhere(_ all: [(id: UUID, reading: ProxmoxReading)], tells: (ServerKey) -> Bool) -> Set<ServerKey> {
        var seen = Set<String>(), out = Set<ServerKey>()
        for (id, r) in all {
            let stores = r.all(.storage).filter { $0.on == .esxi }
            var here = Set<String>()
            for h in r.all(.node) where h.on == .esxi {
                guard let s = stores.first(where: { $0.name == h.fullest?.mount }) else { continue }
                if seen.contains(s.id) { out.insert(h.key(id)) } else if tells(h.key(id)) { here.insert(s.id) }
            }
            for s in stores where seen.contains(s.id) || here.contains(s.id) { out.insert(s.key(id)) }
            for s in stores where here.contains(s.id) || tells(s.key(id)) { seen.insert(s.id) }
        }
        return out
    }
}
