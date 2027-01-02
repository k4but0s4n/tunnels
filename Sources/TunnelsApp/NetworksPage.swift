import AppKit
import Security
import SwiftUI
import TunnelsCore

// Networks reached through their own OpenVPN server, on the Connect
// page: each with the services that are wanted from it, on ports of this Mac.

/// A profile in the login Keychain, for its private key, and the password if
/// the person wants it kept. Neither is synced, and
/// only Tunnels may read it without asking the person.
final class KeychainVPNProfileStore: VPNProfileStore {
    struct Refused: Error { let status: OSStatus }
    private static let profile = "Tunnels network", password = "Tunnels network password"

    private func query(_ id: UUID, _ service: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: id.uuidString,
         kSecAttrSynchronizable as String: false]
    }

    private func read(_ id: UUID, _ service: String) throws -> Data? {
        var q = query(id, service)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &out)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let d = out as? Data else { throw Refused(status: status) }
        return d
    }

    private func write(_ data: Data, _ id: UUID, _ service: String) throws {
        var status = SecItemUpdate(query(id, service) as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            var q = query(id, service)
            q[kSecValueData as String] = data
            q[kSecAttrLabel as String] = service
            status = SecItemAdd(q as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw Refused(status: status) }
    }

    private func delete(_ id: UUID, _ service: String) throws {
        let status = SecItemDelete(query(id, service) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw Refused(status: status) }
    }

    func load(_ id: UUID) throws -> String? { try read(id, Self.profile).map { String(decoding: $0, as: UTF8.self) } }
    func save(_ profile: String, _ id: UUID) throws { try write(Data(profile.utf8), id, Self.profile) }
    func remove(_ id: UUID) throws { try delete(id, Self.profile) }
    func password(_ id: UUID) throws -> Secret? { try read(id, Self.password).map { Secret($0) } }
    func keep(_ password: Secret?, _ id: UUID) throws {
        if let p = password { try write(p.bytes, id, Self.password) } else { try delete(id, Self.password) }
    }
}

@MainActor
final class NetworksModel: ObservableObject {
    static let shared = NetworksModel()

    /// The tabs of a network's settings.
    enum Part: String, CaseIterable { case server = "Server", routing = "Routing", dns = "DNS" }

    enum Sheet: Identifiable, Equatable {
        case add
        /// Another service, or a change to one.
        case service(UUID, UUID?)
        case edit(UUID, Part), logIn(UUID), log(UUID), remove(UUID)
        /// An administrator has to allow the whole network, or no longer does.
        case allow(UUID), disallow
        /// What a Wi-Fi tried, and letting everything out to sign in to one.
        case tried(UUID), pause(UUID)
        var id: String {
            switch self {
            case .add: return "add"
            case .service(let i, let s): return "service \(i) \(s?.uuidString ?? "")"
            case .edit(let i, _): return "edit \(i)"
            case .logIn(let i): return "login \(i)"
            case .log(let i): return "log \(i)"
            case .remove(let i): return "remove \(i)"
            case .allow(let i): return "allow \(i)"
            case .disallow: return "disallow"
            case .tried(let i): return "tried \(i)"
            case .pause(let i): return "pause \(i)"
            }
        }
    }

    /// The page's Networks half is shown: it comes first.
    @Published var shown = true
    @Published private(set) var list: [VPNNetworks.Report] = []
    /// How fast the traffic of each connected one went.
    @Published private(set) var flows: [UUID: VPNFlow] = [:]
    /// The networks whose graph shows, and how far back it goes.
    @Published var graphs: Set<UUID> = []
    @Published var span = VPNFlow.Span.minutes
    @Published private(set) var busy = false
    @Published var problem: String?
    @Published var sheet: Sheet?

    let networks: VPNNetworks
    let device = VPNDevice(bundleID: Bundle.main.bundleIdentifier ?? "io.github.k4but0s4n.tunnels", source: Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/tunnels-device").path)
    /// The Keychain and the program are waited for here, not on the main thread.
    private let work = DispatchQueue(label: "tunnels.networks")

    private init() {
        let p = VPNNetworks.bundledPrograms()
        networks = VPNNetworks(networkProgram: p.network, openvpn: p.openvpn, profiles: KeychainVPNProfileStore())
    }

    func start(_ manager: TunnelManager, _ incoming: Incoming) {
        let n = networks
        n.otherPorts = { Set(manager.tunnels.flatMap { $0.forwards.filter { $0.kind != .remote }.map(\.listenPort) }).union(incoming.snapshot.takenPorts) }
        n.onChange = {
            let all = n.reports, flows = n.flows
            DispatchQueue.main.async { MainActor.assumeIsolated { NetworksModel.shared.took(all, flows) } }
        }
        let d = device
        n.device = { d.isInstalled ? d.socket : nil }
        // For `tunnels vpn`.
        for c in VPNNetworks.commands { manager.extraCommands[c] = { n.handle($0) } }
        list = n.reports
        work.async { n.start() }
    }

    private func took(_ all: [VPNNetworks.Report], _ flows: [UUID: VPNFlow]) {
        // The traffic moves all the time; the widgets follow what it is.
        let changed = all.map { [$0.id.uuidString, $0.name, $0.state] } != list.map { [$0.id.uuidString, $0.name, $0.state] }
        (list, self.flows) = (all, flows)
        if changed { WidgetBridge.shared.update(AppModel.shared) }
    }

    func network(_ id: UUID) -> VPNNetworks.Report? { list.first { $0.id == id } }

    func ask(_ s: Sheet) {
        problem = nil
        sheet = s
    }

    /// Does it away from the main thread, then closes the sheet or says why not.
    func change(_ body: @escaping (VPNNetworks) throws -> Void) {
        ask(body) { NetworksModel.shared.sheet = nil }
    }

    /// Does it away from the main thread, then goes on with what came of it.
    func ask<T>(_ body: @escaping (VPNNetworks) throws -> T, then: @escaping @MainActor (T) -> Void) {
        guard !busy else { return }
        busy = true
        problem = nil
        let n = networks
        work.async {
            let r = Result { try body(n) }
            let all = n.reports
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    let m = NetworksModel.shared
                    m.busy = false
                    m.list = all
                    switch r {
                    case .success(let v): then(v)
                    case .failure(let e): m.problem = Wording.vpn(e)
                    }
                }
            }
        }
    }

    func turn(_ n: VPNNetworks.Report, on: Bool) {
        if !on { return change { try $0.disconnect(n.id) } }
        if n.needsLogin { ask(.logIn(n.id)) } else { connect(n.id) { try $0.connect(n.id) } }
    }

    /// Connects, and asks for an administrator if the whole network comes
    /// with the connection and isn't allowed yet.
    func connect(_ id: UUID, _ body: @escaping (VPNNetworks) throws -> Void) {
        ask(body) {
            let m = NetworksModel.shared
            m.sheet = nil
            guard let n = m.network(id), n.routing.byItself, !n.whole, !m.device.isInstalled else { return }
            m.afterSheet { m.ask(.allow(id)) }
        }
    }

    /// Once the sheet that is open has gone.
    func afterSheet(_ body: @escaping @MainActor () -> Void) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { MainActor.assumeIsolated(body) }
    }

    func whole(_ id: UUID, _ on: Bool) {
        if on, !device.isInstalled { return ask(.allow(id)) }
        change { try $0.setWhole(on, id) }
    }

    /// Runs it as an administrator: macOS asks for one, in its own window.
    /// False when the person says no there.
    private func asAdministrator(_ script: String, _ why: String) throws -> Bool {
        func quoted(_ s: String) -> String { "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\"" }
        var error: NSDictionary?
        NSAppleScript(source: "do shell script \(quoted(script)) with prompt \(quoted(why)) with administrator privileges")?.executeAndReturnError(&error)
        guard let error else { return true }
        if error[NSAppleScript.errorNumber] as? Int == -128 { return false }
        throw Failed(why: error[NSAppleScript.errorMessage] as? String ?? "")
    }
    private struct Failed: Error { let why: String }

    /// Installs tunnels-device, and then reaches the whole network.
    func allow(_ id: UUID) {
        problem = nil
        do {
            guard try asAdministrator(device.installScript(), "Tunnels wants to let this Mac join your networks.") else { return }
            guard device.isInstalled else { throw Failed(why: "") }
            change { try $0.setWhole(true, id) }
        } catch {
            let why = (error as? Failed)?.why ?? ""
            problem = "The part for whole networks could not be installed, so nothing was changed." + (why.isEmpty ? "" : " macOS says: \(why)")
        }
    }

    func disallow() {
        problem = nil
        do {
            guard try asAdministrator(device.removeScript, "Tunnels wants to remove its part for whole networks.") else { return }
            let on = list.filter(\.whole).map(\.id)
            change { n in for id in on { try n.setWhole(false, id) } }
        } catch { problem = "It could not be removed. macOS says: \((error as? Failed)?.why ?? "")" }
    }

    /// The files a person picks, with their names; nil when they pick none.
    func pick(_ message: String, several: Bool = false) -> [(name: String, data: Data)]? {
        problem = nil
        let p = NSOpenPanel()
        p.message = message
        p.allowsMultipleSelection = several
        guard p.runModal() == .OK, !p.urls.isEmpty else { return nil }
        var out: [(name: String, data: Data)] = []
        for u in p.urls.prefix(4) {
            guard let f = try? FileHandle(forReadingFrom: u), let d = try? f.read(upToCount: 600_000) else {
                problem = "\(u.lastPathComponent) can't be read."
                return nil
            }
            out.append((u.lastPathComponent, d))
        }
        return out
    }

    /// A profile that Tunnels can use, or what is wrong with it.
    func pickProfile() -> (name: String, text: String)? {
        guard let f = pick("Choose the OpenVPN profile (.ovpn) that you got for your server")?.first else { return nil }
        let text = String(decoding: f.data, as: UTF8.self)
        do { _ = try VPNProfile(text) } catch {
            problem = Wording.vpn(error)
            return nil
        }
        return (f.name, text)
    }
}

