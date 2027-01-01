import AppKit
import Security
import SwiftUI
import TunnelsCore

// Networks reached through a firewall's own OpenVPN server, on the Connect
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

    enum Sheet: Identifiable, Equatable {
        case add
        /// Another service, or a change to one.
        case service(UUID, UUID?)
        case edit(UUID), logIn(UUID), log(UUID), remove(UUID)
        /// An administrator has to allow the whole network, or no longer does.
        case allow(UUID), disallow
        var id: String {
            switch self {
            case .add: return "add"
            case .service(let i, let s): return "service \(i) \(s?.uuidString ?? "")"
            case .edit(let i): return "edit \(i)"
            case .logIn(let i): return "login \(i)"
            case .log(let i): return "log \(i)"
            case .remove(let i): return "remove \(i)"
            case .allow(let i): return "allow \(i)"
            case .disallow: return "disallow"
            }
        }
    }

    /// The page's Networks half is shown.
    @Published var shown = false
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
        if n.needsLogin { ask(.logIn(n.id)) } else { change { try $0.connect(n.id) } }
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
        guard let f = pick("Choose the OpenVPN profile (.ovpn) that you exported from the firewall")?.first else { return nil }
        let text = String(decoding: f.data, as: UTF8.self)
        do { _ = try VPNProfile(text) } catch {
            problem = Wording.vpn(error)
            return nil
        }
        return (f.name, text)
    }
}

// MARK: - The page

