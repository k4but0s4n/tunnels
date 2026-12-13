import Foundation
import TunnelsCore

// The new-tunnel and edit form of `tunnels ui`: the terminal version of the
// Mac app's editor. One screen with the kind, the fields, a diagram of the
// route, live checks and a field to paste an ssh command into. Everything it
// saves goes through the same validation and the same `add`/`update` requests
// as the rest of Tunnels.

/// A plain-words reason the form can't make a tunnel yet.
struct FormError: Error, CustomStringConvertible { var description: String }

final class TunnelForm {
    enum Field: Int, CaseIterable { case kind, name, group, server, key, jump, idle, networks, portA, targetB, paste }
    enum Outcome { case stay, cancel, save(Tunnel) }

    struct Check { var ok: Bool; var warning: Bool; var text: String }

    let editing: Tunnel?
    var kind: ForwardKind = .local
    var values: [Field: String] = [:]
    var focus: Field = .name
    var message = ""
    var messageIsError = false

    // Checks run off the main loop (they look up DNS, ports and files).
    private let lock = NSLock()
    private var checks: [Check] = []
    private var generation = 0
    var onChecksChanged: (() -> Void)?

    convenience init() { self.init(editing: nil) }

    init(editing t: Tunnel?) {
        editing = t
        if let t { load(t) } else {
            values[.key] = Self.defaultKey()
            values[.portA] = ""
            focus = .paste
        }
        refreshChecks()
    }

    var title: String { editing == nil ? "New tunnel" : "Edit \(editing!.name)" }

    /// A form can hold one forward; a tunnel with more is edited as JSON.
    static func canEdit(_ t: Tunnel) -> Bool { t.forwards.count == 1 && t.agent == nil }

    private static func tilde(_ p: String) -> String {
        let home = Self.home
        return p.hasPrefix(home + "/") ? "~" + p.dropFirst(home.count) : p
    }

    static var home: String { ProcessInfo.processInfo.environment["HOME"].flatMap { $0.hasPrefix("/") ? $0 : nil } ?? NSHomeDirectory() }

    static func defaultKey() -> String {
        ["id_ed25519", "id_ecdsa", "id_rsa"].map { home + "/.ssh/" + $0 }
            .first { FileManager.default.fileExists(atPath: $0) }.map(tilde) ?? ""
    }

    private func load(_ t: Tunnel) {
        values[.name] = t.name
        values[.group] = t.group ?? ""
        values[.server] = (t.user.isEmpty ? "" : t.user + "@") + t.host + (t.port == 22 ? "" : ":\(t.port)")
        values[.key] = Self.tilde(t.keyPath)
        if let j = t.jump {
            values[.jump] = (j.user.isEmpty ? "" : j.user + "@") + j.host + (j.port == 22 ? "" : ":\(j.port)")
        } else { values[.jump] = "" }
        values[.idle] = t.onDemand.map { String($0.idleMinutes) } ?? ""
        values[.networks] = t.networkRule?.text ?? ""
        if let f = t.forwards.first {
            kind = f.kind
            values[.portA] = String(f.listenPort)
            values[.targetB] = f.kind == .dynamic ? "" : "\(f.targetHost):\(f.targetPort)"
        }
    }

    // MARK: Fields

    var visibleFields: [Field] {
        Field.allCases.filter { !($0 == .targetB && kind == .dynamic) && !($0 == .paste && editing != nil) }
    }

    func label(_ f: Field) -> String {
        switch f {
        case .kind: return "Kind"
        case .name: return "Name"
        case .group: return "Group"
        case .server: return "Server"
        case .key: return "Key"
        case .jump: return "Jump via"
        case .idle: return "On demand"
        case .networks: return "Wi-Fi"
        case .portA: return kind == .remote ? "Server port" : "Local port"
        case .targetB: return kind == .remote ? "Send to" : "To"
        case .paste: return "ssh command"
        }
    }

