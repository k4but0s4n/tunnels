import AppKit
import Combine
import SwiftUI
import TunnelsCore

/// An AI agent asks to start a tunnel or share a port: Allow once, Always
/// allow in this project, or Deny. Follows the AgentApproval mockup.
struct AgentApprovalView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    private let tick = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    var body: some View {
        Group {
            if let r = model.agentQuestions.first {
                if case .suggest(let g) = r.action {
                    SuggestionCard(request: r, suggestion: g, review: { model.review(r, g) }, deny: { model.answerAgent(r.id, .deny) })
                } else {
                    card(r).frame(width: 400)
                }
            } else {
                Text("No AI agent is waiting for an answer.").foregroundStyle(.secondary).padding(30).frame(width: 400)
            }
        }
        .onAppear { model.refreshAgentQuestions() }
        .onReceive(tick) { _ in
            model.refreshAgentQuestions()
            if model.agentQuestions.isEmpty { dismiss() }
        }
    }

    private func card(_ r: AgentGate.Request) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            AgentQuestionCard(request: r, detail: detail(r)) { model.answerAgent(r.id, $0) }
            if model.agentQuestions.count > 1 {
                Text("\(model.agentQuestions.count - 1) more waiting after this one.")
                    .font(.caption).foregroundStyle(.secondary)
                    .padding(.horizontal, 20).padding(.bottom, 14)
            }
        }
    }

    func detail(_ r: AgentGate.Request) -> String {
        let place = r.directory.isEmpty ? "" : "From a terminal in \((r.directory as NSString).abbreviatingWithTildeInPath). "
        switch r.action {
        case .start(let name):
            let ports = model.tunnels.first { $0.name == name }?.forwards.filter { $0.kind != .remote }
                .map { "localhost:\($0.listenPort)" } ?? []
            return place + (ports.isEmpty ? "" : "It will reach \(ports.joined(separator: ", ")). ") + "It never sees your key."
        case .share(let port):
            return place + "Anyone with the address could open port \(port) for 1 hour, through \(ShareRelay.defaultRelay.name)."
        case .suggest: return place
        }
    }
}

/// The question itself, as in the AgentApproval mockup: who asks and what,
/// the command, and three full-width answers.
struct AgentQuestionCard: View {
    let request: AgentGate.Request
    let detail: String
    let answer: (AgentGate.Answer) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: request.canAlwaysAllow ? "terminal" : "globe")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 44, height: 44)
                    .background(request.canAlwaysAllow ? Color.black : Color.orange, in: RoundedRectangle(cornerRadius: 10))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text("\(request.client) wants to \(request.what)").font(.headline)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(detail).font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Text(request.command)
                .font(.callout.monospaced())
                .padding(.horizontal, 12).padding(.vertical, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.05)))
                .textSelection(.enabled)
            VStack(spacing: 8) {
                Button { answer(.once) } label: { Text("Allow once").fontWeight(.semibold).frame(maxWidth: .infinity) }
                    .buttonStyle(.pill(.primary))
                    .keyboardShortcut(.defaultAction)
                if request.canAlwaysAllow {
                    Button { answer(.always) } label: { Text("Always allow in this project").frame(maxWidth: .infinity) }
                        .buttonStyle(.bordered)
                }
                Button(role: .cancel) { answer(.deny) } label: { Text("Deny").frame(maxWidth: .infinity) }
                    .buttonStyle(.bordered)
                    .keyboardShortcut(.cancelAction)
            }
            .controlSize(.large)
            Text("Sharing a port to the internet always asks, even when allowed.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding(20)
    }
}

/// An agent suggests a tunnel: what it is, in the agent's words, and the form
/// to check it in. As in the Propose mockup.
struct SuggestionCard: View {
    let request: AgentGate.Request
    let suggestion: AgentGate.Suggestion
    let review: () -> Void
    let deny: () -> Void
    /// How tall the window's own title bar is: the card goes over it.
    @State private var bar: CGFloat = 0

