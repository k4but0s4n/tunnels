import Foundation

/// The AI agents that Tunnels can add itself to. Each keeps its own list of
/// servers; Tunnels asks the agent's own command to change it, and only reads
/// the list to see whether it is there.
public enum AgentProgram: String, CaseIterable, Sendable, Identifiable {
    case claude, codex, grok

    public var id: String { rawValue }
    public var name: String {
        switch self {
        case .claude: return "Claude Code"
        case .codex: return "Codex"
        case .grok: return "Grok Build"
        }
    }
    /// On its tile.
    public var short: String { self == .claude ? "Cl" : self == .codex ? "Cx" : "Gr" }

    /// Where their installers put them. An app that was not started from a
    /// shell doesn't have these folders in its PATH.
    public func find(home: String = NSHomeDirectory()) -> String? {
        let places = ["\(home)/.local/bin/", "\(home)/.\(rawValue)/bin/", "/opt/homebrew/bin/", "/usr/local/bin/", "\(home)/.npm-global/bin/", "\(home)/.bun/bin/"]
        return Spawn.which(rawValue) ?? places.map { $0 + rawValue }.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    private func list(_ home: String) -> String {
        let e = ProcessInfo.processInfo.environment
        switch self {
        case .claude: return home + "/.claude.json"
        case .codex: return (e["CODEX_HOME"] ?? home + "/.codex") + "/config.toml"
        case .grok: return (e["GROK_HOME"] ?? home + "/.grok") + "/config.toml"
        }
    }

    public func isConnected(home: String = NSHomeDirectory()) -> Bool {
        guard let d = try? Data(contentsOf: URL(fileURLWithPath: list(home))) else { return false }
        return knows(d)
    }

    func knows(_ d: Data) -> Bool {
        if self == .claude {
            let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any]
            return (o?["mcpServers"] as? [String: Any])?["tunnels"] != nil
        }
        return String(decoding: d, as: UTF8.self).split(whereSeparator: \.isNewline)
            .contains { ["[mcp_servers.tunnels]", "[mcp_servers.\"tunnels\"]"].contains($0.trimmingCharacters(in: .whitespaces)) }
    }

    /// `tunnels`: the full path of the command.
    func adding(_ tunnels: String) -> [String] { ["mcp", "add"] + (self == .claude ? ["--scope", "user"] : []) + ["tunnels", "--", tunnels, "mcp"] }
    var removing: [String] { ["mcp", "remove"] + (self == .claude ? ["--scope", "user"] : []) + ["tunnels"] }

    /// Nil when it worked, else why not. Blocks.
    public func connect(tunnels: String) -> String? { change(adding(tunnels), to: true) }
    public func disconnect() -> String? { change(removing, to: false) }

    private func change(_ arguments: [String], to on: Bool) -> String? {
        guard let p = find() else { return "\(name) isn’t installed on \(Wording.here)." }
        _ = Spawn.run(p, arguments)
        // Its list is what counts, whatever it said.
        return isConnected() == on ? nil : "\(name) didn’t take the change. In \(Wording.terminal), run: " + ([rawValue] + arguments).map { shellQuote($0) }.joined(separator: " ")
    }

    /// For agents that Tunnels can't set up: what most of them take.
    public static func settings(tunnels: String) -> String {
        let o: [String: Any] = ["mcpServers": ["tunnels": ["command": tunnels, "args": ["mcp"]]]]
        return (try? JSONSerialization.data(withJSONObject: o, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])).map { String(decoding: $0, as: UTF8.self) } ?? ""
    }

    /// The name an agent says it has, as people know it.
    public static func displayName(_ raw: String) -> String {
        let l = raw.lowercased()
        let known = ["claude-code": "Claude Code", "claude-ai": "Claude", "cursor": "Cursor", "cursor-vscode": "Cursor",
                     "visual studio code": "VS Code", "vscode": "VS Code", "windsurf": "Windsurf", "zed": "Zed"]
        if let k = known[l] { return k }
        if l.hasPrefix("codex") { return "Codex" }
        if l.hasPrefix("grok") { return "Grok Build" }
        if l.hasPrefix("antigravity") { return "Antigravity" }
        return raw.split(whereSeparator: { $0 == "-" || $0 == "_" }).map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: " ")
    }
}
