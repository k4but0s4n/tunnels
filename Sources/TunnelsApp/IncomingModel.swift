import AppKit
import SwiftUI
import SystemConfiguration
import TunnelsCore

/// Tunnels Connect on this Mac, for the Connect page. With it off, no port
/// is open and the receiver isn't running: this only reads the settings.
@MainActor
final class IncomingModel: ObservableObject {
    static let shared = IncomingModel()

    enum Sheet: Equatable {
        /// Which way first, then to invite or to paste an invitation.
        case way, pair, paste
        case reach, activity, newIdentity
        case addService(ConnectStatus), forget(ConnectStatus), outgoingLog(ConnectStatus)
        case approve(PairingRequest)
        case revoke(ConnectFile.PairedComputer)
        case rename(ConnectFile.PairedComputer)
        case port(ConnectFile.PairedComputer, IncomingService)
        case logIn(ConnectFile.PairedComputer, IncomingService)
    }

    let incoming: Incoming
    @Published private(set) var now: Incoming.Snapshot
    @Published var sheet: Sheet? {
        // A closed sheet can go away late, so an earlier pairing's problem is forgotten here too.
        didSet { if sheet == .paste, oldValue != .paste { OutgoingModel.shared.cancelPairing() } }
    }
    /// The service whose details are shown.
    @Published var picked: IncomingService.ID?
    /// Why the last change didn't happen, on the page or in the open sheet.
    @Published var problem: String?
    /// A change is on its way.
    @Published private(set) var busy = false
    /// The open invitation. Never logged and never written to disk.
    @Published private(set) var invitation: Invitation?

    /// One change after the other, away from the main thread: the Keychain
    /// and the disk may take a while.
    private let changes = DispatchQueue(label: "tunnels.incoming.changes")
    /// "Who can reach this Mac" was opened from the invitation, so it goes
    /// back there.
    var reachingToInvite = false
    /// The invitation starts with "on my network" picked.
    private(set) var invitingOnNetwork = false
    /// Where the open invitation was for, to show it again as it was left.
    var kept: (place: Int, host: String, port: String)?
    private var offers = OfferNews()
    /// The pasteboard's count after the invitation was copied.
    private var copied: Int?

    private init() {
        incoming = Incoming(program: Receiver.bundledPath(), identities: KeychainIdentityStore(), macName: Host.current().localizedName ?? "Mac")
        now = incoming.snapshot
        incoming.onChange = { s in
            DispatchQueue.main.async { MainActor.assumeIsolated { IncomingModel.shared.changed(s) } }
        }
    }

    /// Starts the receiver if the person left it on.
    func start() { change { try $0.startIfOn() } }

    func shutdown() {
        forgetCopy()
        incoming.shutdown()
    }

    private func changed(_ s: Incoming.Snapshot) {
        let before = now
        guard s != before else { return }
        now = s
        for news in offers.new(s) {
            Notifier.shared.post(news)
            AppModel.shared.showToast(Wording.offered(news).title)
        }
        if s.invitedUntil == nil, invitation != nil, !busy {
            // Its window was closed, so this is the only word about it.
            if s.asking == nil, before.invitedUntil != nil, sheet != .pair { AppModel.shared.showToast("The invitation ran out. Nobody was let in.") }
            invitation = nil
            forgetCopy()
        }
        if let r = s.asking, r != before.asking {
            // The person made an invitation, so this is what they wait for.
            problem = nil
            sheet = .approve(r)
            NSSound.beep()
            AppModel.shared.show(.main(.connect))
        }
        if before.asking != nil, s.asking == nil, case .approve? = sheet {
            sheet = nil
            let old = Set(before.computers.map(\.id))
            if let new = s.computers.first(where: { !old.contains($0.id) }) {
                picked = s.list(new).first?.id
                AppModel.shared.showToast("\(new.name) can connect now")
            } else {
                AppModel.shared.showToast("The pairing ended. Nothing was kept.")
            }
        }
    }

