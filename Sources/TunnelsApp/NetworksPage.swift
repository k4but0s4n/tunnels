import AppKit
import Security
import SwiftUI
import TunnelsCore

// Networks reached through a firewall's own OpenVPN server, on the Connect
// page: each with the services that are wanted from it, on ports of this Mac.

/// A profile in the login Keychain, for its private key. It is not synced, and
/// only Tunnels may read it without asking the person.
final class KeychainVPNProfileStore: VPNProfileStore {
    struct Refused: Error { let status: OSStatus }
    private static let service = "Tunnels network"

    private func query(_ id: UUID) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: Self.service,
         kSecAttrAccount as String: id.uuidString,
         kSecAttrSynchronizable as String: false]
    }

    func load(_ id: UUID) throws -> String? {
        var q = query(id)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &out)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let d = out as? Data else { throw Refused(status: status) }
        return String(decoding: d, as: UTF8.self)
    }

    func save(_ profile: String, _ id: UUID) throws {
        let data = Data(profile.utf8)
        var status = SecItemUpdate(query(id) as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            var q = query(id)
            q[kSecValueData as String] = data
            q[kSecAttrLabel as String] = Self.service
            status = SecItemAdd(q as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw Refused(status: status) }
    }

    func remove(_ id: UUID) throws {
        let status = SecItemDelete(query(id) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw Refused(status: status) }
    }
}

@MainActor
final class NetworksModel: ObservableObject {
    static let shared = NetworksModel()

