import SwiftUI
import TunnelsCore

/// The last session to a server that didn't get in, for its panel. Until the
/// next one that does, a saved change or its deletion; never on disk.
@MainActor
final class LoginTroubles: ObservableObject {
    static let shared = LoginTroubles()
    @Published private(set) var all: [ServerKey: (what: LoginTrouble, at: Date)] = [:]

    subscript(_ k: ServerKey) -> LoginTrouble? { all[k]?.what }

    private static func key(_ h: HostList.Host) -> ServerKey { ServerKey(host: h.server.host, port: h.server.port) }

    func failed(_ h: HostList.Host, _ lines: [String]) {
        all[Self.key(h)] = (Self.encryption(h, lines) != nil ? .encryption : LoginTrouble.of(lines, byPassword: h.saved?.auth == .password), Date())
    }
    /// It ended because no encryption method is allowed on both sides.
    static func encryption(_ h: HostList.Host, _ lines: [String]) -> EncryptionStop? {
        EncryptionStop.find(lines: lines, required: EncryptionRules.load().requires(h.server), checked: KeyServersModel.shared.encryption(h.server)?.encryption)
    }
    func worked(_ h: HostList.Host) { clear(Self.key(h)) }
    func clear(_ k: ServerKey) { if all[k] != nil { all[k] = nil } }
}

/// In the panel of a server that nothing is open to.
struct LoginTroubleBox: View {
    @EnvironmentObject private var app: AppModel
    @ObservedObject private var troubles = LoginTroubles.shared
    let host: HostList.Host

    var body: some View {
        if let t = troubles.all[ServerKey(host: host.server.host, port: host.server.port)] {
            InfoBox {
                Text(t.what.title).font(.system(size: 13, weight: .semibold)).fixedSize(horizontal: false, vertical: true)
                Note("\(t.what.text) That was \(Wording.ago(t.at, now: max(app.now, t.at))).", size: 12.5, color: Tint.text)
                HStack(spacing: 8) {
                    Button("Edit…") { HostsModel.shared.editInServers(host) }.buttonStyle(.pill(.primary, 28))
                    Button("Try again") { TerminalModel.shared.open(host); MainNav.shared.go(.session) }.buttonStyle(.pill(.soft, 28)).help("Opens a session: one login")
                }
            }
        }
    }
}