// MARK: - The page

extension VPNNetworks.Report {
    func look(_ now: Date) -> Status {
        let words = Wording.vpnState(self, now: now)
        switch state {
        case "up": return Status(glyph: .check, color: Tint.green, back: Tint.greenBack, words: words)
        case "connecting", "waiting": return Status(glyph: .retry, color: Tint.amber, back: Tint.amberBack, words: words)
        case "failed": return Status(glyph: .warning, color: Tint.red, back: Tint.redBack, words: words)
        default: return Status(glyph: .pause, color: Tint.dim, back: Tint.well, words: words)
        }
    }
    func look(_ s: Service) -> Status {
        let words = Wording.vpnAnswer(s.answer, state: state)
        if s.answer == "port-in-use" { return Status(glyph: .warning, color: Tint.red, back: Tint.redBack, words: words) }
        guard state == "up" else { return Status(glyph: .offline, color: Tint.dim, back: Tint.well, words: words) }
        switch s.answer {
        case "answers"?: return Status(glyph: .check, color: Tint.green, back: Tint.greenBack, words: words)
        case nil: return Status(glyph: .retry, color: Tint.amber, back: Tint.amberBack, words: words)
        default: return Status(glyph: .warning, color: Tint.red, back: Tint.redBack, words: words)
        }
    }
}

struct NetworksPage: View {
    @ObservedObject private var model = NetworksModel.shared

    var body: some View {
        VStack(spacing: 0) {
            if model.sheet == nil, let p = model.networks.problem ?? model.problem {
                NoteBar(text: p) { if model.problem != nil { Button("OK") { model.problem = nil }.buttonStyle(.pill(.soft, 28)) } }
                    .padding(EdgeInsets(top: 0, leading: 24, bottom: 8, trailing: 16))
            }
            if model.list.isEmpty { NetworksStart() } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(model.list) { NetworkGroup(network: $0) }
                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            Text(model.list.contains(where: \.whole) ? "With Whole network on, every app on this Mac can use that network. Nothing there can open a connection to this Mac."
                                : "Only these services can be reached, and only from this Mac. Nothing else here uses these networks.")
                                .font(.system(size: 12.5)).foregroundStyle(Tint.dim).fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 0)
                            if model.device.isInstalled {
                                Button("Stop allowing whole networks…") { model.ask(.disallow) }.buttonStyle(.plain).font(.system(size: 12.5)).foregroundStyle(Tint.link)
                            }
                        }
                        .padding(.horizontal, 4).padding(.top, 8)
                    }
                    .padding(EdgeInsets(top: 0, leading: 24, bottom: 20, trailing: 20))
                }
            }
        }
        .sheet(item: $model.sheet) { NetworkSheet(sheet: $0) }
    }
}

private struct NetworksStart: View {
    @ObservedObject private var model = NetworksModel.shared
    var body: some View {
        VStack(spacing: 18) {
            Icon(.shield, 24).foregroundStyle(Tint.blueText).frame(width: 52, height: 52).background(Tint.blueBack, in: Circle()).accessibilityHidden(true)
            VStack(spacing: 8) {
                Text("Reach your network from anywhere").font(.system(size: 22, weight: .bold)).accessibilityAddTraits(.isHeader)
                Text("Tunnels connects straight to your OpenVPN server and opens the services you choose on 127.0.0.1 here, or the whole network. Nothing there needs Tunnels, and this Mac needs no VPN app.")
                    .font(.system(size: 13.5)).lineSpacing(3).foregroundStyle(Tint.dim).multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true).frame(maxWidth: 560)
            }
            Button("Add a network…") { model.ask(.add) }.buttonStyle(.pill(.primary, 34))
            Text("Type your server, or use a profile file (.ovpn).").font(.system(size: 12.5)).foregroundStyle(Tint.dim)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// This Mac's traffic through a network: received as an area, sent as a line.
private struct FlowGraph: View {
    let network: VPNNetworks.Report
    let flow: VPNFlow
    @ObservedObject private var model = NetworksModel.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 16) {
                // The line above says whose it is.
                key("Received", Tint.blue, network.traffic?.downRate)
                key("Sent", Tint.green, network.traffic?.upRate)
                Spacer(minLength: 0)
                Pick("How far back", [(.minutes, "5 min"), (.hour, "1 hour"), (.all, "Since it connected")], $model.span)
            }
            // It moves on while nothing is reported, which is while nothing moves.
            TimelineView(.periodic(from: flow.since, by: 2)) { t in graph(t.date) }
            if !network.whole {
                Text(Wording.vpnOnlyServices).font(.system(size: 12)).foregroundStyle(Tint.dim).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func key(_ name: String, _ color: Color, _ rate: Double?) -> some View {
        HStack(spacing: 5) {
            RoundedRectangle(cornerRadius: 2).fill(color).frame(width: 8, height: 8).accessibilityHidden(true)
            Text(name).foregroundStyle(Tint.dim)
            Text(Self.rate(rate ?? 0)).fontWeight(.semibold).monospacedDigit()
        }
        .font(.system(size: 12.5)).fixedSize().accessibilityElement(children: .combine)
    }

    private static func rate(_ r: Double) -> String { Wording.amount(r) + "/s" }

    private func graph(_ now: Date) -> some View {
        let p = flow.points(model.span, at: now), top = VPNFlow.scale(p), since = flow.since.formatted(date: .omitted, time: .shortened)
        let start = model.span == .minutes ? "5 min ago" : model.span == .hour ? "1 hour ago" : since
        let most = "Most at once since \(since): \(Self.rate(flow.top.down)) down, \(Self.rate(flow.top.up)) up"
        return VStack(spacing: 5) {
            HStack(spacing: 8) {
                VStack(alignment: .trailing) {
                    Text(Self.rate(top))
                    Spacer(minLength: 0)
                    Text(Self.rate(top / 2))
                    Spacer(minLength: 0)
                    Text("0")
                }
                .frame(width: 62, alignment: .trailing)
                ZStack {
                    VStack(spacing: 0) { Rule(); Spacer(minLength: 0); Rule(); Spacer(minLength: 0); Rectangle().fill(Tint.edge).frame(height: 1) }
                    FlowShape(values: p.map(\.down), top: top, closed: true).fill(Tint.blue.opacity(0.18))
                    FlowShape(values: p.map(\.down), top: top, closed: false).stroke(Tint.blue, style: .init(lineWidth: 1.5, lineJoin: .round))
                    FlowShape(values: p.map(\.up), top: top, closed: false).stroke(Tint.green, style: .init(lineWidth: 1.5, lineJoin: .round))
                }
            }
            .frame(height: 130)
            HStack { Text(start); Spacer(); Text(most); Spacer(); Text("Now") }.padding(.leading, 70)
        }
        .font(.system(size: 11.5)).foregroundStyle(Tint.dim).monospacedDigit().lineLimit(1)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Graph of your traffic through \(network.name). \(most)")
    }
}

private struct FlowShape: Shape {
    let values: [Double], top: Double
    /// Down to the bottom line, to be filled.
    let closed: Bool
    func path(in r: CGRect) -> Path {
        var p = Path()
        guard values.count > 1, top > 0 else { return p }
        let step = r.width / CGFloat(values.count - 1)
        p.addLines(values.enumerated().map { .init(x: r.minX + CGFloat($0.offset) * step, y: r.maxY - r.height * min(1, $0.element / top)) })
        if closed {
            p.addLine(to: .init(x: r.maxX, y: r.maxY))
            p.addLine(to: .init(x: r.minX, y: r.maxY))
            p.closeSubpath()
        }
        return p
    }
}

private struct NetworkGroup: View {
    let network: VPNNetworks.Report
    @ObservedObject private var model = NetworksModel.shared
    @EnvironmentObject private var app: AppModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Where the names begin, so that the services stand under their network.
    private static let indent: CGFloat = 60

    var body: some View {
        let n = network
        VStack(alignment: .leading, spacing: 0) {
            head
            Rule()
            if let note = Wording.vpnNote(n) { band(note) }
            if let p = n.problem { why(p) }
            if n.state == "up", model.graphs.contains(n.id) {
                FlowGraph(network: n, flow: model.flows[n.id] ?? VPNFlow(since: n.since ?? app.now)).padding(EdgeInsets(top: 12, leading: Self.indent, bottom: 13, trailing: 14))
                Rule()
            }
            everything
            Rule().padding(.leading, Self.indent)
            Text(n.services.isEmpty ? "No service yet" : "Services on \(n.name)").font(.system(size: 12, weight: .semibold)).foregroundStyle(Tint.dim)
                .padding(EdgeInsets(top: 10, leading: Self.indent, bottom: 2, trailing: 14)).accessibilityAddTraits(.isHeader)
            ForEach(n.services) { s in
                row(s)
                Rule().padding(.leading, Self.indent)
            }
            Button { model.ask(.service(n.id, nil)) } label: {
                HStack(spacing: 6) {
                    Icon(.plus, 14)
                    Text("Add a service on \(n.name)…").font(.system(size: 13, weight: .semibold))
                }
                .foregroundStyle(Tint.link).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(EdgeInsets(top: 11, leading: Self.indent, bottom: 12, trailing: 14))
        }
        .whiteCard()
        .accessibilityElement(children: .contain)
        .accessibilityLabel(n.name)
        .padding(.top, 6)
    }

    private var graphLink: some View {
        let open = model.graphs.contains(network.id)
        return Button { withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) { model.graphs.formSymmetricDifference([network.id]) } } label: {
            HStack(spacing: 3) {
                Text("Graph").font(.system(size: 12.5, weight: .medium))
                Icon(open ? .down : .right, 13, weight: 2)
            }
            .foregroundStyle(Tint.link).contentShape(Rectangle())
        }
        .buttonStyle(.plain).fixedSize()
        .help(open ? "Hide the graph" : "Show your traffic as a graph")
        .accessibilityLabel(open ? "Hide the graph of \(network.name)" : "Show the graph of \(network.name)")
    }

    private var head: some View {
        let n = network, look = n.look(app.now)
        return HStack(spacing: 12) {
            Badge(status: look, size: 34)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 8) {
                    Text(n.name).font(.system(size: 15, weight: .bold)).foregroundStyle(Tint.text)
                    Text(look.words).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(look.color).monospacedDigit()
                }
                Text([n.server, n.state == "up" ? Wording.vpnExchange(n.exchange) : nil].compactMap { $0 }.joined(separator: " · "))
                    .font(.system(size: 12.5)).foregroundStyle(Tint.dim)
                if n.state == "up" {
                    HStack(spacing: 8) {
                        Text(Wording.vpnTrafficLine(n)).font(.system(size: 12.5)).foregroundStyle(Tint.dim).monospacedDigit()
                            .help("What this Mac sent and received through this network since it connected." + (n.whole ? "" : " " + Wording.vpnOnlyServices))
                        graphLink
                    }
                }
            }
            .lineLimit(1)
            Spacer(minLength: 8)
            IconMenu(glyph: .more, label: "More for \(n.name)", size: 26) {
                Button("Edit…") { model.ask(.edit(n.id, .server)) }
                Button("Routing and DNS…") { model.ask(.edit(n.id, .routing)) }
                if n.state == "up" {
                    Button("Connect again") { model.turn(n, on: true) }
                    Button("Look again") { model.change { try $0.check(n.id) } }
                }
                if n.keepsPassword { Button("Forget the password") { model.change { try $0.forgetPassword(n.id) } } }
                Button("Log…") { model.ask(.log(n.id)) }
                Divider()
                Button("Remove…", role: .destructive) { model.ask(.remove(n.id)) }
            }
            Toggle("Connect to \(n.name)", isOn: Binding(get: { n.isOn }, set: { model.turn(n, on: $0) }))
                .toggleStyle(Switch()).disabled(model.busy)
        }
        .padding(.horizontal, 14).padding(.vertical, 12)
        .background(Tint.side, in: Rectangle())
    }

