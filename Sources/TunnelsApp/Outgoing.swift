import SwiftUI
import TunnelsCore

// The computers that use this Mac: it connects out to them, and they reach
// only what is chosen here. On the Connect page, next to Incoming.

/// The connections out. The supervisor of the tunnels runs these too.
@MainActor
final class OutgoingModel: ObservableObject {
    static let shared = OutgoingModel()

    enum PairingStep: Equatable { case idle, connecting, compare(String) }

    @Published private(set) var macs: [ConnectStatus] = []
    /// The pairings as they are saved, for the keys and the date.
    @Published private(set) var saved: [UUID: ConnectFile.PairedMac] = [:]
    @Published private(set) var keys: [UUID: (its: String, own: String)] = [:]
    /// Why nothing can connect, such as damaged settings.
    @Published private(set) var problem: String?
    @Published private(set) var answers: [ConnectService: Bool] = [:]
    @Published private(set) var pairing = PairingStep.idle
    /// A pairing that failed for a reason that can be explained.
    struct Failed: Equatable {
        let id = UUID()
        let problem: Pairing.Problem, invitation: Invitation, said: [String]
        static func == (a: Failed, b: Failed) -> Bool { a.id == b.id }
    }
    @Published private(set) var failed: Failed?
    /// The computer whose details are shown.
    @Published var picked: UUID?

    private var connector: Connector?
    private var supervisor: Supervisor?
    private var cancel: Pairing.Cancel?
    private var ticks = 0, probed = Date.distantPast
    /// One change after the other, away from the main thread.
    private let work = DispatchQueue(label: "tunnels.outgoing")

    func start(_ supervisor: Supervisor, _ manager: TunnelManager) {
        let c = Connector(supervisor: supervisor)
        connector = c
        self.supervisor = supervisor
        let monitors = MonitorModel.shared.connections
        manager.others = { c.tunnels + monitors.list }
        // For `tunnels connect status` and the rest.
        for w in ["reload", "start", "stop", "status", "list", "log", "login"] { manager.extraCommands["connect-" + w] = { c.handle($0) } }
        c.onSetupReady = { id in DispatchQueue.main.async { MainActor.assumeIsolated { SetupModel.shared.ready(id) } } }
        c.onSetupPart = { id, part in DispatchQueue.main.async { MainActor.assumeIsolated { SetupModel.shared.got(part, from: id) } } }
        c.onChange = {
            manager.applyAll()
            DispatchQueue.main.async { MainActor.assumeIsolated { OutgoingModel.shared.look() } }
        }
        look()
    }

    /// A part of the setup, over the connection to that computer.
    func sendSetup(_ parts: [Data], to id: UUID) -> Bool { connector?.sendSetup(parts, to: id) ?? false }

    private var onPage: Bool { MainNav.shared.place == .connect }

    /// Every second, from the app's clock.
    func tick() {
        ticks += 1
        if onPage || ticks % 10 == 0 { look() }
    }

    /// Whether the services answer is looked at only now and then: each look
    /// is a connection that the service sees, and may log.
    func look() {
        guard let c = connector else { return }
        let probe = onPage && Date().timeIntervalSince(probed) > 30
        if probe { probed = Date() }
        work.async {
            let r = c.handle(ControlRequest(command: probe ? "connect-status" : "connect-list"))
            let list = r.connect ?? []
            let f = list.isEmpty ? [] : (try? ConnectStore().load())?.macs ?? []
            DispatchQueue.main.async { MainActor.assumeIsolated { OutgoingModel.shared.took(r, list, f) } }
        }
    }

    private func took(_ r: ControlResponse, _ list: [ConnectStatus], _ file: [ConnectFile.PairedMac]) {
        problem = r.ok ? nil : r.message
        for m in list { for s in m.services { if let a = s.answers, answers[s.service] != a { answers[s.service] = a } } }
        let now = Dictionary(file.map { ($0.id, $0) }) { a, _ in a }
        for m in file where saved[m.id]?.hostKey != m.hostKey {
            keys[m.id] = (Pairing.fingerprint(of: m.hostKey) ?? "", Pairing().ownFingerprint(m.id) ?? "")
        }
        if saved != now { saved = now }
        if macs != list { macs = list }
        if let p = picked, !list.contains(where: { $0.id == p }) { picked = nil }
    }

