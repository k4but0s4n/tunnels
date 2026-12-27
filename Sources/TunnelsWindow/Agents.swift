import CTunnelsGTK
import Foundation
import TunnelsCore

/// AI agents ask to start a tunnel or share a port, and only the person
/// answers. The service holds the questions; this shows them.
final class Agents {
    static let shared = Agents()

    var state: AgentGate.State { Service.shared.agents }
    private var dialog: Dialog?
    private var shown: String?
    /// Closed without an answer: the sidebar still has them.
    private var later: Set<String> = []

    /// A new question opens by itself, but never over another dialog, which
    /// someone may be typing in: then it comes when that one closes.
    func look() {
        if let id = shown, !state.waiting.contains(where: { $0.id == id }) { dialog?.quiet(); (dialog, shown) = (nil, nil) }
        later.formIntersection(state.waiting.map(\.id))
        guard shown == nil, MainWindow.shared.isShown, MainWindow.shared.dialogs.isEmpty, let r = state.waiting.first(where: { !later.contains($0.id) }) else { return }
        show(r)
    }

    /// From the notification, or the sidebar.
    func open(_ id: String? = nil) {
        guard shown == nil else { return }
        if let r = state.waiting.first(where: { $0.id == id }) ?? state.waiting.first { show(r) } else {
            MainWindow.shared.toast("No AI agent is waiting for an answer.")
        }
    }

    private func show(_ r: AgentGate.Request) {
        shown = r.id
        if case .suggest(let g) = r.action {
            dialog = askSuggestion(r, g) { [self] yes in
                later.insert(r.id)
                (dialog, shown) = (nil, nil)
                Service.shared.ask(ControlRequest(command: "agent-answer", name: r.id, answer: (yes ? AgentGate.Answer.once : .deny).rawValue)) { a in
                    guard yes, a?.ok == true else { return MainWindow.shared.toast(a?.message ?? Service.notRunning) }
                    // The person chooses the key, and saves it or not.
                    var t = g.tunnel
                    t.paused = false
                    Editor(t, isNew: true).open()
                }
            }
        } else { dialog = askAgent(r, tunnel: tunnel(r), more: state.waiting.count - 1) { [self] a in
            later.insert(r.id)
            (dialog, shown) = (nil, nil)
            Service.shared.ask(ControlRequest(command: "agent-answer", name: r.id, answer: a.rawValue)) { MainWindow.shared.toast($0?.message ?? Service.notRunning) }
        } }
        dialog?.closing { [self] in
            later.insert(r.id)
            (dialog, shown) = (nil, nil)
            onMain { MainWindow.shared.refresh() }
        }
    }

    /// What Settings shows, in a string.
    var signature: String { "\(state.allowed.sorted { $0.key < $1.key }) \(String(describing: state.log)) \(found.map { "\($0) \($1)" }) \(busy) \(problem ?? "")" }
    /// The agents installed here, and whether each has Tunnels in its list.
    private(set) var found: [(AgentProgram, Bool)] = []
    private(set) var busy = false
    private(set) var problem: String?
    private var lookedAt = Date.distantPast

    func find(now: Bool = false) {
        guard now || Date().timeIntervalSince(lookedAt) > 3 else { return }
        lookedAt = Date()
        background({ AgentProgram.allCases.filter { $0.find() != nil }.map { ($0, $0.isConnected()) } }) { [self] f in found = f; MainWindow.shared.refresh() }
    }

    /// The agent's own command changes the agent's own list.
    func change(_ p: AgentProgram, _ on: Bool) {
        (busy, problem) = (true, nil)
        MainWindow.shared.refresh()
        background({ on ? p.connect(tunnels: Self.tunnels) : p.disconnect() }) { [self] e in (busy, problem) = (false, e); find(now: true) }
    }
    static var tunnels: String { Spawn.which("tunnels") ?? "tunnels" }

    private func tunnel(_ r: AgentGate.Request) -> Tunnel? {
        guard case .start(let n) = r.action else { return nil }
        return Service.shared.tunnels.first { $0.name == n }
    }
}

