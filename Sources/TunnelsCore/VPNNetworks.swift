import Foundation
#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif

/// A network that Tunnels reaches through its OpenVPN server, and the
/// services on it that are wanted here. What is secret (the profile, with its
/// private key, and the password if the person wants it kept) is in a
/// `VPNProfileStore`.
public struct VPNNetwork: Codable, Equatable, Identifiable, Sendable {
    public struct Service: Codable, Equatable, Identifiable, Sendable {
        public var id: UUID
        /// Its name, and where it is on that network.
        public var service: ConnectService
        /// Its port on 127.0.0.1 here.
        public var localPort: Int
        /// How it opens in the browser. Nil when the person didn't say: then
        /// the port says it, as for a tunnel.
        public var web: WebScheme?
        /// The page that opens, if it isn't the first one: "/admin/".
        public var page: String?
        var opensAs: WebScheme { web ?? Forward.guessWeb(port: 0, targetPort: service.port) }
    }
    public var id: UUID
    public var name: String
    /// "fw.example.com:1194, UDP"
    public var server: String
    /// It asks for a user name and a password; and for a one-time code, with
    /// the profile's own words for it.
    public var asksPassword: Bool
    public var codePrompt: String?
    /// The user name used last.
    public var user: String?
    /// The person wants it connected.
    public var on: Bool
    public var services: [Service]
    /// The password is in the store too.
    public var keepsPassword: Bool?
    /// The server's own certificate, when that is how it is known.
    public var fingerprint: String?
    /// Everything there is reached, by all programs here, and not only the
    /// services.
    public var whole: Bool?
    /// What goes there then. Nil: the networks that the server names.
    public var routing: VPNRouting?
    /// What the server named when it was last connected: its networks, the
    /// VPN's own one, and its name servers.
    public var sent: [String]?
    public var inside: String?
    public var sentDNS: [String]?
    /// The name of the file it came from.
    public var file: String?
    /// What the person said of networks with the same addresses as this one.
    public var places: [Answer]?
    public struct Answer: Codable, Equatable, Sendable {
        public var place: VPNPlace
        /// It is this network, and the person is there.
        public var here: Bool
    }
    var routes: VPNRouting { routing ?? VPNRouting() }
}

/// Where the profiles are: the Keychain on a Mac, a private file on Linux.
public protocol VPNProfileStore: AnyObject {
    func load(_ id: UUID) throws -> String?
    func save(_ profile: String, _ id: UUID) throws
    func remove(_ id: UUID) throws
    func password(_ id: UUID) throws -> Secret?
    /// Nil forgets it.
    func keep(_ password: Secret?, _ id: UUID) throws
}

public final class FileVPNProfileStore: VPNProfileStore {
    enum Problem: Error { case notPrivate }
    private let directory: URL
    public init(directory: URL = AppPaths.directory) { self.directory = directory.appendingPathComponent("networks", isDirectory: true) }
    private func url(_ id: UUID, _ kind: String = "ovpn") -> URL { directory.appendingPathComponent(id.uuidString.lowercased() + "." + kind) }

    public func load(_ id: UUID) throws -> String? { try read(url(id)).map { String(decoding: $0, as: UTF8.self) } }
    public func save(_ profile: String, _ id: UUID) throws { try write(Data(profile.utf8), url(id)) }
    public func remove(_ id: UUID) throws { try delete(url(id)) }
    public func password(_ id: UUID) throws -> Secret? { try read(url(id, "password")).map { Secret($0) } }
    public func keep(_ password: Secret?, _ id: UUID) throws {
        if let p = password { try write(p.bytes, url(id, "password")) } else { try delete(url(id, "password")) }
    }