    private var everything: some View {
        let n = network, say = Wording.vpnWhole(n)
        return HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 8) {
                    Text("Whole network").font(.system(size: 14, weight: .semibold)).foregroundStyle(Tint.text)
                    Button { model.ask(.edit(n.id, .routing)) } label: {
                        Text(Wording.vpnKind(n.routing)).font(.system(size: 12, weight: .semibold)).foregroundStyle(Tint.link)
                            .padding(.horizontal, 9).padding(.vertical, 2).background(Tint.blueBack, in: Capsule()).contentShape(Capsule())
                    }
                    .buttonStyle(.plain).help("Choose what goes through the tunnel")
                    .accessibilityLabel("\(Wording.vpnKind(n.routing)) for \(n.name). Change it")
                }
                Text(verbatim: say.text).font(.system(size: 12.5)).foregroundStyle(say.wrong ? Tint.amber : Tint.dim).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                if let p = n.away?.first, n.blocks {
                    fix("I\u{2019}m at \(n.name)") { model.change { try $0.answer(p, here: true, n.id) } }.disabled(model.busy)
                }
                if n.needsDevice, n.isOn, n.whole {
                    fix("Allow…") { model.ask(.allow(n.id)) }
                } else if say.wrong, n.dns == nil || n.dns == "on", !n.wholeFailed, !n.routing.full {
                    fix("Add networks…") { model.ask(.edit(n.id, .routing)) }
                } else if say.wrong, n.dns != nil {
                    HStack(spacing: 14) {
                        fix("Change the DNS…") { model.ask(.edit(n.id, .dns)) }
                        // What the server sends comes only with a new connection.
                        if n.routing.dns == .server { fix("Connect again") { model.turn(n, on: true) }.disabled(model.busy) }
                    }
                }
            }
            Spacer(minLength: 8)
            Toggle("Reach the whole network of \(n.name)", isOn: Binding(get: { n.whole }, set: { model.whole(n.id, $0) }))
                .toggleStyle(Switch()).disabled(model.busy || !n.isOn)
        }
        .padding(EdgeInsets(top: 9, leading: Self.indent, bottom: 9, trailing: 14))
    }

    /// What the block has to say, and what can be done about it.
    private func band(_ note: Wording.VPNNote) -> some View {
        let n = network, say = Wording.vpnNote(note, n, now: app.now)
        return VStack(spacing: 0) {
            HStack(spacing: 12) {
                Icon(note == .paused ? .pause : .shield, 19, weight: 2).foregroundStyle(Tint.amber).frame(width: 34).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text(say.title).font(.system(size: 13.5, weight: .semibold)).monospacedDigit()
                    Text(say.text).font(.system(size: 12.5))
                }
                .foregroundStyle(Tint.text).fixedSize(horizontal: false, vertical: true).accessibilityElement(children: .combine)
                Spacer(minLength: 8)
                HStack(spacing: 7) {
                    switch note {
                    case .paused: Button("Protect again now") { model.change { try $0.pause(false, n.id) } }.buttonStyle(.pill(.primary, 28))
                    case .waits: Button("Pause for 5 minutes…") { model.ask(.pause(n.id)) }.buttonStyle(.pill(.soft, 28))
                    case .asks(let p):
                        Button("No, keep it blocked") { model.change { try $0.answer(p, here: false, n.id) } }.buttonStyle(.pill(.soft, 28))
                        Button("Yes, I\u{2019}m there") { model.change { try $0.answer(p, here: true, n.id) } }.buttonStyle(.pill(.soft, 28))
                    case .claims: Button("What happened…") { model.ask(.tried(n.id)) }.buttonStyle(.pill(.soft, 28))
                    }
                }
                .disabled(model.busy).fixedSize()
            }
            .padding(.horizontal, 14).padding(.vertical, 11)
            .background(Tint.amberBack)
            Rule()
        }
    }

    private func fix(_ title: String, _ action: @escaping () -> Void) -> some View {
        Button(title, action: action).buttonStyle(.plain).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(Tint.link)
    }

    private func why(_ p: String) -> some View {
        let n = network, failed = n.state == "failed"
        return VStack(alignment: .leading, spacing: 10) {
            Text(p).font(.system(size: 13)).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            if failed {
                HStack(spacing: 7) {
                    Button(n.needsLogin ? "Sign in again…" : "Try again") { model.turn(n, on: true) }.buttonStyle(.pill(.primary, 26, padding: 11))
                    Button { model.ask(.log(n.id)) } label: { Tag("Log", .log) }.buttonStyle(.pill(.soft, 26, padding: 11))
                    Button("Turn off") { model.turn(n, on: false) }.buttonStyle(.pill(.soft, 26, padding: 11))
                }
                .disabled(model.busy)
            }
        }
        .padding(EdgeInsets(top: 11, leading: Self.indent, bottom: 11, trailing: 14))
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(failed ? Tint.redBack : Tint.amberBack)
    }

    private func row(_ s: VPNNetworks.Report.Service) -> some View {
        let look = network.look(s), id = network.id, up = network.state == "up"
        return HStack(spacing: 10) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: s.service.name).font(.system(size: 14, weight: .semibold)).foregroundStyle(Tint.text)
                    // Not as a number of the person's language: "3,000".
                    Text(verbatim: "\(s.here) → \(s.there)").font(.system(size: 12.5)).foregroundStyle(Tint.dim).textSelection(.enabled)
                }
                Spacer(minLength: 8)
                HStack(spacing: 6) {
                    Circle().fill(look.color).frame(width: 7, height: 7).accessibilityHidden(true)
                    Text(look.words).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(look.color).fixedSize()
                }
            }
            .lineLimit(1)
            .accessibilityElement(children: .combine)
            if s.isWeb {
                Button { if let u = URL(string: s.here) { NSWorkspace.shared.open(u) } } label: { Tag("Open", .open) }.buttonStyle(.pill(.soft, 28, padding: 11)).disabled(!up)
                    .accessibilityLabel("Open \(s.service.name) in the browser")
            }
            Button { AppModel.shared.copy(s.here, toast: "Copied \(s.here)") } label: { Tag("Copy", .copy) }.buttonStyle(.pill(.soft, 28, padding: 11))
                .accessibilityLabel("Copy the address of \(s.service.name)")
            IconMenu(glyph: .more, label: "More for \(s.service.name)", size: 26) {
                Button("Edit…") { model.ask(.service(id, s.id)) }
                Divider()
                Button("Remove", role: .destructive) { model.change { try $0.removeService(s.id, from: id) } }
            }
        }
        .padding(EdgeInsets(top: 9, leading: Self.indent, bottom: 9, trailing: 14))
    }
}

