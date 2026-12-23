import Foundation
import TunnelsCore

/// `tunnels mcp`: a Model Context Protocol server on stdin/stdout, for AI
/// agents such as Claude Code or Cursor. Add it with
///
///     claude mcp add tunnels -- tunnels mcp
///
/// Listing and pausing need nothing; starting a tunnel waits for the person
/// to allow it (in the Mac app, or `tunnels agents` on Linux); sharing a
/// port to the internet asks every time. Keys never leave this computer.
enum MCPServer {
    static let tools: [[String: Any]] = [
        tool("list_tunnels", "List the SSH tunnels on this computer: name, state (up, paused, failed…), route and address.", [:], []),
        tool("start_tunnel", "Start (resume) a tunnel by name. The person is asked to allow it unless they already allowed it for this project. Waits up to 2 minutes for the answer.",
             ["name": ["type": "string", "description": "The tunnel's name, as list_tunnels shows it."]], ["name"]),
        tool("stop_tunnel", "Pause a tunnel by name.",
             ["name": ["type": "string", "description": "The tunnel's name."]], ["name"]),
        tool("share_port", "Give a port on this computer a public HTTPS address for 1 hour, through the free relay localhost.run. The person is always asked first. Returns the address.",
             ["port": ["type": "integer", "description": "The local port, such as 3000."]], ["port"]),
        tool("list_requests", "The HTTP requests that reached a share (webhook inspector), oldest first.",
             ["name": ["type": "string", "description": "The share's name."]], ["name"]),
    ]

    static func tool(_ name: String, _ description: String, _ props: [String: Any], _ required: [String]) -> [String: Any] {
        ["name": name, "description": description,
         "inputSchema": ["type": "object", "properties": props, "required": required]]
    }

    nonisolated(unsafe) static var clientName = "An AI agent"