    /// Ports here that others may use, on or off: Connect opens none of them.
    var offeredPorts: Set<Int> { Set(macs.flatMap { $0.services.map(\.service) + ($0.off ?? []) }.filter(\.isLocal).map(\.port)) }

    // MARK: Changes

    private func change(_ body: @escaping () throws -> Void) {
        guard let c = connector else { return }
        work.async {
            var failed: String?
            do { try body() } catch { failed = Wording.connectSettings(error) }
            c.reload()
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    let m = OutgoingModel.shared
                    m.probed = .distantPast
                    m.look()
                    if let failed { IncomingModel.shared.problem = failed }
                }
            }
        }
    }

    func set(_ s: ConnectService, on: Bool, for id: UUID) { change { try Pairing().setOffered(s, on, to: id) } }

    func remove(_ s: ConnectService, on: Bool, from id: UUID) {
        change {
            if on { try Pairing().setOffered(s, false, to: id) }
            try Pairing().dropOff(s, to: id)
        }
    }

    func forget(_ id: UUID) { change { try Pairing().forget(id) } }

    func connect(_ id: UUID, _ on: Bool) {
        guard let c = connector else { return }
        change { try c.setStopped(id, !on) }
    }

    func log(_ id: UUID) -> [String] {
        (connector?.handle(ControlRequest(command: "connect-log", name: id.uuidString)).connect?.first { $0.id == id }?.log ?? []).map { SafeText.line($0) }
    }

    // MARK: Pairing

    /// Ends when the other computer's owner answered, or the sheet closes.
    func pair(_ i: Invitation, _ services: [ConnectService]) {
        guard let supervisor else { return }
        let c = Pairing.Cancel()
        cancel = c
        pairing = .connecting
        failed = nil
        IncomingModel.shared.problem = nil
        let host = Host.current().localizedName ?? "Mac", name = ConnectService.isLabel(host, max: 64) ? host : "Mac"
        DispatchQueue.global(qos: .userInitiated).async {
            let r = Result {
                try Pairing().pair(with: i, name: name, services: services, cancel: c, mayLogIn: { supervisor.pairingLogin(to: $0) }) { key in
                    DispatchQueue.main.async { MainActor.assumeIsolated { OutgoingModel.shared.waits(key, c) } }
                }
            }
            DispatchQueue.main.async { MainActor.assumeIsolated { OutgoingModel.shared.ended(r, c, i) } }
        }
    }

    private func waits(_ key: String, _ c: Pairing.Cancel) { if cancel === c { pairing = .compare(key) } }

    private func ended(_ r: Result<ConnectFile.PairedMac, Error>, _ c: Pairing.Cancel, _ i: Invitation) {
        let mine = cancel === c
        if mine {
            cancel = nil
            pairing = .idle
        }
        switch r {
        case .success(let m):
            picked = m.id
            change {}
            AppModel.shared.showToast("Paired with \(m.name)")
            if mine, IncomingModel.shared.sheet == .paste { IncomingModel.shared.sheet = nil }
        case .failure(let e):
            guard mine else { return }
            let p = e as? Pairing.Problem
            IncomingModel.shared.problem = p.map(Wording.pairing) ?? Wording.connectSettings(e)
            if let p, p.canBeExplained { failed = Failed(problem: p, invitation: i, said: c.said) }
        }
    }

    func cancelPairing() {
        cancel?.cancel()
        cancel = nil
        pairing = .idle
        failed = nil
    }
}