    func hint(_ f: Field) -> String {
        switch f {
        case .kind: return "← → to change"
        case .name: return "a short name, such as Cloud web"
        case .group: return "optional: Work, Home lab… pauses and resumes together"
        case .server: return "user@host or user@host:port"
        case .key: return "the one key it logs in with"
        case .jump: return "optional: user@host it goes through"
        case .idle: return "optional: minutes unused before it stops; connects when used"
        case .networks: return "optional: only Home, Studio · not Cafe"
        case .portA: return kind == .remote ? "the port opened on the server" : "the port on \(Wording.here)"
        case .targetB: return kind == .remote ? "host:port on \(Wording.here) (localhost:3000)" : "host:port as the server sees it (localhost:5432)"
        case .paste: return "paste it and press ↵: the fields fill in"
        }
    }

    // MARK: Keys

    func handle(_ key: TUI.Key) -> Outcome {
        message = ""
        let order = visibleFields
        let i = order.firstIndex(of: focus) ?? 0
        switch key {
        case .esc, .ctrl("c"): return .cancel
        case .ctrl("s"): return trySave()
        case .tab, .down: focus = order[(i + 1) % order.count]
        case .backtab, .up: focus = order[(i - 1 + order.count) % order.count]
        case .enter:
            if focus == .paste { pasteCommand(); return .stay }
            if i == order.count - 1 || (focus == .targetB && editing != nil) || (focus == .portA && kind == .dynamic && editing != nil) {
                return trySave()
            }
            focus = order[(i + 1) % order.count]
        case .left where focus == .kind: cycleKind(-1)
        case .right where focus == .kind, .char(" ") where focus == .kind: cycleKind(1)
        case .backspace:
            if focus != .kind, var v = values[focus], !v.isEmpty { v.removeLast(); values[focus] = v; changed() }
        case .ctrl("u"):
            if focus != .kind { values[focus] = ""; changed() }
        case .char(let ch):
            if focus == .kind {
                switch ch.lowercased() {
                case "f": setKind(.local)
                case "r": setKind(.remote)
                case "s": setKind(.dynamic)
                default: break
                }
            } else { values[focus, default: ""].append(ch); changed() }
        case .text(let s):
            // A paste, or keys typed faster than one read: one at a time.
            // A newline at the end of a pasted command fills the form in.
            for ch in s {
                switch ch {
                case "\u{7F}", "\u{8}": _ = handle(.backspace)
                case "\r", "\n", "\r\n":
                    if focus == .paste, ch == s.last { pasteCommand() } else if focus == .paste { values[focus, default: ""].append(" ") }
                case "\t": _ = handle(.tab)
                default:
                    if ch.unicodeScalars.allSatisfy({ $0.value >= 0x20 && $0.value != 0x7F }) { _ = handle(.char(ch)) }
                }
            }
        default: break
        }
        return .stay
    }

    private func cycleKind(_ d: Int) {
        let all: [ForwardKind] = [.local, .remote, .dynamic]
        setKind(all[((all.firstIndex(of: kind) ?? 0) + d + all.count) % all.count])
    }

    private func setKind(_ k: ForwardKind) {
        guard k != kind else { return }
        kind = k
        changed()
    }

    private func changed() { refreshChecks() }

    /// Fills the fields from a pasted ssh command.
    private func pasteCommand() {
        let text = (values[.paste] ?? "").trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { focus = .name; return }
        let r = applyPaste()
        if let e = r.error { message = e; messageIsError = true; return }
        message = r.note ?? "Filled in from the command. Check the fields, then ^s to save."
        messageIsError = r.multiple
        focus = .name
        refreshChecks()
    }

    /// Parses the paste field into the other fields.
    func applyPaste() -> (error: String?, note: String?, multiple: Bool) {
        let text = (values[.paste] ?? "").trimmingCharacters(in: .whitespaces)
        switch SSHCommandParser.parse(text, name: values[.name]?.isEmpty == false ? values[.name] : nil) {
        case .failure(let e):
            return (e.description, nil, false)
        case .success(let r):
            let keep = values[.name] ?? ""
            let keyBefore = values[.key] ?? ""
            load(r.tunnel)
            if !keep.isEmpty { values[.name] = keep }
            var notes = r.notes
            if r.tunnel.keyPath.isEmpty {
                // No -i in the command: keep the key the form already had.
                values[.key] = keyBefore.isEmpty ? Self.defaultKey() : keyBefore
                notes.removeAll { $0.contains("names no key") }
                if let k = values[.key], !k.isEmpty { notes.insert("The command names no key, so it uses \(k). Change it if that's not the one.", at: 0) }
            }
            values[.paste] = ""
            if r.tunnel.forwards.count > 1 {
                return (nil, "That command has \(r.tunnel.forwards.count) forwards; the form keeps the first. Use `tunnels add` for all of them.", true)
            }
            return (nil, notes.first, false)
        }
    }