// MARK: - The questions

private struct NetworkSheet: View {
    let sheet: NetworksModel.Sheet
    @ObservedObject private var model = NetworksModel.shared

    var body: some View {
        Group {
            switch sheet {
            case .add: NetworkSettingsSheet(network: nil, part: .server)
            case .service(let id, let which): if let n = model.network(id) { NetworkServiceSheet(network: n, old: n.services.first { $0.id == which }) }
            case .edit(let id, let part): if let n = model.network(id) { NetworkSettingsSheet(network: n, part: part) }
            case .logIn(let id): if let n = model.network(id) { NetworkLogInSheet(network: n) }
            case .log(let id): if let n = model.network(id) { NetworkLogSheet(network: n) }
            case .remove(let id): if let n = model.network(id) { remove(n) }
            case .allow(let id): if let n = model.network(id) { allow(n) }
            case .disallow: disallow
            case .tried(let id): if let n = model.network(id) { TriedSheet(network: n) }
            case .pause(let id): if let n = model.network(id) { pause(n) }
            }
        }
        .foregroundStyle(Tint.text)
        .background(Tint.card)
        .tint(Tint.blue)
    }

    @ViewBuilder private func allow(_ n: VPNNetworks.Report) -> some View {
        if model.device.isOld {
            Asks(title: "Allow the new protection?", action: "Allow…", ready: true) {
                Dim("The small program for Whole network changed, so macOS asks for an administrator once more.")
                Rows {
                    Point(.shield, "It can now block traffic", "With the firewall that is part of macOS")
                    Rule()
                    Point(.host, "Your own firewall rules stay", "It adds its own rules, and removes only those")
                    Rule()
                    Point(.retry, "It can\u{2019}t leave you without internet", "The block goes away if Tunnels quits or crashes")
                }
            } run: { model.allow(n.id) }
        } else {
            Asks(title: "Reach the whole network of \(n.name)?", action: "Allow…", width: 440, ready: true) {
                Dim(Wording.vpnAllow(n))
                Dim("macOS asks for an administrator the first time.")
            } run: { model.allow(n.id) }
        }
    }

    private func pause(_ n: VPNNetworks.Report) -> some View {
        Asks(title: "Pause protection for 5 minutes?", action: "Pause for 5 minutes", ready: n.waits) {
            Dim("For the page where you sign in to a hotel or café Wi-Fi.")
            VStack(alignment: .leading, spacing: 4) {
                Text("Everything on this Mac can go around the tunnel meanwhile").font(.system(size: 13, weight: .semibold)).foregroundStyle(Tint.amber)
                Text("That includes mail and sync in the background. Quit what shouldn\u{2019}t connect here.").font(.system(size: 13))
            }
            .fixedSize(horizontal: false, vertical: true).padding(13).frame(maxWidth: .infinity, alignment: .leading)
            .background(Tint.amberBack, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            Rows {
                Point(.share, "1. Sign in to the Wi-Fi", "The page opens by itself on most networks")
                Rule()
                Point(.retry, "2. Tunnels connects \(n.name)", "Protection is back at that moment")
            }
        } run: {
            let id = n.id
            model.ask({ try $0.pause(true, id) }, then: { _ in model.sheet = nil })
        }
    }

    private var disallow: some View {
        Asks(title: "Stop allowing whole networks?", action: "Remove", kind: .danger, ready: true) {
            Dim("The program that an administrator allowed is removed from this Mac. Your networks stay, and reach only the services you added.")
        } run: { model.disallow() }
    }

    private func remove(_ n: VPNNetworks.Report) -> some View {
        Asks(title: "Remove \(n.name)?", action: "Remove", kind: .danger, ready: true) {
            Dim("The connection ends, and its services, its profile with the key in it, and a kept password are deleted from this Mac. Nothing on the server changes. To stop this Mac's key from working, revoke its certificate there.")
        } run: {
            let id = n.id
            model.ask({ try $0.remove(id) }, then: { model.sheet = nil })
        }
    }
}

private struct Dim: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text).font(.system(size: 12.5)).foregroundStyle(Tint.dim).lineSpacing(1.5).fixedSize(horizontal: false, vertical: true)
    }
}

/// A question with a Cancel and one answer, and what went wrong with it.
private struct Asks<Content: View>: View {
    let title: String, action: String
    var kind = Pill.Kind.primary
    var width: CGFloat = 480
    let ready: Bool
    @ViewBuilder let content: Content
    let run: () -> Void
    @ObservedObject private var model = NetworksModel.shared

    var body: some View {
        SheetFrame(title: title, width: width, saysProblem: false) {
            content
            if let p = model.problem {
                HStack(alignment: .top, spacing: 10) {
                    Icon(.warning, 16).foregroundStyle(Tint.red)
                    Text(p).font(.system(size: 13)).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 13).padding(.vertical, 11)
                .background(Tint.redBack, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .accessibilityElement(children: .combine)
            }
        } foot: {
            if model.busy { ProgressView().controlSize(.small) }
            Spacer(minLength: 0)
            Button("Cancel") { model.problem = nil; model.sheet = nil }.buttonStyle(.pill(.soft, 32)).keyboardShortcut(.cancelAction)
            // Return deletes nothing.
            if kind == .danger {
                Button(action, action: run).buttonStyle(.pill(kind, 32)).disabled(model.busy)
            } else {
                Button(action, action: run).buttonStyle(.pill(kind, 32)).disabled(!ready || model.busy).keyboardShortcut(.defaultAction)
            }
        }
    }
}

/// One point of a list in a sheet.
private struct Point: View {
    let glyph: Glyph, title: String, say: String
    init(_ glyph: Glyph, _ title: String, _ say: String) { (self.glyph, self.title, self.say) = (glyph, title, say) }
    var body: some View {
        HStack(spacing: 11) {
            Icon(glyph, 15, weight: 2).foregroundStyle(Tint.blueText).frame(width: 28, height: 28).background(Tint.blueBack, in: Circle()).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.system(size: 13, weight: .semibold))
                Dim(say)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12).padding(.vertical, 9).accessibilityElement(children: .combine)
    }
}

/// What a network here wanted for itself.
private struct TriedSheet: View {
    @ObservedObject private var model = NetworksModel.shared
    let network: VPNNetworks.Report
    /// As it was when the sheet opened: on another Wi-Fi it would be empty.
    @State private var claims: [VPNClaim] = []
    @State private var at = Date()