/// The question and its answers. Nothing starts from a key that was meant for
/// a terminal: Enter does nothing until an answer is chosen.
@discardableResult
private func askAgent(_ r: AgentGate.Request, tunnel: Tunnel?, more: Int = 0, example: Bool = false, _ answer: @escaping (AgentGate.Answer) -> Void) -> Dialog {
    let d = Dialog(Wording.agentTitle(r), width: 500)
    let title = para(Wording.agentQuestion(r), "b xl")
    tg_label_center(title)
    let words = para(Wording.agentDetail(r, tunnel: tunnel), "dim", selectable: true)
    tg_label_center(words)
    let left = para("", "dim s")
    tg_label_center(left)
    let count = {
        let t = max(0, 120 + r.created.timeIntervalSinceNow)
        setText(left, example ? "This is an example. Nothing starts, whatever you press."
            : "With no answer in \(Wording.duration(t > 60 ? (t / 60).rounded(.up) * 60 : t.rounded(.up))), nothing starts." + (more > 0 ? " \(more) more waiting after this one." : ""))
    }
    count()
    let say = { (a: AgentGate.Answer) in d.quiet(); answer(a) }
    let answers = [button("Allow once", nil, .primary) { say(.once) },
                   r.canAlwaysAllow ? button("Always allow in this project") { say(.always) } : nil,
                   button("Deny") { say(.deny) }].compactMap { $0 }
    d.add(center(badge(r.canAlwaysAllow ? .agent : .globe, r.canAlwaysAllow ? "acc" : "warn", 60)), title, words, vbox(12, list: answers),
          r.canAlwaysAllow ? nil : { let p = para("Sharing asks every time.", "dim s"); tg_label_center(p); return p }(), left)
    // A click that was on its way to something else isn't an answer either.
    answers.forEach { enabled($0, false) }
    d.open(focus: words)
    after(0.7) { if d.showing { answers.forEach { enabled($0, true) } } }
    every(1) { if d.showing { count() }; return d.showing }
    return d
}

/// An agent suggests a tunnel: what it is, in the agent's words, and the form
/// to check it in.
@discardableResult
private func askSuggestion(_ r: AgentGate.Request, _ g: AgentGate.Suggestion, example: Bool = false, _ answer: @escaping (_ yes: Bool) -> Void) -> Dialog {
    let d = Dialog(Wording.agentTitle(r), width: 470)
    let short = AgentProgram.allCases.first { $0.name == r.client }?.short
    let rows = [fact("This computer", "localhost:\(g.localPort)"), fact("Server", SafeText.line(g.host) + (g.sshPort == 22 ? "" : ":\(g.sshPort)")),
                g.target == "localhost" ? nil : fact("Goes to", SafeText.line(g.target) + ":\(g.port)"),
                fact("Login", g.user.isEmpty ? "You choose it next" : SafeText.line(g.user)), fact("Key", "You choose it next")]
    let answers = [button("Review and add…", nil, .primary) { d.quiet(); answer(true) }, button("Don’t add") { d.quiet(); answer(false) }]
    let left = para(example ? "This is an example. Nothing is added, whatever you press." : "With no answer in 2 min, nothing is added.", "dim s")
    tg_label_center(left)
    d.add(hbox(12, middle(short.map { tile(nil, $0, 40) } ?? tile(.agent, "", 40)),
               middle(wide(vbox(2, para(Wording.agentQuestion(r), "sb"), r.directory.isEmpty ? nil : text("From " + Wording.folder(r.directory), "dim s"))))),
          css("well", vbox(5, list: rows)), g.reason.isEmpty ? nil : para("Its reason: " + Wording.agentReason(g), "dim", selectable: true), vbox(8, list: answers), left)
    // A click that was on its way to something else isn't an answer.
    answers.forEach { enabled($0, false) }
    d.open(focus: d.body)
    after(0.7) { if d.showing { answers.forEach { enabled($0, true) } } }
    return d
}