    // MARK: Building the tunnel

    private static func splitServer(_ s: String) -> (user: String, host: String, port: Int)? {
        var rest = s.trimmingCharacters(in: .whitespaces)
        guard !rest.isEmpty else { return nil }
        var user = ProcessInfo.processInfo.environment["USER"] ?? NSUserName()
        if let at = rest.lastIndex(of: "@") { user = String(rest[..<at]); rest = String(rest[rest.index(after: at)...]) }
        var port = 22
        if rest.hasPrefix("[") , let close = rest.firstIndex(of: "]") {
            let after = rest[rest.index(after: close)...]
            if after.hasPrefix(":"), let p = Int(after.dropFirst()) { port = p }
            rest = String(rest[rest.index(after: rest.startIndex)..<close])
        } else if rest.filter({ $0 == ":" }).count == 1, let colon = rest.firstIndex(of: ":") {
            guard let p = Int(rest[rest.index(after: colon)...]) else { return nil }
            port = p
            rest = String(rest[..<colon])
        }
        return (user, rest, port)
    }

    private static func splitTarget(_ s: String, defaultPort: Int) -> (host: String, port: Int)? {
        let v = s.trimmingCharacters(in: .whitespaces)
        if v.isEmpty { return defaultPort > 0 ? ("localhost", defaultPort) : nil }
        if let p = Int(v) { return ("localhost", p) }
        guard let colon = v.lastIndex(of: ":"), let p = Int(v[v.index(after: colon)...]) else { return nil }
        var h = String(v[..<colon])
        if h.hasPrefix("[") && h.hasSuffix("]") { h = String(h.dropFirst().dropLast()) }
        return (h.isEmpty ? "localhost" : h, p)
    }

    private static func expand(_ p: String) -> String {
        let v = p.trimmingCharacters(in: .whitespaces)
        return v.hasPrefix("~/") ? home + v.dropFirst(1) : v
    }

    /// The tunnel the fields describe, or what is missing.
    func build() -> Result<Tunnel, FormError> {
        guard let server = Self.splitServer(values[.server] ?? "") else {
            return .failure(FormError(description: (values[.server] ?? "").isEmpty ? "Enter the server, as user@host." : "The server should look like user@host or user@host:port."))
        }
        guard let listen = Int((values[.portA] ?? "").trimmingCharacters(in: .whitespaces)) else {
            return .failure(FormError(description: "Enter the \(label(.portA).lowercased()) as a number."))
        }
        let forward: Forward
        switch kind {
        case .dynamic:
            forward = .socks(listen)
        case .local:
            guard let to = Self.splitTarget(values[.targetB] ?? "", defaultPort: listen) else {
                return .failure(FormError(description: "Write where it goes as host:port, such as localhost:5432."))
            }
            forward = .local(listen, to: to.host, to.port)
        case .remote:
            guard let to = Self.splitTarget(values[.targetB] ?? "", defaultPort: 0) else {
                return .failure(FormError(description: "Write where it goes on \(Wording.here) as host:port, such as localhost:3000."))
            }
            forward = .remote(listen, to: to.host, to.port)
        }
        let key = Self.expand(values[.key] ?? "")
        var jump: JumpHost?
        let jumpText = (values[.jump] ?? "").trimmingCharacters(in: .whitespaces)
        if !jumpText.isEmpty {
            guard let j = Self.splitServer(jumpText) else { return .failure(FormError(description: "The jump host should look like user@host or user@host:port.")) }
            jump = JumpHost(host: j.host, port: j.port, user: j.user, keyPath: key)
        }
        var name = (values[.name] ?? "").trimmingCharacters(in: .whitespaces)
        if name.isEmpty { name = server.host.split(separator: ".").first.map(String.init) ?? server.host }

        var t = editing ?? Tunnel(name: name, host: server.host, user: server.user, keyPath: key, forwards: [forward])
        t.name = name
        t.group = Tunnel.cleanGroup(values[.group])
        t.host = server.host
        t.port = server.port
        t.user = server.user
        t.keyPath = key
        t.jump = jump
        let idleText = (values[.idle] ?? "").trimmingCharacters(in: .whitespaces)
        if idleText.isEmpty || idleText.lowercased() == "off" {
            t.onDemand = nil
        } else {
            guard let m = Int(idleText), m > 0 else { return .failure(FormError(description: "Write on demand as minutes, such as 10, or leave it empty.")) }
            t.onDemand = OnDemand(idleMinutes: m)
        }
        t.networkRule = NetworkRule.parse(values[.networks] ?? "")
        // Keep the old forward's id and web setting when only its numbers changed.
        var f = forward
        if let old = editing?.forwards.first, old.kind == f.kind { f.id = old.id; f.web = old.web; f.bindAddress = old.bindAddress }
        t.forwards = [f]
        if let c = t.healthCheck, f.kind != .local || c.port != f.listenPort { t.healthCheck = nil }
        return .success(t)
    }

