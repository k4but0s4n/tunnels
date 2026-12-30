import Foundation

/// The introduction a new user walks through before the app opens: what each
/// part is for, then their own servers. It is the same for everyone, reads
/// nothing and sends nothing.
public enum Introduction {
    public enum Step: Int, CaseIterable, Identifiable, Sendable {
        case welcome, tunnels, servers, workspaces, terminal, connect, shares, library, yours

        public var id: Int { rawValue }
        public var next: Step? { Step(rawValue: rawValue + 1) }
        public var back: Step? { Step(rawValue: rawValue - 1) }

        /// Its name in the list beside the pages: as in the app's sidebar.
        public var name: String {
            switch self {
            case .welcome: return "Welcome"
            case .tunnels: return "Tunnels"
            case .servers: return "Servers"
            case .workspaces: return "Workspaces"
            case .terminal: return "Terminal"
            case .connect: return "Connect"
            case .shares: return "Shared links"
            case .library: return "Library"
            case .yours: return "Your servers"
            }
        }

        public var title: String {
            switch self {
            case .welcome: return "Welcome to Tunnels"
            case .yours: return "Bring your servers"
            default: return name
            }
        }

        public var text: String {
            switch self {
            case .welcome: return "Everything for the servers you use over SSH, in one place. First a short look at each part, then your own servers."
            case .tunnels: return "Reach what runs on a server as if it ran on your Mac."
            case .servers: return "See how your servers are, at a glance."
            case .workspaces: return "Open everything a job needs in one click."
            case .terminal: return "Every server you connect to, one click away."
            case .connect: return "Use your other computers from here, and this Mac from them."
            case .shares: return "Show something on this Mac to someone else."
            case .library: return "What your servers and terminals share."
            case .yours: return "These are in your SSH config. Tick the ones you want to use. Tunnels reads the file and never changes it."
            }
        }

        /// Two or three things to know.
        public var points: [String] {
            switch self {
            case .welcome: return ["Your keys and passwords stay on this Mac.", "There is no account and no tracking."]
            case .tunnels: return ["A database, a web page or any port, kept up for you after sleep and network changes.",
                                   "It can start by itself when a program needs it.",
                                   "Keys only, and the server's identity is always checked."]
            case .servers: return ["Processor, memory, disks and services, over SSH. Nothing is installed on the server.",
                                   "Docker and Podman containers, and the machines in a Proxmox.",
                                   "Find the machines on your own network."]
            case .workspaces: return ["Tunnels, terminals and web pages, saved together with their layout.",
                                      "After a restart, Tunnels offers to bring them back.",
                                      "Close a workspace in one go. You are told if a command still runs."]
            case .terminal: return ["Split panes, and files next to the session.",
                                    "Ask AI about what is on the screen. It runs nothing by itself, and nothing is sent until you allow it.",
                                    "Run one command on several servers."]
            case .connect: return ["Pair with an invitation. Both sides say yes.",
                                   "At home it goes direct, away it takes another way you set.",
                                   "You choose what each computer may use."]
            case .shares: return ["A public address for a page you are building.", "Add a password, or an end time.", "See each request that comes in."]
            case .library: return ["Keys: make one, put it on a server, or replace an old one everywhere.",
                                   "Snippets: commands you keep.",
                                   "Known servers: the identities you trusted."]
            case .yours: return []
            }
        }
    }

    /// Whether to open it by itself: only for someone who has nothing in the
    /// app yet and didn't go through it, or close it, before.
    public static func opensItself(seen: Bool, tunnels: Int, savedServers: Int) -> Bool {
        !seen && tunnels == 0 && savedServers == 0
    }
}
