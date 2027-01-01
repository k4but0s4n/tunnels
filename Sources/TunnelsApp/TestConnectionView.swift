import AppKit
import SwiftUI
import TunnelsCore

/// "Test connection" as steps that stop where it fails and say what to check.
/// At most one login is sent, and none when the result is already known
/// (the server's identity is unknown, or the key is locked).
struct TestConnectionView: View {
    let tunnel: Tunnel
    var onClose: () -> Void
    @EnvironmentObject private var model: AppModel
    @StateObject private var run = TestRun()
    @State private var showOutput = false
    @State private var password = ""
    @State private var byHand = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Testing “\(tunnel.name.isEmpty ? tunnel.host : tunnel.name)”")
                    .font(.title3.weight(.semibold))
                Text(subtitle).font(.callout).foregroundStyle(.secondary)
            }

            VStack(alignment: .leading, spacing: 0) {
                ForEach(run.steps.indices, id: \.self) { i in
                    StepRow(step: run.steps[i], isLast: i == run.steps.count - 1)
                }
            }

            if let path = run.lockedKey {
                VStack(alignment: .leading, spacing: 8) {
                    CodeLine(Wording.keyUnlockCommand(path))
                    Button("Unlock key…") { run.unlockKey(tunnel, model: model) }
                        .prominentButton()
                        .help("Opens Terminal: you type the passphrase there, never in Tunnels. The test runs again once the key is unlocked.")
                }
            }

            if run.help != nil || run.trustTarget != nil {
                let help = run.help ?? []
                VStack(alignment: .leading, spacing: 6) {
                    SectionTitle("What to check")
                    ForEach(help.indices, id: \.self) { i in
                        Text("\(i + 1). \(help[i])").font(.callout).fixedSize(horizontal: false, vertical: true)
                    }
                    if run.passwordHost != nil {
                        Text("Type the password of “\(tunnel.user)” on \(tunnel.host) to add your key. Tunnels tests it and doesn't keep the password.")
                            .font(.callout).fixedSize(horizontal: false, vertical: true)
                        HStack {
                            SecureField("Password", text: $password)
                                .textFieldStyle(.roundedBorder)
                                .onSubmit { addKey() }
                            Button("Add my key") { addKey() }
                                .prominentButton()
                                .disabled(password.isEmpty || run.adding)
                        }
                        if let why = run.addProblem {
                            Label(why, systemImage: "exclamationmark.triangle.fill")
                                .font(.callout).foregroundStyle(Tint.red)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        if !byHand {
                            Button("Do it by hand instead") { byHand = true }.buttonStyle(.link)
                        }
                    }
                    if let command = run.serverCommand, byHand || run.passwordHost == nil {
                        Text("On the server, signed in as “\(run.serverUser)”, run this to accept your key:")
                            .font(.callout).fixedSize(horizontal: false, vertical: true)
                        CodeLine(command)
                    }
                    HStack {
                        if run.offerPublicKey {
                            Button("Copy the public key") { copyPublicKey() }.softButton()
                        }
                        if let target = run.trustTarget {
                            Button(target.kind == .unknown ? "Check its identity…" : "What changed…") {
                                model.show(.trust(target))
                            }
                            .prominentButton()
                        }
                    }
                    .controlSize(.small)
                }
                .padding(12)
                .card()
            }

            if let budget = run.budgetLine {
                Label(budget, systemImage: "shield.lefthalf.filled")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if !run.output.isEmpty {
                DisclosureGroup("Show ssh output", isExpanded: $showOutput) {
                    ScrollView {
                        Text(run.output.joined(separator: "\n"))
                            .font(.system(.caption2, design: .monospaced))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(height: 120)
                }
                .font(.callout)
            }

            HStack {
                Spacer()
                if run.finished && !run.ok {
                    Button("Test again") { run.start(tunnel, model: model) }.softButton()
                }
                Button("Done", action: onClose)
                    .prominentButton()
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(22)
        .frame(width: 540)
        .onAppear { run.start(tunnel, model: model) }
        .onDisappear { run.stopWaiting() }
    }

    private var subtitle: String {
        let who = tunnel.user.isEmpty ? tunnel.host : "\(tunnel.user)@\(tunnel.host)"
        if let j = tunnel.jump { return "One login to \(who) through \(Route.short(j.host))" }
        return "One login to \(who)"
    }

    private func addKey() {
        guard !password.isEmpty, !run.adding else { return }
        let typed = password
        password = ""
        run.addKey(tunnel, password: typed, model: model)
    }

    private func copyPublicKey() {
        let pub = tunnel.keyPath + ".pub"
        if let text = tunnel.publicKeyText {
            model.copy(text, toast: "Copied the public key")
        } else {
            model.notice = "There is no \((pub as NSString).lastPathComponent) beside the key. In Terminal, ssh-keygen -y -f \(shellQuote(tunnel.keyPath)) prints it."
        }
    }
}

/// The window version, opened from the panel.
struct TestConnectionWindow: View {
    let tunnelID: UUID
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        if let t = model.tunnels.first(where: { $0.id == tunnelID }) {
            TestConnectionView(tunnel: t, onClose: { dismiss() })
        } else {
            Text("This tunnel was removed.").padding(40)
        }
    }
}

struct TestStep: Equatable {
    enum State: Equatable { case waiting, running, ok, failed, notReached }
    var title: String
    var detail: String
    var state: State
}

struct StepRow: View {
    let step: TestStep
    let isLast: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(spacing: 0) {
                icon.frame(width: 22, height: 22)
                if !isLast {
                    Rectangle().fill(Color.secondary.opacity(0.25)).frame(width: 1.5).frame(minHeight: 16)
                }
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(step.title)
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(step.state == .notReached ? .secondary : .primary)
                if !step.detail.isEmpty {
                    Text(step.detail)
                        .font(.callout)
                        .foregroundStyle(step.state == .failed ? .primary : .secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.bottom, isLast ? 0 : 12)
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var icon: some View {
        switch step.state {
        case .waiting: Image(systemName: "circle").foregroundStyle(.tertiary)
        case .running: ProgressView().controlSize(.small)
        case .ok: Image(systemName: "checkmark.circle.fill").foregroundStyle(Tint.green)
        case .failed: Image(systemName: "xmark.octagon.fill").foregroundStyle(Tint.red)
        case .notReached: Image(systemName: "minus.circle").foregroundStyle(.tertiary)
        }
    }
}

@MainActor
final class TestRun: ObservableObject {
    @Published var steps: [TestStep] = []
    @Published var help: [String]?
    @Published var offerPublicKey = false
    /// What to run on the server so it accepts the key, when it refused it.
    @Published var serverCommand: String?
    var serverUser = ""
    /// Set when a password would let Tunnels add the key itself.
    @Published var passwordHost: SavedHost?
    @Published var adding = false
    @Published var addProblem: String?
    private var added = false
    /// The key to unlock, when the test stopped because it is locked.
    @Published var lockedKey: String?
    private var unlocking: Task<Void, Never>?
    /// The server to check, when its identity is the problem.
    @Published var trustTarget: TrustTarget?
    @Published var budgetLine: String?
    @Published var output: [String] = []
    @Published var finished = false
    @Published var ok = false

    private enum I { static let find = 0, connect = 1, identity = 2, login = 3 }

    func start(_ t: Tunnel, model: AppModel) {
        let via = t.jump.map { " through \(Route.short($0.host))" } ?? ""
        steps = [
            TestStep(title: "Find the server", detail: "", state: .running),
            TestStep(title: "Connect", detail: "To \(t.host), port \(t.port)\(via)", state: .waiting),
            TestStep(title: "Check the server's identity", detail: "", state: .waiting),
            TestStep(title: "Log in with your key", detail: t.agent == nil ? (t.keyPath as NSString).abbreviatingWithTildeInPath : t.keyDescription, state: .waiting),
        ]
        help = nil; offerPublicKey = false; serverCommand = nil; passwordHost = nil; addProblem = nil; trustTarget = nil; budgetLine = nil; output = []; finished = false; ok = false; lockedKey = nil

        Task {
            // 1. Name lookup, on this Mac only.
            let lookupHost = t.jump?.host ?? t.host
            let (found, ms) = await Task.detached { () -> (Bool, Int) in
                let start = Date()
                let ok = TunnelValidator.resolves(lookupHost)
                return (ok, Int(Date().timeIntervalSince(start) * 1000))
            }.value
            guard found else {
                fail(I.find, "\(lookupHost) can't be found. Check the name, and connect to your VPN if it needs one.",
                     help: ["Is the name spelled right?", "Does it need a VPN, or a jump host?"])
                return
            }
            set(I.find, .ok, "\(lookupHost) found in \(ms) ms")

            // 2–3. Is the server's identity known? Checked locally, before any login.
            let known = await Task.detached { HostKeys.knownFingerprints(host: t.host, port: t.port) }.value
            let jumpKnown = await Task.detached { t.jump.map { !HostKeys.knownFingerprints(host: $0.host, port: $0.port).isEmpty } ?? true }.value
            if !jumpKnown, let j = t.jump {
                set(I.connect, .notReached, steps[I.connect].detail)
                fail(I.identity, "This Mac doesn't know the jump host \(Route.short(j.host))'s identity yet, so ssh would refuse to connect. Check it once; then Tunnels remembers it.",
                     help: ["Compare the server's fingerprint with what its owner or hosting panel shows."])
                trustTarget = TrustTarget(kind: .unknown, host: j.host, port: j.port, tunnelID: t.id)
                budgetLine = "No login was sent."
                return
            }
            if known.isEmpty {
                set(I.connect, .notReached, steps[I.connect].detail)
                if t.jump == nil {
                    fail(I.identity, "This Mac doesn't know \(Route.short(t.host))'s identity yet, so ssh would refuse to connect. Check it once; then Tunnels remembers it.",
                         help: ["Compare the server's fingerprint with what its owner or hosting panel shows."])
                    trustTarget = TrustTarget(kind: .unknown, host: t.host, port: t.port, tunnelID: t.id)
                } else {
                    fail(I.identity, Wording.hostKeyUnknown(t), help: nil)
                }
                budgetLine = "No login was sent."
                return
            }

            // 4. One login.
            set(I.connect, .running, steps[I.connect].detail)
            let outcome = await withCheckedContinuation { (c: CheckedContinuation<TestOutcome, Never>) in
                model.supervisor.test(t) { c.resume(returning: $0) }
            }
            output = outcome.lines
            budget(t, model: model, sent: outcome.stage == .ssh || outcome.stage == .done || outcome.stage == .timeout)

            switch outcome.stage {
            case .done:
                set(I.connect, .ok, steps[I.connect].detail)
                set(I.identity, .ok, known.isEmpty ? "Checked by ssh" : "Its key matches the one in known_hosts")
                set(I.login, .ok, outcome.message)
                ok = true
                finished = true
            case .preflight:
                set(I.connect, .notReached, steps[I.connect].detail)
                set(I.identity, .notReached, "")
                var why = outcome.message
                if let path = Wording.lockedKey(of: t, said: why) {
                    lockedKey = path
                    // This window has Test again, not Reconnect.
                    why = why.replacingOccurrences(of: Wording.keyNeedsAgent(path),
                        with: "The key \((path as NSString).lastPathComponent) has a passphrase and is locked. Unlock it once, here or in Terminal, then test again. Tunnels never asks for the passphrase itself.")
                }
                fail(I.login, why, help: nil)
            case .loginLimit:
                set(I.connect, .notReached, steps[I.connect].detail)
                set(I.identity, .notReached, "")
                fail(I.login, outcome.message, help: nil)
            case .timeout:
                fail(I.connect, outcome.message, help: ["Is the server on, and is port \(t.port) open in its firewall?"])
            case .ssh:
                switch outcome.reason {
                case .noEncryption:
                    set(I.connect, .ok, steps[I.connect].detail)
                    fail(I.identity, outcome.message, help: nil)
                case .unreachable, .closedBeforeLogin, .none, .other:
                    fail(I.connect, outcome.message, help: ["Is the server on, and is port \(t.port) open in its firewall?",
                                                             "Could your address be blocked by the server?"])
                case .hostKeyUnknown:
                    set(I.connect, .ok, steps[I.connect].detail)
                    fail(I.identity, outcome.message, help: nil)
                    if t.jump == nil { trustTarget = TrustTarget(kind: .unknown, host: t.host, port: t.port, tunnelID: t.id) }
                case .hostKeyChanged:
                    set(I.connect, .ok, steps[I.connect].detail)
                    fail(I.identity, outcome.message, help: nil)
                    trustTarget = TrustTarget(kind: .changed, host: t.host, port: t.port, tunnelID: t.id)
                case .loginRefused:
                    set(I.connect, .ok, steps[I.connect].detail)
                    set(I.identity, .ok, "Its key matches the one in known_hosts")
                    serverCommand = t.publicKeyText.flatMap { SSHKeys.manualInstallCommand(publicKey: $0) }
                    serverUser = t.user
                    passwordHost = serverCommand == nil ? nil : SavedHost.passwordLogin(for: t)
                    fail(I.login, "The server refused \(t.agent == nil ? (t.keyPath as NSString).abbreviatingWithTildeInPath : t.keyDescription) for the user “\(t.user)”.",
                         help: ["Is “\(t.user)” the right user name on this server?"]
                            + (serverCommand == nil ? ["Is this key's public half in the server's ~/.ssh/authorized_keys?"] : []))
                    offerPublicKey = true
                case .localPortInUse, .remotePortBusy, .dropped:
                    set(I.connect, .ok, steps[I.connect].detail)
                    set(I.identity, .ok, "")
                    set(I.login, .ok, outcome.message)
                    ok = true
                    finished = true
                    // One that stopped for the refused key starts again.
                    if added, model.manager.tunnel(t.id)?.paused == false { model.reconnect(t.id) }
                }
            }
        }
    }

    /// Opens Terminal to unlock the key, then tests again once the agent holds
    /// it. Gives up after 3 minutes, or when the window closes.
    func unlockKey(_ t: Tunnel, model: AppModel) {
        guard let path = lockedKey else { return }
        PassphraseTerminal.unlock(path)
        unlocking?.cancel()
        unlocking = Task {
            for _ in 0..<90 {
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                // Closed, or tested again by hand in the meantime.
                guard !Task.isCancelled, lockedKey == path else { return }
                let open = await Task.detached { SSHKeys.isUnlocked(path) }.value
                guard !Task.isCancelled, lockedKey == path else { return }
                if open { return start(t, model: model) }
            }
        }
    }

    func stopWaiting() { unlocking?.cancel() }

    /// One login with the password, which adds the key; then the test again,
    /// with the key only. The password leaves the Keychain with the login.
    func addKey(_ t: Tunnel, password: String, model: AppModel) {
        guard let h = passwordHost, let pub = t.publicKeyText, let command = SSHKeys.installCommand(publicKey: pub) else { return }
        guard TerminalKeychain.save(password, account: h.keychainAccount) else {
            addProblem = "The Keychain didn't take the password."
            return
        }
        adding = true; addProblem = nil
        let login = model.supervisor.singleLogin(for: h.server, command: command, saved: h)
        guard case .login(let args, _) = login else {
            TerminalKeychain.delete(h.keychainAccount)
            adding = false
            if case .refused(let why) = login { addProblem = why }
            return
        }
        let env = SSHCommandBuilder.askpassEnvironment(for: h, helper: Bundle.main.executablePath ?? "").mapValues { Optional($0) }
        Task {
            let out = await Task.detached { Spawn.run(SSHCommandBuilder.systemSSH, args, environment: env) }.value
            TerminalKeychain.delete(h.keychainAccount)
            adding = false
            guard out?.status == 0 else {
                addProblem = out?.status == 255 ? "That didn't log in. The password may be wrong, or the server takes no passwords." : "The server couldn't save the key."
                return
            }
            added = true
            start(t, model: model)
        }
    }

    private func set(_ i: Int, _ s: TestStep.State, _ detail: String) {
        steps[i].state = s
        steps[i].detail = detail
    }

    private func fail(_ i: Int, _ message: String, help: [String]?) {
        set(i, .failed, message)
        for j in (i + 1)..<steps.count { steps[j].state = .notReached }
        self.help = help
        finished = true
    }

    private func budget(_ t: Tunnel, model: AppModel, sent: Bool) {
        let b = model.supervisor.loginBudget(for: ServerKey(host: t.host, port: t.port))
        let left = max(0, b.limit - b.used)
        var line = "\(left) of \(b.limit) logins to this server left"
        if let at = b.freesAt { line += " until \(at.formatted(date: .omitted, time: .shortened))" }
        line += sent ? ". No retry was sent." : ". No login was sent."
        budgetLine = line
    }
}
