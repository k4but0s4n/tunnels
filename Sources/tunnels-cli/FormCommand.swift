import Foundation
import TunnelsCore

// `tunnels form …`: the same form as `tunnels ui`, for the Omarchy panel's
// graphical editor. Each call reads or prints one JSON object, so the panel
// shows exactly the checks, routes and messages the terminal form shows.
//
//   tunnels form check '{"kind":"local","server":"me@host",…}'
//   tunnels form parse 'ssh -N -L 5432:localhost:5432 me@host'
//   tunnels form get ID
//   tunnels form save '{…}'
//   tunnels form scan ID              the server's fingerprint, to show
//   tunnels form trust ID FINGERPRINT [--start]
//   tunnels form details ID           log, what happened and the last 24 hours
//   tunnels form settings             the settings page
//   tunnels form set KEY on|off       notifyStops, notifyBack, openAtLogin
//   tunnels form keys                 the keys your tunnels use, and their state

extension TunnelForm {
    static let fieldNames: [Field: String] = [.name: "name", .group: "group", .server: "server", .key: "key", .jump: "jump", .idle: "idle", .networks: "networks",
                                              .portA: "portA", .targetB: "targetB"]

    convenience init(json: [String: Any]) {
        var editing: Tunnel?
        if let id = (json["editing"] as? String).flatMap(UUID.init(uuidString:)) {
            editing = TunnelStore().load().tunnels.first { $0.id == id }
        }
        self.init(editing: editing)
        if let k = (json["kind"] as? String).flatMap(ForwardKind.init(rawValue:)) { kind = k }
        for (f, n) in Self.fieldNames { if let v = json[n] as? String { values[f] = v } }
    }

    var fieldsJSON: [String: String] {
        var out: [String: String] = [:]
        for (f, n) in Self.fieldNames { out[n] = values[f] ?? "" }
        return out
    }

    var heldPorts: Set<Int> { editing.map { Set($0.forwards.filter { $0.kind != .remote }.map(\.listenPort)) } ?? [] }
}

