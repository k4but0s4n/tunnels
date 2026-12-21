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
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: r.canAlwaysAllow ? "sparkles" : "globe")
                    .font(.title2).foregroundStyle(r.canAlwaysAllow ? Color.accentColor : .orange)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 6) {
                    Text("\(r.client) wants to \(r.what)").font(.headline)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(detail(r)).font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Text(r.command)
                .font(.caption.monospaced())
                .padding(.horizontal, 10).padding(.vertical, 6)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.05)))
                .textSelection(.enabled)
            HStack {
                Button("Allow once") { model.answerAgent(r.id, .once) }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                if r.canAlwaysAllow {
                    Button("Always allow in this project") { model.answerAgent(r.id, .always) }
                }
                Spacer()
                Button("Deny", role: .cancel) { model.answerAgent(r.id, .deny) }
                    .keyboardShortcut(.cancelAction)
            }
            Text("Sharing a port to the internet always asks, even when allowed.")
                .font(.caption).foregroundStyle(.secondary)
            if model.agentQuestions.count > 1 {
                Text("\(model.agentQuestions.count - 1) more waiting after this one.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(20)
    }

    private func detail(_ r: AgentGate.Request) -> String {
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