    /// Runs a change, then `done` if it worked. If not, `problem` says why.
    private func change(_ body: @escaping (Incoming) throws -> Void, done: @escaping @MainActor () -> Void = {}) {
        problem = nil
        busy = true
        let incoming = self.incoming
        changes.async {
            var failed: String?
            do { try body(incoming) } catch {
                failed = (error as? Incoming.Problem).map(Wording.incoming) ?? "The change could not be made. Try again."
            }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    let model = IncomingModel.shared
                    model.busy = false
                    if let failed { model.problem = failed } else { done() }
                }
            }
        }
    }

    // MARK: The receiver

    func turnOn() { change { try $0.turnOn() } }
    func turnOff() { change { try $0.turnOff() } }

    func listen(on address: String, port: Int, everyNetwork: Bool) {
        change({ try $0.setAddress(address, port: port, everyNetwork: everyNetwork) }) {
            if self.reachingToInvite { self.startInviting(onNetwork: true) } else { self.sheet = nil }
        }
    }

    func newIdentity() { change({ try $0.newIdentity() }) { self.sheet = nil } }

    /// To the invitation, turning it on if it isn't yet.
    func startInviting(onNetwork: Bool = false) {
        problem = nil
        reachingToInvite = false
        invitingOnNetwork = onNetwork
        sheet = .pair
        if !now.on { turnOn() }
    }

    var isListening: Bool { if case .listening = now.receiver { return true }; return false }

    // MARK: Pairing

    func invite() {
        forgetCopy()
        // The address is put in when it is copied: the person may still
        // change it, and it says nothing about who may come in.
        change { incoming in
            let i = try incoming.invite(host: "127.0.0.1")
            DispatchQueue.main.async { MainActor.assumeIsolated { IncomingModel.shared.invitation = i } }
        }
    }

    func cancelInvitation() {
        sheet = nil
        invitation = nil
        forgetCopy()
        change { $0.cancelInvitation() }
    }

    /// Copies it for this Mac alone, not for other devices, and asks
    /// clipboard managers not to keep it. It is taken off again when the
    /// invitation ends.
    func copy(_ i: Invitation) {
        let p = NSPasteboard.general
        p.prepareForNewContents(with: .currentHostOnly)
        p.setString(i.text, forType: .string)
        p.setString("", forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"))
        copied = p.changeCount
        AppModel.shared.showToast("Copied the invitation")
    }

    private func forgetCopy() {
        guard let c = copied else { return }
        copied = nil
        if NSPasteboard.general.changeCount == c { NSPasteboard.general.clearContents() }
    }

    func approve(_ r: PairingRequest, name: String, ports: [Int]) { change { try $0.approve(r, name: name, ports: ports) } }

    func refuse(_ r: PairingRequest) {
        sheet = nil
        change { try $0.refuse(r) }
    }

    // MARK: Paired computers

    func revoke(_ c: ConnectFile.PairedComputer) {
        change({ try $0.revoke(c.id) }) {
            self.sheet = nil
            AppModel.shared.showToast("Revoked \(c.name)")
        }
    }

    func requirePostQuantum(_ c: ConnectFile.PairedComputer, _ on: Bool) { change { try $0.requirePostQuantum(c.id, on) } }

    func rename(_ c: ConnectFile.PairedComputer, to name: String) { change({ try $0.rename(c.id, to: name) }) { self.sheet = nil } }

    func setPort(_ s: IncomingService, _ port: Int) { change({ try $0.allow(s.service, of: s.id.computer, at: port) }) { self.sheet = nil } }

    /// Turning one on gives it a port that is free now.
    func set(_ s: IncomingService, on: Bool) {
        let taken = now.takenPorts.union(tunnelPorts)
        change { incoming in
            let port = on ? IncomingPorts.suggest(for: s.service, taken: taken) : 0
            if on && port == 0 { throw Incoming.Problem.badPorts }
            try incoming.allow(s.service, of: s.id.computer, at: port)
        }
    }

    /// The ports of the person's own tunnels, also of those that are paused,
    /// and those that others may use.
    private var tunnelPorts: Set<Int> { Set(AppModel.shared.tunnels.flatMap { $0.forwards.filter { $0.kind != .remote }.map(\.listenPort) }).union(OutgoingModel.shared.offeredPorts) }

    func proposedPorts(_ all: [ConnectService]) -> [Int] { IncomingPorts.suggest(for: all, taken: now.takenPorts.union(tunnelPorts)) }

    // MARK: Using a service

    /// The saved host, or the ~/.ssh/config one, that goes to this port.
    func host(_ s: IncomingService) -> HostList.Host? {
        guard let p = s.localPort else { return nil }
        return TerminalModel.shared.hostList().all.first { ["127.0.0.1", "localhost"].contains($0.server.host) && $0.server.port == p }
    }

    /// A session through the port. The first time, the login is asked for.
    func openTerminal(_ s: IncomingService, on c: ConnectFile.PairedComputer) {
        guard s.localPort != nil else { return }
        if let h = host(s) { return AppModel.shared.show(.shell(h)) }
        problem = nil
        sheet = .logIn(c, s)
    }

    private func newHost(_ port: Int, on c: ConnectFile.PairedComputer, user: String) -> SavedHost {
        var h = SavedHost(host: "127.0.0.1", port: port, user: user, identity: HostsModel.shared.firstKey)
        h.label = c.name
        return h
    }

    /// Saves the host, checks its identity as for any new server, and opens
    /// the session. A password goes to the Keychain.
    func logIn(_ s: IncomingService, on c: ConnectFile.PairedComputer, user: String, password: String?) {
        guard let port = s.localPort else { return }
        let hosts = HostsModel.shared
        var h = newHost(port, on: c, user: user)
        if password != nil { h.auth = .password }
        hosts.newHost(filled: h)
        hosts.draftPassword = password ?? ""
        if let why = hosts.saveDraft() {
            hosts.cancel()
            problem = why
            return
        }
        sheet = nil
        let open = {
            guard let saved = TerminalModel.shared.hostList().all.first(where: { $0.saved?.id == h.id }) else { return }
            AppModel.shared.show(.shell(saved))
        }
        guard HostKeys.knownFingerprints(host: "127.0.0.1", port: port).isEmpty else { return open() }
        TerminalModel.shared.whenTrusted(ServerKey(host: "127.0.0.1", port: port), open)
        AppModel.shared.show(.trust(TrustTarget(kind: .unknown, host: "127.0.0.1", port: port, tunnelID: nil)))
    }

    /// Jump hosts, another key and the rest: the form for a new host.
    func hostSettings(_ s: IncomingService, on c: ConnectFile.PairedComputer, user: String) {
        guard let port = s.localPort else { return }
        sheet = nil
        HostActions.connect(.command(newHost(port, on: c, user: user)))
    }

    func sshCommand(_ s: IncomingService) -> String {
        let user = host(s)?.server.user ?? ""
        return "ssh -p \(s.localPort ?? 0) " + (user.isEmpty ? "" : user + "@") + "127.0.0.1"
    }

    /// "Wi-Fi" for en0, as in System Settings.
    static func networkNames() -> [String: String] {
        var names: [String: String] = [:]
        for i in (SCNetworkInterfaceCopyAll() as? [SCNetworkInterface]) ?? [] {
            if let id = SCNetworkInterfaceGetBSDName(i) as String?, let name = SCNetworkInterfaceGetLocalizedDisplayName(i) as String? { names[id] = name }
        }
        return names
    }
}