private func emit(_ object: [String: Any]) -> Never {
    let data = (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data("{}".utf8)
    FileHandle.standardOutput.write(data)
    FileHandle.standardOutput.write(Data("\n".utf8))
    exit(0)
}

private func jsonArg(_ args: [String]) -> [String: Any] {
    guard let s = args.first, let d = s.data(using: .utf8),
          let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else {
        emit(["ok": false, "message": "Expected the form's fields as JSON."])
    }
    return o
}

private func send(_ r: ControlRequest) -> ControlResponse? { try? ControlClient().send(r) }

private func routeText(_ t: Tunnel) -> String {
    guard let f = t.forwards.first else { return "" }
    let via = t.jump.map { "  →  \($0.host)" } ?? ""
    switch f.kind {
    case .local: return "This computer :\(f.listenPort)\(via)  →  \(t.host)  →  \(f.targetHost):\(f.targetPort)"
    case .remote: return "\(t.host) :\(f.listenPort)\(via)  →  this computer  →  \(f.targetHost):\(f.targetPort)"
    case .dynamic: return "apps  →  SOCKS :\(f.listenPort)\(via)  →  \(t.host)  →  anywhere"
    }
}

func runFormCommand(_ args: [String]) -> Never {
    guard let sub = args.first else { emit(["ok": false, "message": "tunnels form check|parse|get|save|scan|trust"]) }
    let rest = Array(args.dropFirst())
    switch sub {
    case "check":
        let form = TunnelForm(json: jsonArg(rest))
        let built = form.build()
        let checks = TunnelForm.checks(for: built, editingID: form.editing?.id, held: form.heldPorts)
        var out: [String: Any] = [
            "ok": !checks.contains { !$0.ok && !$0.warning },
            "checks": checks.map { ["ok": $0.ok, "warning": $0.warning, "text": $0.text] },
        ]
        if case .success(let t) = built { out["route"] = routeText(t); out["name"] = t.name } else { out["ok"] = false }
        emit(out)

    case "parse":
        let text = rest.joined(separator: " ")
        let form = TunnelForm()
        form.values[.paste] = text
        form.values[.key] = TunnelForm.defaultKey()
        let r = form.applyPaste()
        if let error = r.error { emit(["ok": false, "message": error]) }
        emit(["ok": true, "kind": form.kind.rawValue, "fields": form.fieldsJSON, "message": r.note ?? ""])

    case "get":
        if rest.isEmpty {
            // A new tunnel: the default key filled in.
            let form = TunnelForm()
            emit(["ok": true, "canEdit": true, "kind": form.kind.rawValue, "fields": form.fieldsJSON])
        }
        guard let id = rest.first.flatMap(UUID.init(uuidString:)),
              let t = TunnelStore().load().tunnels.first(where: { $0.id == id }) else {
            emit(["ok": false, "message": "No such tunnel."])
        }
        let form = TunnelForm(editing: t)
        emit(["ok": true, "canEdit": TunnelForm.canEdit(t), "kind": form.kind.rawValue, "fields": form.fieldsJSON,
              "name": t.name, "id": t.id.uuidString])

    case "save":
        let form = TunnelForm(json: jsonArg(rest))
        let t: Tunnel
        switch form.build() {
        case .failure(let e): emit(["ok": false, "message": e.description])
        case .success(let built): t = built
        }
        let others = TunnelStore().load().tunnels
        if let p = TunnelValidator.validate(t, others: others, portsHeldByThisTunnel: form.heldPorts).first(where: { !$0.isWarning }) {
            emit(["ok": false, "message": p.message])
        }
        let editing = form.editing != nil
        // A server this computer doesn't know yet: save it paused, so the
        // first connection doesn't fail on the host key; the panel shows the
        // fingerprint next and starts it once trusted.
        let needsTrust = TunnelManager.unknownServer(of: t) != nil
        var toSend = t
        if needsTrust && !editing { toSend.paused = true }
        guard let r = send(ControlRequest(command: editing ? "update" : "add", tunnel: toSend)) else {
            let store = TunnelStore()
            var list = store.load().tunnels
            if let i = list.firstIndex(where: { $0.id == t.id }) { list[i] = t } else { list.append(t) }
            do { try store.save(list) } catch { emit(["ok": false, "message": "Could not save: \(error)"]) }
            emit(["ok": true, "id": t.id.uuidString, "name": t.name, "needsTrust": false,
                  "message": "Saved \(t.name). It starts when \(serviceName) starts."])
        }
        emit(["ok": r.ok, "id": t.id.uuidString, "name": t.name, "needsTrust": r.ok && needsTrust,
              "message": r.message ?? (r.ok ? "Saved \(t.name)." : "Not saved.")])

    case "scan":
        guard let id = rest.first else { emit(["ok": false, "message": "Which tunnel?"]) }
        guard let r = send(ControlRequest(command: "scan", name: id)) else {
            emit(["ok": false, "message": "\(serviceName) is not running."])
        }
        guard r.ok, let key = r.hostKeys?.first else { emit(["ok": false, "message": r.message ?? "No answer."]) }
        emit(["ok": true, "server": r.message ?? "", "type": key.type, "fingerprint": key.fingerprint,
              "grouped": HostKeys.grouped(key.fingerprint),
              "hint": "ssh-keygen -lf /etc/ssh/ssh_host_\(key.type.lowercased())_key.pub"])

    case "trust":
        guard rest.count >= 2 else { emit(["ok": false, "message": "tunnels form trust ID FINGERPRINT"]) }
        guard let r = send(ControlRequest(command: "trust", name: rest[0], fingerprint: rest[1])) else {
            emit(["ok": false, "message": "\(serviceName) is not running."])
        }
        var more = false
        if r.ok, let id = UUID(uuidString: rest[0]), let t = TunnelStore().load().tunnels.first(where: { $0.id == id }) {
            // Behind a jump host there are two servers to meet.
            more = TunnelManager.unknownServer(of: t) != nil
            if !more && rest.contains("--start") { _ = send(ControlRequest(command: "resume", name: rest[0])) }
        }
        emit(["ok": r.ok, "more": more, "message": r.message ?? ""])

    case "details":
        guard let id = rest.first else { emit(["ok": false, "message": "Which tunnel?"]) }
        guard let r = send(ControlRequest(command: "get", name: id)) else {
            emit(["ok": false, "message": "\(serviceName) is not running."])
        }
        guard r.ok, let d = r.details else { emit(["ok": false, "message": r.message ?? "No such tunnel."]) }
        emit(detailsJSON(d, now: Date()))

    case "settings":
        let prefs = Preferences.load()
        let update = UpdateState.load()
        var method = "release"
        #if os(Linux)
        switch InstallMethod.detect() {
        case .deb: method = "deb"
        case .rpm: method = "rpm"
        case .aur: method = "aur"
        case .unknown: method = "unknown"
        case .release: method = "release"
        }
        #endif
        emit(["ok": true, "notifyStops": prefs.notifyStops, "notifyBack": prefs.notifyBack,
              "checkUpdates": prefs.checkUpdates, "latest": update.available() ?? "",
              "checkedAt": update.checkedAt.map(checkedAgo) ?? "", "installMethod": method,
              "openAtLogin": openAtLogin(), "version": TunnelsVersion.string,
              "folder": AppPaths.directory.path.replacingOccurrences(of: NSHomeDirectory(), with: "~")])

    case "set":
        guard rest.count == 2 else { emit(["ok": false, "message": "tunnels form set KEY on|off"]) }
        let on = ["on", "true", "1", "yes"].contains(rest[1].lowercased())
        switch rest[0] {
        case "notifyStops", "notifyBack", "checkUpdates":
            var prefs = Preferences.load()
            switch rest[0] {
            case "notifyStops": prefs.notifyStops = on
            case "notifyBack": prefs.notifyBack = on
            default: prefs.checkUpdates = on
            }
            do { try prefs.save() } catch { emit(["ok": false, "message": "Could not save the setting: \(error)"]) }
            // tunnelsd shows or hides the "new version" notice (and checks, if due).
            if rest[0] == "checkUpdates" { _ = ask(ControlRequest(command: "update-reload")) }
            emit(["ok": true, "message": ""])
        case "openAtLogin":
            // On: the service starts with your session. Off: it stops at log
            // out and doesn't come back by itself (it keeps running now).
            guard let sc = Spawn.which("systemctl") else { emit(["ok": false, "message": "systemctl is missing."]) }
            let res = Spawn.run(sc, ["--user", on ? "enable" : "disable", "tunnels"])
            if res?.status == 0 { emit(["ok": true, "message": ""]) }
            emit(["ok": false, "message": "systemctl could not \(on ? "enable" : "disable") the service."])
        default:
            emit(["ok": false, "message": "Unknown setting \(rest[0])."])
        }

    case "keys":
        emit(["ok": true, "keys": keyRows(TunnelStore().load().tunnels)])

    default:
        emit(["ok": false, "message": "Unknown form command \(sub)."])
    }
}

// MARK: - Details, settings and keys

/// "Checked 3 h ago" for the Updates row.
func checkedAgo(_ d: Date) -> String {
    let s = max(0, Int(Date().timeIntervalSince(d)))
    if s < 90 { return "just now" }
    if s < 3600 { return "\(s / 60) min ago" }
    if s < 48 * 3600 { return "\(s / 3600) h ago" }
    return "\(s / 86400) days ago"
}

private func eventLabel(_ k: EventKind) -> String {
    switch k {
    case .started: return "Started"
    case .connected: return "Connected"
    case .reconnected: return "Back up"
    case .dropped: return "Dropped"
    case .refused: return "The server refused the key"
    case .failed: return "Stopped"
    case .paused: return "Paused"
    case .resumed: return "Resumed"
    case .waiting: return "Waiting"
    }
}

/// good, warn, bad or plain: the colour the panel gives the event.
private func eventTone(_ k: EventKind) -> String {
    switch k {
    case .connected, .reconnected: return "good"
    case .dropped, .waiting: return "warn"
    case .refused, .failed: return "bad"
    default: return "plain"
    }
}

func detailsJSON(_ d: TunnelDetails, now: Date, history: UptimeLog = UptimeLog.load()) -> [String: Any] {
    let t = d.tunnel
    let cal = Calendar.current
    let hm = DateFormatter(); hm.dateFormat = "HH:mm"
    let day = DateFormatter(); day.dateFormat = "MMM d HH:mm"
    let events: [[String: Any]] = d.events.reversed().prefix(60).map { e in
        ["time": cal.isDate(e.date, inSameDayAs: now) ? hm.string(from: e.date) : day.string(from: e.date),
         "label": eventLabel(e.kind), "detail": e.detail ?? "", "tone": eventTone(e.kind)]
    }
    let axis = [-24, -18, -12, -6].map { hm.string(from: now.addingTimeInterval(Double($0) * 3600)) } + ["Now"]
    var out: [String: Any] = [
        "ok": true, "id": t.id.uuidString, "name": t.name, "route": routeText(t),
        "status": Wording.statusLine(d.state, now: now), "state": UptimeLog.kind(d.state),
        "problem": d.state.isUp ? "" : (d.lastProblem ?? ""),
        "events": events, "log": Array(d.log.suffix(200)), "command": d.command,
        "history": ["segments": history.segments(t.id, now: now, count: 48),
                    "summary": history.summary(t.id, now: now).text, "axis": axis],
    ]
    if let s = d.service { out["service"] = s }
    return out
}

private func openAtLogin() -> Bool {
    guard let sc = Spawn.which("systemctl") else { return false }
    return Spawn.run(sc, ["--user", "is-enabled", "--quiet", "tunnels"])?.status == 0
}

/// Each key the tunnels use: ready, locked (passphrase not in the agent) or
/// a problem, with the tunnels that use it.
func keyRows(_ tunnels: [Tunnel]) -> [[String: Any]] {
    var byKey: [String: [String]] = [:]
    var byAgent: [String: (AgentKey, [String])] = [:]
    for t in tunnels {
        if let k = t.agent { byAgent[k.blob, default: (k, [])].1.append(t.name) }
        else if !t.keyPath.isEmpty { byKey[t.keyPath, default: []].append(t.name) }
        if let j = t.jump, !j.keyPath.isEmpty { byKey[j.keyPath, default: []].append("\(t.name) (jump host)") }
    }
    var rows: [[String: Any]] = []
    for (k, names) in byAgent.values.sorted(by: { $0.0.label < $1.0.label }) {
        let title = "\(k.label) in \(k.agentName)"
        if let m = AgentList.check(k) {
            rows.append(["path": title, "tone": "warn", "status": m, "usedBy": names])
        } else {
            rows.append(["path": title, "tone": "good", "status": "Ready · \(k.agentName) offers it", "usedBy": names])
        }
    }
    let home = ProcessInfo.processInfo.environment["HOME"].flatMap { $0.hasPrefix("/") ? $0 : nil } ?? NSHomeDirectory()
    for (path, names) in byKey.sorted(by: { $0.key < $1.key }) {
        let shown = path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
        if let p = TunnelValidator.keyProblem(path) {
            rows.append(["path": shown, "tone": "bad", "status": p, "usedBy": names])
            continue
        }
        let dummy = Tunnel(name: "", host: "", user: "", keyPath: path, forwards: [])
        if KeyInspector.isEncrypted(path: path) {
            if StandardPreflight().check(dummy) == nil {
                rows.append(["path": shown, "tone": "good", "status": "Has a passphrase · unlocked in your ssh agent", "usedBy": names])
            } else {
                rows.append(["path": shown, "tone": "warn",
                             "status": "Has a passphrase · not unlocked. Run: ssh-add \(shellQuote(String(shown)))", "usedBy": names])
            }
        } else {
            rows.append(["path": shown, "tone": "good", "status": "Ready · no passphrase", "usedBy": names])
        }
    }
    return rows
}