    var body: some View {
        let s = suggestion
        ModalCard(title: Wording.agentTitle(request), width: 470, close: deny) {
            HStack(spacing: 12) {
                if let p = AgentProgram.allCases.first(where: { $0.name == request.client }) { Tile(p.short, 40) } else { Tile(.robot, 40) }
                VStack(alignment: .leading, spacing: 2) {
                    Text(Wording.agentQuestion(request)).font(.system(size: 14, weight: .semibold))
                    if !request.directory.isEmpty { Text("From " + Wording.folder(request.directory)).font(.system(size: 12.5)).foregroundStyle(Tint.dim) }
                }
                .fixedSize(horizontal: false, vertical: true)
            }
            FactWell([("On this Mac", "localhost:\(s.localPort)"),
                      ("Server", SafeText.line(s.host) + (s.sshPort == 22 ? "" : ":\(s.sshPort)")),
                      s.target == "localhost" ? nil : ("Goes to", SafeText.line(s.target) + ":\(s.port)"),
                      ("Login", s.user.isEmpty ? "You choose it next" : SafeText.line(s.user)), ("Key", "You choose it next")].compactMap { $0 })
            if !s.reason.isEmpty {
                (Text("Its reason: ").fontWeight(.semibold).foregroundColor(Tint.text) + Text(Wording.agentReason(s)))
                    .font(.system(size: 13)).lineSpacing(3).foregroundStyle(Tint.dim).fixedSize(horizontal: false, vertical: true)
            }
            VStack(spacing: 8) {
                Button("Review and add…", action: review).buttonStyle(.pill(.primary, 36, wide: true))
                Button("Don’t add", action: deny).buttonStyle(.pill(.soft, 36, wide: true))
            }
            Text("With no answer in 2 min, nothing is added.").font(.system(size: 12)).foregroundStyle(Tint.dim).frame(maxWidth: .infinity)
        }
        .background(OwnTitle(bar: $bar))
        // SwiftUI draws the bar again after the window is set up.
        .toolbarBackground(.hidden, for: .windowToolbar)
        .padding(.top, -bar)
    }
}

/// The card has a title and a close button of its own, so the window shows none.
private struct OwnTitle: NSViewRepresentable {
    @Binding var bar: CGFloat

    func makeNSView(context: Context) -> NSView {
        let v = Look()
        v.found = { bar = $0 }
        return v
    }
    func updateNSView(_ v: NSView, context: Context) {}

    final class Look: NSView {
        private weak var changed: NSWindow?
        private var title: NSKeyValueObservation?
        var found: (CGFloat) -> Void = { _ in }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            // Only the agents' window: in Settings the card is a sheet.
            guard let window, window.sheetParent == nil, window.identifier?.rawValue.contains("agent-approval") == true else {
                title = nil
                return changed.map { set($0, false) } ?? ()
            }
            changed = window
            set(window, true)
            // SwiftUI shows the title again each time it draws the bar.
            title = window.observe(\.titleVisibility) { w, _ in
                if w.titleVisibility != .hidden { w.titleVisibility = .hidden }
            }
            let bar = window.frame.height - window.contentLayoutRect.height
            // Not while SwiftUI is still laying the view out.
            DispatchQueue.main.async { [weak self] in self?.found(bar) }
        }
        /// The window is used again for other questions, which have no title.
        private func set(_ w: NSWindow, _ own: Bool) {
            if own { w.styleMask.insert(.fullSizeContentView) } else { w.styleMask.remove(.fullSizeContentView) }
            w.titlebarAppearsTransparent = own
            w.titleVisibility = own ? .hidden : .visible
            w.isMovableByWindowBackground = own
            for b in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] { w.standardWindowButton(b)?.isHidden = own }
        }
    }
}

/// Settings, AI, "Agents that use Tunnels": the agents found here, what they
/// may do, and what they did.
struct AgentSettings: View {
    @EnvironmentObject private var model: AppModel
    @State private var found: [(program: AgentProgram, connected: Bool)] = []
    @State private var busy: AgentProgram?
    @State private var problem: String?
    @State private var log = AgentGate.Log()
    @State private var allowed: [String: [String]] = [:]
    @State private var example: AgentGate.Request?
    @State private var allowances = false
    private let tick = Timer.publish(every: 2, on: .main, in: .common).autoconnect()