    private func trySave() -> Outcome {
        switch build() {
        case .failure(let m):
            message = m.description; messageIsError = true
            return .stay
        case .success(let t):
            let others = TunnelStore().load().tunnels
            let held: Set<Int> = editing.map { Set($0.forwards.filter { $0.kind != .remote }.map(\.listenPort)) } ?? []
            let blocking = TunnelValidator.validate(t, others: others, portsHeldByThisTunnel: held).filter { !$0.isWarning }
            if let p = blocking.first {
                message = p.message; messageIsError = true
                return .stay
            }
            return .save(t)
        }
    }

    // MARK: Checks

    var currentChecks: [Check] { lock.lock(); defer { lock.unlock() }; return checks }

    func refreshChecks() {
        lock.lock(); generation += 1; let gen = generation; lock.unlock()
        let built = build()
        let editingID = editing?.id
        let held: Set<Int> = editing.map { Set($0.forwards.filter { $0.kind != .remote }.map(\.listenPort)) } ?? []
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.25) { [weak self] in
            guard let self else { return }
            self.lock.lock(); let stale = gen != self.generation; self.lock.unlock()
            if stale { return }
            let out = Self.checks(for: built, editingID: editingID, held: held)
            self.lock.lock()
            if gen == self.generation { self.checks = out }
            self.lock.unlock()
            self.onChecksChanged?()
        }
    }

    /// The checks for what the fields make (it looks at ports, files and DNS).
    static func checks(for built: Result<Tunnel, FormError>, editingID: UUID?, held: Set<Int>) -> [Check] {
        var out: [Check] = []
        switch built {
        case .failure(let m):
            out.append(Check(ok: false, warning: true, text: m.description))
        case .success(let t):
            let others = TunnelStore().load().tunnels.filter { $0.id != editingID }
            let problems = TunnelValidator.validate(t, others: others, portsHeldByThisTunnel: held)
            for p in problems { out.append(Check(ok: false, warning: p.isWarning, text: p.message)) }
            let text = problems.map(\.message).joined(separator: " ")
            if let f = t.forwards.first, f.kind != .remote, !text.contains("port \(f.listenPort)") {
                out.append(Check(ok: true, warning: false, text: "Port \(f.listenPort) is free on \(Wording.here)"))
            }
            if TunnelValidator.keyProblem(t.keyPath) == nil {
                if let m = StandardPreflight().check(t) {
                    out.append(Check(ok: false, warning: true, text: m))
                } else {
                    out.append(Check(ok: true, warning: false, text: "Key \((t.keyPath as NSString).lastPathComponent) is readable and ready"))
                }
            }
            for s in t.servers {
                if HostKeys.knownFingerprints(host: s.host, port: s.port).isEmpty {
                    out.append(Check(ok: false, warning: true, text: "\(s.description) is new to \(Wording.here): you'll check its fingerprint when you save"))
                } else {
                    out.append(Check(ok: true, warning: false, text: "\(s.description) is in known_hosts"))
                }
            }
            if let j = t.jump {
                out.append(Check(ok: false, warning: true, text: "Each connection is two logins: \(j.host), then \(t.host)"))
            }
        }
        return out
    }

    // MARK: Drawing

    func render(_ ui: TUI, width w: Int, height h: Int) -> [String] {
        var lines: [String] = []
        let lw = 12
        let inner = w - 4
        // Kind picker.
        let kinds: [(ForwardKind, String)] = [(.local, "Forward"), (.remote, "Reverse"), (.dynamic, "SOCKS")]
        let picker = kinds.map { k, name in
            k == kind ? ui.c(focus == .kind ? "7;1" : "1;34", " \(name) ") : ui.c("90", " \(name) ")
        }.joined(separator: " ")
        lines.append(ui.c(focus == .kind ? "1" : "90", ui.fit("Kind", lw)) + picker + (focus == .kind ? ui.c("90", "   " + hint(.kind)) : ""))
        // Route diagram.
        switch build() {
        case .success(let t):
            lines.append(ui.fit("", lw) + ui.c("36", diagram(t)))
        case .failure:
            lines.append(ui.fit("", lw) + ui.c("90", diagramPlaceholder()))
        }
        lines.append("")
        for f in visibleFields where f != .kind && f != .paste {
            lines.append(fieldLine(ui, f, lw: lw, inner: inner))
        }
        lines.append("")
        lines.append(ui.c("90;1", "CHECKS"))
        let cs = currentChecks
        if cs.isEmpty { lines.append(ui.c("90", "…")) }
        for ch in cs {
            let mark = ch.ok ? ui.c("32", "✓") : (ch.warning ? ui.c("33", "!") : ui.c("31", "✗"))
            lines.append(mark + " " + (ch.ok ? ch.text : ui.c(ch.warning ? "33" : "31", ch.text)))
        }
        if editing == nil {
            lines.append("")
            lines.append(ui.c("90;1", "OR PASTE AN SSH COMMAND"))
            lines.append(fieldLine(ui, .paste, lw: lw, inner: inner))
        }
        return lines
    }

    private func fieldLine(_ ui: TUI, _ f: Field, lw: Int, inner: Int) -> String {
        let v = values[f] ?? ""
        let focused = focus == f
        let label = ui.c(focused ? "1" : "90", ui.fit(label(f), lw))
        let room = max(10, inner - lw - 2)
        var shown = v
        if shown.count > room { shown = "…" + shown.suffix(room - 1) }
        if focused {
            let cursor = ui.c("7", " ")
            let after = v.isEmpty ? ui.c("90", " " + hint(f)) : ""
            return label + ui.c("4", shown) + cursor + after
        }
        return label + (v.isEmpty ? ui.c("90", hint(f)) : shown)
    }

    private func diagram(_ t: Tunnel) -> String {
        guard let f = t.forwards.first else { return "" }
        let server = t.host
        let via = t.jump.map { " ─▶ \($0.host)" } ?? ""
        switch f.kind {
        case .local:
            return "\(Wording.here) :\(f.listenPort)\(via) ─▶ \(server) ─▶ \(f.targetHost):\(f.targetPort)"
        case .remote:
            return "\(server) :\(f.listenPort)\(via) ─▶ \(Wording.here) ─▶ \(f.targetHost):\(f.targetPort)"
        case .dynamic:
            return "apps ─▶ SOCKS :\(f.listenPort) on \(Wording.here)\(via) ─▶ \(server) ─▶ anywhere"
        }
    }

    private func diagramPlaceholder() -> String {
        switch kind {
        case .local: return "\(Wording.here) :port ─▶ server ─▶ host:port"
        case .remote: return "server :port ─▶ \(Wording.here) ─▶ host:port"
        case .dynamic: return "apps ─▶ SOCKS :port on \(Wording.here) ─▶ server ─▶ anywhere"
        }
    }
}
