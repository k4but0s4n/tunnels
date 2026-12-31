import Foundation
import TunnelsCore

/// `tunnels mcp`: a Model Context Protocol server on stdin/stdout, for AI
/// agents such as Claude Code or Cursor. Add it with
///
///     claude mcp add tunnels -- tunnels mcp
///
/// Listing and pausing need nothing; starting a tunnel waits for the person
/// to allow it (in the Mac app, or `tunnels agents` on Linux); sharing a
/// port to the internet asks every time. A tunnel it suggests is only a filled-in
/// form until the person chooses a key and saves it. Keys never leave this computer.
enum MCPServer {
    static let tools: [[String: Any]] = [
        tool("list_tunnels", "List the SSH tunnels on this computer: name, state (up, paused, failed…), route and address.", [:], []),
        tool("start_tunnel", "Start (resume) a tunnel by name. The person is asked to allow it unless they already allowed it for this project. Waits up to 2 minutes for the answer.",
             ["name": ["type": "string", "description": "The tunnel's name, as list_tunnels shows it."]], ["name"]),
        tool("stop_tunnel", "Pause a tunnel by name.",
             ["name": ["type": "string", "description": "The tunnel's name."]], ["name"]),
        tool("share_port", "Give a port on this computer a public HTTPS address for 1 hour, through the free relay localhost.run. The person is always asked first. Returns the address.",
             ["port": ["type": "integer", "description": "The local port, such as 3000."]], ["port"]),
        tool("explain_tunnel", "What Tunnels knows about a tunnel that has a problem: its state, route, service check and the last lines ssh wrote. Read it and explain the problem yourself. Doesn't ask the person, and never holds a key.",
             ["name": ["type": "string", "description": "The tunnel's name, as list_tunnels shows it."]], ["name"]),
        tool("suggest_tunnel", "Suggest a new tunnel to a service that a server can reach. The person gets a filled-in form, checks it and chooses the key: nothing is added or started otherwise. Waits up to 2 minutes for the answer. Only use a server the person or their project named.",
             ["name": ["type": "string", "description": "A short name, such as Search."],
              "server": ["type": "string", "description": "The SSH server's address."],
              "user": ["type": "string", "description": "The user name to log in with, if known."],
              "ssh_port": ["type": "integer", "description": "The SSH port. 22 when left out."],
              "port": ["type": "integer", "description": "The service's port, such as 9200."],
              "target": ["type": "string", "description": "Where the service is, seen from the server. localhost when left out."],
              "local_port": ["type": "integer", "description": "The port on this computer. The same as port when left out."],
              "reason": ["type": "string", "description": "Why you need it, in one sentence. The person reads it."]], ["name", "server", "port", "reason"]),
        tool("list_requests", "The HTTP requests that reached a share (webhook inspector), oldest first.",
             ["name": ["type": "string", "description": "The share's name."]], ["name"]),
    ] + macTools

    #if os(macOS)
    static let macTools = [tool("proxmox_status", "How the person's Proxmox and VMware ESXi servers are: hosts, VMs, containers and storage, with their state, CPU, memory and disk. Read at most a minute ago. Only reads: nothing can be started, stopped or changed through it. Only servers the person shared with agents.", [:], [])]
    #else
    static let macTools: [[String: Any]] = []
    #endif

    static func tool(_ name: String, _ description: String, _ props: [String: Any], _ required: [String]) -> [String: Any] {
        ["name": name, "description": description,
         "inputSchema": ["type": "object", "properties": props, "required": required]]
    }

    nonisolated(unsafe) static var clientName = "An AI agent"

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
            if let info = params["clientInfo"] as? [String: Any], let n = info["name"] as? String { clientName = AgentProgram.displayName(n) }
            let version = params["protocolVersion"] as? String ?? "2025-06-18"
            return ok(["protocolVersion": version, "capabilities": ["tools": [:]],
                       "serverInfo": ["name": "tunnels", "version": TunnelsVersion.string],
                       "instructions": "Tunnels manages SSH tunnels on the person's computer. Use list_tunnels first. Starting a tunnel, sharing a port or suggesting a new tunnel asks the person; tell them to look for the Tunnels prompt."])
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
        func number(_ k: String) -> Int? { (args[k] as? Int) ?? (args[k] as? String).flatMap(Int.init) }
        _ = ask(ControlRequest(command: "agent-saw", client: clientName, directory: cwd))
        switch tool {
        case "explain_tunnel":
            guard let n = args["name"] as? String else { return ("Say which tunnel: name.", true) }
            let r = ask(ControlRequest(command: "get", name: n))
            guard let d = r?.details else { return (r?.message ?? "Couldn't read that tunnel.", true) }
            // It sees names in list_tunnels too, so they stay as they are.
            let report = AIReport(AIReport.Facts(d), tunnels: [d.tunnel], replaceNames: false, environment: .current(appVersion: TunnelsVersion.string))
            return (Wording.AI.reportIsData + "\n\n" + report.text, false)
        case "suggest_tunnel":
            guard let n = args["name"] as? String, let host = args["server"] as? String, let port = number("port") else { return ("Say its name, server and port.", true) }
            var r = ControlRequest(command: "agent-ask", client: clientName, directory: cwd)
            r.suggestion = AgentGate.Suggestion(name: n, host: host, user: args["user"] as? String ?? "", sshPort: number("ssh_port") ?? 22, target: args["target"] as? String ?? "localhost",
                                                port: port, localPort: number("local_port"), reason: String((args["reason"] as? String ?? "").prefix(300)))
            return askAndWait(r)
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
        case "proxmox_status":
            let r = ask(ControlRequest(command: "proxmox"))
            return (r?.message ?? "Couldn't read it.", !(r?.ok ?? false))
        case "start_tunnel":
            guard let n = args["name"] as? String else { return ("Say which tunnel: name.", true) }
            return askAndWait(ControlRequest(command: "agent-ask", name: n, client: clientName, directory: cwd))
        case "share_port":
            guard let p = number("port") else { return ("Say which port: port.", true) }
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
