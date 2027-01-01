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
            }
        }
    }

    /// The page's Networks half is shown: it comes first.
    @Published var shown = true
    @Published private(set) var list: [VPNNetworks.Report] = []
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
            let all = n.reports
            DispatchQueue.main.async { MainActor.assumeIsolated { NetworksModel.shared.list = all } }
        }
        let d = device
        n.device = { d.isInstalled ? d.socket : nil }
        // For `tunnels vpn`.
        for c in VPNNetworks.commands { manager.extraCommands[c] = { n.handle($0) } }
        list = n.reports
        work.async { n.start() }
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
    private func afterSheet(_ body: @escaping @MainActor () -> Void) {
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

private struct NetworkGroup: View {
    let network: VPNNetworks.Report
    @ObservedObject private var model = NetworksModel.shared
    @EnvironmentObject private var app: AppModel

    /// Where the names begin, so that the services stand under their network.
    private static let indent: CGFloat = 60

    var body: some View {
        let n = network
        VStack(alignment: .leading, spacing: 0) {
            head
            Rule()
            if let p = n.problem { why(p) }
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
            }
            .lineLimit(1)
            .accessibilityElement(children: .combine)
            Spacer(minLength: 8)
            IconMenu(glyph: .more, label: "More for \(n.name)", size: 26) {
                Button("Edit…") { model.ask(.edit(n.id, .server)) }
                Button("Routing and DNS…") { model.ask(.edit(n.id, .routing)) }
                if n.state == "up" { Button("Look again") { model.change { try $0.check(n.id) } } }
                if n.keepsPassword { Button("Forget the password") { model.change { try $0.forgetPassword(n.id) } } }
                Button("Log…") { model.ask(.log(n.id)) }
                Divider()
                Button("Remove…", role: .destructive) { model.ask(.remove(n.id)) }
            }
            Toggle("Connect to \(n.name)", isOn: Binding(get: { n.isOn }, set: { model.turn(n, on: $0) }))
                .toggleStyle(Switch()).disabled(model.busy)
        }
        .padding(.horizontal, 14).padding(.vertical, 12)
        .background(Tint.side)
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
                if n.needsDevice, n.isOn, n.whole {
                    fix("Allow…") { model.ask(.allow(n.id)) }
                } else if say.wrong, n.dns == nil || n.dns == "on", !n.wholeFailed, !n.routing.full {
                    fix("Add networks…") { model.ask(.edit(n.id, .routing)) }
                } else if say.wrong, n.dns != nil {
                    fix("Change the DNS…") { model.ask(.edit(n.id, .dns)) }
                }
            }
            Spacer(minLength: 8)
            Toggle("Reach the whole network of \(n.name)", isOn: Binding(get: { n.whole }, set: { model.whole(n.id, $0) }))
                .toggleStyle(Switch()).disabled(model.busy || !n.isOn)
        }
        .padding(EdgeInsets(top: 9, leading: Self.indent, bottom: 9, trailing: 14))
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
            }
        }
        .foregroundStyle(Tint.text)
        .background(Tint.card)
        .tint(Tint.blue)
    }

    private func allow(_ n: VPNNetworks.Report) -> some View {
        Asks(title: "Reach the whole network of \(n.name)?", action: "Allow…", width: 440, ready: true) {
            Dim(Wording.vpnAllow(n))
            Dim("macOS asks for an administrator the first time.")
        } run: { model.allow(n.id) }
    }

    private var disallow: some View {
        Asks(title: "Stop allowing whole networks?", action: "Remove", kind: .danger, ready: true) {
            Dim("The program that an administrator allowed is removed from this Mac. Your networks stay, and reach only the services you added.")
        } run: { model.disallow() }
    }

    private func remove(_ n: VPNNetworks.Report) -> some View {
        Asks(title: "Remove \(n.name)?", action: "Remove", kind: .danger, ready: true) {
            Dim("The connection ends, and its services, its profile with the key in it, and a kept password are deleted from this Mac. Nothing on the server changes. To stop this Mac's key from working, revoke its certificate there.")
        } run: { model.change { try $0.remove(n.id) } }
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

/// A file that was chosen, or a button to choose one. `kept` says that the
/// network has one already, which a new one replaces.
private struct FileLine: View {
    let title: String, name: String?
    var kept: String?
    let none: String
    var hint: String?
    let choose: () -> Void, clear: () -> Void
    var drop: (() -> Void)?
    var body: some View {
        Below(title) {
            HStack(spacing: 9) {
                let verb = name != nil ? (kept == nil ? "Remove" : "Undo") : kept == nil ? "Choose…" : "Replace…"
                Button(verb) { if name == nil { choose() } else { clear() } }.buttonStyle(.pill(.soft, 26, padding: 11))
                    .accessibilityLabel("\(verb) \(title)")
                if name == nil, kept != nil, let drop { Button("Remove", action: drop).buttonStyle(.pill(.soft, 26, padding: 11)).accessibilityLabel("Remove \(title)") }
                Text(verbatim: name ?? kept ?? none).font(.system(size: 13)).foregroundStyle(Tint.dim).lineLimit(1).truncationMode(.middle)
            }
            if let hint { Dim(hint) }
        }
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

private struct ServerLine: View {
    @Binding var host: String
    @Binding var port: String
    @Binding var tcp: Bool
    var body: some View {
        Below("Server") {
            HStack(spacing: 8) {
                TextField("", text: $host, prompt: Text(verbatim: "vpn.example.com or its IP address")).accessibilityLabel("Server")
                Text("Port").foregroundStyle(Tint.dim)
                TextField("", text: $port, prompt: Text(verbatim: "1194")).frame(width: 66).accessibilityLabel("Port of the server")
            }
            Pick("Protocol", [(false, "UDP"), (true, "TCP")], $tcp)
        }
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
    private enum Next { case compare(VPNServer, String), done }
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
    @State private var servers = ""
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
            Asks(title: network.map { "Edit \($0.name)" } ?? "Add a network", action: network != nil ? "Save" : byFile || authority != nil ? "Add" : "Continue", width: 580, ready: ready, content: {
                Pick("Settings", NetworksModel.Part.allCases.map { ($0, $0.rawValue) }, $part)
                VStack(alignment: .leading, spacing: 14) {
                    switch part {
                    case .server: serverPart
                    case .routing: routingPart
                    case .dns: dnsPart
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 300, alignment: .topLeading)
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
        servers = n.routing.servers.joined(separator: ", ")
        domains = n.routing.domains.joined(separator: ", ")
        model.ask({ try $0.parts(n.id) }, then: { p in
            parts = p
            (host, port, tcp) = (p.remote.host, String(p.remote.port), p.remote.tcp)
            signIn = p.asksPassword ? (p.certificate ? .both : .password) : .certificate
            oldCompression = p.oldCompression
        })
    }

    // MARK: Server

    /// Where what is in use came from.
    private func kept(_ has: Bool?) -> String? { has == true ? network?.file.map { "From \($0)" } ?? "Saved" : nil }

    @ViewBuilder private var serverPart: some View {
        if network == nil { Pick("How", [(false, "Type the server"), (true, "Use a profile file")], $byFile) }
        Line(name: "Name") { TextField("", text: $name, prompt: Text(verbatim: "Office")) }
        if network == nil, byFile { profileLine }
        else {
            if profile == nil { fields }
            if let n = network {
                profileLine
                if n.fingerprint != nil, profile == nil, authority == nil {
                    Below("Certificate") {
                        Button("Look at it again…") { model.ask({ try $0.look(n.id) }, then: { seen = $0 }) }
                            .buttonStyle(.pill(.soft, 26, padding: 11)).disabled(model.busy)
                        Dim("If the server has a new certificate, you compare its fingerprint here.")
                    }
                }
            }
        }
    }

    @ViewBuilder private var profileLine: some View {
        FileLine(title: "Profile", name: profile?.name, kept: network?.file, none: network == nil ? "No file" : "None",
                 hint: network == nil ? "The .ovpn file you got for your server. It fills in the rest. Routing and DNS are still yours to choose, here or later."
                     : "A new file replaces the server settings above. Your services, routing and DNS stay.",
                 choose: { if let p = model.pickProfile() { profile = p } }, clear: { profile = nil })
        if let p = profile.flatMap({ try? VPNProfile($0.text) }) {
            VStack(alignment: .leading, spacing: 0) {
                Fact("Server", p.server, lines: 2)
                Fact("Signs in with", p.asksPassword ? (p.codePrompt == nil ? "A password" : "A password and a one-time code") : "The key in the profile")
            }
            .padding(.horizontal, 14).padding(.vertical, 10)
            .background(Tint.well, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            if network == nil { Dim("A profile can hold a private key, so Tunnels keeps it in the Keychain of this Mac. Delete the file if you don't need it.") }
        }
    }

    @ViewBuilder private var fields: some View {
        ServerLine(host: $host, port: $port, tcp: $tcp)
        Below("Sign in with") { Pick("Sign in with", [(.password, "Password"), (.certificate, "Certificate"), (.both, "Both")], $signIn) }
        if signIn != .password {
            FileLine(title: "Certificate", name: own.isEmpty ? nil : own.map(\.name).joined(separator: ", "), kept: kept(parts?.certificate), none: "A .p12 file, or the certificate and its key",
                     choose: { if let f = model.pick("Choose a .p12 file, or the certificate and its key together", several: true) { own = f } }, clear: { own = []; passphrase = "" })
            if needsP12 { Line(name: "Its passphrase") { SecureField("", text: $passphrase) } }
        }
        FileLine(title: "Server's CA", name: authority?.name, kept: kept(parts?.authority), none: "Optional",
                 hint: network == nil && authority == nil ? "Without it, you compare the server's fingerprint yourself, once." : nil,
                 choose: { authority = model.pick("Choose the certificate of the authority (CA) that signed the server's certificate")?.first ?? authority }, clear: { authority = nil })
        FileLine(title: "TLS key", name: tlsKey?.name, kept: noTLSKey ? nil : kept(parts?.tlsKey), none: "Only if the server uses one",
                 choose: { tlsKey = model.pick("Choose the server's TLS key, also called the static key")?.first ?? tlsKey }, clear: { tlsKey = nil }, drop: { noTLSKey = true })
        if tlsKey != nil {
            Below("Its use") {
                HStack(spacing: 10) {
                    Pick("Use of the TLS key", [(.crypt, "tls-crypt"), (.auth, "tls-auth")], $tlsUse)
                    if tlsUse == .auth { Pick("Digest", VPNServer.digests.map { ($0, $0) }, $digest) }
                }
            }
        }
        Below("Older server") {
            Toggle("It has the old comp-lzo setting", isOn: $oldCompression).toggleStyle(.checkbox)
            Dim("Try this if the network connects and nothing answers.")
        }
    }

    // MARK: Routing and DNS

    @ViewBuilder private var routingPart: some View {
        Below("Tunnel") {
            Pick("Tunnel", [(false, "Split tunnel"), (true, "Full tunnel")], $routing.full)
            Dim(routing.full ? "All traffic of this Mac goes through \(who), including the internet."
                : "Only the networks below go through \(who). All other traffic goes straight to the internet, outside the tunnel.")
        }
        if routing.full {
            Below("Near this Mac") { Toggle("Still reach printers and other devices here", isOn: $routing.near).toggleStyle(.checkbox) }
            Below("Good to know") {
                Dim("The server has to pass internet traffic on. IPv6 pauses meanwhile, so nothing goes around the tunnel. Only one network at a time can be a full tunnel. If it drops, this Mac goes back to its usual internet until it reconnects.")
            }
        } else {
            Below("Networks to route") {
                Toggle("The ones the server sends", isOn: $routing.sent).toggleStyle(.checkbox)
                Dim(network?.sent.map { $0.isEmpty ? "This server sent none" : $0.joined(separator: ", ") } ?? "Known after the first connection").padding(.leading, 20)
                ForEach(routing.networks, id: \.self) { n in
                    HStack {
                        Text(verbatim: n).monospacedDigit()
                        Spacer(minLength: 0)
                        Button { routing.networks.removeAll { $0 == n } } label: { Icon(.close, 14).foregroundStyle(Tint.dim).frame(width: 26, height: 26).contentShape(Rectangle()) }
                            .buttonStyle(.plain).accessibilityLabel("Remove \(n)")
                    }
                    .padding(EdgeInsets(top: 2, leading: 11, bottom: 2, trailing: 4))
                    .background(Tint.well, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
                HStack(spacing: 8) {
                    TextField("", text: $newNetwork, prompt: Text(verbatim: "192.168.1.0/24")).accessibilityLabel("A network to route")
                        .onSubmit { addNetwork() }
                        .onChange(of: newNetwork) { _, _ in badNetwork = false }
                    Button("Add") { addNetwork() }.buttonStyle(.pill(.soft, 26, padding: 11)).disabled(clean(newNetwork).isEmpty)
                }
                if badNetwork { Text("Type a network, such as 10.0.20.0/24, or one address.").font(.system(size: 12.5)).foregroundStyle(Tint.red) }
            }
        }
        Below("When it connects") {
            Toggle("Turn on Whole network by itself", isOn: $routing.byItself).toggleStyle(.checkbox)
            Dim("It always turns off when you disconnect.").padding(.leading, 20)
        }
    }

    /// False when what is typed isn't a network.
    @discardableResult private func addNetwork() -> Bool {
        guard !clean(newNetwork).isEmpty else { return true }
        guard let n = VPNRouting.network(newNetwork) else { badNetwork = true; return false }
        if !routing.networks.contains(n) { routing.networks.append(n) }
        newNetwork = ""
        return true
    }

    @ViewBuilder private var dnsPart: some View {
        Below("DNS server") {
            Pick("DNS server", [(.usual, "Leave as it is"), (.server, "From the server"), (.custom, "Custom")], $routing.dns)
            Dim(routing.dns == .usual ? "This Mac keeps the DNS it uses now."
                : routing.dns == .server ? "This Mac uses the DNS that \(who) sends, through the tunnel." + (network?.sentDNS.map { $0.isEmpty ? " It sent none so far." : " It sent \($0.joined(separator: ", "))." } ?? "")
                : "This Mac uses your own DNS server behind \(who), through the tunnel.")
        }
        if routing.dns == .custom {
            Below("Addresses") {
                TextField("", text: $servers, prompt: Text(verbatim: "10.0.1.254")).accessibilityLabel("Addresses")
                Dim("One or more, with commas. Asked through the tunnel.")
            }
        }
        if routing.dns != .usual {
            Below("Only for") {
                TextField("", text: $domains, prompt: Text("Every name")).accessibilityLabel("Only for")
                Dim("Optional. Names that end in these, such as home.lan, go to this server. All others stay with your usual DNS.")
            }
        }
        Dim("Used while Whole network is on. Your usual DNS comes back when it is off.").padding(.leading, 130)
    }

    // MARK: Saving

    private func save() {
        guard addNetwork() else { part = .routing; return }
        var r = routing
        r.servers = [servers]
        r.domains = [domains]
        let wanted = r, n = clean(name), file = profile, typed = byFile ? nil : ServerFields(
            host: host, port: clean(port), tcp: tcp, asksPassword: signIn != .certificate, certificate: signIn != .password, own: own.map(\.data), passphrase: Secret(Data(passphrase.utf8)),
            authority: authority?.data, tlsKey: tlsKey?.data, noTLSKey: noTLSKey, tlsUse: tlsUse, digest: digest, oldCompression: oldCompression)
        if let id = network?.id {
            let now = parts
            return model.change { networks in
                guard file == nil, let now, let typed else { return try networks.edit(id, name: n, profile: file?.text, file: file?.name, routing: wanted) }
                try networks.edit(id, name: n, server: typed.server().remote, parts: typed.edit(now), routing: wanted)
            }
        }
        model.ask({ networks -> Next in
            guard let typed else {
                _ = try networks.add(name: n, profile: file?.text ?? "", file: file?.name, routing: wanted)
                return .done
            }
            let s = try typed.described()
            if s.needsLook { return .compare(s, try networks.look(s.profile())) }
            _ = try networks.add(name: n, profile: s.profile().text, routing: wanted)
            return .done
        }, then: { r in
            if case .compare(let s, let f) = r { found = (s, f) } else { model.sheet = nil }
        })
    }

    private func add(_ s: VPNServer) {
        let n = clean(name)
        var r = routing
        r.servers = [servers]
        r.domains = [domains]
        let wanted = r
        model.change { _ = try $0.add(name: n, profile: s.profile().text, routing: wanted) }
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
                Dim(old == nil ? "Start with http:// or https:// for a web page. Otherwise Tunnels goes by the port: 192.168.1.20:3000 opens in the browser, 192.168.1.20:22 doesn't." : "It gets an Open button if it starts with http:// or https://.")
            }
            Line(name: "Port here") { TextField("", text: $local, prompt: old == nil ? Text("Any free") : Text(verbatim: String(old?.localPort ?? 0))).frame(width: 90); Spacer(minLength: 0) }
            if let a {
                VStack(alignment: .leading, spacing: 0) {
                    Fact("On this Mac", here.map { VPNAddress.text("127.0.0.1", $0, old == nil && a.web == .none ? Forward.guessWeb(port: 0, targetPort: a.port) : a.web) } ?? "The same port, if it is free here", lines: 2)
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
                if let which { try $0.editService(which, on: id, to: s, localPort: p, web: a.web) } else { try $0.addService(s, to: id, localPort: p, web: a.web) }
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