private extension ConnectStatus {
    func look(_ now: Date) -> Status {
        switch state {
        case "up":
            let since = upSince.map { " for " + Wording.duration(max(0, now.timeIntervalSince1970 - $0)) } ?? ""
            return Status(glyph: .check, color: Tint.green, back: Tint.greenBack, words: "Connected" + since)
        case "failed": return Status(glyph: .warning, color: Tint.red, back: Tint.redBack, words: "Stopped")
        case "paused": return Status(glyph: .pause, color: Tint.dim, back: Tint.well, words: "Off")
        case "offline": return Status(glyph: .offline, color: Tint.dim, back: Tint.well, words: "Waiting for the network")
        case "waiting": return Status(glyph: .retry, color: Tint.amber, back: Tint.amberBack, words: status)
        default: return Status(glyph: .retry, color: Tint.amber, back: Tint.amberBack, words: "Connecting…")
        }
    }
    var isOff: Bool { state == "failed" || state == "paused" }
}

/// One computer that uses this Mac, and what it may use.
struct OutgoingGroup: View {
    let computer: ConnectStatus
    let picked: Bool
    @ObservedObject private var model = OutgoingModel.shared
    @ObservedObject private var ai = AIModel.shared
    @EnvironmentObject private var app: AppModel

    var body: some View {
        let m = computer, look = m.look(app.now)
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Button { model.picked = m.id } label: {
                    HStack(spacing: 8) {
                        Text(m.name).font(.system(size: 13.5, weight: .semibold)).foregroundStyle(Tint.text)
                        Text(look.words).font(.system(size: 13)).foregroundStyle(look.color)
                        if !picked { Icon(.right, 12).foregroundStyle(Tint.dim) }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(m.name), \(look.words), details")
                .accessibilityAddTraits(picked ? .isSelected : [])
                Spacer(minLength: 0)
                LinkButton("Add a service…") { ask(.addService(m)) }
                IconMenu(glyph: .more, label: "More for \(m.name)", size: 26) {
                    Button(m.isOff ? "Connect" : "Disconnect") { model.connect(m.id, m.isOff) }
                    Button("Log…") { ask(.outgoingLog(m)) }
                    Divider()
                    Button("Forget…", role: .destructive) { ask(.forget(m)) }
                }
            }
            .lineLimit(1).padding(.horizontal, 4)
            if let p = m.problem, m.state != "up", m.state != "paused" {
                VStack(alignment: .leading, spacing: 10) {
                    Text(p).font(.system(size: 13)).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    if ai.canExplain, model.saved[m.id] != nil {
                        HStack(spacing: 7) {
                            Button { ai.explain(m) } label: { Tag(Wording.AI.explain, .spark) }.buttonStyle(.pill(.primary, 26, padding: 11))
                            Button { ask(.outgoingLog(m)) } label: { Tag(Wording.AI.seeLog, .log) }.buttonStyle(.pill(.soft, 26, padding: 11))
                        }
                        .environment(\.aiScreen, true)
                    }
                }
                    .padding(.horizontal, 13).padding(.vertical, 11)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(m.state == "failed" ? Tint.redBack : Tint.amberBack, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
            let all = m.services.map(\.service) + (m.off ?? [])
            VStack(spacing: 0) {
                if all.isEmpty {
                    Text("Nothing yet. Add a service to share it.").font(.system(size: 12.5)).foregroundStyle(Tint.dim)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(14)
                }
                ForEach(all, id: \.self) { s in
                    row(s, m.services.first { $0.service == s })
                    if s != all.last { Rule() }
                }
            }
            .whiteCard()
            if m.services.contains(where: { $0.service == .ssh }), model.answers[.ssh] == false {
                Text(Wording.remoteLoginOff).font(.system(size: 12.5)).foregroundStyle(Tint.dim).fixedSize(horizontal: false, vertical: true).padding(.horizontal, 4)
            }
        }
        .padding(.top, 8)
    }

    private func ask(_ s: IncomingModel.Sheet) {
        IncomingModel.shared.problem = nil
        IncomingModel.shared.sheet = s
    }

    /// `now` is nil for a service that is off here.
    private func row(_ s: ConnectService, _ now: ConnectStatus.Service?) -> some View {
        let m = computer
        let place = s.isLocal ? "Port \(s.port) here" : "\(s.host), port \(s.port): another machine, reached through this Mac"
        let there = now.flatMap { $0.macPort == 0 ? nil : ", 127.0.0.1:\($0.macPort) on \(m.name)" } ?? ""
        let look: Status
        if now == nil { look = Status(glyph: .pause, color: Tint.dim, back: Tint.well, words: "Off") }
        else if there.isEmpty { look = Status(glyph: .clock, color: Tint.amber, back: Tint.amberBack, words: "Waiting for approval on \(SafeText.line(m.name))") }
        else if model.answers[s] == false { look = Status(glyph: .warning, color: Tint.amber, back: Tint.amberBack, words: "Nothing answers here") }
        else if m.state == "up" { look = Status(glyph: .check, color: Tint.green, back: Tint.greenBack, words: "Ready") }
        else { look = Status(glyph: .offline, color: Tint.dim, back: Tint.well, words: "Not connected") }
        return HStack(spacing: 12) {
            HStack(spacing: 12) {
                Badge(status: look)
                VStack(alignment: .leading, spacing: 1) {
                    Text(s.name).font(.system(size: 14, weight: .semibold)).foregroundStyle(Tint.text)
                    Text(place + there).font(.system(size: 12.5)).foregroundStyle(Tint.dim)
                }
                Spacer(minLength: 8)
                Text(look.words).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(look.color).fixedSize()
            }
            .lineLimit(1)
            .accessibilityElement(children: .combine)
            IconMenu(glyph: .more, label: "More for \(s.name)", size: 26) {
                Button("Remove from the list", role: .destructive) { model.remove(s, on: now != nil, from: m.id) }
            }
            Toggle("Let \(m.name) use \(s.name)", isOn: Binding(get: { now != nil }, set: { model.set(s, on: $0, for: m.id) }))
                .toggleStyle(Switch())
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
    }
}

struct OutgoingDetails: View {
    let computer: ConnectStatus
    @ObservedObject private var model = OutgoingModel.shared
    @EnvironmentObject private var app: AppModel

    var body: some View {
        let m = computer, look = m.look(app.now)
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Badge(status: look, size: 40, back: look.back == Tint.well ? Tint.card : nil)
                VStack(alignment: .leading, spacing: 1) {
                    Text(m.name).font(.system(size: 16, weight: .bold)).lineLimit(1)
                    Text(look.words).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(look.color)
                }
                Spacer(minLength: 0)
            }
            Button(m.state == "failed" ? "Try again" : m.isOff ? "Connect" : "Disconnect") { model.connect(m.id, m.isOff) }
                .buttonStyle(.pill(m.isOff ? .primary : .soft, 34, wide: true))
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Rule()
                    VStack(alignment: .leading, spacing: 4) {
                        Fact("Address", m.address)
                        if let k = model.keys[m.id] {
                            if !k.its.isEmpty { Fact("Its key", k.its, lines: 3) }
                            if !k.own.isEmpty { Fact("This Mac's key", k.own, lines: 3) }
                        }
                        if let d = model.saved[m.id]?.pairedAt { Fact("Paired", d.formatted(date: .abbreviated, time: .shortened)) }
                        if let l = m.logins { Fact("Logins left", Wording.loginsLeft(used: l.used, limit: l.limit, freesAt: l.freesAt, now: app.now), lines: 2) }
                    }
                    Text("This Mac connects out, and only if \(m.name) proves that it has its key. No port opens here.")
                        .font(.system(size: 12.5)).foregroundStyle(Tint.dim).fixedSize(horizontal: false, vertical: true)
                }
            }
            .scrollIndicators(.never)
            HStack {
                Button { IncomingModel.shared.problem = nil; IncomingModel.shared.sheet = .outgoingLog(m) } label: { Tag("Log", .log) }.buttonStyle(.pill())
                Spacer()
                Button { IncomingModel.shared.problem = nil; IncomingModel.shared.sheet = .forget(m) } label: { Text("Forget \(m.name)…").foregroundStyle(Tint.red) }
                    .buttonStyle(.pill())
            }
        }
        .detailsPanel()
    }
}
