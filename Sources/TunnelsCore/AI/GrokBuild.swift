import Foundation

/// The person's Grok plan, through `grok`, the program of xAI's Grok Build. It
/// is made to run commands and read files, and Tunnels wants words only: it is
/// started without any tool, in an empty folder, inside its strictest sandbox,
/// and stopped at once when it still says that it has one.
///
/// Tried with Grok Build 2.0.13: leaving the tools and only denying them is
/// not enough, one of them still ran.
public struct GrokBuild: Sendable {
    /// Where `grok` is; nil: looked for.
    public var path: String?
    /// Its own folder with nothing of the person's in it.
    public var home: URL = AppPaths.directory.appendingPathComponent("grok", isDirectory: true)
    public var model = "grok-4.7-low"

    public init() {}

    /// Its installer puts it in a folder that apps don't look in.
    public static func find() -> String? {
        let places = ["/.local/bin/grok", "/.grok/bin/grok"].map { NSHomeDirectory() + $0 } + ["/opt/homebrew/bin/grok", "/usr/local/bin/grok"]
        return Spawn.which("grok") ?? places.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    static let tools = ["run_terminal_cmd", "read_file", "search_replace", "list_dir", "grep", "todo_write", "search_tool", "use_tool", "send_feedback", "write",
                        "exit_plan_mode", "ask_user_question", "image_gen", "image_edit", "image_to_video", "reference_to_video", "Delete", "StrReplace", "EditNotebook",
                        "Shell", "Await", "Execute", "CallMcpTool", "GetMcpTools", "FetchMcpResource", "ListMcpResources", "CreateGoal", "UpdateGoal", "CreatePlan",
                        "SwitchMode", "AskQuestion", "ReadLints", "XSearch", "SendFeedback", "GenerateImage", "GenerateVideo", "web_search", "web_fetch", "Agent"]

    static func arguments(folder: String, model: String) -> [String] {
        ["-p", "-", "--cwd", folder, "--tools=todo_write", "--disallowed-tools", tools.joined(separator: ","), "--deny", "*",
         "--permission-mode", "dontAsk", "--sandbox", "strict", "--disable-web-search", "--no-subagents", "--no-memory", "--no-plan",
         "--max-turns", "1", "--output-format", "streaming-json", "--no-auto-update", "--model", model]
    }

    /// Its own folder for settings and sign-in stays; the person's home does
    /// not, so that no plugin, hook or instruction file of theirs is started.
    private func environment(_ home: String) -> [String: String] {
        let e = ProcessInfo.processInfo.environment
        var out = ["HOME": home, "GROK_HOME": e["GROK_HOME"] ?? NSHomeDirectory() + "/.grok", "PATH": "/usr/bin:/bin:/usr/sbin:/sbin"]
        for k in ["USER", "LOGNAME", "LANG", "TMPDIR", "HTTPS_PROXY", "https_proxy", "NO_PROXY", "no_proxy", "SSL_CERT_FILE"] { out[k] = e[k] }
        return out
    }

    /// Who is signed in, or nil. It is there and nobody is signed in: "".
    public func who() -> String? {
        guard let grok = path ?? Self.find(), let r = Spawn.run(grok, ["whoami", "--format", "json"]),
              let o = try? JSONSerialization.jsonObject(with: Data(r.stdout.utf8)) as? [String: Any] else { return nil }
        guard o["isAuthenticated"] as? Bool == true else { return "" }
        return (o["userInfo"] as? [String: Any])?["email"] as? String ?? "Grok"
    }

    /// What it says, line by line.
    struct Reading {
        private(set) var problem: AIProblem?
        private(set) var checked = false
        private var pieces = ""
        private var whole: String?

        /// False: stop it now.
        mutating func take(_ line: String) -> Bool {
            guard let o = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] else { return true }
            switch o["type"] as? String {
            case "available_commands":
                // It says which tools it has before anything else.
                guard let tools = o["tools"] as? [Any], tools.isEmpty else { problem = .toolsLeft; return false }
                checked = true
            case "tool_call", "tool_call_update", "tool_use":
                problem = .toolsLeft
                return false
            case "text": pieces += o["data"] as? String ?? o["text"] as? String ?? ""
            case "result":
                if o["is_error"] as? Bool == true { problem = .busy } else { whole = o["result"] as? String ?? o["text"] as? String }
            case "error": problem = Self.problem(o["message"] as? String ?? "")
            default: break
            }
            return true
        }

        static func problem(_ m: String) -> AIProblem {
            let l = m.lowercased()
            if l.contains("not signed in") || l.contains("log in") || l.contains("login") { return .signInAgain }
            if l.contains("limit") || l.contains("quota") || l.contains("credits") { return .limitReached }
            if l.contains("cannot use this model") { return .noModel }
            return .busy
        }

        func result() throws -> String {
            if let problem { throw problem }
            // Without that first word about its tools, nothing is believed.
            guard checked else { throw AIProblem.toolsLeft }
            let t = whole ?? pieces
            guard !t.isEmpty else { throw AIProblem.unclear }
            return t
        }
    }

    func ask(_ q: AIQuestion, cancel: AICancel?) throws -> String {
        guard let grok = path ?? Self.find() else { throw AIProblem.notInstalled }
        let empty = home.appendingPathComponent("empty", isDirectory: true)
        try? AppPaths.makePrivateFolder(home)
        // Made new each time, so nothing can wait in it.
        try? FileManager.default.removeItem(at: empty)
        do { try AppPaths.makePrivateFolder(empty) } catch { throw AIProblem.unreachable }

        let reading = Locked(Reading()), ended = DispatchSemaphore(value: 0)
        final class Box: @unchecked Sendable { var child: PipedChild? }
        let box = Locked(Box())
        let stop: () -> Void = { box.with { $0.child?.kill() } }
        let child = try? PipedChild.start(grok, arguments: Self.arguments(folder: empty.path, model: model), environment: environment(home.path), maxLine: 4 << 20,
                                          onLine: { d in if let d, !reading.with({ $0.take(String(decoding: d, as: UTF8.self)) }) { stop() } }, onExit: { ended.signal() })
        guard let child else { throw AIProblem.notInstalled }
        box.with { $0.child = child }
        // It may have said so before `box` had it.
        if reading.with({ $0.problem != nil }) { child.kill() }
        cancel?.onCancel { child.kill() }
        _ = child.send(Data(Self.prompt(q).utf8))
        child.closeInput()
        if ended.wait(timeout: .now() + 180) == .timedOut { child.kill(); throw AIProblem.unreachable }
        if cancel?.isCancelled == true { throw AIProblem.cancelled }
        return try reading.with { try $0.result() }
    }

    /// It takes one text: the rules, then what was said.
    static func prompt(_ q: AIQuestion) -> String {
        ([q.instructions] + q.messages.map { ($0.fromPerson ? "Message:\n" : "Your earlier answer:\n") + $0.text }).joined(separator: "\n\n---\n\n") + "\n"
    }
}