    enum Sheet: Identifiable, Equatable {
        case add(profile: String, file: String)
        case service(UUID), logIn(UUID), log(UUID), rename(UUID), remove(UUID)
        var id: String {
            switch self {
            case .add(_, let f): return "add " + f
            case .service(let i): return "service \(i)"
            case .logIn(let i): return "login \(i)"
            case .log(let i): return "log \(i)"
            case .rename(let i): return "rename \(i)"
            case .remove(let i): return "remove \(i)"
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
        guard !busy else { return }
        busy = true
        problem = nil
        let n = networks
        work.async {
            var why: String?
            do { try body(n) } catch { why = Wording.vpn(error) }
            let all = n.reports
            DispatchQueue.main.async { [why] in
                MainActor.assumeIsolated {
                    let m = NetworksModel.shared
                    m.busy = false
                    m.list = all
                    m.problem = why
                    if why == nil { m.sheet = nil }
                }
            }
        }
    }

    func turn(_ n: VPNNetworks.Report, on: Bool) {
        if !on { return change { try $0.disconnect(n.id) } }
        if n.asksPassword { ask(.logIn(n.id)) } else { change { try $0.connect(n.id) } }
    }

    func pickProfile() {
        problem = nil
        let p = NSOpenPanel()
        p.message = "Choose the OpenVPN profile (.ovpn) that you exported from the firewall"
        p.allowsMultipleSelection = false
        guard p.runModal() == .OK, let u = p.url else { return }
        guard let f = try? FileHandle(forReadingFrom: u), let d = try? f.read(upToCount: 600_000) else {
            problem = "\(u.lastPathComponent) can't be read."
            return
        }
        let text = String(decoding: d, as: UTF8.self)
        do {
            _ = try VPNProfile(text)
            sheet = .add(profile: text, file: u.lastPathComponent)
        } catch { problem = Wording.vpn(error) }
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
                        Text("Only these services can be reached, and only from this Mac. Nothing else here uses these networks.")
                            .font(.system(size: 12.5)).foregroundStyle(Tint.dim).padding(.horizontal, 4).padding(.top, 8)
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
            Button("Choose an OpenVPN profile…") { model.pickProfile() }.buttonStyle(.pill(.primary, 34))
            Text("On OPNsense: VPN, OpenVPN, Client Export, with the type File Only.").font(.system(size: 12.5)).foregroundStyle(Tint.dim)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct NetworkGroup: View {
    let network: VPNNetworks.Report
    @ObservedObject private var model = NetworksModel.shared
    @EnvironmentObject private var app: AppModel

    var body: some View {
        let n = network, look = n.look(app.now)
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 12) {
                Badge(status: look)
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 8) {
                        Text(n.name).font(.system(size: 14, weight: .semibold)).foregroundStyle(Tint.text)
                        Text(look.words).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(look.color).monospacedDigit()
                    }
                    Text([n.server, n.state == "up" ? Wording.vpnExchange(n.exchange) : nil].compactMap { $0 }.joined(separator: " · "))
                        .font(.system(size: 12.5)).foregroundStyle(Tint.dim)
                }
                .lineLimit(1)
                .accessibilityElement(children: .combine)
                Spacer(minLength: 8)
                LinkButton("Add a service…") { model.ask(.service(n.id)) }
                IconMenu(glyph: .more, label: "More for \(n.name)", size: 26) {
                    if n.state == "up" { Button("Look again") { model.change { try $0.check(n.id) } } }
                    Button("Log…") { model.ask(.log(n.id)) }
                    Button("Rename…") { model.ask(.rename(n.id)) }
                    Divider()
                    Button("Remove…", role: .destructive) { model.ask(.remove(n.id)) }
                }
                Toggle("Connect to \(n.name)", isOn: Binding(get: { n.isOn }, set: { model.turn(n, on: $0) }))
                    .toggleStyle(Switch()).disabled(model.busy)
            }
            .padding(.horizontal, 14).padding(.vertical, 11)
            .whiteCard()
            if let p = n.problem {
                VStack(alignment: .leading, spacing: 10) {
                    Text(p).font(.system(size: 13)).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    if n.state == "failed" {
                        HStack(spacing: 7) {
                            Button(n.asksPassword ? "Sign in again…" : "Try again") { model.turn(n, on: true) }.buttonStyle(.pill(.primary, 26, padding: 11))
                            Button { model.ask(.log(n.id)) } label: { Tag("Log", .log) }.buttonStyle(.pill(.soft, 26, padding: 11))
                        }
                        .disabled(model.busy)
                    }
                }
                .padding(.horizontal, 13).padding(.vertical, 11)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(n.state == "failed" ? Tint.redBack : Tint.amberBack, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
            VStack(spacing: 0) {
                if n.services.isEmpty {
                    Text("No service yet. Add one, such as Elasticsearch at 192.168.1.20, port 9200.").font(.system(size: 12.5)).foregroundStyle(Tint.dim)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(14)
                }
                ForEach(n.services) { s in
                    row(s)
                    if s.id != n.services.last?.id { Rule() }
                }
            }
            .whiteCard()
        }
        .padding(.top, 10)
    }

    private func row(_ s: VPNNetworks.Report.Service) -> some View {
        let look = network.look(s), here = "127.0.0.1:\(s.localPort)", id = network.id
        return HStack(spacing: 12) {
            HStack(spacing: 12) {
                Badge(status: look)
                VStack(alignment: .leading, spacing: 1) {
                    Text(s.service.name).font(.system(size: 14, weight: .semibold)).foregroundStyle(Tint.text)
                    Text("\(here) → \(s.service.host):\(s.service.port)").font(.system(size: 12.5)).foregroundStyle(Tint.dim).textSelection(.enabled)
                }
                Spacer(minLength: 8)
                Text(look.words).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(look.color).fixedSize()
            }
            .lineLimit(1)
            .accessibilityElement(children: .combine)
            Button { AppModel.shared.copy(here, toast: "Copied \(here)") } label: { Tag("Copy", .copy) }.buttonStyle(.pill(.soft, 26, padding: 10))
                .accessibilityLabel("Copy the address of \(s.service.name)")
            IconMenu(glyph: .more, label: "More for \(s.service.name)", size: 26) {
                Button("Open in the browser (http)") { open("http", s) }.disabled(network.state != "up")
                Button("Open in the browser (https)") { open("https", s) }.disabled(network.state != "up")
                Divider()
                Button("Remove", role: .destructive) { model.change { try $0.removeService(s.id, from: id) } }
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
    }

    private func open(_ scheme: String, _ s: VPNNetworks.Report.Service) {
        if let u = URL(string: "\(scheme)://127.0.0.1:\(s.localPort)") { NSWorkspace.shared.open(u) }
    }
}

// MARK: - The questions

private struct NetworkSheet: View {
    let sheet: NetworksModel.Sheet
    @ObservedObject private var model = NetworksModel.shared

    var body: some View {
        Group {
            switch sheet {
            case .add(let text, let file): AddNetworkSheet(profile: text, file: file)
            case .service(let id): if let n = model.network(id) { NetworkServiceSheet(network: n) }
            case .logIn(let id): if let n = model.network(id) { NetworkLogInSheet(network: n) }
            case .log(let id): if let n = model.network(id) { NetworkLogSheet(network: n) }
            case .rename(let id): if let n = model.network(id) { NetworkNameSheet(network: n) }
            case .remove(let id): if let n = model.network(id) { remove(n) }
            }
        }
        .foregroundStyle(Tint.text)
        .background(Tint.card)
        .tint(Tint.blue)
    }

    private func remove(_ n: VPNNetworks.Report) -> some View {
        Asks(title: "Remove \(n.name)?", action: "Remove", kind: .danger, ready: true) {
            Dim("The connection ends, and its services, its profile and the key in it are deleted from this Mac. Nothing on the firewall changes. To stop this Mac's key from working, revoke its certificate there.")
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
    let ready: Bool
    @ViewBuilder let content: Content
    let run: () -> Void
    @ObservedObject private var model = NetworksModel.shared

    var body: some View {
        SheetFrame(title: title, width: 480, saysProblem: false) {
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
            Text(name).font(.system(size: 13)).frame(width: 110, alignment: .leading)
            content.textFieldStyle(.roundedBorder).font(.system(size: 13)).accessibilityLabel(name)
        }
    }
}

private struct AddNetworkSheet: View {
    let profile: String, file: String
    @ObservedObject private var model = NetworksModel.shared
    @State private var name = ""

    var body: some View {
        let p = try? VPNProfile(profile)
        Asks(title: "Add a network", action: "Add", ready: !name.isEmpty) {
            Line(name: "Name") { TextField("", text: $name, prompt: Text("Home")) }
            VStack(alignment: .leading, spacing: 0) {
                Fact("Profile", file)
                Fact("Firewall", p?.server ?? "", lines: 2)
                Fact("Signs in with", p?.asksPassword == true ? (p?.codePrompt == nil ? "A password" : "A password and a one-time code") : "The key in the profile")
            }
            .padding(.horizontal, 14).padding(.vertical, 10)
            .background(Tint.well, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            Dim("A profile can hold a private key, so Tunnels keeps it in the Keychain of this Mac. The file itself stays where it is: delete it if you don't need it.")
        } run: {
            let n = name.trimmingCharacters(in: .whitespaces), t = profile
            model.change { _ = try $0.add(name: n, profile: t) }
        }
        .onAppear { if model.list.isEmpty { name = "Home" } }
    }
}

private struct NetworkServiceSheet: View {
    let network: VPNNetworks.Report
    @ObservedObject private var model = NetworksModel.shared
    @State private var name = ""
    @State private var host = ""
    @State private var port = ""
    @State private var local = ""

    private var service: ConnectService? {
        guard let p = Int(port.trimmingCharacters(in: .whitespaces)) else { return nil }
        let s = ConnectService(name: name.trimmingCharacters(in: .whitespaces), host: host.trimmingCharacters(in: .whitespaces), port: p)
        return s.isValid ? s : nil
    }
    private var localPort: Int? { Int(local.trimmingCharacters(in: .whitespaces)) }

    var body: some View {
        Asks(title: "Add a service on \(network.name)", action: "Add", ready: service != nil && (local.isEmpty || localPort != nil)) {
            Line(name: "Name") { TextField("", text: $name, prompt: Text(verbatim: "Elasticsearch")) }
            Line(name: "Address there") { TextField("", text: $host, prompt: Text(verbatim: "192.168.1.20")) }
            Line(name: "Port there") { TextField("", text: $port, prompt: Text(verbatim: "9200")).frame(width: 90); Spacer(minLength: 0) }
            Line(name: "Port here") { TextField("", text: $local, prompt: Text("Any free")).frame(width: 90); Spacer(minLength: 0) }
            Dim("The address as computers on that network use it. A name works too, if the firewall gives a DNS server.")
        } run: {
            guard let s = service else { return }
            let id = network.id, p = localPort
            model.change { try $0.addService(s, to: id, localPort: p) }
        }
    }
}

private struct NetworkLogInSheet: View {
    let network: VPNNetworks.Report
    @ObservedObject private var model = NetworksModel.shared
    @State private var user = ""
    @State private var password = ""
    @State private var code = ""

    var body: some View {
        Asks(title: "Connect to \(network.name)", action: "Connect", ready: !user.isEmpty && !password.isEmpty && (network.codePrompt == nil || !code.isEmpty)) {
            Line(name: "User name") { TextField("", text: $user) }
            Line(name: "Password") { SecureField("", text: $password) }
            if let p = network.codePrompt { Line(name: "One-time code") { TextField("", text: $code, prompt: Text(verbatim: p)) } }
            Dim("The password is not saved. "
                + (network.codePrompt == nil ? "If your firewall uses one-time codes, type the code and the password together, in the order it wants. OPNsense wants the code first, unless you changed that." : ""))
        } run: {
            let id = network.id, u = user.trimmingCharacters(in: .whitespaces), p = Secret(Data(password.utf8)), c = code.isEmpty ? nil : Secret(Data(code.utf8))
            model.change { try $0.connect(id, user: u, password: p, code: c) }
        }
        .onAppear { user = network.user ?? "" }
        .onDisappear { password = ""; code = "" }
    }
}

private struct NetworkNameSheet: View {
    let network: VPNNetworks.Report
    @ObservedObject private var model = NetworksModel.shared
    @State private var name = ""
    var body: some View {
        Asks(title: "Rename \(network.name)", action: "Rename", ready: !name.isEmpty) {
            Line(name: "Name") { TextField("", text: $name) }
        } run: {
            let id = network.id, n = name.trimmingCharacters(in: .whitespaces)
            model.change { try $0.rename(id, to: n) }
        }
        .onAppear { name = network.name }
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
