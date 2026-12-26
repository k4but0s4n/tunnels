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
        dialog = askAgent(r, tunnel: tunnel(r), more: state.waiting.count - 1) { [self] a in
            later.insert(r.id)
            (dialog, shown) = (nil, nil)
            Service.shared.ask(ControlRequest(command: "agent-answer", name: r.id, answer: a.rawValue)) { MainWindow.shared.toast($0?.message ?? Service.notRunning) }
        }
        dialog?.closing { [self] in
            later.insert(r.id)
            (dialog, shown) = (nil, nil)
            onMain { MainWindow.shared.refresh() }
        }
    }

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

// MARK: Settings, AI agents

func agentSettings() -> [W?] {
    let add = "claude mcp add tunnels -- tunnels mcp"
    let allowed = Agents.shared.state.allowed.filter { !$0.value.isEmpty }.sorted { $0.key < $1.key }
    func can(_ what: String, _ sub: String, _ asks: String) -> W { line(what, sub, text(asks, "dim s")) }
    return [heading("Connect an agent"),
            card([css("row", hbox(12, middle(wide(vbox(2, text("Claude Code", "sb"), para(add, "mono s", selectable: true)))), named(button("Copy", .copy) { copy(add, toast: "Copied. Run it once in a terminal.") }, "Copy the command for Claude Code"))),
                  line("Cursor and VS Code", "Add an MCP server that runs the command tunnels with the argument mcp", named(button("Copy", .copy) { copy("tunnels mcp", toast: "Copied tunnels mcp") }, "Copy the command for Cursor and VS Code"))]),
            allowed.isEmpty ? nil : heading("Always allowed"),
            allowed.isEmpty ? nil : card(allowed.map { d, names in
                line(SafeText.line(tilde(d)), "May start " + SafeText.line(names.joined(separator: ", ")), named(button("Take back") {
                    Service.shared.ask(ControlRequest(command: "agent-forget", directory: d)) { MainWindow.shared.toast($0?.message ?? Service.notRunning) }
                }, "Take back what agents may do in \(tilde(d))"))
            }),
            heading("What an agent can do"),
            card([can("See names, states and routes", "", "Doesn't ask"), can("Pause a tunnel", "", "Doesn't ask"), can("Start a tunnel", "", "Asks you"),
                  can("Share a port", "For 1 hour, through the free relay", "Asks every time")]),
            para("These are the tools Tunnels gives it. An agent that you also let run commands is held back only by its own permission questions.", "dim s"),
            start(button("Show an example") {
                let t = Tunnel(name: "Postgres staging", host: "db-staging", user: "deploy", keyPath: "", forwards: [.local(5432, 5432)])
                askAgent(AgentGate.Request(client: "Claude Code", action: .start(t.name), directory: NSHomeDirectory() + "/code/acme-web"), tunnel: t, example: true) { _ in }
            })]
}
