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

extension TunnelForm {
    static let fieldNames: [Field: String] = [.name: "name", .server: "server", .key: "key", .jump: "jump",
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

    default:
        emit(["ok": false, "message": "Unknown form command \(sub)."])
    }
}
