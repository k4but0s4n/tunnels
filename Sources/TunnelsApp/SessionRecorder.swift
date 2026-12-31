import SwiftTerm
import TunnelsCore

/// Keeps a session's commands and what they printed for Ask (`SessionMemory`),
/// while an AI is connected and the host isn't shut to it. It only fills this
/// app's memory: what goes to an AI is decided with each question.
@MainActor
final class SessionRecorder {
    private var follower = SessionFollower<BufferLine>()

    /// Nothing is kept where no AI may read, also not what was kept before.
    private func isOn(_ tab: TerminalTab) -> Bool {
        if AIModel.shared.settings.canUseTerminal, !AIModel.never(tab) { return true }
        follower = SessionFollower()
        return false
    }

    func pressedReturn(in v: TunnelsTerminalView, of tab: TerminalTab) {
        guard isOn(tab), !v.getTerminal().isCurrentBufferAlternate, let at = v.lineAtCursor else { return }
        follower.pressedReturn(v.wholeLine, upToCursor: v.lineToCursor, anchor: at, same: follower.open?.anchor === at) {
            v.seen(from: $0.anchor, text: $0.line, toEnd: false)
        }
    }

    func ended(_ code: Int?) { follower.ended(code) }

    /// With the newest command as it is now.
    func now(_ tab: TerminalTab) -> SessionMemory? {
        guard isOn(tab) else { return nil }
        guard let v = tab.pane, let open = follower.open else { return follower.memory }
        let full = v.getTerminal().isCurrentBufferAlternate, line = v.lineToCursor
        let back = open.prompt.isAlone(line) || open.prompt.command(in: line) != nil
        return follower.now({ open in full ? .init(line: open.line, output: "") : v.seen(from: open.anchor, text: open.line, toEnd: !back) }, atPrompt: line, full: full)
    }
}