    private func read(_ url: URL) throws -> Data? {
        let fd = open(url.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else {
            if errno == ENOENT { return nil }
            throw Problem.notPrivate
        }
        let f = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var st = stat()
        guard fstat(fd, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG, st.st_uid == geteuid(), st.st_mode & 0o077 == 0 else { throw Problem.notPrivate }
        return try f.read(upToCount: VPNProfile.mostRead)
    }

    private func write(_ data: Data, _ url: URL) throws {
        try AppPaths.makePrivateFolder(directory)
        chmod(directory.path, 0o700)
        // Private from its first moment.
        let new = url.path + ".new"
        unlink(new)
        let fd = open(new, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        let f = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        do {
            try f.write(contentsOf: data)
            guard fsync(fd) == 0, rename(new, url.path) == 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        } catch {
            unlink(new)
            throw error
        }
    }

    private func delete(_ url: URL) throws {
        guard unlink(url.path) == 0 || errno == ENOENT else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
    }
}

/// The networks, their connections, and what the app and `tunnels vpn` ask.
public final class VPNNetworks {
    public enum Problem: Error, Equatable {
        case badName, nameTaken, notFound, badService, tooMany, portTaken(Int), needsLogin, badLogin, needsCode, profileGone, notSaved, badServer
        /// Why the server didn't show its certificate.
        case noLook(String)
        /// The list was written by a newer version, or can't be read.
        case unreadable
        /// For the whole network an administrator has to allow it first.
        case needsDevice
        /// The whole network is for one that is connected.
        case notConnected(String)
        /// Nothing waits for the tunnel, so there is nothing to pause.
        case notWaiting
        /// Nothing was asked about this network, or it can't be told from others.
        case notAsked, noRouter
    }

    /// A network that isn't reached with the rest, and why: public, here,
    /// server or taken.
    public struct Left: Codable, Equatable, Sendable {
        public var network: String, why: String
    }

    /// One network as it is shown.
    public struct Report: Codable, Equatable, Identifiable, Sendable {
        public struct Service: Codable, Equatable, Identifiable, Sendable {
            public var id: UUID
            public var service: ConnectService
            public var localPort: Int
            public var web: WebScheme?
            public var page: String?
            /// "http://127.0.0.1:3000", and the same for there.
            public var here: String { VPNAddress.text("127.0.0.1", localPort, web, page: page) }
            public var there: String { VPNAddress.text(service.host, service.port, web, page: page) }
            public var isWeb: Bool { web == .http || web == .https }
            /// answers, refused, no-answer, no-address, port-in-use or
            /// bad-address; nil while that isn't known.
            public var answer: String?
        }
        public var id: UUID
        public var name: String
        public var server: String
        public var asksPassword: Bool
        public var codePrompt: String?
        public var user: String?
        /// off, connecting, up, waiting or failed.
        public var state: String
        public var since: Date?
        public var until: Date?
        public var problem: String?
        /// The person has to sign in before it can connect.
        public var needsLogin: Bool
        /// As openvpn names it: "X25519MLKEM768".
        public var exchange: String?
        public var services: [Service]
        public var keepsPassword = false
        public var fingerprint: String?
        /// The whole network is wanted. Once it is up: the networks that are
        /// reached, those that aren't, and whether it failed.
        public var whole = false
        public var joined: [String]?
        public var left: [Left]?
        public var wholeFailed = false
        /// It is wanted, and an administrator has to allow it (again).
        public var needsDevice = false
        public var routing = VPNRouting()
        /// What the server named, once it was connected: see VPNNetwork.
        public var sent: [String]?
        public var inside: String?
        public var sentDNS: [String]?
        /// Of the DNS there, while the whole network is on: on, none, here,
        /// only-tcp, no-answer or failed; and the servers that are asked.
        public var dns: String?
        public var dnsServers: [String] = []
        /// Left out beside them, because they don't answer.
        public var silentDNS: [String]?
        /// Left out because they are on a network that this computer is on.
        public var hereDNS: [String]?
        public var file: String?
        /// What belongs in the tunnel is kept from leaving outside it; on, off
        /// or failed; and until when that is paused.
        public var blocks = false
        public var guardState: String?
        public var pausedUntil: Date?
        /// What a network here wanted for itself, and since when.
        public var claims: [VPNClaim]?
        public var claimedAt: Date?
        /// Networks here with the same addresses: is the person there? And
        /// those that were answered with no.
        public var asks: [VPNPlace]?
        public var away: [VPNPlace]?
        /// The internet waits until the tunnel is back.
        public var waits: Bool { blocks && routing.full && state != "up" && pausedUntil == nil && guardState != "failed" }
        /// What went through it since it connected. Nil until something did.
        public var traffic: Traffic?
        /// Turned on, whether or not it is connected right now.
        public var isOn: Bool { ["up", "connecting", "waiting"].contains(state) }
        /// The networks that go through the tunnel. The VPN's own one counts
        /// only when it is the only one, and a name server is not a network.
        public var through: [String] {
            let all = (joined ?? []).filter { n in n != inside && !(dnsServers.contains { $0 + "/32" == n } && !routing.networks.contains(n)) }
            return all.map { $0.hasSuffix("/32") ? String($0.dropLast(3)) : $0 }
        }
        /// Nothing has to be typed before it can connect.
        public var connectsAlone: Bool { !needsLogin }
    }

    public struct Change: Codable, Equatable, Sendable {
        public var id: UUID?
        public var name: String?
        /// Adding a network: the file's text.
        public var profile: String?
        public var service: ConnectService?
        public var serviceID: UUID?
        public var localPort: Int?
        public var user: String?, password: String?, code: String?
        public var keep: Bool?
        public var web: WebScheme?
        public var page: String?
        public var whole: Bool?
        public var routing: VPNRouting?
        /// Lets everything out for some minutes, or no longer.
        public var pause: Bool?
        /// An answer: whether the person is at this network.
        public var place: VPNPlace?, here: Bool?
        public init(id: UUID? = nil, name: String? = nil, profile: String? = nil, service: ConnectService? = nil, serviceID: UUID? = nil,
                    localPort: Int? = nil, user: String? = nil, password: String? = nil, code: String? = nil, keep: Bool? = nil, web: WebScheme? = nil, page: String? = nil, whole: Bool? = nil, routing: VPNRouting? = nil, pause: Bool? = nil, place: VPNPlace? = nil, here: Bool? = nil) {
            self.id = id
            self.name = name
            self.profile = profile
            self.service = service
            self.serviceID = serviceID
            self.localPort = localPort
            self.user = user
            self.password = password
            self.code = code
            self.keep = keep
            self.web = web
            self.page = page
            self.whole = whole
            self.routing = routing
            self.pause = pause
            self.place = place
            self.here = here
        }
    }

    private struct File: Codable {
        var version = 1
        var networks: [VPNNetwork] = []
    }

    public static let most = 16, mostServices = 64

    /// Called on a queue of its own, where asking for `reports` is fine.
    public var onChange: (() -> Void)?
    /// The ports that tunnels and Connect have here.
    public var otherPorts: () -> Set<Int> = { [] }

    /// Where tunnels-device answers, if it is installed.
    public var device: () -> String? = { nil }

    private let url: URL
    private let profiles: VPNProfileStore
    private let programs: VPNClient.Programs
    private let timing: VPNClient.Timing
    private let lock = NSRecursiveLock()
    private let told = DispatchQueue(label: "tunnels.vpn.told")
    private var file = File()
    private var clients: [UUID: VPNClient] = [:]
    private var unreadable = false

    public convenience init(networkProgram: String, openvpn: String, profiles: VPNProfileStore) {
        self.init(programs: .init(network: networkProgram, openvpn: openvpn), profiles: profiles)
    }

    init(programs: VPNClient.Programs, profiles: VPNProfileStore, directory: URL = AppPaths.directory, timing: VPNClient.Timing = .init()) {
        self.programs = programs
        self.profiles = profiles
        self.timing = timing
        url = directory.appendingPathComponent("networks.json")
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        if let d = try? Data(contentsOf: url), let f = try? JSONDecoder().decode(File.self, from: d), f.version == 1 { file = f } else { unreadable = true }
    }

    /// Next to the app's command.
    public static func bundledPrograms(in app: Bundle = .main) -> (network: String, openvpn: String) {
        let dir = app.bundleURL.appendingPathComponent("Contents/Helpers")
        return (dir.appendingPathComponent("tunnels-network").path, dir.appendingPathComponent("tunnels-openvpn").path)
    }

    /// Where the Linux downloads and packages put them.
    public static func installedPrograms(program: String = ProcessInfo.processInfo.arguments[0]) -> (network: String, openvpn: String) {
        let own = (try? FileManager.default.destinationOfSymbolicLink(atPath: "/proc/self/exe")) ?? program
        let bin = URL(fileURLWithPath: own).deletingLastPathComponent()
        func find(_ name: String) -> String {
            let all = [bin.appendingPathComponent(name).path, bin.appendingPathComponent("../lib/tunnels/" + name).standardizedFileURL.path]
            return all.first(where: Receiver.isOurs) ?? all[1]
        }
        return (find("tunnels-network"), find("tunnels-openvpn"))
    }

    // MARK: What the person does

    public func add(name: String, profile text: String, file from: String? = nil, routing: VPNRouting? = nil) throws -> UUID {
        let p = try VPNProfile(text), routing = try routing?.checked()
        return try locked {
            try ready()
            guard file.networks.count < Self.most else { throw Problem.tooMany }
            try free(name, except: nil)
            let n = VPNNetwork(id: UUID(), name: name, server: p.server, asksPassword: p.asksPassword, codePrompt: p.codePrompt, user: nil, on: false, services: [], fingerprint: p.fingerprint,
                               routing: routing, file: from.map { SafeText.line($0, limit: 80) })
            do { try profiles.save(p.text, n.id) } catch { throw Problem.notSaved }
            do { try change { $0.append(n) } } catch {
                try? profiles.remove(n.id)
                throw error
            }
            return n.id
        }
    }

    public func rename(_ id: UUID, to name: String) throws {
        try locked {
            let i = try index(id)
            try free(name, except: id)
            try change { $0[i].name = name }
        }
    }

    /// What can be changed of a network, as it is now.
    public func parts(_ id: UUID) throws -> VPNProfile.Parts { try locked { _ = try index(id); return try saved(id).parts } }

    /// Another address for the server, other parts of its profile, or another
    /// profile, such as one with a renewed certificate. The services stay.
    /// Connects again if it was on and something of that changed.
    public func edit(_ id: UUID, name: String, server: VPNProfile.Remote? = nil, profile text: String? = nil, file from: String? = nil,
                     parts: VPNProfile.Edit? = nil, routing: VPNRouting? = nil) throws {
        let routing = try routing?.checked()
        try locked {
            let i = try index(id), n = file.networks[i]
            try free(name, except: id)
            var p = try saved(id)
            if let text { p = try VPNProfile(text) }
            if let s = server, s != p.remotes.first {
                guard ConnectService.isHost(s.host), (1...65535).contains(s.port) else { throw Problem.badServer }
                p = p.at(s)
            }
            if let parts { p = try p.with(parts) }
            let old = try saved(id).text
            try replace(i, p) {
                $0.name = name
                if let routing { $0.routing = routing == VPNRouting() ? nil : routing }
                if text != nil { $0.file = from.map { SafeText.line($0, limit: 80) } }
            }
            if n.on, clients[id] != nil, p.text != old { again(id) } else { try lead(i) }
        }
    }

    /// What goes there while its whole network is on.
    public func route(_ id: UUID, _ r: VPNRouting) throws {
        let r = try r.checked()
        try locked {
            let i = try index(id)
            try change { $0[i].routing = r == VPNRouting() ? nil : r }
            try lead(i)
        }
    }

    /// Whether all programs here reach everything there, or only the services.
    public func setWhole(_ on: Bool, _ id: UUID) throws {
        if on, device() == nil { throw Problem.needsDevice }
        try locked {
            let i = try index(id), n = file.networks[i]
            if on, !n.on { throw Problem.notConnected(n.name) }
            try change { $0[i].whole = on ? true : nil }
            try lead(i)
            changed()
        }
    }

    /// Tells the connection how the whole network is wanted now. Only one
    /// can have all traffic, so another that has it is turned off.
    private func lead(_ i: Int) throws {
        let n = file.networks[i]
        if n.whole == true, n.routes.full { try alone(n.id) }
        clients[n.id]?.setWhole(wanted(n), shield: shield(n))
    }
    private func alone(_ id: UUID) throws {
        for o in file.networks where o.id != id && o.whole == true && o.routes.full {
            try change { all in if let k = all.firstIndex(where: { $0.id == o.id }) { all[k].whole = nil } }
            clients[o.id]?.setWhole(nil)
        }
    }
    private func wanted(_ n: VPNNetwork) -> VPNClient.Device? {
        guard n.whole == true, let socket = device() else { return nil }
        let r = n.routes
        return .init(socket: socket, full: r.full, near: r.near, sent: r.sent, own: r.networks,
                     dns: r.dns == .usual ? nil : .init(servers: r.dns == .custom ? r.servers : [], domains: r.domains))
    }

    private func shield(_ n: VPNNetwork) -> VPNClient.Shield? {
        let r = n.routes
        guard r.block, let d = wanted(n), let p = try? saved(n.id) else { return nil }
        func all(_ here: Bool) -> [VPNPlace] { (n.places ?? []).filter { $0.here == here }.map(\.place) }
        return .init(socket: d.socket, full: r.full, near: r.near, own: r.networks, remotes: p.remotes.map { .init(host: $0.host, port: $0.port, tcp: $0.tcp) },
                     someNames: !r.domains.isEmpty, home: all(true), away: all(false))
    }

    /// Lets everything out for five minutes while the tunnel is away, or
    /// keeps it again.
    public func pause(_ on: Bool, _ id: UUID) throws {
        try locked {
            _ = try index(id)
            if !on { clients[id]?.unpause() } else if clients[id]?.pause() != true { throw Problem.notWaiting }
        }
    }

    /// Whether the person is at this network, or is on one that only has the
    /// same addresses. Kept, and can be changed while it is there.
    public func answer(_ place: VPNPlace, here: Bool, _ id: UUID) throws {
        try locked {
            let i = try index(id)
            guard let s = clients[id]?.kept?.seen, (s.asks + s.away).contains(place) else { throw Problem.notAsked }
            // Any network could say that it is this one.
            if here, place.router?.isEmpty != false { throw Problem.noRouter }
            try change {
                var all = ($0[i].places ?? []).filter { $0.place != place }
                all.append(.init(place: place, here: here))
                $0[i].places = Array(all.suffix(32))
            }
            try lead(i)
        }
    }

    /// The person compared this certificate with the firewall's.
    public func trust(_ id: UUID, _ fingerprint: String) throws {
        try locked {
            let i = try index(id), p = try saved(id)
            guard VPNServer.isFingerprint(fingerprint), p.fingerprint != nil else { throw Problem.badServer }
            try replace(i, p.trusting(fingerprint)) { _ in }
            if file.networks[i].on { again(id) }
        }
    }

    /// The certificate that the server shows now. Waits for it, up to half a
    /// minute; no login is sent.
    public func look(_ p: VPNProfile) throws -> String {
        // openvpn wants a login or a key before it starts at all.
        guard let secret = p.forOpenVPN(p.asksPassword ? .init(user: "-", password: Secret(Data("-".utf8)), code: Secret(Data("-".utf8))) : nil) else { throw Problem.badServer }
        switch VPNClient.look(secret, programs) {
        case .success(let f): return f
        case .failure(let e): throw Problem.noLook(Wording.vpnNoLook(e.reason, server: p.server))
        }
    }
    public func look(_ id: UUID) throws -> String {
        let p = try locked { _ = try index(id); return try saved(id) }
        guard p.fingerprint != nil else { throw Problem.badServer }
        return try look(p.trusting(VPNServer.nobody))
    }

    public func forgetPassword(_ id: UUID) throws {
        try locked {
            let i = try index(id)
            do { try profiles.keep(nil, id) } catch { throw Problem.notSaved }
            try change { $0[i].keepsPassword = nil }
        }
    }

    /// Ends the connection and deletes the profile with its key.
    public func remove(_ id: UUID) throws {
        try locked {
            let i = try index(id)
            clients.removeValue(forKey: id)?.stop()
            do { try profiles.keep(nil, id); try profiles.remove(id) } catch { throw Problem.notSaved }
            try change { $0.remove(at: i) }
        }
    }

    @discardableResult
    public func addService(_ s: ConnectService, to id: UUID, localPort: Int? = nil, web: WebScheme? = nil, page: String? = nil) throws -> VPNNetwork.Service {
        let page = try checked(page)
        // Asked before the lock: Connect asks for the ports here the same way.
        let others = otherPorts()
        return try locked {
            let i = try index(id)
            try fits(s, i, except: nil)
            guard file.networks[i].services.count < Self.mostServices else { throw Problem.tooMany }
            let taken = others.union(file.networks.flatMap { $0.services.map(\.localPort) })
            let port = localPort ?? IncomingPorts.suggest(for: s, taken: taken)
            guard (1024...65535).contains(port) else { throw Problem.badService }
            guard !taken.contains(port), localPort == nil || IncomingPorts.isFree(port) else { throw Problem.portTaken(port) }
            let new = VPNNetwork.Service(id: UUID(), service: s, localPort: port, web: web == .some(.none) ? nil : web, page: page)
            try change { $0[i].services.append(new) }
            clients[id]?.set(list(file.networks[i]))
            return new
        }
    }

    private func checked(_ page: String?) throws -> String? {
        guard let p = VPNAddress.page(Substring(page ?? "")) else { throw Problem.badService }
        return p.isEmpty ? nil : p
    }

    /// Nil keeps its port here. Unlike in a new one, an address without http
    /// is meant so: the person saw it with http before.
    public func editService(_ service: UUID, on id: UUID, to s: ConnectService, localPort: Int? = nil, web: WebScheme? = nil, page: String? = nil) throws {
        let page = try checked(page)
        let others = otherPorts()
        try locked {
            let i = try index(id)
            guard let k = file.networks[i].services.firstIndex(where: { $0.id == service }) else { throw Problem.notFound }
            try fits(s, i, except: service)
            let old = file.networks[i].services[k].localPort, port = localPort ?? old
            if port != old {
                let taken = others.union(file.networks.flatMap { $0.services.map(\.localPort) })
                guard (1024...65535).contains(port) else { throw Problem.badService }
                guard !taken.contains(port), IncomingPorts.isFree(port) else { throw Problem.portTaken(port) }
            }
            try change { $0[i].services[k] = .init(id: service, service: s, localPort: port, web: web, page: page) }
            clients[id]?.set(list(file.networks[i]))
        }
    }

    public func removeService(_ service: UUID, from id: UUID) throws {
        try locked {
            let i = try index(id)
            guard file.networks[i].services.contains(where: { $0.id == service }) else { throw Problem.notFound }
            try change { $0[i].services.removeAll { $0.id == service } }
            clients[id]?.set(list(file.networks[i]))
        }
    }

    /// `keep`: save the password too, or forget a saved one. Without a
    /// password the saved one is used.
    public func connect(_ id: UUID, user: String? = nil, password: Secret? = nil, code: Secret? = nil, keep: Bool? = nil) throws {
        try locked {
            let i = try index(id), n = file.networks[i], p = try saved(id)
            var password = password
            // It belongs to the user name it was saved with.
            if password == nil, n.keepsPassword == true, user == nil || user == n.user { password = (try? profiles.password(id)) ?? nil }
            var login: VPNProfile.Login?
            if p.asksPassword {
                guard let user = user ?? n.user, let password else { throw Problem.needsLogin }
                if p.codePrompt != nil && code == nil { throw Problem.needsCode }
                login = .init(user: user, password: password, code: code)
            }
            guard let secret = p.forOpenVPN(login) else { throw Problem.badLogin }
            if let login, let keep {
                do { try profiles.keep(keep ? login.password : nil, id) } catch { throw Problem.notSaved }
            }
            // Turned on by the person, and not coming back by itself.
            let whole = n.on ? n.whole == true : n.routes.byItself && device() != nil
            if whole, n.routes.full { try alone(id) }
            try change {
                $0[i].on = true
                $0[i].whole = whole ? true : nil
                if login != nil, let keep { $0[i].keepsPassword = keep ? true : nil }
                if let login { $0[i].user = login.user }
            }
            client(id).start(secret, services: list(file.networks[i]), device: wanted(file.networks[i]), shield: shield(file.networks[i]))
        }
    }

    public func disconnect(_ id: UUID) throws {
        try locked {
            let i = try index(id)
            clients[id]?.stop()
            // With the connection goes the whole network.
            try change { $0[i].on = false; $0[i].whole = nil }
        }
    }

    /// Asks again whether each service answers.
    public func check(_ id: UUID) throws {
        try locked { let i = try index(id); list(file.networks[i]).forEach { clients[id]?.check($0) } }
    }

    // MARK: Start, wake, stop

    /// Connects those that were connected when Tunnels stopped and that need
    /// nothing from the person.
    public func start() {
        for n in locked({ file.networks }) where n.on && Self.connectsAlone(n) { try? connect(n.id) }
    }

    public func retryNow() { locked { Array(clients.values) }.forEach { $0.retryNow() } }

    public func shutdown() { locked { Array(clients.values) }.forEach { $0.stop(wait: true) } }

    // MARK: Looking

    public var takenPorts: Set<Int> { locked { Set(file.networks.flatMap { $0.services.map(\.localPort) }) } }
    /// Why nothing can be changed, if so.
    public var problem: String? { locked { unreadable ? Wording.vpn(Problem.unreadable) : nil } }
    /// How fast each connected network's traffic went since it connected.
    public var flows: [UUID: VPNFlow] { locked { clients.compactMapValues(\.history) } }
    public func log(_ id: UUID) -> [String] { locked { clients[id]?.log ?? [] } }

    /// This computer's own traffic through a network: the bytes of the
    /// packets in its tunnel, and how fast they go now.
    public struct Traffic: Codable, Equatable, Sendable {
        public var down: UInt64, up: UInt64
        /// Bytes a second.
        public var downRate = 0.0, upRate = 0.0
        public init(down: UInt64, up: UInt64) { (self.down, self.up) = (down, up) }

        /// With how fast it went since `old`, which was `seconds` ago.
        func after(_ old: Traffic?, seconds: TimeInterval) -> Traffic {
            var t = self
            guard let old, seconds >= 0.5, down >= old.down, up >= old.up else { return t }
            (t.downRate, t.upRate) = (Double(down - old.down) / seconds, Double(up - old.up) / seconds)
            return t
        }
    }

    public var reports: [Report] {
        locked {
            file.networks.map { n in
                let c = clients[n.id], answers = c?.answers ?? [:]
                var r = Report(id: n.id, name: n.name, server: n.server, asksPassword: n.asksPassword, codePrompt: n.codePrompt, user: n.user, state: "off", needsLogin: !Self.connectsAlone(n),
                               services: n.services.map { .init(id: $0.id, service: $0.service, localPort: $0.localPort, web: $0.opensAs, page: $0.page, answer: answers[$0.id.uuidString]) },
                               keepsPassword: n.keepsPassword == true, fingerprint: n.fingerprint, whole: n.on && n.whole == true, routing: n.routes, sent: n.sent, inside: n.inside, sentDNS: n.sentDNS, file: n.file)
                r.needsDevice = r.whole && device() == nil
                if r.whole, case .up? = c?.state {
                    let w = c?.whole
                    r.joined = w?.networks
                    r.left = w?.left
                    r.wholeFailed = w?.state == "failed"
                    r.dns = w?.dns
                    r.dnsServers = w?.servers ?? []
                    r.silentDNS = w?.silent.isEmpty == false ? w?.silent : nil
                    r.hereDNS = w?.here.isEmpty == false ? w?.here : nil
                }
                if r.whole, let k = c?.kept {
                    r.blocks = true
                    r.guardState = k.seen?.state
                    r.pausedUntil = k.paused
                    if let s = k.seen {
                        r.claims = s.claims.isEmpty ? nil : s.claims
                        r.claimedAt = k.claimed
                        r.asks = s.asks.isEmpty ? nil : s.asks
                        r.away = s.away.isEmpty ? nil : s.away
                    }
                }
                switch c?.state ?? .off {
                case .off: break
                case .connecting: r.state = "connecting"; r.needsLogin = false
                case .up(let since, let x): r.state = "up"; r.since = since; r.exchange = x.isEmpty ? nil : x; r.needsLogin = false; r.traffic = c?.traffic
                case .waiting(let until, let why): r.state = "waiting"; r.until = until; r.problem = Wording.vpnEnded(why, server: n.server); r.needsLogin = false
                case .failed(let why):
                    r.state = "failed"
                    if why == "sign-in" { r.needsLogin = true }
                    r.problem = Wording.vpnEnded(why, server: n.server)
                }
                return r
            }
        }
    }

    // MARK: The control socket

    public static let commands = ["list", "add", "remove", "rename", "add-service", "edit-service", "remove-service", "look", "connect", "forget-password", "disconnect", "check", "log", "whole", "route", "pause", "answer"].map { "vpn-" + $0 }

    public func handle(_ r: ControlRequest) -> ControlResponse {
        let c = r.vpn ?? Change()
        var out = ControlResponse(ok: true)
        do {
            func id() throws -> UUID { if let i = c.id { return i }; throw Problem.notFound }
            switch r.command {
            case "vpn-list": if let p = problem { return ControlResponse(ok: false, message: p) }
            case "vpn-add":
                guard let n = c.name, let p = c.profile else { throw Problem.badName }
                _ = try add(name: n, profile: p, routing: c.routing)
            case "vpn-remove": try remove(id())
            case "vpn-rename": try rename(id(), to: c.name ?? "")
            case "vpn-add-service":
                guard let s = c.service else { throw Problem.badService }
                try addService(s, to: id(), localPort: c.localPort, web: c.web, page: c.page)
            case "vpn-edit-service":
                guard let s = c.service else { throw Problem.badService }
                guard let which = c.serviceID else { throw Problem.notFound }
                try editService(which, on: id(), to: s, localPort: c.localPort, web: c.web, page: c.page)
            case "vpn-look":
                guard let p = c.profile else { throw Problem.badServer }
                out.output = [try look(VPNProfile(p))]
            case "vpn-forget-password": try forgetPassword(id())
            case "vpn-remove-service":
                guard let s = c.serviceID else { throw Problem.notFound }
                try removeService(s, from: id())
            case "vpn-connect":
                func secret(_ s: String?) -> Secret? { s.map { Secret(Data($0.utf8)) } }
                try connect(id(), user: c.user, password: secret(c.password), code: secret(c.code), keep: c.keep)
            case "vpn-disconnect": try disconnect(id())
            case "vpn-whole": try setWhole(c.whole == true, id())
            case "vpn-route": try route(id(), c.routing ?? VPNRouting())
            case "vpn-pause": try pause(c.pause == true, id())
            case "vpn-answer":
                guard let p = c.place, let here = c.here else { throw Problem.notAsked }
                try answer(p, here: here, id())
            case "vpn-check": try check(id())
            case "vpn-log": out.output = try log(id())
            default: return ControlResponse(ok: false, message: "Unknown command.")
            }
        } catch {
            out.ok = false
            out.message = Wording.vpn(error)
        }
        out.vpn = reports
        return out
    }

    // MARK: Inside

    private func locked<T>(_ body: () throws -> T) rethrows -> T {
        lock.lock(); defer { lock.unlock() }
        return try body()
    }
    private func ready() throws { if unreadable { throw Problem.unreadable } }
    private func index(_ id: UUID) throws -> Int {
        try ready()
        guard let i = file.networks.firstIndex(where: { $0.id == id }) else { throw Problem.notFound }
        return i
    }
    private func free(_ name: String, except id: UUID?) throws {
        guard ConnectService.isLabel(name, max: 64) else { throw Problem.badName }
        guard !file.networks.contains(where: { $0.id != id && $0.name.lowercased() == name.lowercased() }) else { throw Problem.nameTaken }
    }
    private static func connectsAlone(_ n: VPNNetwork) -> Bool { !n.asksPassword || n.keepsPassword == true && n.codePrompt == nil }
    private func fits(_ s: ConnectService, _ i: Int, except id: UUID?) throws {
        guard s.isValid, !s.isLocal, !s.host.contains(":") else { throw Problem.badService }
        guard !file.networks[i].services.contains(where: { $0.id != id && $0.service.name.lowercased() == s.name.lowercased() }) else { throw Problem.nameTaken }
    }
    private func saved(_ id: UUID) throws -> VPNProfile {
        guard let text = (try? profiles.load(id)) ?? nil, let p = try? VPNProfile(text) else { throw Problem.profileGone }
        return p
    }
    private func replace(_ i: Int, _ p: VPNProfile, _ more: (inout VPNNetwork) -> Void) throws {
        let id = file.networks[i].id, old = try? profiles.load(id)
        if old != p.text { do { try profiles.save(p.text, id) } catch { throw Problem.notSaved } }
        do {
            try change {
                $0[i].server = p.server
                $0[i].asksPassword = p.asksPassword
                $0[i].codePrompt = p.codePrompt
                $0[i].fingerprint = p.fingerprint
                more(&$0[i])
            }
        } catch {
            if let old, old != p.text { try? profiles.save(old, id) }
            throw error
        }
    }
    /// With its new settings. One that needs a login waits for the person.
    private func again(_ id: UUID) {
        do { try connect(id) } catch { try? disconnect(id) }
    }
    /// A saved password that the server refuses is of no use, and trying it
    /// at every start would lock the person out. With a one-time code it is
    /// more likely the code that was wrong.
    private func refused(_ id: UUID) {
        locked {
            guard let i = try? index(id), file.networks[i].codePrompt == nil, file.networks[i].keepsPassword == true, case .failed("sign-in")? = clients[id]?.state else { return }
            try? forgetPassword(id)
        }
    }
    /// What the server named is kept, to be shown before the next connection.
    private func learn(_ id: UUID) {
        locked {
            guard let g = clients[id]?.given, let i = try? index(id) else { return }
            let sent = Array(g.networks.dropLast()).filter { $0 != g.networks.last }, n = file.networks[i]
            guard n.sent != sent || n.inside != g.networks.last || n.sentDNS != g.servers else { return }
            try? change { $0[i].sent = sent; $0[i].inside = g.networks.last; $0[i].sentDNS = g.servers }
        }
    }
    /// Saved first: what isn't on disk doesn't count.
    private func change(_ body: (inout [VPNNetwork]) -> Void) throws {
        var f = file
        body(&f.networks)
        guard f.networks != file.networks else { return }
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        do { try AppPaths.writePrivate(e.encode(f), to: url) } catch { throw Problem.notSaved }
        file = f
        changed()
    }
    private func changed() { told.async { [weak self] in self?.onChange?() } }
    private func list(_ n: VPNNetwork) -> [VPNClient.Service] {
        n.services.map { .init(id: $0.id.uuidString, host: $0.service.host, port: $0.service.port, local: $0.localPort) }
    }
    private func client(_ id: UUID) -> VPNClient {
        if let c = clients[id] { return c }
        let c = VPNClient(programs: programs, timing: timing)
        c.onChange = { [weak self] in self?.told.async { self?.learn(id); self?.onChange?() } }
        c.onRefused = { [weak self] in self?.told.async { self?.refused(id) } }
        clients[id] = c
        return c
    }
}