    var body: some View {
        SheetFrame(title: "This Wi-Fi tried to take traffic out", width: 520, saysProblem: false) {
            Dim("It sent your Mac its own directions for some addresses, at \(at.formatted(date: .omitted, time: .shortened)).")
            Topic("What it asked for")
            Rows {
                if claims.count > 5 { ScrollView { list }.frame(height: 246) } else { list }
            }
            say("Is it an attack?", "Not always. Some company networks send such directions for good reasons. In a café or hotel there is rarely one, so use your phone\u{2019}s hotspot if you can.")
            say("What a hostile Wi-Fi can still see", "That you use a VPN, its address, and how much you send. Not what or where."
                + (network.routing.full ? "" : " With a split tunnel, it also sees where your other traffic goes."))
        } foot: {
            Spacer(minLength: 0)
            Button("Copy details") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(claims.map { "\($0.network)\t\(Wording.vpnClaim($0))" }.joined(separator: "\n"), forType: .string)
            }
            .buttonStyle(.pill(.soft, 32))
            Button("Done") { model.sheet = nil }.buttonStyle(.pill(.primary, 32)).keyboardShortcut(.defaultAction)
        }
        .onAppear { (claims, at) = (network.claims ?? [], network.claimedAt ?? Date()) }
    }

    private var list: some View {
        VStack(spacing: 0) {
            ForEach(claims, id: \.self) { c in
                if c != claims.first { Rule() }
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(c.network).font(.system(size: 13, weight: .semibold)).textSelection(.enabled)
                        Dim(Wording.vpnClaim(c))
                    }
                    Spacer(minLength: 8)
                    Text("Blocked").font(.system(size: 12, weight: .semibold)).foregroundStyle(Tint.green)
                        .padding(.horizontal, 9).padding(.vertical, 3).background(Tint.greenBack, in: Capsule())
                }
                .padding(.horizontal, 12).padding(.vertical, 8).accessibilityElement(children: .combine)
            }
        }
    }

    private func say(_ title: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.system(size: 13, weight: .semibold))
            Text(text).font(.system(size: 13))
        }
        .fixedSize(horizontal: false, vertical: true).padding(13).frame(maxWidth: .infinity, alignment: .leading)
        .background(Tint.well, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

private struct Line<C: View>: View {
    let name: String
    @ViewBuilder let content: C
    var body: some View {
        HStack(spacing: 12) {
            Text(name).font(.system(size: 13)).frame(width: 118, alignment: .leading)
            content.textFieldStyle(.roundedBorder).font(.system(size: 13)).accessibilityLabel(name)
        }
    }
}

/// One of a few, side by side.
private struct Pick<T: Hashable>: View {
    let label: String, all: [(T, String)]
    @Binding var picked: T
    init(_ label: String, _ all: [(T, String)], _ picked: Binding<T>) {
        self.label = label
        self.all = all
        _picked = picked
    }
    var body: some View {
        Picker(label, selection: $picked) { ForEach(all, id: \.0) { Text($0.1).tag($0.0) } }
            .pickerStyle(.segmented).labelsHidden().fixedSize()
    }
}

private struct Wrong: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View { Text(text).font(.system(size: 12.5)).foregroundStyle(Tint.red).fixedSize(horizontal: false, vertical: true) }
}

/// What the lines under it are about.
private struct Topic: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View { Text(text).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(Tint.dim).accessibilityAddTraits(.isHeader) }
}

private struct RadioDot: View {
    let on: Bool
    var body: some View {
        Circle().strokeBorder(on ? Tint.blue : Tint.switchOff, lineWidth: on ? 5 : 1.5).background(on ? Color.white : .clear, in: Circle())
            .frame(width: 16, height: 16).accessibilityHidden(true)
    }
}

/// One of a few ways, with what it means, and its own settings once it is picked.
private struct Way<C: View>: View {
    let title: String, say: String, on: Bool
    /// It has nothing to set.
    let bare: Bool
    let pick: () -> Void
    let content: C
    init(_ title: String, _ say: String, on: Bool, bare: Bool = false, pick: @escaping () -> Void, @ViewBuilder content: () -> C) {
        self.title = title
        self.say = say
        self.on = on
        self.bare = bare
        self.pick = pick
        self.content = content()
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button(action: pick) {
                HStack(alignment: .top, spacing: 10) {
                    RadioDot(on: on).padding(.top, 1)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(title).font(.system(size: 13.5, weight: .semibold)).foregroundStyle(Tint.text)
                        Dim(say)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain).accessibilityAddTraits(on ? .isSelected : [])
            if on, !bare { VStack(alignment: .leading, spacing: 9) { content }.font(.system(size: 13)).padding(.leading, 26) }
        }
    }
}

/// The same in one line, for what needs no explaining.
private struct Ways<T: Hashable>: View {
    let all: [(T, String)]
    @Binding var picked: T
    init(_ all: [(T, String)], _ picked: Binding<T>) {
        self.all = all
        _picked = picked
    }
    var body: some View {
        HStack(spacing: 22) {
            ForEach(all, id: \.0) { way in
                Button { picked = way.0 } label: {
                    HStack(spacing: 8) {
                        RadioDot(on: picked == way.0)
                        Text(way.1).font(.system(size: 13, weight: .semibold)).foregroundStyle(Tint.text)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain).accessibilityAddTraits(picked == way.0 ? .isSelected : [])
            }
        }
    }
}

/// Rows in a frame, with a line between them.
private struct Rows<C: View>: View {
    @ViewBuilder let content: C
    var body: some View {
        VStack(spacing: 0) { content }
            .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(Tint.edge))
    }
}

/// A network or a DNS server in such a frame. Without `remove`, it stays.
private struct ListRow: View {
    let text: String
    var from: String?
    var remove: (() -> Void)?
    var body: some View {
        HStack(spacing: 6) {
            Text(verbatim: text).monospacedDigit().textSelection(.enabled)
            Spacer(minLength: 0)
            if let from { Text(from).font(.system(size: 12.5)).foregroundStyle(Tint.dim) }
            if let remove {
                Button(action: remove) { Icon(.close, 14).foregroundStyle(Tint.dim).frame(width: 26, height: 26).contentShape(Rectangle()) }
                    .buttonStyle(.plain).accessibilityLabel("Remove \(text)")
            }
        }
        .lineLimit(1)
        .padding(.leading, 12).padding(.trailing, remove == nil ? 12 : 6).frame(height: 34)
    }
}

private struct AddRow: View {
    let hint: String
    @Binding var text: String
    let add: () -> Void
    var body: some View {
        HStack(spacing: 8) {
            TextField("", text: $text, prompt: Text(verbatim: hint)).textFieldStyle(.roundedBorder).accessibilityLabel(hint).onSubmit(add)
            Button("Add", action: add).buttonStyle(.pill(.soft, 26, padding: 11)).disabled(text.trimmingCharacters(in: .whitespaces).isEmpty)
        }
        .padding(.horizontal, 6).padding(.vertical, 5).background(Tint.well)
    }
}

/// A file that was chosen, or a button to choose one. `kept` says that the
/// network has one already, which a new one replaces.
private struct FileRow: View {
    let title: String, name: String?
    var kept: String?
    let none: String
    let choose: () -> Void, clear: () -> Void
    var drop: (() -> Void)?
    var body: some View {
        let verb = name != nil ? (kept == nil ? "Remove" : "Undo") : kept == nil ? "Choose…" : "Replace…"
        HStack(spacing: 7) {
            Text(title).frame(width: 96, alignment: .leading)
            Text(verbatim: name ?? kept ?? none).font(.system(size: 12.5)).foregroundStyle(name == nil ? Tint.dim : Tint.text).truncationMode(.middle).help(name ?? kept ?? none)
            Spacer(minLength: 0)
            if name == nil, kept != nil, let drop { Button("Remove", action: drop).buttonStyle(.pill(.soft, 25, padding: 11)).accessibilityLabel("Remove \(title)") }
            Button(verb) { if name == nil { choose() } else { clear() } }.buttonStyle(.pill(.soft, 25, padding: 11)).accessibilityLabel("\(verb) \(title)")
        }
        .lineLimit(1).font(.system(size: 13))
        .padding(.leading, 12).padding(.trailing, 6).frame(height: 36)
    }
}

/// A name, and what belongs to it one under the other.
private struct Below<C: View>: View {
    let name: String
    @ViewBuilder let content: C
    init(_ name: String, @ViewBuilder content: () -> C) {
        self.name = name
        self.content = content()
    }
    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Text(name).font(.system(size: 13)).frame(width: 118, alignment: .leading).padding(.top, 5)
            VStack(alignment: .leading, spacing: 5) { content }.textFieldStyle(.roundedBorder).font(.system(size: 13)).frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

private struct ShortLine<C: View>: View {
    let name: String
    @ViewBuilder let content: C
    var body: some View {
        HStack(spacing: 10) {
            Text(name).frame(width: 62, alignment: .leading)
            content
        }
        .textFieldStyle(.roundedBorder).font(.system(size: 13))
    }
}

/// The server's certificate, for the person to compare.
private struct FingerprintCard: View {
    let server: String, fingerprint: String
    var body: some View {
        let half = fingerprint.index(fingerprint.startIndex, offsetBy: 47, limitedBy: fingerprint.endIndex) ?? fingerprint.endIndex
        Text("Compare this SHA-256 fingerprint of \(server) with the one on your server.")
            .font(.system(size: 13)).fixedSize(horizontal: false, vertical: true)
        Text(verbatim: fingerprint[..<half] + "\n" + fingerprint[half...].drop { $0 == ":" })
            .font(.system(size: 12, design: .monospaced)).lineSpacing(3).textSelection(.enabled)
            .padding(12).frame(maxWidth: .infinity, alignment: .leading)
            .background(Tint.well, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        Dim("Your password has not been sent. Tunnels remembers this certificate, and stops if the server ever shows another one.")
    }
}

/// What was typed about a server, as it was when it is used away from the
/// main thread.
private struct ServerFields {
    let host: String, port: String, tcp: Bool
    let asksPassword: Bool, certificate: Bool
    let own: [Data], passphrase: Secret
    let authority: Data?, tlsKey: Data?, noTLSKey: Bool
    let tlsUse: VPNServer.TLSKey, digest: String, oldCompression: Bool