    var body: some View {
        Text(Wording.AI.agentsIntro).font(.system(size: 13.5)).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
        if let problem { InfoNote(.warning, problem, amber: true) }
        SetGroup("Agents on this Mac") {
            ForEach(found, id: \.program) { p, on in
                TileRow(Tile(p.short), p.name, on ? Wording.agentSeen(log.seen[p.name], now: model.now) : "Found on this Mac.") {
                    Button(on ? "Remove" : "Connect…") { change(p, !on) }.buttonStyle(.pill(on ? .soft : .primary)).disabled(busy != nil)
                }
            }
            TileRow(Tile(.robot), "Cursor, VS Code, Antigravity or another", "Copy the settings to add yourself.", last: true) {
                Button { model.copy(AgentProgram.settings(tunnels: CommandLineTool.helperPath), toast: "Copied. Paste it where the agent keeps its MCP servers.") } label: { Tag("Copy", .copy) }.buttonStyle(.pill())
            }
        }
        SetGroup("What agents may do") {
            SetRow("See tunnels and explain a problem", "Names, states and routes. Never a key.") { quiet("Doesn’t ask") }
            SetRow("Start a tunnel", Wording.agentsAllowed(allowed)) { Button("Asks you") { allowances = true }.buttonStyle(.pill()) }
            SetRow("Suggest a new tunnel", "You get the filled-in form and choose the key.") {
                Button("Asks you") {
                    example = AgentGate.Request(client: "Claude Code", action: .suggest(.init(name: "Search", host: "search-1.example.com", user: "ops", port: 9200, reason: "The tests need the search index.")),
                                                directory: NSHomeDirectory() + "/code/acme")
                }
                .buttonStyle(.pill())
            }
            SetRow("Share a port to the internet", last: true) { quiet("Asks every time") }
        }
        if !log.entries.isEmpty {
            SetGroup("Lately") {
                let some = Array(log.entries.prefix(5))
                ForEach(some) { e in
                    let w = Wording.agentDid(e)
                    SetRow(w.title, w.detail, last: e.id == some.last?.id) {
                        quiet(Calendar.current.isDateInToday(e.date) ? Wording.AI.time(e.date) : e.date.formatted(date: .abbreviated, time: .omitted))
                    }
                }
            }
        }
        Color.clear.frame(height: 0)
            .onAppear(perform: look)
            .onReceive(tick) { _ in read() }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in look() }
            .sheet(item: $example) { r in
                VStack(spacing: 0) {
                    Text("Example: nothing starts").font(.system(size: 12)).foregroundStyle(Tint.dim).padding(.top, 10)
                    if case .suggest(let s) = r.action {
                        SuggestionCard(request: r, suggestion: s, review: { example = nil }, deny: { example = nil })
                    } else {
                        AgentQuestionCard(request: r, detail: "From a terminal in ~/code/acme. It will reach localhost:5433. It never sees your key.") { _ in example = nil }.frame(width: 420)
                    }
                }
                .background(Tint.window)
            }
            .sheet(isPresented: $allowances) { allowanceSheet }
    }

    /// What no longer asks, to take back.
    private var allowanceSheet: some View {
        ModalCard(title: "Start a tunnel", width: 470, close: { allowances = false }) {
            Text("A window asks you each time: allow once, always allow in this project, or deny.").font(.system(size: 13)).foregroundStyle(Tint.dim).fixedSize(horizontal: false, vertical: true)
            let list = allowed.filter { !$0.value.isEmpty }.sorted { $0.key < $1.key }
            if !list.isEmpty {
                VStack(spacing: 0) {
                    ForEach(list, id: \.key) { d, names in
                        SetRow(Wording.folder(d), "Always allowed: " + SafeText.line(names.joined(separator: ", ")), last: d == list.last?.key) {
                            Button("Take back") { model.manager.agents.forgetAllowances(in: d); read() }.buttonStyle(.pill())
                        }
                    }
                }
                .whiteCard()
            }
        } foot: {
            LinkButton("Show an example") {
                allowances = false
                example = AgentGate.Request(client: "Claude Code", action: .start("Staging DB"), directory: NSHomeDirectory() + "/code/acme")
            }
            Spacer()
            Button("Done") { allowances = false }.buttonStyle(.pill(.primary)).keyboardShortcut(.defaultAction)
        }
    }

    private func quiet(_ s: String) -> some View { Text(s).font(.system(size: 13)).foregroundStyle(Tint.dim) }

    private func read() {
        let s = model.manager.agents.state
        if let l = s.log, l != log { log = l }
        if s.allowed != allowed { allowed = s.allowed }
    }

    private func look() {
        read()
        Task {
            let now = await Task.detached { AgentProgram.allCases.filter { $0.find() != nil }.map { (program: $0, connected: $0.isConnected()) } }.value
            found = now
        }
    }

    /// The agent's own command changes the agent's own list.
    private func change(_ p: AgentProgram, _ on: Bool) {
        busy = p
        problem = nil
        let tunnels = CommandLineTool.helperPath
        Task {
            problem = await Task.detached { on ? p.connect(tunnels: tunnels) : p.disconnect() }.value
            busy = nil
            look()
        }
    }
}
