import AppKit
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
                card(r)
            } else {
                Text("No AI agent is waiting for an answer.").foregroundStyle(.secondary).padding(30)
            }
        }
        .frame(width: 400)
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
                    .buttonStyle(.borderedProminent)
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

/// Settings › AI agents: how to connect Claude Code, Cursor or VS Code, and
/// what the question looks like when one asks.
struct AgentSettings: View {
    @State private var example: AgentGate.Request?
    @State private var copied = false
    private let command = "claude mcp add tunnels -- tunnels mcp"

    var body: some View {
        Form {
            Section {
                Text("An AI coding agent can list your tunnels and ask to start one when it needs, say, the staging database. Tunnels asks you first, here on the Mac, and the agent never sees a key.")
                    .fixedSize(horizontal: false, vertical: true)
            }
            Section("Claude Code") {
                HStack {
                    Text(command).font(.body.monospaced()).textSelection(.enabled)
                    Spacer()
                    Button(copied ? "Copied" : "Copy") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(command, forType: .string)
                        copied = true
                    }
                }
                Text("Run it once in Terminal. It needs the tunnels command (General › Command line).")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Cursor or VS Code") {
                Text("Add an MCP server with the command tunnels and the argument mcp.")
            }
            Section("When an agent asks") {
                HStack {
                    Text("A window asks: Allow once, Always allow in this project, or Deny. Sharing a port to the internet always asks.")
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button("Show an example") {
                        example = AgentGate.Request(client: "Claude Code", action: .start("Staging DB"),
                                                    directory: NSHomeDirectory() + "/code/acme-web")
                    }
                }
            }
        }
        .formStyle(.grouped)
        .sheet(item: $example) { r in
            VStack(spacing: 0) {
                Text("Example: nothing starts").font(.caption).foregroundStyle(.secondary).padding(.top, 10)
                AgentQuestionCard(request: r, detail: "From a terminal in ~/code/acme-web. It will reach localhost:5433. It never sees your key.") { _ in example = nil }
            }
            .frame(width: 420)
        }
    }
}