    func server() throws -> VPNServer {
        guard let p = port.isEmpty ? 1194 : Int(port) else { throw VPNServer.Problem.badServer }
        return try VPNServer(host, port: p, tcp: tcp)
    }
    private func identity() throws -> VPNServer.Identity? {
        guard certificate, !own.isEmpty else { return nil }
        if let p12 = own.first(where: VPNServer.isP12) { return try VPNServer.openP12(p12, passphrase: passphrase) }
        return try VPNServer.identity(own)
    }
    /// A new network.
    func described() throws -> VPNServer {
        var s = try server()
        s.asksPassword = asksPassword
        s.identity = try identity()
        s.authority = try authority.map(VPNServer.certificates)
        s.tlsKey = try tlsKey.map(VPNServer.tlsKey)
        s.tlsUse = tlsUse
        s.digest = digest
        s.oldCompression = oldCompression
        return s
    }
    /// What changes of one that there is.
    func edit(_ now: VPNProfile.Parts) throws -> VPNProfile.Edit {
        var e = VPNProfile.Edit()
        e.asksPassword = asksPassword
        if !certificate, now.certificate { e.certificate = false }
        e.identity = try identity()
        e.authority = try authority.map(VPNServer.certificates)
        e.tlsKey = try tlsKey.map(VPNServer.tlsKey) ?? (noTLSKey ? "" : nil)
        (e.tlsUse, e.digest, e.oldCompression) = (tlsUse, digest, oldCompression)
        return e
    }
}

/// A new network, or all that can be changed of one, whether it came from a
/// file or was typed.
private struct NetworkSettingsSheet: View {
    enum SignIn: Hashable { case password, certificate, both }
    private enum Next { case compare(VPNServer, String), done(UUID) }
    typealias Picked = (name: String, data: Data)

    /// Nil for a new one.
    let network: VPNNetworks.Report?
    @State var part: NetworksModel.Part
    @ObservedObject private var model = NetworksModel.shared
    @State private var byFile = false
    @State private var name = ""
    @State private var host = ""
    @State private var port = ""
    @State private var tcp = false
    @State private var signIn = SignIn.password
    @State private var own: [Picked] = []
    @State private var passphrase = ""
    @State private var authority: Picked?
    @State private var tlsKey: Picked?
    @State private var noTLSKey = false
    @State private var tlsUse = VPNServer.TLSKey.crypt
    @State private var digest = "SHA1"
    @State private var oldCompression = false
    @State private var profile: (name: String, text: String)?
    @State private var routing = VPNRouting()
    @State private var newNetwork = ""
    @State private var badNetwork = false
    /// The newest one, which a long list scrolls to.
    @State private var added = ""
    @State private var newServer = ""
    @State private var badServer = false
    @State private var domains = ""
    /// What the network has now.
    @State private var parts: VPNProfile.Parts?
    /// What the server showed, and what is added once it is confirmed.
    @State private var found: (server: VPNServer, fingerprint: String)?
    @State private var seen: String?

    init(network: VPNNetworks.Report?, part: NetworksModel.Part) {
        self.network = network
        _part = State(initialValue: part)
    }

    private func clean(_ s: String) -> String { s.trimmingCharacters(in: .whitespaces) }
    private var who: String { clean(name).isEmpty ? "this network" : clean(name) }
    private var needsP12: Bool { own.contains { VPNServer.isP12($0.data) } }
    private var hasCertificate: Bool { !own.isEmpty || parts?.certificate == true }
    private var ready: Bool {
        guard !clean(name).isEmpty else { return false }
        if network == nil, byFile { return profile != nil }
        if profile != nil || network != nil && parts == nil { return true }
        return !clean(host).isEmpty && (signIn == .password || hasCertificate)
    }

    /// Whether what is changed takes a new connection. Routing and DNS don't.
    private var reconnects: Bool {
        guard let n = network, n.isOn else { return false }
        if profile != nil || !own.isEmpty || authority != nil || tlsKey != nil || noTLSKey { return true }
        guard let p = parts else { return false }
        return clean(host) != p.remote.host || clean(port) != String(p.remote.port) || tcp != p.remote.tcp || oldCompression != p.oldCompression
            || signIn != (p.asksPassword ? (p.certificate ? .both : .password) : .certificate)
    }