private extension VPNNetworks.Report {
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
    var isOn: Bool { ["up", "connecting", "waiting"].contains(state) }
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
                            Text(model.list.contains(where: \.whole) ? "With Whole network on, every app on this Mac reaches that network. Nothing there can open a connection to this Mac."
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
                Text("Reach services behind your firewall").font(.system(size: 22, weight: .bold)).accessibilityAddTraits(.isHeader)
                Text("Tunnels connects straight to the OpenVPN server of your firewall, such as OPNsense, and opens the services you choose on 127.0.0.1 here. They need no Tunnels, and this Mac needs no VPN app.")
                    .font(.system(size: 13.5)).lineSpacing(3).foregroundStyle(Tint.dim).multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true).frame(maxWidth: 560)
            }
            Button("Add a network…") { model.ask(.add) }.buttonStyle(.pill(.primary, 34))
            Text("Type your server, or use a profile file (.ovpn) from the firewall.").font(.system(size: 12.5)).foregroundStyle(Tint.dim)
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
                Button("Edit…") { model.ask(.edit(n.id)) }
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
            VStack(alignment: .leading, spacing: 1) {
                Text("Whole network").font(.system(size: 14, weight: .semibold)).foregroundStyle(Tint.text)
                Text(verbatim: say.text).font(.system(size: 12.5)).foregroundStyle(say.wrong ? Tint.amber : Tint.dim).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 8)
            Toggle("Reach the whole network of \(n.name)", isOn: Binding(get: { n.whole }, set: { model.whole(n.id, $0) }))
                .toggleStyle(Switch()).disabled(model.busy)
        }
        .padding(EdgeInsets(top: 9, leading: Self.indent, bottom: 9, trailing: 14))
    }

    private func why(_ p: String) -> some View {
        let n = network, failed = n.state == "failed"
        return VStack(alignment: .leading, spacing: 10) {
            Text(p).font(.system(size: 13)).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            if failed {
                HStack(spacing: 7) {
                    Button(n.needsLogin ? "Sign in again…" : "Try again") { model.turn(n, on: true) }.buttonStyle(.pill(.primary, 26, padding: 11))
                    Button { model.ask(.log(n.id)) } label: { Tag("Log", .log) }.buttonStyle(.pill(.soft, 26, padding: 11))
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
            case .add: AddNetworkSheet()
            case .service(let id, let which): if let n = model.network(id) { NetworkServiceSheet(network: n, old: n.services.first { $0.id == which }) }
            case .edit(let id): if let n = model.network(id) { EditNetworkSheet(network: n) }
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
        Asks(title: "Reach the whole network of \(n.name)?", action: "Allow…", ready: true) {
            Dim("Every app on this Mac then reaches every address there that the firewall allows, such as 10.0.1.20, without adding it as a service. That includes apps you didn't think of, so leave this off if you only need a few services.")
            Dim("Your other traffic and your DNS stay as they are: use addresses, not names. Nothing on that network can open a connection to this Mac.")
            Dim("macOS asks for an administrator once, to install a small program that makes the network device. You can remove it again at the bottom of the Networks page.")
        } run: { model.allow(n.id) }
    }

    private var disallow: some View {
        Asks(title: "Stop allowing whole networks?", action: "Remove", kind: .danger, ready: true) {
            Dim("The program that an administrator allowed is removed from this Mac. Your networks stay, and reach only the services you added.")
        } run: { model.disallow() }
    }

    private func remove(_ n: VPNNetworks.Report) -> some View {
        Asks(title: "Remove \(n.name)?", action: "Remove", kind: .danger, ready: true) {
            Dim("The connection ends, and its services, its profile with the key in it, and a kept password are deleted from this Mac. Nothing on the firewall changes. To stop this Mac's key from working, revoke its certificate there.")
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

/// A file that was chosen, or a button to choose one.
private struct FileLine: View {
    let title: String, name: String?, hint: String
    let choose: () -> Void, clear: () -> Void
    var body: some View {
        Below(title) {
            HStack(spacing: 9) {
                Button(name == nil ? "Choose…" : "Remove") { if name == nil { choose() } else { clear() } }.buttonStyle(.pill(.soft, 26, padding: 11))
                    .accessibilityLabel(name == nil ? "Choose: \(title)" : "Remove \(name ?? "")")
                Text(verbatim: name ?? "None").font(.system(size: 13)).foregroundStyle(Tint.dim).lineLimit(1).truncationMode(.middle)
            }
            Dim(hint)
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

private struct FirewallLine: View {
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
        Text("Compare this SHA-256 fingerprint of \(server) with the server certificate on your firewall.")
            .font(.system(size: 13)).fixedSize(horizontal: false, vertical: true)
        Text(verbatim: fingerprint[..<half] + "\n" + fingerprint[half...].drop { $0 == ":" })
            .font(.system(size: 12, design: .monospaced)).lineSpacing(3).textSelection(.enabled)
            .padding(12).frame(maxWidth: .infinity, alignment: .leading)
            .background(Tint.well, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        Dim("Your password has not been sent. Tunnels remembers this certificate, and stops if the server ever shows another one.")
    }
}

private struct AddNetworkSheet: View {
    enum SignIn: Hashable { case password, certificate, both }
    private enum Next { case compare(VPNServer, String), added(UUID) }
    @ObservedObject private var model = NetworksModel.shared
    @State private var byFile = false
    @State private var whole = false
    @State private var name = ""
    @State private var host = ""
    @State private var port = "1194"
    @State private var tcp = false
    @State private var signIn = SignIn.password
    @State private var own: [(name: String, data: Data)] = []
    @State private var passphrase = ""
    @State private var authority: (name: String, data: Data)?
    @State private var tlsKey: (name: String, data: Data)?
    @State private var tlsUse = VPNServer.TLSKey.crypt
    @State private var digest = "SHA1"
    @State private var oldCompression = false
    @State private var profile: (name: String, text: String)?
    /// What the server showed, and what is added once it is confirmed.
    @State private var found: (server: VPNServer, fingerprint: String)?

    private var needsP12: Bool { own.contains { VPNServer.isP12($0.data) } }
    private var ready: Bool {
        guard !name.trimmingCharacters(in: .whitespaces).isEmpty else { return false }
        if byFile { return profile != nil }
        return !host.trimmingCharacters(in: .whitespaces).isEmpty && (signIn == .password || !own.isEmpty)
    }

    var body: some View {
        if let f = found {
            Asks(title: "Is this your firewall?", action: "It matches, add it", width: 540, ready: true) {
                FingerprintCard(server: f.server.remote.host, fingerprint: f.fingerprint)
            } run: {
                var s = f.server
                s.fingerprint = f.fingerprint
                add(s)
            }
        } else {
            Asks(title: "Add a network", action: byFile || authority != nil ? "Add" : "Continue", width: 560, ready: ready, content: { form }, run: next)
                .onAppear { if model.list.isEmpty, name.isEmpty { name = "Home" } }
        }
    }

    @ViewBuilder private var form: some View {
        Pick("How", [(false, "Type the server"), (true, "Use a profile file")], $byFile)
        Line(name: "Name") { TextField("", text: $name, prompt: Text(verbatim: "Office")) }
        if byFile {
            FileLine(title: "Profile", name: profile?.name, hint: "The .ovpn file from the firewall. It says everything else. On OPNsense: VPN, OpenVPN, Client Export, with the type File Only.",
                     choose: { if let p = model.pickProfile() { profile = p } }, clear: { profile = nil })
            if let p = profile.flatMap({ try? VPNProfile($0.text) }) {
                VStack(alignment: .leading, spacing: 0) {
                    Fact("Firewall", p.server, lines: 2)
                    Fact("Signs in with", p.asksPassword ? (p.codePrompt == nil ? "A password" : "A password and a one-time code") : "The key in the profile")
                }
                .padding(.horizontal, 14).padding(.vertical, 10)
                .background(Tint.well, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                Dim("A profile can hold a private key, so Tunnels keeps it in the Keychain of this Mac. The file itself stays where it is: delete it if you don't need it.")
            }
        } else { typed }
        Below("Reach") {
            Pick("Reach", [(false, "Only the services I add"), (true, "The whole network")], $whole)
            Dim(whole ? "Every app on this Mac reaches every address there. macOS asks for an administrator the first time." : "No other app on this Mac can use that network. You can change this later.")
        }
    }

    private func added(_ id: UUID) {
        model.sheet = nil
        guard whole else { return }
        // After this sheet has gone.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { model.whole(id, true) }
    }

    @ViewBuilder private var typed: some View {
        FirewallLine(host: $host, port: $port, tcp: $tcp)
        Below("Sign in with") { Pick("Sign in with", [(.password, "Password"), (.certificate, "Certificate"), (.both, "Both")], $signIn) }
        if signIn != .password {
            FileLine(title: "Certificate", name: own.isEmpty ? nil : own.map(\.name).joined(separator: ", "), hint: "A .p12 file, or the certificate and its key: choose both files at once.",
                     choose: { if let f = model.pick("Choose a .p12 file, or the certificate and its key together", several: true) { own = f } }, clear: { own = []; passphrase = "" })
            if needsP12 { Line(name: "Its passphrase") { SecureField("", text: $passphrase) } }
        }
        FileLine(title: "Server's CA", name: authority?.name, hint: "Optional. Without it, you compare the server's fingerprint yourself, once.",
                 choose: { authority = model.pick("Choose the certificate of the authority (CA) that signed the server's certificate")?.first ?? authority }, clear: { authority = nil })
        FileLine(title: "TLS key", name: tlsKey?.name, hint: "Only if the server uses one (tls-crypt or tls-auth).",
                 choose: { tlsKey = model.pick("Choose the server's TLS key, also called the static key")?.first ?? tlsKey }, clear: { tlsKey = nil })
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
            Dim("Try this if the network connects and no service answers.")
        }
    }

    private func next() {
        if byFile {
            guard let t = profile?.text else { return }
            let n = name.trimmingCharacters(in: .whitespaces)
            return model.ask({ try $0.add(name: n, profile: t) }, then: added)
        }
        // As they are now: the fields are the main thread's.
        let (host, port, tcp, signIn, own) = (self.host, self.port.trimmingCharacters(in: .whitespaces), self.tcp, self.signIn, self.own.map(\.data))
        let (ca, key, use, digest, old) = (authority?.data, tlsKey?.data, tlsUse, self.digest, oldCompression)
        let phrase = Secret(Data(passphrase.utf8)), n = name.trimmingCharacters(in: .whitespaces)
        model.ask({ networks -> Next in
            guard let p = port.isEmpty ? 1194 : Int(port) else { throw VPNServer.Problem.badServer }
            var s = try VPNServer(host, port: p, tcp: tcp)
            s.asksPassword = signIn != .certificate
            if signIn != .password {
                if let p12 = own.first(where: VPNServer.isP12) { s.identity = try VPNServer.openP12(p12, passphrase: phrase) } else { s.identity = try VPNServer.identity(own) }
            }
            s.authority = try ca.map(VPNServer.certificates)
            s.tlsKey = try key.map(VPNServer.tlsKey)
            s.tlsUse = use
            s.digest = digest
            s.oldCompression = old
            if s.needsLook { return .compare(s, try networks.look(s.profile())) }
            return .added(try networks.add(name: n, profile: s.profile().text))
        }, then: { r in
            switch r {
            case .compare(let s, let f): found = (s, f)
            case .added(let id): added(id)
            }
        })
    }

    private func add(_ s: VPNServer) {
        let n = name.trimmingCharacters(in: .whitespaces)
        model.ask({ try $0.add(name: n, profile: s.profile().text) }, then: added)
    }
}

private struct EditNetworkSheet: View {
    let network: VPNNetworks.Report
    @ObservedObject private var model = NetworksModel.shared
    @State private var name = ""
    @State private var host = ""
    @State private var port = ""
    @State private var tcp = false
    @State private var profile: (name: String, text: String)?
    @State private var found: String?

    var body: some View {
        if let f = found {
            Asks(title: f == network.fingerprint ? "The certificate is the same" : "Is this your firewall?", action: f == network.fingerprint ? "Done" : "It matches, use it", width: 540, ready: true) {
                FingerprintCard(server: network.server, fingerprint: f)
            } run: {
                let id = network.id
                if f == network.fingerprint { model.sheet = nil } else { model.change { try $0.trust(id, f) } }
            }
        } else {
            Asks(title: "Edit \(network.name)", action: "Save", width: 560, ready: !name.isEmpty && (profile != nil || !host.isEmpty)) {
                Line(name: "Name") { TextField("", text: $name) }
                if profile == nil { FirewallLine(host: $host, port: $port, tcp: $tcp) }
                FileLine(title: "New profile", name: profile?.name, hint: "Only if the firewall gave you another one, such as after a renewed certificate. Your services stay.",
                         choose: { if let p = model.pickProfile() { profile = p } }, clear: { profile = nil })
                if network.fingerprint != nil {
                    Below("Certificate") {
                        Button("Look at it again…") {
                            let id = network.id
                            model.ask({ try $0.look(id) }, then: { found = $0 })
                        }
                        .buttonStyle(.pill(.soft, 26, padding: 11)).disabled(model.busy)
                        Dim("If the firewall has a new certificate, you compare its fingerprint here.")
                    }
                }
                Dim("If the network is on, it connects again with what you changed.")
            } run: {
                let id = network.id, n = name.trimmingCharacters(in: .whitespaces), t = profile?.text, (h, p, overTCP) = (host, port, tcp)
                model.change {
                    let r: VPNProfile.Remote? = try t != nil ? nil : {
                        guard let p = Int(p.trimmingCharacters(in: .whitespaces)) else { throw VPNServer.Problem.badServer }
                        return try VPNServer(h, port: p, tcp: overTCP).remote
                    }()
                    try $0.edit(id, name: n, server: r, profile: t)
                }
            }
            .onAppear {
                guard name.isEmpty else { return }
                name = network.name
                // "fw.example.com:1194, UDP"
                let parts = network.server.components(separatedBy: ", ")
                if let r = try? VPNServer(parts[0], tcp: parts.last == "TCP").remote { (host, port, tcp) = (r.host, String(r.port), r.tcp) }
            }
        }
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
                Dim(network.codePrompt == nil ? "Next time, Tunnels connects without asking. If your firewall wants a one-time code, turn this off and type the code and the password together. OPNsense wants the code first, unless you changed that."
                    : "Next time, Tunnels asks only for the code.")
            }
        } run: {
            let id = network.id, u = user.trimmingCharacters(in: .whitespaces), k = keep
            let p = password.isEmpty ? nil : Secret(Data(password.utf8)), c = code.isEmpty ? nil : Secret(Data(code.utf8))
            model.change { try $0.connect(id, user: u, password: p, code: c, keep: k) }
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
