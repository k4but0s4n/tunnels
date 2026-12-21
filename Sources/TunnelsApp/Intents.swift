import AppIntents
import Foundation
import TunnelsCore

// Shortcuts actions. Each goes through the same control requests as the
// `tunnels` command and the tunnels:// links, so the login limit, the
// refusal stop and every other rule still apply.

struct TunnelEntity: AppEntity {
    static var typeDisplayRepresentation: TypeDisplayRepresentation = "Tunnel"
    static var defaultQuery = TunnelQuery()

    var id: UUID
    var name: String
    var status: String

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(name)", subtitle: "\(status)")
    }

    @MainActor init(_ t: Tunnel) {
        id = t.id
        name = t.name
        status = AppModel.shared.statusLine(t.id)
    }
}

struct TunnelQuery: EntityStringQuery {
    @MainActor func entities(for identifiers: [UUID]) async throws -> [TunnelEntity] {
        AppModel.shared.tunnels.filter { identifiers.contains($0.id) }.map(TunnelEntity.init)
    }

    @MainActor func entities(matching string: String) async throws -> [TunnelEntity] {
        AppModel.shared.tunnels.filter { $0.name.localizedCaseInsensitiveContains(string) }.map(TunnelEntity.init)
    }

    @MainActor func suggestedEntities() async throws -> [TunnelEntity] {
        AppModel.shared.tunnels.map(TunnelEntity.init)
    }
}

struct IntentProblem: Error, CustomLocalizedStringResourceConvertible {
    let message: String
    var localizedStringResource: LocalizedStringResource { "\(message)" }
}

@MainActor
private func run(_ command: String, _ tunnel: TunnelEntity) throws -> String {
    let r = AppModel.shared.manager.handle(ControlRequest(command: command, name: tunnel.id.uuidString))
    guard r.ok else { throw IntentProblem(message: r.message ?? "Tunnels couldn't do that.") }
    return r.message ?? "Done."
}

struct StartTunnelIntent: AppIntent {
    static var title: LocalizedStringResource = "Start Tunnel"
    static var description = IntentDescription("Starts (resumes) a tunnel. It connects with the usual login limit.")
    @Parameter(title: "Tunnel") var tunnel: TunnelEntity
    static var parameterSummary: some ParameterSummary { Summary("Start \(\.$tunnel)") }

    @MainActor func perform() async throws -> some IntentResult & ProvidesDialog {
        .result(dialog: "\(try run("resume", tunnel))")
    }
}

struct StopTunnelIntent: AppIntent {
    static var title: LocalizedStringResource = "Pause Tunnel"
    static var description = IntentDescription("Pauses a tunnel until you start it again.")
    @Parameter(title: "Tunnel") var tunnel: TunnelEntity
    static var parameterSummary: some ParameterSummary { Summary("Pause \(\.$tunnel)") }

    @MainActor func perform() async throws -> some IntentResult & ProvidesDialog {
        .result(dialog: "\(try run("pause", tunnel))")
    }
}

struct ReconnectTunnelIntent: AppIntent {
    static var title: LocalizedStringResource = "Reconnect Tunnel"
    static var description = IntentDescription("Tries a tunnel again now, for example after it stopped on a refused login.")
    @Parameter(title: "Tunnel") var tunnel: TunnelEntity
    static var parameterSummary: some ParameterSummary { Summary("Reconnect \(\.$tunnel)") }

    @MainActor func perform() async throws -> some IntentResult & ProvidesDialog {
        .result(dialog: "\(try run("reconnect", tunnel))")
    }
}

struct TunnelStatusIntent: AppIntent {
    static var title: LocalizedStringResource = "Get Tunnel Status"
    static var description = IntentDescription("Says whether a tunnel is up, paused, waiting or failed, in words.")
    @Parameter(title: "Tunnel") var tunnel: TunnelEntity
    static var parameterSummary: some ParameterSummary { Summary("Status of \(\.$tunnel)") }

    @MainActor func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        let line = AppModel.shared.statusLine(tunnel.id)
        return .result(value: line, dialog: "\(tunnel.name): \(line)")
    }
}

struct ShareLinkIntent: AppIntent {
    static var title: LocalizedStringResource = "Get Share Link"
    static var description = IntentDescription("The public address of a share, once it is up.")
    @Parameter(title: "Share") var tunnel: TunnelEntity
    static var parameterSummary: some ParameterSummary { Summary("Link of \(\.$tunnel)") }

    @MainActor func perform() async throws -> some IntentResult & ReturnsValue<URL> {
        let model = AppModel.shared
        guard let t = model.tunnels.first(where: { $0.id == tunnel.id }) else { throw IntentProblem(message: "That tunnel is gone.") }
        guard let s = model.shareAddress(t), let url = URL(string: s) else {
            throw IntentProblem(message: "\(t.name) has no public address right now.")
        }
        return .result(value: url)
    }
}

struct SharePortIntent: AppIntent {
    static var title: LocalizedStringResource = "Share a Port"
    static var description = IntentDescription("Shares a port on this Mac for an hour through the free relay, and gives back its public address.")
    @Parameter(title: "Port", inclusiveRange: (1, 65535)) var port: Int
    static var parameterSummary: some ParameterSummary { Summary("Share port \(\.$port)") }

    @MainActor func perform() async throws -> some IntentResult & ReturnsValue<URL> {
        let model = AppModel.shared
        let id: UUID
        switch model.quickShare(port: port, through: nil) {
        case .success(let i): id = i
        case .failure(let e): throw IntentProblem(message: e.message)
        }
        // The relay gives the address a few seconds after connecting.
        for _ in 0..<40 {
            if let t = model.tunnels.first(where: { $0.id == id }), let s = model.shareAddress(t), let url = URL(string: s) {
                return .result(value: url)
            }
            try await Task.sleep(nanoseconds: 500_000_000)
        }
        throw IntentProblem(message: "The share started, but the relay hasn't given an address yet. It will show on the card.")
    }
}

struct PauseAllIntent: AppIntent {
    static var title: LocalizedStringResource = "Pause All Tunnels"
    @MainActor func perform() async throws -> some IntentResult & ProvidesDialog {
        let r = AppModel.shared.manager.handle(ControlRequest(command: "pause-all"))
        return .result(dialog: "\(r.message ?? "Paused.")")
    }
}

struct ResumeAllIntent: AppIntent {
    static var title: LocalizedStringResource = "Resume All Tunnels"
    @MainActor func perform() async throws -> some IntentResult & ProvidesDialog {
        let r = AppModel.shared.manager.handle(ControlRequest(command: "resume-all"))
        return .result(dialog: "\(r.message ?? "Resumed.")")
    }
}

struct TunnelsShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: StartTunnelIntent(), phrases: ["Start a tunnel in \(.applicationName)"],
                    shortTitle: "Start Tunnel", systemImageName: "play.fill")
        AppShortcut(intent: StopTunnelIntent(), phrases: ["Pause a tunnel in \(.applicationName)"],
                    shortTitle: "Pause Tunnel", systemImageName: "pause.fill")
        AppShortcut(intent: SharePortIntent(), phrases: ["Share a port with \(.applicationName)"],
                    shortTitle: "Share a Port", systemImageName: "globe")
        AppShortcut(intent: PauseAllIntent(), phrases: ["Pause all \(.applicationName)"],
                    shortTitle: "Pause All", systemImageName: "pause.circle")
    }
}
