import Foundation

/// A `tunnels://` link, from a bookmark, a launcher or a script:
/// `tunnels://pause/NAME`, `tunnels://terminal`. Any page or app may ask to
/// open one, so it can do only what is listed here, each through the same
/// control requests as the `tunnels` command.
public struct AppLink: Equatable, Sendable {
    public enum Action: String, CaseIterable, Sendable {
        case open, terminal
        case quickShare = "quick-share", pauseAll = "pause-all", resumeAll = "resume-all"
        case pause, resume, reconnect, toggle, shell
        case openForward = "open-forward", copyLink = "copy-link"

        public var needsName: Bool {
            switch self {
            case .open, .terminal, .quickShare, .pauseAll, .resumeAll: return false
            default: return true
            }
        }
    }

    public var action: Action
    /// A tunnel, or "@Group"; empty when the action takes none.
    public var name: String

    /// nil when it isn't a link Tunnels knows, or lacks the name it needs.
    public init?(_ text: String) {
        guard text.utf8.count <= 2_048, text.lowercased().hasPrefix("tunnels://") else { return nil }
        var parts = text.dropFirst("tunnels://".count).split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        let word = parts.removeFirst().lowercased()
        if parts.last == "" { parts.removeLast() }
        guard let action = Action(rawValue: word == "panel" ? "open" : word),
              let name = parts.joined(separator: "/").removingPercentEncoding,
              !SafeText.hasInvisible(name), action.needsName == !name.isEmpty else { return nil }
        self.action = action
        self.name = name
    }
}