    var body: some View {
        if let f = found {
            Asks(title: "Is this your server?", action: "It matches, add it", width: 540, ready: true) {
                FingerprintCard(server: f.server.remote.host, fingerprint: f.fingerprint)
            } run: {
                var s = f.server
                s.fingerprint = f.fingerprint
                add(s)
            }
        } else if let f = seen, let n = network {
            let same = f == n.fingerprint
            Asks(title: same ? "The certificate is the same" : "Is this your server?", action: same ? "Done" : "It matches, use it", width: 540, ready: true) {
                FingerprintCard(server: n.server, fingerprint: f)
            } run: {
                if same { model.sheet = nil } else { model.change { try $0.trust(n.id, f) } }
            }
        } else {
            Asks(title: network.map { "Edit " + ($0.name.count > 40 ? $0.name.prefix(39) + "…" : $0.name) } ?? "Add a network", action: network != nil ? (reconnects ? "Save and reconnect" : "Save") : byFile || authority != nil ? "Add" : "Continue", width: 580, ready: ready, content: {
                Pick("Settings", NetworksModel.Part.allCases.map { ($0, $0.rawValue) }, $part)
                // As high on each tab, so that nothing jumps.
                VStack(alignment: .leading, spacing: 16) {
                    switch part {
                    case .server: serverPart
                    case .routing: routingPart
                    case .dns: dnsPart
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 364, alignment: .topLeading)
                VStack(alignment: .leading, spacing: 12) {
                    Rule()
                    below.font(.system(size: 13)).frame(minHeight: 18)
                }
            }, run: save)
            .onAppear(perform: load)
        }
    }

    private func load() {
        guard name.isEmpty else { return }
        guard let n = network else {
            if model.list.isEmpty { name = "Home" }
            port = "1194"
            return
        }
        name = n.name
        routing = n.routing
        domains = n.routing.domains.joined(separator: ", ")
        model.ask({ try $0.parts(n.id) }, then: { p in
            parts = p
            (host, port, tcp) = (p.remote.host, String(p.remote.port), p.remote.tcp)
            signIn = p.asksPassword ? (p.certificate ? .both : .password) : .certificate
            oldCompression = p.oldCompression
        })
    }

    /// Under the line at the bottom of each tab.
    @ViewBuilder private var below: some View {
        switch part {
        case .server:
            if network == nil, byFile { Dim("Tunnels keeps the profile in the Keychain of this Mac. You can delete the file.") }
            else if profile != nil { Dim("It replaces the server settings. Your services, routing and DNS stay.") }
            else {
                Toggle("Older server that uses comp-lzo", isOn: $oldCompression).toggleStyle(.checkbox)
                    .help("Try this if the network connects and nothing answers")
            }
        case .routing: Toggle("Turn on Whole network when \(who) connects", isOn: $routing.byItself).toggleStyle(.checkbox)
        case .dns: Dim("Used while Whole network is on.")
        }
    }

    // MARK: Server

    /// Where what is in use came from.
    private func kept(_ has: Bool?) -> String? { has == true ? network?.file.map { "From \($0)" } ?? "Saved" : nil }

    @ViewBuilder private var serverPart: some View {
        if network == nil {
            VStack(alignment: .leading, spacing: 10) {
                Topic("How to add it")
                Ways([(false, "Type the server"), (true, "Use a profile file")], $byFile)
            }
        }
        let typed = profile == nil && !(network == nil && byFile)
        VStack(alignment: .leading, spacing: 9) {
            Topic(typed ? "Where to connect" : "What to call it")
            ShortLine(name: "Name") { TextField("", text: $name, prompt: Text(verbatim: "Office")).accessibilityLabel("Name") }
            if typed {
                ShortLine(name: "Address") {
                    TextField("", text: $host, prompt: Text(verbatim: "vpn.example.com")).accessibilityLabel("Address of the server")
                    Text("Port")
                    TextField("", text: $port, prompt: Text(verbatim: "1194")).frame(width: 62).accessibilityLabel("Port of the server")
                    Pick("Protocol", [(false, "UDP"), (true, "TCP")], $tcp)
                }
            }
        }
        if typed {
            VStack(alignment: .leading, spacing: 10) {
                Topic("How you sign in")
                Ways([(.password, "Password"), (.certificate, "Certificate"), (.both, "Both")], $signIn)
            }
        }
        VStack(alignment: .leading, spacing: 10) {
            Topic(typed ? "Files" : "Profile")
            Rows {
                if network != nil || byFile { profileRow }
                if typed { files }
            }
            if typed { more } else { about }
        }
    }

    private var profileRow: some View {
        FileRow(title: "Profile", name: profile?.name, kept: network?.file, none: network == nil ? "The .ovpn file you got for your server" : "None",
                choose: { if let p = model.pickProfile() { profile = p } }, clear: { profile = nil })
    }

    /// What a chosen profile says.
    @ViewBuilder private var about: some View {
        if let p = profile.flatMap({ try? VPNProfile($0.text) }) {
            VStack(alignment: .leading, spacing: 0) {
                Fact("Server", p.server, lines: 2)
                Fact("Signs in with", p.asksPassword ? (p.codePrompt == nil ? "A password" : "A password and a one-time code") : "The key in the profile")
            }
            .padding(.horizontal, 14).padding(.vertical, 10)
            .background(Tint.well, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        } else { Dim("It fills in the rest. Routing and DNS are still yours to choose.") }
    }

    @ViewBuilder private var files: some View {
        if network != nil { Rule() }
        if signIn != .password {
            FileRow(title: "Certificate", name: own.isEmpty ? nil : own.map(\.name).joined(separator: ", "), kept: kept(parts?.certificate), none: "A .p12 file, or the certificate and its key",
                    choose: { if let f = model.pick("Choose a .p12 file, or the certificate and its key together", several: true) { own = f } }, clear: { own = []; passphrase = "" })
            Rule()
        }
        FileRow(title: "Server's CA", name: authority?.name, kept: kept(parts?.authority), none: network == nil ? "Optional. Without it, you compare a fingerprint" : "Optional",
                choose: { authority = model.pick("Choose the certificate of the authority (CA) that signed the server's certificate")?.first ?? authority }, clear: { authority = nil })
        Rule()
        FileRow(title: "TLS key", name: tlsKey?.name, kept: noTLSKey ? nil : kept(parts?.tlsKey), none: "Only if your server uses one",
                choose: { tlsKey = model.pick("Choose the server's TLS key, also called the static key")?.first ?? tlsKey }, clear: { tlsKey = nil }, drop: { noTLSKey = true })
        if let n = network, n.fingerprint != nil, authority == nil {
            Rule()
            HStack(spacing: 7) {
                Text("Fingerprint").frame(width: 96, alignment: .leading)
                Text("You compared it yourself").font(.system(size: 12.5)).foregroundStyle(Tint.dim)
                Spacer(minLength: 0)
                Button("Compare again…") { model.ask({ try $0.look(n.id) }, then: { seen = $0 }) }.buttonStyle(.pill(.soft, 25, padding: 11)).disabled(model.busy)
                    .help("For when the server has a new certificate")
            }
            .lineLimit(1).font(.system(size: 13)).padding(.leading, 12).padding(.trailing, 6).frame(height: 36)
        }
    }

    /// What a chosen file needs to be told.
    @ViewBuilder private var more: some View {
        if signIn != .password, needsP12 {
            HStack(spacing: 10) {
                Text("Passphrase of the certificate")
                SecureField("", text: $passphrase).textFieldStyle(.roundedBorder).accessibilityLabel("Passphrase of the certificate")
            }
            .font(.system(size: 13))
        }
        if tlsKey != nil {
            HStack(spacing: 10) {
                Text("The TLS key is for").font(.system(size: 13))
                Pick("Use of the TLS key", [(.crypt, "tls-crypt"), (.auth, "tls-auth")], $tlsUse)
                if tlsUse == .auth { Pick("Digest", VPNServer.digests.map { ($0, $0) }, $digest) }
            }
        }
    }

    // MARK: Routing and DNS

    @ViewBuilder private var routingPart: some View {
        Topic("What goes through the tunnel")
        Way("Split tunnel", "Only your networks. Everything else goes straight to the internet.", on: !routing.full, pick: { routing.full = false }) {
            let list = routing.list(from: network?.sent)
            Rows {
                // A long list scrolls, and half a row shows that there is more.
                if list.count > 4 {
                    ScrollViewReader { to in
                        ScrollView { networkRows(list) }.frame(height: 157).onChange(of: added, initial: true) { _, new in to.scrollTo(new, anchor: .bottom) }
                    }
                    Rule()
                } else { networkRows(list) }
                if routing.sent, network?.sent == nil {
                    ListRow(text: "The server's networks", from: "Known once connected") { routing.sent = false }
                    Rule()
                } else if list.isEmpty {
                    Text(routing.sent ? "This server sent no networks. Add yours." : "No networks yet. Add yours.").foregroundStyle(Tint.amber)
                        .padding(.horizontal, 12).frame(maxWidth: .infinity, minHeight: 34, alignment: .leading)
                    Rule()
                }
                AddRow(hint: "Add a network, such as 192.168.1.0/24", text: $newNetwork) { addNetwork() }
            }
            .onChange(of: newNetwork) { _, _ in badNetwork = false }
            if badNetwork { Wrong("Type a network, such as 10.40.20.0/24, or one address.") }
            if !routing.sent {
                Button("Use the server's networks again") { routing.followServer(network?.sent) }.buttonStyle(.plain)
                    .font(.system(size: 12.5, weight: .semibold)).foregroundStyle(Tint.link)
            }
        }
        Way("Full tunnel", "Everything, including internet traffic.", on: routing.full, pick: { routing.full = true }) {
            Toggle("Keep printers and other local devices reachable", isOn: $routing.near).toggleStyle(.checkbox)
        }
        Rule()
        Toggle(isOn: $routing.block) {
            VStack(alignment: .leading, spacing: 1) {
                Text("Block what tries to leave outside the tunnel").font(.system(size: 13))
                Dim(routing.full ? "Also while \(who) connects again. Your internet waits until it is back." : "A Wi-Fi can try to lead your networks elsewhere. The internet is not affected.")
            }
        }
        .toggleStyle(.checkbox)
    }

    private func networkRows(_ list: [(network: String, sent: Bool)]) -> some View {
        VStack(spacing: 0) {
            ForEach(list, id: \.network) { n in
                ListRow(text: n.network, from: n.sent ? "From the server" : "Added by you") {
                    routing.leaveOut(n.network, from: network?.sent)
                    added = ""
                }
                Rule()
            }
        }
    }

    /// False when what is typed isn't a network.
    @discardableResult private func addNetwork() -> Bool {
        guard !clean(newNetwork).isEmpty else { return true }
        guard let n = VPNRouting.network(newNetwork) else { badNetwork = true; return false }
        if !routing.list(from: network?.sent).contains(where: { $0.network == n }) { routing.networks.append(n) }
        added = n
        newNetwork = ""
        return true
    }

    @ViewBuilder private var dnsPart: some View {
        Topic("Which DNS this Mac uses")
        Way("This Mac's DNS", "Nothing changes.", on: routing.dns == .usual, bare: !routing.full, pick: { routing.dns = .usual }) {
            Text("With Full tunnel, names are still looked up outside the tunnel.").font(.system(size: 12.5)).foregroundStyle(Tint.amber)
                .fixedSize(horizontal: false, vertical: true)
        }
        Way("Remote server", "The DNS \(who) sends, through the tunnel.", on: routing.dns == .server, pick: { routing.dns = .server }) {
            let sent = network?.sentDNS
            Rows {
                if let sent, sent.isEmpty {
                    Text("This server sent none. Set a DNS server in its OpenVPN settings and connect again, or use your own.").foregroundStyle(Tint.amber).fixedSize(horizontal: false, vertical: true).padding(.horizontal, 12).padding(.vertical, 8).frame(maxWidth: .infinity, minHeight: 34, alignment: .leading)
                } else if let sent {
                    ForEach(sent, id: \.self) { s in
                        if s != sent.first { Rule() }
                        ListRow(text: s, from: "From the server")
                    }
                } else { ListRow(text: "The server's DNS", from: "Known once connected") }
            }
            if network?.state == "up", sent?.isEmpty == false {
                Text("Changed on the server? Connect again to get it.").font(.system(size: 12.5)).foregroundStyle(Tint.dim)
            }
            onlyFor
        }
        Way("Your own", "A DNS server you choose, through the tunnel.", on: routing.dns == .custom, pick: { routing.dns = .custom }) {
            Rows {
                ForEach(routing.servers, id: \.self) { s in
                    ListRow(text: s) { routing.servers.removeAll { $0 == s } }
                    Rule()
                }
                AddRow(hint: "Add a DNS server, such as 10.40.1.2", text: $newServer) { addServer() }
            }
            .onChange(of: newServer) { _, _ in badServer = false }
            if badServer { Wrong(routing.servers.count >= 4 ? "There is room for four." : "Type an address, such as 10.40.1.2.") }
            onlyFor
        }
    }

    private var onlyFor: some View {
        HStack(spacing: 10) {
            Text("Only for names ending in")
            TextField("", text: $domains, prompt: Text("Every name")).textFieldStyle(.roundedBorder).accessibilityLabel("Only for names ending in")
                .help("Such as home.lan. Separate several with commas. All other names stay with this Mac's DNS.")
        }
    }

    /// False when what is typed isn't an address, or is one too many.
    @discardableResult private func addServer() -> Bool {
        guard !clean(newServer).isEmpty else { return true }
        guard let new = try? VPNRouting.addresses(newServer) else { badServer = true; return false }
        let all = routing.servers + new.filter { !routing.servers.contains($0) }
        guard all.count <= 4 else { badServer = true; return false }
        routing.servers = all
        newServer = ""
        return true
    }

    // MARK: Saving

    private func save() {
        // What was typed and not added yet counts too.
        guard routing.full || addNetwork() else { part = .routing; return }
        guard routing.dns != .custom || addServer() else { part = .dns; return }
        var r = routing
        r.domains = [domains]
        let wanted = r, n = clean(name), file = profile, typed = byFile ? nil : ServerFields(
            host: host, port: clean(port), tcp: tcp, asksPassword: signIn != .certificate, certificate: signIn != .password, own: own.map(\.data), passphrase: Secret(Data(passphrase.utf8)),
            authority: authority?.data, tlsKey: tlsKey?.data, noTLSKey: noTLSKey, tlsUse: tlsUse, digest: digest, oldCompression: oldCompression)
        if let id = network?.id {
            let now = parts, again = reconnects
            return model.ask({ networks in
                guard file == nil, let now, let typed else { return try networks.edit(id, name: n, profile: file?.text, file: file?.name, routing: wanted) }
                try networks.edit(id, name: n, server: typed.server().remote, parts: typed.edit(now), routing: wanted)
            }, then: {
                model.sheet = nil
                // It is off now if it needs a login.
                if again, let n = model.network(id), !n.isOn { model.afterSheet { model.turn(n, on: true) } }
            })
        }
        model.ask({ networks -> Next in
            guard let typed else {
                return .done(try networks.add(name: n, profile: file?.text ?? "", file: file?.name, routing: wanted))
            }
            let s = try typed.described()
            if s.needsLook { return .compare(s, try networks.look(s.profile())) }
            return .done(try networks.add(name: n, profile: s.profile().text, routing: wanted))
        }, then: { r in
            switch r {
            case .compare(let s, let f): found = (s, f)
            case .done: model.sheet = nil
            }
        })
    }

    private func add(_ s: VPNServer) {
        let n = clean(name)
        var r = routing
        r.domains = [domains]
        let wanted = r
        model.ask({ try $0.add(name: n, profile: s.profile().text, routing: wanted) }, then: { _ in model.sheet = nil })
    }
}

private struct NetworkServiceSheet: View {
    let network: VPNNetworks.Report
    let old: VPNNetworks.Report.Service?
    @ObservedObject private var model = NetworksModel.shared
    @State private var name = ""
    @State private var there = ""
    @State private var local = ""

    private var address: VPNAddress? { VPNAddress(there) }
    private var localPort: Int? { Int(local.trimmingCharacters(in: .whitespaces)) }

    var body: some View {
        let a = address, here = localPort ?? old?.localPort
        Asks(title: old.map { "Edit \($0.service.name)" } ?? "Add a service on \(network.name)", action: old == nil ? "Add" : "Save", width: 540,
             ready: !name.isEmpty && a != nil && (local.isEmpty || localPort != nil)) {
            Line(name: "Name") { TextField("", text: $name, prompt: Text(verbatim: "Grafana")) }
            Below("Address there") {
                TextField("", text: $there, prompt: Text(verbatim: "http://192.168.1.20:3000")).accessibilityLabel("Address there")
                Dim(old == nil ? "Start with http:// or https:// for a web page. Otherwise Tunnels goes by the port: 192.168.1.20:3000 opens in the browser, 192.168.1.20:22 doesn't. Add the page if it needs one, such as http://192.168.1.20:3000/admin/." : "It gets an Open button if it starts with http:// or https://. Add the page if it needs one, such as /admin/.")
            }
            Line(name: "Port here") { TextField("", text: $local, prompt: old == nil ? Text("Any free") : Text(verbatim: String(old?.localPort ?? 0))).frame(width: 90); Spacer(minLength: 0) }
            if let a {
                VStack(alignment: .leading, spacing: 0) {
                    Fact("On this Mac", here.map { VPNAddress.text("127.0.0.1", $0, old == nil && a.web == .none ? Forward.guessWeb(port: 0, targetPort: a.port) : a.web, page: a.page) } ?? "The same port, if it is free here", lines: 2)
                    if network.state == "up", let p = Wording.servicePath(network.exchange, network: network.name, web: old == nil && a.web == .none ? Forward.guessWeb(port: 0, targetPort: a.port) : a.web) { Fact("On the way", p, lines: 3) }
                }
                .padding(.horizontal, 14).padding(.vertical, 10)
                .background(Tint.well, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                if a.web == .https { Dim("The browser may warn you, because the certificate names the server and not 127.0.0.1.") }
            }
        } run: {
            guard let a = address else { return }
            let id = network.id, which = old?.id, p = localPort
            let s = ConnectService(name: name.trimmingCharacters(in: .whitespaces), host: a.host, port: a.port)
            model.change {
                if let which { try $0.editService(which, on: id, to: s, localPort: p, web: a.web, page: a.page) } else { try $0.addService(s, to: id, localPort: p, web: a.web, page: a.page) }
            }
        }
        .onAppear {
            guard let o = old, name.isEmpty else { return }
            (name, there, local) = (o.service.name, o.there, String(o.localPort))
        }
    }
}

private struct NetworkLogInSheet: View {
    let network: VPNNetworks.Report
    @ObservedObject private var model = NetworksModel.shared
    @State private var user = ""
    @State private var password = ""
    @State private var code = ""
    @State private var keep = true

    /// The saved one does for the user name that it belongs to.
    private var hasPassword: Bool { !password.isEmpty || network.keepsPassword && user == network.user }

    var body: some View {
        Asks(title: "Connect to \(network.name)", action: "Connect", ready: !user.isEmpty && hasPassword && (network.codePrompt == nil || !code.isEmpty)) {
            Line(name: "User name") { TextField("", text: $user) }
            Line(name: "Password") { SecureField("", text: $password, prompt: network.keepsPassword ? Text("Kept in the Keychain") : nil) }
            if let p = network.codePrompt { Line(name: "One-time code") { TextField("", text: $code, prompt: Text(verbatim: p)) } }
            Below("") {
                Toggle("Keep the password in this Mac's Keychain", isOn: $keep).toggleStyle(.checkbox)
                Dim(network.codePrompt == nil ? "Next time, Tunnels connects without asking. If your server wants a one-time code, turn this off and type the code and the password together, in the order your server wants."
                    : "Next time, Tunnels asks only for the code.")
            }
        } run: {
            let id = network.id, u = user.trimmingCharacters(in: .whitespaces), k = keep
            let p = password.isEmpty ? nil : Secret(Data(password.utf8)), c = code.isEmpty ? nil : Secret(Data(code.utf8))
            model.connect(id) { try $0.connect(id, user: u, password: p, code: c, keep: k) }
        }
        .onAppear { user = network.user ?? "" }
        .onDisappear { password = ""; code = "" }
    }
}

private struct NetworkLogSheet: View {
    let network: VPNNetworks.Report
    @ObservedObject private var model = NetworksModel.shared
    @State private var lines: [String] = []
    var body: some View {
        SheetFrame(title: "Log of \(network.name)", width: 640, saysProblem: false) {
            ScrollView {
                Text(verbatim: lines.isEmpty ? "Nothing yet." : lines.joined(separator: "\n"))
                    .font(.system(size: 12, design: .monospaced)).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(12)
            }
            .frame(height: 320)
            .background(Tint.well, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        } foot: {
            Button { AppModel.shared.copy(lines.joined(separator: "\n"), toast: "Copied the log") } label: { Tag("Copy", .copy) }.buttonStyle(.pill(.soft, 32)).disabled(lines.isEmpty)
            Spacer(minLength: 0)
            Button("Done") { model.sheet = nil }.buttonStyle(.pill(.primary, 32)).keyboardShortcut(.defaultAction)
        }
        .onAppear { lines = model.networks.log(network.id) }
    }
}