    /// "claude-code" → "Claude Code"
    static func displayName(_ raw: String) -> String {
        let known = ["claude-code": "Claude Code", "claude-ai": "Claude", "cursor": "Cursor", "cursor-vscode": "Cursor",
                     "visual studio code": "VS Code", "vscode": "VS Code", "windsurf": "Windsurf", "zed": "Zed", "codex": "Codex"]
        if let k = known[raw.lowercased()] { return k }
        return raw.split(whereSeparator: { $0 == "-" || $0 == "_" }).map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: " ")
    }

    static func run() -> Never {
        while let line = readLine(strippingNewline: true) {
            guard !line.trimmingCharacters(in: .whitespaces).isEmpty,
                  let obj = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] else {
                write(["jsonrpc": "2.0", "id": NSNull(), "error": ["code": -32700, "message": "Parse error"]])
                continue
            }
            if let reply = handle(obj) { write(reply) }
        }
        exit(0)
    }

    /// One JSON-RPC message in, the reply out (nil for a notification).
    static func handle(_ msg: [String: Any]) -> [String: Any]? {
        let id = msg["id"]
        guard let method = msg["method"] as? String else { return nil }
        let params = msg["params"] as? [String: Any] ?? [:]
        func ok(_ result: [String: Any]) -> [String: Any]? {
            id == nil ? nil : ["jsonrpc": "2.0", "id": id!, "result": result]
        }
        switch method {
        case "initialize":
            if let info = params["clientInfo"] as? [String: Any], let n = info["name"] as? String { clientName = displayName(n) }
            let version = params["protocolVersion"] as? String ?? "2025-06-18"
            return ok(["protocolVersion": version, "capabilities": ["tools": [:]],
                       "serverInfo": ["name": "tunnels", "version": TunnelsVersion.string],
                       "instructions": "Tunnels manages SSH tunnels on the person's computer. Use list_tunnels first. Starting a tunnel or sharing a port asks the person; tell them to look for the Tunnels prompt."])
        case "ping":
            return ok([:])
        case "tools/list":
            return ok(["tools": tools])
        case "tools/call":
            let name = params["name"] as? String ?? ""
            let args = params["arguments"] as? [String: Any] ?? [:]
            let (text, isError) = call(name, args)
            return ok(["content": [["type": "text", "text": text]], "isError": isError])
        default:
            if id == nil { return nil } // notifications/initialized and others
            return ["jsonrpc": "2.0", "id": id!, "error": ["code": -32601, "message": "Unknown method \(method)"]]
        }
    }

    static func call(_ tool: String, _ args: [String: Any]) -> (String, Bool) {
        guard ask(ControlRequest(command: "ping")) != nil else {
            return ("Tunnels isn't running on this computer, so nothing can be done. The person can start it.", true)
        }
        let cwd = FileManager.default.currentDirectoryPath
        switch tool {
        case "list_tunnels":
            guard let list = ask(ControlRequest(command: "status"))?.tunnels else { return ("Couldn't read the tunnels.", true) }
            if list.isEmpty { return ("No tunnels yet.", false) }
            return (list.map { s in
                "\(s.name) — \(s.status)" + (s.route.map { " — \($0)" } ?? "") + (s.url.map { " — \($0)" } ?? "")
            }.joined(separator: "\n"), false)
        case "stop_tunnel":
            guard let n = args["name"] as? String else { return ("Say which tunnel: name.", true) }
            let r = ask(ControlRequest(command: "pause", name: n))
            return (r?.message ?? "Paused.", !(r?.ok ?? false))
        case "list_requests":
            guard let n = args["name"] as? String else { return ("Say which share: name.", true) }
            let r = ask(ControlRequest(command: "requests", name: n))
            let ok = r?.ok ?? false
            return ((ok ? Wording.requestsAreData + "\n\n" : "") + (r?.message ?? ""), !ok)
        case "start_tunnel":
            guard let n = args["name"] as? String else { return ("Say which tunnel: name.", true) }
            return askAndWait(ControlRequest(command: "agent-ask", name: n, client: clientName, directory: cwd))
        case "share_port":
            guard let p = (args["port"] as? Int) ?? (args["port"] as? String).flatMap(Int.init) else { return ("Say which port: port.", true) }
            let (text, err) = askAndWait(ControlRequest(command: "agent-ask", port: p, client: clientName, directory: cwd))
            if err { return (text, err) }
            // Wait for the relay's address.
            let deadline = Date().addingTimeInterval(45)
            while Date() < deadline {
                if let s = ask(ControlRequest(command: "status"))?.tunnels?.first(where: {
                    $0.name.hasPrefix("Share :\(p)") && ($0.url?.hasPrefix("https://") ?? false) && $0.state == "up"
                }), let u = s.url {
                    return ("Shared: \(u) (for 1 hour). Anyone with the address can open it.", false)
                }
                usleep(500_000)
            }
            return (text + " The address isn't there yet; check list_tunnels in a moment.", false)
        default:
            return ("Tunnels has no tool called \(tool).", true)
        }
    }

    /// Sends the question and waits for the person's answer.
    static func askAndWait(_ req: ControlRequest) -> (String, Bool) {
        guard let r = ask(req) else { return ("Tunnels isn't running.", true) }
        guard r.ok else { return (r.message ?? "Tunnels said no.", true) }
        guard let id = r.agentRequest else { return (r.message ?? "Done.", false) }
        var status = r.agentStatus ?? "waiting"
        var message = r.message
        let deadline = Date().addingTimeInterval(130)
        while status == "waiting" && Date() < deadline {
            usleep(500_000)
            guard let s = ask(ControlRequest(command: "agent-status", name: id)) else { return ("Tunnels stopped.", true) }
            status = s.agentStatus ?? "expired"
            message = s.message
        }
        return (message ?? status, status != "allowed")
    }

    static func write(_ obj: [String: Any]) {
        guard let d = try? JSONSerialization.data(withJSONObject: obj) else { return }
        FileHandle.standardOutput.write(d + Data("\n".utf8))
    }
}