// MARK: Settings, AI, "Agents that use Tunnels"

func agentSettings() -> [W?] {
    let me = Agents.shared, state = me.state, log = state.log ?? AgentGate.Log()
    me.find()
    func quiet(_ s: String) -> W { let t = text(s, "dim"); gtk_widget_set_hexpand(t, 0); tg_label_ellipsis_off(t); return middle(t) }
    func asks(_ what: String, _ f: @escaping () -> Void) -> W { named(button("Asks you") { f() }, "Asks you: \(what)") }
    let programs = me.found.map { p, on -> W in
        let b = named(button(on ? "Remove" : "Connect…", nil, on ? .soft : .primary) { me.change(p, !on) }, (on ? "Remove Tunnels from " : "Connect ") + p.name)
        enabled(b, !me.busy)
        return line(p.name, on ? Wording.agentSeen(log.seen[p.name]) : "Found on this computer.", left: middle(tile(nil, p.short)), b)
    }
    let lately = log.entries.prefix(5).map { e -> W in
        let w = Wording.agentDid(e)
        let f = DateFormatter()
        f.dateStyle = .medium
        return line(w.title, w.detail, quiet(Calendar.current.isDateInToday(e.date) ? Wording.AI.time(e.date) : f.string(from: e.date)))
    }
    return [para(Wording.AI.agentsIntro), me.problem.map { note($0, .warn) },
            heading("Agents on this computer"),
            card(programs + [line("Cursor, VS Code, Antigravity or another", "Copy the settings to add yourself.", left: middle(tile(.agent)), button("Copy", .copy) {
                copy(AgentProgram.settings(tunnels: Agents.tunnels), toast: "Copied. Paste it where the agent keeps its MCP servers.")
            })]),
            heading("What agents may do"),
            card([line("See tunnels and explain a problem", "Names, states and routes. Never a key.", quiet("Doesn’t ask")),
                  line("Start a tunnel", Wording.agentsAllowed(state.allowed), asks("Start a tunnel") { showAllowed() }),
                  line("Suggest a new tunnel", "You get the filled-in form and choose the key.", asks("Suggest a new tunnel") {
                      let g = AgentGate.Suggestion(name: "Search", host: "search-1.example.com", user: "ops", port: 9200, reason: "The tests need the search index.")
                      askSuggestion(AgentGate.Request(client: "Claude Code", action: .suggest(g), directory: NSHomeDirectory() + "/code/acme"), g, example: true) { _ in }
                  }),
                  line("Share a port to the internet", "", quiet("Asks every time"))]),
            lately.isEmpty ? nil : heading("Lately"), lately.isEmpty ? nil : card(Array(lately))]
}

/// What no longer asks, to take back.
private func showAllowed() {
    let d = Dialog("Start a tunnel", width: 470)
    let rows = Agents.shared.state.allowed.filter { !$0.value.isEmpty }.sorted { $0.key < $1.key }.map { f, names -> W in
        var r: W!
        r = line(Wording.folder(f), "Always allowed: " + SafeText.line(names.joined(separator: ", ")), named(button("Take back") {
            Service.shared.ask(ControlRequest(command: "agent-forget", directory: f)) { a in
                if a?.ok == true { visible(r, false) }
                MainWindow.shared.toast(a?.message ?? Service.notRunning)
            }
        }, "Take back what agents may do in \(Wording.folder(f))"))
        return r
    }
    d.add(para("A window asks you each time: allow once, always allow in this project, or deny.", "dim"), rows.isEmpty ? nil : card(rows))
    d.foot(button("Show an example", nil, .link) {
        d.quiet()
        let t = Tunnel(name: "Staging DB", host: "db-staging", user: "deploy", keyPath: "", forwards: [.local(5432, 5432)])
        askAgent(AgentGate.Request(client: "Claude Code", action: .start(t.name), directory: NSHomeDirectory() + "/code/acme"), tunnel: t, example: true) { _ in }
    }, button("Done", nil, .primary) { d.close() })
    d.open()
}
